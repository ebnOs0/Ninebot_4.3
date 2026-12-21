# Ninebot N3 自定义主题 `.nbtheme` 独立技能包（`nbtheme-creator-pack`）

将整个 `nbtheme-creator-pack` 文件夹直接发给别人，对方只要放进支持 Skills 的 AI 工具里（或在对话中把整个文件夹交给 AI），即可直接制作、编译、校验并推送九号 4.3 寸（`480×272`）自定义仪表主题。

## 目录结构

```text
nbtheme-creator-pack/
├── SKILL.md                          # AI 技能主指令（壁纸规格 / 布局规则 / 编译校验流程）
├── README.md                         # 使用说明（人类 & AI 快速上手）
├── references/
│   ├── format-spec.md                # .nbtheme / theme.bin / active.rfs 二进制与 JSON 完整规范（OS3 V20/OS3.1）
│   ├── hw-render-guide.md            # ArtInChip D13x 硬件加速指南（60 FPS / VE 零解码复用 / DE 翻页 / GE2D 安全封装）
│   ├── local-assets.md               # 仪表本地已内置资源清单（示廓灯/远近光/转向灯/故障/档位/数字）
│   └── theme_format.h                # 与固件逐字节一致的 C 头文件
├── scripts/                          # 纯 Python 3 标准库（零第三方依赖）
│   ├── theme_compiler.py             # theme.json -> active.rfs / .nbtheme / theme.bin 编译器
│   ├── validate_nbtheme.py           # .nbtheme / theme.json / theme.bin / active.rfs 合法性校验器（含 VE 复用与开机动画校验）
│   └── push_theme.py                 # TCP 16870 无线热推送客户端
└── assets/
    └── examples/
        ├── minimal_theme.json        # 最小可运行示例（含电量条、远光自动显隐、左右转向闪烁）
        └── os31_60fps_boot_theme.json # OS3.1 60 FPS VE 零解码 ROI 复用 + 自定义开机动画示例
```

## 给别人直接用 AI 运行的两种方式

1. **支持 Skills 的 AI 工具**（Gemini / Claude Code / Codex / Cursor 等）：
   将本文件夹放入对应的 skills 目录，确保文件夹名为 `nbtheme-creator`（保留里面的 `SKILL.md`、`references/`、`scripts/`、`assets/`）。
2. **任意对话型 AI / 本地 Agent**：
   直接把本文件夹上传或挂载给 AI，然后复制下面的提示词发给它：

```text
请先完整阅读 nbtheme-creator-pack/SKILL.md、references/format-spec.md 和 references/local-assets.md，
帮我创建一个九号 4.3 寸仪表自定义主题（.nbtheme），需求如下：
- 壁纸风格：[填写静态图 / 动态视频 / 暗黑极简 / 你的图片路径]
- 保留原厂顶部安全灯栏（keep_stock_safety_bar = true）
- 远光/近光/转向灯等开关量默认隐藏（visible = false），开启时显示或闪烁
完成后用 scripts/theme_compiler.py 编译出 active.rfs，并用 scripts/validate_nbtheme.py 校验到 0 个 [ERROR]。
```

## 常用本地命令（仅需 Python 3）

```powershell
# 1. 自测编译器 / 校验器 / 推送协议
python scripts/theme_compiler.py --self-test
python scripts/validate_nbtheme.py --self-test
python scripts/push_theme.py --self-test

# 2. 校验你的主题文件（支持 .nbtheme / .rfs / .bin / .json）
python scripts/validate_nbtheme.py 你的主题.nbtheme

# 3. 编译示例主题为 active.rfs
python scripts/theme_compiler.py assets/examples/minimal_theme.json out_active.rfs

# 4. 无线热推送到仪表（连接仪表 Wi-Fi 后）
python scripts/push_theme.py --host 192.168.100.1 --push out_active.rfs
```

## 车机端切换说明（Asuka OS3 V20 / OS3.1.1）

支持 **60 FPS** 动画（`anim_roi` 命中 ArtInChip D13x **VE 零解码复用池**可零解码 60 帧，上限 60 帧 / 196,608 px）及可选自定义开机动画（`boot/000.jpg..059.jpg`），并 100% 向下兼容旧版主题与旧版 App。推送后主题保存在 `/data/themes/active.rfs`（断电保留）。在仪表 **设置 → 主题壁纸 → 壁纸模式** 中可随时在内置模式与 **`CUSTOM THEME`** 之间切换，切回内置主题不会删除已导入的自定义主题。
