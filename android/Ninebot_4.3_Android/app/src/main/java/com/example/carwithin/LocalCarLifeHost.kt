package com.example.carwithin

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager

internal enum class LocalCarLifeHost(
    val title: String,
    private val packageName: String,
    val protocolMinor: Int = 0,
    val defersChannels: Boolean = false,
    val officialDeviceInfo: Boolean = false,
    val connectTimeoutMs: Long = 45_000L,
) {
    OPPO("OPPO Car+", "com.oplus.ocar"),
    XIAOMI("小米 CarWith", "com.miui.carlink", protocolMinor = 1, defersChannels = true, officialDeviceInfo = true),
    VIVO_JOVI("vivo Jovi InCar", "com.vivo.carlauncher", connectTimeoutMs = 60_000L),
    SAMSUNG("三星车联", "com.samsung.android.carlink", connectTimeoutMs = 60_000L),
    BAIDU_CARLIFE("百度 CarLife+", "com.baidu.carlife");

    fun shouldRetryStarterRestart(manufacturer: String?): Boolean =
        this == SAMSUNG || (this == BAIDU_CARLIFE && manufacturer.equals("samsung", ignoreCase = true))

    fun launch(activity: Activity, log: (String) -> Unit) {
        fun open(intent: Intent?) = intent != null && runCatching { activity.startActivity(intent) }.isSuccess
        fun action(name: String, pkg: String = packageName) = open(Intent(name).setPackage(pkg))
        fun component(name: String, pkg: String = packageName) = open(Intent().setComponent(ComponentName(pkg, name)))
        fun menu(pkg: String = packageName) = open(activity.packageManager.getLaunchIntentForPackage(pkg))

        when (this) {
            OPPO -> {
                if (component("com.oplus.ocar.CarlifeActivity")) return
                if (menu()) log("已打开 OPPO Car+，请进入 CarLife 连接界面")
                else log("请手动打开 OPPO Car+ 的 CarLife 连接界面")
            }
            XIAOMI -> {
                val opened = component("com.miui.carlink.castfwk.usb.CarlifeAdbActivity") ||
                    action("miui.intent.action.UCAR_CONNECT_SETTINGS") ||
                    component("com.carwith.launcher.settings.phone.UCarScreenSettingsActivity") ||
                    menu()
                if (opened) {
                    log("已打开小米 CarWith，请进入百度 CarLife 无线连接")
                } else {
                    log("请手动打开小米 CarWith 的百度 CarLife 无线连接")
                }
            }
            VIVO_JOVI -> {
                val opened = action("vivo.carlauncher.intent.action.CARLIFE_WLAN") ||
                    component("com.vivo.connectguide.activity.connect.CarLifeWlanConnectActivity") ||
                    action("vivo.carlauncher.intent.action.WIRELESS_CONNECT_GUIDE") ||
                    menu()
                if (opened) {
                    log("已打开 vivo Jovi InCar，请连接蓝牙设备并点击「开始连接」")
                } else {
                    log("请在 vivo 智能车载中手动打开无线连接")
                }
            }
            SAMSUNG -> {
                val opened = menu() ||
                    component("com.baidu.carlife.CarlifeActivity", SAMSUNG_CARLIFE_PACKAGE) ||
                    menu(SAMSUNG_CARLIFE_PACKAGE)
                if (opened) {
                    log("已打开三星车联，请进入「百度 CarLife+ → 无线连接」")
                } else {
                    log("请手动打开系统「三星车联 → 百度 CarLife+ → 无线连接」")
                }
            }
            BAIDU_CARLIFE -> {
                if (component("com.baidu.carlife.CarlifeActivity") || menu()) {
                    log("已打开百度 CarLife+，等待本机连接")
                } else {
                    log("请手动打开百度 CarLife+，再返回应用")
                }
            }
        }
    }

    companion object {
        private const val VIVO_CARLIFE_PACKAGE = "com.baidu.carlife.vivo"
        private const val SAMSUNG_CARLIFE_PACKAGE = "com.baidu.carlife.samsung"

        @Suppress("DEPRECATION")
        fun installed(activity: Activity): List<LocalCarLifeHost> = installed { name ->
            try {
                activity.packageManager.getPackageInfo(name, 0)
                true
            } catch (_: PackageManager.NameNotFoundException) {
                false
            }
        }

        fun installed(hasPackage: (String) -> Boolean): List<LocalCarLifeHost> = entries.filter { host ->
            hasPackage(host.packageName) && when (host) {
                VIVO_JOVI -> hasPackage(VIVO_CARLIFE_PACKAGE)
                SAMSUNG -> hasPackage(SAMSUNG_CARLIFE_PACKAGE)
                else -> true
            }
        }

        fun resolve(preferred: LocalCarLifeHost?, available: List<LocalCarLifeHost>): LocalCarLifeHost? =
            preferred?.takeIf { it in available } ?: available.firstOrNull()
    }
}
