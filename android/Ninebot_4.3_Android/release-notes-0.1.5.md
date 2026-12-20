## Ninebot_4.3 Android 0.1.5 (versionCode 8)

### 更新内容
- **解锁 45 / 60 FPS 投屏帧率**：解除 `StreamProfile` 30 FPS 上限校验，完整支持 10 / 15 / 20 / 25 / 30 / 45 / 60 FPS 投屏（配合 Asuka OS 3 V16）。
- **防黑带与防 48 KB 缓冲溢出**：为 4.3 寸 JPEG/RTP 投屏新增自适应体积护栏（≥ 45 FPS 控在 16 KB 以内，≥ 30 FPS 控在 22 KB 以内，硬上限 44 KB < 1945 原厂 48 KB 缓冲），并在每 6 个 UDP 包后加入 80 μs 微节流，防止冲爆车机 Wi-Fi 接收环。
- **完整支持 Asuka OS 3 V11–V16 性能遥测**：`Asuka` 性能面板新增 60 FPS 壁纸目标校验与 32 字节投屏详情包解析（投屏取帧/提交 FPS、冲突、黑带暂缓、重复、显存不足、复制/界面峰值耗时）。
- **OTA 模拟器禁刷保护同步**：将 OS3 V1–V16 全部 QEMU 模拟器内部 SHA-256 纳入 `simulatorHashes` 黑名单。
- 保留 0.1.4 的全部能力（V38 自定义主题无线传输、Wi-Fi 路由锁定、多品牌车联组件支持、离线安全 OTA 刷写与原厂 1945 一键还原）。

### 校验与测试
- 离线单元测试：{{TEST_COUNT}} 项全部通过
- `Ninebot_4.3-Android-0.1.5.apk` SHA-256：`{{APK_SHA256}}`
- `Ninebot_4.3-Android-0.1.5-Source.zip` SHA-256：`{{ZIP_SHA256}}`
