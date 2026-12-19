# Ninebot_4.3

面向九号 N3 4.3 英寸仪表的手机配套应用完整源码，包含 **iOS（iPhone）版** 与 **Android（安卓）版**，提供 CarPlay / CarLife 投屏（正在适配）、车辆蓝牙配对以及 **TFT 固件刷写（OTA）工具模块**。

- **iOS / iPhone 版**：位于仓库根目录，Release 标签为 `1.0.x`（`.ipa`）
- **Android / 安卓版**：位于 [`android/`](android/) 目录，Release 标签为 `android-v0.1.x`（`.apk`）

**MuoM1ng** · [抖音主页](https://www.douyin.com/user/MS4wLjABAAAA6FPt66V9QtKKYDpyu9GQuFowq9ngsZvLzkcKiFVJwFHjlJFLAc7USgD0J9qf-D7Y?from_tab_name=main)

> **说明**：本仓库包含完整的刷固件功能源码（iOS：`NinebotTftOtaClient`、`NinebotTftOtaViewController`、`NinebotTftOtaSessionLogger`、`N3Container.c`、`ikcp.c`/`ikcp.h`；Android：`android/Ninebot_4.3_Android`）

## 在 iPhone 上构建

在安装 Xcode 26 和 XcodeGen 的 Mac 上，从仓库根目录运行：

```sh
xcodegen generate
open Ninebot_4.3.xcodeproj
```

在 Signing & Capabilities 选择自己的开发团队和可用的 Bundle ID，确认启用 Access WiFi Information。连接 iPhone（iOS 16 或更新版本）并运行应用。

## 刷写固件须知
固件位于仓库/assets目录下，三个大小较小的为定制（两个ASUKA）与恢复（Stock）固件包，可配合手机软件进行刷写，大小较大的为原版全量固件包（不建议刷写！里面包含BL和BLE的底层，有风险，作者没试过刷写原版固件包！）
固件亲测在N3 85 2026版上有效，可随意刷入定制固件或刷回原版固件，一切刷写固件行为概不负责。

## 贡献与上游仓库

- **MuoM1ng**：Ninebot_4.3 定制与维护（九号 N3 4.3 寸专属适配、动态壁纸、雷达与 HMI 重构）
- **CBX** ：感谢作为安卓版和Mz130的测试人员
- **xmz28**：上游项目 [CarWithin](https://github.com/xmz28/CarWithin) 原作者（TDSCarKit 原生 iOS CarPlay 无线接收框架与底层协议栈）。完分感谢，本项目复用了作者的代码。：）
- **ChaoFro** 感谢M95C固件贡献
- 上游社区贡献者：**Margele**、**ZaNgVVB**、**chang797**

上游与参考项目：NinebotDash、[CarWithin](https://github.com/xmz28/CarWithin)、ninebotdebug。沿用 [AGPL-3.0](LICENSE)，第三方组件声明见 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)、LICENSES 和各组件目录。
Ninebot 相关名称、协议和固件仍归各自权利人所有。
## 免责声明

- 本仓库内容仅用于个人学习、研究与**自有设备**的固件备份/恢复。
- 仓库内固件的著作权及其他知识产权归原权利人（九号公司）所有，本仓库仅作个人留档，不主张任何权利。
- 请勿将本仓库内容用于商业用途、二次分发或任何不当用途。因下载、刷写或使用这些文件造成的设备损坏、数据丢失或其他损失，由使用者自行承担，仓库作者不承担任何责任。
- 若权利人认为本仓库内容侵犯了您的权益，请通过 Issue 或 [2798090162@qq.com] 联系，核实后会尽快删除相关内容。
