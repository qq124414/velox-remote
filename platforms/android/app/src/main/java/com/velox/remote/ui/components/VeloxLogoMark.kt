package com.velox.remote.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.velox.remote.ui.theme.VeloxTheme

/**
 * Exact 1:1 Jetpack Compose vector renderer for the master Velox brand mark
 * (`assets/logo/velox-logo.svg` & `assets/logo/velox-mark.svg`, `1024x1024` viewport).
 *
 * - When [showTile] is `true`, renders the carbon-slate squircle tile (`#22242A -> #141416`)
 *   with double rim polish and dark-surface glyph fills (`#A1A1AA`, `#F5F5F7`, `#1677FF`).
 * - When [showTile] is `false`, renders the transparent glyph-only mark adapting automatically
 *   to Light (`#8E8E93`, `#141414`, `#1677FF`) and Dark (`#A1A1AA`, `#F5F5F7`, `#1677FF`).
 */
@Composable
fun VeloxLogoMark(
    modifier: Modifier = Modifier,
    size: Dp = 32.dp,
    showTile: Boolean = true,
) {
    val colors = VeloxTheme.colors
    val rightWingPath = remember {
        PathParser().parsePathString(RIGHT_WING_PATH_DATA).toPath()
    }
    val leftWingPath = remember {
        PathParser().parsePathString(LEFT_WING_PATH_DATA).toPath()
    }

    val rightWingColor = when {
        showTile || colors.isDark -> Color(0xFFA1A1AA)
        else -> Color(0xFF8E8E93)
    }
    val leftWingColor = when {
        showTile || colors.isDark -> Color(0xFFF5F5F7)
        else -> Color(0xFF141414)
    }
    val liveNodeColor = Color(0xFF1677FF)

    Canvas(modifier = modifier.size(size)) {
        val sx = this.size.width / VIEWPORT_SIZE
        val sy = this.size.height / VIEWPORT_SIZE

        withTransform({
            scale(scaleX = sx, scaleY = sy, pivot = Offset.Zero)
        }) {
            if (showTile) {
                val tileBrush = Brush.verticalGradient(
                    colors = listOf(Color(0xFF22242A), Color(0xFF141416)),
                    startY = 0f,
                    endY = VIEWPORT_SIZE,
                )
                drawRoundRect(
                    brush = tileBrush,
                    topLeft = Offset.Zero,
                    size = Size(VIEWPORT_SIZE, VIEWPORT_SIZE),
                    cornerRadius = CornerRadius(236f, 236f),
                )
                // Inner highlight rim
                drawRoundRect(
                    color = Color.White.copy(alpha = 0.12f),
                    topLeft = Offset(12f, 12f),
                    size = Size(1000f, 1000f),
                    cornerRadius = CornerRadius(224f, 224f),
                    style = Stroke(width = 6f),
                )
                // Outer crisp hairline
                drawRoundRect(
                    color = Color.Black.copy(alpha = 0.35f),
                    topLeft = Offset(2f, 2f),
                    size = Size(1020f, 1020f),
                    cornerRadius = CornerRadius(234f, 234f),
                    style = Stroke(width = 4f),
                )
            }

            // 1. Right Companion Wing (Bottom Layer)
            drawPath(path = rightWingPath, color = rightWingColor)
            // 2. Left Primary Wing (Top Layer)
            drawPath(path = leftWingPath, color = leftWingColor)
            // 3. P2P Live Node (Upper-Right Crown)
            drawCircle(
                color = liveNodeColor,
                radius = 64f,
                center = Offset(736f, 316f),
            )
        }
    }
}

private const val VIEWPORT_SIZE = 1024f

private const val RIGHT_WING_PATH_DATA =
    "M 568.35 762.34 L 713.65 492.50 A 64.00 64.00 0 0 0 600.95 431.82 L 455.65 701.66 A 64.00 64.00 0 0 0 568.35 762.34 Z"

private const val LEFT_WING_PATH_DATA =
    "M 231.65 346.34 L 455.65 762.34 A 64.00 64.00 0 0 0 568.35 701.66 L 344.35 285.66 A 64.00 64.00 0 0 0 231.65 346.34 Z"
