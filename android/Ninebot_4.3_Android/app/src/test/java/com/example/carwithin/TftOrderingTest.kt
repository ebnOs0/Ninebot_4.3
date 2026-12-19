package com.example.carwithin

import org.junit.Assert.*
import org.junit.Test
import java.net.*
import java.util.concurrent.*

class TftOrderingTest {
    private fun ack(status:Int=0, index:Int?=null) =
        TftTransfer.encode(11,status,index?.let {little(4).putInt(it).array()} ?: byteArrayOf(),true)
    private inner class Peer:TftLink {
        val queue=mutableListOf<ByteArray?>()
        var time=0L
        var resets=0
        var crc=0
        var sends=0
        var first=-1L
        var last=-1L
        init { queue+=TftTransfer.encode(11,0,little(7).put(3).putShort(255).putInt(-1).array(),true) }
        override fun close() {}
        override fun send(bytes:ByteArray) {
            when(bytes[5].u()) {
                8 -> { if(first<0)first=time;last=time;sends++ }
                9 -> crc++
                10 -> resets++
            }
        }
        override fun read(timeoutMs:Int):ByteArray? {
            val r=queue.removeFirstOrNull()
            time+=if(r==null)timeoutMs.toLong() else 1
            return r
        }
        fun transfer()=TftTransfer(this,{},{_,_->},{},{time+=it},{time}).run(ByteArray(300*128))
        fun finish(tail:ByteArray=byteArrayOf()) {
            queue.add(ack(0,299));queue.add(null);queue.add(ack()+tail)
        }
        fun done() {
            transfer()
            assertEquals(1,crc);assertEquals(1,resets)
        }
    }
    @Test fun staleWindowSuccessBeforeGenuineAck()=with(Peer()) {
        queue+=ack(0,254);queue+=ack(0,254);finish();done()
    }
    @Test fun oldWindowRetryBeforeGenuineAck()=with(Peer()) {
        queue+=ack(0,254);queue+=ack(5,109);finish();done()
    }
    @Test fun retryThenOutdatedBurst()=with(Peer()) {
        queue+=ack(5,100);queue.add(null);queue+=ack(5,39);queue+=ack(0,254);finish();done()
    }
    @Test fun crcCoalescedWithDuplicateWrite()=with(Peer()) {
        queue+=ack(0,254);finish(ack(0,299));done()
    }
    @Test fun crcCoalescedWithPartialDuplicate()=with(Peer()) {
        val duplicate=ack(0,299)
        queue+=ack(0,254);finish(duplicate.copyOf(4));queue+=duplicate.copyOfRange(4,duplicate.size);done()
    }
    @Test fun badTailsNeverReset() {
        for(t in listOf(ack(8),ack(0,300),ack(5,299),ack(0,299).copyOf(3),byteArrayOf(1,2,3)+ack(0,299),
            ack(0,299).apply { this[lastIndex]=(this[lastIndex].u() xor 1).toByte() })) with(Peer()) {
            queue+=ack(0,254);finish(t)
            assertTrue(runCatching { transfer() }.isFailure)
            assertEquals(0,resets)
        }
    }
    @Test fun staleAloneCannotAdvance()=with(Peer()) {
        queue+=ack(0,254);repeat(60){ queue+=ack(0,254) }
        assertTrue(runCatching { transfer() }.isFailure)
        assertEquals(0,crc);assertEquals(0,resets)
    }
    @Test fun unmatchedIndexCannotAdvance() {
        for(ix in listOf(-2,249,300)) with(Peer()) {
            queue.add(ack(0,ix))
            assertTrue(runCatching { transfer() }.isFailure)
            assertEquals(0,crc)
        }
    }
    @Test fun pacedWindow()=with(Peer()) {
        queue+=ack(0,254);finish();done()
        assertTrue(last-first>=100)
    }
    @Test fun loopbackBurstMeasurement() {
        val addr=InetAddress.getLoopbackAddress()
        val pool=Executors.newSingleThreadExecutor()
        try {
            ServerSocket(0,1,addr).use { server ->
                val worker=pool.submit(Callable {
                    server.accept().use { s ->
                        s.soTimeout=5000
                        val input=java.io.DataInputStream(s.getInputStream())
                        val out=s.getOutputStream()
                        input.readFully(ByteArray(29))
                        out.write(TftTransfer.encode(11,0,little(7).put(3).putShort(255).putInt(-1).array(),true))
                        val results=mutableListOf<Long>()
                        repeat(4) { w ->
                            input.readFully(ByteArray(137))
                            val start=System.nanoTime()
                            input.readFully(ByteArray(137*254))
                            results.add((System.nanoTime()-start)/1000)
                            out.write(ack(0,(w+1)*255-1))
                        }
                        input.readFully(ByteArray(13));out.write(ack())
                        input.readFully(ByteArray(9))
                        results
                    }
                })
                TcpLink(Socket(addr,server.localPort).apply { tcpNoDelay=true }).use {
                    TftTransfer(it,{},{_,_->},{}).run(ByteArray(255*128*4))
                }
                println("loopback first-to-last window microseconds="+worker.get(5,TimeUnit.SECONDS))
            }
        } finally { pool.shutdownNow() }
    }
}
