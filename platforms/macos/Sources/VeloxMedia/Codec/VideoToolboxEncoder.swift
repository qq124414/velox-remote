import CoreFoundation
import CoreMedia
import CoreVideo
import CVeloxCore
import Foundation
import QuartzCore
import VideoToolbox

/// Video codec identifier matching `include/vx_core.h` capability flags.
public enum VeloxVideoCodec: UInt32, Sendable {
    case hevc = 1   // VX_CODEC_HEVC (1 << 0)
    case av1  = 2   // VX_CODEC_AV1  (1 << 1)
    case h264 = 64  // VX_CODEC_H264 (1 << 6)

    public var cmCodecType: CMVideoCodecType {
        switch self {
        case .hevc: return kCMVideoCodecType_HEVC
        case .av1:  return kCMVideoCodecType_AV1
        case .h264: return kCMVideoCodecType_H264
        }
    }
}

/// Configuration for `VideoToolboxEncoder`.
public struct VideoEncoderConfig: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var fps: Int
    public var bitrateKbps: Int
    public var codec: VeloxVideoCodec
    public var yuv444: Bool
    public var hdr: Bool

    public init(
        width: Int = 1920,
        height: Int = 1080,
        fps: Int = 120,
        bitrateKbps: Int = 45_000,
        codec: VeloxVideoCodec = .hevc,
        yuv444: Bool = false,
        hdr: Bool = false
    ) {
        self.width = max(320, width & ~1)
        self.height = max(240, height & ~1)
        self.fps = max(30, min(240, fps))
        self.bitrateKbps = max(2_000, min(250_000, bitrateKbps))
        self.codec = codec == .av1 ? .hevc : codec
        self.yuv444 = yuv444
        self.hdr = hdr
    }
}

/// Annex-B encoded video frame output from `VideoToolboxEncoder`.
public struct EncodedVideoPacket: Sendable {
    public let annexB: Data
    public let width: UInt32
    public let height: UInt32
    public let ptsUs: UInt64
    public let flags: UInt32
    public let encodeLatencyMs: Float
}

private final class EncodeFrameTimingBox {
    let startTimeSeconds: Double
    let width: UInt32
    let height: UInt32
    let ptsUs: UInt64

    init(startTimeSeconds: Double, width: UInt32, height: UInt32, ptsUs: UInt64) {
        self.startTimeSeconds = startTimeSeconds
        self.width = width
        self.height = height
        self.ptsUs = ptsUs
    }
}

/// Real Apple VideoToolbox low-latency hardware encoder (`VTCompressionSession`)
/// supporting HEVC Main / Main10 / RExt 4:4:4 (with safe H.264 fallback),
/// zero B-frames, `EnableLowLatencyRateControl`, Annex-B conversion with VPS/SPS/PPS
/// on keyframes, and direct zero-copy `CVPixelBuffer` ingestion.
public final class VideoToolboxEncoder: @unchecked Sendable {
    public var onEncodedPacket: ((EncodedVideoPacket) -> Void)?

    private static let queueKey = DispatchSpecificKey<UInt8>()
    private let encodeQueue: DispatchQueue = {
        let q = DispatchQueue(label: "com.veloxremote.media.vt.encoder", qos: .userInteractive)
        q.setSpecific(key: queueKey, value: 1)
        return q
    }()
    private let stateLock = NSLock()

    private var session: VTCompressionSession?
    private var activeConfig = VideoEncoderConfig()
    private var activeCodec: VeloxVideoCodec = .hevc
    private var effectiveYuv444: Bool = false
    private var effectiveHdr: Bool = false
    private var forceNextKeyframe: Bool = true
    private var enginePtr: OpaquePointer?
    private var firstPtsSeconds: Double?
    private var lastPtsUs: UInt64 = 0
    private var frameCounter: UInt64 = 0
    private var lastCapturedFrame: CapturedVideoFrame?
    private var lastEncodedWallSeconds: Double = 0

    // Reusable Annex-B scratch buffer accessed exclusively on `encodeQueue` / VT callback.
    private let callbackLock = NSLock()
    private var annexBScratch = Data(capacity: 512 * 1024)

    public init(engine: OpaquePointer? = nil) {
        self.enginePtr = engine
    }

    deinit {
        invalidateSync()
    }

    /// Checks whether Apple hardware HEVC encoding is supported on this Mac.
    public static func isHardwareHEVCEncoderAvailable() -> Bool {
        var listRef: CFArray?
        let status = VTCopyVideoEncoderList(nil, &listRef)
        guard status == noErr, let entries = listRef as? [[String: Any]] else {
            return false
        }
        for entry in entries {
            if let codecNum = entry[kVTVideoEncoderList_CodecType as String] as? NSNumber,
               CMVideoCodecType(codecNum.uint32Value) == kCMVideoCodecType_HEVC {
                if let isHW = entry[kVTVideoEncoderList_IsHardwareAccelerated as String] as? Bool {
                    if isHW { return true }
                } else {
                    return true
                }
            }
        }
        return false
    }

    public func setEngine(_ engine: OpaquePointer?) {
        stateLock.lock()
        enginePtr = engine
        stateLock.unlock()
    }

    public func configure(_ config: VideoEncoderConfig) throws {
        try encodeQueue.sync {
            try self.createSessionOnQueue(config: config)
        }
    }

    /// Forces the next encoded frame to be an IDR keyframe (e.g. in response to PLI `on_request_keyframe`).
    /// If the desktop screen is static (ScreenCaptureKit is idle), immediately re-encodes the last cached
    /// `CVPixelBuffer` so newly connected clients never stare at a black screen waiting for mouse movement.
    public func requestKeyframe() {
        stateLock.lock()
        forceNextKeyframe = true
        stateLock.unlock()

        encodeQueue.async { [weak self] in
            guard let self = self,
                  let cached = self.lastCapturedFrame else { return }
            let now = CACurrentMediaTime()
            // Avoid double-encoding if a live frame was just encoded < 25ms ago, unless forced first frame.
            if self.lastEncodedWallSeconds > 0 && (now - self.lastEncodedWallSeconds) < 0.025 {
                return
            }
            let synthetic = CapturedVideoFrame(
                pixelBuffer: cached.pixelBuffer,
                presentationTimeStamp: .invalid,
                duration: cached.duration,
                captureTimestampSeconds: now,
                width: cached.width,
                height: cached.height,
                yuv444: cached.yuv444,
                hdr: cached.hdr
            )
            self.encodeOnQueue(frame: synthetic)
        }
    }

    /// Live ABR bitrate & target FPS adjustment without recreating the compression session.
    public func updateRateControl(bitrateKbps: UInt32, fps: UInt32) {
        let clampedKbps = max(2_000, min(250_000, Int(bitrateKbps)))
        let clampedFps = max(30, min(240, Int(fps)))
        encodeQueue.async { [weak self] in
            guard let self = self, let session = self.session else { return }
            self.activeConfig.bitrateKbps = clampedKbps
            self.activeConfig.fps = clampedFps
            Self.applyRateControl(session: session, bitrateKbps: clampedKbps, fps: clampedFps)
        }
    }

    /// Encodes a zero-copy GPU-backed `CVPixelBuffer` directly from `ScreenCaptureKit`.
    public func encode(frame: CapturedVideoFrame) {
        encodeQueue.async { [weak self] in
            self?.encodeOnQueue(frame: frame)
        }
    }

    public func invalidate() {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            lastCapturedFrame = nil
            teardownSessionOnQueue()
        } else {
            encodeQueue.sync {
                self.lastCapturedFrame = nil
                self.teardownSessionOnQueue()
            }
        }
    }

    private func invalidateSync() {
        teardownSessionOnQueue()
    }

    private func teardownSessionOnQueue() {
        if let existing = session {
            VTCompressionSessionCompleteFrames(existing, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(existing)
            session = nil
        }
    }

    private func encodeOnQueue(frame: CapturedVideoFrame) {
        lastCapturedFrame = frame
        lastEncodedWallSeconds = CACurrentMediaTime()

        let evenW = max(320, frame.width & ~1)
        let evenH = max(240, frame.height & ~1)

        if session == nil ||
            activeConfig.width != evenW ||
            activeConfig.height != evenH ||
            activeConfig.yuv444 != frame.yuv444 ||
            activeConfig.hdr != frame.hdr {
            var nextConfig = activeConfig
            nextConfig.width = evenW
            nextConfig.height = evenH
            nextConfig.yuv444 = frame.yuv444
            nextConfig.hdr = frame.hdr
            do {
                try createSessionOnQueue(config: nextConfig)
            } catch {
                return
            }
        }

        guard let session = session else { return }

        stateLock.lock()
        let shouldForceIDR = forceNextKeyframe
        forceNextKeyframe = false
        stateLock.unlock()

        let ptsSeconds: Double
        if frame.presentationTimeStamp.isValid && frame.presentationTimeStamp.isNumeric {
            ptsSeconds = CMTimeGetSeconds(frame.presentationTimeStamp)
        } else {
            ptsSeconds = frame.captureTimestampSeconds
        }
        if firstPtsSeconds == nil {
            firstPtsSeconds = ptsSeconds
        }
        let relSec = max(0.0, ptsSeconds - (firstPtsSeconds ?? ptsSeconds))
        var ptsUs = UInt64((relSec * 1_000_000.0).rounded())
        if frameCounter > 0 && ptsUs <= lastPtsUs {
            ptsUs = lastPtsUs + 16_667
        }
        lastPtsUs = ptsUs
        let cmPts = CMTime(value: CMTimeValue(ptsUs), timescale: 1_000_000)
        let cmDuration = frame.duration.isValid && frame.duration.isNumeric
            ? frame.duration
            : CMTime(value: 1, timescale: CMTimeScale(max(30, activeConfig.fps)))

        var frameProps: CFDictionary? = nil
        if shouldForceIDR || frameCounter == 0 {
            frameProps = [
                kVTEncodeFrameOptionKey_ForceKeyFrame as String: kCFBooleanTrue!
            ] as CFDictionary
        }
        frameCounter &+= 1

        let timingBox = EncodeFrameTimingBox(
            startTimeSeconds: frame.captureTimestampSeconds,
            width: UInt32(evenW),
            height: UInt32(evenH),
            ptsUs: ptsUs
        )
        let refcon = Unmanaged.passRetained(timingBox).toOpaque()

        var infoFlags = VTEncodeInfoFlags()
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: frame.pixelBuffer,
            presentationTimeStamp: cmPts,
            duration: cmDuration,
            frameProperties: frameProps,
            sourceFrameRefcon: refcon,
            infoFlagsOut: &infoFlags
        )

        if status != noErr {
            Unmanaged<EncodeFrameTimingBox>.fromOpaque(refcon).release()
            // Request a fresh IDR on next frame if encoder encountered a transient error.
            stateLock.lock()
            forceNextKeyframe = true
            stateLock.unlock()
        }
    }

    private func createSessionOnQueue(config: VideoEncoderConfig) throws {
        teardownSessionOnQueue()

        let preferredCodec: VeloxVideoCodec = (config.codec == .h264) ? .h264 : .hevc
        if let created = buildCompressionSession(config: config, codec: preferredCodec) {
            self.session = created.session
            self.activeConfig = config
            self.activeCodec = created.codec
            self.effectiveYuv444 = created.effectiveYuv444
            self.effectiveHdr = created.effectiveHdr
            stateLock.lock()
            self.forceNextKeyframe = true
            stateLock.unlock()
            return
        }

        // Automatic fallback to H.264 if HEVC encoder creation fails on older hardware.
        if preferredCodec != .h264,
           let fallback = buildCompressionSession(config: config, codec: .h264) {
            self.session = fallback.session
            self.activeConfig = config
            self.activeCodec = .h264
            self.effectiveYuv444 = false
            self.effectiveHdr = false
            stateLock.lock()
            self.forceNextKeyframe = true
            stateLock.unlock()
            return
        }

        throw NSError(
            domain: "com.veloxremote.VideoToolboxEncoder",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "Failed to initialize VTCompressionSession for \(config.width)x\(config.height)"]
        )
    }

    private struct BuiltSession {
        let session: VTCompressionSession
        let codec: VeloxVideoCodec
        let effectiveYuv444: Bool
        let effectiveHdr: Bool
    }

    private func buildCompressionSession(
        config: VideoEncoderConfig,
        codec: VeloxVideoCodec
    ) -> BuiltSession? {
        let encoderSpec: [String: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: kCFBooleanTrue!,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String: kCFBooleanTrue!
        ]

        let outputCallback: VTCompressionOutputCallback = { refcon, sourceFrameRefcon, status, infoFlags, sampleBuffer in
            guard let sourceRef = sourceFrameRefcon else { return }
            let timingBox = Unmanaged<EncodeFrameTimingBox>.fromOpaque(sourceRef).takeRetainedValue()
            guard let encoderRef = refcon else { return }
            let encoder = Unmanaged<VideoToolboxEncoder>.fromOpaque(encoderRef).takeUnretainedValue()

            guard status == noErr,
                  !infoFlags.contains(.frameDropped),
                  let sampleBuffer = sampleBuffer else {
                return
            }

            encoder.handleEncodedSampleBuffer(sampleBuffer, timing: timingBox)
        }

        var rawSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(config.width),
            height: Int32(config.height),
            codecType: codec.cmCodecType,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: outputCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &rawSession
        )

        guard status == noErr, let vtSession = rawSession else {
            return nil
        }

        // Strict ultra-low-latency streaming configuration: real-time, 0 B-frames, 0 frame delay.
        VTSessionSetProperty(vtSession, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(vtSession, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(vtSession, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        VTSessionSetProperty(vtSession, key: kVTCompressionPropertyKey_AllowTemporalCompression, value: kCFBooleanTrue)

        let gopFrames = max(config.fps * 5, 120)
        VTSessionSetProperty(vtSession, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: gopFrames as CFNumber)
        VTSessionSetProperty(vtSession, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 5.0 as CFNumber)

        Self.applyRateControl(session: vtSession, bitrateKbps: config.bitrateKbps, fps: config.fps)

        var achievedYuv444 = false
        var achievedHdr = false

        if codec == .hevc {
            if config.yuv444 && config.hdr {
                if VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_ProfileLevel,
                    value: "HEVC_Main44410_AutoLevel" as CFString
                ) == noErr {
                    achievedYuv444 = true
                    achievedHdr = true
                } else if VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_ProfileLevel,
                    value: kVTProfileLevel_HEVC_Main10_AutoLevel
                ) == noErr {
                    achievedHdr = true
                } else {
                    VTSessionSetProperty(
                        vtSession,
                        key: kVTCompressionPropertyKey_ProfileLevel,
                        value: kVTProfileLevel_HEVC_Main_AutoLevel
                    )
                }
            } else if config.yuv444 {
                if VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_ProfileLevel,
                    value: "HEVC_Main444_AutoLevel" as CFString
                ) == noErr {
                    achievedYuv444 = true
                } else if VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_ProfileLevel,
                    value: kVTProfileLevel_HEVC_Main42210_AutoLevel
                ) == noErr {
                    achievedYuv444 = false
                } else {
                    VTSessionSetProperty(
                        vtSession,
                        key: kVTCompressionPropertyKey_ProfileLevel,
                        value: kVTProfileLevel_HEVC_Main_AutoLevel
                    )
                }
            } else if config.hdr {
                if VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_ProfileLevel,
                    value: kVTProfileLevel_HEVC_Main10_AutoLevel
                ) == noErr {
                    achievedHdr = true
                } else {
                    VTSessionSetProperty(
                        vtSession,
                        key: kVTCompressionPropertyKey_ProfileLevel,
                        value: kVTProfileLevel_HEVC_Main_AutoLevel
                    )
                }
            } else {
                VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_ProfileLevel,
                    value: kVTProfileLevel_HEVC_Main_AutoLevel
                )
            }

            if achievedHdr {
                VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_ColorPrimaries,
                    value: kCVImageBufferColorPrimaries_ITU_R_2020
                )
                VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_TransferFunction,
                    value: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
                )
                VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_YCbCrMatrix,
                    value: kCVImageBufferYCbCrMatrix_ITU_R_2020
                )
                VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_HDRMetadataInsertionMode,
                    value: kVTHDRMetadataInsertionMode_Auto
                )
            } else {
                VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_ColorPrimaries,
                    value: kCVImageBufferColorPrimaries_ITU_R_709_2
                )
                VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_TransferFunction,
                    value: kCVImageBufferTransferFunction_ITU_R_709_2
                )
                VTSessionSetProperty(
                    vtSession,
                    key: kVTCompressionPropertyKey_YCbCrMatrix,
                    value: kCVImageBufferYCbCrMatrix_ITU_R_709_2
                )
            }
        } else {
            VTSessionSetProperty(
                vtSession,
                key: kVTCompressionPropertyKey_ProfileLevel,
                value: kVTProfileLevel_H264_High_AutoLevel
            )
            VTSessionSetProperty(
                vtSession,
                key: kVTCompressionPropertyKey_H264EntropyMode,
                value: kVTH264EntropyMode_CABAC
            )
        }

        let prepStatus = VTCompressionSessionPrepareToEncodeFrames(vtSession)
        if prepStatus != noErr {
            VTCompressionSessionInvalidate(vtSession)
            return nil
        }

        return BuiltSession(
            session: vtSession,
            codec: codec,
            effectiveYuv444: achievedYuv444,
            effectiveHdr: achievedHdr
        )
    }

    private static func applyRateControl(session: VTCompressionSession, bitrateKbps: Int, fps: Int) {
        let bitsPerSecond = bitrateKbps * 1000
        let peakBytesPerSecond = Int((Double(bitsPerSecond) / 8.0) * 1.25)

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitsPerSecond as CFNumber)
        let limits: [NSNumber] = [NSNumber(value: peakBytesPerSecond), NSNumber(value: 1.0)]
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
    }

    private func handleEncodedSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        timing: EncodeFrameTimingBox
    ) {
        let encodeMs = Float(max(0.0, (CACurrentMediaTime() - timing.startTimeSeconds) * 1000.0))

        let isKeyframe = Self.isSyncSample(sampleBuffer)
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            return
        }

        callbackLock.lock()
        annexBScratch.removeAll(keepingCapacity: true)

        let nalLengthSize: Int
        if activeCodec == .hevc {
            nalLengthSize = appendHEVCParameterSetsIfNeeded(
                formatDesc: formatDesc,
                isKeyframe: isKeyframe,
                into: &annexBScratch
            )
        } else {
            nalLengthSize = appendH264ParameterSetsIfNeeded(
                formatDesc: formatDesc,
                isKeyframe: isKeyframe,
                into: &annexBScratch
            )
        }

        let extractedOk = appendLengthPrefixedNALUsAsAnnexB(
            dataBuffer: dataBuffer,
            nalLengthHeaderSize: nalLengthSize,
            into: &annexBScratch
        )
        guard extractedOk, !annexBScratch.isEmpty else {
            callbackLock.unlock()
            return
        }

        var flags: UInt32 = activeCodec.rawValue
        if isKeyframe {
            flags |= UInt32(VX_FRAME_KEYFRAME)
        }
        if effectiveYuv444 {
            flags |= UInt32(VX_FRAME_YUV444)
        }
        if effectiveHdr {
            flags |= UInt32(VX_FRAME_HDR10)
        }

        stateLock.lock()
        let engine = enginePtr
        let callback = onEncodedPacket
        stateLock.unlock()

        if let engine = engine {
            vx_host_report_encode_latency(engine, encodeMs)
            annexBScratch.withUnsafeBytes { rawBuf in
                if let base = rawBuf.bindMemory(to: UInt8.self).baseAddress {
                    _ = vx_host_push_video_frame(
                        engine,
                        base,
                        rawBuf.count,
                        timing.width,
                        timing.height,
                        timing.ptsUs,
                        flags
                    )
                }
            }
        }

        let packetData: Data? = callback != nil ? Data(annexBScratch) : nil
        callbackLock.unlock()

        if let callback = callback, let packetData = packetData {
            callback(
                EncodedVideoPacket(
                    annexB: packetData,
                    width: timing.width,
                    height: timing.height,
                    ptsUs: timing.ptsUs,
                    flags: flags,
                    encodeLatencyMs: encodeMs
                )
            )
        }
    }

    private static func isSyncSample(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[CFString: Any]],
              let first = attachments.first else {
            return true
        }
        if let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            return !notSync
        }
        return true
    }

    private func appendHEVCParameterSetsIfNeeded(
        formatDesc: CMFormatDescription,
        isKeyframe: Bool,
        into out: inout Data
    ) -> Int {
        var parameterSetCount: Int = 0
        var nalHeaderLen: Int32 = 4
        let countStatus = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &parameterSetCount,
            nalUnitHeaderLengthOut: &nalHeaderLen
        )

        if isKeyframe && countStatus == noErr && parameterSetCount > 0 {
            let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
            for index in 0..<parameterSetCount {
                var ptr: UnsafePointer<UInt8>?
                var size: Int = 0
                let psStatus = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
                if psStatus == noErr, let ptr = ptr, size > 0 {
                    out.append(contentsOf: startCode)
                    out.append(ptr, count: size)
                }
            }
        }

        return max(1, min(4, Int(nalHeaderLen)))
    }

    private func appendH264ParameterSetsIfNeeded(
        formatDesc: CMFormatDescription,
        isKeyframe: Bool,
        into out: inout Data
    ) -> Int {
        var parameterSetCount: Int = 0
        var nalHeaderLen: Int32 = 4
        let countStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &parameterSetCount,
            nalUnitHeaderLengthOut: &nalHeaderLen
        )

        if isKeyframe && countStatus == noErr && parameterSetCount > 0 {
            let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
            for index in 0..<parameterSetCount {
                var ptr: UnsafePointer<UInt8>?
                var size: Int = 0
                let psStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
                if psStatus == noErr, let ptr = ptr, size > 0 {
                    out.append(contentsOf: startCode)
                    out.append(ptr, count: size)
                }
            }
        }

        return max(1, min(4, Int(nalHeaderLen)))
    }

    private func appendLengthPrefixedNALUsAsAnnexB(
        dataBuffer: CMBlockBuffer,
        nalLengthHeaderSize: Int,
        into out: inout Data
    ) -> Bool {
        var totalLength: Int = 0
        var lengthAtOffset: Int = 0
        var rawPtr: UnsafeMutablePointer<CChar>?

        let ptrStatus = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength,
            dataPointerOut: &rawPtr
        )

        if ptrStatus == kCMBlockBufferNoErr, let rawPtr = rawPtr, lengthAtOffset == totalLength {
            return rawPtr.withMemoryRebound(to: UInt8.self, capacity: totalLength) { bytes in
                Self.convertLengthPrefixedToAnnexB(
                    bytes: bytes,
                    totalLength: totalLength,
                    nalHeaderSize: nalLengthHeaderSize,
                    into: &out
                )
            }
        }

        // Non-contiguous CMBlockBuffer fallback: copy into temporary contiguous buffer.
        let byteCount = CMBlockBufferGetDataLength(dataBuffer)
        guard byteCount > 0 else { return false }
        var contiguous = [UInt8](repeating: 0, count: byteCount)
        let copyStatus = contiguous.withUnsafeMutableBytes { buf -> OSStatus in
            guard let base = buf.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(
                dataBuffer,
                atOffset: 0,
                dataLength: byteCount,
                destination: base
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return false }
        return contiguous.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return false }
            return Self.convertLengthPrefixedToAnnexB(
                bytes: base,
                totalLength: byteCount,
                nalHeaderSize: nalLengthHeaderSize,
                into: &out
            )
        }
    }

    private static func convertLengthPrefixedToAnnexB(
        bytes: UnsafePointer<UInt8>,
        totalLength: Int,
        nalHeaderSize: Int,
        into out: inout Data
    ) -> Bool {
        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
        var offset = 0
        var wroteAny = false

        while offset + nalHeaderSize <= totalLength {
            var naluLen: Int = 0
            for i in 0..<nalHeaderSize {
                naluLen = (naluLen << 8) | Int(bytes[offset + i])
            }
            offset += nalHeaderSize
            guard naluLen > 0, offset + naluLen <= totalLength else {
                break
            }
            out.append(contentsOf: startCode)
            out.append(bytes.advanced(by: offset), count: naluLen)
            offset += naluLen
            wroteAny = true
        }
        return wroteAny
    }
}
