package com.example.carwithin

// N3 14111 DIS rVrlaVoltage, little endian in 10 mV steps.
// No fallback to battery bay nominal values or SOC estimates.
internal class PackVoltage {
    private var sample: Int? = null
    private var at = 0L
    private var requested: Long? = null
    private var misses = 0
    private var board = 1
    private var index = 177
    private var bay = 0
    private var queriedBays = false
    private var lastDis = 0L
    private var first: Int? = null
    private var changed: Long? = null
    private var bayMisses = 0

    @Synchronized fun clear() {
        sample = null
        requested = null
        misses = 0
        bay = 0
        queriedBays = false
        first = null
        changed = null
        bayMisses = 0
    }
    @Synchronized fun query(now: Long): Pair<Int,Int>? {
        if (!request(now)) return null
        return board to index
    }
    @Synchronized fun request(now: Long): Boolean {
        val previous = requested
        val backedOff = misses >= 3 && queriedBays && (bay == 0 || bayMisses >= 3)
        if (previous != null && now - previous < if (backedOff) 15000L else 1500L) return false
        requested = now
        board = 1
        if (misses >= 3 && !queriedBays) {
            queriedBays = true
            index = 178
        } else if (misses >= 3 && bay != 0 && bayMisses < 3 && now-lastDis < 9000L) {
            board = bay
            index = 26
            bayMisses++
        } else {
            lastDis = now
            index = 177
            misses = minOf(misses + 1, 3)
        }
        return true
    }
    @Synchronized fun receive(frame: NinebotBleProtocol.Frame, now: Long) {
        if (frame.src != board || frame.dst != 0x3e || frame.command != 4 || frame.index != index ||
            frame.payload.size != 2 || now - (requested ?: return) !in 0L..2500L) return
        val cv = (frame.payload[0].toInt() and 255) or ((frame.payload[1].toInt() and 255) shl 8)
        if (index == 178) {
            bay = when ((cv shr 8) and 7) { 1 -> 7; 2 -> 6; 4 -> 5; else -> 0 }
            return
        }
        if (cv !in 1000..15000) { sample = null; return }
        if (board != 1) {
            bayMisses = 0
            val old = first
            first = cv
            if (old == null || kotlin.math.abs(old-cv) > 500) { changed = null; return }
            if (old != cv) changed = now
            if (now - (changed ?: return) !in 0L..10000L) return
        } else {
            misses = 0
            queriedBays = false
            first = null
            changed = null
            bay = 0
            bayMisses = 0
        }
        sample = cv
        at = now
    }
    @Synchronized fun take(now: Long): ByteArray? {
        val cv = sample ?: return null
        sample = null
        if (now - at !in 0L..2000L) return null
        return byteArrayOf(78,51,86,49,(cv shr 8).toByte(),cv.toByte())
    }
}
