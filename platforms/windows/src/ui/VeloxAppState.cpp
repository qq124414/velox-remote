#include "pch.h"
#include "VeloxAppState.h"
#include "SecondaryMonitorWindow.xaml.h"
#include "VeloxLocalize.h"

#include <shlobj_core.h>

namespace VeloxRemote
{
    VeloxAppState& VeloxAppState::Instance()
    {
        static VeloxAppState instance;
        return instance;
    }

    VeloxAppState::~VeloxAppState()
    {
        Shutdown();
    }

    std::string VeloxAppState::DetectComputerName()
    {
        wchar_t buffer[MAX_COMPUTERNAME_LENGTH + 1]{};
        DWORD size = MAX_COMPUTERNAME_LENGTH + 1;
        if (GetComputerNameW(buffer, &size) && size > 0)
        {
            return WideToUtf8(std::wstring_view{ buffer, size });
        }
        return "Windows-Workstation";
    }

    std::string VeloxAppState::DetectDefaultDataDir()
    {
        wil::unique_cotaskmem_string path;
        if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &path)))
        {
            std::filesystem::path dir = std::filesystem::path(path.get()) / L"VeloxRemote";
            std::error_code ec;
            std::filesystem::create_directories(dir, ec);
            return WideToUtf8(dir.wstring());
        }
        return ".";
    }

    std::string VeloxAppState::DetectDefaultReceiveDir()
    {
        wil::unique_cotaskmem_string path;
        if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Downloads, 0, nullptr, &path)))
        {
            std::filesystem::path dir = std::filesystem::path(path.get()) / L"VeloxRemote";
            std::error_code ec;
            std::filesystem::create_directories(dir, ec);
            return WideToUtf8(dir.wstring());
        }
        return ".";
    }

    std::filesystem::path VeloxAppState::DetectKnownMediaDir(REFKNOWNFOLDERID folderId)
    {
        wil::unique_cotaskmem_string path;
        if (SUCCEEDED(SHGetKnownFolderPath(folderId, 0, nullptr, &path)))
        {
            std::filesystem::path dir = std::filesystem::path(path.get()) / L"VeloxRemote";
            std::error_code ec;
            std::filesystem::create_directories(dir, ec);
            return dir;
        }
        std::filesystem::path fallback = std::filesystem::path(Utf8ToWide(DetectDefaultReceiveDir()));
        std::error_code ec;
        std::filesystem::create_directories(fallback, ec);
        return fallback;
    }

    std::wstring VeloxAppState::FormatTimestampFilename(wchar_t const* prefix, wchar_t const* ext)
    {
        SYSTEMTIME st{};
        GetLocalTime(&st);
        return std::format(
            L"{}_{:04d}{:02d}{:02d}_{:02d}{:02d}{:02d}.{}",
            prefix,
            st.wYear,
            st.wMonth,
            st.wDay,
            st.wHour,
            st.wMinute,
            st.wSecond,
            ext);
    }

    velox::media::VideoCodec VeloxAppState::CodecFromPreference(std::string_view pref) noexcept
    {
        if (pref == "av1")
        {
            return velox::media::VideoCodec::AV1;
        }
        if (pref == "h264")
        {
            return velox::media::VideoCodec::H264;
        }
        return velox::media::VideoCodec::HEVC;
    }

    velox::media::VideoCodec VeloxAppState::CodecFromVxFlags(uint32_t flags) noexcept
    {
        if ((flags & VX_CODEC_AV1) != 0)
        {
            return velox::media::VideoCodec::AV1;
        }
        if ((flags & VX_CODEC_H264) != 0)
        {
            return velox::media::VideoCodec::H264;
        }
        return velox::media::VideoCodec::HEVC;
    }

    bool VeloxAppState::Initialize(winrt::Microsoft::UI::Dispatching::DispatcherQueue const& uiDispatcher)
    {
        if (initialized_.exchange(true))
        {
            return bridge_ && bridge_->is_valid();
        }

        ui_dispatcher_ = uiDispatcher;
        computer_name_ = DetectComputerName();

        velox::bridge::EngineConfig cfg{};
        cfg.data_dir = DetectDefaultDataDir();
        cfg.device_name = computer_name_;
        cfg.os_type = "windows";
        cfg.receive_dir = DetectDefaultReceiveDir();
        cfg.preferred_codec = "hevc";
        cfg.enable_mdns = true;
        cfg.enable_ipv6 = true;
        cfg.enable_os_clipboard = true;
        cfg.max_bitrate_kbps = prefs_.max_bitrate_mbps * 1000u;

        {
            std::scoped_lock lock(state_mutex_);
            prefs_.receive_dir = cfg.receive_dir;
        }

        bridge_ = std::make_unique<velox::bridge::VxCoreBridge>(cfg);
        if (!bridge_ || !bridge_->is_valid())
        {
            return false;
        }

        bridge_->set_os_info(VX_OS_WINDOWS);
        bridge_->set_receive_dir(cfg.receive_dir);
        bridge_->set_keymap_policy(prefs_.auto_swap_cmd_ctrl);
        bridge_->set_reconnect_policy(true, 30000);

        // Probe hardware AV1 support once asynchronously for client capability negotiation
        active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
        std::thread([this]() {
            auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
            if (shutting_down_.load(std::memory_order_acquire))
            {
                return;
            }
            auto diag = velox::media::VideoEncoder::ProbeDiagnostics();
            av1_hw_supported_.store(diag.mf_av1_hw, std::memory_order_release);
            if (!shutting_down_.load(std::memory_order_acquire))
            {
                PushClientCapabilitiesAndPolicies();
            }
        }).detach();

        // Start local host responder by default so this PC is immediately reachable via 9-digit ID + PIN.
        StartHost(prefs_.host_port);
        return true;
    }

    void VeloxAppState::Shutdown()
    {
        if (!initialized_.exchange(false))
        {
            return;
        }
        shutting_down_.store(true, std::memory_order_seq_cst);

        // Step 1: Stop active Rust network sessions first (without freeing VxEngine yet)
        client_connected_.store(false, std::memory_order_release);
        connecting_.store(false, std::memory_order_release);
        loopback_active_.store(false, std::memory_order_release);
        host_running_.store(false, std::memory_order_release);
        if (bridge_ && bridge_->is_valid())
        {
            bridge_->disconnect();
            bridge_->stop_host();
        }

        // Step 2: Join all C++ media threads, stop MP4 recording, and detach both renderers while bridge is alive
        if (renderer_.IsRecording())
        {
            renderer_.StopRecordingMp4();
        }
        CloseSecondaryMonitorWindow();
        DetachSecondarySwapChainPanel();
        StopClientMediaPipelines();
        StopHostMediaPipelines();
        DetachStreamRenderer();

        // Step 3: Wait for any in-flight async UI/worker tasks referencing this singleton
        auto const deadline = std::chrono::steady_clock::now() + std::chrono::seconds(2);
        while (active_bg_tasks_.load(std::memory_order_acquire) > 0 &&
               std::chrono::steady_clock::now() < deadline)
        {
            Sleep(5);
        }

        // Step 4: Destroy the Rust VxEngine last
        if (bridge_)
        {
            bridge_.reset();
        }
    }

    void VeloxAppState::SetToastCallback(std::function<void(winrt::hstring const&, bool)> cb)
    {
        std::scoped_lock lock(state_mutex_);
        toast_cb_ = std::move(cb);
    }

    void VeloxAppState::SetStreamLifecycleCallbacks(
        std::function<void(winrt::hstring const&)> onEnterStream,
        std::function<void()> onExitStream)
    {
        std::scoped_lock lock(state_mutex_);
        enter_stream_cb_ = std::move(onEnterStream);
        exit_stream_cb_ = std::move(onExitStream);
    }

    void VeloxAppState::SetThemeApplyCallback(std::function<void(std::string const&)> cb)
    {
        std::scoped_lock lock(state_mutex_);
        theme_cb_ = std::move(cb);
    }

    void VeloxAppState::SetLanguageApplyCallback(std::function<void(std::string const&)> cb)
    {
        std::scoped_lock lock(state_mutex_);
        language_cb_ = std::move(cb);
    }

    void VeloxAppState::SetNavigateCallback(std::function<void(std::string const&)> cb)
    {
        std::scoped_lock lock(state_mutex_);
        navigate_cb_ = std::move(cb);
    }

    void VeloxAppState::SetMiniHudPinCallback(std::function<void(bool)> cb)
    {
        std::scoped_lock lock(state_mutex_);
        mini_hud_pin_cb_ = std::move(cb);
    }

    void VeloxAppState::SetFullscreenToggleCallback(std::function<void()> cb)
    {
        std::scoped_lock lock(state_mutex_);
        fullscreen_cb_ = std::move(cb);
    }

    void VeloxAppState::SetCompactOverlayToggleCallback(std::function<void()> cb)
    {
        std::scoped_lock lock(state_mutex_);
        compact_overlay_cb_ = std::move(cb);
    }

    void VeloxAppState::SetRelativeMouseCallback(std::function<void(bool)> cb)
    {
        std::scoped_lock lock(state_mutex_);
        relative_mouse_cb_ = std::move(cb);
    }

    void VeloxAppState::ShowToast(winrt::hstring const& message, bool isError)
    {
        std::function<void(winrt::hstring const&, bool)> cb;
        {
            std::scoped_lock lock(state_mutex_);
            cb = toast_cb_;
        }
        if (cb && ui_dispatcher_)
        {
            ui_dispatcher_.TryEnqueue([cb = std::move(cb), message, isError]() {
                cb(message, isError);
            });
        }
    }

    void VeloxAppState::RequestNavigateTab(std::string const& tabTag)
    {
        std::function<void(std::string const&)> cb;
        {
            std::scoped_lock lock(state_mutex_);
            cb = navigate_cb_;
        }
        if (cb && ui_dispatcher_)
        {
            ui_dispatcher_.TryEnqueue([cb = std::move(cb), tabTag]() { cb(tabTag); });
        }
    }

    void VeloxAppState::RequestApplyTheme(std::string const& themeKey)
    {
        std::function<void(std::string const&)> cb;
        {
            std::scoped_lock lock(state_mutex_);
            prefs_.theme = themeKey;
            cb = theme_cb_;
        }
        if (cb && ui_dispatcher_)
        {
            ui_dispatcher_.TryEnqueue([cb = std::move(cb), themeKey]() { cb(themeKey); });
        }
    }

    void VeloxAppState::RequestApplyLanguage(std::string const& langKey)
    {
        ::VeloxRemote::Localize::SetLanguageMode(langKey);
        std::function<void(std::string const&)> cb;
        {
            std::scoped_lock lock(state_mutex_);
            prefs_.language = langKey;
            cb = language_cb_;
        }
        if (cb && ui_dispatcher_)
        {
            ui_dispatcher_.TryEnqueue([cb = std::move(cb), langKey]() { cb(langKey); });
        }
    }

    void VeloxAppState::RequestSetMiniHudPinned(bool pinned)
    {
        mini_hud_pinned_.store(pinned, std::memory_order_release);
        std::function<void(bool)> cb;
        {
            std::scoped_lock lock(state_mutex_);
            cb = mini_hud_pin_cb_;
        }
        if (cb && ui_dispatcher_)
        {
            ui_dispatcher_.TryEnqueue([cb = std::move(cb), pinned]() { cb(pinned); });
        }
    }

    void VeloxAppState::RequestToggleFullscreen()
    {
        std::function<void()> cb;
        {
            std::scoped_lock lock(state_mutex_);
            cb = fullscreen_cb_;
        }
        if (cb && ui_dispatcher_)
        {
            ui_dispatcher_.TryEnqueue([cb = std::move(cb)]() { cb(); });
        }
    }

    void VeloxAppState::RequestToggleCompactOverlay()
    {
        std::function<void()> cb;
        {
            std::scoped_lock lock(state_mutex_);
            cb = compact_overlay_cb_;
        }
        if (cb && ui_dispatcher_)
        {
            ui_dispatcher_.TryEnqueue([cb = std::move(cb)]() { cb(); });
        }
    }

    void VeloxAppState::RequestSetRelativeMouse(bool enabled)
    {
        std::function<void(bool)> cb;
        {
            std::scoped_lock lock(state_mutex_);
            cb = relative_mouse_cb_;
        }
        if (cb && ui_dispatcher_)
        {
            ui_dispatcher_.TryEnqueue([cb = std::move(cb), enabled]() { cb(enabled); });
        }
    }

    void VeloxAppState::PublishHostMonitorsLocked(uint32_t activeMonitorIdx)
    {
        if (!bridge_ || !bridge_->is_valid() || shutting_down_.load(std::memory_order_acquire))
        {
            return;
        }
        auto monitors = velox::media::DxgiCapture::EnumerateMonitors();
        bridge_->set_monitors(static_cast<uint32_t>(std::max<size_t>(1, monitors.size())), activeMonitorIdx);
        std::string const monitorsJson = velox::media::DxgiCapture::SerializeMonitorsJson(monitors);
        if (!monitorsJson.empty())
        {
            bridge_->set_monitors_json(monitorsJson);
        }
    }

    void VeloxAppState::PushClientCapabilitiesAndPolicies()
    {
        if (!bridge_ || !bridge_->is_valid() || shutting_down_.load(std::memory_order_acquire))
        {
            return;
        }
        auto const prefs = Preferences();
        DEVMODEW dm{};
        dm.dmSize = sizeof(dm);
        uint32_t nativeW = 1920;
        uint32_t nativeH = 1080;
        uint32_t nativeHz = 60;
        if (EnumDisplaySettingsW(nullptr, ENUM_CURRENT_SETTINGS, &dm))
        {
            nativeW = dm.dmPelsWidth > 0 ? dm.dmPelsWidth : nativeW;
            nativeH = dm.dmPelsHeight > 0 ? dm.dmPelsHeight : nativeH;
            nativeHz = dm.dmDisplayFrequency > 0 ? dm.dmDisplayFrequency : nativeHz;
        }

        bridge_->set_reconnect_policy(true, 30000);
        bridge_->set_keymap_policy(prefs.auto_swap_cmd_ctrl);
        bridge_->set_capabilities(
            nativeW,
            nativeH,
            nativeHz,
            /*supports_yuv444=*/true,
            av1_hw_supported_.load(std::memory_order_acquire),
            /*supports_hdr=*/true,
            prefs.auto_match_resolution,
            /*view_only=*/false);
    }

    velox::bridge::HostCallbacks VeloxAppState::BuildHostCallbacks()
    {
        velox::bridge::HostCallbacks cb{};

        cb.on_request_keyframe = [this]() {
            host_encoder_.ForceKeyframe();
            host_capture_.ForceNextFrame();
        };

        cb.on_target_bitrate = [this](uint32_t targetKbps, uint32_t targetFps) {
            if (shutting_down_.load(std::memory_order_acquire))
            {
                return;
            }
            active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
            std::thread([this, targetKbps, targetFps]() {
                auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
                if (shutting_down_.load(std::memory_order_acquire))
                {
                    return;
                }
                std::scoped_lock lock(host_media_mutex_);
                host_encoder_.ReconfigureBitrate(targetKbps, targetFps);
            }).detach();
        };

        cb.on_configure_display = [this](uint32_t monitorIdx,
                                         uint32_t width,
                                         uint32_t height,
                                         uint32_t refreshHz,
                                         bool virtualDisplay,
                                         bool privacyBlank,
                                         bool yuv444,
                                         bool hdr) {
            if (shutting_down_.load(std::memory_order_acquire))
            {
                return;
            }
            // Execute display topology, VDD attachment, privacy lock & DXGI switch off the Rust worker thread.
            active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
            std::thread([this, monitorIdx, width, height, refreshHz, virtualDisplay, privacyBlank, yuv444, hdr]() {
                auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
                if (shutting_down_.load(std::memory_order_acquire))
                {
                    return;
                }
                if (!host_keep_awake_active_.exchange(true, std::memory_order_acq_rel))
                {
                    velox::service::VeloxService::SetHostKeepAwake(true);
                }

                std::scoped_lock lock(host_media_mutex_);
                host_vdd_.ApplyDisplayConfig(width, height, refreshHz, virtualDisplay, privacyBlank, hdr);
                host_input_.SetLocalInputBlocked(privacyBlank);

                // P0 Fix: when Virtual Display is enabled, capture the exact newly attached VDD DXGI output
                // instead of remaining stuck on physical monitor 0.
                uint32_t captureMonitorIdx = monitorIdx;
                if (virtualDisplay)
                {
                    auto vddIdx = host_vdd_.GetActiveVirtualMonitorIndex();
                    if (!vddIdx.has_value())
                    {
                        vddIdx = velox::media::VirtualDisplayManager::FindVirtualDisplayMonitorIndex();
                    }
                    if (vddIdx.has_value())
                    {
                        captureMonitorIdx = *vddIdx;
                    }
                }

                if (SUCCEEDED(host_capture_.SwitchMonitor(captureMonitorIdx, hdr)))
                {
                    auto activeMon = host_capture_.GetActiveMonitor();
                    host_input_.SetTargetMonitorRect(activeMon.desktop_rect);
                    PublishHostMonitorsLocked(captureMonitorIdx);

                    velox::media::VideoEncoderConfig encCfg = host_encoder_.GetConfig();
                    encCfg.width = width > 0 ? width : activeMon.width;
                    encCfg.height = height > 0 ? height : activeMon.height;
                    encCfg.fps = refreshHz > 0 ? refreshHz : activeMon.refresh_hz;
                    encCfg.yuv444 = yuv444;
                    encCfg.hdr10 = hdr;
                    if (host_capture_.GetDevice())
                    {
                        auto onEncoded = [this](velox::media::EncodedPacket const& pkt) {
                            if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
                            {
                                bridge_->push_video_frame(
                                    pkt.annexb_data,
                                    pkt.width,
                                    pkt.height,
                                    pkt.pts_us,
                                    pkt.vx_flags);
                                bridge_->report_encode_latency(pkt.encode_latency_ms);
                            }
                        };
                        HRESULT encHr = host_encoder_.Initialize(host_capture_.GetDevice(), encCfg, onEncoded);
                        if (FAILED(encHr))
                        {
                            encCfg.width = activeMon.width ? activeMon.width : 1920;
                            encCfg.height = activeMon.height ? activeMon.height : 1080;
                            encCfg.fps = activeMon.refresh_hz ? activeMon.refresh_hz : 60;
                            encCfg.yuv444 = false;
                            encCfg.hdr10 = false;
                            host_encoder_.Initialize(host_capture_.GetDevice(), encCfg, onEncoded);
                        }
                        host_capture_.ForceNextFrame();
                    }
                }
            }).detach();
        };

        cb.on_inject_input = [this](VxInputEvent const& ev) {
            if (!shutting_down_.load(std::memory_order_acquire))
            {
                if (!host_keep_awake_active_.exchange(true, std::memory_order_acq_rel))
                {
                    velox::service::VeloxService::SetHostKeepAwake(true);
                }
                host_input_.InjectEvent(ev);
            }
        };

        cb.on_inject_text = [this](std::string_view utf8Text) {
            if (!shutting_down_.load(std::memory_order_acquire) && !utf8Text.empty())
            {
                host_input_.InjectUnicodeText(utf8Text);
            }
        };

        cb.on_clipboard_text = [this](std::string_view utf8Text) {
            if (!shutting_down_.load(std::memory_order_acquire))
            {
                ApplyRemoteClipboardOnUiThread(std::string(utf8Text));
            }
        };

        cb.on_clipboard_image = [this](std::span<const uint8_t> data, uint32_t width, uint32_t height, uint32_t format) {
            if (!shutting_down_.load(std::memory_order_acquire) && !data.empty())
            {
                ApplyRemoteClipboardImageAsync(
                    std::vector<uint8_t>(data.begin(), data.end()), width, height, format);
            }
        };

        cb.on_clipboard_files = [this](std::string_view pathsJson) {
            if (!shutting_down_.load(std::memory_order_acquire) && !pathsJson.empty())
            {
                ApplyRemoteClipboardFilesAsync(std::string(pathsJson));
            }
        };

        cb.on_audio_packet = [this](std::span<const uint8_t> opus,
                                    uint32_t sampleRate,
                                    uint16_t channels,
                                    uint64_t ptsUs,
                                    bool isMic) {
            if (isMic && !shutting_down_.load(std::memory_order_acquire))
            {
                host_audio_.PushIncomingMicPacket(opus, sampleRate, channels, ptsUs);
            }
        };

        cb.on_configure_audio = [this](bool muteHostSpeakers, bool enableMicPassthrough) {
            if (shutting_down_.load(std::memory_order_acquire))
            {
                return;
            }
            active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
            std::thread([this, muteHostSpeakers, enableMicPassthrough]() {
                auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
                if (shutting_down_.load(std::memory_order_acquire))
                {
                    return;
                }
                host_audio_.SetHostSpeakersMuted(muteHostSpeakers);
                if (enableMicPassthrough)
                {
                    host_audio_.StartHostRemoteMicPlayback(/*voice_intercom_speaker_mode=*/false);
                }
                else
                {
                    host_audio_.StopHostRemoteMicPlayback();
                }
            }).detach();
        };

        cb.on_client_disconnected = [this](uint32_t remainingClients) {
            if (remainingClients > 0 || shutting_down_.load(std::memory_order_acquire))
            {
                return;
            }
            // Auto-restore host display topology, privacy lock, audio mute & keep-awake when last client leaves.
            active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
            std::thread([this]() {
                auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
                if (shutting_down_.load(std::memory_order_acquire))
                {
                    return;
                }
                std::scoped_lock lock(host_media_mutex_);
                host_input_.SetLocalInputBlocked(false);
                host_vdd_.RestoreOriginalTopology();
                host_audio_.SetHostSpeakersMuted(false);
                host_audio_.StopHostRemoteMicPlayback();
                if (host_keep_awake_active_.exchange(false, std::memory_order_acq_rel))
                {
                    velox::service::VeloxService::SetHostKeepAwake(false);
                }
                if (SUCCEEDED(host_capture_.SwitchMonitor(0, false)))
                {
                    host_input_.SetTargetMonitorRect(host_capture_.GetActiveMonitor().desktop_rect);
                }
                PublishHostMonitorsLocked(0);
            }).detach();
        };

        cb.on_power_action = [this](uint32_t powerAction) {
            if (shutting_down_.load(std::memory_order_acquire))
            {
                return;
            }
            active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
            std::thread([this, powerAction]() {
                auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
                if (!shutting_down_.load(std::memory_order_acquire))
                {
                    velox::media::HostInputInjector::ExecutePowerAction(powerAction);
                }
            }).detach();
        };

        return cb;
    }

    velox::bridge::ClientCallbacks VeloxAppState::BuildClientCallbacks()
    {
        velox::bridge::ClientCallbacks cb{};

        // Non-blocking video frame handoff into MediaFoundation D3D11VA hardware decoder(s) & optional MP4 recorder
        cb.on_video_frame = [this](std::span<const uint8_t> nal,
                                   uint32_t width,
                                   uint32_t height,
                                   uint64_t ptsUs,
                                   uint32_t flags) {
            if (width > 0 && height > 0)
            {
                last_video_width_.store(width, std::memory_order_relaxed);
                last_video_height_.store(height, std::memory_order_relaxed);
            }
            last_video_flags_.store(flags, std::memory_order_relaxed);

            if (renderer_.IsRecording())
            {
                renderer_.WriteRecordingVideoPacket(nal, ptsUs, (flags & VX_FRAME_KEYFRAME) != 0);
            }
            decoder_.EnqueueAccessUnit(nal, width, height, ptsUs, flags);
            if (secondary_renderer_active_.load(std::memory_order_acquire))
            {
                secondary_decoder_.EnqueueAccessUnit(nal, width, height, ptsUs, flags);
            }
        };

        // Zero-latency hardware cursor overlay update (independent of video decode latency)
        cb.on_cursor_update = [this](float normX,
                                     float normY,
                                     bool visible,
                                     uint64_t shapeHash,
                                     uint32_t width,
                                     uint32_t height,
                                     uint32_t hotX,
                                     uint32_t hotY,
                                     std::span<const uint8_t> bgra) {
            renderer_.UpdateHardwareCursor(normX, normY, visible, shapeHash, width, height, hotX, hotY, bgra);
            if (secondary_renderer_active_.load(std::memory_order_acquire))
            {
                secondary_renderer_.UpdateHardwareCursor(
                    normX, normY, visible, shapeHash, width, height, hotX, hotY, bgra);
            }
        };

        // Low-latency WASAPI client audio playback
        cb.on_audio_packet = [this](std::span<const uint8_t> opus,
                                    uint32_t sampleRate,
                                    uint16_t channels,
                                    uint64_t ptsUs,
                                    bool isMic) {
            if (!isMic)
            {
                client_audio_.PushEncodedPlaybackPacket(opus, sampleRate, channels, ptsUs, false);
            }
        };

        // Rich clipboard sync marshaled cleanly off Rust worker thread
        cb.on_clipboard_text = [this](std::string_view utf8Text) {
            ApplyRemoteClipboardOnUiThread(std::string(utf8Text));
        };

        cb.on_clipboard_image = [this](std::span<const uint8_t> data, uint32_t width, uint32_t height, uint32_t format) {
            if (!shutting_down_.load(std::memory_order_acquire) && !data.empty())
            {
                ApplyRemoteClipboardImageAsync(
                    std::vector<uint8_t>(data.begin(), data.end()), width, height, format);
            }
        };

        cb.on_clipboard_files = [this](std::string_view pathsJson) {
            if (!shutting_down_.load(std::memory_order_acquire) && !pathsJson.empty())
            {
                ApplyRemoteClipboardFilesAsync(std::string(pathsJson));
            }
        };

        // XInput force-feedback rumble from remote ViGEmBus host
        cb.on_rumble = [this](uint8_t gamepadId, float lowFreq, float highFreq, uint32_t durationMs) {
            TriggerXInputRumble(gamepadId, lowFreq, highFreq, durationMs);
        };

        return cb;
    }

    bool VeloxAppState::StartHostMediaPipelines(uint32_t width, uint32_t height, uint32_t fps, bool yuv444, bool hdr)
    {
        std::scoped_lock lock(host_media_mutex_);

        PublishHostMonitorsLocked(0);

        host_input_.Initialize([this](uint8_t padId, float low, float high, uint32_t durMs) {
            if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
            {
                bridge_->send_rumble(padId, low, high, durMs);
            }
        });

        host_capture_.SetDirtyNotifyCallback([this](bool hasVisualChange) {
            if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
            {
                bridge_->notify_frame_dirty(hasVisualChange);
            }
        });

        host_capture_.SetCursorCaptureCallback([this](bool captured) {
            if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
            {
                bridge_->set_cursor_captured(captured);
            }
        });

        if (SUCCEEDED(host_capture_.Initialize(0, hdr)))
        {
            auto activeMon = host_capture_.GetActiveMonitor();
            host_input_.SetTargetMonitorRect(activeMon.desktop_rect);

            velox::media::VideoEncoderConfig encCfg{};
            {
                std::scoped_lock prefLock(state_mutex_);
                encCfg.codec = CodecFromPreference(prefs_.preferred_codec);
                encCfg.bitrate_kbps = prefs_.max_bitrate_mbps * 1000u;
            }
            encCfg.width = width > 0 ? width : activeMon.width;
            encCfg.height = height > 0 ? height : activeMon.height;
            encCfg.fps = fps > 0 ? fps : activeMon.refresh_hz;
            encCfg.yuv444 = yuv444;
            encCfg.hdr10 = hdr;
            encCfg.prefer_nvenc = true;

            if (host_capture_.GetDevice())
            {
                host_encoder_.Initialize(
                    host_capture_.GetDevice(),
                    encCfg,
                    [this](velox::media::EncodedPacket const& pkt) {
                        if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
                        {
                            bridge_->push_video_frame(
                                pkt.annexb_data,
                                pkt.width,
                                pkt.height,
                                pkt.pts_us,
                                pkt.vx_flags);
                            bridge_->report_encode_latency(pkt.encode_latency_ms);
                        }
                    });
            }

            host_capture_.StartCaptureLoop(
                encCfg.fps,
                [this](velox::media::CapturedDesktopFrame const& frame) {
                    if (frame.texture)
                    {
                        host_encoder_.EncodeTexture(frame.texture.get(), frame.pts_us);
                    }
                },
                [this](velox::media::HardwareCursorUpdate const& cursor) {
                    if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
                    {
                        bridge_->push_cursor(
                            cursor.norm_x,
                            cursor.norm_y,
                            cursor.visible,
                            cursor.shape_hash,
                            cursor.width,
                            cursor.height,
                            cursor.hot_x,
                            cursor.hot_y,
                            cursor.bgra_pixels);
                    }
                });
        }

        host_audio_.StartHostLoopbackCapture(
            [this](std::span<const uint8_t> opus, uint32_t sampleRate, uint16_t channels, uint64_t ptsUs, bool isMic) {
                if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
                {
                    bridge_->push_audio_packet(opus, sampleRate, channels, ptsUs, isMic);
                }
            });

        return true;
    }

    void VeloxAppState::StopHostMediaPipelines()
    {
        std::scoped_lock lock(host_media_mutex_);
        host_capture_.StopCaptureLoop();
        host_encoder_.Shutdown();
        host_audio_.Shutdown();
        host_input_.SetLocalInputBlocked(false);
        host_input_.Shutdown();
        host_vdd_.RestoreOriginalTopology();
        if (host_keep_awake_active_.exchange(false, std::memory_order_acq_rel))
        {
            velox::service::VeloxService::SetHostKeepAwake(false);
        }
    }

    void VeloxAppState::StartClientMediaPipelines()
    {
        client_audio_.StartClientPlayback(48000, 2);
    }

    void VeloxAppState::StopClientMediaPipelines()
    {
        if (renderer_.IsRecording())
        {
            renderer_.StopRecordingMp4();
        }
        client_audio_.Shutdown();
        decoder_.Flush();
        if (secondary_renderer_active_.load(std::memory_order_acquire))
        {
            secondary_decoder_.Flush();
        }
    }

    bool VeloxAppState::StartHost(uint16_t port)
    {
        if (!bridge_ || !bridge_->is_valid())
        {
            return false;
        }
        if (host_running_.load(std::memory_order_acquire))
        {
            return true;
        }

        // Ask any background Session 0 service worker to release UDP port before interactive UI binds.
        if (HANDLE stopEv = OpenEventW(EVENT_MODIFY_STATE, FALSE, L"Global\\VeloxRemoteSvc_StopWorker"))
        {
            SetEvent(stopEv);
            CloseHandle(stopEv);
        }

        int32_t rc = VX_ERR_INTERNAL;
        for (int attempt = 0; attempt < 4; ++attempt)
        {
            rc = bridge_->start_host(port, BuildHostCallbacks());
            if (rc == VX_OK)
            {
                break;
            }
            Sleep(250);
        }

        if (rc == VX_OK)
        {
            host_running_.store(true, std::memory_order_release);
            auto prefs = Preferences();
            active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
            std::thread([this, prefs]() {
                auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
                if (!shutting_down_.load(std::memory_order_acquire) && host_running_.load(std::memory_order_acquire))
                {
                    StartHostMediaPipelines(0, 0, 120, prefs.default_yuv444, prefs.default_hdr);
                }
            }).detach();
            return true;
        }

        std::string err = bridge_->get_last_error();
        ShowToast(
            err.empty()
                ? VXL(L"被控端口被占用，请关闭重复进程后重试", L"Host port is already in use")
                : Utf8ToHstring(err),
            true);
        return false;
    }

    void VeloxAppState::StopHost()
    {
        if (!host_running_.exchange(false))
        {
            return;
        }
        if (bridge_ && bridge_->is_valid())
        {
            bridge_->stop_host();
        }
        StopHostMediaPipelines();
    }

    void VeloxAppState::ConnectToPeerAsync(std::string peerTarget, std::string verifyPin, std::string displayName)
    {
        if (!bridge_ || !bridge_->is_valid() || shutting_down_.load(std::memory_order_acquire))
        {
            ShowToast(VXL(L"核心引擎尚未就绪", L"Core engine not initialized"), true);
            return;
        }
        if (connecting_.exchange(true))
        {
            return;
        }

        {
            std::scoped_lock lock(state_mutex_);
            active_peer_name_ = displayName.empty() ? peerTarget : displayName;
        }

        active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
        std::thread([this, peerTarget = std::move(peerTarget), verifyPin = std::move(verifyPin)]() {
            auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
            if (shutting_down_.load(std::memory_order_acquire))
            {
                connecting_.store(false, std::memory_order_release);
                return;
            }
            PushClientCapabilitiesAndPolicies();
            StartClientMediaPipelines();
            int32_t const rc = bridge_->connect(peerTarget, verifyPin, BuildClientCallbacks());
            connecting_.store(false, std::memory_order_release);

            if (rc == VX_OK && !shutting_down_.load(std::memory_order_acquire))
            {
                client_connected_.store(true, std::memory_order_release);
                std::function<void(winrt::hstring const&)> onEnter;
                std::string peerLabel;
                {
                    std::scoped_lock lock(state_mutex_);
                    onEnter = enter_stream_cb_;
                    peerLabel = active_peer_name_;
                }
                if (onEnter && ui_dispatcher_)
                {
                    ui_dispatcher_.TryEnqueue([onEnter = std::move(onEnter), peerLabel]() {
                        onEnter(Utf8ToHstring(peerLabel));
                    });
                }
            }
            else
            {
                StopClientMediaPipelines();
                if (!shutting_down_.load(std::memory_order_acquire))
                {
                    std::string err = bridge_->get_last_error();
                    if (err.empty())
                    {
                        err = (rc == VX_ERR_AUTH_FAILED)
                            ? WideToUtf8(VXL(L"验证码不正确，请核对 6 位验证码", L"Authentication failed: check 6-digit code").c_str())
                            : WideToUtf8(VXL(L"无法连接到目标设备", L"Failed to connect to peer").c_str());
                    }
                    ShowToast(Utf8ToHstring(err), true);
                }
            }
        }).detach();
    }

    void VeloxAppState::StartLoopbackAsync(uint32_t width, uint32_t height, uint32_t hz)
    {
        if (!bridge_ || !bridge_->is_valid() || shutting_down_.load(std::memory_order_acquire))
        {
            return;
        }
        if (connecting_.exchange(true))
        {
            return;
        }

        {
            std::scoped_lock lock(state_mutex_);
            active_peer_name_ = WideToUtf8(VXL(L"本机画面测试", L"Local Preview").c_str());
        }

        active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
        std::thread([this, width, height, hz]() {
            auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
            if (shutting_down_.load(std::memory_order_acquire))
            {
                connecting_.store(false, std::memory_order_release);
                return;
            }
            PushClientCapabilitiesAndPolicies();
            StartClientMediaPipelines();
            int32_t const rc = bridge_->start_loopback(
                width, height, hz, BuildHostCallbacks(), BuildClientCallbacks());
            connecting_.store(false, std::memory_order_release);

            if (rc == VX_OK && !shutting_down_.load(std::memory_order_acquire))
            {
                loopback_active_.store(true, std::memory_order_release);
                client_connected_.store(true, std::memory_order_release);

                auto prefs = Preferences();
                StartHostMediaPipelines(width, height, hz, prefs.default_yuv444, prefs.default_hdr);

                std::function<void(winrt::hstring const&)> onEnter;
                std::string peerLabel;
                {
                    std::scoped_lock lock(state_mutex_);
                    onEnter = enter_stream_cb_;
                    peerLabel = active_peer_name_;
                }
                if (onEnter && ui_dispatcher_)
                {
                    ui_dispatcher_.TryEnqueue([onEnter = std::move(onEnter), peerLabel]() {
                        onEnter(Utf8ToHstring(peerLabel));
                    });
                }
            }
            else
            {
                StopClientMediaPipelines();
                if (!shutting_down_.load(std::memory_order_acquire))
                {
                    ShowToast(VXL(L"本机预览启动失败：", L"Preview failed: ") + Utf8ToHstring(bridge_->get_last_error()), true);
                }
            }
        }).detach();
    }

    void VeloxAppState::DisconnectSession()
    {
        bool const wasConnected = client_connected_.exchange(false);
        bool const wasConnecting = connecting_.exchange(false);
        bool const wasLoopback = loopback_active_.exchange(false);

        if (wasConnected || wasConnecting || wasLoopback)
        {
            if (bridge_ && bridge_->is_valid())
            {
                bridge_->disconnect();
            }
            CloseSecondaryMonitorWindow();
            DetachSecondarySwapChainPanel();
            StopClientMediaPipelines();
            if (wasLoopback && !host_running_.load(std::memory_order_acquire))
            {
                StopHostMediaPipelines();
            }

            std::function<void()> onExit;
            {
                std::scoped_lock lock(state_mutex_);
                onExit = exit_stream_cb_;
                active_peer_name_.clear();
            }
            if (onExit && ui_dispatcher_)
            {
                ui_dispatcher_.TryEnqueue([onExit = std::move(onExit)]() { onExit(); });
            }
        }
    }

    HRESULT VeloxAppState::AttachStreamSwapChainPanel(
        winrt::Microsoft::UI::Xaml::Controls::SwapChainPanel const& panel,
        uint32_t width,
        uint32_t height,
        float dpiScale)
    {
        auto prefs = Preferences();
        HRESULT hr = renderer_.InitializeForSwapChainPanel(
            winrt::get_unknown(panel),
            std::max<uint32_t>(width, 64u),
            std::max<uint32_t>(height, 64u),
            dpiScale,
            prefs.default_hdr);
        if (FAILED(hr))
        {
            return hr;
        }

        // Bind MediaFoundation D3D11VA hardware decoder to the exact same ID3D11Device for zero-copy VRAM handoff
        hr = decoder_.Initialize(
            renderer_.GetDevice(),
            [this](velox::media::DecodedVideoFrame const& frame) {
                if (frame.texture)
                {
                    renderer_.RenderVideoTexture(
                        frame.texture.get(),
                        frame.subresource_index,
                        frame.width,
                        frame.height,
                        frame.format,
                        frame.vx_flags);
                    if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
                    {
                        bridge_->report_decode_latency(frame.decode_latency_ms);
                    }
                }
            });
        if (SUCCEEDED(hr) && bridge_ && bridge_->is_valid())
        {
            bridge_->request_keyframe();
        }
        return hr;
    }

    void VeloxAppState::DetachStreamRenderer()
    {
        if (renderer_.IsRecording())
        {
            renderer_.StopRecordingMp4();
        }
        decoder_.Shutdown();
        renderer_.Shutdown();
    }

    void VeloxAppState::OpenSecondaryMonitorWindow(uint32_t monitorIdx, std::string const& monitorTitle)
    {
        if (!ui_dispatcher_)
        {
            return;
        }
        ui_dispatcher_.TryEnqueue([this, monitorIdx, monitorTitle]() {
            if (shutting_down_.load(std::memory_order_acquire))
            {
                return;
            }
            winrt::hstring const title = monitorTitle.empty()
                ? (VXL(L"副屏窗口 · 屏幕 ", L"Secondary Window · Display ") + winrt::to_hstring(monitorIdx + 1))
                : Utf8ToHstring(monitorTitle);

            if (secondary_window_)
            {
                if (auto existing = secondary_window_.try_as<winrt::VeloxRemote::SecondaryMonitorWindow>())
                {
                    auto impl = winrt::get_self<winrt::VeloxRemote::implementation::SecondaryMonitorWindow>(existing);
                    impl->UpdateMonitorTitle(title);
                    existing.Activate();
                    return;
                }
            }

            auto win = winrt::make<winrt::VeloxRemote::implementation::SecondaryMonitorWindow>(monitorIdx, title);
            win.Closed([this](winrt::Windows::Foundation::IInspectable const&,
                              winrt::Microsoft::UI::Xaml::WindowEventArgs const&) {
                secondary_window_ = nullptr;
            });
            secondary_window_ = win;
            win.Activate();

            if (bridge_ && bridge_->is_valid())
            {
                bridge_->request_keyframe();
            }
        });
    }

    void VeloxAppState::CloseSecondaryMonitorWindow()
    {
        if (!ui_dispatcher_)
        {
            return;
        }
        ui_dispatcher_.TryEnqueue([this]() {
            if (secondary_window_)
            {
                auto win = std::move(secondary_window_);
                secondary_window_ = nullptr;
                if (auto sec = win.try_as<winrt::VeloxRemote::SecondaryMonitorWindow>())
                {
                    winrt::get_self<winrt::VeloxRemote::implementation::SecondaryMonitorWindow>(sec)->CloseSafely();
                }
                else
                {
                    win.Close();
                }
            }
        });
    }

    HRESULT VeloxAppState::AttachSecondarySwapChainPanel(
        winrt::Microsoft::UI::Xaml::Controls::SwapChainPanel const& panel,
        uint32_t width,
        uint32_t height,
        float dpiScale)
    {
        std::scoped_lock lock(secondary_media_mutex_);
        auto prefs = Preferences();
        HRESULT hr = secondary_renderer_.InitializeForSwapChainPanel(
            winrt::get_unknown(panel),
            std::max<uint32_t>(width, 64u),
            std::max<uint32_t>(height, 64u),
            dpiScale,
            prefs.default_hdr);
        if (FAILED(hr))
        {
            return hr;
        }

        hr = secondary_decoder_.Initialize(
            secondary_renderer_.GetDevice(),
            [this](velox::media::DecodedVideoFrame const& frame) {
                if (frame.texture && secondary_renderer_active_.load(std::memory_order_acquire))
                {
                    secondary_renderer_.RenderVideoTexture(
                        frame.texture.get(),
                        frame.subresource_index,
                        frame.width,
                        frame.height,
                        frame.format,
                        frame.vx_flags);
                }
            });
        if (SUCCEEDED(hr))
        {
            secondary_renderer_active_.store(true, std::memory_order_release);
            if (bridge_ && bridge_->is_valid())
            {
                bridge_->request_keyframe();
            }
        }
        return hr;
    }

    void VeloxAppState::DetachSecondarySwapChainPanel()
    {
        secondary_renderer_active_.store(false, std::memory_order_release);
        std::scoped_lock lock(secondary_media_mutex_);
        secondary_decoder_.Shutdown();
        secondary_renderer_.Shutdown();
    }

    int32_t VeloxAppState::ConfigureDisplay(
        uint32_t monitorIdx,
        uint32_t width,
        uint32_t height,
        uint32_t refreshHz,
        bool virtualDisplay,
        bool privacyBlank,
        bool yuv444,
        bool hdr)
    {
        renderer_.SetHdrOutputEnabled(hdr);
        if (secondary_renderer_active_.load(std::memory_order_acquire))
        {
            secondary_renderer_.SetHdrOutputEnabled(hdr);
        }
        if (!bridge_ || !bridge_->is_valid())
        {
            return VX_ERR_NOT_CONNECTED;
        }
        return bridge_->configure_display(
            monitorIdx, width, height, refreshHz, virtualDisplay, privacyBlank, yuv444, hdr);
    }

    int32_t VeloxAppState::ConfigureAudio(bool muteHostSpeakers, bool enableMicPassthrough)
    {
        if (enableMicPassthrough)
        {
            client_audio_.StartMicCapture(
                [this](std::span<const uint8_t> opus, uint32_t sampleRate, uint16_t channels, uint64_t ptsUs, bool isMic) {
                    if (bridge_ && !shutting_down_.load(std::memory_order_acquire))
                    {
                        bridge_->push_audio_packet(opus, sampleRate, channels, ptsUs, isMic);
                    }
                });
        }
        else
        {
            client_audio_.StopMicCapture();
        }

        if (!bridge_ || !bridge_->is_valid())
        {
            return VX_ERR_NOT_CONNECTED;
        }
        return bridge_->configure_audio(muteHostSpeakers, enableMicPassthrough);
    }

    void VeloxAppState::SetKeymapAutoSwap(bool enabled)
    {
        {
            std::scoped_lock lock(state_mutex_);
            prefs_.auto_swap_cmd_ctrl = enabled;
        }
        if (bridge_ && bridge_->is_valid())
        {
            bridge_->set_keymap_policy(enabled);
        }
    }

    void VeloxAppState::SetAutoMouseLock(bool enabled)
    {
        std::scoped_lock lock(state_mutex_);
        prefs_.auto_mouse_lock = enabled;
    }

    bool VeloxAppState::SaveScreenshotToPictures()
    {
        auto dir = DetectKnownMediaDir(FOLDERID_Pictures);
        auto outPath = dir / FormatTimestampFilename(L"Velox", L"png");
        HRESULT const hr = renderer_.SaveScreenshotPng(outPath.wstring());
        if (SUCCEEDED(hr))
        {
            ShowToast(VXL(L"截图已保存：", L"Screenshot saved: ") + winrt::hstring(outPath.filename().wstring()), false);
            return true;
        }
        ShowToast(VXL(L"截图失败，当前无可用画面帧", L"Screenshot failed: no active frame"), true);
        return false;
    }

    bool VeloxAppState::ToggleRecordingMp4()
    {
        if (renderer_.IsRecording())
        {
            HRESULT const hr = renderer_.StopRecordingMp4();
            ShowToast(
                SUCCEEDED(hr)
                    ? VXL(L"录屏已保存至视频目录", L"Recording saved to Videos")
                    : VXL(L"停止录屏失败", L"Failed to finalize recording"),
                FAILED(hr));
            return false;
        }

        auto dir = DetectKnownMediaDir(FOLDERID_Videos);
        auto outPath = dir / FormatTimestampFilename(L"VeloxRec", L"mp4");

        uint32_t w = last_video_width_.load(std::memory_order_relaxed);
        uint32_t h = last_video_height_.load(std::memory_order_relaxed);
        uint32_t fps = 60;
        if (bridge_ && bridge_->is_valid())
        {
            auto t = bridge_->get_telemetry();
            if (t.remote_width > 0 && t.remote_height > 0)
            {
                w = t.remote_width;
                h = t.remote_height;
            }
            if (t.remote_hz > 0)
            {
                fps = t.remote_hz;
            }
        }
        auto const codec = CodecFromVxFlags(last_video_flags_.load(std::memory_order_relaxed));

        HRESULT const hr = renderer_.StartRecordingMp4(outPath.wstring(), w, h, fps, codec);
        if (SUCCEEDED(hr))
        {
            if (bridge_ && bridge_->is_valid())
            {
                bridge_->request_keyframe();
            }
            ShowToast(VXL(L"开始录制 MP4：", L"Recording MP4: ") + winrt::hstring(outPath.filename().wstring()), false);
            return true;
        }
        ShowToast(VXL(L"无法启动本地录屏", L"Unable to start MP4 recording"), true);
        return false;
    }

    int32_t VeloxAppState::SendWakeOnLan(std::string const& macAddress, std::string const& viaRelayPeerId)
    {
        if (!bridge_ || !bridge_->is_valid())
        {
            return VX_ERR_NOT_CONNECTED;
        }
        int32_t const rc = bridge_->send_wol(macAddress, {}, viaRelayPeerId);
        if (rc == VX_OK)
        {
            ShowToast(VXL(L"已发送远程开机魔术包", L"Wake-on-LAN magic packet sent"), false);
        }
        else
        {
            ShowToast(VXL(L"远程开机发送失败", L"Failed to send Wake-on-LAN"), true);
        }
        return rc;
    }

    int32_t VeloxAppState::SendPowerAction(uint32_t powerAction)
    {
        if (!bridge_ || !bridge_->is_valid())
        {
            return VX_ERR_NOT_CONNECTED;
        }
        int32_t const rc = bridge_->send_power_action(powerAction);
        if (rc == VX_OK)
        {
            winrt::hstring msg = VXL(L"已发送远程电源指令", L"Remote power command sent");
            if (powerAction == VX_POWER_LOCK) msg = VXL(L"已锁定远程桌面", L"Remote screen locked");
            else if (powerAction == VX_POWER_SLEEP) msg = VXL(L"已请求远程休眠", L"Remote sleep requested");
            else if (powerAction == VX_POWER_REBOOT) msg = VXL(L"已请求远程重启", L"Remote restart requested");
            else if (powerAction == VX_POWER_SHUTDOWN) msg = VXL(L"已请求远程关机", L"Remote shutdown requested");
            ShowToast(msg, false);
        }
        else
        {
            ShowToast(VXL(L"远程电源操作发送失败", L"Failed to send power action"), true);
        }
        return rc;
    }

    int32_t VeloxAppState::SendFile(std::string const& filePath)
    {
        if (!bridge_ || !bridge_->is_valid())
        {
            return VX_ERR_NOT_CONNECTED;
        }

        std::filesystem::path p(Utf8ToWide(filePath));
        std::error_code ec;
        uint64_t const bytes = std::filesystem::exists(p, ec) && !std::filesystem::is_directory(p, ec)
            ? std::filesystem::file_size(p, ec)
            : 0;

        TransferRecord rec{};
        rec.filename = WideToUtf8(p.filename().wstring());
        rec.path = filePath;
        rec.bytes = bytes;
        rec.is_upload = true;
        rec.completed = false;
        rec.blake3_verified = false;
        rec.status_text = WideToUtf8(VXL(L"正在发送", L"Sending").c_str());

        {
            std::scoped_lock lock(state_mutex_);
            transfer_history_.insert(transfer_history_.begin(), rec);
        }

        uint64_t transferId = 0;
        int32_t const rc = bridge_->sync_push_path(filePath, {}, &transferId);
        if (rc != VX_OK)
        {
            std::string const err = bridge_->get_last_error();
            {
                std::scoped_lock lock(state_mutex_);
                if (!transfer_history_.empty() && transfer_history_.front().path == filePath)
                {
                    transfer_history_.front().status_text = err.empty() ? "Failed" : err;
                }
            }
            ShowToast(VXL(L"文件发送失败：", L"Send failed: ") + Utf8ToHstring(err), true);
        }
        else
        {
            ShowToast(VXL(L"开始发送：", L"Sending: ") + Utf8ToHstring(rec.filename), false);
        }
        return rc;
    }

    int32_t VeloxAppState::SetReceiveDirectory(std::string const& dirPath)
    {
        {
            std::scoped_lock lock(state_mutex_);
            prefs_.receive_dir = dirPath;
        }
        if (bridge_ && bridge_->is_valid())
        {
            return bridge_->set_receive_dir(dirPath);
        }
        return VX_OK;
    }

    void VeloxAppState::PushLocalClipboardToRemote()
    {
        if (!ui_dispatcher_)
        {
            return;
        }
        ui_dispatcher_.TryEnqueue([this]() -> winrt::fire_and_forget {
            try
            {
                auto content = winrt::Windows::ApplicationModel::DataTransfer::Clipboard::GetContent();
                if (!content || !bridge_ || !bridge_->is_valid())
                {
                    co_return;
                }

                if (content.Contains(winrt::Windows::ApplicationModel::DataTransfer::StandardDataFormats::Bitmap()))
                {
                    auto bmpRef = co_await content.GetBitmapAsync();
                    if (bmpRef)
                    {
                        auto srcStream = co_await bmpRef.OpenReadAsync();
                        auto decoder = co_await winrt::Windows::Graphics::Imaging::BitmapDecoder::CreateAsync(srcStream);
                        auto softBmp = co_await decoder.GetSoftwareBitmapAsync();
                        uint32_t const w = static_cast<uint32_t>(softBmp.PixelWidth());
                        uint32_t const h = static_cast<uint32_t>(softBmp.PixelHeight());

                        winrt::Windows::Storage::Streams::InMemoryRandomAccessStream pngStream;
                        auto encoder = co_await winrt::Windows::Graphics::Imaging::BitmapEncoder::CreateAsync(
                            winrt::Windows::Graphics::Imaging::BitmapEncoder::PngEncoderId(),
                            pngStream);
                        encoder.SetSoftwareBitmap(softBmp);
                        co_await encoder.FlushAsync();

                        uint64_t const size = pngStream.Size();
                        if (size > 0 && size <= 32ull * 1024ull * 1024ull)
                        {
                            pngStream.Seek(0);
                            winrt::Windows::Storage::Streams::DataReader reader(pngStream);
                            co_await reader.LoadAsync(static_cast<uint32_t>(size));
                            std::vector<uint8_t> bytes(static_cast<size_t>(size));
                            reader.ReadBytes(bytes);
                            if (bridge_ && bridge_->is_valid())
                            {
                                bridge_->push_clipboard_image(bytes, w, h, VX_IMAGE_FORMAT_PNG);
                                ShowToast(VXL(L"已同步剪贴板图片", L"Clipboard image synced"), false);
                            }
                            co_return;
                        }
                    }
                }

                if (content.Contains(winrt::Windows::ApplicationModel::DataTransfer::StandardDataFormats::StorageItems()))
                {
                    auto items = co_await content.GetStorageItemsAsync();
                    nlohmann::json arr = nlohmann::json::array();
                    for (auto const& item : items)
                    {
                        std::string p = HstringToUtf8(item.Path());
                        if (!p.empty())
                        {
                            arr.push_back(std::move(p));
                        }
                    }
                    if (!arr.empty() && bridge_ && bridge_->is_valid())
                    {
                        bridge_->push_clipboard_files(arr.dump());
                        ShowToast(VXL(L"已同步剪贴板文件", L"Clipboard files synced"), false);
                        co_return;
                    }
                }

                if (content.Contains(winrt::Windows::ApplicationModel::DataTransfer::StandardDataFormats::Text()))
                {
                    auto text = co_await content.GetTextAsync();
                    if (bridge_ && bridge_->is_valid())
                    {
                        bridge_->push_clipboard_text(HstringToUtf8(text));
                        ShowToast(VXL(L"已同步剪贴板", L"Clipboard synced"), false);
                    }
                }
            }
            catch (...)
            {
            }
        });
    }

    void VeloxAppState::ApplyRemoteClipboardOnUiThread(std::string utf8Text)
    {
        if (!ui_dispatcher_)
        {
            return;
        }
        ui_dispatcher_.TryEnqueue([utf8Text = std::move(utf8Text)]() {
            try
            {
                winrt::Windows::ApplicationModel::DataTransfer::DataPackage pkg;
                pkg.SetText(Utf8ToHstring(utf8Text));
                winrt::Windows::ApplicationModel::DataTransfer::Clipboard::SetContent(pkg);
            }
            catch (...)
            {
                velox::media::HostInputInjector::SetClipboardUtf8Text(utf8Text);
            }
        });
    }

    void VeloxAppState::ApplyRemoteClipboardImageAsync(
        std::vector<uint8_t> bytes, uint32_t width, uint32_t height, uint32_t format)
    {
        active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
        std::thread([this, bytes = std::move(bytes), width, height, format]() {
            auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
            if (!shutting_down_.load(std::memory_order_acquire))
            {
                velox::media::HostInputInjector::SetClipboardImage(bytes, width, height, format);
            }
        }).detach();
    }

    void VeloxAppState::ApplyRemoteClipboardFilesAsync(std::string pathsJson)
    {
        active_bg_tasks_.fetch_add(1, std::memory_order_acq_rel);
        std::thread([this, pathsJson = std::move(pathsJson)]() {
            auto done = wil::scope_exit([this]() { active_bg_tasks_.fetch_sub(1, std::memory_order_acq_rel); });
            if (!shutting_down_.load(std::memory_order_acquire))
            {
                velox::media::HostInputInjector::SetClipboardFilePaths(pathsJson);
            }
        }).detach();
    }

    void VeloxAppState::TriggerXInputRumble(uint8_t gamepadId, float lowFreq, float highFreq, uint32_t durationMs)
    {
        if (gamepadId >= XUSER_MAX_COUNT)
        {
            return;
        }
        XINPUT_VIBRATION vib{};
        vib.wLeftMotorSpeed = static_cast<WORD>(std::clamp(lowFreq, 0.0f, 1.0f) * 65535.0f);
        vib.wRightMotorSpeed = static_cast<WORD>(std::clamp(highFreq, 0.0f, 1.0f) * 65535.0f);
        XInputSetState(gamepadId, &vib);

        if (durationMs > 0 && (vib.wLeftMotorSpeed > 0 || vib.wRightMotorSpeed > 0))
        {
            std::thread([gamepadId, durationMs]() {
                Sleep(std::min<uint32_t>(durationMs, 3000u));
                XINPUT_VIBRATION stop{};
                XInputSetState(gamepadId, &stop);
            }).detach();
        }
    }

    void VeloxAppState::PumpCoreEvents()
    {
        if (!bridge_ || !bridge_->is_valid())
        {
            return;
        }

        auto events = bridge_->poll_events();
        for (auto const& ev : events)
        {
            switch (ev.type)
            {
            case velox::bridge::SessionEventType::ConnectionChanged:
                if (ev.state == VX_STATE_DISCONNECTED && client_connected_.load(std::memory_order_acquire))
                {
                    auto const t = bridge_->get_telemetry();
                    if (!t.reconnecting)
                    {
                        DisconnectSession();
                    }
                }
                break;

            case velox::bridge::SessionEventType::FileReceived:
            {
                TransferRecord rec{};
                rec.filename = ev.filename;
                rec.path = ev.path;
                rec.bytes = ev.bytes;
                rec.is_upload = false;
                rec.completed = true;
                rec.blake3_verified = ev.blake3_ok;
                rec.mbps = ev.mbps;
                rec.status_text = WideToUtf8((ev.blake3_ok ? VXL(L"已校验", L"Verified") : VXL(L"校验失败", L"Checksum mismatch")).c_str());
                {
                    std::scoped_lock lock(state_mutex_);
                    transfer_history_.insert(transfer_history_.begin(), rec);
                }
                ShowToast(VXL(L"已接收文件：", L"Received: ") + Utf8ToHstring(ev.filename), !ev.blake3_ok);
                break;
            }

            case velox::bridge::SessionEventType::FileSent:
            {
                {
                    std::scoped_lock lock(state_mutex_);
                    bool updated = false;
                    for (auto& rec : transfer_history_)
                    {
                        if (rec.is_upload && !rec.completed && rec.filename == ev.filename)
                        {
                            rec.completed = true;
                            rec.blake3_verified = ev.blake3_ok;
                            rec.mbps = ev.mbps;
                            rec.status_text = WideToUtf8((ev.blake3_ok ? VXL(L"已校验", L"Verified") : VXL(L"已完成", L"Completed")).c_str());
                            updated = true;
                            break;
                        }
                    }
                    if (!updated)
                    {
                        TransferRecord rec{};
                        rec.filename = ev.filename;
                        rec.path = ev.path;
                        rec.bytes = ev.bytes;
                        rec.is_upload = true;
                        rec.completed = true;
                        rec.blake3_verified = ev.blake3_ok;
                        rec.mbps = ev.mbps;
                        rec.status_text = WideToUtf8(VXL(L"已校验", L"Verified").c_str());
                        transfer_history_.insert(transfer_history_.begin(), rec);
                    }
                }
                ShowToast(VXL(L"已发送文件：", L"Sent: ") + Utf8ToHstring(ev.filename), false);
                break;
            }

            case velox::bridge::SessionEventType::Error:
                if (!ev.message.empty())
                {
                    ShowToast(Utf8ToHstring(ev.message), true);
                }
                break;

            case velox::bridge::SessionEventType::Info:
                if (!ev.message.empty())
                {
                    ShowToast(Utf8ToHstring(ev.message), false);
                }
                break;

            default:
                break;
            }
        }
    }

    SystemDiagnosticsReport VeloxAppState::QuerySystemDiagnostics() const
    {
        SystemDiagnosticsReport report{};
        report.encoder = velox::media::VideoEncoder::ProbeDiagnostics();
        report.vigem = velox::media::HostInputInjector::ProbeViGEmDiagnostics();
        report.vdd = velox::media::VirtualDisplayManager::ProbeDiagnostics();
        report.service = velox::service::VeloxService::QueryDiagnostics();
        report.audio = host_running_.load(std::memory_order_acquire)
            ? host_audio_.GetDiagnostics()
            : client_audio_.GetDiagnostics();
        return report;
    }

    UiPreferences VeloxAppState::Preferences() const
    {
        std::scoped_lock lock(state_mutex_);
        return prefs_;
    }

    void VeloxAppState::UpdatePreferences(UiPreferences const& prefs)
    {
        {
            std::scoped_lock lock(state_mutex_);
            prefs_ = prefs;
        }
        if (bridge_ && bridge_->is_valid())
        {
            bridge_->set_touch_config(
                prefs.touch_sensitivity,
                prefs.touch_scroll_speed,
                prefs.touch_inertia_decay,
                prefs.touch_natural_scroll,
                prefs.touch_tap_to_click);
            PushClientCapabilitiesAndPolicies();
        }
    }

    std::string VeloxAppState::LocalComputerName() const
    {
        std::scoped_lock lock(state_mutex_);
        return computer_name_;
    }

    std::string VeloxAppState::ActivePeerName() const
    {
        std::scoped_lock lock(state_mutex_);
        return active_peer_name_;
    }

    void VeloxAppState::HideRemovedDevice(std::string const& deviceId)
    {
        std::scoped_lock lock(state_mutex_);
        if (!deviceId.empty())
        {
            hidden_device_ids_.insert(deviceId);
        }
    }

    bool VeloxAppState::IsDeviceHidden(std::string const& deviceId) const
    {
        std::scoped_lock lock(state_mutex_);
        return hidden_device_ids_.contains(deviceId);
    }

    std::vector<TransferRecord> VeloxAppState::GetTransferHistory() const
    {
        std::scoped_lock lock(state_mutex_);
        return transfer_history_;
    }

    void VeloxAppState::ClearCompletedTransfers()
    {
        std::scoped_lock lock(state_mutex_);
        std::erase_if(transfer_history_, [](TransferRecord const& r) { return r.completed; });
    }
}
