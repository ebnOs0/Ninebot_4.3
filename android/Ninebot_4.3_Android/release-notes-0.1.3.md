## Ninebot_4.3 Android · MuoM1ng（安卓版）

适用于 Android 8.0（API 26）及以上的安卓手机，版本 `0.1.3`（`versionCode 6`，包名 `com.muom1ng.n3`）。本版本为 **Android 独立客户端**，与 iOS/iPhone 版（`1.0.x` / `.ipa`）相互独立。

### 附件说明
- `Ninebot_4.3-Android-0.1.3.apk`：已签名安卓安装包，可直接安装。
- `Ninebot_4.3-Android-0.1.3-Source.zip`：0.1.3 对应完整源码归档（不含签名密钥与私有容器配置）。
- `SHA256.txt`：安装包与源码归档校验和。

### 0.1.3 更新内容
- **多品牌本机 CarLife 投屏适配（三星、小米、vivo）**：
  - **小米 CarWith**（`com.miui.carlink`）：支持 CarLife 4.1 协议协商、延后开启视频/数据通道、官方 15 字段设备信息与固定分辨率能力声明，避免建链死锁与画布比例异常。
  - **vivo Jovi InCar**（`com.vivo.carlauncher` + `com.baidu.carlife.vivo`）：自动拉起无线连接引导页，连接等待超时放宽至 60 秒。
  - **三星车联**（`com.samsung.android.carlink` + `com.baidu.carlife.samsung`）：支持三星车联入口拉起、60 秒连接等待，并在启动后 15 秒内遇到三星侧视频通道重置时自动重连一次。
  - 保留原有 **OPPO Car+** 与独立 **百度 CarLife+** 回退支持。
- **本机车联组件选择**：首页「连接 → 本机车联组件」支持自动识别或手动指定已安装的本机车联组件。
- **4.3 寸仪表固件刷写与原厂 1945 OS 还原**：延续 0.1.2 的离线固件库、分区安全校验、电源/Wi-Fi 锁保护与 Wi-Fi 路由绑定。

### 验证状态
- 电脑端编译构建与 {{TEST_COUNT}} 项单元测试（含多品牌宿主识别与小米延后通道握手回归）全部通过。
- 三星、小米、vivo 实机与实车投屏欢迎反馈测试结果（如遇异常可导出「仪表投屏诊断 → 运行日志」提交 Issue）。

### 校验和（SHA-256）
- `Ninebot_4.3-Android-0.1.3.apk`：`{{APK_SHA256}}`
- `Ninebot_4.3-Android-0.1.3-Source.zip`：`{{ZIP_SHA256}}`
