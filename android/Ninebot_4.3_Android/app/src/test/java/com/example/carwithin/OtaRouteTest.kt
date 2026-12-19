package com.example.carwithin

import java.net.Socket
import org.junit.Assert.*
import org.junit.Test

class OtaRouteTest {
    @Test fun unrelatedMobileOrWifiLossDoesNotCloseInstrument() {
        Socket().use { s ->
            val route=OtaRouteState("instrument")
            route.attach(s)
            route.networkLost("mobile")
            route.networkLost("another wifi")
            route.checkConnected()
            assertFalse(s.isClosed)
        }
    }
    @Test fun selectedNetworkLossClosesSocketAndStopsRetries() {
        val route=OtaRouteState("instrument")
        Socket().use { s ->
            route.attach(s)
            route.networkLost("instrument")
            assertTrue(s.isClosed)
            assertTrue(runCatching { route.checkConnected() }.isFailure)
        }
        Socket().use { next -> assertTrue(runCatching { route.attach(next) }.isFailure) }
    }
    @Test fun lostBeforeConnectCannotRebind() {
        val route=OtaRouteState(7)
        route.networkLost(7)
        Socket().use { assertTrue(runCatching { route.attach(it) }.isFailure) }
    }
    @Test fun directInterfaceOnly() {
        val route=OtaRouteState<String>(null)
        Socket().use {
            route.attach(it)
            route.networkLost("default")
            route.checkConnected()
            route.disconnect()
            assertTrue(it.isClosed)
        }
    }
}
