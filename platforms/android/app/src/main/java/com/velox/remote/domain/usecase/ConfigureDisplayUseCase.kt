package com.velox.remote.domain.usecase

import com.velox.remote.domain.model.DisplayConfiguration
import com.velox.remote.domain.model.DisplayPreset
import com.velox.remote.domain.model.StreamTelemetry

/**
 * Pure Kotlin use case coordinating single-tap UU远程 display changes
 * (`Native`, `4K@120`, `2K@170`, `1080P@60`, `4:4:4`, `HDR`, `Virtual Display`,
 * `Privacy Blank`, and multi-monitor switching).
 *
 * Strictly zero `android.*` imports (Gate F1).
 */
class ConfigureDisplayUseCase(
    private val gateway: VeloxSessionGateway,
) {
    operator fun invoke(config: DisplayConfiguration): Boolean {
        val sanitized = config.copy(
            monitorIndex = config.monitorIndex.coerceAtLeast(0),
            nativeWidth = config.nativeWidth.coerceAtLeast(640),
            nativeHeight = config.nativeHeight.coerceAtLeast(360),
            nativeHz = config.nativeHz.coerceIn(30, 240),
        )
        return gateway.configureDisplay(sanitized) == 0
    }

    fun applyPreset(
        current: StreamTelemetry,
        preset: DisplayPreset,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
    ): Boolean = invoke(
        DisplayConfiguration(
            monitorIndex = current.activeMonitor,
            preset = preset,
            nativeWidth = nativeWidth,
            nativeHeight = nativeHeight,
            nativeHz = nativeHz,
            virtualDisplay = current.virtualDisplayOn,
            privacyBlank = current.privacyBlankOn,
            yuv444 = current.yuv444On,
            hdr = current.hdrOn,
        ),
    )

    fun toggleYuv444(
        current: StreamTelemetry,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
    ): Boolean = updateFlag(
        current = current,
        nativeWidth = nativeWidth,
        nativeHeight = nativeHeight,
        nativeHz = nativeHz,
        yuv444 = !current.yuv444On,
    )

    fun toggleHdr(
        current: StreamTelemetry,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
    ): Boolean = updateFlag(
        current = current,
        nativeWidth = nativeWidth,
        nativeHeight = nativeHeight,
        nativeHz = nativeHz,
        hdr = !current.hdrOn,
    )

    fun toggleVirtualDisplay(
        current: StreamTelemetry,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
    ): Boolean = updateFlag(
        current = current,
        nativeWidth = nativeWidth,
        nativeHeight = nativeHeight,
        nativeHz = nativeHz,
        virtualDisplay = !current.virtualDisplayOn,
    )

    fun togglePrivacyBlank(
        current: StreamTelemetry,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
    ): Boolean = updateFlag(
        current = current,
        nativeWidth = nativeWidth,
        nativeHeight = nativeHeight,
        nativeHz = nativeHz,
        privacyBlank = !current.privacyBlankOn,
    )

    fun selectMonitor(
        current: StreamTelemetry,
        monitorIndex: Int,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
    ): Boolean = updateFlag(
        current = current,
        nativeWidth = nativeWidth,
        nativeHeight = nativeHeight,
        nativeHz = nativeHz,
        monitorIndex = monitorIndex.coerceIn(0, (current.monitorCount - 1).coerceAtLeast(0)),
    )

    private fun updateFlag(
        current: StreamTelemetry,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
        monitorIndex: Int = current.activeMonitor,
        virtualDisplay: Boolean = current.virtualDisplayOn,
        privacyBlank: Boolean = current.privacyBlankOn,
        yuv444: Boolean = current.yuv444On,
        hdr: Boolean = current.hdrOn,
    ): Boolean {
        val width = if (current.remoteWidth >= 640) current.remoteWidth else nativeWidth
        val height = if (current.remoteHeight >= 360) current.remoteHeight else nativeHeight
        val hz = if (current.remoteHz in 30..240) current.remoteHz else nativeHz
        return invoke(
            DisplayConfiguration(
                monitorIndex = monitorIndex,
                preset = DisplayPreset.NATIVE,
                nativeWidth = width,
                nativeHeight = height,
                nativeHz = hz,
                virtualDisplay = virtualDisplay,
                privacyBlank = privacyBlank,
                yuv444 = yuv444,
                hdr = hdr,
            ),
        )
    }
}
