package com.example.carwithin
import org.junit.Assert.*
import org.junit.Test

class V17ProjectionTest {
    @Test fun nativeAspect() {
        assertEquals(564 to 320, instrumentCanvas(StreamProfile.jpeg43(),OutputDisplayArea()))
        assertEquals(848 to 480, instrumentCanvas(StreamProfile.jpeg43(),OutputDisplayArea(top=208)))
        assertEquals(Triple(848,480,30),compatibleCanvas(564 to 320,60,true))
        assertEquals(Triple(564,320,45),compatibleCanvas(564 to 320,45,false))
    }
    private val ack = NinebotBleProtocol.Frame(1,62,4,177,byteArrayOf(0, 30))
    @Test fun voltageSession() {
        val v = PackVoltage()
        v.receive(ack,1)
        assertNull(v.take(2))
        assertTrue(v.request(10))
        for (bad in listOf(ack.copy(src=35),ack.copy(dst=1),ack.copy(command=1),ack.copy(index=178),
            ack.copy(payload=byteArrayOf(1)),ack.copy(payload=byteArrayOf(0,0)))) {
            v.receive(bad,12)
            assertNull(v.take(13))
        }
        v.receive(ack,14)
        assertArrayEquals(byteArrayOf(78,51,86,49,30,0),v.take(15))
        assertNull(v.take(16))
        v.receive(ack,17)
        assertNull(v.take(2018))
        v.clear()
        v.receive(ack,2019)
        assertNull(v.take(2020))
    }
    @Test fun missingAckBackoff() {
        val v = PackVoltage()
        assertTrue(v.request(0))
        assertFalse(v.request(1499))
        assertTrue(v.request(1500))
        assertTrue(v.request(3000))
        assertEquals(1 to 178,v.query(4500))
        assertFalse(v.request(6000))
        assertTrue(v.request(19500))
    }
    @Test fun singleChangingBayOnly() {
        val v = PackVoltage()
        for(i in 0..3) v.query(i*1500L)
        v.receive(ack.copy(index=178,payload=byteArrayOf(0,4)),4510)
        for(i in 4..6) {
            val now=i*1500L
            assertEquals(5 to 26,v.query(now))
            v.receive(ack.copy(src=5,index=26,payload=byteArrayOf(if(i==6) 35 else 32,28)),now+10)
            if(i<6) assertNull(v.take(now+20))
            else assertNotNull(v.take(now+20))
        }
        v.clear()
        assertEquals(1 to 177,v.query(13000))
    }
}
