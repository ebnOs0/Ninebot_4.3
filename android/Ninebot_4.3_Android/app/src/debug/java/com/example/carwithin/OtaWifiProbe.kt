package com.example.carwithin

import android.app.*
import android.content.*
import android.net.*
import android.os.*
import java.net.Inet4Address
import java.net.Socket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Verifies request/callback registration and socket binding without connecting to any peer. */
class OtaWifiProbe : Instrumentation() {
    override fun onCreate(arguments:Bundle?) { super.onCreate(arguments);start() }
    @Suppress("DEPRECATION")
    override fun onStart() {
        val result=Bundle()
        val ctx=targetContext
        val ready=CountDownLatch(1)
        lateinit var service:ProjectionService
        val conn=object:ServiceConnection {
            override fun onServiceConnected(name:ComponentName,binder:IBinder) {
                service=(binder as ProjectionService.LocalBinder).service
                ready.countDown()
            }
            override fun onServiceDisconnected(name:ComponentName) {}
        }
        try {
            check(ctx.bindService(Intent(ctx,ProjectionService::class.java),conn,Context.BIND_AUTO_CREATE))
            try {
                check(ready.await(8,TimeUnit.SECONDS))
                val cm=ctx.getSystemService(ConnectivityManager::class.java)
                val n=cm.allNetworks.first { cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)==true }
                val local=cm.getLinkProperties(n)!!.linkAddresses.map { it.address }.filterIsInstance<Inet4Address>().first()
                repeat(3) {
                    OtaWifi(service,local).use { wifi ->
                        wifi.watch()
                        Socket().use { socket ->
                            wifi.bind(socket)
                            Thread.sleep(300)
                            wifi.checkRoute()
                            check(!socket.isClosed && !socket.isConnected)
                        }
                    }
                }
                result.putString("outcome","PASS: registered, bound, released x3. No TCP connection")
            } finally { ctx.unbindService(conn) }
            finish(Activity.RESULT_OK,result)
        } catch(e:Throwable) {
            result.putString("failure",e.javaClass.simpleName+" "+e.stackTrace.firstOrNull()?.lineNumber)
            finish(Activity.RESULT_CANCELED,result)
        }
    }
}
