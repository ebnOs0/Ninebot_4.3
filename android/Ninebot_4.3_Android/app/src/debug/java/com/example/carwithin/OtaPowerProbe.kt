package com.example.carwithin

import android.app.*
import android.content.*
import android.os.*
import java.net.*
import java.util.concurrent.*
import kotlin.concurrent.thread

/** Debug-only instrumentation. Loopback traffic only, no firmware, BLE or OTA commands. */
class OtaPowerProbe : Instrumentation() {
    override fun onCreate(arguments:Bundle?) { super.onCreate(arguments); start() }
    override fun onStart() {
        val result=Bundle()
        val ctx=targetContext
        val ready=CountDownLatch(1)
        lateinit var service:ProjectionService
        val conn=object: ServiceConnection {
            override fun onServiceConnected(name:ComponentName, binder:IBinder) {
                service=(binder as ProjectionService.LocalBinder).service
                ready.countDown()
            }
            override fun onServiceDisconnected(name:ComponentName) {}
        }
        try {
            val activity=startActivitySync(Intent(ctx,MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            check(ctx.bindService(Intent(ctx,ProjectionService::class.java),conn,Context.BIND_AUTO_CREATE))
            try {
                check(ready.await(8,TimeUnit.SECONDS))
                runOnMainSync { service.keepRunning(installing=true) }
                val pm=ctx.getSystemService(PowerManager::class.java)
                val addr=InetAddress.getLoopbackAddress()
                ServerSocket(0,1,addr).use { server ->
                    server.soTimeout=5000
                    val peer=thread {
                        server.accept().use {
                            Thread.sleep(65000)
                            it.getOutputStream().write(1)
                        }
                    }
                    OtaPower.android(service).use { power ->
                        power.acquire()
                        TcpLink(Socket(addr,server.localPort)).use { link ->
                            val start=SystemClock.elapsedRealtime()
                            sendStatus(1,Bundle().apply { putString("phase","locked") })
                            check(link.read(60000)==null)
                            result.putLong("timeoutMs",SystemClock.elapsedRealtime()-start)
                            result.putBoolean("screenOffAtTimeout",!pm.isInteractive)
                            power.checkpoint()
                            check(link.read(15000)?.single()?.toInt()==1)
                            result.putLong("receivedMs",SystemClock.elapsedRealtime()-start)
                            result.putBoolean("screenOffAtReceive",!pm.isInteractive)
                        }
                    }
                    peer.join()
                }
                runOnMainSync { service.releaseForegroundIfIdle() }
            } finally {
                ctx.unbindService(conn)
                runOnMainSync { activity.finish() }
            }
            result.putString("outcome","PASS")
            finish(Activity.RESULT_OK,result)
        } catch(e:Throwable) {
            result.putString("error",e.javaClass.simpleName+" "+e.message)
            finish(Activity.RESULT_CANCELED,result)
        }
    }
}
