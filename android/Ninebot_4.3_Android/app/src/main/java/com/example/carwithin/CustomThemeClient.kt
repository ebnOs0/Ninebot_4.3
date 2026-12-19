package com.example.carwithin

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/**
 * Ninebot N3 4.3" (480x272) Custom Theme & Wallpaper Wireless Hot-Loader (TCP 16870, N3TP)
 *
 * 100% compatible with Windows Theme Studio (.nbtheme), iOS Ninebot_4.3, and Asuka OS V37+ firmware.
 * Never touches firmware flashing, OTA slots, BL, BLE, or stock /data/romfs/default.rfs.
 */
object CustomThemeEngine {
    const val TCP_PORT = 16870
    const val PKT_MAGIC = 0x5054334E // "N3TP"
    const val THEME_MAGIC = 0x4854334E // "N3TH"
    const val THEME_VERSION = 1
    const val ROMFS_OFFSET = 4096
    const val CHUNK_SIZE = 4096

    const val MAX_PKG_BYTES = 2 * 1024 * 1024      // 2.0 MiB hard cap for vehicle active.rfs
    const val MAX_NBTHEME_BYTES = 4 * 1024 * 1024  // 4.0 MiB hard cap for universal .nbtheme
    const val MAX_STATIC_BG_BYTES = 64 * 1024      // 64 KiB max static 480x272 JPEG

    const val TCMD_HELLO: Byte = 0x01
    const val TCMD_BEGIN_PKG: Byte = 0x02
    const val TCMD_DATA_CHUNK: Byte = 0x03
    const val TCMD_COMMIT_PKG: Byte = 0x04
    const val TCMD_RESET_DEF: Byte = 0x05
    const val TCMD_LIVE_LAYOUT: Byte = 0x06
    const val TCMD_ACK: Byte = 0x80.toByte()
    const val TCMD_ERR: Byte = 0x81.toByte()

    fun crc32(data: ByteArray, offset: Int = 0, len: Int = data.size): Long {
        val c = CRC32()
        c.update(data, offset, len)
        return c.value and 0xFFFFFFFFL
    }

    private fun align16(n: Int): Int = (n + 15) and 15.inv()

    private fun romfsChecksum(data: ByteArray, len: Int): Long {
        var total = 0L
        var i = 0
        while (i + 4 <= len) {
            val w = ((data[i].toLong() and 0xFF) shl 24) or
                ((data[i + 1].toLong() and 0xFF) shl 16) or
                ((data[i + 2].toLong() and 0xFF) shl 8) or
                (data[i + 3].toLong() and 0xFF)
            total = (total + w) and 0xFFFFFFFFL
            i += 4
        }
        return (-total) and 0xFFFFFFFFL
    }

    /** Build a stock-compatible Linux `-rom1fs-` image (identical to theme_compiler.py). */
    fun buildRomfs(files: Map<String, ByteArray>, volumeName: String = "utheme"): ByteArray {
        val tree = mutableMapOf<String, Any>()
        for ((rawPath, content) in files.toSortedMap()) {
            val parts = rawPath.trim('/').split('/').filter { it.isNotEmpty() }
            var cur = tree
            for (p in parts.dropLast(1)) {
                @Suppress("UNCHECKED_CAST")
                cur = cur.getOrPut(p) { mutableMapOf<String, Any>() } as MutableMap<String, Any>
            }
            cur[parts.last()] = content
        }

        val out = ByteArrayOutputStream()
        fun writeBe32(v: Long) {
            out.write(((v shr 24) and 0xFF).toInt())
            out.write(((v shr 16) and 0xFF).toInt())
            out.write(((v shr 8) and 0xFF).toInt())
            out.write((v and 0xFF).toInt())
        }
        fun writePaddedName(name: String) {
            val raw = name.toByteArray(Charsets.UTF_8) + byteArrayOf(0)
            out.write(raw)
            val pad = align16(raw.size) - raw.size
            if (pad > 0) out.write(ByteArray(pad))
        }

        // Superblock placeholder
        out.write("-rom1fs-".toByteArray(Charsets.US_ASCII))
        writeBe32(0) // full size patched later
        writeBe32(0) // checksum patched later
        writePaddedName(volumeName)

        // Emit entries using mutable ByteArray patches
        val buf = mutableListOf<Byte>()
        fun appendBytes(b: ByteArray) { for (x in b) buf.add(x) }
        fun putBe32At(pos: Int, v: Long) {
            buf[pos] = ((v shr 24) and 0xFF).toByte()
            buf[pos + 1] = ((v shr 16) and 0xFF).toByte()
            buf[pos + 2] = ((v shr 8) and 0xFF).toByte()
            buf[pos + 3] = (v and 0xFF).toByte()
        }
        fun appendBe32(v: Long) {
            buf.add(((v shr 24) and 0xFF).toByte())
            buf.add(((v shr 16) and 0xFF).toByte())
            buf.add(((v shr 8) and 0xFF).toByte())
            buf.add((v and 0xFF).toByte())
        }
        fun appendName(name: String) {
            val raw = name.toByteArray(Charsets.UTF_8) + byteArrayOf(0)
            appendBytes(raw)
            val pad = align16(raw.size) - raw.size
            repeat(pad) { buf.add(0) }
        }
        fun patchHeaderCsum(start: Int, end: Int) {
            putBe32At(start + 12, 0L)
            val slice = ByteArray(end - start) { buf[start + it] }
            putBe32At(start + 12, romfsChecksum(slice, slice.size))
        }

        appendBytes(out.toByteArray())

        fun emitDir(node: Map<String, Any>): Int {
            val firstOff = buf.size
            val entries = node.entries.sortedBy { it.key }
            var prevOff = -1
            var prevHdrEnd = -1
            for ((name, value) in entries) {
                val entryOff = buf.size
                if (prevOff >= 0) {
                    val prevWord = ((buf[prevOff].toLong() and 0xFF) shl 24) or
                        ((buf[prevOff + 1].toLong() and 0xFF) shl 16) or
                        ((buf[prevOff + 2].toLong() and 0xFF) shl 8) or
                        (buf[prevOff + 3].toLong() and 0xFF)
                    putBe32At(prevOff, (entryOff.toLong() and 0xFFFFFFF0L) or (prevWord and 0xFL))
                    patchHeaderCsum(prevOff, prevHdrEnd)
                }
                val hdrEnd: Int
                if (value is ByteArray) {
                    appendBe32(2L) // regular file
                    appendBe32(0L)
                    appendBe32(value.size.toLong())
                    appendBe32(0L)
                    appendName(name)
                    hdrEnd = buf.size
                    patchHeaderCsum(entryOff, hdrEnd)
                    appendBytes(value)
                    val pad = align16(value.size) - value.size
                    repeat(pad) { buf.add(0) }
                } else {
                    @Suppress("UNCHECKED_CAST")
                    val sub = value as Map<String, Any>
                    appendBe32(1L) // directory
                    appendBe32(0L) // spec patched with child offset
                    appendBe32(0L)
                    appendBe32(0L)
                    appendName(name)
                    hdrEnd = buf.size
                    val childOff = if (sub.isNotEmpty()) emitDir(sub) else 0
                    putBe32At(entryOff + 4, childOff.toLong())
                    patchHeaderCsum(entryOff, hdrEnd)
                }
                prevOff = entryOff
                prevHdrEnd = hdrEnd
            }
            return firstOff
        }

        emitDir(tree)
        val totalSize = buf.size
        putBe32At(8, totalSize.toLong())
        val sbLen = minOf(512, totalSize)
        val sbSlice = ByteArray(sbLen) { buf[it] }
        putBe32At(12, romfsChecksum(sbSlice, sbLen))
        return buf.toByteArray()
    }

    /** Build a 64-byte ThemeHeader + clean static-wallpaper HUD widgets (SOC + Power bars + Radar glow). */
    fun buildStaticWallpaperThemeBin(themeId: Int = 2001, keepSafetyBar: Boolean = true): ByteArray {
        val widgets = ByteBuffer.allocate(3 * 24).order(ByteOrder.LITTLE_ENDIAN)
        // Widget 0: Translucent bottom card (BOX)
        widgets.put(4).put(0).put(1).put(175.toByte())
            .putShort(18).putShort(234).putShort(444).putShort(((8 shl 8) or 24).toShort())
            .putShort(0).put(1).put(5).putShort(0).putShort(100).putInt(0)
        // Widget 1: SOC bar (BAR)
        widgets.put(2).put(3).put(1).put(245.toByte())
            .putShort(30).putShort(242).putShort(180).putShort(8)
            .putShort(0).put(1).put(3).putShort(0).putShort(100).putInt(0)
        // Widget 2: Power bar (BAR)
        widgets.put(2).put(5).put(1).put(245.toByte())
            .putShort(270).putShort(242).putShort(180).putShort(8)
            .putShort(0).put(1).put(0).putShort(0).putShort(4000).putInt(0)

        val rules = ByteBuffer.allocate(2 * 8).order(ByteOrder.LITTLE_ENDIAN)
        // Rule 0: SOC <= 20 -> red (#1)
        rules.put(1).put(3).put(4).put(5).putShort(20).putShort(1)
        // Rule 1: Regen == 1 -> green (#3)
        rules.put(2).put(6).put(1).put(5).putShort(1).putShort(3)

        val payload = widgets.array() + rules.array()
        val payloadCrc = crc32(payload).toInt()

        val hdr = ByteBuffer.allocate(64).order(ByteOrder.LITTLE_ENDIAN)
        val flags = (if (keepSafetyBar) 1 else 0) or 2
        hdr.putInt(THEME_MAGIC)
            .putShort(THEME_VERSION.toShort())
            .putShort(flags.toShort())
            .putInt(themeId)
            .putInt(payloadCrc)
            .put(1) // TBG_STATIC_FULL
            .put(12) // bg_fps
            .putShort(1) // bg_frame_count
            .putShort(0).putShort(0).putShort(480).putShort(272)
            .putInt(0x0B0F1A) // bg_color
            .put(3) // widget_count
            .put(2) // rule_count
            .put(7) // palette_count
            .put(0) // reserved
            .putInt(0x00E5FF).putInt(0xFF3D5A).putInt(0xFFB300)
            .putInt(0x00E676).putInt(0xFFFFFF).putInt(0x141B29).putInt(0x7C4DFF)

        return hdr.array() + payload
    }

    /** Compile a 480x272 static JPEG into a ready-to-push active.rfs (<= 2.0 MiB). */
    fun compileStaticWallpaperRfs(jpeg480x272: ByteArray, themeId: Int = 2001): ByteArray {
        require(jpeg480x272.size <= MAX_STATIC_BG_BYTES) {
            "静态壁纸 ${jpeg480x272.size / 1024} KiB 超过 64 KiB 单帧上限"
        }
        val themeBin = buildStaticWallpaperThemeBin(themeId)
        val padded = ByteArray(ROMFS_OFFSET)
        System.arraycopy(themeBin, 0, padded, 0, themeBin.size)
        val romfs = buildRomfs(mapOf("bg/000.jpg" to jpeg480x272))
        val out = padded + romfs
        require(out.size <= MAX_PKG_BYTES) { "active.rfs 超过 2.0 MiB 车机硬上限" }
        return out
    }

    private fun jsonEscape(s: String): String = s.replace("\\", "\\\\").replace("\"", "\\\"")

    /** Pack universal cross-platform .nbtheme ZIP (compatible with Windows Studio & iOS). */
    fun packNbtheme(name: String, jpeg480x272: ByteArray, rfs: ByteArray): ByteArray {
        require(rfs.size <= MAX_PKG_BYTES) { "active.rfs 超过 2.0 MiB 硬上限" }
        val baos = ByteArrayOutputStream()
        val manifestStr = """{
  "schema_version": 1,
  "name": "${jsonEscape(name)}",
  "author": "Ninebot_4.3_Android",
  "target_screen": "480x272",
  "rfs_size_bytes": ${rfs.size},
  "rfs_crc32": "${String.format("0x%08X", crc32(rfs))}"
}"""
        val themeJsonStr = """{
  "theme_id": 2001,
  "keep_stock_safety_bar": true,
  "shift_pause_anim": true,
  "background": { "mode": "static_full", "fps": 12, "frame_count": 1, "color": "#0B0F1A" },
  "palette": ["#00E5FF", "#FF3D5A", "#FFB300", "#00E676", "#FFFFFF", "#141B29", "#7C4DFF"]
}"""

        ZipOutputStream(baos).use { zos ->
            fun put(entry: String, bytes: ByteArray) {
                zos.putNextEntry(ZipEntry(entry))
                zos.write(bytes)
                zos.closeEntry()
            }
            put("manifest.json", manifestStr.toByteArray(Charsets.UTF_8))
            put("theme.json", themeJsonStr.toByteArray(Charsets.UTF_8))
            put("preview.jpg", jpeg480x272)
            put("bg/000.jpg", jpeg480x272)
            put("compiled/active.rfs", rfs)
        }
        val out = baos.toByteArray()
        require(out.size <= MAX_NBTHEME_BYTES) { ".nbtheme 超过 4.0 MiB 跨端硬上限" }
        return out
    }

    /** Zero-regex deterministic JSON string field extractor (safe on JVM unit tests & Android). */
    internal fun extractJsonStringField(json: String, key: String): String? {
        val token = "\"$key\""
        var idx = json.indexOf(token)
        while (idx >= 0) {
            var p = idx + token.length
            while (p < json.length && json[p].isWhitespace()) p++
            if (p < json.length && json[p] == ':') {
                p++
                while (p < json.length && json[p].isWhitespace()) p++
                if (p < json.length && json[p] == '"') {
                    p++
                    val sb = StringBuilder()
                    while (p < json.length) {
                        val ch = json[p++]
                        if (ch == '\\' && p < json.length) {
                            when (val esc = json[p++]) {
                                '"' -> sb.append('"')
                                '\\' -> sb.append('\\')
                                '/' -> sb.append('/')
                                'n' -> sb.append('\n')
                                'r' -> sb.append('\r')
                                't' -> sb.append('\t')
                                'u' -> {
                                    if (p + 4 <= json.length) {
                                        val code = json.substring(p, p + 4).toIntOrNull(16)
                                        if (code != null) { sb.append(code.toChar()); p += 4 }
                                    }
                                }
                                else -> sb.append(esc)
                            }
                        } else if (ch == '"') {
                            return sb.toString()
                        } else {
                            sb.append(ch)
                        }
                    }
                }
            }
            idx = json.indexOf(token, idx + token.length)
        }
        return null
    }

    /** Extract (themeName, active.rfs, optional previewJpg) from any Windows/iOS/Android .nbtheme. */
    internal fun readLimited(input: java.io.InputStream, limit: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            require(n > 0 && out.size() + n <= limit) { "文件或解压内容超过主题容量限制" }
            out.write(buffer, 0, n)
        }
        return out.toByteArray()
    }

    internal fun validateRfs(data: ByteArray) {
        require(data.size in (ROMFS_OFFSET+32)..MAX_PKG_BYTES) { "主题资源大小异常" }
        val h = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
        require(h.getInt(0)==THEME_MAGIC && h.getShort(4).toInt()==THEME_VERSION) { "主题版本不兼容" }
        val widgets=data[32].toInt() and 255
        val rules=data[33].toInt() and 255
        require(widgets<=48 && rules<=96 && data[16].toInt() in 0..3 && data[17].toInt() in 1..24) { "主题布局超出仪表限制" }
        require(crc32(data,64,widgets*24+rules*8).toInt()==h.getInt(12)) { "主题布局校验失败" }
        require(String(data,ROMFS_OFFSET,8,Charsets.US_ASCII)=="-rom1fs-" &&
            h.order(ByteOrder.BIG_ENDIAN).getInt(ROMFS_OFFSET+8)==data.size-ROMFS_OFFSET) { "主题资源目录损坏" }
    }

    fun extractFromNbtheme(nbBytes: ByteArray): Triple<String, ByteArray, ByteArray?> {
        require(nbBytes.size <= MAX_NBTHEME_BYTES) { ".nbtheme 超过 4.0 MiB 跨端硬上限" }
        var name = "Custom Theme"
        var rfs: ByteArray? = null
        var preview: ByteArray? = null

        var remaining = 12 * 1024 * 1024
        var declared: Long? = null
        val seen = mutableSetOf<String>()
        ZipInputStream(ByteArrayInputStream(nbBytes)).use { zis ->
            while (true) {
                val entry = zis.nextEntry ?: break
                require(seen.size < 1024 && seen.add(entry.name)) { "主题文件重复或条目过多" }
                val limit = when (entry.name) {
                    "manifest.json" -> 64*1024
                    "compiled/active.rfs" -> MAX_PKG_BYTES
                    else -> MAX_NBTHEME_BYTES
                }
                val data = readLimited(zis, minOf(limit,remaining))
                remaining -= data.size
                require(entry.crc == crc32(data)) { "ZIP 条目校验失败" }
                when (entry.name) {
                    "manifest.json" -> {
                        val text = String(data, Charsets.UTF_8)
                        declared = extractJsonStringField(text, "rfs_crc32")?.let {
                            it.lowercase().removePrefix("0x").toLongOrNull(16) ?: error("清单校验值无效")
                        }
                        extractJsonStringField(text, "name")?.takeIf { it.isNotBlank() }?.let { name = it }
                    }
                    "compiled/active.rfs" -> rfs = data
                    "preview.jpg", "bg/000.jpg" -> if (preview == null) preview = data
                }
            }
        }
        val finalRfs = rfs ?: error("该 .nbtheme 不包含 compiled/active.rfs，请先用 Windows 主题工坊重新导出")
        validateRfs(finalRfs)
        require(declared == null || declared == crc32(finalRfs)) { "主题资源与清单不一致" }
        return Triple(name, finalRfs, preview)
    }

    /** Center-crop and compress any Android Uri photo to 480x272 JPEG <= 64 KiB. */
    fun prepareStaticWallpaperJpeg(context: Context, uri: Uri): ByteArray {
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds=true; inSampleSize=1 }
        context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it,null,opts) }
        require(opts.outWidth>0 && opts.outHeight>0) { "无法识别图片" }
        while(maxOf(opts.outWidth,opts.outHeight)/opts.inSampleSize>2048) opts.inSampleSize*=2
        opts.inJustDecodeBounds=false
        val raw = context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it,null,opts) }
            ?: error("无法读取所选图片")
        val targetW = 480
        val targetH = 272
        val w=minOf(raw.width,(raw.height*targetW/targetH).coerceAtLeast(1))
        val h=minOf(raw.height,(raw.width*targetH/targetW).coerceAtLeast(1))
        val center=Bitmap.createBitmap(raw,(raw.width-w)/2,(raw.height-h)/2,w,h)
        val cropped=Bitmap.createScaledBitmap(center,targetW,targetH,true)
        var quality = 84
        var outBytes: ByteArray
        while (true) {
            val baos = ByteArrayOutputStream()
            cropped.compress(Bitmap.CompressFormat.JPEG, quality, baos)
            outBytes = baos.toByteArray()
            if (outBytes.size <= MAX_STATIC_BG_BYTES || quality <= 15) break
            quality -= 5
        }
        if (center !== raw && center !== cropped) center.recycle()
        if (cropped !== raw) cropped.recycle()
        raw.recycle()
        require(outBytes.size <= MAX_STATIC_BG_BYTES) { "图片压缩后仍超过 64 KiB 上限，请换一张纹理更简洁的图片" }
        return outBytes
    }

    private fun packPacket(cmd: Byte, payload: ByteArray = ByteArray(0), p0: Int = 0, p1: Int = 0): ByteArray {
        val bb = ByteBuffer.allocate(16 + payload.size).order(ByteOrder.LITTLE_ENDIAN)
        bb.putInt(PKT_MAGIC).put(cmd).put(0).putShort(payload.size.toShort()).putInt(p0).putInt(p1)
        if (payload.isNotEmpty()) bb.put(payload)
        return bb.array()
    }

    private fun sendAndExpectAck(
        sock: Socket,
        cmd: Byte,
        payload: ByteArray = ByteArray(0),
        p0: Int = 0,
        p1: Int = 0,
    ): Pair<Int, Int> {
        val out = sock.getOutputStream()
        out.write(packPacket(cmd, payload, p0, p1))
        out.flush()

        val dis = DataInputStream(sock.getInputStream())
        val hdr = ByteArray(16)
        dis.readFully(hdr)
        val bb = ByteBuffer.wrap(hdr).order(ByteOrder.LITTLE_ENDIAN)
        val magic = bb.int
        require(magic == PKT_MAGIC) { "车机响应魔数异常: 0x${magic.toString(16)}" }
        val rcmd = bb.get()
        bb.get() // flags
        val rlen = bb.short.toInt() and 0xFFFF
        val rp0 = bb.int
        val rp1 = bb.int
        require(rlen == 0) { "应答长度异常" }
        if (rcmd == TCMD_ERR) error("车机拒绝请求 (code=$rp0, detail=0x${rp1.toString(16)})")
        require(rcmd == TCMD_ACK) { "车机返回未知命令: $rcmd" }
        return rp0 to rp1
    }

    /** Stream active.rfs over TCP 16870 for instant hot-reload & permanent flash persistence. */
    internal fun pushRfs(
        host: String,
        port: Int = TCP_PORT,
        rfsBytes: ByteArray,
        timeoutMs: Int = 10_000,
        wifi: OtaWifi? = null,
        onProgress: (sent: Int, total: Int) -> Unit = { _, _ -> },
    ): Pair<Int, Int> {
        require(rfsBytes.size in (ROMFS_OFFSET + 32)..MAX_PKG_BYTES) {
            "active.rfs 体积超出限制 (${rfsBytes.size} B / 最大 2.0 MiB)"
        }
        validateRfs(rfsBytes)
        val fullCrc = crc32(rfsBytes).toInt()
        val themeId = ByteBuffer.wrap(rfsBytes, 8, 4).order(ByteOrder.LITTLE_ENDIAN).int

        Socket().use { s ->
            wifi?.bind(s)
            s.connect(InetSocketAddress(host, port), timeoutMs)
            wifi?.checkRoute()
            s.soTimeout = timeoutMs
            check(sendAndExpectAck(s, TCMD_HELLO).second >= rfsBytes.size) { "仪表容量不足" }
            check(sendAndExpectAck(s, TCMD_BEGIN_PKG, p0 = rfsBytes.size, p1 = fullCrc) == (0 to rfsBytes.size)) { "仪表未确认主题大小" }
            var off = 0
            while (off < rfsBytes.size) {
                val len = minOf(CHUNK_SIZE, rfsBytes.size - off)
                val chunk = rfsBytes.copyOfRange(off, off + len)
                wifi?.checkRoute()
                val ack=sendAndExpectAck(s, TCMD_DATA_CHUNK, payload = chunk, p0 = off, p1 = crc32(chunk).toInt())
                check(ack.first == off + len && ack.second == rfsBytes.size) { "分片应答错位，已停止推送" }
                off += len
                onProgress(off, rfsBytes.size)
            }
            wifi?.checkRoute()
            return sendAndExpectAck(s, TCMD_COMMIT_PKG, p0 = rfsBytes.size, p1 = themeId).also {
                check(it.second == themeId) { "仪表返回的主题编号不符" }
            }
        }
    }

    /** Immediately remove /data/themes/active.rfs and restore built-in Asuka OS theme. */
    internal fun resetToDefault(host: String, port: Int = TCP_PORT, timeoutMs: Int = 5_000, wifi: OtaWifi? = null): Pair<Int, Int> {
        Socket().use { s ->
            wifi?.bind(s)
            s.connect(InetSocketAddress(host, port), timeoutMs)
            wifi?.checkRoute()
            s.soTimeout = timeoutMs
            return sendAndExpectAck(s, TCMD_RESET_DEF)
        }
    }
}

@Composable
internal fun CustomThemeScreen(service: ProjectionService) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var host by remember { mutableStateOf(service.instrumentRoute?.remote()?.hostAddress ?: "192.168.100.1") }
    var themeName by remember { mutableStateOf("未加载主题") }
    var activeRfs by remember { mutableStateOf<ByteArray?>(null) }
    var previewBmp by remember { mutableStateOf<Bitmap?>(null) }
    var importedArchive by remember { mutableStateOf<ByteArray?>(null) }
    var lastJpeg by remember { mutableStateOf<ByteArray?>(null) }
    var busy by remember { mutableStateOf(false) }
    var progress by remember { mutableFloatStateOf(0f) }
    var status by remember { mutableStateOf("V38 · 选择 .nbtheme 或相册图片。请停车、停止投屏并连接仪表 Wi-Fi，主题资源上限 2 MiB。") }

    DisposableEffect(service) {
        onDispose { service.ota.stopThemeTransfer() }
    }
    var confirmReset by remember { mutableStateOf(false) }
    val nbPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri == null || busy) return@rememberLauncherForActivityResult
        busy = true
        scope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    val bytes = context.contentResolver.openInputStream(uri)?.use { CustomThemeEngine.readLimited(it, CustomThemeEngine.MAX_NBTHEME_BYTES) }
                        ?: error("无法读取 .nbtheme 文件")
                    bytes to CustomThemeEngine.extractFromNbtheme(bytes)
                }
            }.onSuccess { (archive, result) ->
                val (name, rfs, prev) = result
                importedArchive = archive
                themeName = name
                activeRfs = rfs
                lastJpeg = null
                previewBmp = prev?.let {
                    val opts=BitmapFactory.Options().apply { inJustDecodeBounds=true }
                    BitmapFactory.decodeByteArray(it,0,it.size,opts)
                    if(opts.outWidth in 1..1920 && opts.outHeight in 1..1080)
                        BitmapFactory.decodeByteArray(it,0,it.size) else null
                }
                status = "已导入 $name（${rfs.size / 1024} KiB / 2048 KiB）"
            }.onFailure { status = "导入失败：${it.message}" }
            busy=false
        }
    }

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri == null || busy) return@rememberLauncherForActivityResult
        busy = true
        scope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    val jpg = CustomThemeEngine.prepareStaticWallpaperJpeg(context, uri)
                    val rfs = CustomThemeEngine.compileStaticWallpaperRfs(jpg)
                    jpg to rfs
                }
            }.onSuccess { (jpg, rfs) ->
                themeName = "手机相册自定义壁纸"
                importedArchive = null
                lastJpeg = jpg
                activeRfs = rfs
                previewBmp = BitmapFactory.decodeByteArray(jpg, 0, jpg.size)
                status = "已生成 480×272 壁纸主题（${rfs.size / 1024} KiB / 2048 KiB）"
            }.onFailure { status = "图片处理失败：${it.message}" }
            busy=false
        }
    }

    val exportLauncher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri ->
        val jpg = lastJpeg
        val rfs = activeRfs ?: return@rememberLauncherForActivityResult
        if (uri == null || busy) return@rememberLauncherForActivityResult
        busy = true
        scope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    val nb = importedArchive ?: CustomThemeEngine.packNbtheme(themeName, checkNotNull(jpg), rfs)
                    context.contentResolver.openOutputStream(uri)?.use { it.write(nb) } ?: error("无法写入文件")
                }
            }.onSuccess { status = "已导出三端通用 .nbtheme，可在 Windows / iOS 打开" }
                .onFailure { status = "导出失败：${it.message}" }
            busy=false
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceVariant) {
            Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(themeName, fontWeight = FontWeight.Bold)
                Box(
                    Modifier.fillMaxWidth().aspectRatio(480f / 272f)
                        .clip(RoundedCornerShape(10.dp)).background(Color(0xFF0A0E17)),
                    contentAlignment = Alignment.Center,
                ) {
                    val bmp = previewBmp
                    if (bmp != null) {
                        Image(bmp.asImageBitmap(), contentDescription = "壁纸预览", modifier = Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                    } else {
                        Text("480 × 272 预览区", color = Color.Gray)
                    }
                }
                Text(status, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (busy) LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth())
                if (service.ota.themeBusy && progress < 1f) {
                    TextButton({ service.ota.stopThemeTransfer() }) { Text("停止主题传输") }
                }
            }
        }

        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
            OutlinedButton({ nbPicker.launch(arrayOf("*/*")) }, Modifier.weight(1f), enabled = !busy) {
                Text("导入 .nbtheme")
            }
            OutlinedButton({ photoPicker.launch("image/*") }, Modifier.weight(1f), enabled = !busy) {
                Text("相册选图制作")
            }
        }

        if ((importedArchive != null || lastJpeg != null) && activeRfs != null) {
            OutlinedButton({ exportLauncher.launch("custom_theme.nbtheme") }, Modifier.fillMaxWidth(), enabled = !busy) {
                Text("导出通用 .nbtheme（互通 Windows / iOS）")
            }
        }

        Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceVariant) {
            Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("车机 Wi-Fi 无线热加载（TCP 16870）", fontWeight = FontWeight.SemiBold)
                OutlinedTextField(host, { host = it }, enabled = !busy, label = { Text("仪表 IP") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (ip in listOf("192.168.100.1", "192.168.169.1")) {
                        TextButton({ host = ip }, enabled = !busy) { Text(ip) }
                    }
                }
                Button(
                    onClick = {
                        val rfs = activeRfs ?: return@Button
                        busy = true; progress = 0f; status = "正在热推送到 $host:16870 ..."
                        scope.launch {
                            runCatching {
                                val target=host.trim()
                                service.ota.themeTransfer(target) { wifi ->
                                    CustomThemeEngine.pushRfs(target, CustomThemeEngine.TCP_PORT, rfs, wifi=wifi) { sent, tot ->
                                        progress = sent.toFloat() / tot.coerceAtLeast(1)
                                    }
                                }
                            }.onSuccess { (gen, _) ->
                                status = "仪表已确认加载主题（第 $gen 次），请核对主页。"
                            }.onFailure { status = "推送失败：${it.message}" }
                            busy = false
                        }
                    },
                    enabled = !busy && activeRfs != null,
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("推送并应用主题") }

                OutlinedButton(onClick = { confirmReset = true }, enabled = !busy,
                    modifier = Modifier.fillMaxWidth()) { Text("恢复车机内置主题") }
                if (confirmReset) AlertDialog(
                    onDismissRequest = { confirmReset = false },
                    title = { Text("恢复内置主题？") },
                    text = { Text("这会移除仪表上保存的自定义主题，手机里的文件会保留。") },
                    dismissButton = { TextButton({ confirmReset = false }) { Text("取消") } },
                    confirmButton = { TextButton(onClick = {
                        confirmReset = false
                        busy = true; progress = 0f; status = "正在恢复车机默认主题..."
                        scope.launch {
                            runCatching {
                                val target=host.trim()
                                service.ota.themeTransfer(target) { wifi -> CustomThemeEngine.resetToDefault(target,wifi=wifi) }
                            }.onSuccess { status = "已恢复内置默认 Asuka 主题" }
                                .onFailure { status = "恢复失败：${it.message}" }
                            busy = false
                        }
                    }) { Text("确认恢复") } }
                )
            }
        }
    }
}
