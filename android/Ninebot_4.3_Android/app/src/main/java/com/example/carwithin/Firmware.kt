package com.example.carwithin

import android.content.Intent
import android.os.PowerManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

@Composable
internal fun Firmware(service:ProjectionService) {
    val c=service.ota
    val context=LocalContext.current
    val car by service.vehicleBle.readings.collectAsState()
    var stock by rememberSaveable { mutableStateOf(false) }
    val pick=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if(uri!=null)c.import(uri,stock) }
    var popup by remember { mutableStateOf("") }
    var content by remember { mutableStateOf("") }
    var expected by remember { mutableStateOf<PackageInfo?>(null) }
    var host by remember { mutableStateOf(c.host) }
    var port by remember { mutableStateOf(c.port) }
    LaunchedEffect(Unit) {
        if(!c.busy) {
            service.instrumentRoute?.remote()?.hostAddress?.let { c.host=it }
            car.port?.let { c.port=it.toString() }
            c.refresh()
        }
    }
    fun notice(s:String) { content=s;popup="提示" }
    fun validate():Boolean {
        return try { c.gate().validate(c.host,c.port.toIntOrNull() ?: 0);true }
        catch(e:Exception) { notice(e.message ?: "安全门控未通过");false }
    }
    @Composable fun Action(title:String,detail:String="",enabled:Boolean=!c.busy,warning:Boolean=false,click:()->Unit) {
        Column(Modifier.fillMaxWidth().clickable(enabled=enabled,onClick=click).padding(16.dp)) {
            Text(title,color=when { !enabled->MaterialTheme.colorScheme.onSurfaceVariant;warning->MaterialTheme.colorScheme.error;else->MaterialTheme.colorScheme.primary })
            if(detail.isNotBlank()) Text(detail,style=MaterialTheme.typography.bodySmall)
        }
        HorizontalDivider()
    }
    val phone=c.gate()
    val safety="最近读取 · 车速 ${car.speed ?: "未知"} km/h · 车辆电量 ${car.battery ?: "未知"}% · TFT ${car.version ?: "未知"}\n手机 ${phone.phone ?: "未知"}% · ${if(phone.charging)"充电中" else "未充电"}"
    Group("1. 刷前 6 项准备与只读全检") {
        Action("一键只读全检","读取已认证车辆信息、复核固件库、探测 TCP 并记录日志") { c.refresh(true) }
        Action("仪表 IP 与 OTA 端口","${c.host}:${c.port}") { host=c.host;port=c.port;popup="仪表地址" }
        Action("车辆与手机安全状态",safety) { if(validate()) notice("已知数值未触发拦截。未知项须人工核对，无法据此认定安全。") }
        Action("仪表热点辅助",car.ssid ?: "打开系统 Wi-Fi 设置") { popup="热点辅助" }
        Action("单独测试 TCP 连通性","仅握手，不发送升级数据") { c.probe() }
        Text(c.status,Modifier.padding(16.dp))
        if(c.inspection.isNotBlank()) Text(c.inspection,Modifier.padding(16.dp))
    }
    Group("2. 本机离线固件库") {
        for(s in listOf(false,true)) {
            Action(if(s)"导入原厂 1945 还原包（仅 OS）" else "导入定制固件（.bin）",c.packages[s]?.label ?: "未导入") {
                stock=s;pick.launch(arrayOf("*/*"))
            }
        }
        Text("拒绝 BL、BLE、未知分区和已知模拟器包。分区检查不能证明固件来源可信。此安卓版本未经实车验证。",Modifier.padding(16.dp),style=MaterialTheme.typography.bodySmall)
    }
    Group("3. 增量安全刷写与一键原厂还原") {
        for(s in listOf(false,true)) {
            val info=c.packages[s]
            Action(if(s)"一键还原原厂 1945" else "刷入定制固件",info?.label ?: "未导入",!c.busy && info!=null,true) {
                if(validate()) { expected=info;host=c.host;port=c.port;popup="确认" }
            }
        }
        if(c.flashing && !c.committing) Action("点击取消传输",c.progress,true,true) {popup="取消传输"}
        else if(c.progress.isNotBlank()) Text(c.progress,Modifier.padding(16.dp))
        Text(c.status,Modifier.padding(16.dp))
    }
    Group("4. 持久化刷写日志") {
        Action("查看 / 分享本次详细日志",enabled=!c.flashing && c.lastLog?.exists()==true) {
            content=c.lastLog!!.readText();popup="日志"
        }
        Action("历史刷写日志归档") { popup="历史" }
    }
    Spacer(Modifier.height(24.dp))
    if(popup.isEmpty()) return
    val info=expected
    AlertDialog(onDismissRequest={popup=""},title={Text(when(popup) {
        "确认"->if(info?.stock==true)"确认一键还原原厂 1945" else "确认刷入定制固件"
        "最终"->"最终确认：开始 Wi-Fi OTA 增量刷写？"
        else->popup
    })},text={ Column(Modifier.verticalScroll(rememberScrollState())) {
        when(popup) {
            "确认" -> {
                Text("$host:$port\n${info?.label}\nSHA-256 · ${info?.sha?.take(16)}…\n$safety\n\n1. 确认车辆完全静止。\n2. 车辆电量高于 30%，全程不断电、不锁车。\n3. 手机连接仪表 Wi-Fi 并贴近车头。\n4. 暂停 CarLife 并记录日志。请勿锁屏或切后台，校验静默时也要保持供电。\n5. 回读校验最长 60 秒，重启后再保持通电 30 秒。\n\n未知项请人工核实。此安卓版本未经实车验证。")
                if(c.packages[true]==null) Text("建议先导入原厂 1945 OS 还原包。")
                if(context.getSystemService(PowerManager::class.java).isPowerSaveMode) Text("请关闭省电模式。")
            }
            "最终" -> Text("$host:$port\nSHA-256 · ${info?.sha?.take(16)}…\n${info?.label}，已检查不含 BL / BLE。请确认来源及车型，错误固件可能导致仪表无法启动。传输期间点击进度可取消，进入重启阶段不可取消。锁屏或切后台可能中断 Wi-Fi，请保持前台亮屏。请核实固件指纹和仪表地址。日志实时保存至本机。")
            "取消传输"->Text("中止当前传输？已写入的数据可能保留为断点。进入重启阶段后无法取消。")
            "仪表地址"->{
                OutlinedTextField(host,{host=it},label={Text("IP")},singleLine=true)
                OutlinedTextField(port,{port=it},label={Text("TCP 端口")},singleLine=true)
                for(ip in listOf("192.168.100.1","192.168.169.1")) TextButton({host=ip}) {Text(ip)}
            }
            "历史"-> c.folder.listFiles()?.filter {it.extension=="log"}?.sortedByDescending {it.name}?.forEach {file->
                TextButton({content=file.readText();popup="日志"}) { Text(file.name) }
            }
            "热点辅助"->{
                Text("加入本车仪表热点后返回全检。请确认 Wi-Fi 权限并关闭省电模式。")
                car.ssid?.let { ssid-> TextButton({
                    context.getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("SSID",ssid))
                }) { Text("复制热点名称 · $ssid") } }
            }
            else->Text(content)
        }
    }},dismissButton={TextButton({popup=""}){ Text("取消") }},
    confirmButton={ TextButton({
        val action=popup
        popup=""
        when(action) {
            "仪表地址"->runCatching { Gate.endpoint(host,port.toIntOrNull() ?: 0);c.host=host;c.port=port }.onFailure { notice(it.message.orEmpty()) }
            "确认"->popup="最终"
            "最终"->if(info!=null && validate()) c.flash(info,host,port)
            "取消传输"->c.cancel()
            "日志"->context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT,content),"分享日志"))
            "热点辅助"->context.startActivity(Intent(android.provider.Settings.ACTION_WIFI_SETTINGS))
        }
    }) {Text(when(popup) { "确认"->"下一步（最终确认）";"最终"->if(info?.stock==true)"立即还原原厂" else "立即开始刷写";"日志"->"分享";"热点辅助"->"打开 Wi-Fi 设置";"取消传输"->"确认中止";else->"确定" }) }})
}
