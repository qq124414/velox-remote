package com.velox.remote.ui.stream

import android.graphics.Bitmap
import java.nio.ByteBuffer
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import com.velox.remote.data.CursorOverlayState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.min
import kotlin.math.roundToInt

/** Draws the host's cursor over the zero-copy video surface while retaining remote pixel sizing. */
@Composable
internal fun RemoteCursorOverlay(
    cursor: CursorOverlayState,
    remoteWidth: Int,
    remoteHeight: Int,
    modifier: Modifier = Modifier,
) {
    val shapes = remember { mutableStateMapOf<Long, ImageBitmap>() }

    LaunchedEffect(cursor.shapeHash, cursor.width, cursor.height, cursor.bgra) {
        val bytes = cursor.bgra
        val pixelCount = cursor.width.toLong() * cursor.height.toLong()
        if (cursor.shapeHash != 0L && cursor.width > 0 && cursor.height > 0 &&
            pixelCount in 1..(512L * 512L) && bytes != null && bytes.size.toLong() == pixelCount * 4
        ) {
            val decoded = withContext(Dispatchers.Default) {
                runCatching {
                    Bitmap.createBitmap(cursor.width, cursor.height, Bitmap.Config.ARGB_8888).also {
                        it.copyPixelsFromBuffer(ByteBuffer.wrap(bytes))
                        it.setPremultiplied(true)
                    }.asImageBitmap()
                }.getOrNull()
            }
            if (decoded != null) {
                if (shapes.size >= 32) shapes.clear()
                shapes[cursor.shapeHash] = decoded
            }
        }
    }

    val shape = shapes[cursor.shapeHash]
    Canvas(modifier = modifier) {
        if (!cursor.visible || size.width <= 0f || size.height <= 0f) return@Canvas

        val sourceWidth = remoteWidth.takeIf { it > 0 }?.toFloat() ?: size.width
        val sourceHeight = remoteHeight.takeIf { it > 0 }?.toFloat() ?: size.height
        val scale = min(size.width / sourceWidth, size.height / sourceHeight)
        val contentWidth = sourceWidth * scale
        val contentHeight = sourceHeight * scale
        val left = (size.width - contentWidth) * 0.5f
        val top = (size.height - contentHeight) * 0.5f
        val cursorX = left + cursor.normX.coerceIn(0f, 1f) * contentWidth - cursor.hotX * scale
        val cursorY = top + cursor.normY.coerceIn(0f, 1f) * contentHeight - cursor.hotY * scale
        val cursorWidth = (cursor.width.takeIf { it > 0 }?.toFloat() ?: 20f) * scale
        val cursorHeight = (cursor.height.takeIf { it > 0 }?.toFloat() ?: 28f) * scale

        if (shape != null) {
            drawImage(
                image = shape,
                dstOffset = IntOffset(cursorX.roundToInt(), cursorY.roundToInt()),
                dstSize = IntSize(cursorWidth.roundToInt().coerceAtLeast(1), cursorHeight.roundToInt().coerceAtLeast(1)),
                filterQuality = FilterQuality.None,
            )
        } else {
            val arrow = Path().apply {
                moveTo(cursorX, cursorY)
                lineTo(cursorX + cursorWidth * 0.08f, cursorY + cursorHeight * 0.84f)
                lineTo(cursorX + cursorWidth * 0.34f, cursorY + cursorHeight * 0.62f)
                lineTo(cursorX + cursorWidth * 0.52f, cursorY + cursorHeight)
                lineTo(cursorX + cursorWidth * 0.72f, cursorY + cursorHeight * 0.91f)
                lineTo(cursorX + cursorWidth * 0.55f, cursorY + cursorHeight * 0.55f)
                lineTo(cursorX + cursorWidth * 0.88f, cursorY + cursorHeight * 0.55f)
                close()
            }
            drawPath(arrow, Color.White)
            drawPath(arrow, Color.Black, style = Stroke(width = 1.2f))
        }
    }
}
