package com.example.carwithin

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LocalCarLifeHostTest {
    @Test
    fun automaticSelectionPreservesOrderAndExplicitSelectionOverrides() {
        val packages = setOf("com.oplus.ocar", "com.miui.carlink", "com.baidu.carlife")
        val hosts = LocalCarLifeHost.installed(packages::contains)
        assertEquals(listOf(LocalCarLifeHost.OPPO, LocalCarLifeHost.XIAOMI, LocalCarLifeHost.BAIDU_CARLIFE), hosts)
        assertEquals(LocalCarLifeHost.OPPO, LocalCarLifeHost.resolve(null, hosts))
        assertEquals(LocalCarLifeHost.XIAOMI, LocalCarLifeHost.resolve(LocalCarLifeHost.XIAOMI, hosts))
    }

    @Test
    fun vivoRequiresBothCarLauncherAndCarLifeAdapter() {
        val onlyLauncher = setOf("com.vivo.carlauncher", "com.baidu.carlife")
        val hostsWithoutAdapter = LocalCarLifeHost.installed(onlyLauncher::contains)
        assertEquals(listOf(LocalCarLifeHost.BAIDU_CARLIFE), hostsWithoutAdapter)
        assertEquals(LocalCarLifeHost.BAIDU_CARLIFE, LocalCarLifeHost.resolve(LocalCarLifeHost.VIVO_JOVI, hostsWithoutAdapter))

        val withAdapter = LocalCarLifeHost.installed((onlyLauncher + "com.baidu.carlife.vivo")::contains)
        assertEquals(LocalCarLifeHost.VIVO_JOVI, LocalCarLifeHost.resolve(null, withAdapter))
        assertEquals(60_000L, LocalCarLifeHost.VIVO_JOVI.connectTimeoutMs)
    }

    @Test
    fun samsungRequiresBothCarLinkAndCarLifeAdapter() {
        val onlyCarLink = setOf("com.samsung.android.carlink", "com.baidu.carlife")
        val hostsWithoutAdapter = LocalCarLifeHost.installed(onlyCarLink::contains)
        assertEquals(listOf(LocalCarLifeHost.BAIDU_CARLIFE), hostsWithoutAdapter)
        assertEquals(LocalCarLifeHost.BAIDU_CARLIFE, LocalCarLifeHost.resolve(LocalCarLifeHost.SAMSUNG, hostsWithoutAdapter))

        val withAdapter = LocalCarLifeHost.installed((onlyCarLink + "com.baidu.carlife.samsung")::contains)
        assertEquals(listOf(LocalCarLifeHost.SAMSUNG, LocalCarLifeHost.BAIDU_CARLIFE), withAdapter)
        assertEquals(LocalCarLifeHost.SAMSUNG, LocalCarLifeHost.resolve(null, withAdapter))
        assertEquals(60_000L, LocalCarLifeHost.SAMSUNG.connectTimeoutMs)
    }

    @Test
    fun samsungStarterRestartRetryAppliesToSamsungHostAndSamsungBaidu() {
        assertTrue(LocalCarLifeHost.SAMSUNG.shouldRetryStarterRestart("samsung"))
        assertTrue(LocalCarLifeHost.SAMSUNG.shouldRetryStarterRestart("Samsung"))
        assertTrue(LocalCarLifeHost.BAIDU_CARLIFE.shouldRetryStarterRestart("samsung"))
        assertFalse(LocalCarLifeHost.BAIDU_CARLIFE.shouldRetryStarterRestart("Xiaomi"))
        assertFalse(LocalCarLifeHost.XIAOMI.shouldRetryStarterRestart("Xiaomi"))
        assertFalse(LocalCarLifeHost.VIVO_JOVI.shouldRetryStarterRestart("vivo"))
        assertNull(LocalCarLifeHost.resolve(null, emptyList()))
    }

    @Test
    fun protocolTraitsMatchEachBrandBehaviour() {
        assertEquals(0, LocalCarLifeHost.OPPO.protocolMinor)
        assertFalse(LocalCarLifeHost.OPPO.defersChannels)
        assertFalse(LocalCarLifeHost.OPPO.officialDeviceInfo)

        assertEquals(1, LocalCarLifeHost.XIAOMI.protocolMinor)
        assertTrue(LocalCarLifeHost.XIAOMI.defersChannels)
        assertTrue(LocalCarLifeHost.XIAOMI.officialDeviceInfo)

        assertEquals(0, LocalCarLifeHost.VIVO_JOVI.protocolMinor)
        assertFalse(LocalCarLifeHost.VIVO_JOVI.defersChannels)
        assertFalse(LocalCarLifeHost.VIVO_JOVI.officialDeviceInfo)

        assertEquals(0, LocalCarLifeHost.SAMSUNG.protocolMinor)
        assertFalse(LocalCarLifeHost.SAMSUNG.defersChannels)
        assertFalse(LocalCarLifeHost.SAMSUNG.officialDeviceInfo)
    }
}
