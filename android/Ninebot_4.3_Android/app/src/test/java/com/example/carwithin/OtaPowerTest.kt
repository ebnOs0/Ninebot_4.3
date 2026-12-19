package com.example.carwithin

import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CancellationException

class OtaPowerTest {
    private class Fake:OtaPower.Lock {
        var active=false
        var acquisitions=0
        var releases=0
        var fail=false
        var failRelease=false
        override fun acquire() {
            check(!fail)
            active=true
            acquisitions++
        }
        override fun held()=active
        override fun release() {
            active=false
            releases++
            check(!failRelease)
        }
    }
    private val cpu=Fake()
    private val radio=Fake()
    private var now=0L
    private val power=OtaPower(cpu,radio){ now }

    @Test fun sustainedProgressAndSilentVerify() {
        power.use {
            it.acquire()
            repeat(12) {
                now+=OtaPower.RENEW_AFTER
                power.checkpoint()
                assertTrue(cpu.active && radio.active)
            }
            now+=60000
            assertTrue(OtaPower.WATCHDOG-OtaPower.RENEW_AFTER>60000)
            it.checkpoint()
        }
        assertEquals(14,cpu.acquisitions)
        assertEquals(1,radio.acquisitions)
        power.close()
        assertEquals(1,cpu.releases)
        assertEquals(1,radio.releases)
    }
    @Test fun cpuDeniedNeverStartsRadio() {
        cpu.fail=true
        assertTrue(runCatching { power.use { it.acquire() } }.isFailure)
        assertEquals(0,radio.acquisitions)
    }
    @Test fun wifiDeniedReleasesCpu() {
        radio.fail=true
        assertTrue(runCatching { power.use { it.acquire() } }.isFailure)
        assertFalse(cpu.active)
    }
    @Test fun cancellationReleasesBoth() {
        val failure=runCatching { power.use { it.acquire();throw CancellationException() } }
        assertTrue(failure.exceptionOrNull() is CancellationException)
        assertFalse(cpu.active || radio.active)
    }
    @Test fun releaseFailureStillFreesCpu() {
        radio.failRelease=true
        assertTrue(runCatching { power.use { it.acquire() } }.isFailure)
        assertFalse(cpu.active)
    }
    @Test fun expiredWatchdogStopsAtCheckpoint() {
        assertTrue(runCatching {
            power.use {
                it.acquire()
                now=OtaPower.WATCHDOG
                cpu.active=false
                it.checkpoint()
            }
        }.isFailure)
        assertFalse(radio.active)
    }
    @Test fun renewalFailureReleasesBoth() {
        assertTrue(runCatching {
            power.use {
                it.acquire()
                now=OtaPower.RENEW_AFTER
                cpu.fail=true
                it.checkpoint()
            }
        }.isFailure)
        assertFalse(cpu.active || radio.active)
    }
}
