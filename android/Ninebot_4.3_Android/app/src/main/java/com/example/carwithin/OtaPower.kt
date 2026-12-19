package com.example.carwithin

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import java.io.Closeable

/** One writer owns this lease. Screen state and Activity recreation never own it. */
internal class OtaPower(
    private val cpu: Lock,
    private val wifi: Lock,
    private val clock: () -> Long
) : Closeable {
    interface Lock {
        fun acquire()
        fun held(): Boolean
        fun release()
    }

    private var nextRenewal = Long.MAX_VALUE
    private var closed = false

    fun acquire() {
        check(!closed && nextRenewal == Long.MAX_VALUE)
        cpu.acquire()
        check(cpu.held()) { "无法保持 CPU 唤醒，停止刷写" }
        wifi.acquire()
        check(wifi.held()) { "无法获取 Wi-Fi 锁，停止刷写" }
        nextRenewal = clock() + RENEW_AFTER
    }

    // Progress renews the watchdog. A wedged worker cannot keep the CPU awake forever.
    fun checkpoint() {
        check(!closed && nextRenewal != Long.MAX_VALUE)
        val now = clock()
        if(now < nextRenewal) return
        check(cpu.held() && wifi.held()) { "刷写电源保护已失效" }
        cpu.acquire()
        check(cpu.held()) { "无法续期 CPU 唤醒锁" }
        nextRenewal = now + RENEW_AFTER
    }

    override fun close() {
        if(closed) return
        closed = true
        try {
            if(wifi.held()) wifi.release()
        } finally {
            if(cpu.held()) cpu.release()
        }
    }

    companion object {
        // Even immediately before renewal there is > 60s left for a silent VERIFY.
        const val WATCHDOG = 180_000L
        const val RENEW_AFTER = 45_000L

        @Suppress("DEPRECATION")
        fun android(context: Context): OtaPower {
            val app = context.applicationContext
            val wake = app.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "NinebotN3:OtaCpu")
                .apply { setReferenceCounted(false) }
            // API 34+ remaps HIGH_PERF to LOW_LATENCY. The latter is effective
            // only for an interactive foreground app connected to an AP.
            val mode = if(Build.VERSION.SDK_INT >= 34) WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                else WifiManager.WIFI_MODE_FULL_HIGH_PERF
            val radio = app.getSystemService(WifiManager::class.java)
                .createWifiLock(mode, "NinebotN3:OtaWifi")
                .apply { setReferenceCounted(false) }
            return OtaPower(object : Lock {
                override fun acquire() = wake.acquire(WATCHDOG)
                override fun held() = wake.isHeld
                override fun release() = wake.release()
            }, object : Lock {
                override fun acquire() = radio.acquire()
                override fun held() = radio.isHeld
                override fun release() = radio.release()
            }, SystemClock::elapsedRealtime)
        }
    }
}
