#pragma once

#include <audioclient.h>
#include <endpointvolume.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <mmdeviceapi.h>
#include <wil/com.h>
#include <wil/resource.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <span>
#include <string>
#include <thread>
#include <vector>

namespace velox::media {

/// Lock-free single-producer / single-consumer PCM float ring buffer for real-time WASAPI I/O.
class LockFreePcmRingBuffer final {
public:
    explicit LockFreePcmRingBuffer(size_t capacity_samples = 48000 * 2);

    size_t Write(std::span<const float> samples) noexcept;
    size_t Read(std::span<float> out_samples) noexcept;
    void Clear() noexcept;
    [[nodiscard]] size_t AvailableRead() const noexcept;

private:
    std::vector<float> buffer_;
    size_t mask_ = 0;
    alignas(64) std::atomic<size_t> write_pos_{0};
    alignas(64) std::atomic<size_t> read_pos_{0};
};

struct AudioDiagnostics {
    bool opus_mft_available = false;
    bool loopback_active = false;
    bool process_loopback_active = false;
    bool playback_active = false;
    bool mic_capture_active = false;
    bool host_speakers_muted = false;
    bool speaker_mute_isolated = false;
    bool virtual_mic_sink_found = false;
    bool voice_intercom_speaker_mode = false;
    uint32_t playback_engine_period_frames = 0;
    uint32_t sample_rate = 48000;
    std::string render_endpoint_name;
    std::string capture_endpoint_name;
    std::string virtual_mic_sink_name;
    std::string status_message;
};

/// Ultra-low-latency WASAPI (`IAudioClient3`) audio engine with Windows built-in
/// Media Foundation Opus MFT (zero third-party libopus compilation):
/// - Host capture via Windows 10 2004+ Process-Tree Loopback (`ActivateAudioInterfaceAsync`
///   with `AUDIOCLIENT_PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE`) so muting host
///   physical speakers NEVER silences the remote audio stream! (Safe fallback without self-mute
///   on older Windows builds.)
/// - Host remote microphone routing strictly to installed virtual audio cable input (`CABLE Input` /
///   VB-Cable / Virtual Mic sink), playing to physical speakers ONLY when explicit Voice Intercom
///   Speaker Mode is enabled.
/// - Client low-latency `IAudioClient3` playback & microphone capture (`is_mic = true`).
class WasapiAudioEngine final {
public:
    using EncodedAudioCallback = std::function<void(std::span<const uint8_t> opus, uint32_t sample_rate,
                                                    uint16_t channels, uint64_t pts_us, bool is_mic)>;

    WasapiAudioEngine() = default;
    ~WasapiAudioEngine();

    WasapiAudioEngine(const WasapiAudioEngine&) = delete;
    WasapiAudioEngine& operator=(const WasapiAudioEngine&) = delete;

    /// Host side: captures system audio via pre-endpoint Process-Tree Loopback (preferred)
    /// or virtual audio sink / fallback loopback -> MF Opus MFT -> callback.
    HRESULT StartHostLoopbackCapture(EncodedAudioCallback on_opus_packet);
    void StopHostLoopbackCapture();

    /// Host side: mutes or unmutes physical host speakers safely without silencing the remote stream.
    /// When Process-Tree Loopback or a virtual sink isolates capture from physical speakers, calls
    /// `IAudioEndpointVolume::SetMute`; on legacy classic endpoint loopback, skips self-muting to
    /// preserve remote audio and reports status in `GetDiagnostics()`.
    HRESULT SetHostSpeakersMuted(bool muted);

    /// Host side: starts playback of incoming client microphone packets (`is_mic = true`)
    /// targeting an installed virtual mic cable (`CABLE Input` / VB-Cable). Plays to physical
    /// speakers ONLY if `voice_intercom_speaker_mode == true`.
    HRESULT StartHostRemoteMicPlayback(bool voice_intercom_speaker_mode = false);
    void StopHostRemoteMicPlayback();

    /// Enables or disables explicit Voice Intercom Speaker Mode for incoming remote mic packets.
    void SetVoiceIntercomSpeakerMode(bool enabled) noexcept {
        voice_intercom_speaker_mode_.store(enabled, std::memory_order_release);
    }

    /// Host side: ingests incoming client `is_mic = true` Opus packet into virtual mic sink.
    HRESULT PushIncomingMicPacket(std::span<const uint8_t> opus, uint32_t sample_rate, uint16_t channels,
                                  uint64_t pts_us);

    /// Client side: starts low-latency `IAudioClient3` playback driven by `PushEncodedPlaybackPacket`.
    HRESULT StartClientPlayback(uint32_t sample_rate = 48000, uint16_t channels = 2);
    void StopClientPlayback();

    /// Non-blocking ingest safe to call from `VxClientCallbacks::on_audio_packet`.
    HRESULT PushEncodedPlaybackPacket(std::span<const uint8_t> opus, uint32_t sample_rate, uint16_t channels,
                                      uint64_t pts_us, bool is_mic = false);

    /// Client side: captures default microphone via `IAudioClient3` -> MF Opus MFT -> callback (`is_mic = true`).
    HRESULT StartMicCapture(EncodedAudioCallback on_mic_opus_packet);
    void StopMicCapture();

    /// Stops all active audio threads and restores host speaker mute state.
    void Shutdown();

    [[nodiscard]] AudioDiagnostics GetDiagnostics() const;

private:
    class MediaFoundationOpusCodec;

    void HostLoopbackThreadLoop();
    void ClientPlaybackThreadLoop();
    void HostRemoteMicThreadLoop();
    void MicCaptureThreadLoop();
    HRESULT ActivateProcessTreeLoopbackClient(wil::com_ptr<IAudioClient>& out_client);
    static HRESULT FindVirtualAudioRenderEndpoint(IMMDeviceEnumerator* enumerator, wil::com_ptr<IMMDevice>& out_device,
                                                  std::string& out_name);
    [[nodiscard]] static HRESULT QueryEndpointFriendlyName(IMMDevice* device, std::string& out_name);
    [[nodiscard]] static uint64_t NowMicros() noexcept;

    static constexpr uint32_t kSampleRate = 48000;
    static constexpr uint16_t kChannels = 2;
    static constexpr size_t kOpusFrameSamplesPerCh = 960; // 20 ms @ 48 kHz

    // Host loopback capture
    EncodedAudioCallback loopback_cb_;
    std::atomic<bool> loopback_running_{false};
    std::atomic<bool> process_loopback_active_{false};
    std::atomic<bool> virtual_capture_sink_active_{false};
    std::thread loopback_thread_;
    wil::unique_event loopback_stop_event_;

    // Host physical speaker mute state (restored on shutdown)
    mutable std::mutex mute_mutex_;
    bool mute_overridden_ = false;
    bool original_speaker_muted_ = false;
    bool current_speaker_muted_ = false;
    bool pending_speaker_mute_ = false;
    std::string status_message_ = "Idle";

    // Client low-latency playback
    std::atomic<bool> playback_running_{false};
    std::thread playback_thread_;
    wil::unique_event playback_stop_event_;
    LockFreePcmRingBuffer playback_ring_{kSampleRate * kChannels};
    std::mutex decoder_mutex_;
    std::unique_ptr<MediaFoundationOpusCodec> opus_decoder_;
    std::atomic<uint32_t> playback_period_frames_{0};

    // Host incoming remote mic playback -> Virtual Audio Cable input (or explicit Voice Intercom speaker)
    std::atomic<bool> host_mic_running_{false};
    std::atomic<bool> voice_intercom_speaker_mode_{false};
    std::thread host_mic_thread_;
    wil::unique_event host_mic_stop_event_;
    LockFreePcmRingBuffer host_mic_ring_{kSampleRate * kChannels};
    std::mutex host_mic_decoder_mutex_;
    std::unique_ptr<MediaFoundationOpusCodec> host_mic_decoder_;

    // Microphone capture
    EncodedAudioCallback mic_cb_;
    std::atomic<bool> mic_running_{false};
    std::thread mic_thread_;
    wil::unique_event mic_stop_event_;
};

} // namespace velox::media
