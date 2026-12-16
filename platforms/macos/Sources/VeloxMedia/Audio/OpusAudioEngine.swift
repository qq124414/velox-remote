import AudioToolbox
import AVFoundation
import CoreAudio
import CoreMedia
import CVeloxCore
import Foundation
import os
import QuartzCore

// MARK: - Real-Time Safe PCM Ring Buffer

private final class PCMFloatRingBuffer {
    private var storage: [Float]
    private let capacity: Int
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private var count: Int = 0
    private var lock = os_unfair_lock_s()

    /// Capacity in interleaved float samples (e.g. 48000 Hz * 2 ch * 0.20s = 19,200 floats).
    init(capacityFloats: Int = 24_000) {
        self.capacity = max(1920, capacityFloats)
        self.storage = [Float](repeating: 0, count: self.capacity)
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        readIndex = 0
        writeIndex = 0
        count = 0
        os_unfair_lock_unlock(&lock)
    }

    /// Writes interleaved stereo floats, capping buffered latency to `maxLatencyFloats` (~60 ms).
    func write(_ samples: UnsafePointer<Float>, floatCount: Int, maxLatencyFloats: Int = 5_760) {
        guard floatCount > 0 else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        if count + floatCount > maxLatencyFloats {
            let excess = (count + floatCount) - maxLatencyFloats
            let drop = min(count, excess)
            readIndex = (readIndex + drop) % capacity
            count -= drop
        }

        var remaining = floatCount
        var srcOffset = 0
        while remaining > 0 {
            let spaceToEnd = capacity - writeIndex
            let chunk = min(remaining, spaceToEnd)
            storage.withUnsafeMutableBufferPointer { dst in
                guard let base = dst.baseAddress else { return }
                base.advanced(by: writeIndex).update(from: samples.advanced(by: srcOffset), count: chunk)
            }
            writeIndex = (writeIndex + chunk) % capacity
            srcOffset += chunk
            remaining -= chunk
            if count + chunk > capacity {
                let overflow = (count + chunk) - capacity
                readIndex = (readIndex + overflow) % capacity
                count = capacity
            } else {
                count += chunk
            }
        }
    }

    /// Non-blocking real-time pull for `AVAudioSourceNode` render thread.
    /// Uses `os_unfair_lock_trylock` to guarantee zero priority inversion on audio thread.
    func readDeinterleaved(
        leftOut: UnsafeMutablePointer<Float>,
        rightOut: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        guard os_unfair_lock_trylock(&lock) else {
            leftOut.initialize(repeating: 0, count: frameCount)
            rightOut.initialize(repeating: 0, count: frameCount)
            return
        }
        defer { os_unfair_lock_unlock(&lock) }

        let availableFrames = count / 2
        let framesToRead = min(frameCount, availableFrames)

        for i in 0..<framesToRead {
            leftOut[i] = storage[readIndex]
            readIndex = (readIndex + 1) % capacity
            rightOut[i] = storage[readIndex]
            readIndex = (readIndex + 1) % capacity
        }
        count -= framesToRead * 2

        if framesToRead < frameCount {
            let silenceCount = frameCount - framesToRead
            leftOut.advanced(by: framesToRead).initialize(repeating: 0, count: silenceCount)
            rightOut.advanced(by: framesToRead).initialize(repeating: 0, count: silenceCount)
        }
    }
}

// MARK: - Native Apple AudioToolbox Opus Encoder

private final class NativeOpusEncoder {
    static let sampleRate: Double = 48_000
    static let channels: UInt32 = 2
    static let framesPerPacket: UInt32 = 960 // 20ms @ 48kHz

    private var converter: AudioConverterRef?
    private var pendingInterleaved: [Float] = []
    private var outputBuffer = [UInt8](repeating: 0, count: 4096)

    init?(bitrateBps: UInt32 = 128_000) {
        var inDesc = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: Self.channels * 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: Self.channels * 4,
            mChannelsPerFrame: Self.channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )

        var outDesc = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: Self.framesPerPacket,
            mBytesPerFrame: 0,
            mChannelsPerFrame: Self.channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )

        var conv: AudioConverterRef?
        let status = AudioConverterNew(&inDesc, &outDesc, &conv)
        guard status == noErr, let validConv = conv else {
            return nil
        }

        var bitrate = bitrateBps
        AudioConverterSetProperty(
            validConv,
            kAudioConverterEncodeBitRate,
            UInt32(MemoryLayout<UInt32>.size),
            &bitrate
        )

        self.converter = validConv
        self.pendingInterleaved.reserveCapacity(Int(Self.framesPerPacket * Self.channels) * 4)
    }

    deinit {
        if let conv = converter {
            AudioConverterDispose(conv)
        }
    }

    func reset() {
        pendingInterleaved.removeAll(keepingCapacity: true)
        if let conv = converter {
            AudioConverterReset(conv)
        }
    }

    func encodeInterleaved(_ samples: [Float], onPacket: (UnsafePointer<UInt8>, Int) -> Void) {
        guard let conv = converter, !samples.isEmpty else { return }
        pendingInterleaved.append(contentsOf: samples)

        let floatsPerPacket = Int(Self.framesPerPacket * Self.channels)
        while pendingInterleaved.count >= floatsPerPacket {
            var chunk = Array(pendingInterleaved.prefix(floatsPerPacket))
            pendingInterleaved.removeFirst(floatsPerPacket)

            struct EncodeInputContext {
                var ptr: UnsafeMutableRawPointer
                var byteSize: UInt32
                var consumed: Bool
            }

            let byteSize = UInt32(floatsPerPacket * MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBytes { chunkRaw in
                guard let chunkBase = chunkRaw.baseAddress else { return }
                var inputCtx = EncodeInputContext(ptr: chunkBase, byteSize: byteSize, consumed: false)

                let inputProc: AudioConverterComplexInputDataProc = { _, ioNumberDataPackets, ioData, _, inUserData in
                    guard let userData = inUserData else {
                        ioNumberDataPackets.pointee = 0
                        return noErr
                    }
                    let ctx = userData.assumingMemoryBound(to: EncodeInputContext.self)
                    if ctx.pointee.consumed {
                        ioNumberDataPackets.pointee = 0
                        return noErr
                    }
                    ctx.pointee.consumed = true
                    ioNumberDataPackets.pointee = NativeOpusEncoder.framesPerPacket
                    ioData.pointee.mNumberBuffers = 1
                    ioData.pointee.mBuffers.mNumberChannels = NativeOpusEncoder.channels
                    ioData.pointee.mBuffers.mDataByteSize = ctx.pointee.byteSize
                    ioData.pointee.mBuffers.mData = ctx.pointee.ptr
                    return noErr
                }

                var outputPacketCount: UInt32 = 1
                var packetDesc = AudioStreamPacketDescription()

                let encodedBytes: Int = outputBuffer.withUnsafeMutableBytes { outRaw in
                    guard let outBase = outRaw.baseAddress else { return 0 }
                    var outList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: Self.channels,
                            mDataByteSize: UInt32(outRaw.count),
                            mData: outBase
                        )
                    )

                    let status = AudioConverterFillComplexBuffer(
                        conv,
                        inputProc,
                        &inputCtx,
                        &outputPacketCount,
                        &outList,
                        &packetDesc
                    )

                    guard status == noErr, outputPacketCount > 0 else {
                        return 0
                    }
                    let produced = Int(packetDesc.mDataByteSize > 0 ? packetDesc.mDataByteSize : outList.mBuffers.mDataByteSize)
                    return min(produced, outRaw.count)
                }

                if encodedBytes > 0 {
                    outputBuffer.withUnsafeBufferPointer { buf in
                        if let base = buf.baseAddress {
                            onPacket(base, encodedBytes)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Native Apple AudioToolbox Opus Decoder

private final class NativeOpusDecoder {
    private var converter: AudioConverterRef?
    private var sampleRate: Double
    private var channels: UInt32
    private var decodedPCM = [Float](repeating: 0, count: 2880 * 2) // Up to 60ms stereo Opus frame

    init?(sampleRate: Double = 48_000, channels: UInt32 = 2) {
        self.sampleRate = sampleRate
        self.channels = max(1, min(2, channels))
        guard createConverter() else {
            return nil
        }
    }

    deinit {
        if let conv = converter {
            AudioConverterDispose(conv)
        }
    }

    func reconfigureIfNeeded(sampleRate: Double, channels: UInt32) {
        let clampedCh = max(1, min(2, channels))
        if abs(sampleRate - self.sampleRate) < 1.0 && clampedCh == self.channels && converter != nil {
            return
        }
        self.sampleRate = sampleRate > 0 ? sampleRate : 48_000
        self.channels = clampedCh
        _ = createConverter()
    }

    private func createConverter() -> Bool {
        if let existing = converter {
            AudioConverterDispose(existing)
            converter = nil
        }

        var inDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 960,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )

        // Always output 48kHz stereo interleaved Float32 directly matching our playback ring buffer.
        var outDesc = AudioStreamBasicDescription(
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

        var conv: AudioConverterRef?
        let status = AudioConverterNew(&inDesc, &outDesc, &conv)
        guard status == noErr, let validConv = conv else {
            return false
        }
        self.converter = validConv
        return true
    }

    func decode(packet: Data, onDecodedPCM: (UnsafePointer<Float>, Int) -> Void) {
        guard let conv = converter, !packet.isEmpty else { return }

        struct DecodeInputContext {
            var ptr: UnsafeMutableRawPointer
            var byteSize: UInt32
            var packetDesc: AudioStreamPacketDescription
            var consumed: Bool
        }

        var mutablePacket = [UInt8](packet)
        mutablePacket.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var ctx = DecodeInputContext(
                ptr: base,
                byteSize: UInt32(rawBuf.count),
                packetDesc: AudioStreamPacketDescription(
                    mStartOffset: 0,
                    mVariableFramesInPacket: 0,
                    mDataByteSize: UInt32(rawBuf.count)
                ),
                consumed: false
            )

            let inputProc: AudioConverterComplexInputDataProc = { _, ioNumberDataPackets, ioData, outDataPacketDescription, inUserData in
                guard let userData = inUserData else {
                    ioNumberDataPackets.pointee = 0
                    return noErr
                }
                let state = userData.assumingMemoryBound(to: DecodeInputContext.self)
                if state.pointee.consumed {
                    ioNumberDataPackets.pointee = 0
                    return -50 // End of packet for this call
                }
                state.pointee.consumed = true
                ioNumberDataPackets.pointee = 1
                ioData.pointee.mNumberBuffers = 1
                ioData.pointee.mBuffers.mNumberChannels = 2
                ioData.pointee.mBuffers.mDataByteSize = state.pointee.byteSize
                ioData.pointee.mBuffers.mData = state.pointee.ptr
                if let outDescPtr = outDataPacketDescription {
                    outDescPtr.pointee = state.pointer(to: \.packetDesc)
                }
                return noErr
            }

            var outputFrames: UInt32 = 960
            let decodedFloatCount: Int = decodedPCM.withUnsafeMutableBytes { outRaw in
                guard let outBase = outRaw.baseAddress else { return 0 }
                var outList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(outRaw.count),
                        mData: outBase
                    )
                )

                let status = AudioConverterFillComplexBuffer(
                    conv,
                    inputProc,
                    &ctx,
                    &outputFrames,
                    &outList,
                    nil
                )

                guard (status == noErr || status == -50), outputFrames > 0 else {
                    return 0
                }
                return Int(outputFrames) * 2
            }

            if decodedFloatCount > 0 {
                decodedPCM.withUnsafeBufferPointer { buf in
                    if let base = buf.baseAddress {
                        onDecodedPCM(base, decodedFloatCount)
                    }
                }
            }
        }
    }
}

// MARK: - CoreAudio HAL Host Speaker Mute Controller

private final class CoreAudioHostMuteController {
    private let lock = NSLock()
    private var savedDeviceID: AudioDeviceID = 0
    private var savedWasMuted: Bool = false
    private var didApplyMute: Bool = false

    deinit {
        restoreIfNeeded()
    }

    func setHostSpeakersMuted(_ muted: Bool) {
        lock.lock()
        defer { lock.unlock() }

        if muted {
            guard !didApplyMute else { return }
            guard let deviceID = defaultOutputDeviceID() else { return }
            savedDeviceID = deviceID
            savedWasMuted = readMute(deviceID: deviceID) ?? false
            if writeMute(deviceID: deviceID, muted: true) {
                didApplyMute = true
            }
        } else {
            restoreLocked()
        }
    }

    func restoreIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        restoreLocked()
    }

    private func restoreLocked() {
        guard didApplyMute else { return }
        if savedDeviceID != 0 {
            _ = writeMute(deviceID: savedDeviceID, muted: savedWasMuted)
        }
        didApplyMute = false
        savedDeviceID = 0
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return (status == noErr && deviceID != 0) ? deviceID : nil
    }

    private func readMute(deviceID: AudioDeviceID) -> Bool? {
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr {
                return value != 0
            }
        }
        return nil
    }

    @discardableResult
    private func writeMute(deviceID: AudioDeviceID, muted: Bool) -> Bool {
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var wroteAny = false

        var mainAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &mainAddress) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &mainAddress, &settable) == noErr, settable.boolValue {
                if AudioObjectSetPropertyData(deviceID, &mainAddress, 0, nil, size, &value) == noErr {
                    return true
                }
            }
        }

        // Fallback for multi-channel interfaces exposing per-channel mute on channels 1 & 2.
        for channel: UInt32 in [1, 2] {
            var chAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: channel
            )
            guard AudioObjectHasProperty(deviceID, &chAddress) else { continue }
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &chAddress, &settable) == noErr, settable.boolValue {
                if AudioObjectSetPropertyData(deviceID, &chAddress, 0, nil, size, &value) == noErr {
                    wroteAny = true
                }
            }
        }
        return wroteAny
    }
}

// MARK: - Virtual Audio Loopback Sink Discovery (BlackHole / Loopback / VB-Cable)

public struct VirtualAudioSinkInfo: Sendable, Equatable {
    public let deviceID: AudioDeviceID
    public let name: String
    public let uid: String

    public init(deviceID: AudioDeviceID, name: String, uid: String) {
        self.deviceID = deviceID
        self.name = name
        self.uid = uid
    }
}

private enum CoreAudioVirtualSinkDiscovery {
    private static let knownVirtualDriverTokens: [String] = [
        "blackhole",
        "loopback",
        "vb-cable",
        "vbcable",
        "soundflower",
        "existential audio",
        "rogue amoeba",
        "velox virtual",
        "virtual audio"
    ]

    static func detectVirtualAudioSink() -> VirtualAudioSinkInfo? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return nil
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return nil
        }

        for deviceID in deviceIDs {
            guard outputChannelCount(for: deviceID) > 0 else { continue }
            let name = stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName) ?? ""
            let uid = stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? ""
            let combined = (name + " " + uid).lowercased()
            if knownVirtualDriverTokens.contains(where: { combined.contains($0) }) {
                return VirtualAudioSinkInfo(deviceID: deviceID, name: name, uid: uid)
            }
        }
        return nil
    }

    private static func outputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        let ablPtr = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, ablPtr) == noErr else {
            return 0
        }
        let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr) == noErr,
              let value = cfStr?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }
}

// MARK: - Public OpusAudioEngine

/// Unified macOS native low-latency audio engine built strictly on Apple official SDKs:
/// - `AudioToolbox` `AudioConverter` with native `kAudioFormatOpus` (zero `libopus` dependency)
/// - `AVAudioEngine` + `AVAudioSourceNode` low-latency playback from lock-free PCM ring buffer
/// - Host `ScreenCaptureKit` system audio -> Opus -> `vx_push_audio_packet(..., is_mic: false)`
/// - Client microphone tap -> Opus -> `vx_push_audio_packet(..., is_mic: true)`
/// - Host incoming client mic -> auto-routed to installed virtual loopback driver (BlackHole / Loopback)
///   with opt-in Voice Intercom Speaker Mode fallback (never unexpectedly plays out of physical speakers)
/// - CoreAudio HAL host speaker mute (`on_configure_audio`).
public final class OpusAudioEngine: @unchecked Sendable {
    /// Optional real-time PCM tap (interleaved 48kHz stereo Float32) for local MP4 stream recording.
    public var onDecodedPlaybackPCM: ((UnsafePointer<Float>, Int) -> Void)?

    private static let codecQueueKey = DispatchSpecificKey<UInt8>()
    private let codecQueue: DispatchQueue = {
        let q = DispatchQueue(label: "com.veloxremote.media.audio.codec", qos: .userInteractive)
        q.setSpecific(key: codecQueueKey, value: 1)
        return q
    }()
    private let stateLock = NSLock()

    private var enginePtr: OpaquePointer?
    private var playbackEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private let playbackRingBuffer = PCMFloatRingBuffer()

    // Dedicated output path for incoming client mic (`is_mic == true`) on host:
    // routes automatically to an installed virtual loopback device (e.g. BlackHole / Loopback),
    // or physical speakers ONLY when `voiceIntercomSpeakerModeEnabled == true`.
    private var hostMicOutputEngine: AVAudioEngine?
    private var hostMicSourceNode: AVAudioSourceNode?
    private let hostMicRingBuffer = PCMFloatRingBuffer()
    private var hostMicPassthroughRequested: Bool = false
    private var voiceIntercomSpeakerMode: Bool = false
    private var activeVirtualSink: VirtualAudioSinkInfo?

    private var micCaptureEngine: AVAudioEngine?
    private var micResampler: AVAudioConverter?
    private var micCaptureActive: Bool = false

    private var hostEncoder: NativeOpusEncoder?
    private var micEncoder: NativeOpusEncoder?
    private var opusDecoder: NativeOpusDecoder?
    private var hostMicOpusDecoder: NativeOpusDecoder?

    private let hostMuteController = CoreAudioHostMuteController()
    private var localPlaybackMuted: Bool = false
    private var hostAudioMuted: Bool = false
    private var hostAudioStartSeconds: Double?
    private var micAudioStartSeconds: Double?

    public init(engine: OpaquePointer? = nil) {
        self.enginePtr = engine
        self.hostEncoder = NativeOpusEncoder(bitrateBps: 128_000)
        self.micEncoder = NativeOpusEncoder(bitrateBps: 64_000)
        self.opusDecoder = NativeOpusDecoder(sampleRate: 48_000, channels: 2)
        self.hostMicOpusDecoder = NativeOpusDecoder(sampleRate: 48_000, channels: 2)
        self.activeVirtualSink = CoreAudioVirtualSinkDiscovery.detectVirtualAudioSink()
    }

    deinit {
        stopAll()
    }

    /// Probes CoreAudio HAL for an installed virtual audio loopback driver (BlackHole / Loopback / VB-Cable).
    public static func detectVirtualAudioSink() -> VirtualAudioSinkInfo? {
        CoreAudioVirtualSinkDiscovery.detectVirtualAudioSink()
    }

    public static var isMicrophoneAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public static func requestMicrophonePermission(completion: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            completion(granted)
        }
    }

    public func setEngine(_ engine: OpaquePointer?) {
        stateLock.withLock {
            enginePtr = engine
        }
    }

    public var isLocalPlaybackMuted: Bool {
        stateLock.withLock { localPlaybackMuted }
    }

    public var isHostSpeakersMuted: Bool {
        stateLock.withLock { hostAudioMuted }
    }

    public var isMicPassthroughRunning: Bool {
        stateLock.withLock { micCaptureActive }
    }

    public var virtualMicSinkName: String? {
        stateLock.withLock { activeVirtualSink?.name }
    }

    public var isVoiceIntercomSpeakerModeEnabled: Bool {
        stateLock.withLock { voiceIntercomSpeakerMode }
    }

    /// Controls whether incoming client mic audio (`is_mic == true`) may play out of host physical speakers
    /// when no virtual audio driver (e.g. BlackHole / Loopback) is installed. Default is `false`.
    public func setVoiceIntercomSpeakerMode(_ enabled: Bool) {
        let shouldRestartHostMic: Bool = stateLock.withLock {
            voiceIntercomSpeakerMode = enabled
            return hostMicPassthroughRequested
        }
        if shouldRestartHostMic {
            stopHostMicOutput()
            startHostMicOutput()
        }
    }

    public func setLocalPlaybackMuted(_ muted: Bool) {
        stateLock.withLock {
            localPlaybackMuted = muted
        }
    }

    /// Starts low-latency 48 kHz stereo playback output via `AVAudioEngine` + `AVAudioSourceNode`.
    public func startPlayback() {
        stateLock.lock()
        if playbackEngine?.isRunning == true {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let avEngine = AVAudioEngine()
        guard let renderFormat = AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        ) else {
            return
        }

        playbackRingBuffer.reset()
        let ring = playbackRingBuffer

        let node = AVAudioSourceNode(format: renderFormat) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            let frames = Int(frameCount)
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let leftBase = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let rightBase = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                if let first = abl.first, let ptr = first.mData?.assumingMemoryBound(to: Float.self) {
                    ptr.initialize(repeating: 0, count: frames)
                }
                return noErr
            }

            let isMuted = self?.isLocalPlaybackMuted ?? true
            if isMuted {
                leftBase.initialize(repeating: 0, count: frames)
                rightBase.initialize(repeating: 0, count: frames)
                return noErr
            }

            ring.readDeinterleaved(leftOut: leftBase, rightOut: rightBase, frameCount: frames)
            return noErr
        }

        avEngine.attach(node)
        avEngine.connect(node, to: avEngine.mainMixerNode, format: renderFormat)
        avEngine.prepare()

        do {
            try avEngine.start()
            stateLock.lock()
            playbackEngine = avEngine
            sourceNode = node
            stateLock.unlock()
        } catch {
            avEngine.stop()
        }
    }

    public func stopPlayback() {
        stateLock.lock()
        let existing = playbackEngine
        playbackEngine = nil
        sourceNode = nil
        stateLock.unlock()

        existing?.stop()
        playbackRingBuffer.reset()
    }

    /// Starts host-side rendering for incoming client microphone (`is_mic == true`):
    /// routes automatically to an installed virtual audio loopback device (BlackHole / Loopback Audio),
    /// and falls back to physical speakers ONLY when `voiceIntercomSpeakerMode` is explicitly enabled.
    public func startHostMicOutput() {
        let alreadyRunning: Bool = stateLock.withLock {
            hostMicPassthroughRequested = true
            return hostMicOutputEngine?.isRunning == true
        }
        if alreadyRunning { return }

        let detectedSink = CoreAudioVirtualSinkDiscovery.detectVirtualAudioSink()
        let allowPhysicalIntercom: Bool = stateLock.withLock {
            activeVirtualSink = detectedSink
            return voiceIntercomSpeakerMode
        }

        // Never play client mic out of host physical speakers unless user explicitly enabled Intercom Speaker Mode.
        guard detectedSink != nil || allowPhysicalIntercom else {
            return
        }

        let avEngine = AVAudioEngine()
        if let sink = detectedSink, let audioUnit = avEngine.outputNode.audioUnit {
            var devID = sink.deviceID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr && !allowPhysicalIntercom {
                return
            }
        }

        guard let renderFormat = AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        ) else {
            return
        }

        hostMicRingBuffer.reset()
        let ring = hostMicRingBuffer

        let node = AVAudioSourceNode(format: renderFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let frames = Int(frameCount)
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let leftBase = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let rightBase = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                if let first = abl.first, let ptr = first.mData?.assumingMemoryBound(to: Float.self) {
                    ptr.initialize(repeating: 0, count: frames)
                }
                return noErr
            }
            ring.readDeinterleaved(leftOut: leftBase, rightOut: rightBase, frameCount: frames)
            return noErr
        }

        avEngine.attach(node)
        avEngine.connect(node, to: avEngine.mainMixerNode, format: renderFormat)
        avEngine.prepare()

        do {
            try avEngine.start()
            stateLock.withLock {
                hostMicOutputEngine = avEngine
                hostMicSourceNode = node
            }
        } catch {
            avEngine.stop()
        }
    }

    public func stopHostMicOutput() {
        let existing: AVAudioEngine? = stateLock.withLock {
            hostMicPassthroughRequested = false
            let prev = hostMicOutputEngine
            hostMicOutputEngine = nil
            hostMicSourceNode = nil
            return prev
        }
        existing?.stop()
        hostMicRingBuffer.reset()
    }

    /// Non-blocking entry point safe to invoke from Rust `on_audio_packet` (client stream or host incoming mic).
    public func receiveOpusPacket(
        pointer: UnsafePointer<UInt8>,
        length: Int,
        sampleRate: UInt32,
        channels: UInt16,
        ptsUs: UInt64,
        isMic: Bool
    ) {
        _ = ptsUs
        guard length > 0 else { return }
        let packet = Data(bytes: pointer, count: length)

        codecQueue.async { [weak self] in
            guard let self = self else { return }
            let sr = Double(sampleRate > 0 ? sampleRate : 48_000)
            let ch = UInt32(max(1, channels))

            if isMic {
                let outputActive = self.stateLock.withLock { self.hostMicOutputEngine?.isRunning == true }
                guard outputActive else { return }
                if self.hostMicOpusDecoder == nil {
                    self.hostMicOpusDecoder = NativeOpusDecoder(sampleRate: sr, channels: ch)
                }
                guard let decoder = self.hostMicOpusDecoder else { return }
                decoder.reconfigureIfNeeded(sampleRate: sr, channels: ch)
                decoder.decode(packet: packet) { pcmPtr, floatCount in
                    self.hostMicRingBuffer.write(pcmPtr, floatCount: floatCount)
                }
                return
            }

            if self.opusDecoder == nil {
                self.opusDecoder = NativeOpusDecoder(sampleRate: sr, channels: ch)
            }
            guard let decoder = self.opusDecoder else { return }
            decoder.reconfigureIfNeeded(sampleRate: sr, channels: ch)
            decoder.decode(packet: packet) { pcmPtr, floatCount in
                self.playbackRingBuffer.write(pcmPtr, floatCount: floatCount)
                let tap = self.stateLock.withLock { self.onDecodedPlaybackPCM }
                tap?(pcmPtr, floatCount)
            }
        }
    }

    /// Ingests host system audio `CMSampleBuffer` from `ScreenCaptureKit`, encodes to Opus,
    /// and pushes via `vx_push_audio_packet(..., is_mic: false)`.
    public func ingestHostSystemAudio(sampleBuffer: CMSampleBuffer) {
        guard let interleaved = Self.extractInterleavedStereoFloat32(from: sampleBuffer),
              !interleaved.isEmpty else {
            return
        }

        let now = CACurrentMediaTime()
        codecQueue.async { [weak self] in
            guard let self = self else { return }
            if self.hostAudioStartSeconds == nil {
                self.hostAudioStartSeconds = now
            }
            let ptsUs = UInt64(max(0.0, (now - (self.hostAudioStartSeconds ?? now)) * 1_000_000.0))

            if self.hostEncoder == nil {
                self.hostEncoder = NativeOpusEncoder(bitrateBps: 128_000)
            }
            guard let encoder = self.hostEncoder else { return }

            self.stateLock.lock()
            let engine = self.enginePtr
            self.stateLock.unlock()

            encoder.encodeInterleaved(interleaved) { ptr, len in
                if let engine = engine {
                    _ = vx_push_audio_packet(engine, ptr, len, 48_000, 2, ptsUs, false)
                }
            }
        }
    }

    /// Enables or disables client microphone capture -> Opus -> `vx_push_audio_packet(..., is_mic: true)`.
    public func setMicPassthroughEnabled(_ enabled: Bool) {
        if !enabled {
            stopMicCapture()
            return
        }

        guard Self.isMicrophoneAuthorized else {
            Self.requestMicrophonePermission { [weak self] granted in
                if granted {
                    self?.startMicCapture()
                }
            }
            return
        }

        startMicCapture()
    }

    /// Mutes or restores host physical speakers via CoreAudio HAL (`on_configure_audio`).
    public func setHostSpeakersMuted(_ muted: Bool) {
        stateLock.lock()
        hostAudioMuted = muted
        stateLock.unlock()
        hostMuteController.setHostSpeakersMuted(muted)
    }

    public func stopAll() {
        stopMicCapture()
        stopHostMicOutput()
        stopPlayback()
        setHostSpeakersMuted(false)
        let resetCodecs = {
            self.hostEncoder?.reset()
            self.micEncoder?.reset()
            self.hostAudioStartSeconds = nil
            self.micAudioStartSeconds = nil
        }
        if DispatchQueue.getSpecific(key: Self.codecQueueKey) != nil {
            resetCodecs()
        } else {
            codecQueue.sync(execute: resetCodecs)
        }
    }

    // MARK: - Private Mic Capture

    private func startMicCapture() {
        stateLock.lock()
        if micCaptureActive {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let captureEngine = AVAudioEngine()
        let inputNode = captureEngine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            return
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: true
        ) else {
            return
        }

        let resampler = AVAudioConverter(from: hwFormat, to: targetFormat)
        self.micResampler = resampler

        inputNode.installTap(onBus: 0, bufferSize: 960, format: hwFormat) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.handleMicAudioBuffer(buffer, targetFormat: targetFormat)
        }

        captureEngine.prepare()
        do {
            try captureEngine.start()
            stateLock.lock()
            micCaptureEngine = captureEngine
            micCaptureActive = true
            stateLock.unlock()
        } catch {
            inputNode.removeTap(onBus: 0)
            captureEngine.stop()
        }
    }

    private func stopMicCapture() {
        stateLock.lock()
        let existing = micCaptureEngine
        micCaptureEngine = nil
        micCaptureActive = false
        micResampler = nil
        stateLock.unlock()

        existing?.inputNode.removeTap(onBus: 0)
        existing?.stop()
    }

    private func handleMicAudioBuffer(_ buffer: AVAudioPCMBuffer, targetFormat: AVAudioFormat) {
        guard let resampler = micResampler else { return }

        let ratio = targetFormat.sampleRate / max(1.0, buffer.format.sampleRate)
        let outCapacity = AVAudioFrameCount(max(960, Int(Double(buffer.frameLength) * ratio) + 64))
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return
        }

        var supplied = false
        var convError: NSError?
        resampler.convert(to: converted, error: &convError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard convError == nil, converted.frameLength > 0 else { return }
        let abl = UnsafeMutableAudioBufferListPointer(converted.mutableAudioBufferList)
        guard let first = abl.first,
              let floatPtr = first.mData?.assumingMemoryBound(to: Float.self) else {
            return
        }

        let floatCount = Int(converted.frameLength) * 2
        let samples = Array(UnsafeBufferPointer(start: floatPtr, count: floatCount))
        let now = CACurrentMediaTime()

        codecQueue.async { [weak self] in
            guard let self = self else { return }
            if self.micAudioStartSeconds == nil {
                self.micAudioStartSeconds = now
            }
            let ptsUs = UInt64(max(0.0, (now - (self.micAudioStartSeconds ?? now)) * 1_000_000.0))

            if self.micEncoder == nil {
                self.micEncoder = NativeOpusEncoder(bitrateBps: 64_000)
            }
            guard let encoder = self.micEncoder else { return }

            self.stateLock.lock()
            let engine = self.enginePtr
            self.stateLock.unlock()

            encoder.encodeInterleaved(samples) { ptr, len in
                if let engine = engine {
                    _ = vx_push_audio_packet(engine, ptr, len, 48_000, 2, ptsUs, true)
                }
            }
        }
    }

    // MARK: - CMSampleBuffer PCM Extraction

    private static func extractInterleavedStereoFloat32(from sampleBuffer: CMSampleBuffer) -> [Float]? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        let asbd = asbdPtr.pointee
        let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numFrames > 0 else { return nil }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let channels = max(1, Int(asbd.mChannelsPerFrame))

        var blockBuffer: CMBlockBuffer?
        let bufferListSize = MemoryLayout<AudioBufferList>.size + max(0, channels - 1) * MemoryLayout<AudioBuffer>.size
        let rawListPtr = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawListPtr.deallocate() }

        let ablPtr = rawListPtr.bindMemory(to: AudioBufferList.self, capacity: 1)
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: bufferListSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
        var out = [Float](repeating: 0, count: numFrames * 2)

        if isFloat && asbd.mBitsPerChannel == 32 {
            if isNonInterleaved && abl.count >= 1 {
                guard let ch0 = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return nil }
                let ch1 = (abl.count >= 2 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil) ?? ch0
                let available0 = Int(abl[0].mDataByteSize) / 4
                let available1 = abl.count >= 2 ? (Int(abl[1].mDataByteSize) / 4) : available0
                let safeFrames = min(numFrames, available0, available1)
                for i in 0..<safeFrames {
                    out[i * 2] = ch0[i]
                    out[i * 2 + 1] = ch1[i]
                }
                return out
            } else if let first = abl.first,
                      let interleavedPtr = first.mData?.assumingMemoryBound(to: Float.self) {
                let totalFloats = Int(first.mDataByteSize) / 4
                let safeFrames = min(numFrames, totalFloats / channels)
                if channels == 2 {
                    for i in 0..<(safeFrames * 2) {
                        out[i] = interleavedPtr[i]
                    }
                } else {
                    for i in 0..<safeFrames {
                        let s = interleavedPtr[i * channels]
                        out[i * 2] = s
                        out[i * 2 + 1] = s
                    }
                }
                return out
            }
        } else if !isFloat && asbd.mBitsPerChannel == 16,
                  let first = abl.first,
                  let int16Ptr = first.mData?.assumingMemoryBound(to: Int16.self) {
            let totalSamples = Int(first.mDataByteSize) / 2
            let safeFrames = min(numFrames, totalSamples / channels)
            let scale: Float = 1.0 / 32768.0
            for i in 0..<safeFrames {
                let l = Float(int16Ptr[i * channels]) * scale
                let r = channels >= 2 ? Float(int16Ptr[i * channels + 1]) * scale : l
                out[i * 2] = l
                out[i * 2 + 1] = r
            }
            return out
        }

        return nil
    }
}
