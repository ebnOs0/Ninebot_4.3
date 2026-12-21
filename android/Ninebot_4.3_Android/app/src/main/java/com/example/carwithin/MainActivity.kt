package com.example.carwithin

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.view.MotionEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.runtime.remember
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.example.carwithin.ui.theme.CarWithinTheme
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Build
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.automirrored.outlined.List
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DateRange
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.vectorResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.TextButton
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color as UiColor
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.platform.LocalDensity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private var projection by mutableStateOf<ProjectionService?>(null)
    private var wifiPermissionDenied by mutableStateOf(false)
    private var bound = false
    private var resumed by mutableStateOf(false)
    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            projection = (binder as ProjectionService.LocalBinder).service
        }

        override fun onServiceDisconnected(name: ComponentName) {
            projection = null
        }
    }
    private val permissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (hasWifiPermission()) {
            wifiPermissionDenied = false
            projection?.scan()
        } else {
            projection?.record("请授予附近 Wi-Fi 设备或精确位置权限，然后重新扫描")
            wifiPermissionDenied = true
        }
    }
    private var pendingVehicleScan = false
    private var pendingVehiclePair: NinebotVehicle? = null
    private val vehiclePermissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        val scan = pendingVehicleScan
        val pair = pendingVehiclePair
        pendingVehicleScan = false
        pendingVehiclePair = null
        if (NinebotVehicleBle.permissions(scan).all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }) {
            if (scan) projection?.vehicleBle?.scan()
            else if (pair != null) projection?.vehicleBle?.pair(pair)
        } else {
            projection?.record("请在应用权限中允许九号车辆蓝牙访问")
            android.widget.Toast.makeText(this, "请允许九号车辆蓝牙权限", android.widget.Toast.LENGTH_SHORT).show()
        }
    }

    private fun requestVehicleAccess(vehicle: NinebotVehicle? = null) {
        val scan = vehicle == null
        val missing = NinebotVehicleBle.permissions(scan).filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) {
            if (vehicle == null) projection?.vehicleBle?.scan() else projection?.vehicleBle?.pair(vehicle)
        } else {
            pendingVehicleScan = scan
            pendingVehiclePair = vehicle
            vehiclePermissions.launch(missing.toTypedArray())
        }
    }

    private val hostPreferences by lazy { getPreferences(MODE_PRIVATE) }
    private var preferredHost by mutableStateOf<LocalCarLifeHost?>(null)
    private var installedHosts by mutableStateOf(emptyList<LocalCarLifeHost>())
    private val selectedHost: LocalCarLifeHost?
        get() = LocalCarLifeHost.resolve(preferredHost, installedHosts)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val savedHost = hostPreferences.getString("carlife_host", null)
        preferredHost = LocalCarLifeHost.entries.firstOrNull { it.name == savedHost }
        bound = bindService(Intent(this, ProjectionService::class.java), connection, Context.BIND_AUTO_CREATE)
        setContent { CarWithinTheme { Interface() } }
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        installedHosts = LocalCarLifeHost.installed(this)
    }

    override fun onPause() {
        resumed = false
        super.onPause()
    }

    @Composable
    private fun Interface() {
        val service=projection ?: return
        val state by service.state.collectAsState()
        val ble by service.vehicleBle.state.collectAsState()
        val vehicle by service.vehicleBle.readings.collectAsState()
        var page by rememberSaveable { mutableStateOf("Ninebot_4.3") }
        val home="Ninebot_4.3"
        val ota=service.ota
        val active=state.carLifeRunning || state.outputRunning
        var dialog by remember { mutableStateOf("") }
        var target by remember { mutableStateOf(0) }
        var choosingHost by remember { mutableStateOf(false) }
        var tick by remember { mutableStateOf(0) }
        LaunchedEffect(Unit) { while(true) { delay(500);tick++ } }
        LaunchedEffect(ota.flashing, ota.themeBusy) {
            if(ota.flashing) {
                page="仪表固件刷写"
                window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else if (ota.themeBusy) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        BackHandler(page!=home) { if(!ota.busy) page=home }
        if(page=="全屏") {
            Box(Modifier.fillMaxSize()) {
                AndroidView(modifier=Modifier.align(Alignment.Center).fillMaxWidth().aspectRatio(state.width.toFloat()/state.height),
                    factory={ PreviewView(it,service) })
                TextButton({page=home},Modifier.statusBarsPadding()) { Text("‹ 完成") }
            }
            return
        }
        Scaffold(topBar={
            Box(Modifier.fillMaxWidth().statusBarsPadding().heightIn(min=52.dp)) {
                if(page!=home && !ota.busy) TextButton({page=home},Modifier.align(Alignment.CenterStart)) { Text("‹ 返回") }
                if(page==home) {
                    Row(Modifier.align(Alignment.Center),verticalAlignment=Alignment.CenterVertically) {
                        Text(page,fontWeight=FontWeight.Bold)
                        Spacer(Modifier.width(10.dp))
                        Text("开源免费",style=MaterialTheme.typography.labelMedium,color=UiColor(0xff30d158))
                    }
                } else Text(page,Modifier.align(Alignment.Center),fontWeight=FontWeight.Bold)
            }
        }) { padding ->
            androidx.compose.runtime.key(page) {
                Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(horizontal=16.dp,vertical=8.dp),
                    verticalArrangement=Arrangement.spacedBy(22.dp)) {
                    when(page) {
                        "车辆配对与认证" -> {
                            VehiclePairing(service,state)
                            Text("请仅选择自己的车辆。等到车机已就绪后再短按 P 键。重新配对可能使原有密钥失效，请在停车时操作。")
                        }
                        "CarLife Wi-Fi" -> Output(service,state)
                        "自定义主题壁纸" -> CustomThemeScreen(service)
                        "仪表固件刷写" -> Firmware(service)
                        "仪表投屏诊断" -> {
                            Group("本次会话") {
                                Text(listOf(state.source,state.connection,state.output,ble.status,"车速 ${vehicle.speed ?: "—"} km/h · 电量 ${vehicle.battery ?: "—"}%").joinToString("\n"),Modifier.padding(16.dp))
                            }
                            TextButton({startLocalCarLife(service,false)},enabled=!active) { Text("仅预览本机 CarLife") }
                            Group("运行日志") { Text(state.logs.joinToString("\n").ifEmpty{"暂无日志"},Modifier.padding(16.dp)) }
                        }
                        else -> {
                            Surface(shape=RoundedCornerShape(22.dp)) {
                                Column {
                                    Box(Modifier.fillMaxWidth().height(172.dp).background(androidx.compose.ui.graphics.Brush.verticalGradient(
                                        listOf(UiColor(0xff0f1c38),UiColor(0xff081022),UiColor(0xff040811)))).padding(14.dp)) {
                                        Row(Modifier.background(UiColor(0x88000000),CircleShape).padding(horizontal=10.dp,vertical=5.dp),
                                            verticalAlignment=Alignment.CenterVertically) {
                                            Box(Modifier.size(7.dp).background(if(active || ble.saved!=null)UiColor(0xff30d158) else UiColor(0xffff9f0a),CircleShape))
                                            Spacer(Modifier.width(6.dp))
                                            Text(if(active) "投屏会话中" else if(ble.saved==null)"首次连接 · 待配对" else "已就绪 · 全屏 CarLife",style=MaterialTheme.typography.labelMedium)
                                        }
                                        Column(Modifier.align(Alignment.BottomStart)) {
                                            Text(ble.saved?.name ?: "Ninebot N3",style=MaterialTheme.typography.titleLarge,fontWeight=FontWeight.Bold)
                                            Text(if(active) if(state.outputRunning || state.output.startsWith("导航") || state.output.startsWith("当前")) state.output else if(ble.busy) ble.status else state.source else "全屏 CarLife · 480 × 272 · 80%",
                                                style=MaterialTheme.typography.bodySmall,color=UiColor(0xccffffff),maxLines=2)
                                        }
                                    }
                                    Button({
                                        if(active) { service.stopCarLife();service.pauseOutput() } else if(ota.busy) dialog="请等待固件检查结束"
                                        else if(ble.saved==null) page="车辆配对与认证"
                                        else startLocalCarLife(service,true)
                                    },modifier=Modifier.padding(14.dp).fillMaxWidth().height(48.dp),
                                        colors=androidx.compose.material3.ButtonDefaults.buttonColors(containerColor=if(active) Red else UiColor(0xff0a84ff),contentColor=UiColor.White)) {
                                        Text(if(active)"停止投屏" else if(ble.saved==null)"首次连接与认证" else "启动九号 N3 投屏",fontWeight=FontWeight.Bold)
                                    }
                                }
                            }
                            if(state.carLifeRunning) {
                                AndroidView(modifier=Modifier.fillMaxWidth().aspectRatio(480f/272).clip(RoundedCornerShape(16.dp)),factory={PreviewView(it,service)})
                                TextButton({page="全屏"}) { Text("全屏预览") }
                            }
                            Group("显示与固件") {
                                Setting(Icons.Outlined.Refresh,Red,"星环刷新率",remember(tick){Asuka.label(2)}) { target=2 }
                                Rule()
                                Setting(ImageVector.vectorResource(R.drawable.ic_test_grid),UiColor(0xff28aab4),"动态壁纸帧率",remember(tick){Asuka.label(1)}) { target=1 }
                                Rule()
                                Setting(ImageVector.vectorResource(R.drawable.ic_frame_speed),Indigo,"CarLife 帧率","${state.fps} FPS") {
                                    if(active) dialog="请停止投屏后调整帧率" else target=3
                                }
                                Rule()
                                Setting(Icons.Outlined.Build,Green,"仪表投屏诊断") { page="仪表投屏诊断" }
                                Rule()
                                Setting(Icons.AutoMirrored.Outlined.List,Blue,"仪表性能日志") { dialog=Asuka.summary() }
                                Rule()
                                Setting(Icons.Outlined.Settings,UiColor(0xff00c8e8),"自定义主题壁纸","热加载") { page="自定义主题壁纸" }
                                Rule()
                                Setting(Icons.Outlined.Build,Orange,"仪表固件刷写") { page="仪表固件刷写" }
                            }
                            Group("连接") {
                                Setting(Icons.Outlined.CheckCircle,Green,"车辆配对与认证",if(ble.saved==null)"未配对" else "已保存") { page="车辆配对与认证" }
                                Rule()
                                Setting(Icons.Outlined.Share,Blue,"CarLife Wi-Fi",if(state.connected)"已连接" else "未连接") { page="CarLife Wi-Fi" }
                                Rule()
                                val hostSummary = when {
                                    preferredHost != null && preferredHost in installedHosts -> preferredHost!!.title
                                    selectedHost != null -> "自动（${selectedHost!!.title}）"
                                    else -> "未检测到组件"
                                }
                                Setting(Icons.Outlined.Settings,Indigo,"本机车联组件",hostSummary) {
                                    if(active) dialog="请停止投屏后切换车联组件" else choosingHost=true
                                }
                            }
                            Column(Modifier.fillMaxWidth(),horizontalAlignment=Alignment.CenterHorizontally) {
                                TextButton({open("https://www.douyin.com/user/MS4wLjABAAAA6FPt66V9QtKKYDpyu9GQuFowq9ngsZvLzkcKiFVJwFHjlJFLAc7USgD0J9qf-D7Y")}) { Text("MuoM1ng · 抖音主页 ↗") }
                                Text("参考项目 · NinebotDash、CarWithin、ninebotdebug",style=MaterialTheme.typography.bodySmall,color=UiColor.Gray)
                                Spacer(Modifier.height(28.dp))
                            }
                        }
                    }
                }
            }
        }
        if(target!=0) AlertDialog(onDismissRequest={target=0},title={Text(listOf("","动态壁纸帧率","星环刷新率","CarLife 帧率")[target])},
            text={Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(when(target) {
                    3 -> "手机发送目标帧率，实际帧率取决于车联组件及网络。"
                    else -> "仅停车操作。保持投屏或在 90 秒内启动投屏，仪表将短暂显示设置画面。退出投屏后查看，冷启动恢复默认。"+if(target==2)"星环 60 FPS 需要兼容固件。" else "内置壁纸最高 24 FPS，60 FPS 适用于兼容的动态主题。"
                })
                when(target) { 1->listOf(12,16,20,24,30,60);2->listOf(16,20,24,30,60);else->listOf(10,15,20,25,30,45,60) }.forEach { fps ->
                    TextButton({
                        if(target==3) service.selectFps(fps)
                        else if((vehicle.speed ?: 0.0)>0) dialog="请停车后操作"
                        else Asuka.choose(target,fps)
                        target=0
                    },Modifier.fillMaxWidth()) { Text("$fps FPS") }
                }
            }},confirmButton={TextButton({target=0}) { Text("取消") }})
        if(choosingHost) AlertDialog(onDismissRequest={choosingHost=false},title={Text("本机车联组件")},
            text={Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(if(installedHosts.isEmpty()) "未检测到 OPPO Car+、小米 CarWith、vivo Jovi InCar、三星车联或百度 CarLife+。请确认系统车联及对应 CarLife 组件已安装，或安装独立百度 CarLife+。"
                else "支持自动识别或手动指定本机 CarLife 车联组件。")
                if(installedHosts.isNotEmpty()) {
                    val autoLabel = selectedHost?.let { "自动识别（当前：${it.title}）" } ?: "自动识别"
                    TextButton({
                        preferredHost = null
                        hostPreferences.edit().remove("carlife_host").apply()
                        choosingHost = false
                    },Modifier.fillMaxWidth()) { Text(if(preferredHost==null) "✓ $autoLabel" else autoLabel) }
                    installedHosts.forEach { host ->
                        TextButton({
                            preferredHost = host
                            hostPreferences.edit().putString("carlife_host", host.name).apply()
                            choosingHost = false
                        },Modifier.fillMaxWidth()) { Text(if(preferredHost==host) "✓ ${host.title}" else host.title) }
                    }
                }
            }},confirmButton={TextButton({choosingHost=false}) { Text("关闭") }})
        if(dialog.isNotEmpty()) AlertDialog(onDismissRequest={dialog=""},text={Text(dialog,Modifier.verticalScroll(rememberScrollState()))},
            confirmButton={TextButton({dialog=""}) { Text("关闭") }})
    }


    @Composable
    private fun Output(service: ProjectionService, state: ProjectionState) {
        var editingArea by remember(state.model) { mutableStateOf(false) }
        Group("输出设置") {
            Text("九号 N3 · 4.3 寸",Modifier.padding(16.dp))
            Rule()
            Setting(Icons.Outlined.Build, Gray, "显示区域", enabled = !state.outputRunning) { editingArea = true }
            Rule()
            Setting(Icons.Outlined.CheckCircle, Blue, state.connection)
            if (!state.connected && !state.connecting) {
                Rule()
                Setting(Icons.Outlined.Search, Blue, "扫描仪表", onClick = ::scan)
                if (wifiPermissionDenied) {
                    Text("请在应用权限中允许附近 Wi-Fi 设备或精确位置，然后重新扫描。",
                        Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                        color = MaterialTheme.colorScheme.error)
                    TextButton(onClick = {
                        open("package:$packageName", android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("打开应用权限设置") }
                }
                state.peers.filter { state.model.matches(it.deviceName) }
                    .sortedBy { it.deviceName.orEmpty() }.forEach { device ->
                        Rule()
                        Setting(ImageVector.vectorResource(R.drawable.ic_output_screen), Indigo, device.deviceName.orEmpty(), device.deviceAddress.orEmpty()) {
                            service.connect(device)
                        }
                    }
            }
            if (state.connected || state.connecting) {
                Rule()
                Setting(Icons.Outlined.Close, Red, "断开仪表", onClick = service::disconnect)
            }
        }
        if (state.model.supportsVehicleBle && !state.carLifeRunning) VehiclePairing(service, state)
        Group("投屏") {
            Text(state.output, Modifier.padding(16.dp), style = MaterialTheme.typography.bodyMedium)
            Rule()
            if (state.outputRunning) {
                Setting(ImageVector.vectorResource(R.drawable.ic_stop_screen), Red, "停止仪表投屏") { service.pauseOutput() }
            } else {
                Setting(Icons.Outlined.PlayArrow, Blue, "投送 CarLife", enabled = state.connected && state.carLifeRunning) {
                    service.startOutput(false)
                }
                Rule()
                Setting(ImageVector.vectorResource(R.drawable.ic_test_grid), Orange, "动态测试图", enabled = state.connected) { service.startOutput(true) }
            }
        }
        Text("让仪表进入投屏模式，再扫描并选择对应设备。", Modifier.padding(horizontal = 8.dp),
            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
        if (editingArea) {
            OutputDisplayAreaDialog(state.model, service.displayArea(state.model), dismiss = { editingArea = false }) {
                service.saveDisplayArea(state.model, it)
                editingArea = false
            }
        }
    }

    @Composable
    private fun VehiclePairing(service: ProjectionService, state: ProjectionState) {
        val ble by service.vehicleBle.state.collectAsState()
        val available = !state.carLifeRunning && !state.outputRunning
        Group("九号车辆配对") {
            Text(ble.status, Modifier.padding(16.dp), style = MaterialTheme.typography.bodyMedium,
                color = if (ble.pressButton) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                fontWeight = if (ble.pressButton) FontWeight.Bold else FontWeight.Normal)
            Rule()
            Setting(Icons.Outlined.Search, Blue, "扫描九号车辆", enabled = available && !ble.busy) {
                requestVehicleAccess()
            }
            if (available && ble.busy) {
                Rule()
                Setting(Icons.Outlined.Close, Red, "取消扫描或配对") { service.vehicleBle.cancelPairing() }
            }
            ble.devices.filter { it.address != ble.saved?.address }.forEach { vehicle ->
                Rule()
                Setting(Icons.Outlined.CheckCircle, Indigo, "配对 ${vehicle.name}", vehicle.address,
                    enabled = available && (!ble.busy || ble.scanning)) { requestVehicleAccess(vehicle) }
            }
            ble.saved?.let { vehicle ->
                Rule()
                Setting(Icons.Outlined.CheckCircle, Indigo, "已配对 ${vehicle.name}", enabled = false)
                if (state.connected) {
                    Rule()
                    Setting(Icons.Outlined.Share, Indigo, "将已连接仪表关联到此车辆",
                        enabled = available && !ble.busy) { service.bindConnectedVehicleTarget() }
                }
                Rule()
                Setting(Icons.Outlined.Build, Blue, "重新配对（按 P 键）", enabled = available && !ble.busy) {
                    requestVehicleAccess(vehicle)
                }
                Rule()
                Setting(Icons.Outlined.Close, Red, "删除本机配对", enabled = available && !ble.busy) {
                    service.vehicleBle.forget()
                }
            }
        }
    }

    private fun open(url: String, action: String = Intent.ACTION_VIEW) {
        runCatching { startActivity(Intent(action).apply { if (url.isNotEmpty()) data = android.net.Uri.parse(url) }) }
            .onFailure { android.widget.Toast.makeText(this, "找不到可打开此链接的应用", android.widget.Toast.LENGTH_SHORT).show() }
    }


    private fun hasWifiPermission(): Boolean {
        val permission = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.NEARBY_WIFI_DEVICES
        else Manifest.permission.ACCESS_FINE_LOCATION
        return checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun scan() {
        if (hasWifiPermission()) {
            wifiPermissionDenied = false
            projection?.scan()
        } else permissions.launch(
            if (Build.VERSION.SDK_INT >= 33) arrayOf(Manifest.permission.NEARBY_WIFI_DEVICES)
            else arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION),
        )
    }

    override fun onDestroy() {
        if (bound) unbindService(connection)
        super.onDestroy()
    }

    private fun startLocalCarLife(service: ProjectionService, withInstrument: Boolean) {
        installedHosts = LocalCarLifeHost.installed(this)
        val host = selectedHost
        if (!service.startCarLife(withInstrument = withInstrument, canReconnect = hasWifiPermission(), host = host)) return
        if (host == null) {
            service.record("未检测到已适配的车联组件，请手动打开系统车联（三星/小米/vivo/OPPO）或百度 CarLife+")
        } else {
            host.launch(this, service::record)
        }
    }
}


private val Blue = UiColor(0xFF317BE6)
private val Indigo = UiColor(0xFF584CE2)
private val Orange = UiColor(0xFFB9500D)
private val Red = UiColor(0xFFBA3650)
private val Purple = UiColor(0xFF9E33B7)
private val Green = UiColor(0xFF357E46)
private val Gray = UiColor(0xFF686870)

@Composable
private fun NavigationButton(
    icon: ImageVector, label: String, modifier: Modifier = Modifier, primary: Boolean = false, onClick: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    IconButton(onClick, modifier.size(48.dp), colors = IconButtonDefaults.iconButtonColors(
        containerColor = if (primary) colors.primary else colors.surface,
        contentColor = if (primary) colors.onPrimary else colors.onSurface,
    )) { Icon(icon, label) }
}

@Composable
internal fun Group(
    title: String? = null,
    titleStyle: androidx.compose.ui.text.TextStyle = MaterialTheme.typography.titleSmall,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
        if (title != null) Text(title, Modifier.padding(horizontal = 18.dp),
            style = titleStyle, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Surface(shape = RoundedCornerShape(25.dp), color = MaterialTheme.colorScheme.surface) {
            Column(Modifier.fillMaxWidth(), content = content)
        }
    }
}

@Composable
private fun Rule() = HorizontalDivider(Modifier.padding(start = 65.dp, end = 18.dp),
    color = MaterialTheme.colorScheme.outlineVariant)

@Composable
private fun Setting(
    icon: ImageVector, accent: UiColor, label: String, detail: String? = null,
    enabled: Boolean = true, external: Boolean = false, trailing: (@Composable () -> Unit)? = null,
    selector: Boolean = false, chevron: Boolean = true, onClick: (() -> Unit)? = null,
) {
    val action = if (onClick == null) Modifier else Modifier.clickable(enabled = enabled, onClick = onClick)
    val colors = MaterialTheme.colorScheme
    val detailBelow = LocalDensity.current.fontScale >= 1.3f
    BoxWithConstraints(Modifier.fillMaxWidth().then(action).heightIn(min = 56.dp)
        .padding(horizontal = 18.dp, vertical = 10.dp)) {
        val inlineDetail = !detailBelow && maxWidth >= 255.dp
        val detailWidth = maxWidth * 0.42f
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(29.dp).background(if (enabled) accent else colors.surfaceVariant, RoundedCornerShape(7.dp)),
                contentAlignment = Alignment.Center) {
                Icon(icon, contentDescription = null, tint = if (enabled) UiColor.White else colors.onSurfaceVariant,
                    modifier = Modifier.size(18.dp))
            }
            Column(Modifier.weight(1f)) {
                Text(label, style = MaterialTheme.typography.bodyLarge,
                    color = if (enabled) colors.onSurface else colors.onSurfaceVariant)
                if (detail != null && !inlineDetail) Text(detail, style = MaterialTheme.typography.bodySmall,
                    color = colors.onSurfaceVariant)
            }
            if (detail != null && inlineDetail) Text(detail, Modifier.widthIn(max = detailWidth),
                textAlign = TextAlign.End, style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
            if (trailing != null) trailing()
            else if (onClick != null && enabled && chevron) Icon(
                when {
                    external -> ImageVector.vectorResource(R.drawable.ic_external_link)
                    selector -> Icons.Outlined.KeyboardArrowDown
                    else -> Icons.AutoMirrored.Outlined.KeyboardArrowRight
                },
                contentDescription = null, tint = colors.onSurfaceVariant, modifier = Modifier.size(17.dp),
            )
        }
    }
}

private class PreviewView(context: Context, private val service: ProjectionService) :
    SurfaceView(context), SurfaceHolder.Callback {
    private var surface: android.view.Surface? = null
    private var dragging = false
    private var lastX = 0f
    private var lastY = 0f

    init {
        holder.addCallback(this)
        contentDescription = "CarLife 画面与触控区域"
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        surface = holder.surface
        service.attachPreview(holder.surface)
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        cancelTouch()
        surface?.let(service::detachPreview)
        surface = null
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                dragging = send(event, MotionEvent.ACTION_DOWN)
                if (dragging) parent.requestDisallowInterceptTouchEvent(true)
                return dragging
            }
            MotionEvent.ACTION_MOVE -> if (dragging) send(event, MotionEvent.ACTION_MOVE)
            MotionEvent.ACTION_UP -> {
                if (!dragging) return false
                send(event, MotionEvent.ACTION_UP)
                dragging = false
                parent.requestDisallowInterceptTouchEvent(false)
                performClick()
                return true
            }
            MotionEvent.ACTION_CANCEL -> {
                cancelTouch()
                return true
            }
        }
        return dragging
    }

    override fun performClick(): Boolean = super.performClick()

    private fun send(event: MotionEvent, action: Int): Boolean {
        if (width <= 0 || height <= 0) return false
        lastX = (event.x / width).coerceIn(0f, 1f)
        lastY = (event.y / height).coerceIn(0f, 1f)
        return service.touch(action, lastX, lastY)
    }

    private fun cancelTouch() {
        if (dragging) {
            service.touch(MotionEvent.ACTION_UP, lastX, lastY)
            parent?.requestDisallowInterceptTouchEvent(false)
            dragging = false
        }
    }
}
