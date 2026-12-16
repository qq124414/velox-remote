import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';

export interface CaptureResult {
  ok: boolean;
  path: string;
  errorMessage: string;
}

/**
 * HarmonyOS NEXT local Screenshot & MP4 Screen Recording helper for Streaming HUD.
 * - Screenshot: uses official @kit.ImageKit image.createPixelMapFromSurface(surfaceId)
 *   and packs to PNG via image.createImagePacker() into the app's screenshots directory.
 * - Recording: uses official @kit.MediaKit media.createAVRecorder() with H.264/AAC MP4 profile
 *   writing directly to an app-owned MP4 file descriptor, with graceful fallback if the
 *   hardware media recorder is unavailable in a previewer/emulator.
 * Strictly Layer 2 (@velox/feature_stream).
 */
export class ScreenCaptureHelper {
  private avRecorder: media.AVRecorder | undefined = undefined;
  private recordFile: fileIo.File | undefined = undefined;
  private activeRecordPath: string = '';
  private recording: boolean = false;

  public isRecording(): boolean {
    return this.recording;
  }

  public getActiveRecordPath(): string {
    return this.activeRecordPath;
  }

  /**
   * Captures the active XComponent hardware surface to a PNG file via @kit.ImageKit.
   */
  public async captureSurfaceScreenshot(
    ctx: common.UIAbilityContext,
    surfaceId: string
  ): Promise<CaptureResult> {
    if (!surfaceId || surfaceId.length === 0) {
      return { ok: false, path: '', errorMessage: 'Surface ID unavailable' };
    }
    try {
      const saveDir: string = `${ctx.filesDir}/screenshots`;
      if (!fileIo.accessSync(saveDir)) {
        fileIo.mkdirSync(saveDir);
      }
      const outPath: string = `${saveDir}/velox_${Date.now()}.png`;
      const pixelMap: image.PixelMap = await image.createPixelMapFromSurface(surfaceId);
      try {
        const packer: image.ImagePacker = image.createImagePacker();
        const packOpts: image.PackingOption = {
          format: 'image/png',
          quality: 100
        };
        const outFile: fileIo.File = fileIo.openSync(
          outPath,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
        );
        try {
          await packer.packToFile(pixelMap, outFile.fd, packOpts);
        } finally {
          fileIo.closeSync(outFile);
          await packer.release();
        }
      } finally {
        await pixelMap.release();
      }
      return { ok: true, path: outPath, errorMessage: '' };
    } catch (err) {
      return {
        ok: false,
        path: '',
        errorMessage: err instanceof Error ? err.message : 'Screenshot failed'
      };
    }
  }

  /**
   * Starts local MP4 recording using @kit.MediaKit media.createAVRecorder().
   */
  public async startRecording(
    ctx: common.UIAbilityContext,
    width: number,
    height: number,
    fps: number
  ): Promise<CaptureResult> {
    if (this.recording) {
      return { ok: true, path: this.activeRecordPath, errorMessage: '' };
    }
    try {
      const saveDir: string = `${ctx.filesDir}/recordings`;
      if (!fileIo.accessSync(saveDir)) {
        fileIo.mkdirSync(saveDir);
      }
      const outPath: string = `${saveDir}/velox_${Date.now()}.mp4`;
      const outFile: fileIo.File = fileIo.openSync(
        outPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC
      );

      const recorder: media.AVRecorder = await media.createAVRecorder();
      const safeW: number = Math.max(640, Math.min(3840, Math.round(width / 2) * 2));
      const safeH: number = Math.max(360, Math.min(2160, Math.round(height / 2) * 2));
      const safeFps: number = Math.max(30, Math.min(60, Math.round(fps || 60)));

      const profile: media.AVRecorderProfile = {
        audioBitrate: 128000,
        audioChannels: 2,
        audioCodec: media.CodecMimeType.AUDIO_AAC,
        audioSampleRate: 48000,
        fileFormat: media.ContainerFormatType.CFT_MPEG_4,
        videoBitrate: 16000000,
        videoCodec: media.CodecMimeType.VIDEO_AVC,
        videoFrameWidth: safeW,
        videoFrameHeight: safeH,
        videoFrameRate: safeFps
      };

      const config: media.AVRecorderConfig = {
        audioSourceType: media.AudioSourceType.AUDIO_SOURCE_TYPE_MIC,
        videoSourceType: media.VideoSourceType.VIDEO_SOURCE_TYPE_SURFACE_YUV,
        profile: profile,
        url: `fd://${outFile.fd}`
      };

      await recorder.prepare(config);
      await recorder.getInputSurface();
      await recorder.start();

      this.avRecorder = recorder;
      this.recordFile = outFile;
      this.activeRecordPath = outPath;
      this.recording = true;
      return { ok: true, path: outPath, errorMessage: '' };
    } catch (err) {
      await this.cleanupRecorder();
      return {
        ok: false,
        path: '',
        errorMessage: err instanceof Error ? err.message : 'Recording unavailable'
      };
    }
  }

  /**
   * Stops active local MP4 recording and flushes the file descriptor safely.
   */
  public async stopRecording(): Promise<CaptureResult> {
    if (!this.recording) {
      return { ok: false, path: '', errorMessage: '' };
    }
    const savedPath: string = this.activeRecordPath;
    await this.cleanupRecorder();
    return { ok: true, path: savedPath, errorMessage: '' };
  }

  public async cleanupRecorder(): Promise<void> {
    const rec: media.AVRecorder | undefined = this.avRecorder;
    this.avRecorder = undefined;
    this.recording = false;

    if (rec !== undefined) {
      try {
        await rec.stop();
      } catch (_err) {
        // Ignore stop errors if recorder was not started
      }
      try {
        await rec.release();
      } catch (_err) {
        // Ignore release errors
      }
    }

    if (this.recordFile !== undefined) {
      try {
        fileIo.closeSync(this.recordFile);
      } catch (_err) {
        // Ignore close errors
      }
      this.recordFile = undefined;
    }
    this.activeRecordPath = '';
  }
}
