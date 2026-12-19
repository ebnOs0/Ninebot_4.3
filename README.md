# Ninebot_4.3

> **[iOS 1.0.14 Build 54 与 Asuka V38 预发布版](https://github.com/topangag/Ninebot_4.3/releases/tag/1.0.14)** 适用于 N3 4.3 英寸 1945 基线。仅通过电脑测试，尚未完成实车升级、回滚及官方 App 兼容性验证。下文历史车型测试结果不涵盖 V38。
>
> [Android 0.1.4 预发布版](https://github.com/topangag/Ninebot_4.3/releases/tag/android-v0.1.4) 支持 V38 自定义主题导入、预览、导出及无线推送，尚未通过真机和实车验收。
>
> [固件源码和验证说明](firmware/V38/) · [自定义主题设计 Skill](skills/nbtheme-creator-pack/SKILL.md) · [下载 Skill ZIP](https://github.com/topangag/Ninebot_4.3/releases/download/1.0.14/nbtheme-creator-pack.zip)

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
固件位于仓库/assets目录下，较小的文件为定制（ASUKA）与恢复（Stock）固件包，可配合手机软件进行刷写，大小较大的为原版全量固件包（不建议刷写！里面包含BL和BLE的底层，有风险，作者没试过刷写原版固件包！）
历史版本的实测结果仅适用于当时的车型和版本。刷写前请核对目标、版本及恢复条件。

## 支持状态
### 车型适配情况（九号 4.3 英寸全彩屏）

> 状态说明：`✅` 已实车验证 ·  `⚠️` 部分适配 / 待复测 · `⏳` 待实车验证（欢迎提交实车测试反馈）

| 车型 | 安卓 (Android) | iOS |
| :--- | :--- | :--- |
| **N3 85 2026** | ✅ 已实车验证 | ✅ 已实测（CarPlay 投屏、定制固件刷写与原厂还原） |
| **N3 70 2026** | ✅ 已实车验证 | ✅ 已实车验证 |
| **Mz1 / Mz1 30** | ✅ 已实车验证 | ✅ 已实车验证 |
| **N1 70 / N1 85（含联名款）** | ⏳ 待实车验证 | ⏳ 待实车验证 |
| **M1 100（含闪骑版）** | ✅ 已实车验证 | ✅ 已实车验证 |
| **Q3 70** | ⏳ 待实车验证 | ⏳ 待实车验证 |
| **Qz1 60** | ⏳ 待实车验证 | ⏳ 待实车验证 |
| **Qz3 30** | ⏳ 待实车验证 | ⏳ 待实车验证 |
| **QL 系列（QL 家庭版 / QL 85 / QL 85c）** | ⏳ 待实车验证 | ⏳ 待实车验证 |
| **V70** | ⏳ 待实车验证 | ⏳ 待实车验证 |
| **A2 60 / A2 90（含联名款）** | ✅ 已实车验证 | ✅ 已实车验证 |
| **M95C（改装 4.3 寸彩屏）** | ⏳ 待实车验证 | ⚠️ 已有社区固件，待补全投屏验证 |

> 注：以上仅收录 4.3 英寸彩屏车型，5 英寸屏车型（如 `Mz3 30`、`Fz5 110`、`Fz2 90`、`M95c+ MK2`、`M3 95c MAX` 等）不在本仓库适配范围内。

## 贡献与上游仓库

- **MuoM1ng**：Ninebot_4.3 定制与维护（九号 N3 4.3 寸专属适配、动态壁纸、雷达与 HMI 重构）
- **CBX** ：感谢作为安卓版和Mz130的测试人员
- **xmz28**：上游项目 [CarWithin](https://github.com/xmz28/CarWithin) 原作者（TDSCarKit 原生 iOS CarPlay 无线接收框架与底层协议栈）。完分感谢，本项目复用了作者的代码。：）
- **ChaoFro** 感谢M95C固件贡献
- **感谢Steam Wallpaper创意工坊的蓝某灵** 借用了您的壁纸作为主题，如有侵权，请联系我删除。作者Steam主页：https://steamcommunity.com/profiles/76561198984749905
- 上游社区贡献者：**Margele**、**ZaNgVVB**、**chang797**

上游与参考项目：NinebotDash、[CarWithin](https://github.com/xmz28/CarWithin)、ninebotdebug。沿用 [AGPL-3.0](LICENSE)，第三方组件声明见 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)、LICENSES 和各组件目录。
Ninebot 相关名称、协议和固件仍归各自权利人所有。
## 免责声明

- 本仓库内容仅用于个人学习、研究与**自有设备**的固件备份/恢复。
- 仓库内固件的著作权及其他知识产权归原权利人（九号公司）所有，本仓库仅作个人留档，不主张任何权利。
- 请勿将本仓库内容用于商业用途、二次分发或任何不当用途。因下载、刷写或使用这些文件造成的设备损坏、数据丢失或其他损失，由使用者自行承担，仓库作者不承担任何责任。
- 若权利人认为本仓库内容侵犯了您的权益，请通过 Issue 或 [2798090162@qq.com] 联系，核实后会尽快删除相关内容。
