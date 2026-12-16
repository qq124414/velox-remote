package com.velox.remote.ui.theme

import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.spring

/**
 * Mathematically unified native Compose spring presets matching `docs/DESIGN_SYSTEM.md` §4.2:
 *
 * Harmonic oscillator with unit mass (m = 1):
 *   k = (2 * pi / R)^2
 *
 * - [snappy]          R = 0.28s, zeta = 0.82, k = 503.5
 * - [drawer]          R = 0.38s, zeta = 0.84, k = 273.4
 * - [dockSnap]        R = 0.42s, zeta = 0.76, k = 223.8
 * - [interactiveDrag] R = 0.15s, zeta = 0.86, k = 1754.6
 * - [telemetryTick]   R = 0.22s, zeta = 1.00, k = 815.7
 */
object VeloxMotion {
    const val SNAPPY_DAMPING: Float = 0.82f
    const val SNAPPY_STIFFNESS: Float = 503.5f

    const val DRAWER_DAMPING: Float = 0.84f
    const val DRAWER_STIFFNESS: Float = 273.4f

    const val DOCK_SNAP_DAMPING: Float = 0.76f
    const val DOCK_SNAP_STIFFNESS: Float = 223.8f

    const val INTERACTIVE_DRAG_DAMPING: Float = 0.86f
    const val INTERACTIVE_DRAG_STIFFNESS: Float = 1754.6f

    const val TELEMETRY_TICK_DAMPING: Float = 1.00f
    const val TELEMETRY_TICK_STIFFNESS: Float = 815.7f

    fun <T> snappy(visibilityThreshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = SNAPPY_DAMPING,
        stiffness = SNAPPY_STIFFNESS,
        visibilityThreshold = visibilityThreshold,
    )

    fun <T> drawer(visibilityThreshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = DRAWER_DAMPING,
        stiffness = DRAWER_STIFFNESS,
        visibilityThreshold = visibilityThreshold,
    )

    fun <T> dockSnap(visibilityThreshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = DOCK_SNAP_DAMPING,
        stiffness = DOCK_SNAP_STIFFNESS,
        visibilityThreshold = visibilityThreshold,
    )

    fun <T> interactiveDrag(visibilityThreshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = INTERACTIVE_DRAG_DAMPING,
        stiffness = INTERACTIVE_DRAG_STIFFNESS,
        visibilityThreshold = visibilityThreshold,
    )

    fun <T> telemetryTick(visibilityThreshold: T? = null): SpringSpec<T> = spring(
        dampingRatio = TELEMETRY_TICK_DAMPING,
        stiffness = TELEMETRY_TICK_STIFFNESS,
        visibilityThreshold = visibilityThreshold,
    )
}
