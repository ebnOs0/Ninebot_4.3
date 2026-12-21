package com.example.carwithin

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.DataInputStream
import java.net.ServerSocket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.concurrent.thread

class CustomThemeUnitTest {
    @Test fun themeRateRange() {
        val rfs=CustomThemeEngine.compileStaticWallpaperRfs(ByteArray(100))
        for (fps in listOf(1,24,30,45,60)) { rfs[17]=fps.toByte(); CustomThemeEngine.validateRfs(rfs) }
        for (fps in listOf(0,61)) { rfs[17]=fps.toByte(); assertTrue(runCatching{CustomThemeEngine.validateRfs(rfs)}.isFailure) }
    }
    @Test
    fun compileAndNbthemeRoundTrip() {
        val fakeJpg = ByteArray(1024) { (it and 0xFF).toByte() }
        val rfs = CustomThemeEngine.compileStaticWallpaperRfs(fakeJpg, themeId = 4242)
        assertTrue(rfs.size > CustomThemeEngine.ROMFS_OFFSET + 32)
        assertTrue(rfs.size <= CustomThemeEngine.MAX_PKG_BYTES)

        val hdr = ByteBuffer.wrap(rfs, 0, 64).order(ByteOrder.LITTLE_ENDIAN)
        assertEquals(CustomThemeEngine.THEME_MAGIC, hdr.int)
        assertEquals(CustomThemeEngine.THEME_VERSION.toShort(), hdr.short)
        hdr.short // flags
        assertEquals(4242, hdr.int)
        val storedCrc = hdr.int
        val payloadLen = 3 * 24 + 2 * 8
        assertEquals(CustomThemeEngine.crc32(rfs, 64, payloadLen).toInt(), storedCrc)

        val romMagic = String(rfs, CustomThemeEngine.ROMFS_OFFSET, 8, Charsets.US_ASCII)
        assertEquals("-rom1fs-", romMagic)

        val themeName = "初号机 \"EVA-01\" 测试"
        val nb = CustomThemeEngine.packNbtheme(themeName, fakeJpg, rfs)
        assertTrue(nb.size <= CustomThemeEngine.MAX_NBTHEME_BYTES)

        val (name, extractedRfs, prev) = CustomThemeEngine.extractFromNbtheme(nb)
        assertEquals(themeName, name)
        assertEquals(rfs.size, extractedRfs.size)
        assertEquals(CustomThemeEngine.crc32(rfs), CustomThemeEngine.crc32(extractedRfs))
        assertEquals(fakeJpg.size, prev?.size)
    }

    @Test
    fun multiFileRomfsChecksumsAreValid() {
        val rom = CustomThemeEngine.buildRomfs(
            mapOf(
                "bg/000.jpg" to ByteArray(32) { 1 },
                "bg/001.jpg" to ByteArray(48) { 2 },
                "a/000.png" to ByteArray(16) { 3 },
            ),
        )
        assertEquals("-rom1fs-", String(rom, 0, 8, Charsets.US_ASCII))
        // Superblock checksum over first min(512, size) bytes must sum to 0 mod 2^32
        var sbSum = 0L
        val sbLen = minOf(512, rom.size)
        var i = 0
        while (i + 4 <= sbLen) {
            val w = ((rom[i].toLong() and 0xFF) shl 24) or
                ((rom[i + 1].toLong() and 0xFF) shl 16) or
                ((rom[i + 2].toLong() and 0xFF) shl 8) or
                (rom[i + 3].toLong() and 0xFF)
            sbSum = (sbSum + w) and 0xFFFFFFFFL
            i += 4
        }
        assertEquals(0L, sbSum)
    }

    @Test
    fun hardCapsAreEnforced() {
        assertTrue(
            runCatching {
                CustomThemeEngine.compileStaticWallpaperRfs(ByteArray(CustomThemeEngine.MAX_STATIC_BG_BYTES + 1))
            }.exceptionOrNull() is IllegalArgumentException,
        )
        assertTrue(
            runCatching {
                CustomThemeEngine.extractFromNbtheme(ByteArray(CustomThemeEngine.MAX_NBTHEME_BYTES + 1))
            }.exceptionOrNull() is IllegalArgumentException,
        )
    }

    @Test
    fun tcp16870LoopbackPushAndReset() {
        val fakeJpg = ByteArray(2048) { ((it * 7) and 0xFF).toByte() }
        val rfs = CustomThemeEngine.compileStaticWallpaperRfs(fakeJpg, themeId = 7788)
        var receivedTotal = 0

        val server = ServerSocket(0)
        val port = server.localPort
        val t = thread {
            repeat(2) {
                server.accept().use { sock ->
                    val dis = DataInputStream(sock.getInputStream())
                    val out = sock.getOutputStream()
                    while (true) {
                        val hdr = ByteArray(16)
                        try { dis.readFully(hdr) } catch (_: Exception) { break }
                        val bb = ByteBuffer.wrap(hdr).order(ByteOrder.LITTLE_ENDIAN)
                        assertEquals(CustomThemeEngine.PKT_MAGIC, bb.int)
                        val cmd = bb.get()
                        bb.get()
                        val plen = bb.short.toInt() and 0xFFFF
                        val p0 = bb.int
                        val p1 = bb.int
                        val payload = ByteArray(plen)
                        if (plen > 0) dis.readFully(payload)
                        if (cmd == CustomThemeEngine.TCMD_DATA_CHUNK) {
                            assertEquals(p1, CustomThemeEngine.crc32(payload).toInt())
                            receivedTotal += plen
                        }
                        val ack = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
                            .putInt(CustomThemeEngine.PKT_MAGIC)
                            .put(CustomThemeEngine.TCMD_ACK).put(0).putShort(0)
                            .putInt(when(cmd) {
                                CustomThemeEngine.TCMD_COMMIT_PKG -> 1
                                CustomThemeEngine.TCMD_DATA_CHUNK -> receivedTotal
                                else -> 0
                            })
                            .putInt(when(cmd) {
                                CustomThemeEngine.TCMD_HELLO -> CustomThemeEngine.MAX_PKG_BYTES
                                CustomThemeEngine.TCMD_BEGIN_PKG, CustomThemeEngine.TCMD_DATA_CHUNK -> rfs.size
                                else -> p1
                            }).array()
                        out.write(ack)
                        out.flush()
                    }
                }
            }
            server.close()
        }

        val (gen, tid) = CustomThemeEngine.pushRfs("127.0.0.1", port, rfs)
        assertEquals(1, gen)
        assertEquals(7788, tid)
        assertEquals(rfs.size, receivedTotal)

        CustomThemeEngine.resetToDefault("127.0.0.1", port)
        t.join(3000)
    }

    @Test fun cyberHorizonTransfer() {
        val file=System.getenv("N3_THEME_SAMPLE")
        org.junit.Assume.assumeNotNull(file)
        val (name,rfs,preview)=CustomThemeEngine.extractFromNbtheme(java.io.File(file).readBytes())
        assertEquals("Cyber Horizon",name)
        assertEquals(95872,rfs.size)
        assertEquals(0xb8ad86feL,CustomThemeEngine.crc32(rfs))
        assertTrue(preview != null && preview.isNotEmpty())
        exercise(rfs,false)
    }
    @Test fun rejectsStaleChunkAck() {
        exercise(CustomThemeEngine.compileStaticWallpaperRfs(ByteArray(256)),true)
    }
    @Test fun rejectsInvalidLayoutAndLength() {
        val rfs=CustomThemeEngine.compileStaticWallpaperRfs(ByteArray(256))
        for(index in listOf(4,32,64,CustomThemeEngine.ROMFS_OFFSET+8)) {
            val bad=rfs.clone()
            bad[index]=(bad[index].toInt() xor 1).toByte()
            assertTrue(runCatching { CustomThemeEngine.validateRfs(bad) }.isFailure)
        }
        assertTrue(runCatching { CustomThemeEngine.readLimited(ByteArray(500).inputStream(),499) }.isFailure)
    }
    private fun exercise(rfs:ByteArray,stale:Boolean) {
        val engine=CustomThemeEngine
        val id=ByteBuffer.wrap(rfs).order(ByteOrder.LITTLE_ENDIAN).getInt(8)
        val received=java.io.ByteArrayOutputStream()
        ServerSocket(0,1,java.net.InetAddress.getByName("127.0.0.1")).use { server ->
            server.soTimeout=5000
            val job=java.util.concurrent.FutureTask<Unit> {
                server.accept().use { client ->
                    client.soTimeout=5000
                    val input=DataInputStream(client.getInputStream())
                    val out=client.getOutputStream()
                    var done=false
                    while(!done) {
                        val raw=ByteArray(16)
                        input.readFully(raw)
                        val h=ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN)
                        assertEquals(engine.PKT_MAGIC,h.int)
                        val cmd=h.get()
                        h.get()
                        val len=h.short.toInt() and 65535
                        val a=h.int
                        val b=h.int
                        val payload=ByteArray(len)
                        input.readFully(payload)
                        val ack=when(cmd) {
                            engine.TCMD_HELLO -> 0 to engine.MAX_PKG_BYTES
                            engine.TCMD_BEGIN_PKG -> {
                                assertEquals(rfs.size,a)
                                assertEquals(engine.crc32(rfs).toInt(),b)
                                0 to a
                            }
                            engine.TCMD_DATA_CHUNK -> {
                                assertEquals(received.size(),a)
                                assertEquals(engine.crc32(payload).toInt(),b)
                                received.write(payload)
                                (if(stale) a else received.size()) to rfs.size
                            }
                            engine.TCMD_COMMIT_PKG -> {
                                assertTrue(!stale)
                                assertEquals(id,b)
                                assertEquals(rfs.size,a)
                                org.junit.Assert.assertArrayEquals(rfs,received.toByteArray())
                                done=true
                                2 to id
                            }
                            else -> error("Unexpected command")
                        }
                        val reply=ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
                            .putInt(engine.PKT_MAGIC).put(engine.TCMD_ACK).put(0).putShort(0)
                            .putInt(ack.first).putInt(ack.second).array()
                        out.write(reply,0,3);out.write(reply,3,13)
                        if(stale && cmd==engine.TCMD_DATA_CHUNK) {
                            assertEquals(-1,input.read())
                            break
                        }
                    }
                }
            }
            thread(isDaemon=true){job.run()}
            val response=runCatching { engine.pushRfs("127.0.0.1",server.localPort,rfs,5000) }
            job.get(10,java.util.concurrent.TimeUnit.SECONDS)
            if(stale) assertTrue(response.exceptionOrNull() is IllegalStateException)
            else assertEquals(2 to id,response.getOrThrow())
        }
    }
}
