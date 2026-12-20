package com.example.carwithin

import android.graphics.*
import android.os.SystemClock
import java.io.ByteArrayOutputStream
import kotlin.random.Random

internal object Asuka {
    private data class Request(val target:Int,val fps:Int,val nonce:Int,val expiry:Long,val image:ByteArray,
        var start:Long=-1,var count:Int=0,var owner:Any?=null)
    private var request:Request?=null
    private val labels=arrayOf("","默认 16 FPS","默认 30 FPS")
    private var sample:ByteArray?=null
    private var received=0L
    private var projection:ByteArray?=null
    private var projectionReceived=0L
    private var session:Any?=null
    @Synchronized fun choose(target:Int,fps:Int) {
        require(target in 1..2 && fps in if(target==1) listOf(12,16,20,24) else listOf(16,20,24,30))
        val nonce=Random.nextInt(1,256)
        val word=(if(target==1) 0x4e330000 else 0x52330000) or (fps shl 8) or nonce
        val image=Bitmap.createBitmap(480,272,Bitmap.Config.ARGB_8888)
        val canvas=Canvas(image)
        canvas.drawColor(Color.rgb(23,23,23))
        val paint=Paint().apply { color=Color.WHITE;textSize=24f;textAlign=Paint.Align.CENTER }
        canvas.drawText((if(target==1)"动态壁纸" else "星环局部刷新")+"   $fps FPS",240f,108f,paint)
        paint.color=Color.rgb(230,230,230)
        for(i in 0..31) if(word ushr (31-i) and 1==1) canvas.drawRect(i*15f,184f,i*15f+15,264f,paint)
        val encoded=ByteArrayOutputStream()
        check(image.compress(Bitmap.CompressFormat.JPEG,90,encoded))
        image.recycle()
        queue(target,fps,nonce,SystemClock.elapsedRealtime(),encoded.toByteArray())
    }
    @Synchronized internal fun queue(target:Int,fps:Int,nonce:Int,now:Long,image:ByteArray) {
        request?.let { labels[it.target]="已取消" }
        request=Request(target,fps,nonce,now+90000,image)
        labels[target]="$fps · 待同步"
    }
    private fun expire(now:Long) {
        val r=request ?: return
        if(now>=r.expiry || r.start>=0 && now-r.start>2000) {
            labels[r.target]="${r.fps} · 未确认"
            request=null
        }
    }
    @Synchronized fun label(target:Int,now:Long=SystemClock.elapsedRealtime()):String { expire(now);return labels[target] }
    @Synchronized fun open(owner:Any) { session=owner;sample=null;projection=null }
    @Synchronized fun close(owner:Any) {
        if(session===owner) session=null
        if(request?.owner===owner) expire(Long.MAX_VALUE)
    }
    @Synchronized fun frame(owner:Any,now:Long):ByteArray? {
        if(session!==owner) return null
        expire(now)
        val r=request ?: return null
        if(r.start<0) { r.start=now;r.owner=owner }
        if(r.owner!==owner || r.count>=5 || now-r.start>=750) return null
        r.count++
        return r.image
    }
    fun valid(b:ByteArray):Boolean {
        if(b.size!=272 || !b.copyOf(12).contentEquals(byteArrayOf(-119,-52,0,67,0,0,0,1,78,51,80,70))) return false
        if(b[12].u() !in 1..2 || b[13].u()>15 || b[14].u() !in 1..16 || b[15].u()!=0 || b[14].u()!=16 && b[13]!=b[14]) return false
        for(i in 0 until b[14].u()) {
            val j=16+i*16
            if(b[j+4].u()*256+b[j+5].u()<1000 || b[j+12].u()>100 || b[j+13].u()>5 ||
                b[j+14].u() !in listOf(12,16,20,24,30,60) || b[j+15].u()>(if(b[12].u()==2)101 else 0)) return false
        }
        return true
    }
    private fun stamp(b:ByteArray)=java.nio.ByteBuffer.wrap(b).getInt(16+((b[13].u()+15)%16)*16)
    private fun littleWord(b:ByteArray,i:Int)=b[i].u() or (b[i+1].u() shl 8)
    @Synchronized fun receive(owner:Any,b:ByteArray,now:Long) {
        if(owner!==session) return
        if(b.size==32 && b.copyOf(16).contentEquals(byteArrayOf(-119,-52,0,7,0,0,0,1,78,51,80,70,3,0,0,0)) &&
            littleWord(b,30)>=1000 && b[21].u()<=b[20].u()) {
            val st=java.nio.ByteBuffer.wrap(b).getInt(16)
            if(projection!=null && now-projectionReceived<3000 && st-java.nio.ByteBuffer.wrap(projection!!).getInt(16)<=0) return
            projection=b.copyOf();projectionReceived=now;return
        }
        if(valid(b)) {
            if(sample!=null && now-received<3000 && stamp(b)-stamp(sample!!)<=0) return
            sample=b.copyOf();received=now;return
        }
        expire(now)
        val r=request ?: return
        if(r.owner===owner && b.size==16 && b[0].u()==136 && b[1].u()==204 && b[2].u()==0 && b[3].u()==3 &&
            b.copyOfRange(8,12).decodeToString()=="N3HZ" && b[12].u()==r.target && b[13].u()==r.nonce &&
            b[14].u()==r.fps && b[15].u()==0) {
            labels[r.target]="${r.fps} FPS · 已确认"
            request=null
        }
    }
    @Synchronized fun summary():String {
        val b=sample ?: return "暂无采样。请连接支持性能日志的仪表，投屏约 2 秒后重试。"
        val pages=listOf("主页","投屏页","雷达","信息","设置","菜单")
        return buildString {
            appendLine("${(SystemClock.elapsedRealtime()-received)/1000} 秒前 · ${b[14]} 次采样")
            val d=projection
            if(d!=null && SystemClock.elapsedRealtime()-projectionReceived<3000) {
                val sec=littleWord(d,30)/1000.0
                appendLine("投屏取帧 %.1f · 提交 %.1f FPS".format(d[20].u()/sec,d[21].u()/sec))
                appendLine("冲突 ${d[22].u()} · 黑带暂缓 ${d[23].u()} · 重复 ${d[24].u()} · 显存不足 ${d[25].u()}")
                appendLine("峰值耗时 复制 ${littleWord(d,26)} ms · 界面 ${littleWord(d,28)} ms")
            }
            appendLine("页面 · 主页/投屏 FPS · CPU · 界面 · 最大间隔")
            for(i in 0 until b[14].u()) {
                val j=16+((b[13].u()+15-i)%16)*16
                fun word(k:Int)=b[j+k].u()*256+b[j+k+1].u()
                val cpu=if(b[j+15].u()==0)"—" else "${b[j+15].u()-1}%"
                val dt=word(4)/1000.0
                if(i==0) appendLine("壁纸目标 ${b[j+14]} FPS · 界面循环 ${(word(6)/dt).toInt()} 次/秒")
                appendLine("%s  %.1f/%.1f  %s  %d%%  %dms".format(pages[b[j+13].u()],b[j+8].u()/dt,b[j+9].u()/dt,cpu,b[j+12],word(10)))
            }
            append("主页含星环局部绘制，界面耗时含等待。")
        }
    }
}
