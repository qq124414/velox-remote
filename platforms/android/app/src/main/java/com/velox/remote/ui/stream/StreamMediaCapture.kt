package com.velox.remote.ui.stream

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.util.Log
import android.view.PixelCopy
import android.view.Surface
import android.view.SurfaceView
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native Android screenshot (`PixelCopy` -> `MediaStore.Images`) and local MP4 recording
 * (`PixelCopy` -> hardware `MediaCodec("video/avc")` -> `MediaMuxer` -> `MediaStore.Video`)
 * operating directly on the zero-copy streaming [SurfaceView] with zero extra storage permissions.
 */
object StreamScreenshotHelper {
    private const val TAG = "VeloxScreenshot"

    fun captureSurfaceToGallery(
        context: Context,
        surfaceView: SurfaceView,
        onComplete: (Boolean) -> Unit,
    ) {
        val width = surfaceView.width
        val height = surfaceView.height
        if (width <= 0 || height <= 0 || !surfaceView.holder.surface.isValid) {
            onComplete(false)
            return
        }

        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val worker = HandlerThread("velox-pixelcopy").apply { start() }
        val handler = Handler(worker.looper)

        runCatching {
            PixelCopy.request(
                surfaceView,
                bitmap,
                { result ->
                    val saved = if (result == PixelCopy.SUCCESS) {
                        saveBitmapToMediaStore(context, bitmap)
                    } else {
                        Log.w(TAG, "PixelCopy failed with code=$result")
                        false
                    }
                    bitmap.recycle()
                    worker.quitSafely()
                    Handler(Looper.getMainLooper()).post { onComplete(saved) }
                },
                handler,
            )
        }.onFailure { err ->
            Log.e(TAG, "PixelCopy request exception", err)
            bitmap.recycle()
            worker.quitSafely()
            Handler(Looper.getMainLooper()).post { onComplete(false) }
        }
    }

    private fun saveBitmapToMediaStore(context: Context, bitmap: Bitmap): Boolean {
        val timestamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val displayName = "Velox_$timestamp.png"
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, displayName)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(
                MediaStore.Images.Media.RELATIVE_PATH,
                "${Environment.DIRECTORY_PICTURES}/VeloxRemote",
            )
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val resolver = context.contentResolver
        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return false
        return try {
            resolver.openOutputStream(uri)?.use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            } ?: return false
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            true
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to write screenshot PNG", t)
            runCatching { resolver.delete(uri, null, null) }
            false
        }
    }
}

/**
 * Local MP4 screen recorder capturing the active streaming [SurfaceView] into `Movies/VeloxRemote`
 * via Android `PixelCopy`, hardware H.264 `MediaCodec`, and `MediaMuxer`.
 */
class StreamLocalRecorder(
    private val context: Context,
) {
    private val recording = AtomicBoolean(false)
    private var workerThread: HandlerThread? = null
    private var workerHandler: Handler? = null
    private var encoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var muxer: MediaMuxer? = null
    private var pfd: ParcelFileDescriptor? = null
    private var outputUri: Uri? = null
    private var videoTrackIndex: Int = -1
    private var muxerStarted: Boolean = false
    private var frameBitmap: Bitmap? = null
    private var videoWidth: Int = 0
    private var videoHeight: Int = 0
    private var surfaceViewRef: SurfaceView? = null

    val isRecording: Boolean
        get() = recording.get()

    fun start(surfaceView: SurfaceView): Boolean {
        if (recording.get()) return true
        val rawW = surfaceView.width
        val rawH = surfaceView.height
        if (rawW < 64 || rawH < 64 || !surfaceView.holder.surface.isValid) return false

        // Align dimensions to 16px macroblocks and cap to 1080p for smooth realtime encoding
        val scale = minOf(1.0f, 1920f / maxOf(rawW, rawH).toFloat())
        val encW = ((rawW * scale).toInt() / 16 * 16).coerceAtLeast(320)
        val encH = ((rawH * scale).toInt() / 16 * 16).coerceAtLeast(192)
        videoWidth = encW
        videoHeight = encH
        surfaceViewRef = surfaceView

        val timestamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, "Velox_$timestamp.mp4")
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(
                MediaStore.Video.Media.RELATIVE_PATH,
                "${Environment.DIRECTORY_MOVIES}/VeloxRemote",
            )
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }

        val resolver = context.contentResolver
        val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values) ?: return false
        outputUri = uri

        return try {
            val fd = resolver.openFileDescriptor(uri, "rw")
                ?: throw IllegalStateException("Unable to open MediaStore Video FD")
            pfd = fd

            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, encW, encH).apply {
                setInteger(
                    MediaFormat.KEY_COLOR_FORMAT,
                    MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface,
                )
                setInteger(MediaFormat.KEY_BIT_RATE, 8_000_000)
                setInteger(MediaFormat.KEY_FRAME_RATE, TARGET_FPS)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
            }

            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val surface = codec.createInputSurface()
            codec.start()

            encoder = codec
            inputSurface = surface
            muxer = MediaMuxer(fd.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            videoTrackIndex = -1
            muxerStarted = false
            frameBitmap = Bitmap.createBitmap(encW, encH, Bitmap.Config.ARGB_8888)

            val thread = HandlerThread("velox-mp4-recorder").apply { start() }
            workerThread = thread
            val handler = Handler(thread.looper)
            workerHandler = handler

            recording.set(true)
            handler.post(captureRunnable)
            true
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to start local MP4 recording", t)
            cleanupOnFailure()
            false
        }
    }

    fun stop(onFinished: (Boolean) -> Unit) {
        if (!recording.compareAndSet(true, false)) {
            onFinished(false)
            return
        }
        val handler = workerHandler
        if (handler == null) {
            cleanupResources(commit = false)
            onFinished(false)
            return
        }
        handler.post {
            var committed = false
            try {
                encoder?.signalEndOfInputStream()
                drainEncoder(endOfStream = true)
                committed = muxerStarted
            } catch (t: Throwable) {
                Log.w(TAG, "Error finalizing MP4 recording", t)
            } finally {
                cleanupResources(commit = committed)
            }
            Handler(Looper.getMainLooper()).post { onFinished(committed) }
        }
    }

    private val captureRunnable = object : Runnable {
        override fun run() {
            if (!recording.get()) return
            val view = surfaceViewRef
            val bmp = frameBitmap
            val targetSurface = inputSurface
            val handler = workerHandler
            if (view == null || bmp == null || targetSurface == null || handler == null) return
            if (!view.holder.surface.isValid) {
                handler.postDelayed(this, FRAME_INTERVAL_MS)
                return
            }

            runCatching {
                PixelCopy.request(
                    view,
                    bmp,
                    { code ->
                        if (code == PixelCopy.SUCCESS && recording.get()) {
                            runCatching {
                                val canvas: Canvas = targetSurface.lockHardwareCanvas()
                                try {
                                    canvas.drawBitmap(
                                        bmp,
                                        null,
                                        Rect(0, 0, videoWidth, videoHeight),
                                        null,
                                    )
                                } finally {
                                    targetSurface.unlockCanvasAndPost(canvas)
                                }
                                drainEncoder(endOfStream = false)
                            }
                        }
                        if (recording.get()) {
                            handler.postDelayed(this, FRAME_INTERVAL_MS)
                        }
                    },
                    handler,
                )
            }.onFailure {
                if (recording.get()) {
                    handler.postDelayed(this, FRAME_INTERVAL_MS)
                }
            }
        }
    }

    private fun drainEncoder(endOfStream: Boolean) {
        val codec = encoder ?: return
        val m = muxer ?: return
        val bufferInfo = MediaCodec.BufferInfo()
        val timeoutUs = if (endOfStream) 10_000L else 0L
        var eosWaitAttempts = 0

        while (true) {
            val outIdx = codec.dequeueOutputBuffer(bufferInfo, timeoutUs)
            when {
                outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!endOfStream || ++eosWaitAttempts >= 50) break
                }

                outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    if (!muxerStarted) {
                        videoTrackIndex = m.addTrack(codec.outputFormat)
                        m.start()
                        muxerStarted = true
                    }
                }

                outIdx >= 0 -> {
                    val encodedData = codec.getOutputBuffer(outIdx)
                    if (encodedData != null && (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                        if (bufferInfo.size > 0 && muxerStarted) {
                            encodedData.position(bufferInfo.offset)
                            encodedData.limit(bufferInfo.offset + bufferInfo.size)
                            m.writeSampleData(videoTrackIndex, encodedData, bufferInfo)
                        }
                    }
                    codec.releaseOutputBuffer(outIdx, false)
                    if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                        break
                    }
                }
            }
        }
    }

    private fun cleanupOnFailure() {
        recording.set(false)
        cleanupResources(commit = false)
    }

    private fun cleanupResources(commit: Boolean) {
        runCatching { encoder?.stop() }
        runCatching { encoder?.release() }
        encoder = null

        runCatching { inputSurface?.release() }
        inputSurface = null

        runCatching {
            if (muxerStarted) muxer?.stop()
            muxer?.release()
        }
        muxer = null
        muxerStarted = false

        runCatching { pfd?.close() }
        pfd = null

        // Drop reference instead of eager recycle() in case a PixelCopy frame is still in flight
        frameBitmap = null
        surfaceViewRef = null

        val uri = outputUri
        outputUri = null
        if (uri != null) {
            val resolver = context.contentResolver
            if (commit) {
                val values = ContentValues().apply {
                    put(MediaStore.Video.Media.IS_PENDING, 0)
                }
                runCatching { resolver.update(uri, values, null, null) }
            } else {
                runCatching { resolver.delete(uri, null, null) }
            }
        }

        workerThread?.quitSafely()
        workerThread = null
        workerHandler = null
    }

    companion object {
        private const val TAG = "VeloxRecorder"
        private const val TARGET_FPS = 30
        private const val FRAME_INTERVAL_MS = 33L
    }
}
