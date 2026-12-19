package com.example.carwithin

import android.net.*
import java.io.Closeable
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

/** The selected route never follows the phone's default network. */
internal class OtaRouteState<T>(private val selected:T?) {
    @Volatile private var lost=false
    @Volatile private var socket:Socket?=null

    fun attach(s:Socket) {
        socket=s
        checkConnected()
    }
    fun networkLost(which:T) {
        if(selected==which) disconnect()
    }
    fun disconnect() {
        lost=true
        runCatching { socket?.close() }
    }
    fun checkConnected() {
        check(!lost) { "仪表 Wi-Fi 已断开，请保持供电并核实仪表状态" }
    }
}

/** A local Wi-Fi request is a best-effort hold, not proof of instrument identity.
 * Never use the network from onAvailable as a replacement for the selected one. */
internal class OtaWifi(
    private val service:ProjectionService,
    val remote:InetAddress
):Closeable {
    private val cm=service.getSystemService(ConnectivityManager::class.java)
    private val direct=service.instrumentRoute?.takeIf { it.remote()==remote }
    private val network:Network? = if(direct!=null) direct.network() else {
        @Suppress("DEPRECATION")
        val candidates=cm.allNetworks.filter { n ->
            cm.getNetworkCapabilities(n)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)==true &&
                cm.getLinkProperties(n)?.routes?.any { !it.isDefaultRoute && it.matches(remote) }==true
        }
        require(candidates.size<=1) { "多个 Wi-Fi 网络可达目标，请只连接本车仪表" }
        candidates.singleOrNull()
    }
    private val state=OtaRouteState(network)
    private val monitor=object:ConnectivityManager.NetworkCallback() {
        override fun onLost(n:Network) { state.networkLost(n) }
    }
    private val hold=object:ConnectivityManager.NetworkCallback() {}
    private var watching=false
    private var requested=false

    init { require(direct!=null || network!=null) { "请连接仪表 Wi-Fi 或 Wi-Fi Direct，核实地址" } }

    fun disconnect() = state.disconnect()

    fun watch() {
        // P2P is held by WifiP2pManager; some devices expose only a local interface.
        if(network==null) return
        val request=NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        cm.registerNetworkCallback(request,monitor)
        watching=true
        if(direct==null) {
            cm.requestNetwork(request,hold)
            requested=true
        }
        check(cm.getLinkProperties(network)!=null) { "仪表网络已失效，请重新连接" }
    }

    fun checkRoute() {
        if(direct!=null && service.instrumentRoute!=direct) state.disconnect()
        state.checkConnected()
    }

    fun bind(s:Socket) {
        state.attach(s)
        checkRoute()
        network?.bindSocket(s)
        direct?.let { s.bind(InetSocketAddress(it.local(),0)) }
    }

    override fun close() {
        if(requested) runCatching { cm.unregisterNetworkCallback(hold) }
        if(watching) runCatching { cm.unregisterNetworkCallback(monitor) }
        requested=false
        watching=false
    }
}
