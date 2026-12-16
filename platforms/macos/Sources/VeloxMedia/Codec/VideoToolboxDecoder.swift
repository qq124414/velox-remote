import CoreFoundation
import CoreMedia
import CoreVideo
import CVeloxCore
import Foundation
import QuartzCore
import VideoToolbox

/// Metadata attached to every zero-copy decoded `CVPixelBuffer` handed to `MetalStreamRenderer`.
public struct DecodedVideoFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let width: UInt32
    public let height: UInt32
    public let ptsUs: UInt64
    public let isYuv444: Bool
    public let isHdr: Bool
    public let isHdrVivid: Bool
    public let decodeLatencyMs: Float

    public init(
        pixelBuffer: CVPixelBuffer,
        width: UInt32,
        height: UInt32,
        ptsUs: UInt64,
        isYuv444: Bool,
        isHdr: Bool,
        isHdrVivid: Bool,
        decodeLatencyMs: Float
    ) {
        self.pixelBuffer = pixelBuffer
        self.width = width
        self.height = height
        self.ptsUs = ptsUs
        self.isYuv444 = isYuv444
        self.isHdr = isHdr
        self.isHdrVivid = isHdrVivid
        self.decodeLatencyMs = decodeLatencyMs
    }
}

private final class DecodeFrameContext {
    let startSeconds: Double
    let ptsUs: UInt64
    let isYuv444: Bool
    let isHdr: Bool
    let isHdrVivid: Bool

    init(startSeconds: Double, ptsUs: UInt64, isYuv444: Bool, isHdr: Bool, isHdrVivid: Bool) {
        self.startSeconds = startSeconds
        self.ptsUs = ptsUs
        self.isYuv444 = isYuv444
        self.isHdr = isHdr
        self.isHdrVivid = isHdrVivid
    }
}

/// Real Apple VideoToolbox hardware decoder (`VTDecompressionSession`) supporting
/// HEVC (Main / Main10 / 4:4:4), AV1 (Apple M3+), and H.264 Annex-B -> zero-copy `CVPixelBuffer` (`IOSurface`).
public final class VideoToolboxDecoder: @unchecked Sendable {
    public var onDecodedFrame: ((DecodedVideoFrame) -> Void)?
    public var onRequestKeyframe: (() -> Void)?

    private static let queueKey = DispatchSpecificKey<UInt8>()
    private let decodeQueue: DispatchQueue = {
        let q = DispatchQueue(label: "com.veloxremote.media.vt.decoder", qos: .userInteractive)
        q.setSpecific(key: queueKey, value: 1)
        return q
    }()
    private let stateLock = NSLock()

    private var session: VTDecompressionSession?
    private var formatDescription: CMVideoFormatDescription?
    private var activeCodec: VeloxVideoCodec = .hevc
    private var activeYuv444: Bool = false
    private var activeHdr: Bool = false
    private var activeWidth: UInt32 = 0
    private var activeHeight: UInt32 = 0

    // Cached parameter sets for HEVC / H.264 format description construction.
    private var cachedVps: Data?
    private var cachedSps: Data?
    private var cachedPps: Data?
    private var cachedAv1Config: Data?

    private var enginePtr: OpaquePointer?
    private var pendingFrames: Int = 0
    private var lastPliRequestSeconds: Double = 0

    public init(engine: OpaquePointer? = nil) {
        self.enginePtr = engine
    }

    deinit {
        invalidateSync()
    }

    public static func isHardwareDecodeSupported(for codec: VeloxVideoCodec) -> Bool {
        VTIsHardwareDecodeSupported(codec.cmCodecType)
    }

    public func setEngine(_ engine: OpaquePointer?) {
        stateLock.lock()
        enginePtr = engine
        stateLock.unlock()
    }

    /// Non-blocking entry point safe to call directly from Rust `VxClientCallbacks::on_video_frame`.
    /// Copies NAL bytes immediately and schedules decoding on a dedicated high-priority serial queue.
    public func submitAnnexBFrame(
        pointer: UnsafePointer<UInt8>,
        length: Int,
        width: UInt32,
        height: UInt32,
        ptsUs: UInt64,
        flags: UInt32
    ) {
        guard length > 0 else { return }

        let isKeyframe = (flags & UInt32(VX_FRAME_KEYFRAME)) != 0
        stateLock.lock()
        if pendingFrames >= 3 && !isKeyframe {
            stateLock.unlock()
            return
        }
        pendingFrames += 1
        stateLock.unlock()

        let frameData = Data(bytes: pointer, count: length)
        decodeQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.stateLock.lock()
                self.pendingFrames = max(0, self.pendingFrames - 1)
                self.stateLock.unlock()
            }
            self.decodeOnQueue(
                data: frameData,
                width: width,
                height: height,
                ptsUs: ptsUs,
                flags: flags
            )
        }
    }

    /// Convenience overload for Swift callers passing `Data`.
    public func submitAnnexBFrame(
        data: Data,
        width: UInt32,
        height: UInt32,
        ptsUs: UInt64,
        flags: UInt32
    ) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            submitAnnexBFrame(
                pointer: base,
                length: rawBuf.count,
                width: width,
                height: height,
                ptsUs: ptsUs,
                flags: flags
            )
        }
    }

    public func reset() {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            teardownOnQueue()
        } else {
            decodeQueue.sync {
                self.teardownOnQueue()
            }
        }
    }

    public func invalidate() {
        reset()
    }

    private func invalidateSync() {
        teardownOnQueue()
    }

    private func teardownOnQueue() {
        if let existing = session {
            VTDecompressionSessionWaitForAsynchronousFrames(existing)
            VTDecompressionSessionInvalidate(existing)
            session = nil
        }
        formatDescription = nil
        cachedVps = nil
        cachedSps = nil
        cachedPps = nil
        cachedAv1Config = nil
        activeWidth = 0
        activeHeight = 0
    }

    private func decodeOnQueue(
        data: Data,
        width: UInt32,
        height: UInt32,
        ptsUs: UInt64,
        flags: UInt32
    ) {
        let codec = Self.resolveCodec(from: flags)
        let isYuv444 = (flags & UInt32(VX_FRAME_YUV444)) != 0
        let isHdrVivid = (flags & UInt32(VX_FRAME_HDR_VIVID)) != 0
        let isHdr = ((flags & UInt32(VX_FRAME_HDR10)) != 0) || isHdrVivid

        if codec != activeCodec || isYuv444 != activeYuv444 || isHdr != activeHdr {
            teardownOnQueue()
            activeCodec = codec
            activeYuv444 = isYuv444
            activeHdr = isHdr
        }

        switch codec {
        case .hevc:
            decodeHEVCOnQueue(data: data, width: width, height: height, ptsUs: ptsUs, isYuv444: isYuv444, isHdr: isHdr, isHdrVivid: isHdrVivid)
        case .h264:
            decodeH264OnQueue(data: data, width: width, height: height, ptsUs: ptsUs, isYuv444: isYuv444, isHdr: isHdr, isHdrVivid: isHdrVivid)
        case .av1:
            decodeAV1OnQueue(data: data, width: width, height: height, ptsUs: ptsUs, isYuv444: isYuv444, isHdr: isHdr, isHdrVivid: isHdrVivid)
        }
    }

    // MARK: - HEVC Annex-B -> HVCC -> VTDecompressionSession

    private func decodeHEVCOnQueue(
        data: Data,
        width: UInt32,
        height: UInt32,
        ptsUs: UInt64,
        isYuv444: Bool,
        isHdr: Bool,
        isHdrVivid: Bool
    ) {
        let nalus = Self.splitAnnexBNALUs(data)
        guard !nalus.isEmpty else { return }

        var paramSetsChanged = false
        var vclPayload = Data()
        vclPayload.reserveCapacity(data.count + 32)

        for nalu in nalus where !nalu.isEmpty {
            let nalType = (nalu[nalu.startIndex] >> 1) & 0x3F
            switch nalType {
            case 32: // VPS
                let bytes = Data(nalu)
                if cachedVps != bytes {
                    cachedVps = bytes
                    paramSetsChanged = true
                }
            case 33: // SPS
                let bytes = Data(nalu)
                if cachedSps != bytes {
                    cachedSps = bytes
                    paramSetsChanged = true
                }
            case 34: // PPS
                let bytes = Data(nalu)
                if cachedPps != bytes {
                    cachedPps = bytes
                    paramSetsChanged = true
                }
            default:
                Self.appendLengthPrefixedNALU(nalu, into: &vclPayload)
            }
        }

        if paramSetsChanged || formatDescription == nil || session == nil {
            guard let vps = cachedVps, let sps = cachedSps, let pps = cachedPps else {
                requestKeyframeDebounced()
                return
            }
            if !rebuildHEVCSession(vps: vps, sps: sps, pps: pps, isYuv444: isYuv444, isHdr: isHdr) {
                requestKeyframeDebounced()
                return
            }
            activeWidth = width
            activeHeight = height
        }

        guard !vclPayload.isEmpty else { return }
        decodeSampleBufferOnQueue(
            payload: vclPayload,
            ptsUs: ptsUs,
            isYuv444: isYuv444,
            isHdr: isHdr,
            isHdrVivid: isHdrVivid
        )
    }

    private func rebuildHEVCSession(
        vps: Data,
        sps: Data,
        pps: Data,
        isYuv444: Bool,
        isHdr: Bool
    ) -> Bool {
        var newFormatDesc: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBytes { vpsBuf in
            sps.withUnsafeBytes { spsBuf in
                pps.withUnsafeBytes { ppsBuf in
                    guard let vpsPtr = vpsBuf.bindMemory(to: UInt8.self).baseAddress,
                          let spsPtr = spsBuf.bindMemory(to: UInt8.self).baseAddress,
                          let ppsPtr = ppsBuf.bindMemory(to: UInt8.self).baseAddress else {
                        return -1
                    }
                    let pointers: [UnsafePointer<UInt8>] = [vpsPtr, spsPtr, ppsPtr]
                    let sizes: [Int] = [vps.count, sps.count, pps.count]
                    return pointers.withUnsafeBufferPointer { ptrsBuf in
                        sizes.withUnsafeBufferPointer { sizesBuf in
                            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                                allocator: kCFAllocatorDefault,
                                parameterSetCount: 3,
                                parameterSetPointers: ptrsBuf.baseAddress!,
                                parameterSetSizes: sizesBuf.baseAddress!,
                                nalUnitHeaderLength: 4,
                                extensions: nil,
                                formatDescriptionOut: &newFormatDesc
                            )
                        }
                    }
                }
            }
        }

        guard status == noErr, let desc = newFormatDesc else {
            return false
        }
        return installFormatAndSession(desc, isYuv444: isYuv444, isHdr: isHdr)
    }

    // MARK: - H.264 Annex-B -> AVCC -> VTDecompressionSession

    private func decodeH264OnQueue(
        data: Data,
        width: UInt32,
        height: UInt32,
        ptsUs: UInt64,
        isYuv444: Bool,
        isHdr: Bool,
        isHdrVivid: Bool
    ) {
        let nalus = Self.splitAnnexBNALUs(data)
        guard !nalus.isEmpty else { return }

        var paramSetsChanged = false
        var vclPayload = Data()
        vclPayload.reserveCapacity(data.count + 32)

        for nalu in nalus where !nalu.isEmpty {
            let nalType = nalu[nalu.startIndex] & 0x1F
            switch nalType {
            case 7: // SPS
                let bytes = Data(nalu)
                if cachedSps != bytes {
                    cachedSps = bytes
                    paramSetsChanged = true
                }
            case 8: // PPS
                let bytes = Data(nalu)
                if cachedPps != bytes {
                    cachedPps = bytes
                    paramSetsChanged = true
                }
            default:
                Self.appendLengthPrefixedNALU(nalu, into: &vclPayload)
            }
        }

        if paramSetsChanged || formatDescription == nil || session == nil {
            guard let sps = cachedSps, let pps = cachedPps else {
                requestKeyframeDebounced()
                return
            }
            if !rebuildH264Session(sps: sps, pps: pps, isYuv444: isYuv444, isHdr: isHdr) {
                requestKeyframeDebounced()
                return
            }
            activeWidth = width
            activeHeight = height
        }

        guard !vclPayload.isEmpty else { return }
        decodeSampleBufferOnQueue(
            payload: vclPayload,
            ptsUs: ptsUs,
            isYuv444: isYuv444,
            isHdr: isHdr,
            isHdrVivid: isHdrVivid
        )
    }

    private func rebuildH264Session(
        sps: Data,
        pps: Data,
        isYuv444: Bool,
        isHdr: Bool
    ) -> Bool {
        var newFormatDesc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsBuf in
            pps.withUnsafeBytes { ppsBuf in
                guard let spsPtr = spsBuf.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return -1
                }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { ptrsBuf in
                    sizes.withUnsafeBufferPointer { sizesBuf in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: ptrsBuf.baseAddress!,
                            parameterSetSizes: sizesBuf.baseAddress!,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &newFormatDesc
                        )
                    }
                }
            }
        }

        guard status == noErr, let desc = newFormatDesc else {
            return false
        }
        return installFormatAndSession(desc, isYuv444: isYuv444, isHdr: isHdr)
    }

    // MARK: - AV1 OBU -> av1C CMVideoFormatDescription -> VTDecompressionSession

    private func decodeAV1OnQueue(
        data: Data,
        width: UInt32,
        height: UInt32,
        ptsUs: UInt64,
        isYuv444: Bool,
        isHdr: Bool,
        isHdrVivid: Bool
    ) {
        guard !data.isEmpty else { return }

        if let seqObu = Self.extractAV1SequenceHeaderOBU(from: data) {
            let av1C = Self.buildAV1CodecConfigurationRecord(
                seqHeaderObu: seqObu,
                isYuv444: isYuv444,
                isHdr: isHdr
            )
            if cachedAv1Config != av1C || formatDescription == nil || session == nil ||
                width != activeWidth || height != activeHeight {
                cachedAv1Config = av1C
                let w = max(Int32(320), Int32(width))
                let h = max(Int32(240), Int32(height))
                var extensions: [String: Any] = [
                    kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String: [
                        "av1C": av1C as CFData
                    ]
                ]
                if isHdr {
                    extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_ITU_R_2020
                    extensions[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
                    extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
                }
                var newDesc: CMVideoFormatDescription?
                let st = CMVideoFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    codecType: kCMVideoCodecType_AV1,
                    width: w,
                    height: h,
                    extensions: extensions as CFDictionary,
                    formatDescriptionOut: &newDesc
                )
                if st == noErr, let desc = newDesc,
                   installFormatAndSession(desc, isYuv444: isYuv444, isHdr: isHdr) {
                    activeWidth = width
                    activeHeight = height
                } else {
                    requestKeyframeDebounced()
                    return
                }
            }
        }

        guard formatDescription != nil, session != nil else {
            requestKeyframeDebounced()
            return
        }

        decodeSampleBufferOnQueue(
            payload: data,
            ptsUs: ptsUs,
            isYuv444: isYuv444,
            isHdr: isHdr,
            isHdrVivid: isHdrVivid
        )
    }

    // MARK: - Session Management & Zero-Copy Sample Decode

    private func installFormatAndSession(
        _ newDesc: CMVideoFormatDescription,
        isYuv444: Bool,
        isHdr: Bool
    ) -> Bool {
        if let existing = session,
           VTDecompressionSessionCanAcceptFormatDescription(existing, formatDescription: newDesc) {
            formatDescription = newDesc
            return true
        }

        if let existing = session {
            VTDecompressionSessionWaitForAsynchronousFrames(existing)
            VTDecompressionSessionInvalidate(existing)
            session = nil
        }

        let decoderSpec: [String: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: kCFBooleanTrue!
        ]

        let preferredPixelFormat: OSType
        if isHdr && isYuv444 {
            preferredPixelFormat = kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        } else if isHdr {
            preferredPixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        } else if isYuv444 {
            preferredPixelFormat = kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
        } else {
            preferredPixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }

        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: { refcon, sourceFrameRefcon, status, infoFlags, imageBuffer, _, _ in
                guard let sourceRef = sourceFrameRefcon else { return }
                let ctx = Unmanaged<DecodeFrameContext>.fromOpaque(sourceRef).takeRetainedValue()
                guard let decoderRef = refcon else { return }
                let decoder = Unmanaged<VideoToolboxDecoder>.fromOpaque(decoderRef).takeUnretainedValue()

                guard status == noErr,
                      !infoFlags.contains(.frameDropped),
                      let pixelBuffer = imageBuffer else {
                    return
                }
                decoder.handleDecodedPixelBuffer(pixelBuffer, context: ctx)
            },
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )

        let explicitAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: preferredPixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: kCFBooleanTrue!,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]

        var newSession: VTDecompressionSession?
        var status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: newDesc,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: explicitAttrs as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &newSession
        )

        if status != noErr || newSession == nil {
            // Fallback: let VideoToolbox pick the optimal Metal-compatible IOSurface pixel format.
            let autoAttrs: [String: Any] = [
                kCVPixelBufferMetalCompatibilityKey as String: kCFBooleanTrue!,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
            status = VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                formatDescription: newDesc,
                decoderSpecification: decoderSpec as CFDictionary,
                imageBufferAttributes: autoAttrs as CFDictionary,
                outputCallback: &callbackRecord,
                decompressionSessionOut: &newSession
            )
        }

        guard status == noErr, let validSession = newSession else {
            return false
        }

        VTSessionSetProperty(validSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        self.formatDescription = newDesc
        self.session = validSession
        return true
    }

    private func decodeSampleBufferOnQueue(
        payload: Data,
        ptsUs: UInt64,
        isYuv444: Bool,
        isHdr: Bool,
        isHdrVivid: Bool
    ) {
        guard let session = session, let formatDesc = formatDescription else {
            requestKeyframeDebounced()
            return
        }

        let byteCount = payload.count
        guard byteCount > 0 else { return }

        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let validBlock = blockBuffer else {
            return
        }

        let replaceStatus = payload.withUnsafeBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: validBlock,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else {
            return
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(ptsUs), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = byteCount
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: validBlock,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let validSample = sampleBuffer else {
            return
        }

        let ctx = DecodeFrameContext(
            startSeconds: CACurrentMediaTime(),
            ptsUs: ptsUs,
            isYuv444: isYuv444,
            isHdr: isHdr,
            isHdrVivid: isHdrVivid
        )
        let refcon = Unmanaged.passRetained(ctx).toOpaque()

        var infoFlags = VTDecodeInfoFlags()
        // Use 1xRealTimePlayback synchronously on dedicated serial decode queue: zero reorder queue latency.
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: validSample,
            flags: [._1xRealTimePlayback],
            frameRefcon: refcon,
            infoFlagsOut: &infoFlags
        )

        if decodeStatus != noErr {
            Unmanaged<DecodeFrameContext>.fromOpaque(refcon).release()
            requestKeyframeDebounced()
        }
    }

    private func handleDecodedPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        context: DecodeFrameContext
    ) {
        let decodeMs = Float(max(0.0, (CACurrentMediaTime() - context.startSeconds) * 1000.0))

        stateLock.lock()
        let engine = enginePtr
        let handler = onDecodedFrame
        stateLock.unlock()

        if let engine = engine {
            vx_client_report_decode_latency(engine, decodeMs)
        }

        let width = UInt32(CVPixelBufferGetWidth(pixelBuffer))
        let height = UInt32(CVPixelBufferGetHeight(pixelBuffer))

        let decoded = DecodedVideoFrame(
            pixelBuffer: pixelBuffer,
            width: width,
            height: height,
            ptsUs: context.ptsUs,
            isYuv444: context.isYuv444,
            isHdr: context.isHdr,
            isHdrVivid: context.isHdrVivid,
            decodeLatencyMs: decodeMs
        )
        handler?(decoded)
    }

    private func requestKeyframeDebounced() {
        let now = CACurrentMediaTime()
        stateLock.lock()
        if now - lastPliRequestSeconds < 0.25 {
            stateLock.unlock()
            return
        }
        lastPliRequestSeconds = now
        let engine = enginePtr
        let handler = onRequestKeyframe
        stateLock.unlock()

        if let engine = engine {
            _ = vx_client_request_keyframe(engine)
        }
        handler?()
    }

    // MARK: - Bitstream Helpers

    private static func resolveCodec(from flags: UInt32) -> VeloxVideoCodec {
        if (flags & UInt32(VX_CODEC_AV1)) != 0 {
            return .av1
        }
        if (flags & UInt32(VX_CODEC_H264)) != 0 {
            return .h264
        }
        return .hevc
    }

    private static func splitAnnexBNALUs(_ data: Data) -> [Data.SubSequence] {
        var result: [Data.SubSequence] = []
        let count = data.count
        guard count >= 4 else { return result }

        data.withUnsafeBytes { rawBuf in
            guard let bytes = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            var i = 0
            var currentStart: Int? = nil

            while i < count {
                var startCodeLen = 0
                if i + 3 < count &&
                    bytes[i] == 0x00 && bytes[i + 1] == 0x00 &&
                    bytes[i + 2] == 0x00 && bytes[i + 3] == 0x01 {
                    startCodeLen = 4
                } else if i + 2 < count &&
                    bytes[i] == 0x00 && bytes[i + 1] == 0x00 && bytes[i + 2] == 0x01 {
                    startCodeLen = 3
                }

                if startCodeLen > 0 {
                    if let start = currentStart, start < i {
                        let rangeStart = data.index(data.startIndex, offsetBy: start)
                        let rangeEnd = data.index(data.startIndex, offsetBy: i)
                        result.append(data[rangeStart..<rangeEnd])
                    }
                    i += startCodeLen
                    currentStart = i
                } else {
                    i += 1
                }
            }

            if let start = currentStart, start < count {
                let rangeStart = data.index(data.startIndex, offsetBy: start)
                result.append(data[rangeStart..<data.endIndex])
            }
        }
        return result
    }

    private static func appendLengthPrefixedNALU(_ nalu: Data.SubSequence, into out: inout Data) {
        var lenBE = UInt32(nalu.count).bigEndian
        withUnsafeBytes(of: &lenBE) { out.append(contentsOf: $0) }
        out.append(nalu)
    }

    /// Scans an AV1 frame for a Sequence Header OBU (`obu_type == 1`).
    private static func extractAV1SequenceHeaderOBU(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        var offset = 0
        let count = bytes.count

        while offset < count {
            let obuStart = offset
            let header = bytes[offset]
            offset += 1

            let obuType = (header >> 3) & 0x0F
            let hasExtension = (header & 0x04) != 0
            let hasSizeField = (header & 0x02) != 0

            if hasExtension {
                guard offset < count else { break }
                offset += 1
            }

            let payloadSize: Int
            if hasSizeField {
                var value = 0
                var shift = 0
                var valid = false
                for _ in 0..<8 {
                    guard offset < count else { break }
                    let byte = bytes[offset]
                    offset += 1
                    value |= Int(byte & 0x7F) << shift
                    if (byte & 0x80) == 0 {
                        valid = true
                        break
                    }
                    shift += 7
                }
                guard valid else { break }
                payloadSize = value
            } else {
                payloadSize = count - offset
            }

            let obuEnd = offset + payloadSize
            guard obuEnd <= count else { break }

            if obuType == 1 {
                return Data(bytes[obuStart..<obuEnd])
            }
            offset = obuEnd
        }
        return nil
    }

    /// Constructs an ISO/IEC 14496-15 `av1C` codec configuration record from a Sequence Header OBU.
    private static func buildAV1CodecConfigurationRecord(
        seqHeaderObu: Data,
        isYuv444: Bool,
        isHdr: Bool
    ) -> Data {
        let seqProfile: UInt8 = isYuv444 ? 1 : 0
        let seqLevelIdx0: UInt8 = 13 // Level 5.1 (4K@120 capable)
        let highBitDepth: UInt8 = isHdr ? 1 : 0
        let chromaSubsamplingX: UInt8 = isYuv444 ? 0 : 1
        let chromaSubsamplingY: UInt8 = isYuv444 ? 0 : 1

        var av1C = Data(capacity: 4 + seqHeaderObu.count)
        av1C.append(0x81) // marker=1, version=1
        av1C.append((seqProfile << 5) | (seqLevelIdx0 & 0x1F))
        let byte2: UInt8 = (highBitDepth << 6) | (chromaSubsamplingX << 3) | (chromaSubsamplingY << 2)
        av1C.append(byte2)
        av1C.append(0x00) // initial_presentation_delay_present = 0
        av1C.append(seqHeaderObu)
        return av1C
    }
}
