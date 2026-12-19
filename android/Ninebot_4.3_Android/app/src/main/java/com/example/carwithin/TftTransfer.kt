package com.example.carwithin

import java.io.*
import java.nio.ByteBuffer
import java.nio.ByteOrder.LITTLE_ENDIAN
import java.security.MessageDigest

internal fun digest(data: ByteArray, algorithm: String) = MessageDigest.getInstance(algorithm).digest(data)
internal fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
internal fun Byte.u() = toInt() and 255
internal fun little(n: Int) = ByteBuffer.allocate(n).order(LITTLE_ENDIAN)
internal fun ByteArray.le() = ByteBuffer.wrap(this).order(LITTLE_ENDIAN)
internal data class Gate(val speed: Double?, val battery: Int?, val version: Int?, val phone: Int?, val charging: Boolean) {
    fun validate(host: String, port: Int) {
        endpoint(host, port)
        require(speed == null || speed <= 0.5) { "车辆移动中，请停稳驻车" }
        require(battery == null || battery > 20) { "车辆电量过低，请充电至 30% 以上" }
        require(version == null || version == 1945) { "仪表版本不匹配，禁止跨版本刷写" }
        require(charging || phone == null || phone >= 15) { "手机电量低于 15%，请充电" }
    }
    companion object {
        fun endpoint(host: String, port: Int) {
            val parts = host.split('.')
            require(parts.size == 4 && parts.all { it.toIntOrNull() in 0..255 && it.toInt().toString() == it }) { "请输入有效的 IPv4 地址" }
            val (a,b,_,d) = parts.map(String::toInt)
            require(d in 1..254 && (a == 10 || a == 172 && b in 16..31 || a == 192 && b == 168 || a == 169 && b == 254)) { "仅支持局域网仪表地址" }
            require(port in 1024..65535) { "OTA 端口无效" }
        }
    }
}

internal interface TftLink : Closeable {
    fun send(bytes: ByteArray)
    fun read(timeoutMs: Int): ByteArray?
}

internal class TftTransfer(
    private val link: TftLink,
    private val stage: (String)->Unit,
    private val progress: (Int, Int)->Unit,
    private val checkActive: ()->Unit,
    private val sleep: (Long)->Unit = { Thread.sleep(it) },
    private val now: ()->Long = { System.nanoTime()/1000000 },
    private val validateBeforeBegin: ()->Unit = {},
    private val beforeReset: ()->Unit = {},
    private val resume: (Int)->Unit = {}
) {
    companion object {
        fun encode(cmd: Int, index: Int, data: ByteArray = byteArrayOf(), reply: Boolean = false): ByteArray {
            require(data.size <= 128)
            val b = little(data.size+9)
            b.put(90).put(165.toByte()).put(data.size.toByte())
            b.put(if(reply) 35 else 62).put(if(reply) 62 else 35)
            b.put(cmd.toByte()).put(index.toByte()).put(data)
            b.putShort((2 until b.position()).sumOf { b.get(it).u() }.inv().toShort())
            return b.array()
        }
    }

    private data class Ack(val status: Int, val body: ByteArray)
    private var pending = byteArrayOf()
    private fun next(deadline: Long, maxWait: Int = 60000, strict: Boolean = false): Ack? {
        while(now() < deadline) {
            checkActive()
            var i = 0
            while(i+2 < pending.size) {
                val n = pending[i+2].u()
                if(pending[i].u()!=90 || pending[i+1].u()!=165 || n>128) {
                    check(!strict) { "校验尾部数据异常，未发送重启" }
                    i++
                    continue
                }
                if(i+n+9 > pending.size) break
                val frame = pending.copyOfRange(i,i+n+9)
                i += n+9
                check(frame.le().getShort(n+7) == (2 until n+7).sumOf { frame[it].u() }.inv().toShort()) { "应答校验和不符，传输中止" }
                if(frame[3].u()==35 && frame[4].u()==62 && frame[5].u()==11) {
                    pending = pending.copyOfRange(i,pending.size)
                    return Ack(frame[6].u(),frame.copyOfRange(7,7+n))
                }
                check(!strict) { "校验尾部来源或指令不符，未发送重启" }
            }
            if(i>0) pending = pending.copyOfRange(i,pending.size)
            val left = deadline-now()
            if(left<=0) break
            val part = link.read(minOf(left.toInt(),maxWait)) ?: return null
            check(part.isNotEmpty()) { "仪表断开连接" }
            pending += part
        }
        return null
    }
    private fun Ack.accept(name: String) {
        check(status == 0) { "$name 被拒绝，仪表状态码 $status" }
    }
    fun run(data: ByteArray) {
        require(data.isNotEmpty() && data.size<=28*1024*1024)
        val count = (data.size+127)/128
        val begin = encode(7,0,little(20).putInt(data.size).put(digest(data,"MD5")).array())
        val crc = data.sumOf { it.u() }.inv()
        sleep(200)
        checkActive()
        var start: Ack? = null
        for(attempt in 1..3) {
            checkActive()
            stage("开始升级 · 第 $attempt 次握手")
            validateBeforeBegin()
            checkActive()
            link.send(begin)
            start = next(now()+6000)
            if(start!=null) break
            check(pending.isEmpty()) { "BEGIN 应答不完整，禁止跨次拼接" }
            if(attempt<3) sleep(300)
        }
        val ack = checkNotNull(start) { "BEGIN 超时" }
        ack.accept("BEGIN")
        // N3 v3 negotiates version, window and signed resume index together.
        // Only the empty legacy ACK can select the single-packet fallback.
        val extended = ack.body.size==7
        check(extended || ack.body.isEmpty()) { "BEGIN 应答长度异常" }
        val version = if(extended) ack.body[0].u() else 1
        check(!extended || version==3) { "未知升级协议版本" }
        val window = if(extended) ack.body.le().getShort(1).toInt() else 1
        check(window in 1..255) { "仪表窗口协商无效" }
        val last = if(extended) ack.body.le().getInt(3) else -1
        require(last in -1 until count) { "仪表断点位置非法" }
        var pos = last+1
        resume(pos)
        stage("开始传输 · 版本 $version · 窗口 $window · 断点 $pos/$count")
        var retries = 0
        // Four frames per write. Space batches apart, without adding a second
        // delay if the socket itself already blocked for the interval.
        var batchGapMs = 2L
        while(pos<count) {
            val end = minOf(count-1,pos+window-1-pos%window)
            val batch = ByteArrayOutputStream()
            for(i in pos..end) {
                checkActive()
                batch.write(encode(8,if(version==3) i%window else i and 255,
                    data.copyOfRange(i*128,minOf(data.size,(i+1)*128))))
                if((i-pos+1)%4==0 || i==end) {
                    val sentAt=now()
                    link.send(batch.toByteArray())
                    batch.reset()
                    if(i<end) {
                        val rest=batchGapMs-(now()-sentAt)
                        if(rest>0) sleep(rest)
                    }
                }
            }
            val deadline = now()+25000
            var until = deadline
            var resend: Int? = null
            while(true) {
                val response = next(until,10000)
                if(response==null) {
                    check(resend!=null) { "等待第 ${end+1}/$count 包应答超时，可重新刷写续传" }
                    break
                }
                if(response.status!=0 && response.status!=5) response.accept("WRITE")
                val index = if(version==3) {
                    check(response.body.size==4) { "V3 写入回执缺少完整序号" }
                    response.body.le().int
                } else {
                    check(response.body.size<=1) { "旧版写入回执异常" }
                    response.body.firstOrNull()?.u()
                }
                when(response.status) {
                    0 -> if(resend==null) {
                        // A past index is not a confirmation of the current window.
                        // Do not extend either deadline or advance progress.
                        if(version==3 && checkNotNull(index) in 0 until pos) continue
                        check(index==null || index==(if(version==3) end else end and 255)) {
                            "写入序号不匹配，未确认本窗口，停止传输"
                        }
                        break
                    }
                    5 -> {
                        val previous = if(version==3) checkNotNull(index) else pos-1
                        if(version==3 && previous>=-1 && previous<pos-1) continue
                        check(previous in (pos-1) until end) { "重传断点越界" }
                        val from = previous+1
                        resend = maxOf(resend ?: pos,from)
                        until = minOf(deadline,now()+500)
                    }
                    else -> response.accept("WRITE")
                }
            }
            if(resend!=null) {
                check(++retries<=5) { "连续 5 次重传仍未成功" }
                batchGapMs=minOf(10L,batchGapMs*2)
                pos = resend
                stage("第 $retries 次重传 · 从第 ${pos+1} 包继续")
            } else {
                retries = 0
                batchGapMs=maxOf(2L,batchGapMs-1)
                pos = end+1
                progress(pos,count)
            }
        }
        val finalWindowStart=((count-1)/window)*window
        val drain = now()+50
        while(true) {
            val tail=next(drain) ?: break
            if(version==3 && tail.status==5 && tail.body.size==4 &&
                tail.body.le().int in -1 until (finalWindowStart-1)) continue
            tail.accept("WRITE 尾部")
        }
        check(pending.isEmpty()) { "存在不完整的尾部应答" }
        checkActive()
        stage("仪表回读校验 MD5 / CRC · 最长 60 秒，请勿断电")
        checkActive()
        link.send(encode(9,0,little(4).putInt(crc).array()))
        // WRITE and VERIFY use the same ACK command. Never reset on a late
        // indexed WRITE or renew the 60 s budget when one arrives.
        val verifyDeadline = now()+60000
        while(true) {
            val result = checkNotNull(next(verifyDeadline)) { "回读校验超时，未发送重启" }
            if(result.body.size>=4 && (result.status==0 || result.status==5)) continue
            result.accept("CRC")
            // A TCP read can contain VERIFY plus the start of an old WRITE.
            // Only accept a fully parsed, checksummed duplicate for a completed
            // window. A negative, unknown or incomplete tail never permits RESET.
            val tailDeadline=minOf(verifyDeadline,now()+100)
            while(pending.isNotEmpty()) {
                val tail=checkNotNull(next(tailDeadline,strict=true)) { "校验尾部不完整，未发送重启" }
                check(version==3 && tail.status==0 && tail.body.size==4) { "校验尾部应答冲突，未发送重启" }
                val old=tail.body.le().int
                check(old in 0 until count && (old==count-1 || (old+1)%window==0)) {
                    "校验尾部序号异常，未发送重启"
                }
            }
            break
        }
        checkActive()
        stage("校验已通过，准备发送重启指令")
        checkActive()
        beforeReset()
        try { link.send(encode(10,0)) }
        catch(e:IOException) { throw IOException("校验已通过，重启指令发送未确认",e) }
        sleep(600)
        stage("重启指令已发送，请继续供电 30 秒并核实启动结果")
    }
}
