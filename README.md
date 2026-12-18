# Ninebot_4.3

面向九号 N3 4.3 英寸仪表的 iPhone 配套应用，提供 CarPlay 投屏、车辆蓝牙配对、车把按键控制和雷达提示。

**MuoM1ng** · [抖音主页](https://www.douyin.com/user/MS4wLjABAAAA6FPt66V9QtKKYDpyu9GQuFowq9ngsZvLzkcKiFVJwFHjlJFLAc7USgD0J9qf-D7Y?from_tab_name=main)

## 在 iPhone 上检查

在安装 Xcode 26 和 XcodeGen 的 Mac 上，从仓库根目录运行

```sh
xcodegen generate
open Ninebot_4.3.xcodeproj
```

在 Signing & Capabilities 选择自己的开发团队和可用的 Bundle ID，确认启用 Access WiFi Information。连接 iPhone（iOS 16 或更新版本）并运行应用。首页应显示 Ninebot_4.3，拉到底部点击 MuoM1ng 可打开抖音主页。

## 投屏证书

仓库的 [Certificates](Certificates) 目录包含 V23 使用的证书链 `certificate.p7b` 和配件证书 `leaf.cer`。首次从仓库构建时，将与证书匹配的私钥放在仓库根目录下的 `.local/private.x963`，然后运行 `xcodegen generate`。在 Xcode 的 Copy Bundle Resources 中可检查这三个文件。缺少私钥时仍可检查界面，无法仅凭两份证书完成首次配件认证。

本地构建会把私钥打包进应用，请勿分发该安装包或提交私钥。车主认证信息另在手机端导入。证书不属于源码许可证的授权范围。

本仓库仅包含手机应用源码和资源。当前版本尚未完成真车投屏、重连、车把按键及与九号官方 App 共存验证。

## 来源与许可

本版由 MuoM1ng 基于 [CarWithin](https://github.com/xmz28/CarWithin) 的 iOS 源码修改，整体项目参考 NinebotDash、CarWithin 和 ninebotdebug。感谢 xmz28 及原项目贡献者。

2026-12-18 调整应用名称和首页署名，精简为 N3 4.3 英寸手机端版本。沿用 [AGPL-3.0](LICENSE)，第三方组件声明见 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)、LICENSES 和各组件目录。
