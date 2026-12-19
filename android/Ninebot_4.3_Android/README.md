# Ninebot_4.3 Android 0.1.2

仅供本机和离线测试。当前版本包含真实写入代码。请勿在实车上点击立即开始刷写或立即还原原厂。

以本机 Ninebot_4.3/App 为界面和 OTA 基线，CarLife、视频解码和 Wi-Fi Direct 取自 xmz28/CarWithin 的 android-v1.0.7 源码，提交 7a871cf5541b8dbbb03f260cc1754fdbb0434ff7。包名 com.muom1ng.n3。保留 AGPL-3.0 与第三方声明。未修改 iPhone 工程。

## 0.1.2 电源保护

见《熄屏验证.md》。调试包使用独立的 com.muom1ng.n3.debug 包名。签名安装包不含调试探针。

## 刷写复核

停止使用旧版 0.1.0 刷写或还原。请参阅《刷写复核.md》。在原工作区可运行 pwsh -NoProfile -File .\Verify-OTA.ps1 复测真实文件与 TCP 本地回环。此命令不连接实车。

## 本地测试

安装签名 APK，在首页查看 Ninebot N3、星环刷新率、动态壁纸帧率和 CarLife 帧率。选择仪表投屏诊断，再选仅预览本机 CarLife。手机需有兼容车联组件，自动打开针对 OPPO Car+。模拟器无此组件，可测试首页、设置和离线固件库。无仪表时等待首帧会超时。

固件页可从系统文件选择器分别导入 1945 OS 单分区还原包和定制包。不提供预置固件。选错槽应拒绝并保留已有文件。仅检查到最终确认页并取消，切勿确认写入。刷前全检会对已保存车辆发起认证和只读查询，并尝试本地 TCP 握手。若手机未接入自己的车辆网络，请只做离线检查。

## 构建

Windows 本机可在此目录运行以下命令。脚本复制源文件到 ASCII 路径，规避本机 Gradle 在中文路径中加载测试类失败的问题。预期看到 BUILD SUCCESSFUL 和 APK 目录。

    pwsh -NoProfile -File .\Test-Android.ps1 -Offline

其他机器请用 JDK 21、SDK 37、Gradle 9.4.1，配置 JAVA_HOME 和 ANDROID_HOME。首次构建去掉 -Offline。也可在新的纯英文路径解压后直接运行以下命令。

    .\gradlew.bat --no-configuration-cache assembleDebug testDebugUnitTest

Debug 包与交付版签名不同。请使用独立测试设备或独立包名，勿卸载含配对和固件库数据的版本。交付版使用独立本地签名，签名材料不随源码分发。

## 源码范围

- MainActivity.kt、Firmware.kt 为 Compose 首页与刷写界面。ProjectionService.kt 管理前台会话、投屏、触控与生命周期。
- NinebotVehicleBle.kt、NinebotBleProtocol.kt 管理发现、密钥认证和仪表唤醒。Asuka.kt 与 MirrorSession.java 处理设置帧、回执、性能采样和 JPEG 输出。
- TftController.kt 负责私有固件库、Wi-Fi 路由、日志及任务。TftTransfer.kt 负责 OTA 状态机，测试见 TftTransferTest.kt。
- app/src/main/cpp/N3Container.c 与 iPhone 同文件，inspect.c 为 JNI 包装。app/src/main/jniLibs 含四种 ABI 已编译库，Gradle 可直接打包。若修改 C 代码，需 Windows Android NDK 和原项目私有容器配置，执行 build-native.ps1 -Reader 指向本地 container_reader.py。私有配置未打包，单独解压可构建 APK，但无法脱离该配置重新生成原生库。

## 适配限制

本版覆盖当前 iPhone 主页面的核心操作。Android 采用 CarLife 与 Wi-Fi Direct。热点助手可复制已读取的 SSID、打开系统 Wi-Fi，不能读取 iPhone 钥匙串密码。日志通过 Android 系统分享文本。独立雷达、头盔提示音、车把按键自定义、iOS 快捷指令和仪表模拟器未完整移植。未验证九号官方 App 共存，未取得实车发布结论。


