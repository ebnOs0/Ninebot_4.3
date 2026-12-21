package com.example.carwithin

import android.content.Context
import android.net.*
import android.os.*
import androidx.compose.runtime.*
import java.io.*
import java.net.*
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*

internal data class VehicleReadings(val speed:Double?=null,val battery:Int?=null,val version:Int?=null,val port:Int?=null,val ssid:String?=null) {
    fun receive(f:NinebotBleProtocol.Frame):VehicleReadings {
        val b = f.payload
        if(b.size<2) return this
        val raw = b.le().short.toInt() and 65535
        if(f.src==35 && f.command==4) return when(f.index) {
            1 -> copy(version=raw)
            243 -> copy(port=(if(b.size>=4) b.le().int else raw).takeIf { it in 1024..65535 })
            227 -> copy(ssid=b.decodeToString().substringBefore('\u0000'))
            else -> this
        }
        if(f.src!=1) return this
        fun reg(index:Int, value:Int) = when(index) {
            38 -> copy(speed=kotlin.math.abs(value)/10.0)
            181 -> copy(battery=value.coerceIn(0,100))
            else -> this
        }
        if(f.command==4) return reg(f.index,raw.toShort().toInt())
        if(f.command!=33) return this
        var result=this
        var i=0
        while(i+2<=b.size) {
            val n=b[i].u()
            if(i+2+n>b.size) break
            if(n>=2) result=result.receive(f.copy(command=4,index=b[i+1].u(),payload=b.copyOfRange(i+2,i+2+n)))
            i+=2+n
        }
        return result
    }
}

internal data class PackageInfo(val stock:Boolean,val size:Int,val count:Int,val sha:String) {
    val label get() = "${if(stock) "原厂 1945 OS" else "定制固件"} · $count 分区 · ${size} B · ${(size+127)/128} 包"
    companion object {
        private val simulatorHashes=setOf(
            "f7e27df16b27995f511cd25e08bde2cac02ec71dc77cb804789ac64c3acf1262",
            "30663196cd19485654b6db166a306ccf94ec234129595275132fa4d314481830",
            "0940a1be8731ddbeecb0cd53b742b5569aa9ee74213c3c5781cf3171cc8f6a04",
            "0a7359a5b25c634ae78f7cd502771f61e22ce420d115594944626d65a7319065",
            "1231f5686eb4c48e981ed144a7e5714960f2e6e3ce4d7c3f64fb830cb791cd06",
            "1d0e8ae30375fae54f6d8a46eb410e302ec4c9cef26c933ec1e3446301650f05",
            "248769748a3474e44f34639ac81ed1531c87f87a2f7adc97aa8a2df35af81009",
            "250f9c700be9ad0ce1a5c5cb519d43cd84d55f8490d6802e69f47a62279c2026",
            "2770d5ce4467290579a64b65c6e84c3bfdc832b419ef403cf103adc9441ca34f",
            "2b4babedeaa2f1d606110b14e61504914d4d371bdb32f35e7cb7ab64a58b27d4",
            "2d18708797d2420610e9813a758f5385b740ac1623921568ef90758b2f98e15c",
            "2d705f18a8b9b83edcc04a454b8cab08bd7307d17f9e24676f02fd0bbf31033f",
            "2e4c78eaeb9e3e311c917fc62df8873ea15b406f2d530b9322d3772624e6659a",
            "30eb78ec40b69ae574fa969a66a4fc5b0be52df5cc35748dd193de05a1fc9bb7",
            "314ae2a248535a12e2df2f40842c0e93592bf37a26193cff2d02dc974901c32f",
            "35278dd0033b100b7e834b956b376adaa44a4f5ddcea4c356ba6a1d2f4efd1ad",
            "35ea82c57b2a34a3d0ac1a2392be6411ed0aeb8827ce6d6fd40be3aea5df2fc1",
            "3f9b7fe181400db04b5aeee25d9c3ccf75985d9643f959122b21782ea66dc850",
            "444d006e4b2600fbb6859bc7fe9d31ff6e23a0cc1684776b8630cb94620863f0",
            "4493b389aeb0f0b95c8952825bc312aba8725b97c9b4d9b1aed81f5655d0a08c",
            "454aef63240a04d60f12e60b0e92c857e7ff53cf0afca5481925a2c0d2097749",
            "4715832da10d51fd57cae72421e387c6eb0ddbf248f3148eac0dcfff620a6645",
            "4763fb5ab5190b029b5d25d099063e2d72a9e51759e75e6559caad31c7aa8994",
            "4913aaaa4eb341c44c73de63486aed5d94a3cb00a7af8545e2d5bdd434f7df55",
            "4d292fa8592d7763567cd5879e4be6589c6f0def7377845d39dbcd65a5264834",
            "4ea34ae24282ce2ca246920bbf52e553dbdcc8199dd687bed44df64a64334efd",
            "508157234868279e91e09d6fc319a7fd45d76e8b78f148a17e6be647bfba3cbc",
            "564b8565f414553a9b1da0f6e11ced8a761c5e5652f16edc56e43e840f4daf2f",
            "56d743e0a1072e4e3761958256da0eb668aa0290cb4445f66c090c86ab34a883",
            "5c196af755c3c51cdf107cd54c0877c989a86bf5f3c4f2b93b3ed49de0a666b3",
            "5fd7007483b8dddb42aa54b8bae40a33059d1fd8b88498539937135062d37548",
            "6174406746b9d974e0edd774ae16dd12911de32c1e0eadbdef44934020730a3e",
            "625d0901eff4524a4cc1d664f1eb8f2ca0aa2e3e35dc1ba27c64bc25fa9e24ff",
            "6310ea37227f9d108ba0bf74952e8d0f33e48910380bd9120ad11f083a7d4526",
            "65261a6a556e35d03bd4b38ca3d33d1037bc2bd4619895cd75fbe1e82c794974",
            "6805576ee4713bc77fe78a1d47dea872e5547f96dd4009bb884fcde94a9711ff",
            "6eda72ae23ed7537cee521a9b79a761feccd03850cedc77b6eafc2c12f320f1e",
            "78ec316889c280682229480cbb11b6f5e9b801c23591c8b0393f063174292321",
            "7bb210bfd8a06608e9c924fe2b79d58455a07e71ae908e61882448f12e3c8f53",
            "7cd2ed526aeda89ee67fd82127301f393a9734906d62bfd44c81137800dd303d",
            "7f07794a459fc927f5561fa0563263d17cb346392eb4416fa57eaddb7727eb3b",
            "809cc077b508e77b4a40797127f09f5c77ff5626e9b022fb72295801a3039767",
            "882564bfb009e039abca095202cbdf6eabb98948501ed81639de3b2e274d5527",
            "893d4fc6e8dd10184cef4897864febb5864ed15cbe5716fe5d448064d9c7e561",
            "92269da7046798a427858c442af6fb14d8c71d0e3c7108c47e6ad8d266288472",
            "936303766bc43dcb15d7c3dc087b3cfb335194906db3bf678ae8e0d25b81ead1",
            "983f59ca6dcb0ffa6c7166b9faf34bd68bcfb4316f626a4a8c036fdf8b9c2f8c",
            "9a779c00d0b24edc255f44da2cd8bc2cff71cf6bbeeea94d32140b4140f52e91",
            "9c73f9100509d3b0af12b72462c041e2166d74b3f9d9a08b6a5553d51f75005c",
            "9fc15a7899ac8dd76992440ab4883fb7399d388117bbbe2c296fa35be00532c8",
            "a0777e259cba2cb99beff9fcc704073db6ebf57e28720c845704bb4e2911e6cf",
            "a10f7faea12db73fe9bb57848f69ee725b7887406d871021cde343df1215e881",
            "a559451a9c3e054b209dd247f087c62d1aadf3b0dde502bd25d8e023f157f3f4",
            "ae93ea7a63f248c535abd6ce1303e8c90f7c73f865ee7f860f9238e92c9e80a9",
            "af6659ee8caa644b56dfdf6eda53a112030fe09a00bee69a185beab2c264a48c",
            "af971c7e2aebb6ad56647b70fe5bf412ced81454043d1970032bed7dbc867868",
            "b1f566a1ff464dab861c48f1e5371d93f090255b3a50edae487954090249dc38",
            "b3030186fbeea318ef40ce1c460484b265c01bc603c95bc5c9556995353c839f",
            "b3242b8c605751fd1b31c326008f62d3d39ee1b5d61f99aa7d24aab114fac4cf",
            "b849a974bd801104ec174a46814ed219062fc752a9a801d402f23ed4591d9cea",
            "bf1ff4878175d1f37f1ceda5d568ea46c4def29bd10c849aa060bb72796b3609",
            "bff7cd54a24c43f2318945aa7e282de787ca7ce057b99784a4d595aa45be431e",
            "cb4f7ecc1a3e4878d6f13a5f491964c336963894fda23ccf56d4e8bf5bdc3d25",
            "d7ddb2124f2dec9de886072ab6f45adb61808240eda46455554d2910994f8f25",
            "d86e8d79ecfb902b2bf996bfbf3318778251e5df6911033b4b29902a3093d1ac",
            "da0e38cb46271f3c8a723376b191553ef2ec97e38907eeb8d3f652bc555213b8",
            "dbef928b5b08a371bd8e7ba53a4e4413b894980009ddd4e3866359166b7d7d3f",
            "ddeb5455e4111b7e1e4342735c11847e084bf9a693b63c07c901cbcdcdfcef3d",
            "deeb64813a0825b4dca36a5466a9817a34cd9c40c4ade426bf0e8589da501694",
            "e0705e7b3749591ea0f8dbadbc90a9f8351307974cd1aeb440eef26eba3a492f",
            "f1fc5486dfc59fecc952ba55f1708ac67a8aa04365c5a2aa34b5a1b804fc4750",
            "f5b2e03b23b6d32864bb551b6d8e12ebad673951dda8e60ad3086dc6b911aa7d",
            "f8240b5a445b5f927a6f408a9e66040f7d3c8646773a5b853c6636d0b6b06caa",
            "fa978978db99276e694f9584079d5b7190334456959f1c13e4744391ef0674fe"
        )
        fun inspect(bytes:ByteArray,stock:Boolean):PackageInfo {
            require(bytes.size in 1..28*1024*1024) { "包大小超出范围" }
            val sha=digest(bytes,"SHA-256").hex()
            require(sha !in simulatorHashes) { "拒绝模拟器固件" }
            val count=N3Native.inspect(bytes)
            require(count>0) { if(count == -4) "含 BL、BLE、未知分区或不支持的资源路径，整包已拒绝" else "固件结构损坏或无法识别" }
            val original=count==1 && digest(bytes,"MD5").hex()=="161b9a3b4b9735a620b7535acee1da3b"
            require(stock==original) { "类型与所选固件槽不符，原厂槽仅支持 1945 OS 单分区还原包" }
            return PackageInfo(stock,bytes.size,count,sha)
        }
    }
}

internal class TcpLink(val socket:Socket): TftLink {
    private val timer=java.util.concurrent.ScheduledThreadPoolExecutor(1).apply { removeOnCancelPolicy=true }
    override fun send(bytes:ByteArray) {
        val timeout=timer.schedule({ socket.close() },20,TimeUnit.SECONDS)
        try { socket.getOutputStream().write(bytes) } finally { timeout.cancel(false) }
    }
    private val buffer=ByteArray(8192)
    override fun read(timeoutMs:Int):ByteArray? {
        socket.soTimeout=timeoutMs
        return try {
            val n=socket.getInputStream().read(buffer)
            check(n>0) { "仪表已断开，未确认完成" }
            buffer.copyOf(n)
        } catch(_:SocketTimeoutException) { null }
    }
    override fun close() { timer.shutdownNow(); socket.close() }
}

internal class TftController(private val service:ProjectionService) {
    val folder=File(service.noBackupFilesDir,"TFTFirmware").apply { mkdirs() }
    private fun slot(stock:Boolean)=File(folder,if(stock)"stock.bin" else "custom.bin")
    val packages=mutableStateMapOf<Boolean,PackageInfo>()
    var busy by mutableStateOf(false)
    var flashing by mutableStateOf(false)
    var status by mutableStateOf("尚未检查")
    var inspection by mutableStateOf("")
    var progress by mutableStateOf("")
    var host by mutableStateOf(service.instrumentRoute?.remote()?.hostAddress ?: "192.168.100.1")
    var port by mutableStateOf("16868")
    var lastLog by mutableStateOf<File?>(null)
    private val scope=CoroutineScope(SupervisorJob()+Dispatchers.Main.immediate)
    @Volatile private var cancelled=false
    @Volatile private var active:Socket?=null
    var committing by mutableStateOf(false)
    @Volatile private var committingFlag=false
    @Synchronized private fun commit() { ensureRunning(); committingFlag=true; main.post { committing=true } }
    private val main=Handler(Looper.getMainLooper())
    @Volatile private var themeWifi: OtaWifi? = null
    @Volatile private var stopped = false
    fun stopThemeTransfer() { themeWifi?.disconnect() }
    var themeBusy by mutableStateOf(false)
        private set

    // Enter and leave on Main, sharing the same gate as firmware imports and OTA.
    suspend fun themeTransfer(address: String, action: (OtaWifi) -> Pair<Int,Int>): Pair<Int,Int> =
        withContext(Dispatchers.Main.immediate) {
            check(!stopped && !busy) { "仪表正在传输，请稍后重试" }
            check(!service.state.value.carLifeRunning && !service.state.value.outputRunning) { "请先停止投屏并返回仪表主页" }
            check((service.vehicleBle.readings.value.speed ?: 0.0) <= 0.5) { "请停车后再更换主题" }
            Gate.endpoint(address, CustomThemeEngine.TCP_PORT)
            busy=true
            themeBusy=true
            try {
                withContext(Dispatchers.IO) {
                    OtaWifi(service,InetAddress.getByName(address)).use { wifi ->
                        themeWifi=wifi
                        ensureActive()
                        check(!stopped) { "仪表服务已停止" }
                        wifi.watch()
                        action(wifi)
                    }
                }
            } finally {
                themeWifi=null
                themeBusy=false
                busy=false
            }
        }
    fun shutdown() { stopped=true;stopThemeTransfer();cancel();scope.cancel() }
    @Synchronized fun cancel() { if(!committingFlag) { cancelled=true;runCatching { active?.close() } } }
    private fun ensureRunning() { check(!cancelled) { "已取消" } }
    fun gate():Gate {
        val p=service.getSystemService(android.os.BatteryManager::class.java)
        val r=service.vehicleBle.readings.value
        return Gate(r.speed,r.battery,r.version,p.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).takeIf { it in 0..100 },p.isCharging)
    }
    private fun load(stock:Boolean):Pair<PackageInfo,ByteArray> {
        require(slot(stock).length() in 1L..28L*1024*1024) { "固件缺失或大小异常" }
        val bytes=slot(stock).readBytes()
        return PackageInfo.inspect(bytes,stock) to bytes
    }
    private fun task(write:Boolean=false,block:suspend (report:(String)->Unit)->Unit) {
        if(busy) return
        cancelled=false; committingFlag=false; committing=false; busy=true; flashing=write; progress=""
        status=if(write) "准备刷写，请保持供电" else "正在检查…"
        val file=File(folder,"TFT-${System.currentTimeMillis()}.log")
        lastLog=file
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    fun report(s:String) {
                        file.appendText("${System.currentTimeMillis()} $s\n")
                        main.post { status=s }
                    }
                    try { block(::report) } catch(e:Exception) {
                        report(when {
                            committingFlag -> "已进入重启阶段，结果未知，请保持供电并核实仪表状态"
                            cancelled -> "已取消，未确认安装"
                            else -> "中止 · ${e.message ?: e.javaClass.simpleName}"
                        })
                    }
                }
            } catch(e:Exception) {
                status=if(committingFlag) "重启结果未知，请保持供电并核实仪表状态" else "操作异常 · ${e.javaClass.simpleName}"
            }
            finally {
                service.vehicleBle.endRead()
                active=null;flashing=false;busy=false;committingFlag=false;committing=false
                service.releaseForegroundIfIdle()
            }
        }
    }
    fun refresh(probe:Boolean=false) {
        if(busy) return
        if(!probe && (progress.isNotEmpty() || inspection.isNotEmpty() || packages.isNotEmpty())) return
        inspection=""
        val queried=probe && service.vehicleBle.preflightRead()
        task { report ->
            val result=mutableMapOf<Boolean,PackageInfo>()
            for(stock in listOf(false,true)) if(slot(stock).exists()) {
                runCatching { load(stock).first }.onSuccess { result[stock]=it }.onFailure { report("固件库检查失败 · ${it.message}") }
            }
            withContext(Dispatchers.Main) { packages.clear();packages.putAll(result) }
            report("已核验 ${result.size} 个固件槽")
            if(probe) {
                if(queried) {
                    report("等待蓝牙认证和只读回执…")
                    withTimeoutOrNull(15000) {
                        while(service.vehicleBle.preflightSamples.value.let { it.version==null || it.battery==null || it.speed==null || it.port==null }) delay(100)
                    }
                    withContext(Dispatchers.Main) { service.vehicleBle.endRead() }
                }
                val r=service.vehicleBle.preflightSamples.value
                if(queried && r.port!=null) withContext(Dispatchers.Main) { port=r.port.toString() }
                val power=gate()
                val warnings=buildList {
                    runCatching { power.validate(host,port.toIntOrNull() ?: 0) }.onFailure { add(it.message ?: "安全检查失败") }
                    if(!queried) add("蓝牙未认证")
                    if(!queried || r.speed==null || r.battery==null || r.version==null) add("本次车辆数据不全，历史值不能确认当前状态")
                    if(result[true]==null) add("未备原厂还原包")
                    if(result[false]==null) add("无定制固件")
                    if(!power.charging && (power.phone ?: 100)<25) add("手机电量偏低")
                    if(service.getSystemService(PowerManager::class.java).isPowerSaveMode) add("请关闭省电模式")
                }
                withContext(Dispatchers.Main) { inspection=warnings.joinToString(" · ").ifEmpty { "请核对车辆与版本" } }
                report("蓝牙查询${if(queried)"已请求" else "不可用"} · 车速 ${r.speed ?: "未知"} · 电量 ${r.battery ?: "未知"} · TFT ${r.version ?: "未知"}")
                report("手机电量 ${power.phone}% · 充电 ${power.charging} · 省电模式 ${service.getSystemService(PowerManager::class.java).isPowerSaveMode}")
                probeConnection(report)
            }
        }
    }
    fun import(uri:Uri,stock:Boolean)=task { report ->
        withContext(Dispatchers.Main) { inspection="" }
        val temp=File(folder,"incoming.tmp")
        try {
            val column=android.provider.OpenableColumns.DISPLAY_NAME
            val name=service.contentResolver.query(uri,arrayOf(column),null,null,null)?.use {
                if(it.moveToFirst()) it.getString(0) else null
            }.orEmpty()
            require(!name.contains("QEMU",true) && !name.contains("模拟器")) { "拒绝模拟器固件" }
            service.contentResolver.openInputStream(uri)!!.use { input ->
                temp.outputStream().use { out ->
                    val buf=ByteArray(65536)
                    var total=0
                    while(true) {
                        val n=input.read(buf)
                        if(n<0) break
                        total+=n
                        require(total<=28*1024*1024) { "文件超过 28 MiB" }
                        out.write(buf,0,n)
                    }
                    out.fd.sync()
                }
            }
            val info=PackageInfo.inspect(temp.readBytes(),stock)
            check(temp.renameTo(slot(stock))) { "固件保存失败" }
            withContext(Dispatchers.Main) { packages[stock]=info }
            report("已导入 · ${info.label}")
        } finally { temp.delete() }
    }
    private fun openRoute():OtaWifi {
        Gate.endpoint(host,port.toIntOrNull() ?: 0)
        return OtaWifi(service,InetAddress.getByName(host))
    }

    private fun connect(retries:Int,wifi:OtaWifi):TcpLink {
        val p=port.toInt()
        for(i in 1..retries) {
            ensureRunning()
            val s=Socket()
            active=s
            try {
                wifi.bind(s)
                s.tcpNoDelay=true
                s.connect(InetSocketAddress(wifi.remote,p),8000)
                wifi.checkRoute()
                return TcpLink(s)
            } catch(e:Exception) {
                runCatching { s.close() }
                ensureRunning()
                wifi.checkRoute()
                if(e !is IOException || i==retries) throw e
                Thread.sleep(400)
            }
        }
        error("无法连接仪表")
    }
    private fun probeConnection(report:(String)->Unit) {
        val start=SystemClock.elapsedRealtime()
        openRoute().use { wifi -> connect(1,wifi).use { report("TCP 已连通 · ${SystemClock.elapsedRealtime()-start} ms · 未发送数据，请核对车辆及版本") } }
    }
    fun probe()=task { probeConnection(it) }
    fun flash(expected:PackageInfo, confirmedHost:String, confirmedPort:String) {
        if(host!=confirmedHost || port!=confirmedPort || packages[expected.stock]!=expected) {
            status="地址或固件已变化，请重新确认"
            return
        }
        if(busy) return
        service.vehicleBle.endRead()
        service.vehicleBle.cancelPairing()
        service.stopCarLife()
        service.pauseOutput()
        try { service.keepRunning(installing=true) } catch(e:RuntimeException) {
            status="无法启动前台服务，本次未开始刷写"
            return
        }
        task(true) { report ->
            OtaPower.android(service).use { power ->
                ensureRunning()
                power.acquire()
                report("已申请 CPU 和 Wi-Fi 锁，请保持前台亮屏并持续供电")
                transfer(expected,confirmedHost,confirmedPort,power,report)
            }
        }
    }

    private suspend fun transfer(expected:PackageInfo, confirmedHost:String, confirmedPort:String,
                         power:OtaPower, report:(String)->Unit) {
        ensureRunning()
        report("暂停投屏 · 二次核验固件")
        report("目标 $host:$port · 安全状态 ${gate()}")
        val (info,data)=try {
            load(expected.stock).also { check(it.first==expected) { "固件与确认时不一致" } }
        } catch(e:Exception) {
            withContext(Dispatchers.Main) { packages.remove(expected.stock) }
            throw e
        }
        gate().validate(host,port.toIntOrNull() ?: 0)
        report(info.label+" · SHA256 "+info.sha)
        power.checkpoint()
        openRoute().use { wifi ->
            wifi.watch()
            connect(3,wifi).use { link ->
                var start=SystemClock.elapsedRealtime()
                var offset=0
                var last=-1
                TftTransfer(link,{ s ->
                    report(s)
                },{ done,total ->
                    val pct=minOf(99,done*100/total)
                    val secs=(SystemClock.elapsedRealtime()-start).coerceAtLeast(1)/1000.0
                    val msg="$pct% · $done/$total 包 · ${((done-offset)*0.125/secs).toInt()} KiB/s · 约 ${((total-done)*secs/(done-offset).coerceAtLeast(1)).toInt()} 秒"
                    if(pct/5!=last) { report(msg);last=pct/5 }
                    main.post { progress=msg }
                },{ ensureRunning(); wifi.checkRoute(); power.checkpoint() },
                    validateBeforeBegin={
                        check(host==confirmedHost && port==confirmedPort) { "仪表地址已变化" }
                        gate().validate(confirmedHost,confirmedPort.toIntOrNull() ?: 0)
                        report("连接后安全复检通过")
                    },
                    beforeReset={ wifi.checkRoute(); commit() },
                    resume={ offset=it;start=SystemClock.elapsedRealtime() }
                ).run(data)
                main.post { progress="100% · 重启指令已发送" }
            }
        }
    }
}
