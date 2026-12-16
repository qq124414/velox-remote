import Foundation

// MARK: - RokBot-style Single-Language Localization (Pure zh-Hans or Pure English)

public enum VeloxLanguageMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case zh
    case en

    public var id: String { rawValue }

    var isChineseResolved: Bool {
        switch self {
        case .zh:
            return true
        case .en:
            return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh"
            return preferred.hasPrefix("zh")
        }
    }
}

/// Pure single-language string catalog aligned 1:1 with `DESIGN_SYSTEM.md §3.2 & §7.4`.
/// Never mixes bilingual `中文 · English` labels or protocol jargon on consumer-facing surfaces.
struct VeloxStrings: Sendable {
    let isChinese: Bool

    init(mode: VeloxLanguageMode) {
        self.isChinese = mode.isChineseResolved
    }

    func pick(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    // MARK: - App & Navigation

    var appName: String { "Velox Remote" }
    var navRemote: String { pick("远程控制", "Remote") }
    var navDevices: String { pick("设备列表", "Devices") }
    var navFiles: String { pick("文件传输", "Files") }
    var navSettings: String { pick("设置", "Settings") }

    // MARK: - Host Status & Remote Lobby

    var hostReady: String { pick("被控已就绪", "Ready for control") }
    var hostPaused: String { pick("被控已暂停", "Host paused") }
    var allowRemoteControl: String { pick("允许控制本机", "Allow Remote Control") }
    var thisDeviceCode: String { pick("本机设备码", "Device ID") }
    var verifyPasscode: String { pick("验证码", "Verification Code") }
    var copy: String { pick("复制", "Copy") }
    var copied: String { pick("已复制", "Copied") }
    var deviceCodeCopied: String { pick("已复制设备码", "Device ID copied") }
    var passcodeCopied: String { pick("已复制验证码", "Code copied") }
    var passcodeRefreshed: String { pick("已刷新验证码", "Code refreshed") }
    var passcodeUpdated: String { pick("已更新验证码", "Code updated") }
    var revealPasscode: String { pick("显示验证码", "Show Code") }
    var hidePasscode: String { pick("隐藏验证码", "Hide Code") }
    var refreshPasscode: String { pick("刷新验证码", "Refresh Code") }
    var editPasscode: String { pick("自定义验证码", "Set Custom Code") }
    var customPasscodeTitle: String { pick("设置 6 位验证码", "Set 6-Digit Code") }
    var sixDigitPlaceholder: String { pick("6 位数字", "6 digits") }
    var cancel: String { pick("取消", "Cancel") }
    var confirm: String { pick("确定", "Apply") }

    var permissionNotice: String { pick("需要屏幕录制或辅助功能权限以允许远控", "Screen Recording or Accessibility permission required") }
    var screenRecordingMissing: String { pick("需要屏幕录制权限以允许远控", "Screen Recording permission required") }
    var accessibilityMissing: String { pick("需要辅助功能权限以允许远控", "Accessibility permission required") }
    var grantNow: String { pick("前往授权", "Grant") }

    // MARK: - Connect to Partner Device

    var connectDeviceSection: String { pick("远程控制设备", "Connect to a Device") }
    var partnerCodePlaceholder: String { pick("输入伙伴设备码", "Enter partner device ID") }
    var partnerPinPlaceholder: String { pick("验证码", "Code") }
    var startConnect: String { pick("远程连接", "Connect") }
    var connecting: String { pick("正在连接…", "Connecting…") }
    var localPreview: String { pick("本机画面测试", "Local Preview") }
    var previewPreset: String { pick("画面规格", "Resolution") }
    var presetNative: String { pick("自适应", "Auto") }
    var preset4k120: String { "4K 120" }
    var preset2k170: String { "2K 170" }
    var preset1080p60: String { "1080P" }

    // MARK: - Devices & Context Menu (§7.3.A & §7.4)

    var nearbyDevices: String { pick("附近与常用设备", "Nearby & Saved Devices") }
    var allDevices: String { pick("全部", "All") }
    var lanDevicesFilter: String { pick("局域网", "Local") }
    var trustedDevices: String { pick("已信任", "Trusted") }
    var searchDevicesPlaceholder: String { pick("搜索设备名称或设备码", "Search device name or ID") }
    var viewAllDevices: String { pick("查看全部", "See All") }
    var noDevicesTitle: String { pick("暂未发现可用设备", "No devices found") }
    var noDevicesSubtitle: String { pick("确保目标设备已开启远控并处于同一网络", "Make sure the target device is ready on your network") }
    var noMatchingDevices: String { pick("没有匹配的设备", "No matching devices") }
    var connectAction: String { pick("连接", "Connect") }
    var quickConnectAction: String { pick("连接", "Connect") }
    var sendFileAction: String { pick("文件传输", "Browse Files") }
    var wakeDeviceAction: String { pick("远程开机", "Wake Device") }
    var wakeSignalSent: String { pick("已发送远程开机指令", "Wake signal sent") }
    var wakeMacPromptTitle: String { pick("远程开机", "Wake Device") }
    var wakeMacPromptSubtitle: String { pick("请输入目标设备网卡 MAC 地址", "Enter the target device MAC address") }
    var wakeMacPlaceholder: String { "AA:BB:CC:DD:EE:FF" }
    var trustAction: String { pick("免密信任", "Trust Device") }
    var untrustAction: String { pick("取消信任", "Revoke Trust") }
    var removeDeviceAction: String { pick("移除设备", "Remove Device") }
    var deviceRemovedToast: String { pick("已移除设备", "Device removed") }
    var copyDeviceIdAction: String { pick("复制设备码", "Copy Device ID") }
    var online: String { pick("在线", "Online") }
    var offline: String { pick("离线", "Offline") }
    var trustedTag: String { pick("已信任", "Trusted") }
    var connectToDeviceTitle: String { pick("连接到", "Connect to") }
    var enterPartnerPinPrompt: String { pick("请输入对方 6 位验证码", "Enter the 6-digit passcode") }

    // MARK: - Streaming Floating HUD (§7.3.B & §7.4)

    var hudSectionDisplay: String { pick("画面", "Display") }
    var hudSectionInput: String { pick("操控", "Input") }
    var hudSectionTools: String { pick("工具", "Tools") }
    var hudYuv444: String { pick("真彩 4:4:4", "4:4:4 Color") }
    var hudHdr: String { "HDR" }
    var hudVirtualDisplay: String { pick("虚拟扩展屏", "Virtual Display") }
    var hudPrivacyBlank: String { pick("防窥锁屏", "Privacy Lock") }
    var hudMonitors: String { pick("显示器", "Displays") }
    var hudPrimaryMonitor: String { pick("主屏", "Primary") }
    var hudMonitorN: String { pick("屏幕", "Display") }
    var hudAllMonitors: String { pick("多屏同显", "All Displays") }
    var hudSecondWindow: String { pick("副屏窗口", "Pop Out Display") }
    var hudSwapCmdCtrl: String { pick("Cmd↔Ctrl 智能映射", "Smart Cmd/Ctrl Swap") }
    var hudAutoMouseLock: String { pick("自动游戏鼠标锁定", "Auto Pointer Lock") }
    var hudPointerLocked: String { pick("已锁定指针（按 Esc 释放）", "Pointer Locked (Esc to release)") }
    var hudPointerUnlocked: String { pick("锁定游戏指针", "Lock Pointer") }
    var hudScreenshot: String { pick("截图", "Screenshot") }
    var hudScreenshotSaved: String { pick("截图已保存", "Screenshot saved") }
    var hudRecordStart: String { pick("录屏", "Record") }
    var hudRecordStop: String { pick("停止录屏", "Stop Recording") }
    var hudRecordingSaved: String { pick("录屏已保存", "Recording saved") }
    var hudVoiceTalk: String { pick("语音对讲", "Voice Talk") }
    var hudVoiceListen: String { pick("仅收听", "Listen Only") }
    var hudVoiceMute: String { pick("静音", "Muted") }
    var hudPowerMenu: String { pick("远程电源", "Remote Power") }
    var hudPowerLock: String { pick("锁屏", "Lock Screen") }
    var hudPowerSleep: String { pick("休眠", "Sleep") }
    var hudPowerReboot: String { pick("重启", "Restart") }
    var hudPowerShutdown: String { pick("关机", "Shut Down") }
    var hudPowerSent: String { pick("已发送远程电源指令", "Power command sent") }
    var hudPowerConfirmTitle: String { pick("确认远程电源操作", "Confirm Remote Power Action") }
    var hudPowerRebootMessage: String { pick("确定要重启远程设备吗？重启后需要等待系统重新上线。", "Restart the remote device? You will need to wait until it comes back online.") }
    var hudPowerShutdownMessage: String { pick("确定要关闭远程设备吗？关机后将断开连接。", "Shut down the remote device? This will end your active session.") }
    var hudSyncClipboard: String { pick("同步剪贴板", "Clipboard") }
    var hudSendFile: String { pick("发送文件", "Send File") }
    var hudRefreshFrame: String { pick("刷新画面", "Refresh") }
    var hudDisconnect: String { pick("断开连接", "Disconnect") }
    var hudFullscreen: String { pick("全屏", "Fullscreen") }
    var hudClose: String { pick("收起", "Collapse") }
    var hudPinMetrics: String { pick("固定指标", "Pin Metrics") }
    var hudUnpinMetrics: String { pick("取消固定", "Unpin Metrics") }
    var hudReconnecting: String { pick("网络波动，正在重新连接…", "Reconnecting…") }
    var dropToSendTo: String { pick("松开即可发送到", "Drop to send to") }
    var dropVerifiedHint: String { pick("文件传输将自动完成完整性校验", "Transfers are verified automatically") }

    // Telemetry Short Labels
    var metricFps: String { "FPS" }
    var metricEncode: String { pick("编", "Enc") }
    var metricDecode: String { pick("解", "Dec") }
    var metricRtt: String { pick("延迟", "RTT") }
    var metricBitrate: String { pick("码率", "Rate") }
    var metricLoss: String { pick("丢包", "Loss") }
    var metricFec: String { "FEC" }

    // MARK: - Bidirectional Remote File Manager (§7.1 & §7.4)

    var filesPaneLocal: String { pick("本机文件", "Local Files") }
    var filesPaneRemote: String { pick("远程文件", "Remote Files") }
    var filesActionUpload: String { pick("上传", "Upload") }
    var filesActionDownload: String { pick("下载", "Download") }
    var filesActionParent: String { pick("上一级", "Up") }
    var filesActionRefresh: String { pick("刷新", "Refresh") }
    var filesQueueTitle: String { pick("传输队列", "Transfers") }
    var filesQueuePause: String { pick("暂停", "Pause") }
    var filesQueueResume: String { pick("继续", "Resume") }
    var filesQueueCancel: String { pick("取消", "Cancel") }
    var filesRemoteEmptyTitle: String { pick("未连接远程设备", "No Remote Connection") }
    var filesRemoteEmptySubtitle: String { pick("连接设备后可浏览并双向传输文件与文件夹", "Connect to a device to browse and transfer files") }
    var filesFolderEmpty: String { pick("此文件夹为空", "Folder is empty") }
    var filesRootName: String { pick("根目录", "Root") }
    var filesHomeFolder: String { pick("个人目录", "Home") }
    var chooseFilesButton: String { pick("选择文件", "Choose Files") }
    var receiveFolderLabel: String { pick("接收目录", "Save Location") }
    var changeFolder: String { pick("更改", "Change") }
    var openFolder: String { pick("打开", "Open") }
    var noTransfersTitle: String { pick("暂无传输任务", "No active transfers") }
    var uploadLabel: String { pick("上传", "Upload") }
    var downloadLabel: String { pick("下载", "Download") }
    var verifiedBadge: String { pick("已校验", "Verified") }
    var transferPaused: String { pick("已暂停", "Paused") }
    var transferCancelled: String { pick("已取消", "Cancelled") }
    var transferFailed: String { pick("失败", "Failed") }
    var connectedSession: String { pick("已连接", "Connected") }
    var connectHintBadge: String { pick("未连接", "Not Connected") }

    // MARK: - Settings

    var settingsAppearance: String { pick("外观与语言", "Appearance & Language") }
    var themeLabel: String { pick("外观", "Appearance") }
    var themeSystem: String { pick("跟随系统", "System") }
    var themeLight: String { pick("浅色", "Light") }
    var themeDark: String { pick("深色", "Dark") }
    var languageLabel: String { pick("语言", "Language") }
    var languageSystem: String { pick("跟随系统", "System") }
    var languageZh: String { "简体中文" }
    var languageEn: String { "English" }
    var pinTelemetryDefault: String { pick("串流时默认固定性能指标", "Pin compact metrics overlay by default") }
    var hudIdleOpacity: String { pick("悬浮球静置透明度", "Floating pill idle opacity") }

    var settingsSecurity: String { pick("本机与安全", "Identity & Security") }
    var deviceNameLabel: String { pick("本机名称", "Device Name") }
    var customPinLabel: String { pick("自定义 6 位验证码", "Custom 6-Digit Code") }
    var autoHidePinLabel: String { pick("启动时自动隐藏验证码", "Hide code on launch") }
    var revokeTrust: String { pick("移除", "Revoke") }

    var settingsVideo: String { pick("画面与编码", "Video & Quality") }
    var preferredCodecLabel: String { pick("优先编码格式", "Preferred Codec") }
    var codecAuto: String { pick("自动", "Auto") }
    var defaultPresetLabel: String { pick("默认画面规格", "Default Resolution") }
    var maxBitrateLabel: String { pick("最高码率上限", "Max Bitrate") }
    var defaultYuv444Label: String { pick("默认开启真彩 4:4:4", "Enable 4:4:4 color by default") }
    var defaultHdrLabel: String { pick("默认开启 HDR", "Enable HDR by default") }
    var autoMatchResLabel: String { pick("连接时自动匹配本机分辨率", "Auto-match display resolution on connect") }
    var viewOnlyModeLabel: String { pick("只读观看模式（禁止发送键鼠输入）", "View-only mode (disable input forwarding)") }

    var settingsNetworkInput: String { pick("触控与操控", "Input & Mapping") }
    var hostPortLabel: String { pick("本机监听端口", "Listen Port") }
    var relayServerLabel: String { pick("中继服务器地址", "Relay Server") }
    var relayPlaceholder: String { pick("留空则优先直连", "Optional host:port") }
    var apply: String { pick("保存", "Save") }
    var preferIPv6Label: String { pick("优先使用 IPv6 直连", "Prefer direct IPv6") }
    var enableMdnsLabel: String { pick("局域网自动发现附近设备", "Auto-discover nearby LAN devices") }
    var sensitivityLabel: String { pick("指针灵敏度", "Pointer Sensitivity") }
    var scrollSpeedLabel: String { pick("滚动速度", "Scroll Speed") }
    var inertiaDecayLabel: String { pick("惯性衰减", "Inertia Decay") }
    var naturalScrollLabel: String { pick("自然滚动", "Natural Scrolling") }
    var tapToClickLabel: String { pick("轻点点击", "Tap to Click") }
    var voiceSpeakerIntercomLabel: String { pick("被控时允许通过本机扬声器播放对讲语音", "Play remote intercom voice on host speakers") }

    var settingsDiagnostics: String { pick("网络与权限诊断", "Network & Diagnostics") }
    var recheckDiagnostics: String { pick("重新检测", "Refresh") }
    var diagScreenRecording: String { pick("屏幕录制权限", "Screen Recording") }
    var diagAccessibility: String { pick("辅助功能权限", "Accessibility") }
    var diagMicrophone: String { pick("麦克风权限", "Microphone") }
    var diagMetal: String { pick("图形渲染与 HDR", "Metal & Display") }
    var diagVideoToolbox: String { pick("硬件视频编解码", "Hardware Video Codec") }
    var diagVirtualDisplay: String { pick("虚拟扩展屏能力", "Virtual Display") }
    var diagVirtualMic: String { pick("虚拟麦克风设备", "Virtual Mic Routing") }
    var diagNetwork: String { pick("本机网络地址", "Local Network") }
    var diagGranted: String { pick("已授权", "Granted") }
    var diagNeedsGrant: String { pick("未授权", "Not Granted") }
    var diagReady: String { pick("可用", "Ready") }
    var diagUnavailable: String { pick("不可用", "Unavailable") }
    var openSettings: String { pick("系统设置", "Open Settings") }
    var authorize: String { pick("立即授权", "Authorize") }

    // MARK: - Menu Bar & Commands

    var openMainWindow: String { pick("打开主窗口", "Open Velox Remote") }
    var startHostMenu: String { pick("开启允许控制本机", "Enable Remote Control") }
    var stopHostMenu: String { pick("暂停允许控制本机", "Pause Remote Control") }
    var quitApp: String { pick("退出 Velox Remote", "Quit Velox Remote") }
}
