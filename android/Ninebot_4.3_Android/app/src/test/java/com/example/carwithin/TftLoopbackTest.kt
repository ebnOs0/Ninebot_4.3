package com.example.carwithin

import java.io.*
import java.net.*
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.concurrent.*
import org.junit.Assert.*
import org.junit.Test

/** Local sockets only. No radios, no persisted frames, no configurable endpoint. */
class TftLoopbackTest {
    private enum class Mode { NORMAL, LATE_ERROR, LATE_OK, DISCONNECT, CANCEL, RETRY, RESUME }
    private fun firmware(name:String, fallback:Int):ByteArray {
        val path=System.getenv(name) ?: return ByteArray(fallback) { (it*7+123).toByte() }
        return File(path).readBytes().also {
            check(it.size==fallback)
            println("$name size=${it.size} sha256=${digest(it,"SHA-256").hex()}")
        }
    }
    private fun exercise(data:ByteArray,mode:Mode) {
        val address=InetAddress.getLoopbackAddress()
        val pool=Executors.newSingleThreadExecutor()
        val packets=(data.size+127)/128
        val window=255
        val start=if(mode==Mode.RESUME) 262 else 0
        var cancelled=false
        var committed=false
        var progress=0
        var resets=0
        var received=0
        var sawVerify=false
        val digest=MessageDigest.getInstance("MD5").digest(data)
        val crc=data.fold(0L){sum,b->sum+(b.toInt() and 255)}.inv().toInt()
        try {
            ServerSocket(0,1,address).use { server ->
                server.soTimeout=5000
                val peer=pool.submit(Callable {
                    server.accept().use { socket ->
                        check(socket.inetAddress.isLoopbackAddress)
                        socket.soTimeout=5000
                        socket.tcpNoDelay=true
                        val input=DataInputStream(BufferedInputStream(socket.getInputStream()))
                        val out=socket.getOutputStream()
                        fun reply(status:Int,index:Int?=null,begin:Boolean=false):ByteArray {
                            val bytes=ByteArrayOutputStream()
                            val length=if(begin)7 else if(index==null)0 else 4
                            bytes.write(90);bytes.write(165);bytes.write(length)
                            bytes.write(35);bytes.write(62);bytes.write(11);bytes.write(status)
                            if(begin) { bytes.write(3);bytes.write(window);bytes.write(0) }
                            if(index!=null) for(i in 0..3) bytes.write(index ushr (8*i))
                            val check=65535-bytes.toByteArray().drop(2).sumOf{it.toInt() and 255}
                            bytes.write(check);bytes.write(check ushr 8)
                            return bytes.toByteArray()
                        }
                        var next=start
                        var retry=mode==Mode.RETRY
                        var began=false
                        while(true) {
                            val first=input.read()
                            if(first<0) break
                            check(first==90 && input.readUnsignedByte()==165)
                            val length=input.readUnsignedByte()
                            check(length<=128)
                            val body=ByteArray(4+length)
                            input.readFully(body)
                            val actual=input.readUnsignedByte()+256*input.readUnsignedByte()
                            check(actual+length+body.sumOf { it.toInt() and 255 }==65535)
                            check(body[0].toInt()==62 && body[1].toInt()==35)
                            val idx=body[3].toInt() and 255
                            val payload=ByteBuffer.wrap(body,4,length).order(ByteOrder.LITTLE_ENDIAN)
                            when(body[2].toInt()) {
                                7 -> {
                                    check(!began && idx==0 && length==20 && payload.int==data.size)
                                    check(body.copyOfRange(8,24).contentEquals(digest))
                                    began=true
                                    val a=reply(0,start-1,true)
                                    out.write(a,0,2);out.write(a,2,a.size-2)
                                }
                                8 -> {
                                    check(began && !sawVerify && idx==next%window)
                                    check(length==minOf(128,data.size-next*128))
                                    for(i in 0 until length) check(data[next*128+i]==body[4+i])
                                    received++
                                    next++
                                    if(next%window==0 || next==packets) {
                                        if(retry) {
                                            retry=false
                                            next=41
                                            out.write(reply(5,39)+reply(5,40)+reply(5,39))
                                        } else out.write(reply(0,next-1))
                                    }
                                }
                                9 -> {
                                    check(next==packets && idx==0 && length==4 && payload.int==crc)
                                    check(!sawVerify)
                                    sawVerify=true
                                    when(mode) {
                                        Mode.LATE_ERROR -> out.write(reply(0,next-1)+reply(8))
                                        Mode.LATE_OK -> out.write(reply(5,next-1)+reply(0,next-1)+reply(0))
                                        Mode.DISCONNECT -> { out.write(reply(0,next-1));break }
                                        else -> out.write(reply(0))
                                    }
                                }
                                10 -> { check(sawVerify && length==0 && idx==0);resets++ }
                                else -> error("Unexpected command")
                            }
                        }
                    }
                })
                val result=runCatching {
                    TcpLink(Socket(address,server.localPort).apply { tcpNoDelay=true }).use { link ->
                        TftTransfer(link,{},{done,total->
                            check(done>progress && total==packets)
                            progress=done
                            if(mode==Mode.CANCEL) cancelled=true
                        },{check(!cancelled)},beforeReset={committed=true}).run(data)
                    }
                }
                peer.get(10,TimeUnit.SECONDS)
                val success=mode !in setOf(Mode.LATE_ERROR,Mode.DISCONNECT,Mode.CANCEL)
                assertEquals(success,result.isSuccess)
                assertEquals(success,committed)
                assertEquals(if(success)1 else 0,resets)
                assertEquals(mode!=Mode.CANCEL,sawVerify)
                if(mode!=Mode.CANCEL) {
                    assertEquals(packets-start+if(mode==Mode.RETRY)214 else 0,received)
                    assertEquals(packets,progress)
                }
            }
        } finally { pool.shutdownNow() }
    }
    @Test fun stock()=exercise(firmware("N3_AUDIT_STOCK",3594376),Mode.NORMAL)
    @Test fun custom()=exercise(firmware("N3_AUDIT_CUSTOM",7586312),Mode.NORMAL)
    @Test fun v38Full()=exercise(firmware("N3_AUDIT_CURRENT",7952648),Mode.NORMAL)
    @Test fun customResume()=exercise(firmware("N3_AUDIT_CURRENT",7952648),Mode.RESUME)
    @Test fun burst()=exercise(ByteArray(71001),Mode.RETRY)
    @Test fun rejectAfterLateWrite()=exercise(ByteArray(2049),Mode.LATE_ERROR)
    @Test fun genuineVerifyAfterLateWrite()=exercise(ByteArray(2049),Mode.LATE_OK)
    @Test fun disconnectAfterLateWrite()=exercise(ByteArray(2049),Mode.DISCONNECT)
    @Test fun stopDuringWrite()=exercise(ByteArray(72000),Mode.CANCEL)
}
