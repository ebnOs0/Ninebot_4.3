package com.example.carwithin

import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class TftSafetyTest {
    private class Peer:TftLink {
        var resets=0
        var writes=0
        var verifies=0
        var commits=0
        var time=0L
        var stop=false
        var reads=mutableListOf<ByteArray?>()
        fun ack(status:Int=0,payload:ByteArray=byteArrayOf())=TftTransfer.encode(11,status,payload,true)
        fun index(n:Int)=little(4).putInt(n).array()
        fun begin(version:Int=3,window:Int=255,last:Int=-1) {
            reads+=ack(0,little(7).put(version.toByte()).putShort(window.toShort()).putInt(last).array())
        }
        fun throughWrite() {
            begin()
            reads.add(ack(0,index(2)))
            reads.add(null)
        }
        override fun send(bytes:ByteArray) {
            when(bytes[5].u()) {
                8 -> writes++
                9 -> verifies++
                10 -> resets++
            }
        }
        override fun close() {}
        override fun read(timeoutMs:Int):ByteArray? {
            if(reads.isEmpty()) throw IOException("synthetic disconnect")
            val r=reads.removeAt(0)
            time+=if(r==null) timeoutMs.toLong() else 1L
            return r
        }
        fun run(size:Int=300,gate:()->Unit={})=
            TftTransfer(this,{},{_,_->},{check(!stop)},{time+=it},{time},gate,{commits++}).run(ByteArray(size))
        fun blocked(size:Int=300) {
            val result=runCatching { run(size) }
            assertEquals("unexpected RESET",0,resets)
            assertEquals("unexpected commit",0,commits)
            assertTrue(result.isFailure)
        }
    }
    @Test fun lateWriteThenVerifyFailure()=with(Peer()) {
        throughWrite()
        reads.add(ack(0,index(2))+ack(8))
        blocked()
        assertEquals(1,verifies)
    }
    @Test fun lateWriteWithoutVerify()=with(Peer()) {
        throughWrite()
        reads.add(ack(0,index(2)))
        reads.add(null)
        blocked()
    }
    @Test fun lateRetryAndSuccessThenGenuineVerify()=with(Peer()) {
        throughWrite()
        reads.add(ack(5,index(2))+ack(0,index(2))+ack())
        run()
        assertEquals(1,resets)
        assertEquals(1,commits)
    }
    @Test fun splitLateReplyThenDisconnect()=with(Peer()) {
        throughWrite()
        val late=ack(0,index(2))
        reads.add(late.copyOf(3))
        reads.add(late.copyOfRange(3,late.size))
        blocked()
    }
    @Test fun wrongWindowNeverAdvancesToCrc()=with(Peer()) {
        begin(window=2)
        reads.add(ack(0,index(1)))
        reads.add(ack(0,index(1)))
        reads.add(null)
        reads.add(ack())
        blocked()
        assertEquals(0,verifies)
    }
    @Test fun invalidNegotiation() {
        for((v,w) in listOf(3 to 0,3 to 256,9 to 10)) with(Peer()) {
            begin(v,w)
            blocked()
            assertEquals(0,writes)
        }
    }
    @Test fun truncatedBeginCannotBecomeLegacy() {
        for(n in 1..6) with(Peer()) {
            reads.add(ack(0,ByteArray(n){3}))
            blocked()
            assertEquals(0,writes)
        }
    }
    @Test fun staleBeginDuplicate()=with(Peer()) {
        begin();begin()
        reads.add(null);reads.add(ack())
        blocked()
        assertEquals(0,verifies)
    }
    @Test fun verifyFailureWithLongPayload()=with(Peer()) {
        throughWrite();reads.add(ack(8,index(2))+ack())
        blocked()
    }
    @Test fun gateMustRunAgainOnBeginRetry()=with(Peer()) {
        reads.add(null);throughWrite();reads.add(ack())
        var checks=0
        val result=runCatching { run { check(++checks==1) } }
        assertTrue(result.isFailure)
        assertEquals(0,writes)
        assertEquals(0,resets)
    }
    @Test fun partialDrainCannotReachCrc()=with(Peer()) {
        begin();reads.add(ack(0,index(2))+ack().copyOf(2))
        reads.add(null)
        blocked()
        assertEquals(0,verifies)
    }
    @Test fun cannotAcceptVerifyWithContradictoryTail()=with(Peer()) {
        throughWrite();reads.add(ack()+ack(8))
        blocked()
    }
    @Test fun resumeAtEndStillRequiresVerify()=with(Peer()) {
        begin(last=2);reads.add(null);reads.add(ack(8))
        blocked()
        assertEquals(0,writes)
        assertEquals(1,verifies)
    }
    @Test fun invalidChecksumAtVerify()=with(Peer()) {
        throughWrite();reads.add(ack().apply { this[lastIndex]=0 })
        blocked()
    }
}
