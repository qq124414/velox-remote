import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import Metal
import MetalKit
import QuartzCore
import simd
import UniformTypeIdentifiers

public enum StreamCaptureOutputError: LocalizedError {
    case noVideoFrameAvailable
    case pngEncodingFailed
    case alreadyRecording
    case notRecording
    case writerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noVideoFrameAvailable:
            return "No decoded video frame available yet."
        case .pngEncodingFailed:
            return "Failed to encode decoded frame to PNG."
        case .alreadyRecording:
            return "Stream recording is already active."
        case .notRecording:
            return "No stream recording is currently active."
        case .writerFailed(let msg):
            return "AVAssetWriter failed: \(msg)"
        }
    }
}

/// Asynchronous hardware-accelerated `AVAssetWriter` MP4 recorder for live remote streams
/// (accepts decoded zero-copy `CVPixelBuffer` video frames + optional 48 kHz stereo Float32 PCM audio).
public final class StreamRecorder: @unchecked Sendable {
    private let writerQueue = DispatchQueue(
        label: "com.veloxremote.media.recorder",
        qos: .utility
    )
    private let lock = NSLock()

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var audioFormatDescription: CMAudioFormatDescription?
    private var outputURL: URL?
    private var recording: Bool = false
    private var sessionStarted: Bool = false
    private var startWallTime: Double = 0
    private var lastVideoPtsSeconds: Double = -1.0
    private var lastAudioPtsSeconds: Double = -1.0

    public init() {}

    public var isRecording: Bool {
        lock.withLock { recording }
    }

    public var activeRecordingURL: URL? {
        lock.withLock { outputURL }
    }

    public var recordingDurationSeconds: TimeInterval {
        lock.withLock {
            guard recording, startWallTime > 0 else { return 0 }
            return max(0, CACurrentMediaTime() - startWallTime)
        }
    }

    public func start(width: Int, height: Int, to customURL: URL? = nil) throws -> URL {
        let already = lock.withLock { recording }
        if already {
            throw StreamCaptureOutputError.alreadyRecording
        }

        let destinationURL = try customURL ?? Self.makeDefaultRecordingURL()
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try? FileManager.default.removeItem(at: destinationURL)
        }

        let evenW = max(320, width & ~1)
        let evenH = max(240, height & ~1)

        let assetWriter: AVAssetWriter
        do {
            assetWriter = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)
        } catch {
            throw StreamCaptureOutputError.writerFailed(error.localizedDescription)
        }

        let bitrate = max(8_000_000, min(60_000_000, evenW * evenH * 8))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: evenW,
            AVVideoHeightKey: evenH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        let sourcePixelAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: evenW,
            kCVPixelBufferHeightKey as String: evenH,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: sourcePixelAttrs
        )

        guard assetWriter.canAdd(vInput) else {
            throw StreamCaptureOutputError.writerFailed("Cannot add HEVC video input to MP4 AVAssetWriter")
        }
        assetWriter.add(vInput)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ]
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        aInput.expectsMediaDataInRealTime = true
        var validAudioInput: AVAssetWriterInput? = nil
        if assetWriter.canAdd(aInput) {
            assetWriter.add(aInput)
            validAudioInput = aInput
        }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var audioFmtDesc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &audioFmtDesc
        )

        guard assetWriter.startWriting() else {
            let reason = assetWriter.error?.localizedDescription ?? "startWriting returned false"
            throw StreamCaptureOutputError.writerFailed(reason)
        }

        let now = CACurrentMediaTime()
        lock.withLock {
            writer = assetWriter
            videoInput = vInput
            pixelBufferAdaptor = adaptor
            audioInput = validAudioInput
            audioFormatDescription = audioFmtDesc
            outputURL = destinationURL
            recording = true
            sessionStarted = false
            startWallTime = now
            lastVideoPtsSeconds = -1.0
            lastAudioPtsSeconds = -1.0
        }

        return destinationURL
    }

    public func appendVideoFrame(_ frame: DecodedVideoFrame) {
        let isRec = lock.withLock { recording }
        guard isRec else { return }

        let now = CACurrentMediaTime()
        let pixelBuffer = frame.pixelBuffer

        writerQueue.async { [weak self] in
            guard let self = self else { return }
            let state = self.lock.withLock {
                (self.recording, self.writer, self.videoInput, self.pixelBufferAdaptor, self.sessionStarted, self.startWallTime, self.lastVideoPtsSeconds)
            }
            guard state.0,
                  let writer = state.1,
                  let vInput = state.2,
                  let adaptor = state.3,
                  writer.status == .writing,
                  vInput.isReadyForMoreMediaData else {
                return
            }

            var relSec = max(0.0, now - state.5)
            if relSec <= state.6 {
                relSec = state.6 + 0.001
            }
            let pts = CMTime(seconds: relSec, preferredTimescale: 600_000)

            if !state.4 {
                writer.startSession(atSourceTime: pts)
                self.lock.withLock {
                    self.sessionStarted = true
                }
            }

            if adaptor.append(pixelBuffer, withPresentationTime: pts) {
                self.lock.withLock {
                    self.lastVideoPtsSeconds = relSec
                }
            }
        }
    }

    public func appendAudioPCM(_ interleavedStereoFloat32: UnsafePointer<Float>, floatCount: Int) {
        guard floatCount >= 2 else { return }
        let isRec = lock.withLock { recording && sessionStarted }
        guard isRec else { return }

        let byteCount = floatCount * MemoryLayout<Float>.size
        let pcmData = Data(bytes: interleavedStereoFloat32, count: byteCount)
        let frameCount = floatCount / 2
        let now = CACurrentMediaTime()

        writerQueue.async { [weak self] in
            guard let self = self else { return }
            let state = self.lock.withLock {
                (self.recording, self.writer, self.audioInput, self.audioFormatDescription, self.sessionStarted, self.startWallTime, self.lastAudioPtsSeconds)
            }
            guard state.0,
                  state.4,
                  let writer = state.1,
                  let aInput = state.2,
                  let fmtDesc = state.3,
                  writer.status == .writing,
                  aInput.isReadyForMoreMediaData else {
                return
            }

            var relSec = max(0.0, now - state.5)
            if relSec <= state.6 {
                relSec = state.6 + (Double(frameCount) / 48_000.0)
            }
            let pts = CMTime(seconds: relSec, preferredTimescale: 48_000)

            var blockBuf: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: 0,
                blockBufferOut: &blockBuf
            ) == kCMBlockBufferNoErr, let validBlock = blockBuf else {
                return
            }

            let copyOk: OSStatus = pcmData.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return -1 }
                return CMBlockBufferReplaceDataBytes(
                    with: base,
                    blockBuffer: validBlock,
                    offsetIntoDestination: 0,
                    dataLength: byteCount
                )
            }
            guard copyOk == kCMBlockBufferNoErr else { return }

            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: 48_000),
                presentationTimeStamp: pts,
                decodeTimeStamp: .invalid
            )
            var sampleSize: Int = 8
            var sampleBuf: CMSampleBuffer?
            guard CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: validBlock,
                formatDescription: fmtDesc,
                sampleCount: frameCount,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 1,
                sampleSizeArray: &sampleSize,
                sampleBufferOut: &sampleBuf
            ) == noErr, let validSample = sampleBuf else {
                return
            }

            if aInput.append(validSample) {
                self.lock.withLock {
                    self.lastAudioPtsSeconds = relSec
                }
            }
        }
    }

    public func stop() async throws -> URL {
        let snapshot: (
            wasRecording: Bool,
            writer: AVAssetWriter?,
            vInput: AVAssetWriterInput?,
            aInput: AVAssetWriterInput?,
            url: URL?,
            didStartSession: Bool
        ) = lock.withLock {
            let s = (recording, writer, videoInput, audioInput, outputURL, sessionStarted)
            recording = false
            writer = nil
            videoInput = nil
            pixelBufferAdaptor = nil
            audioInput = nil
            audioFormatDescription = nil
            outputURL = nil
            sessionStarted = false
            startWallTime = 0
            return s
        }

        guard snapshot.wasRecording, let assetWriter = snapshot.writer, let url = snapshot.url else {
            throw StreamCaptureOutputError.notRecording
        }

        struct FinishBox: @unchecked Sendable {
            let vInput: AVAssetWriterInput?
            let aInput: AVAssetWriterInput?
        }
        let finishBox = FinishBox(vInput: snapshot.vInput, aInput: snapshot.aInput)

        // Drain pending frame writes on writerQueue before finishing.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerQueue.async {
                finishBox.vInput?.markAsFinished()
                finishBox.aInput?.markAsFinished()
                continuation.resume()
            }
        }

        if !snapshot.didStartSession {
            assetWriter.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw StreamCaptureOutputError.noVideoFrameAvailable
        }

        await assetWriter.finishWriting()
        if assetWriter.status == .failed {
            let msg = assetWriter.error?.localizedDescription ?? "Unknown AVAssetWriter finish error"
            throw StreamCaptureOutputError.writerFailed(msg)
        }
        return url
    }

    public static func makeDefaultRecordingURL() throws -> URL {
        let moviesDir = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        let folder = moviesDir.appendingPathComponent("VeloxRemote", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Self.timestampString()
        return folder.appendingPathComponent("Velox_\(stamp).mp4")
    }

    public static func makeDefaultScreenshotURL() throws -> URL {
        let picsDir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        let folder = picsDir.appendingPathComponent("VeloxRemote", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Self.timestampString()
        return folder.appendingPathComponent("Velox_\(stamp).png")
    }

    private static func timestampString() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd_HHmmss"
        return df.string(from: Date())
    }
}

private struct VideoUniforms {
    var scale: SIMD2<Float>
    var offset: SIMD2<Float>
    var colorSpace: UInt32
    var fullRange: UInt32
    var is10Bit: UInt32
    var edrHeadroom: Float
    var targetLinear: UInt32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
    var pad2: UInt32 = 0
}

private struct CursorUniforms {
    var originNDC: SIMD2<Float>
    var sizeNDC: SIMD2<Float>
    var opacity: Float
    var targetLinear: UInt32
    var pad: SIMD2<Float> = .zero
}

private struct CursorRenderState {
    var normX: Float = 0.5
    var normY: Float = 0.5
    var visible: Bool = false
    var shapeHash: UInt64 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var hotX: UInt32 = 0
    var hotY: UInt32 = 0
}

private struct CachedCursorTexture {
    let texture: MTLTexture
    let width: UInt32
    let height: UInt32
    var lastUsedTick: UInt64
}

/// Zero-copy Metal + `CVMetalTextureCache` stream renderer supporting:
/// - BT.709 NV12 SDR, YUV 4:4:4 crisp text, and BT.2020 PQ HDR10 / EDR (`wantsExtendedDynamicRangeContent`)
/// - Unlocked low-latency presentation (`displaySyncEnabled = false`, `maximumDrawableCount = 2`)
/// - Separated hardware cursor quad overlay cached by `shape_hash` and rendered at local ProMotion refresh rate.
public final class MetalStreamRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    public let device: MTLDevice
    public let supportsEDR: Bool

    private let commandQueue: MTLCommandQueue
    private let ciContext: CIContext
    private let streamRecorder = StreamRecorder()
    private var textureCache: CVMetalTextureCache?

    private let biPlanarSDRPipeline: MTLRenderPipelineState
    private let biPlanarHDRPipeline: MTLRenderPipelineState
    private let bgraSDRPipeline: MTLRenderPipelineState
    private let bgraHDRPipeline: MTLRenderPipelineState
    private let cursorSDRPipeline: MTLRenderPipelineState
    private let cursorHDRPipeline: MTLRenderPipelineState

    private let stateLock = NSLock()
    private var latestFrame: DecodedVideoFrame?
    private var currentVideoSize: CGSize = .zero
    private var cursorState = CursorRenderState()
    private var cursorTextures: [UInt64: CachedCursorTexture] = [:]
    private var cursorTick: UInt64 = 0
    private var hdrModeActive: Bool = false
    private var renderFrameCounter: UInt64 = 0
    private var lastDrawableSize: CGSize = CGSize(width: 1920, height: 1080)

    private weak var attachedView: MTKView?

    /// Optional callback invoked on the main queue whenever incoming video dimensions or HDR/4:4:4 state change.
    public var onVideoFormatChanged: ((_ width: UInt32, _ height: UInt32, _ isYuv444: Bool, _ isHdr: Bool) -> Void)?

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let mtlDevice = device,
              let queue = mtlDevice.makeCommandQueue() else {
            return nil
        }

        self.device = mtlDevice
        self.commandQueue = queue
        self.ciContext = CIContext(mtlDevice: mtlDevice, options: [.cacheIntermediates: false])
        self.supportsEDR = NSScreen.screens.contains {
            $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.0
        }

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, mtlDevice, nil, &cache) == kCVReturnSuccess,
              let validCache = cache else {
            return nil
        }
        self.textureCache = validCache

        // Compile embedded MSL source at runtime (exact mirror of Render/Shaders.metal)
        // so SwiftPM builds cleanly without Xcode's offline `xcrun metal` toolchain.
        let compileOptions = MTLCompileOptions()
        if #available(macOS 15.0, *) {
            compileOptions.mathMode = .fast
        } else {
            compileOptions.fastMathEnabled = true
        }
        guard let library = try? mtlDevice.makeLibrary(source: Self.embeddedMetalShaderSource, options: compileOptions),
              let videoVert = library.makeFunction(name: "videoVertexShader"),
              let biPlanarFrag = library.makeFunction(name: "videoFragmentBiPlanar"),
              let bgraFrag = library.makeFunction(name: "videoFragmentBGRA"),
              let cursorVert = library.makeFunction(name: "cursorVertexShader"),
              let cursorFrag = library.makeFunction(name: "cursorFragmentShader") else {
            return nil
        }

        do {
            self.biPlanarSDRPipeline = try Self.makePipeline(
                device: mtlDevice, vertex: videoVert, fragment: biPlanarFrag,
                pixelFormat: .bgra8Unorm, blending: false
            )
            self.biPlanarHDRPipeline = try Self.makePipeline(
                device: mtlDevice, vertex: videoVert, fragment: biPlanarFrag,
                pixelFormat: .rgba16Float, blending: false
            )
            self.bgraSDRPipeline = try Self.makePipeline(
                device: mtlDevice, vertex: videoVert, fragment: bgraFrag,
                pixelFormat: .bgra8Unorm, blending: false
            )
            self.bgraHDRPipeline = try Self.makePipeline(
                device: mtlDevice, vertex: videoVert, fragment: bgraFrag,
                pixelFormat: .rgba16Float, blending: false
            )
            self.cursorSDRPipeline = try Self.makePipeline(
                device: mtlDevice, vertex: cursorVert, fragment: cursorFrag,
                pixelFormat: .bgra8Unorm, blending: true
            )
            self.cursorHDRPipeline = try Self.makePipeline(
                device: mtlDevice, vertex: cursorVert, fragment: cursorFrag,
                pixelFormat: .rgba16Float, blending: true
            )
        } catch {
            return nil
        }

        super.init()
    }

    /// Configures an `MTKView` and its backing `CAMetalLayer` for ultra-low-latency zero-copy presentation.
    public func attach(to view: MTKView) {
        attachedView = view
        view.device = device
        view.delegate = self
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0.043, green: 0.055, blue: 0.078, alpha: 1.0) // #0B0E14
        view.colorPixelFormat = hdrModeActive ? .rgba16Float : .bgra8Unorm
        view.enableSetNeedsDisplay = false
        view.isPaused = false

        let screenMaxHz = view.window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 120
        view.preferredFramesPerSecond = max(60, min(240, screenMaxHz))

        configureMetalLayer(on: view, hdr: hdrModeActive)
    }

    /// Detaches from the current `MTKView` cleanly.
    public func detach() {
        if let view = attachedView, view.delegate === self {
            view.delegate = nil
        }
        attachedView = nil
    }

    /// Clears the current video frame and cursor state (e.g. on disconnect).
    public func reset() {
        stateLock.lock()
        latestFrame = nil
        currentVideoSize = .zero
        cursorState.visible = false
        let wasHdr = hdrModeActive
        hdrModeActive = false
        stateLock.unlock()

        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }

        if wasHdr {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let view = self.attachedView else { return }
                self.configureMetalLayer(on: view, hdr: false)
            }
        }
    }

    /// Hands off a newly decoded zero-copy `CVPixelBuffer` for immediate rendering.
    public func submitDecodedFrame(_ frame: DecodedVideoFrame) {
        var formatChanged = false
        var switchHdrTo: Bool? = nil

        stateLock.lock()
        let prev = latestFrame
        latestFrame = frame
        currentVideoSize = CGSize(width: CGFloat(frame.width), height: CGFloat(frame.height))
        if prev == nil ||
            prev?.width != frame.width ||
            prev?.height != frame.height ||
            prev?.isYuv444 != frame.isYuv444 ||
            prev?.isHdr != frame.isHdr {
            formatChanged = true
        }
        if frame.isHdr != hdrModeActive {
            hdrModeActive = frame.isHdr
            switchHdrTo = frame.isHdr
        }
        let cb = onVideoFormatChanged
        stateLock.unlock()

        streamRecorder.appendVideoFrame(frame)

        if let targetHdr = switchHdrTo {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let view = self.attachedView else { return }
                self.configureMetalLayer(on: view, hdr: targetHdr)
            }
        }

        if formatChanged, let cb = cb {
            DispatchQueue.main.async {
                cb(frame.width, frame.height, frame.isYuv444, frame.isHdr)
            }
        }
    }

    /// Updates hardware cursor overlay coordinates and uploads/caches the BGRA shape bitmap when `shapeHash` changes.
    public func updateCursor(
        normX: Float,
        normY: Float,
        visible: Bool,
        shapeHash: UInt64,
        width: UInt32,
        height: UInt32,
        hotX: UInt32,
        hotY: UInt32,
        bgraPointer: UnsafePointer<UInt8>?,
        bgraLength: Int
    ) {
        var uploadedTexture: MTLTexture? = nil
        if shapeHash != 0,
           let ptr = bgraPointer,
           width > 0, height > 0, width <= 256, height <= 256,
           bgraLength >= Int(width) * Int(height) * 4 {
            stateLock.lock()
            let alreadyCached = cursorTextures[shapeHash] != nil
            stateLock.unlock()

            if !alreadyCached {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm,
                    width: Int(width),
                    height: Int(height),
                    mipmapped: false
                )
                desc.usage = [.shaderRead]
                desc.storageMode = .shared
                if let tex = device.makeTexture(descriptor: desc) {
                    let bytesPerRow = Int(width) * 4
                    tex.replace(
                        region: MTLRegionMake2D(0, 0, Int(width), Int(height)),
                        mipmapLevel: 0,
                        withBytes: ptr,
                        bytesPerRow: bytesPerRow
                    )
                    uploadedTexture = tex
                }
            }
        }

        stateLock.lock()
        cursorTick &+= 1
        cursorState.normX = max(0.0, min(1.0, normX))
        cursorState.normY = max(0.0, min(1.0, normY))
        cursorState.visible = visible
        if shapeHash != 0 {
            cursorState.shapeHash = shapeHash
            if width > 0 && height > 0 {
                cursorState.width = width
                cursorState.height = height
                cursorState.hotX = hotX
                cursorState.hotY = hotY
            }
            if let tex = uploadedTexture {
                cursorTextures[shapeHash] = CachedCursorTexture(
                    texture: tex,
                    width: width,
                    height: height,
                    lastUsedTick: cursorTick
                )
                if cursorTextures.count > 64,
                   let oldestKey = cursorTextures.min(by: { $0.value.lastUsedTick < $1.value.lastUsedTick })?.key {
                    cursorTextures.removeValue(forKey: oldestKey)
                }
            } else if var existing = cursorTextures[shapeHash] {
                existing.lastUsedTick = cursorTick
                cursorTextures[shapeHash] = existing
            }
        }
        stateLock.unlock()
    }

    /// Renders the latest decoded zero-copy `CVPixelBuffer` to lossless PNG bytes via GPU `CIContext`.
    public func captureScreenshotPNGData() -> Data? {
        let frame: DecodedVideoFrame? = stateLock.withLock { latestFrame }
        guard let frame = frame else { return nil }

        let ciImage = CIImage(cvPixelBuffer: frame.pixelBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let targetColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let cgImage = ciContext.createCGImage(
            ciImage,
            from: extent,
            format: .RGBA8,
            colorSpace: targetColorSpace
        ) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return mutableData as Data
    }

    /// Captures a one-tap lossless PNG screenshot of the live remote stream to disk.
    /// Defaults to `~/Pictures/VeloxRemote/Velox_YYYYMMDD_HHmmss.png`.
    public func captureScreenshotPNG(to customURL: URL? = nil) throws -> URL {
        guard let pngData = captureScreenshotPNGData() else {
            throw StreamCaptureOutputError.noVideoFrameAvailable
        }
        let targetURL = try customURL ?? StreamRecorder.makeDefaultScreenshotURL()
        try pngData.write(to: targetURL, options: .atomic)
        return targetURL
    }

    public var isRecording: Bool {
        streamRecorder.isRecording
    }

    public var activeRecordingURL: URL? {
        streamRecorder.activeRecordingURL
    }

    public var recordingDurationSeconds: TimeInterval {
        streamRecorder.recordingDurationSeconds
    }

    /// Starts hardware `AVAssetWriter` MP4 recording of incoming decoded video & audio.
    /// Defaults to `~/Movies/VeloxRemote/Velox_YYYYMMDD_HHmmss.mp4`.
    public func startRecording(to customURL: URL? = nil) throws -> URL {
        let size = stateLock.withLock { currentVideoSize }
        let w = size.width >= 320 ? Int(size.width) : 1920
        let h = size.height >= 240 ? Int(size.height) : 1080
        return try streamRecorder.start(width: w, height: h, to: customURL)
    }

    /// Stops active MP4 recording cleanly and returns the finalized `.mp4` URL.
    public func stopRecording() async throws -> URL {
        try await streamRecorder.stop()
    }

    /// Feeds decoded 48 kHz stereo Float32 PCM audio into active MP4 recording if recording is running.
    public func appendRecordingAudioPCM(_ interleavedStereoFloat32: UnsafePointer<Float>, floatCount: Int) {
        streamRecorder.appendAudioPCM(interleavedStereoFloat32, floatCount: floatCount)
    }

    /// Returns the aspect-fit remote video rect inside `viewSize` (points or pixels),
    /// enabling exact mouse pointer coordinate mapping inside letterboxed/pillarboxed views.
    public func videoContentRect(in viewSize: CGSize) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else {
            return .zero
        }
        stateLock.lock()
        let vSize = currentVideoSize
        stateLock.unlock()

        guard vSize.width > 0, vSize.height > 0 else {
            return CGRect(origin: .zero, size: viewSize)
        }

        let videoAspect = vSize.width / vSize.height
        let viewAspect = viewSize.width / viewSize.height

        if videoAspect > viewAspect {
            let h = viewSize.width / videoAspect
            return CGRect(x: 0, y: (viewSize.height - h) * 0.5, width: viewSize.width, height: h)
        } else {
            let w = viewSize.height * videoAspect
            return CGRect(x: (viewSize.width - w) * 0.5, y: 0, width: w, height: viewSize.height)
        }
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        stateLock.lock()
        lastDrawableSize = size
        stateLock.unlock()
    }

    public func draw(in view: MTKView) {
        guard let renderPassDesc = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDesc) else {
            return
        }

        stateLock.lock()
        let frame = latestFrame
        let cursor = cursorState
        let cursorTexEntry = cursor.shapeHash != 0 ? cursorTextures[cursor.shapeHash] : nil
        renderFrameCounter &+= 1
        let shouldFlushCache = (renderFrameCounter % 120) == 0
        stateLock.unlock()

        let drawableW = max(1.0, Float(view.drawableSize.width))
        let drawableH = max(1.0, Float(view.drawableSize.height))
        let isLinearTarget = (view.colorPixelFormat == .rgba16Float)
        let headroom = Float(
            view.window?.screen?.maximumExtendedDynamicRangeColorComponentValue
            ?? NSScreen.main?.maximumExtendedDynamicRangeColorComponentValue
            ?? 1.0
        )

        var retainedCVTextures: [CVMetalTexture] = []
        var videoScale = SIMD2<Float>(1.0, 1.0)

        if let frame = frame, let cache = textureCache {
            let pixelBuffer = frame.pixelBuffer
            let vidW = max(1.0, Float(frame.width))
            let vidH = max(1.0, Float(frame.height))
            let videoAspect = vidW / vidH
            let viewAspect = drawableW / drawableH

            if videoAspect > viewAspect {
                videoScale = SIMD2<Float>(1.0, viewAspect / videoAspect)
            } else {
                videoScale = SIMD2<Float>(videoAspect / viewAspect, 1.0)
            }

            let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
            let isFullRange = Self.isFullRangePixelFormat(pixelFormat)
            let is10Bit = Self.is10BitPixelFormat(pixelFormat)
            let isPlanar = CVPixelBufferIsPlanar(pixelBuffer) && CVPixelBufferGetPlaneCount(pixelBuffer) >= 2

            var uniforms = VideoUniforms(
                scale: videoScale,
                offset: .zero,
                colorSpace: frame.isHdr ? 1 : 0,
                fullRange: isFullRange ? 1 : 0,
                is10Bit: is10Bit ? 1 : 0,
                edrHeadroom: max(1.0, headroom),
                targetLinear: isLinearTarget ? 1 : 0
            )

            if isPlanar {
                let lumaFmt: MTLPixelFormat = is10Bit ? .r16Unorm : .r8Unorm
                let chromaFmt: MTLPixelFormat = is10Bit ? .rg16Unorm : .rg8Unorm

                let lumaW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
                let lumaH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
                let chromaW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
                let chromaH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

                var cvLuma: CVMetalTexture?
                var cvChroma: CVMetalTexture?

                let st0 = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    pixelBuffer,
                    nil,
                    lumaFmt,
                    lumaW,
                    lumaH,
                    0,
                    &cvLuma
                )
                let st1 = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    pixelBuffer,
                    nil,
                    chromaFmt,
                    chromaW,
                    chromaH,
                    1,
                    &cvChroma
                )

                if st0 == kCVReturnSuccess, st1 == kCVReturnSuccess,
                   let lumaRef = cvLuma, let chromaRef = cvChroma,
                   let lumaTex = CVMetalTextureGetTexture(lumaRef),
                   let chromaTex = CVMetalTextureGetTexture(chromaRef) {
                    retainedCVTextures.append(lumaRef)
                    retainedCVTextures.append(chromaRef)

                    encoder.setRenderPipelineState(isLinearTarget ? biPlanarHDRPipeline : biPlanarSDRPipeline)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<VideoUniforms>.stride, index: 0)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<VideoUniforms>.stride, index: 0)
                    encoder.setFragmentTexture(lumaTex, index: 0)
                    encoder.setFragmentTexture(chromaTex, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
            } else {
                var cvBGRA: CVMetalTexture?
                let st = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    pixelBuffer,
                    nil,
                    .bgra8Unorm,
                    CVPixelBufferGetWidth(pixelBuffer),
                    CVPixelBufferGetHeight(pixelBuffer),
                    0,
                    &cvBGRA
                )
                if st == kCVReturnSuccess,
                   let bgraRef = cvBGRA,
                   let bgraTex = CVMetalTextureGetTexture(bgraRef) {
                    retainedCVTextures.append(bgraRef)
                    encoder.setRenderPipelineState(isLinearTarget ? bgraHDRPipeline : bgraSDRPipeline)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<VideoUniforms>.stride, index: 0)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<VideoUniforms>.stride, index: 0)
                    encoder.setFragmentTexture(bgraTex, index: 0)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
            }

            // Hardware cursor quad overlay rendered in the same pass at local display refresh rate.
            if cursor.visible, let cursorEntry = cursorTexEntry {
                let videoNDCWidth = 2.0 * videoScale.x
                let videoNDCHeight = 2.0 * videoScale.y
                let videoLeftNDC = -videoScale.x
                let videoTopNDC = videoScale.y

                let curNormW = Float(cursorEntry.width) / vidW
                let curNormH = Float(cursorEntry.height) / vidH
                let hotNormX = Float(cursor.hotX) / vidW
                let hotNormY = Float(cursor.hotY) / vidH

                let originX = videoLeftNDC + (cursor.normX - hotNormX) * videoNDCWidth
                let originY = videoTopNDC - (cursor.normY - hotNormY) * videoNDCHeight
                let sizeX = curNormW * videoNDCWidth
                let sizeY = -curNormH * videoNDCHeight

                var curUniforms = CursorUniforms(
                    originNDC: SIMD2<Float>(originX, originY),
                    sizeNDC: SIMD2<Float>(sizeX, sizeY),
                    opacity: 1.0,
                    targetLinear: isLinearTarget ? 1 : 0
                )

                encoder.setRenderPipelineState(isLinearTarget ? cursorHDRPipeline : cursorSDRPipeline)
                encoder.setVertexBytes(&curUniforms, length: MemoryLayout<CursorUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&curUniforms, length: MemoryLayout<CursorUniforms>.stride, index: 0)
                encoder.setFragmentTexture(cursorEntry.texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)

        // Keep CVMetalTexture references alive until GPU finishes reading the IOSurface planes.
        if !retainedCVTextures.isEmpty {
            let keepAlive = retainedCVTextures
            commandBuffer.addCompletedHandler { _ in
                _ = keepAlive.count
            }
        }

        commandBuffer.commit()

        if shouldFlushCache, let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }

    // MARK: - Helpers

    private func configureMetalLayer(on view: MTKView, hdr: Bool) {
        let targetFormat: MTLPixelFormat = hdr ? .rgba16Float : .bgra8Unorm
        if view.colorPixelFormat != targetFormat {
            view.colorPixelFormat = targetFormat
        }
        guard let metalLayer = view.layer as? CAMetalLayer else { return }
        metalLayer.displaySyncEnabled = false
        metalLayer.maximumDrawableCount = 2
        metalLayer.framebufferOnly = true
        metalLayer.wantsExtendedDynamicRangeContent = hdr
        if hdr {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        } else {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        }
    }

    private static func makePipeline(
        device: MTLDevice,
        vertex: MTLFunction,
        fragment: MTLFunction,
        pixelFormat: MTLPixelFormat,
        blending: Bool
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = pixelFormat
        if blending {
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].rgbBlendOperation = .add
            desc.colorAttachments[0].alphaBlendOperation = .add
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    private static func isFullRangePixelFormat(_ fmt: OSType) -> Bool {
        fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
        fmt == kCVPixelFormatType_444YpCbCr8BiPlanarFullRange ||
        fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
        fmt == kCVPixelFormatType_444YpCbCr10BiPlanarFullRange
    }

    private static func is10BitPixelFormat(_ fmt: OSType) -> Bool {
        fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
        fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
        fmt == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange ||
        fmt == kCVPixelFormatType_444YpCbCr10BiPlanarFullRange
    }

    // Exact mirror of `Render/Shaders.metal` compiled at runtime via `MTLDevice.makeLibrary(source:options:)`.
    public static let embeddedMetalShaderSource: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct VideoUniforms {
        float2 scale;
        float2 offset;
        uint32_t colorSpace;   // 0 = BT.709 SDR, 1 = BT.2020 PQ HDR10 / HDR Vivid
        uint32_t fullRange;    // 0 = video (limited) range, 1 = full range
        uint32_t is10Bit;      // 0 = 8-bit bi-planar, 1 = 10-bit (MSB-aligned in 16-bit)
        float edrHeadroom;     // NSScreen.maximumExtendedDynamicRangeColorComponentValue (>= 1.0)
        uint32_t targetLinear; // 0 = sRGB/bgra8Unorm target, 1 = extendedLinearDisplayP3 rgba16Float target
        uint32_t _pad0;
        uint32_t _pad1;
        uint32_t _pad2;
    };

    struct CursorUniforms {
        float2 originNDC;      // Top-left corner in NDC [-1, 1]
        float2 sizeNDC;        // Width (+right), Height (-down) in NDC
        float opacity;
        uint32_t targetLinear; // 1 when drawing onto extendedLinearDisplayP3 rgba16Float EDR target
        float2 _pad;
    };

    struct QuadOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex QuadOut videoVertexShader(
        uint vertexID [[vertex_id]],
        constant VideoUniforms& uniforms [[buffer(0)]]
    ) {
        constexpr float2 positions[4] = {
            float2(-1.0,  1.0),
            float2(-1.0, -1.0),
            float2( 1.0,  1.0),
            float2( 1.0, -1.0)
        };
        constexpr float2 texCoords[4] = {
            float2(0.0, 0.0),
            float2(0.0, 1.0),
            float2(1.0, 0.0),
            float2(1.0, 1.0)
        };

        QuadOut out;
        float2 pos = positions[vertexID] * uniforms.scale + uniforms.offset;
        out.position = float4(pos, 0.0, 1.0);
        out.texCoord = texCoords[vertexID];
        return out;
    }

    static inline float3 srgbToLinear(float3 c) {
        float3 low = c / 12.92;
        float3 high = pow(max((c + 0.055) / 1.055, float3(0.0)), float3(2.4));
        return select(high, low, c <= 0.04045);
    }

    static inline float3 linearToSrgb(float3 c) {
        c = max(c, float3(0.0));
        float3 low = c * 12.92;
        float3 high = 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055;
        return select(high, low, c <= 0.0031308);
    }

    static inline float3 pqToLinearNits(float3 pq) {
        constexpr float m1 = 0.1593017578125;
        constexpr float m2 = 78.84375;
        constexpr float c1 = 0.8359375;
        constexpr float c2 = 18.8515625;
        constexpr float c3 = 18.6875;

        float3 clamped = clamp(pq, float3(0.0), float3(1.0));
        float3 p = pow(clamped, float3(1.0 / m2));
        float3 num = max(p - c1, float3(0.0));
        float3 den = max(c2 - c3 * p, float3(1e-6));
        return pow(num / den, float3(1.0 / m1)) * 10000.0;
    }

    static inline float3 bt2020ToDisplayP3(float3 rgb2020) {
        float r =  1.34357825 * rgb2020.r - 0.28217967 * rgb2020.g - 0.06139858 * rgb2020.b;
        float g = -0.06529745 * rgb2020.r + 1.07578792 * rgb2020.g - 0.01049046 * rgb2020.b;
        float b =  0.00282179 * rgb2020.r - 0.01959849 * rgb2020.g + 1.01677670 * rgb2020.b;
        return float3(r, g, b);
    }

    static inline float3 bt709ToDisplayP3(float3 rgb709) {
        float r = 0.82246197 * rgb709.r + 0.17753803 * rgb709.g;
        float g = 0.03319420 * rgb709.r + 0.96680580 * rgb709.g;
        float b = 0.01708263 * rgb709.r + 0.07239744 * rgb709.g + 0.91051993 * rgb709.b;
        return float3(r, g, b);
    }

    static inline float3 toneMapToHeadroom(float3 linearEdr, float headroom) {
        float maxH = max(headroom, 1.0);
        float peak = max(linearEdr.r, max(linearEdr.g, linearEdr.b));
        if (peak <= maxH || peak <= 1e-6) {
            return linearEdr;
        }
        float knee = maxH * 0.85;
        float excess = peak - knee;
        float range = max(maxH - knee, 0.05);
        float mappedPeak = knee + (range * excess) / (range + excess);
        return linearEdr * (mappedPeak / peak);
    }

    fragment float4 videoFragmentBiPlanar(
        QuadOut in [[stage_in]],
        texture2d<float, access::sample> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]],
        constant VideoUniforms& uniforms [[buffer(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);

        float yRaw = lumaTex.sample(s, in.texCoord).r;
        float2 cbcrRaw = chromaTex.sample(s, in.texCoord).rg;

        float y;
        float2 uv;

        if (uniforms.fullRange != 0u) {
            y = yRaw;
            uv = cbcrRaw - float2(0.5);
        } else if (uniforms.is10Bit != 0u) {
            y = (yRaw - 0.062501) * 1.168950;
            uv = (cbcrRaw - float2(0.500008)) * 1.142857;
        } else {
            y = (yRaw - 0.062745) * 1.164384;
            uv = (cbcrRaw - float2(0.501961)) * 1.138393;
        }

        float3 rgb;
        if (uniforms.colorSpace == 1u) {
            float3 pqRgb;
            pqRgb.r = y + 1.474600 * uv.y;
            pqRgb.g = y - 0.164553 * uv.x - 0.571353 * uv.y;
            pqRgb.b = y + 1.881400 * uv.x;

            float3 linear2020Edr = pqToLinearNits(pqRgb) / 203.0;
            float3 linearP3 = bt2020ToDisplayP3(linear2020Edr);
            linearP3 = max(linearP3, float3(0.0));
            linearP3 = toneMapToHeadroom(linearP3, uniforms.edrHeadroom);

            if (uniforms.targetLinear != 0u) {
                rgb = linearP3;
            } else {
                rgb = linearToSrgb(clamp(linearP3, float3(0.0), float3(1.0)));
            }
        } else {
            float3 sdrRgb;
            sdrRgb.r = y + 1.574800 * uv.y;
            sdrRgb.g = y - 0.187324 * uv.x - 0.468124 * uv.y;
            sdrRgb.b = y + 1.855600 * uv.x;
            sdrRgb = clamp(sdrRgb, float3(0.0), float3(1.0));

            if (uniforms.targetLinear != 0u) {
                rgb = bt709ToDisplayP3(srgbToLinear(sdrRgb));
            } else {
                rgb = sdrRgb;
            }
        }

        return float4(rgb, 1.0);
    }

    fragment float4 videoFragmentBGRA(
        QuadOut in [[stage_in]],
        texture2d<float, access::sample> bgraTex [[texture(0)]],
        constant VideoUniforms& uniforms [[buffer(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        float4 c = bgraTex.sample(s, in.texCoord);
        if (uniforms.targetLinear != 0u) {
            return float4(bt709ToDisplayP3(srgbToLinear(c.rgb)), 1.0);
        }
        return float4(c.rgb, 1.0);
    }

    vertex QuadOut cursorVertexShader(
        uint vertexID [[vertex_id]],
        constant CursorUniforms& uniforms [[buffer(0)]]
    ) {
        constexpr float2 unitCorner[4] = {
            float2(0.0, 0.0),
            float2(0.0, 1.0),
            float2(1.0, 0.0),
            float2(1.0, 1.0)
        };

        float2 corner = unitCorner[vertexID];
        QuadOut out;
        out.position = float4(uniforms.originNDC + corner * uniforms.sizeNDC, 0.0, 1.0);
        out.texCoord = corner;
        return out;
    }

    fragment float4 cursorFragmentShader(
        QuadOut in [[stage_in]],
        texture2d<float, access::sample> cursorTex [[texture(0)]],
        constant CursorUniforms& uniforms [[buffer(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        float4 sampleColor = cursorTex.sample(s, in.texCoord);
        float alpha = sampleColor.a * uniforms.opacity;
        if (alpha <= 0.001) {
            discard_fragment();
        }
        if (uniforms.targetLinear != 0u) {
            float3 straight = sampleColor.rgb / max(sampleColor.a, 1e-4);
            float3 linearRgb = bt709ToDisplayP3(srgbToLinear(clamp(straight, float3(0.0), float3(1.0))));
            return float4(linearRgb * alpha, alpha);
        }
        return float4(sampleColor.rgb * uniforms.opacity, alpha);
    }
    """
}

/// Ready-to-embed `MTKView` subclass pre-configured for Velox Remote low-latency rendering.
/// Declared `open` so `VeloxRemoteApp` can subclass it directly for keyboard/mouse/drag-drop handling.
open class VeloxMetalStreamView: MTKView {
    public private(set) var streamRenderer: MetalStreamRenderer?

    public init(frame frameRect: NSRect, renderer: MetalStreamRenderer?) {
        super.init(frame: frameRect, device: renderer?.device ?? MTLCreateSystemDefaultDevice())
        wantsLayer = true
        if let renderer = renderer {
            bind(renderer: renderer)
        }
    }

    @available(*, unavailable)
    public required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func bind(renderer: MetalStreamRenderer) {
        streamRenderer = renderer
        renderer.attach(to: self)
    }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let screenHz = window?.screen?.maximumFramesPerSecond, screenHz > 0 {
            preferredFramesPerSecond = max(60, min(240, screenHz))
        }
        if let renderer = streamRenderer {
            renderer.attach(to: self)
        }
    }

    public func videoContentRect() -> CGRect {
        streamRenderer?.videoContentRect(in: bounds.size) ?? bounds
    }
}
