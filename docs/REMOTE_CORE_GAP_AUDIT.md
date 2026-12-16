# Velox Remote 与网易 UU 远程的核心功能差距

2026-12-16 · 当前工作区源码，尚无 Git 提交。范围包括 Android、HarmonyOS 控制端，Windows、macOS 控制端和被控端，以及共享 Rust 核心和中继服务。对比依据为文末的网易公开资料。产品宣传的帧率、线路和设备兼容性未做同环境实测，以下不推断 UU 的内部实现。

**建议优先修复光标、点击、组合键和输入释放。** Android 连到 Mac 时，用户可能看见画面却看不见远端指针。即使有指针，跨通道发送的位置与点击也可能先后颠倒。现有 [README](../README.md) 的完成度表不足以判定这些路径可用。

已有基础包括 QUIC、局域网发现、打洞与中继、自动重连、视频纠错与关键帧请求、码率自适应、文本输入、键码转换、触控板、虚拟键位、手柄与音频传输、剪贴板和文件队列。下文按用户操作检查各环节是否衔接。**复现**指直接调用当前 Rust 库得到了对应事件，**源码**指代码可以确定的行为或缺项，**风险**指触发概率和系统端表现尚需实机验证。优先级依据是影响范围与误操作成本。

## P0　先让基础操作可靠

| 场景 | 检查结果与代码位置 | 修复及验收 |
| --- | --- | --- |
| Android 控制 Mac，触控板移动后定位 | **源码**　Mac [采集](../platforms/macos/Sources/VeloxMedia/Capture/ScreenCaptureEngine.swift#L687)关闭了画面内光标。Android [接收回调](../platforms/android/app/src/main/java/com/velox/remote/data/VeloxRepository.kt#L1009)写入 [cursorOverlay](../platforms/android/app/src/main/java/com/velox/remote/ui/stream/StreamViewModel.kt#L52)，[串流画布](../platforms/android/app/src/main/java/com/velox/remote/ui/stream/StreamScreen.kt#L437)没有订阅或绘制。自动锁鼠只决定是否捕获实体鼠标。鸿蒙已有[光标层](../platforms/harmonyos/features/stream/src/main/ets/views/StreamView.ets#L393)。 | 在视频视口内按热点绘制，缓存形状。验证移动、指针变形、横竖屏变化和进入锁鼠模式时的显隐。 |
| 点选远处按钮、拖动放下 | **风险**　[实体鼠标](../crates/vx-ffi/src/lib.rs#L1541)先提交可靠按键，再发坐标数据报。[直触](../crates/vx-ffi/src/lib.rs#L305)即使先提交位置也没有跨通道顺序保证。[接收端](../crates/vx-net/src/transport.rs#L1079)直接执行移动，未用[发送序号](../crates/vx-net/src/transport.rs#L2052)处理旧绝对坐标。按键事件只带按钮和按放信息。 | 绝对点击的按下和释放都携带当时坐标，同一次处理先定位再按放，过滤过期绝对位置。相对位移单独处理。用乱序、丢包和两个相隔很远的目标验证落点。 |
| 工具栏 Alt+Tab、Win+D、Cmd+Space 和办公宏 | **源码**　[Android](../platforms/android/app/src/main/java/com/velox/remote/domain/model/DisplayPreset.kt#L161)和[鸿蒙](../platforms/harmonyos/features/stream/src/main/ets/components/FloatingHud.ets#L888)使用 Windows VK。[普通键](../crates/vx-ffi/src/lib.rs#L1599)会翻译，[组合键](../crates/vx-ffi/src/lib.rs#L1671)原样发送，[主机](../crates/vx-net/src/transport.rs#L1249)拆成主键按放。Windows [普通注入](../platforms/windows/src/media/HostInputInjector.cpp#L531)除特殊分支外未按下修饰键，已有的 [InjectComboKeys](../platforms/windows/src/media/HostInputInjector.cpp#L577)未走到。Mac [低位键码](../platforms/macos/Sources/VeloxMedia/Input/HostInputInjector.swift#L547)直接当 CG 键码，例见[空格在两端分别为 0x20 和 0x31](../crates/vx-input/src/keymap.rs#L164)。 | 定义组合键源键码，统一翻译，在主机按序按下和逆序释放修饰键，保留用户实际按住的键。分别验证切窗、显示桌面、搜索和复制粘贴，确认应用没有收到裸字母。 |
| 按住 W、Shift 或鼠标时中断会话 | **风险**　[主动断开](../crates/vx-ffi/src/lib.rs#L1285)清的是本端触摸等状态。[会话退出](../crates/vx-net/src/transport.rs#L1371)回调只传剩余人数，[Windows 清理](../platforms/windows/src/ui/VeloxAppState.cpp#L612)恢复显示和音频等，没看到按来源释放按键和手柄的逻辑。[切换键位方案](../crates/vx-input/src/virtual_keymap.rs#L157)也直接清空 WASD 状态。 | 按会话维护按下集合，失焦、取消、热拔插、切方案和异常断连时释放该来源的输入。双端同时控制时，一端退出不能打断另一端仍按住的键。 |

## P1　补齐移动操作与游戏输入

| 能力 | 现状与差距 | 验收重点 |
| --- | --- | --- |
| 双指缩放、拖动画面、长按 | **复现**　[直触](../crates/vx-input/src/touch.rs#L522)第一指立即按下左键，第二指取消左键后用质心滚动。右键判定只在 Move 执行。未找到移动端双指缩放及缩放后的反向坐标转换。 | 分开处理本地缩放和远端滚动。双指放大后点选文字，目标与手指重合。静止长按只触发预期操作。 |
| 自建 WASD、向下滚轮 | **复现**　[Android 选项](../platforms/android/app/src/main/java/com/velox/remote/domain/model/VirtualKeymap.kt#L104)和[鸿蒙 WASD](../platforms/harmonyos/features/stream/src/main/ets/components/VirtualKeymapOverlay.ets#L45)给摇杆写 0，生成 [Android 随机 ID](../platforms/android/app/src/main/java/com/velox/remote/ui/stream/VirtualGamepadOverlay.kt#L535) 或[鸿蒙时间 ID](../platforms/harmonyos/features/stream/src/main/ets/components/VirtualKeymapOverlay.ets#L263)。[核心](../crates/vx-input/src/virtual_keymap.rs#L248)看 ID 是否含 wasd 或键码是否等于 1。Android Wheel- 写 0，同时[点击轴值](../platforms/android/app/src/main/java/com/velox/remote/ui/stream/VirtualGamepadOverlay.kt#L762)也是 0。 | 用明确的摇杆类型和轮向字段，兼容旧配置。新建、保存、重载后上下左右、斜向、回中、正反滚轮都要测试。 |
| 标准虚拟手柄 | **复现**　[内置 Xbox 方案](../crates/vx-input/src/virtual_keymap.rs#L388)有控件，ABXY 实际绑定键盘。Android [完整手柄层](../platforms/android/app/src/main/java/com/velox/remote/ui/stream/VirtualGamepadOverlay.kt#L231)只在方案控件为空时出现。鸿蒙[串流页](../platforms/harmonyos/features/stream/src/main/ets/views/StreamView.ets#L413)使用通用键位层。[两个摇杆](../crates/vx-input/src/virtual_keymap.rs#L294)每次发送都把另一侧清零，[Windows](../platforms/windows/src/media/HostInputInjector.cpp#L602)按整份状态更新。 | 保留独立的键鼠模拟方案。标准手柄应合并按键、双摇杆和扳机状态，用系统手柄面板验证同时按 A、移动左杆、转动右杆。 |
| 多个实体手柄、震动 | **源码**　[Windows](../platforms/windows/src/ui/StreamPage.xaml.cpp#L629)轮询多个槽位。[Android](../platforms/android/app/src/main/java/com/velox/remote/MainActivity.kt#L268)和[鸿蒙](../platforms/harmonyos/features/stream/src/main/ets/input/HardwareInputBridge.ets#L146)实体手柄固定发往 0，Android [震动](../platforms/android/app/src/main/java/com/velox/remote/data/VeloxRepository.kt#L1004)没有向执行函数传入手柄编号。Mac 作为被控端仅调用[可选回调](../platforms/macos/Sources/VeloxMedia/Input/HostInputInjector.swift#L141)，仓库内未找到赋值。 | 维护设备与槽位映射，震动仅返回目标设备。Windows 需验证 ViGEmBus 可用性。Mac 若不支持虚拟手柄，应在能力协商时说明。 |
| 方案编辑、分享和宏 | **复现及源码**　有四套[本地预设](../crates/vx-input/src/virtual_keymap.rs#L384)和 JSON 保存。Android [添加控件](../platforms/android/app/src/main/java/com/velox/remote/ui/stream/VirtualGamepadOverlay.kt#L478)限快捷候选，鸿蒙[宏](../platforms/harmonyos/features/stream/src/main/ets/components/VirtualKeymapOverlay.ets#L277)写固定两步，[执行器](../crates/vx-input/src/virtual_keymap.rs#L303)不读取 delay_ms。未见 UU 提供的按游戏选方案、分享码导入和完整键鼠选择。 | 先支持完整按键和有时序、可停止的宏，再加方案导入导出、版本兼容和游戏索引。 |
| 外接键鼠和游戏视角 | **源码及风险**　Android 有[鼠标捕获](../platforms/android/app/src/main/java/com/velox/remote/ui/stream/StreamScreen.kt#L382)和[实体键盘转发](../platforms/android/app/src/main/java/com/velox/remote/MainActivity.kt#L202)，缺少 UU 帮助页列出的系统快捷键替代选项。鸿蒙[鼠标处理](../platforms/harmonyos/features/stream/src/main/ets/input/HardwareInputBridge.ets#L289)仅发绝对坐标，滚轮值为零。鸿蒙[摇杆](../platforms/harmonyos/features/stream/src/main/ets/components/VirtualKeymapOverlay.ets#L318)在处理 Up 前检查 touches 为空，可能漏掉最后一次释放。 | 验证修饰键替代、滚轮、锁鼠后连续转向、组合拖动和松手回中。区分系统拦截与应用未转发。 |

## P1　连接、画面和音频的后端差距

| 场景 | 源码证据与用户影响 | 验收标准 |
| --- | --- | --- |
| 公网按设备 ID 连接 | 已有自建目录、打洞和中继。[解析设备 ID](../crates/vx-ffi/src/lib.rs#L613)依赖配置。Windows [启动时](../platforms/windows/src/ui/VeloxAppState.cpp#L131)未看到把偏好中的 relay_addr 传入引擎。[设置页](../platforms/windows/src/ui/SettingsPage.xaml.cpp#L434)调用的 [setter](../crates/vx-ffi/src/lib.rs#L947)只更新状态，实际[注册](../crates/vx-ffi/src/lib.rs#L1091)发生在启动被控端时。运行中换地址可能显示已更新，主机仍未在新目录上线。仅凭仓库无法判断是否另有运营节点。 | 明确区分已保存、注册中、在线和失败。首次配置、换地址、清除、重启后，以不同网络下的第二台设备验证可达性。 |
| 编码兼容与真实画质 | [客户端](../crates/vx-net/src/transport.rs#L1575)发送 requested_codecs，[主机](../crates/vx-net/src/transport.rs#L854)未使用该字段选择编码。[应答](../crates/vx-net/src/transport.rs#L949)将客户端能力回填为 4:4:4 和 HDR 支持，虚拟屏固定为真。[Windows 编码器](../platforms/windows/src/ui/VeloxAppState.cpp#L781)按主机偏好初始化。高刷预设不能证明硬件实际达到了标称帧率。 | 取采集、编码、解码和显示能力交集，返回最终生效参数和降级原因。用不支持 AV1 或 HDR 的客户端测首帧、降级和重连。 |
| 设置是否真正生效 | [显示与音频请求](../crates/vx-net/src/transport.rs#L1182)调用平台回调后直接回传请求状态。Windows [显示切换](../platforms/windows/src/ui/VeloxAppState.cpp#L472)和[音频切换](../platforms/windows/src/ui/VeloxAppState.cpp#L594)在线程中执行，硬件失败可能晚于成功提示。 | 为请求增加完成、失败和超时反馈。移除虚拟屏或虚拟音频设备时，界面回退到真实状态并提示原因。 |
| 多屏及多客户端 | 支持选屏和组合视图。[Windows 第二窗口](../platforms/windows/src/ui/VeloxAppState.cpp#L681)向两路解码器提交同一个视频单元。Mac [第二窗口](../platforms/macos/Sources/VeloxRemoteApp/Views/StreamWindowView.swift#L154)复用控制器选屏。[主机](../crates/vx-net/src/transport.rs#L478)向所有连接分发同一帧，[网络反馈](../crates/vx-net/src/transport.rs#L1344)调整共享编码目标。独立分屏与每个客户端独立画质仍有缺口。 | 显示器 A、B 各显示不同内容，双窗口互不切换对方的画面，鼠标命中各自屏幕。加入慢速观看端后测原控制端的延迟与帧率。可采用独立流或组合画面分区裁剪。 |
| 麦克风直连 | 已有双向 Opus。Windows [控制端](../platforms/windows/src/ui/VeloxAppState.cpp#L1272)按开关启动采集，[被控端](../platforms/windows/src/media/WasapiAudioEngine.cpp#L1001)依赖可用虚拟音频端点。未见 UU 帮助页说明的被控应用调用麦克风才触发录音的机制。 | 在 Windows 被控端打开、关闭会议软件，核对是否按需采集、停止，缺驱动或无权限时给出明确提示。 |

## P2　扩展体验

- **文件断点续传。** 目前能在同一传输中[暂停和继续](../crates/vx-sync/src/file_transfer.rs#L112)。[接收端](../crates/vx-sync/src/file_transfer.rs#L695)重新创建临时文件，从第 0 块读起。未见断线重连后协商已校验块的路径。应测试传输中断、重启应用、只补齐剩余块及最终校验。
- **方案分发和平台覆盖。** 先解决现有配置的输入正确性，再考虑游戏方案库、分享码及跨设备配置。仓库未见独立 iOS、Linux 桌面和 TV 客户端工程。公开产品覆盖范围见下方网易游戏页。

## 验证记录

在 macOS 上运行 `cargo test --workspace --release --locked --offline`，33 项通过，0 项失败。沙箱首次阻止 UDP 绑定，获准后在沙箱外重跑通过。测试覆盖协议、输入、网络、FFI、同步等。[现有快捷键回环测试](../crates/vx-ffi/tests/ffi_tests.rs#L335)检查调用结果和[收到的事件数量](../crates/vx-ffi/tests/ffi_tests.rs#L419)，无法验证系统最终执行的快捷键。未对 Windows、Android、鸿蒙或双机 Mac 做实机联调，未测公网延迟和稳定帧率。

另用当前 `vx-input` release 库运行临时事件测试。没有向真实桌面注入按键。下列输入可直接转成回归用例。

| 测试输入 | 当前结果 |
| --- | --- |
| Windows 目标，内置 fps_wasd 与新建 w_42 摇杆，后者 key_code 为 0，均向上推 | 前者产生 W 按下，后者产生 Gamepad，左杆 Y 为 -1 |
| Wheel- 按钮，key_code 为 0，点击时双轴均为 0 | MouseWheel 的 Y 为 0，接收端过滤此增量 |
| C、空格两步宏，第二步 delay_ms 为 40 | 一次调用立即返回全部四个按放事件，[分发层](../crates/vx-ffi/src/lib.rs#L2148)也没有调度延迟 |
| 直触在同一位置按下 800 毫秒后抬起 | 只产生左键按放。若在 790 毫秒补一个同坐标 Move，会先释放左键，再右击 |
| 默认 xbox_standard 的 pad_a 按下 | Keyboard 32，即空格，手柄按钮为 0 |
| 同一方案左杆 X 为 0.5，保持不放，再发右杆 X 为 0.4 | 两次报告的左右杆 X 分别为 (0.5, 0) 与 (0, 0.4)，第二次清掉了左杆 |

## 网易公开对照资料

- [按键映射](https://uuyc.163.com/features/keyboard)描述缩放、多点触控、虚拟鼠标、3D 视角、宏和方案导入分享。
- [远程游戏](https://uuyc.163.com/games)描述外接键鼠、最多四个手柄、震动、云键位和画质选项。[安卓外设帮助](https://uuyc.163.com/help/20241203/40221_1197697.html)同时列出了系统限制。
- [远程办公](https://uuyc.163.com/features/work)与[多屏协作](https://uuyc.163.com/blog/20261103-dwde.html)描述独立窗口、虚拟屏、文件续传、线路及画质能力。
- [麦克风直连帮助](https://uuyc.163.com/help/20260210/42867_1286300.html)说明按需录音和 Windows 被控端要求。
