package com.example.carwithin

import org.junit.Assert.*
import org.junit.Test

class TftTransferTest {
    private class Fake: TftLink {
        val sent=mutableListOf<Int>()
        val responses=mutableListOf<ByteArray?>()
        var timeout=0
        var packetTotal=0
        fun ack(code:Int=0,data:ByteArray=byteArrayOf()) { responses.add(TftTransfer.encode(11,code,data,true)) }
        fun written(index:Int) = ack(0,little(4).putInt(index).array())
        fun begin(window:Int=255,last:Int=-1) { ack(0,little(7).put(3).putShort(window.toShort()).putInt(last).array()) }
        override fun send(bytes:ByteArray) {
            sent+=bytes[5].u()
            var i=0
            var n=0
            while(i<bytes.size) {
                if(bytes[i+5].u()==8) packetTotal++
                i+=bytes[i+2].u()+9
                n++
            }
            assertEquals(bytes.size,i)
            assertTrue(n<=4)
        }
        override fun read(timeoutMs:Int):ByteArray? { timeout=timeoutMs;return responses.removeAt(0) }
        override fun close() {}
        fun run(size:Int=300,check:()->Unit={}) {
            TftTransfer(this,{},{_,_->},check,{}, {0L}).run(ByteArray(size))
        }
        fun mustStop(size:Int=300) {
            assertTrue(runCatching { run(size) }.isFailure)
            assertFalse(10 in sent)
        }
    }
    @Test fun resumeAndReset() {
        val f=Fake()
        f.begin(8,4);f.written(7);f.written(14);f.responses.add(null);f.ack()
        f.run(128*15)
        assertEquals(10,f.packetTotal)
        assertEquals(60000,f.timeout)
        assertEquals(10,f.sent.last())
    }
    @Test fun retryAndCoalesce() {
        val f=Fake()
        f.responses.add(null);f.responses.add(null);f.begin()
        for(i in 0..1) f.ack(5,little(4).putInt(i).array())
        f.written(2);f.responses.add(null);f.written(2);f.responses.add(null);f.ack()
        f.run()
        assertEquals(3,f.sent.count{it==7})
        assertEquals(4,f.packetTotal)
    }
    @Test fun corruption() {
        val f=Fake();f.begin()
        f.responses[0]!![7]=0
        f.mustStop()
        assertEquals(1,f.sent.size)
    }
    @Test fun timeout() {
        val f=Fake();f.begin();f.responses.add(null);f.mustStop()
        assertEquals(10000,f.timeout)
        assertFalse(9 in f.sent)
    }
    @Test fun splitAndMerged() {
        val f=Fake();f.begin();f.written(2)
        val bytes=f.responses[0]!!+f.responses[1]!!
        f.responses.clear()
        f.responses.add(bytes.copyOf(1));f.responses.add(bytes.copyOfRange(1,bytes.size))
        f.responses.add(null);f.ack()
        f.run()
        assertEquals(10,f.sent.last())
    }
    @Test fun crcFailure() {
        val f=Fake();f.begin();f.written(2);f.responses.add(null);f.ack(8)
        f.mustStop();assertEquals(9,f.sent.last())
    }
    @Test fun tailError() {
        val f=Fake();f.begin();f.written(2);f.ack(4)
        f.mustStop();assertFalse(9 in f.sent)
    }
    @Test fun badResume() {
        val f=Fake();f.begin(255,3);f.mustStop()
        assertEquals(0,f.packetTotal)
    }
    @Test fun retryBudget() {
        val f=Fake();f.begin()
        repeat(6){ f.ack(5,little(4).putInt(-1).array());f.responses.add(null) }
        f.mustStop()
        assertEquals(18,f.packetTotal)
    }
    @Test fun cancelledBeforeReset() {
        val f=Fake();f.begin();f.written(2);f.responses.add(null);f.ack()
        assertTrue(runCatching { f.run { check(f.responses.isNotEmpty()) } }.isFailure)
        assertEquals(9,f.sent.last())
    }
    @Test fun legacy() {
        val f=Fake();f.ack();repeat(3){f.ack()};f.responses.add(null);f.ack()
        f.run();assertEquals(3,f.sent.count {it==8})
    }
    @Test fun gate() {
        val ok=Gate(0.5,21,1945,15,false)
        ok.validate("192.168.100.1",16868)
        for(g in listOf(ok.copy(speed=0.6),ok.copy(battery=20),ok.copy(version=1944),ok.copy(phone=14)))
            assertTrue(runCatching { g.validate("192.168.100.1",16868) }.isFailure)
        for(ip in listOf("127.0.0.1","192.168.1.255","172.32.0.1","10.0.0.0","bad"))
            assertTrue(runCatching { ok.validate(ip,16868) }.isFailure)
    }
    @Test fun preBeginGateRunsAfterSettle() {
        val f=Fake()
        var elapsed=0L
        val result=runCatching {
            TftTransfer(f,{},{_,_->},{},{elapsed+=it},{elapsed},{
                check(elapsed==200L)
                Gate(2.0,90,1945,80,false).validate("192.168.100.1",16868)
            }).run(ByteArray(128))
        }
        assertTrue(result.exceptionOrNull() is IllegalArgumentException)
        assertTrue(f.sent.isEmpty())
    }
    @Test fun productionSizes() {
        for(size in listOf(7586312,3594376)) {
            val f=Fake()
            val count=(size+127)/128
            f.begin()
            repeat((count+254)/255) { f.written(minOf(count,(it+1)*255)-1) }
            f.responses.add(null)
            f.ack()
            f.run(size)
            assertEquals(count,f.packetTotal)
            assertEquals(10,f.sent.last())
        }
    }
    @Test fun invalidThenMissingReply() {
        val f=Fake()
        repeat(3) { f.responses.add(null) }
        f.mustStop()
        assertEquals(3,f.sent.size)
        assertEquals(0,f.packetTotal)
    }
    @Test fun telemetry() {
        var v=VehicleReadings()
        val frame=NinebotBleProtocol.Frame(35,62,4,1,little(2).putShort(1945).array())
        v=v.receive(frame)
        assertEquals(1945,v.version)
        v=v.receive(frame.copy(src=1,index=38,payload=little(2).putShort(6).array()))
        assertEquals(0.6,v.speed!!,0.001)
        assertNull(v.battery)
        assertEquals(v,v.receive(frame.copy(src=1,command=33,payload=byteArrayOf(10,1,2))))
    }
    @Test fun rateRequiresMatchingSessionAndTimelyAck() {
        val owner=Any()
        Asuka.open(owner)
        Asuka.queue(1,20,7,0,byteArrayOf(1))
        val ack=java.nio.ByteBuffer.allocate(16).putInt(0x88cc0003.toInt()).putInt(1)
            .put("N3HZ".toByteArray()).put(1).put(7).put(20).put(0).array()
        Asuka.receive(owner,ack,5)
        assertTrue(Asuka.label(1,5).contains("待同步"))
        repeat(5) { assertNotNull(Asuka.frame(owner,10L+it*100)) }
        assertNull(Asuka.frame(owner,520))
        Asuka.receive(Any(),ack,530)
        Asuka.receive(owner,ack.copyOf().apply {this[13]=8},540)
        assertTrue(Asuka.label(1,550).contains("待同步"))
        Asuka.receive(owner,ack,580)
        assertTrue(Asuka.label(1,600).contains("已确认"))
        Asuka.queue(1,20,7,1000,byteArrayOf(1))
        Asuka.frame(owner,1001)
        Asuka.receive(owner,ack,3002)
        assertTrue(Asuka.label(1,3002).contains("未确认"))
        Asuka.queue(2,30,7,4000,byteArrayOf(1))
        assertNull(Asuka.frame(owner,94000))
        Asuka.close(owner)
    }
    @Test fun performanceRejectsMalformed() {
        assertFalse(Asuka.valid(ByteArray(272)))
        assertFalse(Asuka.valid(ByteArray(271)))
    }
}
