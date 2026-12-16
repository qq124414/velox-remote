/**
 * Native N-API declarations for libvx_ohos_bridge.so (HarmonyOS NEXT API 12+).
 *
 * Bridges HarmonyOS NDK zero-copy media kits (OH_NativeXComponent, OH_VideoDecoder,
 * OHAudio, OH_AudioCodec) and thread-safe callbacks (napi_threadsafe_function) to the
 * frozen 65-symbol C99 ABI of libvx_ffi.so (include/vx_core.h).
 */

export interface NativeLocalIdentity {
  status: number;
  deviceId: string;
  verifyPin: string;
}

export interface NativePinResult {
  status: number;
  verifyPin: string;
}

export interface NativeTransferStartResult {
  status: number;
  transferId: number;
}

export interface NativeTelemetrySnapshot {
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

export interface NativeRumbleEvent {
  gamepadId: number;
  lowFreq: number;
  highFreq: number;
  durationMs: number;
}

export interface NativeCursorUpdate {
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

export interface NativeClipboardImageEvent {
  width: number;
  height: number;
  format: number;
  data: ArrayBuffer;
}

export interface NativeDiagnostics {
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

/* Engine lifecycle & identity */
export const createEngine: (configJson: string) => number;
export const destroyEngine: () => void;
export const isEngineInitialized: () => boolean;
export const getLocalIdentity: () => NativeLocalIdentity;
export const refreshVerifyPin: () => NativePinResult;
export const setVerifyPin: (customPin: string) => number;
export const trustDevice: (deviceId: string, trusted: boolean) => number;
export const setRelayServer: (relayAddr: string) => number;
export const pollDevicesJson: () => string;
export const pollEventsJson: () => string;
export const getLastError: () => string;

/* Session control */
export const startHost: (port: number) => number;
export const stopHost: () => number;
export const connect: (peerTarget: string, verifyPin: string) => number;
export const startLoopback: (width: number, height: number, hz: number) => number;
export const disconnect: () => number;

/* Client input, cross-OS keymap, IME text, stylus, gyro & touch physics */
export const sendPointer: (
  x: number,
  y: number,
  buttonMask: number,
  wheelX: number,
  wheelY: number,
  isRelative: boolean
) => number;
export const sendKeyboard: (keyCode: number, modifiers: number, pressed: boolean) => number;
export const sendKeyboardEx: (
  keyDomain: number,
  keyCode: number,
  modifiers: number,
  pressed: boolean
) => number;
export const setKeymapPolicy: (autoSwapCmdCtrl: boolean) => number;
export const sendText: (utf8Text: string) => number;
export const sendComboKeys: (keyCodes: number[], modifiers: number) => number;
export const sendGamepad: (
  padId: number,
  buttons: number,
  lx: number,
  ly: number,
  rx: number,
  ry: number,
  lt: number,
  rt: number
) => number;
export const sendPen: (
  normX: number,
  normY: number,
  pressure: number,
  tiltX: number,
  tiltY: number,
  twist: number,
  buttons: number,
  phase: number,
  isEraser: boolean
) => number;
export const feedGyro: (
  pitchRate: number,
  yawRate: number,
  rollRate: number,
  dtSec: number,
  mode: number
) => number;
export const feedTouch: (
  touchMode: number,
  pointerId: number,
  phase: number,
  x: number,
  y: number,
  viewW: number,
  viewH: number,
  timestampMs: number
) => number;
export const tickTouchInertia: (timestampMs: number) => number;
export const setTouchConfig: (
  sensitivity: number,
  scrollSpeed: number,
  inertiaDecay: number,
  naturalScroll: boolean,
  tapToClick: boolean
) => number;

/* Display, audio, capabilities, reconnect, multi-monitor, WOL & remote power */
export const configureDisplay: (
  monitorIdx: number,
  width: number,
  height: number,
  refreshHz: number,
  virtualDisplay: boolean,
  privacyBlank: boolean,
  yuv444: boolean,
  hdr: boolean
) => number;
export const configureAudio: (muteHostSpeakers: boolean, enableMicPassthrough: boolean) => number;
export const requestKeyframe: () => number;
export const setCapabilities: (
  nativeWidth: number,
  nativeHeight: number,
  nativeHz: number,
  supportsYuv444: boolean,
  supportsAv1: boolean,
  supportsHdr: boolean,
  autoMatchResolution: boolean,
  viewOnly: boolean
) => number;
export const setReconnectPolicy: (enabled: boolean, maxDurationMs: number) => number;
export const pollMonitorsJson: () => string;
export const sendWol: (
  macAddress: string,
  broadcastAddr: string,
  viaRelayPeerId: string
) => number;
export const sendPowerAction: (powerAction: number) => number;

/* Custom virtual keymap editor & game cloud preset engine */
export const keymapListProfilesJson: () => string;
export const keymapGetActiveJson: () => string;
export const keymapSetActive: (profileId: string) => number;
export const keymapSaveProfileJson: (profileJson: string) => number;
export const keymapDeleteProfile: (profileId: string) => number;
export const keymapTriggerWidget: (
  widgetId: string,
  pressed: boolean,
  axisX: number,
  axisY: number
) => number;

/* Rich clipboard, remote file explorer, async folder transfer & telemetry */
export const pushClipboardText: (utf8Text: string) => number;
export const pushClipboardImage: (
  data: ArrayBuffer,
  width: number,
  height: number,
  format: number
) => number;
export const pushClipboardFiles: (remotePathsJson: string) => number;
export const fsRequestListDir: (remotePath: string) => number;
export const fsPollListingJson: () => string;
export const sendFile: (filePath: string, saveDir: string) => number;
export const syncPushPath: (localPath: string, remoteSaveDir: string) => NativeTransferStartResult;
export const syncPullPath: (remotePath: string, localSaveDir: string) => NativeTransferStartResult;
export const syncControlTransfer: (transferId: number, action: number) => number;
export const syncPollTransfersJson: () => string;
export const setReceiveDir: (saveDir: string) => number;
export const reportDecodeLatency: (decodeMs: number) => void;
export const getTelemetry: () => NativeTelemetrySnapshot;

/* HarmonyOS NDK surface, audio & threadsafe callbacks */
export const setSurfaceTouchMode: (touchMode: number) => void;
export const setNativeTouchForwarding: (enabled: boolean) => void;
export const setLocalAudioMuted: (muted: boolean) => void;
export const getNativeDiagnostics: () => NativeDiagnostics;
export const setClipboardCallback: (cb: ((text: string) => void) | null) => void;
export const setClipboardImageCallback: (
  cb: ((image: NativeClipboardImageEvent) => void) | null
) => void;
export const setClipboardFilesCallback: (cb: ((pathsJson: string) => void) | null) => void;
export const setRumbleCallback: (cb: ((event: NativeRumbleEvent) => void) | null) => void;
export const setCursorCallback: (cb: ((cursor: NativeCursorUpdate) => void) | null) => void;
