# Ninebot_4.3 Android 0.1.7 · OS 3.1.1 V22

开源免费 · AGPL-3.0。离线候选，尚未完成实车验证。主页设置 CarLife 目标最高 60 FPS，首帧兼容回退上限 30 FPS。动态主题与星环可分别选择 60 FPS，内置素材最高 24 FPS。实际显示取决于协商、传输及仪表负载。测试 APK 和旧版使用相同调试证书。

## 历史版本 0.1.6 · OS3 V17 离线候选

新增按可用区域请求 CarLife 画布、首帧补请求、静止帧解码输出和一次 848×480 兼容回退。只在已认证、仪表确认导航、绑定的九号 4.3 路由有心跳时请求电压。DIS 无有效值时尝试单电池位的变化读数。无实车验收，不要实车刷写。测试签名仅供本机测试。

Windows PowerShell 5.1 在项目根目录执行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\Test-Android.ps1 -Offline`。预览测试在首页选择本机车联组件后仅启动手机预览，检查画布协商和首个完整关键帧。

## 历史版本 0.1.4

仅供本机和离线测试。当前版本包含真实写入代码。请勿在实车上点击立即开始刷写或立即还原原厂。

以本机 Ninebot_4.3/App 为界面和 OTA 基线，CarLife、视频解码和 Wi-Fi Direct 源自上游 CarWithin 开源实现并适配多品牌本机车联组件。包名 `com.muom1ng.n3`。保留 AGPL-3.0 与第三方声明。未修改 iPhone 工程。

## 0.1.4 · Asuka V38 主题与升级

- 首页进入「自定义主题壁纸」，选择含 compiled/active.rfs 的 .nbtheme，或从相册制作 480×272 静态壁纸。支持预览、导出、推送和恢复内置主题。导出已导入的主题时保留整个原始包。
- 先解压外层下载包。只有 .nbtheme 是可导入主题，主题设计 Skill ZIP 和固件 BIN 均不能当作主题使用。主题文件上限 4 MiB，仪表资源上限 2 MiB。
- 主题传输需要仪表支持 TCP 16870。请停稳、结束投屏，连接仪表 Wi-Fi 或 Wi-Fi Direct 并保持应用在前台。主题推送与固件刷写互斥。若提交期间失联，先核对仪表当前主题，避免重复操作。
- 「仪表固件刷写」独立使用 TCP 16868，保留 V3 窗口确认、续传、校验和重启前检查，增加已知模拟器包拦截。不要将模拟器文件用于实车。
- [V38 候选包和主题设计 Skill](https://github.com/topangag/Ninebot_4.3/releases/tag/1.0.14) · [Android 0.1.4 预发布版](https://github.com/topangag/Ninebot_4.3/releases/tag/android-v0.1.4)

## 0.1.3 多品牌 CarLife 适配

新增对 **三星车联**、**小米 CarWith**、**vivo Jovi InCar** 的本机 CarLife 适配（保留 **OPPO Car+** 与独立 **百度 CarLife+** 回退支持）：

- **小米 CarWith**（`com.miui.carlink`）：支持 CarLife 4.1 协议协商、延后通道建链、官方 15 字段设备信息与固定分辨率声明。
- **vivo Jovi InCar**（`com.vivo.carlauncher` + `com.baidu.carlife.vivo`）：自动拉起无线连接引导并将连接等待超时放宽至 60 秒。
- **三星车联**（`com.samsung.android.carlink` + `com.baidu.carlife.samsung`）：支持三星车联入口拉起、60 秒连接等待，以及启动后 15 秒内视频通道重置自动重连。
- 首页「连接 → 本机车联组件」支持自动识别或手动切换已安装的本机车联组件。

## 0.1.2 电源保护

见《熄屏验证.md》。调试包使用独立的 `com.muom1ng.n3.debug` 包名。签名安装包不含调试探针。

## 刷写复核

停止使用旧版 0.1.0 刷写或还原。请参阅《刷写复核.md》。在原工作区可运行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\Verify-OTA.ps1` 复测真实文件与 TCP 本地回环。此命令不连接实车。

## 本地测试

安装签名 APK，在首页查看 Ninebot N3、星环刷新率、动态壁纸帧率和 CarLife 帧率。在「连接 → 本机车联组件」确认已识别对应品牌的车联组件，再进入「仪表投屏诊断 → 仅预览本机 CarLife」进行无仪表出画与触控验证。无仪表时等待首帧会超时。

固件页可从系统文件选择器分别导入 1945 OS 单分区还原包和定制包。不提供预置固件。选错槽应拒绝并保留已有文件。仅检查到最终确认页并取消，切勿确认写入。刷前全检会对已保存车辆发起认证和只读查询，并尝试本地 TCP 握手。若手机未接入自己的车辆网络，请只做离线检查。

## 构建与打包

Windows PowerShell 5.1 在此目录运行以下命令。脚本复制源文件到 ASCII 路径，规避本机 Gradle 在中文路径中加载测试类失败的问题。预期看到 `BUILD SUCCESSFUL` 和 APK 目录：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Test-Android.ps1 -Offline
```

生成发布产物（签名 APK、源码压缩包、SHA-256 校验与 Release 说明）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Package-0.1.3.ps1
```

其他机器请用 JDK 21、SDK 37、Gradle 9.4.1，配置 `JAVA_HOME` 和 `ANDROID_HOME`。首次构建去掉 `-Offline`。也可在新的纯英文路径解压后直接运行：

```powershell
.\gradlew.bat --no-configuration-cache assembleDebug testDebugUnitTest
```

Debug 包与交付版签名不同。请使用独立测试设备或独立包名，勿卸载含配对和固件库数据的版本。交付版使用独立本地签名，签名材料不随源码分发。

## 源码范围

- `MainActivity.kt`、`Firmware.kt` 为 Compose 首页、车联组件选择与刷写界面。`ProjectionService.kt` 管理前台会话、投屏、触控、多品牌连接超时与三星自动重连。
- `LocalCarLifeHost.kt` 与 `vendor/carlife/CarLifeLink.java` 管理三星、小米、vivo、OPPO 及独立百度 CarLife+ 的检测、拉起与协议握手（含小米 4.1 延后通道）。
- `NinebotVehicleBle.kt`、`NinebotBleProtocol.kt` 管理发现、密钥认证和仪表唤醒。`Asuka.kt` 与 `MirrorSession.java` 处理设置帧、回执、性能采样和 JPEG 输出。
- `TftController.kt` 负责私有固件库、Wi-Fi 路由、日志及任务。`TftTransfer.kt` 负责 OTA 状态机，测试见 `TftTransferTest.kt`。
- `app/src/main/cpp/N3Container.c` 与 iPhone 同文件，`inspect.c` 为 JNI 包装。`app/src/main/jniLibs` 含四种 ABI 已编译库，Gradle 可直接打包。若修改 C 代码，需 Windows Android NDK 和原项目私有容器配置，执行 `build-native.ps1 -Reader` 指向本地 `container_reader.py`。私有配置未打包，单独解压可构建 APK，但无法脱离该配置重新生成原生库。

## 适配限制

本版覆盖当前 iPhone 主页面的核心操作。Android 采用 CarLife 与 Wi-Fi Direct。热点助手可复制已读取的 SSID、打开系统 Wi-Fi，不能读取 iPhone 钥匙串密码。日志通过 Android 系统分享文本。独立雷达、头盔提示音、车把按键自定义、iOS 快捷指令和仪表模拟器未完整移植。三星、小米、vivo 适配已通过电脑端构建与单元测试，尚待各机型真机与实车验证。
