/**
 * @velox/core_napi — Layer 1 Static HAR Facade for HarmonyOS NEXT (API 12+)
 *
 * Strictly Layer 1 (commons): imports ONLY the local native module libvx_ohos_bridge.so.
 * Zero upward imports from higher layers.
 */

import vxNative from 'libvx_ohos_bridge.so';
import type {
  NativeClipboardImageEvent,
  NativeCursorUpdate,
  NativeDiagnostics,
  NativeLocalIdentity,
  NativePinResult,
  NativeRumbleEvent,
  NativeTelemetrySnapshot,
  NativeTransferStartResult
} from 'libvx_ohos_bridge.so';

/** Native shared library name passed to XComponent({ libraryname: VELOX_NATIVE_LIB_NAME }) */
export const VELOX_NATIVE_LIB_NAME: string = 'vx_ohos_bridge';

/** Canonical streaming XComponent surface ID */
export const VELOX_STREAM_SURFACE_ID: string = 'velox_video_surface';

/** Multi-monitor combined virtual view sentinel matching VX_MONITOR_ALL_COMBINED */
export const VX_MONITOR_ALL_COMBINED: number = 0xFFFFFFFF;

/** Frozen return status codes matching include/vx_core.h */
export enum VxStatus {
  OK = 0,
  ERR_INVALID_ARG = -1,
  ERR_NOT_CONNECTED = -2,
  ERR_AUTH_FAILED = -3,
  ERR_IO = -4,
  ERR_INTERNAL = -5,
  ERR_BUFFER_TOO_SMALL = -6,
  ERR_PANIC = -99
}

/** Frozen connection state codes matching include/vx_core.h */
export enum VxConnectionState {
  DISCONNECTED = 0,
  CONNECTING = 1,
  CONNECTED_LAN = 2,
  CONNECTED_IPV6 = 3,
  CONNECTED_P2P = 4,
  CONNECTED_RELAY = 5
}

/** Mobile touch interaction modes matching include/vx_core.h */
export enum VxTouchMode {
  TRACKPAD = 0,
  DIRECT = 1
}

/** Touch event phases matching include/vx_core.h */
export enum VxTouchPhase {
  DOWN = 0,
  MOVE = 1,
  UP = 2,
  CANCEL = 3
}

/** Canonical keycode domains matching VX_KEY_DOMAIN_* in include/vx_core.h */
export enum VxKeyDomain {
  HID = 0,
  WIN_VK = 1,
  MACOS_CG = 2,
  ANDROID = 3,
  OHOS = 4
}

/** Operating system identifiers matching VX_OS_* in include/vx_core.h */
export enum VxOsKind {
  UNKNOWN = 0,
  MACOS = 1,
  WINDOWS = 2,
  ANDROID = 3,
  HARMONYOS = 4,
  LINUX = 5
}

/** Async file/folder transfer control actions matching VX_TRANSFER_* */
export enum VxTransferAction {
  PAUSE = 1,
  RESUME = 2,
  CANCEL = 3
}

/** Clipboard image formats matching VX_IMAGE_FORMAT_* */
export enum VxImageFormat {
  RGBA8 = 0,
  PNG = 1
}

/** Remote host power control actions matching VX_POWER_* */
export enum VxPowerAction {
  LOCK = 1,
  SLEEP = 2,
  REBOOT = 3,
  SHUTDOWN = 4
}

/** Stylus / M-Pencil phases matching VX_PEN_* */
export enum VxPenPhase {
  HOVER = 0,
  DOWN = 1,
  MOVE = 2,
  UP = 3
}

/** Stylus / M-Pencil tool flag bitmasks matching VX_PEN_FLAG_* */
export class VxPenFlag {
  static readonly ERASER: number = 1 << 0;
  static readonly IN_CONTACT: number = 1 << 1;
  static readonly BARREL: number = 1 << 2;
}

/** Mobile gyroscope aiming modes matching VX_GYRO_MODE_* */
export enum VxGyroMode {
  OFF = 0,
  MOUSE_REL = 1,
  RIGHT_STICK = 2
}

/** Video codec & frame capability flags matching include/vx_core.h */
export class VxCodecFlags {
  static readonly HEVC: number = 1 << 0;
  static readonly AV1: number = 1 << 1;
  static readonly FRAME_KEYFRAME: number = 1 << 2;
  static readonly FRAME_YUV444: number = 1 << 3;
  static readonly FRAME_HDR10: number = 1 << 4;
  static readonly FRAME_HDR_VIVID: number = 1 << 5;
  static readonly H264: number = 1 << 6;
}

/** Mouse button bitmasks matching include/vx_core.h */
export class VxMouseButton {
  static readonly LEFT: number = 1 << 0;
  static readonly RIGHT: number = 1 << 1;
  static readonly MIDDLE: number = 1 << 2;
  static readonly X1: number = 1 << 3;
  static readonly X2: number = 1 << 4;
}

/** Keyboard modifier bitmasks matching include/vx_core.h */
export class VxKeyModifier {
  static readonly SHIFT: number = 1 << 0;
  static readonly CTRL: number = 1 << 1;
  static readonly ALT: number = 1 << 2;
  static readonly META: number = 1 << 3;
}

/** XInput/SDL compatible virtual gamepad bitmasks matching include/vx_core.h */
export class VxGamepadButton {
  static readonly DPAD_UP: number = 1 << 0;
  static readonly DPAD_DOWN: number = 1 << 1;
  static readonly DPAD_LEFT: number = 1 << 2;
  static readonly DPAD_RIGHT: number = 1 << 3;
  static readonly START: number = 1 << 4;
  static readonly BACK: number = 1 << 5;
  static readonly LEFT_THUMB: number = 1 << 6;
  static readonly RIGHT_THUMB: number = 1 << 7;
  static readonly LEFT_SHOULDER: number = 1 << 8;
  static readonly RIGHT_SHOULDER: number = 1 << 9;
  static readonly GUIDE: number = 1 << 10;
  static readonly A: number = 1 << 12;
  static readonly B: number = 1 << 13;
  static readonly X: number = 1 << 14;
  static readonly Y: number = 1 << 15;
}

/** Engine startup configuration JSON contract (docs/OPEN_SOURCE_STACK.md §5.2) */
export interface VxEngineConfig {
  device_name?: string;
  os_type?: string;
  data_dir?: string;
  relay_addr?: string;
  stun_server?: string;
  receive_dir?: string;
  preferred_codec?: string;
  enable_mdns?: boolean;
  enable_ipv6?: boolean;
  enable_os_clipboard?: boolean;
  max_bitrate_kbps?: number;
}

/** Local 9-digit Device ID + 6-digit Verify PIN identity */
export interface VxLocalIdentity {
  status: number;
  deviceId: string;
  displayId: string;
  verifyPin: string;
  displayPin: string;
}

/** Peer device capabilities returned by vx_engine_poll_devices_json */
export interface VxDeviceCapabilities {
  max_width: number;
  max_height: number;
  max_hz: number;
  hevc: boolean;
  av1: boolean;
  yuv444: boolean;
  hdr: boolean;
}

/** Discovered or saved peer device returned by vx_engine_poll_devices_json */
export interface VxDiscoveredDevice {
  device_id: string;
  display_id: string;
  name: string;
  os: string;
  os_code?: number;
  addresses: string[];
  port: number;
  route_hint: string;
  online: boolean;
  trusted: boolean;
  capabilities: VxDeviceCapabilities;
  mac_addrs?: string[];
  rtt_ms?: number;
  last_seen_unix_ms: number;
}

/** Session event entry returned by vx_engine_poll_events_json */
export interface VxSessionEvent {
  type: string;
  state?: number;
  peer_id?: string;
  route?: string;
  filename?: string;
  path?: string;
  bytes?: number;
  blake3_ok?: boolean;
  mbps?: number;
  code?: number;
  message?: string;
  timestamp_ms: number;
}

/** Remote host display descriptor returned by vx_client_poll_monitors_json */
export interface VxMonitorInfo {
  index: number;
  id: string;
  name: string;
  width: number;
  height: number;
  hz: number;
  is_primary: boolean;
  is_virtual: boolean;
}

/** Single step in a custom virtual keymap macro */
export interface VxMacroStep {
  key_code: number;
  modifiers: number;
  delay_ms: number;
  is_mouse: boolean;
}

/** Custom virtual keymap overlay widget (matches crates/vx-input/src/virtual_keymap.rs) */
export interface VxKeymapWidget {
  id: string;
  label: string;
  kind: string;
  norm_x: number;
  norm_y: number;
  size_scale: number;
  opacity: number;
  key_code: number;
  modifiers: number;
  macro_steps: VxMacroStep[];
}

/** Custom virtual keymap profile / preset */
export interface VxKeymapProfile {
  id: string;
  name: string;
  builtin: boolean;
  description: string;
  widgets: VxKeymapWidget[];
}

/** Single remote directory entry returned by vx_fs_poll_listing_json */
export interface VxFsEntry {
  name: string;
  path: string;
  is_dir: boolean;
  size_bytes: number;
  modified_unix_ms: number;
}

/** Remote directory listing returned by vx_fs_poll_listing_json */
export interface VxFsListing {
  req_id: number;
  path: string;
  parent?: string | null;
  entries: VxFsEntry[];
  error?: string | null;
}

/** Async file/folder transfer record returned by vx_sync_poll_transfers_json */
export interface VxTransferRecord {
  transfer_id: number;
  direction: string;
  name: string;
  local_path: string;
  remote_path: string;
  is_dir: boolean;
  bytes_done: number;
  total_bytes: number;
  files_done: number;
  total_files: number;
  progress: number;
  mbps: number;
  state: string;
  blake3_hex?: string | null;
  error?: string | null;
}

/** Status + transferId result returned by syncPushPath / syncPullPath */
export interface VxTransferStartResult {
  status: number;
  transferId: number;
}

/** Client capability advertisement parameters for vx_client_set_capabilities */
export interface VxClientCapabilitiesConfig {
  nativeWidth?: number;
  nativeHeight?: number;
  nativeHz?: number;
  supportsYuv444?: boolean;
  supportsAv1?: boolean;
  supportsHdr?: boolean;
  autoMatchResolution?: boolean;
  viewOnly?: boolean;
}

/** Live telemetry snapshot mirroring VxTelemetrySnapshot in include/vx_core.h */
export interface VxTelemetrySnapshot {
  status: number;
  connectionState: number;
  currentFps: number;
  encodeLatencyMs: number;
  decodeLatencyMs: number;
  networkRttMs: number;
  bitrateMbps: number;
  packetLossPct: number;
  fecRecoveredFrames: number;
  remoteWidth: number;
  remoteHeight: number;
  remoteHz: number;
  activeMonitor: number;
  monitorCount: number;
  virtualDisplayOn: boolean;
  privacyBlankOn: boolean;
  yuv444On: boolean;
  hdrOn: boolean;
  fileTransferProgress: number;
  fileTransferMbps: number;
  hostAudioMuted: boolean;
  micPassthroughOn: boolean;
  hostCursorCaptured: boolean;
  connectedClients: number;
  reconnecting: boolean;
  idleVrrActive: boolean;
}

/** Rust vx-input touch physics parameters */
export interface VxTouchConfig {
  sensitivity: number;
  scrollSpeed: number;
  inertiaDecay: number;
  naturalScroll: boolean;
  tapToClick: boolean;
}

/** Host display/codec negotiation parameters */
export interface VxDisplayConfig {
  monitorIdx: number;
  width: number;
  height: number;
  refreshHz: number;
  virtualDisplay: boolean;
  privacyBlank: boolean;
  yuv444: boolean;
  hdr: boolean;
}

/** Dual-motor gamepad haptic rumble event dispatched via napi_threadsafe_function */
export interface VxRumbleEvent {
  gamepadId: number;
  lowFreq: number;
  highFreq: number;
  durationMs: number;
}

/** Separated hardware cursor update dispatched via napi_threadsafe_function */
export interface VxCursorUpdate {
  normX: number;
  normY: number;
  visible: boolean;
  shapeHash: string;
  width: number;
  height: number;
  hotX: number;
  hotY: number;
  hasBitmap: boolean;
  bgraBuffer?: ArrayBuffer;
}

/** Rich clipboard image event dispatched via napi_threadsafe_function */
export interface VxClipboardImageEvent {
  width: number;
  height: number;
  format: number;
  data: ArrayBuffer;
}

/** Live C++ NDK media diagnostics (XComponent, AVCodec, OHAudio) */
export interface VxNativeDiagnostics {
  engineInitialized: boolean;
  surfaceReady: boolean;
  surfaceId: string;
  surfaceWidth: number;
  surfaceHeight: number;
  decoderActive: boolean;
  decoderCodec: string;
  decoderLowLatency: boolean;
  decoderHdrMode: string;
  decoderColorSpace: string;
  decodedFrames: number;
  lastDecodeLatencyMs: number;
  yuv444ClampedCount: number;
  audioRendererActive: boolean;
  audioFastMode: boolean;
  audioCapturerActive: boolean;
  audioSampleRate: number;
  audioChannels: number;
  audioUnderruns: number;
}

/** Callback handlers invoked safely on the ArkTS main thread via napi_threadsafe_function */
export interface VxClientEventCallbacks {
  onClipboardText?: (text: string) => void;
  onClipboardImage?: (image: VxClipboardImageEvent) => void;
  onClipboardFiles?: (paths: string[]) => void;
  onRumble?: (event: VxRumbleEvent) => void;
  onCursorUpdate?: (cursor: VxCursorUpdate) => void;
}

/** Formats a 9-digit Device ID as "XXX XXX XXX" for tabular-numeral display */
export function formatDeviceIdGrouped(raw: string): string {
  const digits: string = raw.replace(/[^0-9]/g, '');
  if (digits.length === 9) {
    return `${digits.slice(0, 3)} ${digits.slice(3, 6)} ${digits.slice(6, 9)}`;
  }
  return digits.length > 0 ? digits : raw;
}

/** Formats a 6-digit Verify PIN as "XXX XXX" for tabular-numeral display */
export function formatPinGrouped(raw: string): string {
  const digits: string = raw.replace(/[^0-9]/g, '');
  if (digits.length === 6) {
    return `${digits.slice(0, 3)} ${digits.slice(3, 6)}`;
  }
  return digits.length > 0 ? digits : raw;
}

/** Maps numeric VxConnectionState to human-readable route tag */
export function connectionStateToRouteLabel(state: number): string {
  switch (state) {
    case VxConnectionState.CONNECTED_LAN:
      return 'LAN';
    case VxConnectionState.CONNECTED_IPV6:
      return 'IPv6';
    case VxConnectionState.CONNECTED_P2P:
      return 'P2P';
    case VxConnectionState.CONNECTED_RELAY:
      return 'Relay';
    case VxConnectionState.CONNECTING:
      return 'Connecting';
    default:
      return 'Disconnected';
  }
}

/** Creates a zeroed disconnected telemetry snapshot */
export function createEmptyTelemetrySnapshot(): VxTelemetrySnapshot {
  return {
    status: VxStatus.ERR_NOT_CONNECTED,
    connectionState: VxConnectionState.DISCONNECTED,
    currentFps: 0,
    encodeLatencyMs: 0,
    decodeLatencyMs: 0,
    networkRttMs: 0,
    bitrateMbps: 0,
    packetLossPct: 0,
    fecRecoveredFrames: 0,
    remoteWidth: 0,
    remoteHeight: 0,
    remoteHz: 0,
    activeMonitor: 0,
    monitorCount: 0,
    virtualDisplayOn: false,
    privacyBlankOn: false,
    yuv444On: false,
    hdrOn: false,
    fileTransferProgress: 0,
    fileTransferMbps: 0,
    hostAudioMuted: false,
    micPassthroughOn: false,
    hostCursorCaptured: false,
    connectedClients: 0,
    reconnecting: false,
    idleVrrActive: false
  };
}

/**
 * Strongly typed ArkTS facade over libvx_ohos_bridge.so (HarmonyOS NEXT NDK + Rust libvx_ffi.so).
 */
export class VeloxCoreClient {
  /** Initialize the underlying Rust VxEngine with the §5.2 config JSON contract */
  public createEngine(config: VxEngineConfig): number {
    const normalized: VxEngineConfig = {
      device_name: config.device_name ?? 'HarmonyOS Device',
      os_type: config.os_type ?? 'harmonyos',
      data_dir: config.data_dir,
      relay_addr: config.relay_addr,
      stun_server: config.stun_server,
      receive_dir: config.receive_dir,
      preferred_codec: config.preferred_codec ?? 'hevc',
      enable_mdns: config.enable_mdns ?? true,
      enable_ipv6: config.enable_ipv6 ?? true,
      enable_os_clipboard: config.enable_os_clipboard ?? false,
      max_bitrate_kbps: config.max_bitrate_kbps ?? 120000
    };
    return vxNative.createEngine(JSON.stringify(normalized));
  }

  /** Destroy the Rust VxEngine and release native media/TSFN resources */
  public destroyEngine(): void {
    vxNative.destroyEngine();
  }

  /** Returns true when a Rust VxEngine handle is active */
  public isInitialized(): boolean {
    return vxNative.isEngineInitialized();
  }

  /** Retrieve the local 9-digit Device ID and 6-digit Verify PIN */
  public getLocalIdentity(): VxLocalIdentity {
    const raw: NativeLocalIdentity = vxNative.getLocalIdentity();
    return {
      status: raw.status,
      deviceId: raw.deviceId,
      displayId: formatDeviceIdGrouped(raw.deviceId),
      verifyPin: raw.verifyPin,
      displayPin: formatPinGrouped(raw.verifyPin)
    };
  }

  /** Rotate and return a fresh random 6-digit Verify PIN */
  public refreshVerifyPin(): VxLocalIdentity {
    const pinRes: NativePinResult = vxNative.refreshVerifyPin();
    const idRes: NativeLocalIdentity = vxNative.getLocalIdentity();
    const pin: string = pinRes.status === VxStatus.OK ? pinRes.verifyPin : idRes.verifyPin;
    return {
      status: pinRes.status,
      deviceId: idRes.deviceId,
      displayId: formatDeviceIdGrouped(idRes.deviceId),
      verifyPin: pin,
      displayPin: formatPinGrouped(pin)
    };
  }

  /** Set a custom 6-digit Verify PIN */
  public setVerifyPin(customPin: string): number {
    return vxNative.setVerifyPin(customPin);
  }

  /** Mark or unmark a remote 9-digit Device ID as trusted */
  public trustDevice(deviceId: string, trusted: boolean): number {
    return vxNative.trustDevice(deviceId, trusted);
  }

  /** Configure standalone vx-relay signaling/relay server address (host:port) */
  public setRelayServer(relayAddr: string): number {
    return vxNative.setRelayServer(relayAddr);
  }

  /** Poll raw JSON array string of discovered LAN/IPv6/WAN/saved peers */
  public pollDevicesJson(): string {
    return vxNative.pollDevicesJson();
  }

  /** Poll typed array of discovered LAN/IPv6/WAN/saved peers */
  public pollDevices(): VxDiscoveredDevice[] {
    const raw: string = vxNative.pollDevicesJson();
    if (!raw || raw.length < 2) {
      return [];
    }
    try {
      const parsed: VxDiscoveredDevice[] = JSON.parse(raw) as VxDiscoveredDevice[];
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }

  /** Poll and drain raw JSON array string of session events */
  public pollEventsJson(): string {
    return vxNative.pollEventsJson();
  }

  /** Poll and drain typed array of session events */
  public pollEvents(): VxSessionEvent[] {
    const raw: string = vxNative.pollEventsJson();
    if (!raw || raw.length < 2) {
      return [];
    }
    try {
      const parsed: VxSessionEvent[] = JSON.parse(raw) as VxSessionEvent[];
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }

  /** Retrieve last human-readable error message from libvx_ffi */
  public getLastError(): string {
    return vxNative.getLastError();
  }

  /** Connect as a client to a 9-digit Device ID or host:port with 6-digit PIN */
  public connect(peerTarget: string, verifyPin: string): number {
    return vxNative.connect(peerTarget, verifyPin);
  }

  /** Start local loopback session for self-test / diagnostics */
  public startLoopback(width: number, height: number, hz: number): number {
    return vxNative.startLoopback(width, height, hz);
  }

  /** Start host listener on UDP/QUIC port */
  public startHost(port: number): number {
    return vxNative.startHost(port);
  }

  /** Stop active host listener */
  public stopHost(): number {
    return vxNative.stopHost();
  }

  /** Disconnect active session and flush decoder/audio buffers */
  public disconnect(): number {
    return vxNative.disconnect();
  }

  /** Register thread-safe Rust -> ArkTS callbacks (via napi_threadsafe_function) */
  public setCallbacks(callbacks: VxClientEventCallbacks): void {
    this.onClipboardText(callbacks.onClipboardText ?? null);
    this.onClipboardImage(callbacks.onClipboardImage ?? null);
    this.onClipboardFiles(callbacks.onClipboardFiles ?? null);
    this.onRumble(callbacks.onRumble ?? null);
    this.onCursorUpdate(callbacks.onCursorUpdate ?? null);
  }

  /** Register or clear thread-safe remote clipboard text callback */
  public onClipboardText(cb: ((text: string) => void) | null): void {
    vxNative.setClipboardCallback(cb);
  }

  /** Register or clear thread-safe remote clipboard image callback */
  public onClipboardImage(cb: ((image: VxClipboardImageEvent) => void) | null): void {
    if (cb === null) {
      vxNative.setClipboardImageCallback(null);
      return;
    }
    vxNative.setClipboardImageCallback((img: NativeClipboardImageEvent) => {
      cb({
        width: img.width,
        height: img.height,
        format: img.format,
        data: img.data
      });
    });
  }

  /** Register or clear thread-safe remote clipboard file-list callback */
  public onClipboardFiles(cb: ((paths: string[]) => void) | null): void {
    if (cb === null) {
      vxNative.setClipboardFilesCallback(null);
      return;
    }
    vxNative.setClipboardFilesCallback((pathsJson: string) => {
      if (!pathsJson || pathsJson.length < 2) {
        cb([]);
        return;
      }
      try {
        const parsed: string[] = JSON.parse(pathsJson) as string[];
        cb(Array.isArray(parsed) ? parsed : []);
      } catch {
        cb([]);
      }
    });
  }

  /** Register or clear thread-safe gamepad rumble callback */
  public onRumble(cb: ((event: VxRumbleEvent) => void) | null): void {
    if (cb === null) {
      vxNative.setRumbleCallback(null);
      return;
    }
    vxNative.setRumbleCallback((evt: NativeRumbleEvent) => {
      cb({
        gamepadId: evt.gamepadId,
        lowFreq: evt.lowFreq,
        highFreq: evt.highFreq,
        durationMs: evt.durationMs
      });
    });
  }

  /** Register or clear thread-safe hardware cursor update callback */
  public onCursorUpdate(cb: ((cursor: VxCursorUpdate) => void) | null): void {
    if (cb === null) {
      vxNative.setCursorCallback(null);
      return;
    }
    vxNative.setCursorCallback((cur: NativeCursorUpdate) => {
      cb({
        normX: cur.normX,
        normY: cur.normY,
        visible: cur.visible,
        shapeHash: cur.shapeHash,
        width: cur.width,
        height: cur.height,
        hotX: cur.hotX,
        hotY: cur.hotY,
        hasBitmap: cur.hasBitmap,
        bgraBuffer: cur.bgraBuffer
      });
    });
  }

  /** Send absolute or relative pointer event */
  public sendPointer(
    x: number,
    y: number,
    buttonMask: number,
    wheelX: number,
    wheelY: number,
    isRelative: boolean
  ): number {
    return vxNative.sendPointer(x, y, buttonMask, wheelX, wheelY, isRelative);
  }

  /** Send single key press or release (legacy domain) */
  public sendKeyboard(keyCode: number, modifiers: number, pressed: boolean): number {
    return vxNative.sendKeyboard(keyCode, modifiers, pressed);
  }

  /**
   * Send cross-OS domain-tagged keyboard event via vx_client_send_keyboard_ex.
   * Pass VxKeyDomain.OHOS for HarmonyOS keycodes (translated via USB HID inside Rust).
   */
  public sendKeyboardEx(
    keyDomain: VxKeyDomain,
    keyCode: number,
    modifiers: number,
    pressed: boolean
  ): number {
    return vxNative.sendKeyboardEx(keyDomain, keyCode, modifiers, pressed);
  }

  /** Toggle smart Cmd <-> Ctrl modifier translation policy when controlling macOS/Windows */
  public setKeymapPolicy(autoSwapCmdCtrl: boolean): number {
    return vxNative.setKeymapPolicy(autoSwapCmdCtrl);
  }

  /** Commit full UTF-8 IME text / CJK phrases / password symbols via vx_client_send_text */
  public sendText(utf8Text: string): number {
    return vxNative.sendText(utf8Text);
  }

  /** Send 1-tap combo shortcut (e.g., Ctrl+Alt+Del, Win+D, Alt+Tab) */
  public sendComboKeys(keyCodes: number[], modifiers: number): number {
    return vxNative.sendComboKeys(keyCodes, modifiers);
  }

  /** Send virtual or physical gamepad state (XInput/SDL bitmasks + normalized axes) */
  public sendGamepad(
    padId: number,
    buttons: number,
    lx: number,
    ly: number,
    rx: number,
    ry: number,
    lt: number,
    rt: number
  ): number {
    return vxNative.sendGamepad(padId, buttons, lx, ly, rx, ry, lt, rt);
  }

  /** Send Huawei M-Pencil stylus coordinates, pressure, tilt & tool flags */
  public sendPen(
    normX: number,
    normY: number,
    pressure: number,
    tiltX: number,
    tiltY: number,
    twist: number,
    buttons: number,
    phase: VxPenPhase,
    isEraser: boolean
  ): number {
    return vxNative.sendPen(
      normX,
      normY,
      pressure,
      tiltX,
      tiltY,
      twist,
      buttons,
      phase,
      isEraser
    );
  }

  /** Feed gyroscope angular rates (rad/s) into Rust GyroAimProcessor */
  public feedGyro(
    pitchRate: number,
    yawRate: number,
    rollRate: number,
    dtSec: number,
    mode: VxGyroMode
  ): number {
    return vxNative.feedGyro(pitchRate, yawRate, rollRate, dtSec, mode);
  }

  /** Forward raw touch contact directly into Rust vx-input physics (zero ArkTS math) */
  public feedTouch(
    touchMode: VxTouchMode,
    pointerId: number,
    phase: VxTouchPhase,
    x: number,
    y: number,
    viewW: number,
    viewH: number,
    timestampMs: number
  ): number {
    return vxNative.feedTouch(touchMode, pointerId, phase, x, y, viewW, viewH, timestampMs);
  }

  /** Advance Rust vx-input inertial scrolling on VSync / displaySync ticks */
  public tickTouchInertia(timestampMs: number): number {
    return vxNative.tickTouchInertia(timestampMs);
  }

  /** Configure Rust vx-input trackpad sensitivity, scroll speed, and inertia decay */
  public setTouchConfig(config: VxTouchConfig): number {
    return vxNative.setTouchConfig(
      config.sensitivity,
      config.scrollSpeed,
      config.inertiaDecay,
      config.naturalScroll,
      config.tapToClick
    );
  }

  /** Set touch mode used by C++ OH_NativeXComponent DispatchTouchEvent */
  public setSurfaceTouchMode(touchMode: VxTouchMode): void {
    vxNative.setSurfaceTouchMode(touchMode);
  }

  /**
   * Toggle whether C++ OH_NativeXComponent::DispatchTouchEvent forwards touches directly
   * to vx_client_feed_touch. Set to false if ArkUI's XComponent.onTouch() calls feedTouch()
   * to avoid duplicate events, or true to bypass ArkTS touch dispatch completely.
   */
  public setNativeTouchForwarding(enabled: boolean): void {
    vxNative.setNativeTouchForwarding(enabled);
  }

  /** Negotiate remote display mode, multi-monitor, virtual display, privacy blank, 4:4:4, HDR */
  public configureDisplay(config: VxDisplayConfig): number {
    // Clamp yuv444 to false on HarmonyOS hardware OH_VideoDecoder (4:2:0 surface safety).
    return vxNative.configureDisplay(
      config.monitorIdx,
      config.width,
      config.height,
      config.refreshHz,
      config.virtualDisplay,
      config.privacyBlank,
      false,
      config.hdr
    );
  }

  /**
   * Advertise client hardware capabilities and auto-match resolution preference.
   * Explicitly forces supportsYuv444 = false for HarmonyOS OH_VideoDecoder 4:2:0 safety.
   */
  public setCapabilities(config: VxClientCapabilitiesConfig): number {
    return vxNative.setCapabilities(
      config.nativeWidth ?? 0,
      config.nativeHeight ?? 0,
      config.nativeHz ?? 120,
      false,
      config.supportsAv1 ?? true,
      config.supportsHdr ?? true,
      config.autoMatchResolution ?? false,
      config.viewOnly ?? false
    );
  }

  /** Configure automatic exponential-backoff reconnection policy */
  public setReconnectPolicy(enabled: boolean, maxDurationMs: number): number {
    return vxNative.setReconnectPolicy(enabled, maxDurationMs);
  }

  /** Poll raw JSON array of remote host monitors (names, dimensions, Hz, primary/virtual) */
  public pollMonitorsJson(): string {
    return vxNative.pollMonitorsJson();
  }

  /** Poll typed array of remote host monitors */
  public pollMonitors(): VxMonitorInfo[] {
    const raw: string = vxNative.pollMonitorsJson();
    if (!raw || raw.length < 2) {
      return [];
    }
    try {
      const parsed: VxMonitorInfo[] = JSON.parse(raw) as VxMonitorInfo[];
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }

  /** Send IEEE Wake-on-LAN Magic Packet directly on LAN or proxied via relay peer */
  public sendWol(
    macAddress: string,
    broadcastAddr: string = '',
    viaRelayPeerId: string = ''
  ): number {
    return vxNative.sendWol(macAddress, broadcastAddr, viaRelayPeerId);
  }

  /** Trigger remote host power action (lock / sleep / reboot / shutdown) */
  public sendPowerAction(powerAction: VxPowerAction): number {
    return vxNative.sendPowerAction(powerAction);
  }

  /** Toggle remote host speaker mute and local OHAudio mic passthrough capture */
  public configureAudio(muteHostSpeakers: boolean, enableMicPassthrough: boolean): number {
    return vxNative.configureAudio(muteHostSpeakers, enableMicPassthrough);
  }

  /** Mute or unmute local HarmonyOS OHAudio speaker playback without muting host */
  public setLocalAudioMuted(muted: boolean): void {
    vxNative.setLocalAudioMuted(muted);
  }

  /** Request an immediate IDR keyframe (PLI) from the remote host */
  public requestKeyframe(): number {
    return vxNative.requestKeyframe();
  }

  /* ==================== Custom Virtual Keymap Engine ==================== */

  /** Return raw JSON array of all built-in and user custom virtual keymap profiles */
  public keymapListProfilesJson(): string {
    return vxNative.keymapListProfilesJson();
  }

  /** Return typed array of all built-in and user custom virtual keymap profiles */
  public keymapListProfiles(): VxKeymapProfile[] {
    const raw: string = vxNative.keymapListProfilesJson();
    if (!raw || raw.length < 2) {
      return [];
    }
    try {
      const parsed: VxKeymapProfile[] = JSON.parse(raw) as VxKeymapProfile[];
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }

  /** Return raw JSON string of the active virtual keymap profile */
  public keymapGetActiveJson(): string {
    return vxNative.keymapGetActiveJson();
  }

  /** Return typed active virtual keymap profile (or null if unavailable) */
  public keymapGetActive(): VxKeymapProfile | null {
    const raw: string = vxNative.keymapGetActiveJson();
    if (!raw || raw.length < 2) {
      return null;
    }
    try {
      const parsed: VxKeymapProfile = JSON.parse(raw) as VxKeymapProfile;
      return parsed && parsed.id ? parsed : null;
    } catch {
      return null;
    }
  }

  /** Switch active virtual keymap profile by ID (e.g., xbox_standard, fps_shooter, moba_arpg, desktop_office) */
  public keymapSetActive(profileId: string): number {
    return vxNative.keymapSetActive(profileId);
  }

  /** Persist a new or edited virtual keymap profile JSON */
  public keymapSaveProfileJson(profileJson: string): number {
    return vxNative.keymapSaveProfileJson(profileJson);
  }

  /** Persist a typed virtual keymap profile */
  public keymapSaveProfile(profile: VxKeymapProfile): number {
    return vxNative.keymapSaveProfileJson(JSON.stringify(profile));
  }

  /** Delete a custom virtual keymap profile by ID */
  public keymapDeleteProfile(profileId: string): number {
    return vxNative.keymapDeleteProfile(profileId);
  }

  /** Trigger a virtual keymap widget press/release/stick axis directly in Rust */
  public keymapTriggerWidget(
    widgetId: string,
    pressed: boolean,
    axisX: number = 0,
    axisY: number = 0
  ): number {
    return vxNative.keymapTriggerWidget(widgetId, pressed, axisX, axisY);
  }

  /* ==================== Rich Clipboard & Bidirectional File Explorer ==================== */

  /** Push local UTF-8 clipboard text to the connected remote peer */
  public pushClipboardText(utf8Text: string): number {
    return vxNative.pushClipboardText(utf8Text);
  }

  /** Push RGBA8 or PNG clipboard image bytes to the connected remote peer */
  public pushClipboardImage(
    data: ArrayBuffer,
    width: number,
    height: number,
    format: VxImageFormat
  ): number {
    return vxNative.pushClipboardImage(data, width, height, format);
  }

  /** Push JSON array of file paths to remote clipboard */
  public pushClipboardFilesJson(remotePathsJson: string): number {
    return vxNative.pushClipboardFiles(remotePathsJson);
  }

  /** Push string array of file paths to remote clipboard */
  public pushClipboardFiles(paths: string[]): number {
    return vxNative.pushClipboardFiles(JSON.stringify(paths));
  }

  /** Request remote host directory listing (empty string lists home/drives root) */
  public fsRequestListDir(remotePath: string): number {
    return vxNative.fsRequestListDir(remotePath);
  }

  /** Poll latest raw JSON directory listing received from remote host */
  public fsPollListingJson(): string {
    return vxNative.fsPollListingJson();
  }

  /** Poll latest typed remote directory listing (or null if none yet) */
  public fsPollListing(): VxFsListing | null {
    const raw: string = vxNative.fsPollListingJson();
    if (!raw || raw.length < 4) {
      return null;
    }
    try {
      const parsed: VxFsListing = JSON.parse(raw) as VxFsListing;
      return parsed && Array.isArray(parsed.entries) ? parsed : null;
    } catch {
      return null;
    }
  }

  /** Send a local file over chunked BLAKE3 QUIC stream (legacy convenience) */
  public sendFile(filePath: string, saveDir: string): number {
    return vxNative.sendFile(filePath, saveDir);
  }

  /** Asynchronously upload a local file or recursive directory to the remote host */
  public syncPushPath(localPath: string, remoteSaveDir: string = ''): VxTransferStartResult {
    const res: NativeTransferStartResult = vxNative.syncPushPath(localPath, remoteSaveDir);
    return {
      status: res.status,
      transferId: res.transferId
    };
  }

  /** Asynchronously download a remote file or recursive directory to local storage */
  public syncPullPath(remotePath: string, localSaveDir: string = ''): VxTransferStartResult {
    const res: NativeTransferStartResult = vxNative.syncPullPath(remotePath, localSaveDir);
    return {
      status: res.status,
      transferId: res.transferId
    };
  }

  /** Pause, resume, or cancel an active file/folder transfer by ID */
  public syncControlTransfer(transferId: number, action: VxTransferAction): number {
    return vxNative.syncControlTransfer(transferId, action);
  }

  /** Poll raw JSON array of all active and recent file/folder transfers */
  public syncPollTransfersJson(): string {
    return vxNative.syncPollTransfersJson();
  }

  /** Poll typed array of all active and recent file/folder transfers */
  public syncPollTransfers(): VxTransferRecord[] {
    const raw: string = vxNative.syncPollTransfersJson();
    if (!raw || raw.length < 2) {
      return [];
    }
    try {
      const parsed: VxTransferRecord[] = JSON.parse(raw) as VxTransferRecord[];
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }

  /** Configure target directory for incoming remote files */
  public setReceiveDir(saveDir: string): number {
    return vxNative.setReceiveDir(saveDir);
  }

  /** Read live sliding-window telemetry snapshot from libvx_ffi */
  public getTelemetry(): VxTelemetrySnapshot {
    const raw: NativeTelemetrySnapshot = vxNative.getTelemetry();
    return {
      status: raw.status,
      connectionState: raw.connectionState,
      currentFps: raw.currentFps,
      encodeLatencyMs: raw.encodeLatencyMs,
      decodeLatencyMs: raw.decodeLatencyMs,
      networkRttMs: raw.networkRttMs,
      bitrateMbps: raw.bitrateMbps,
      packetLossPct: raw.packetLossPct,
      fecRecoveredFrames: raw.fecRecoveredFrames,
      remoteWidth: raw.remoteWidth,
      remoteHeight: raw.remoteHeight,
      remoteHz: raw.remoteHz,
      activeMonitor: raw.activeMonitor,
      monitorCount: raw.monitorCount,
      virtualDisplayOn: raw.virtualDisplayOn,
      privacyBlankOn: raw.privacyBlankOn,
      yuv444On: raw.yuv444On,
      hdrOn: raw.hdrOn,
      fileTransferProgress: raw.fileTransferProgress,
      fileTransferMbps: raw.fileTransferMbps,
      hostAudioMuted: raw.hostAudioMuted,
      micPassthroughOn: raw.micPassthroughOn,
      hostCursorCaptured: raw.hostCursorCaptured,
      connectedClients: raw.connectedClients,
      reconnecting: raw.reconnecting,
      idleVrrActive: raw.idleVrrActive
    };
  }

  /** Read live C++ NDK surface, AVCodec decoder, and OHAudio engine diagnostics */
  public getNativeDiagnostics(): VxNativeDiagnostics {
    const raw: NativeDiagnostics = vxNative.getNativeDiagnostics();
    return {
      engineInitialized: raw.engineInitialized,
      surfaceReady: raw.surfaceReady,
      surfaceId: raw.surfaceId,
      surfaceWidth: raw.surfaceWidth,
      surfaceHeight: raw.surfaceHeight,
      decoderActive: raw.decoderActive,
      decoderCodec: raw.decoderCodec,
      decoderLowLatency: raw.decoderLowLatency,
      decoderHdrMode: raw.decoderHdrMode,
      decoderColorSpace: raw.decoderColorSpace,
      decodedFrames: raw.decodedFrames,
      lastDecodeLatencyMs: raw.lastDecodeLatencyMs,
      yuv444ClampedCount: raw.yuv444ClampedCount,
      audioRendererActive: raw.audioRendererActive,
      audioFastMode: raw.audioFastMode,
      audioCapturerActive: raw.audioCapturerActive,
      audioSampleRate: raw.audioSampleRate,
      audioChannels: raw.audioChannels,
      audioUnderruns: raw.audioUnderruns
    };
  }
}

/** Shared singleton instance of VeloxCoreClient for all HarmonyOS feature HARs */
export const veloxCore: VeloxCoreClient = new VeloxCoreClient();
