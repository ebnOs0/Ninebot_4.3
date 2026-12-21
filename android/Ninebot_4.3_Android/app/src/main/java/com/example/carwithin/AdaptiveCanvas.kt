// Adapted from xmz28/CarWithin 8e8540a, android/AdaptiveCanvas.kt (AGPL-3.0).
package com.example.carwithin


import kotlin.math.max
import kotlin.math.min

/** Keep the native aspect inside the phone encoder budget, accounting for the usable panel. */
internal fun instrumentCanvas(
    profile: StreamProfile, area: OutputDisplayArea,
    width: Int = profile.width(), height: Int = profile.height(),
): Pair<Int, Int> {
    val inset = area.bounded(width, height)
    val w = width - inset.left - inset.right
    val h = height - inset.top - inset.bottom
    val scale = min(1920.0 / max(w, h), min(1080.0 / min(w, h), max(1.0, 320.0 / min(w, h))))
    val x = (w * scale).toInt() and -2
    val y = (h * scale).toInt() and -2
    if (min(x, y) < 320) return 848 to 480
    return if (profile.rotation() % 180 == 0) x to y else y to x
}


internal fun compatibleCanvas(size: Pair<Int,Int>, fps: Int, fallback: Boolean) =
    if (fallback) Triple(848,480,min(fps,30)) else Triple(size.first,size.second,fps)
