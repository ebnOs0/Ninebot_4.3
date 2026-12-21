---
name: nbtheme-creator
description: Create, compile, inspect, validate, and push Ninebot N3 4.3-inch (480x272) custom dashboard themes (.nbtheme, theme.json, theme.bin, active.rfs) for Asuka OS3 V20/OS3.1, including custom boot animations, 60 FPS wallpapers, VE/DE-VI/GE2D low-LVGL hardware rendering optimization, and full backward compatibility with legacy apps and themes.
---

# nbtheme-creator (Asuka OS3 V20 / OS3.1 Edition)

Create high-freedom, cross-platform `.nbtheme` custom theme packages and vehicle-ready `active.rfs` binaries for the 4.3-inch (`480x272` RGB565) Ninebot N3 dashboard running ArtInChip D13x (`RV32IMAFC`, 8 MiB PSRAM, 1.5 MiB CMA, 1 MiB LVGL image cache).

## Capabilities

- **High-freedom custom wallpapers up to 60 FPS**: `solid`, `static_full`, `anim_full` (`1..60 FPS`, up to 120 frames), and `anim_roi` (`1..60 FPS`, up to 120 frames, with **VE Zero-Decode Cache Reuse** for silky 60 FPS at near-zero CPU).
- **Custom boot animation (`boot_animation`)**: Optional `boot/000.jpg .. boot/059.jpg` (`1..60` frames at `15 / 20 / 24 / 30 FPS`, 2.0–4.0 s), **100% backward compatible** with legacy `.nbtheme` packages and legacy apps. Runs strictly post-boot in upper UI curtain — zero impact on low-level SPL/RT-Thread/VCU/OTA boot stability.
- **VE / DE VI / GE2D hardware acceleration & minimal LVGL load**: See `./references/hw-render-guide.md` for exact verified 1945 hardware rendering paths, ROI zero-decode budgets, DE VI 2×CMA Ping-Pong, GE2D real-vehicle safety rules, and LVGL dirty-rect minimization.
- **Full-freedom HUD widgets & data bindings (`TPROP_*` `0..30`)**: Freely position speed, gear, SOC, range, power, regen, clock, lamps, radar, faults, **battery voltage** (`voltage_dv`, auto-hides default Home voltage), **single-ride trip stats** (`trip_km10`, `trip_min`), **compact nav** (`nav_dir`), and **music status** (`music_on`).

## Hard Limits & Real-Vehicle Safety Constraints

Always enforce these hard limits (checked by firmware `theme_loader.h` and `scripts/validate_nbtheme.py`):

| Resource | Hard Limit | Recommended for Real Vehicle |
| --- | --- | --- |
| Vehicle `active.rfs` | `<= 2.0 MiB` (`2,097,152 B`) | `<= 1.4 MiB` (fast 2–5 s Wi-Fi push) |
| Cross-platform `.nbtheme` ZIP | `<= 4.0 MiB` (`4,194,304 B`) | `<= 3.0 MiB` |
| Static `bg/000.jpg` or `bg/base.jpg` | `<= 64 KiB` (`65,536 B`) | `20–45 KiB`, baseline JFIF SOF0 |
| Animated `bg/NNN.jpg` (`000..119`) | `<= 28 KiB` each, max `120` frames, `1..60 FPS` | `8–20 KiB`, baseline SOF0 4:2:0 |
| Boot anim `boot/NNN.jpg` (`000..059`) | `<= 28 KiB` each, max `60` frames, `15/20/24/30 FPS` | `12–22 KiB`, `30–45` frames @ `15/20 FPS` |
| Widget PNG `a/000.png .. a/254.png` | `<= 16 KiB` each, max `255` assets | Compact indexed/RGBA PNG, tight crop |
| Widgets / Rules / Palette | `<= 48` widgets, `<= 96` rules, `<= 7` palette colors | Keep active moving widgets minimal |
| Digits pool | `<= 32` total simultaneous digit image slots | Reuse built-in `s2`/`s3` style sizing |

- **Partition isolation**: Custom themes ONLY write `/data/themes/active.rfs` (mounted read-only on LVGL drive `U:`). Never touch BL, BLE, recovery slot, `/data/romfs/default.rfs`, or `/data/asuka/asuka_os26.rfs`.
- **Legacy compatibility**: Keep `version == 1`. When `boot_animation` is omitted, `THFLAG_CUSTOM_BOOT (0x04)` is `0` and `reserved0` is `0` — 100% readable by older firmware and older apps, and older apps can push legacy `.nbtheme` packages to OS3 V20/OS3.1 firmware seamlessly.

---

## Workflow

### Step 1: Choose Wallpaper Mode (Maximizing Freedom + Minimizing CPU/LVGL Load)

Pick `background.mode` in `theme.json`:

1. **`anim_roi` with VE Zero-Decode Reuse Pool (RECOMMENDED FOR 60 FPS)**:
   - Static `480x272` full background `bg/base.jpg` (`<= 64 KiB`) + animated ROI tiles `bg/000.jpg .. bg/NNN.jpg` at `background.roi: [x, y, w, h]`.
   - **OS3.1 VE Zero-Decode Golden Rule**: When ALL 4 conditions hold:
     1. `bg_mode == "anim_roi"`
     2. `frame_count <= 60`
     3. `w % 16 == 0` AND `h % 16 == 0` (exact 16×16 MCU alignment for ArtInChip D13x VE)
     4. `w * h * frame_count <= 196,608` pixels (OS3.1 doubled pool; V20/V41 pool is `<= 98,304 px` and `<= 32` frames)
     5. Every tile is **Baseline JFIF SOF0 (`0xFFC0`), 8-bit, 3-component YUV 4:2:0** (no progressive `0xFFC2`, no EXIF bloat)
   - **Result**: Firmware sets `reuse_tiles = 1`. After loop 1, all decoded tiles remain pinned in the 1 MiB CMA cache -> **0 VE decodes/sec, 0 Flash reads/sec, silky 60 FPS with minimal CPU & LVGL work!**
   - Golden 60 FPS ROI recipes (`w * h * frames <= 196,608`):
     - `128x96` × `16` frames = `196,608 px` (30–60 FPS)
     - `112x96` × `18` frames = `193,536 px` (30–60 FPS)
     - `96x64` × `32` frames = `196,608 px` (60 FPS ultra-smooth loop)
     - `64x64` × `48` frames = `196,608 px` (60 FPS 0.8 s loop)
     - Legacy V20/V41 compatible (`<= 98,304 px`, `<= 32` frames): `96x64` × `16` frames = `98,304 px`, or `80x64` × `19` frames = `97,280 px`.
2. **`anim_full` (Full-Screen 480x272 Video Wallpaper, 1..60 FPS)**:
   - Sequential `480x272` baseline JFIF JPEGs `bg/000.jpg .. bg/NNN.jpg` (`<= 28 KiB` each, max 120 frames).
   - Firmware decodes each frame via **ArtInChip D13x VE hardware JPEG decoder** and immediately evicts the previous frame (`lv_image_cache_drop`) so CMA stays flat.
   - Because `480x272` full-screen JPEG streaming is bounded by Flash read + VE decode bandwidth + `2.0 MiB` `active.rfs` cap, use `15–30 FPS` for 2–4 s loops, or `45–60 FPS` for crisp 1–2 s loops (`60 frames × 22 KiB ≈ 1.32 MiB`).
3. **`static_full` (Single 480x272 Wallpaper)**:
   - Single `bg/000.jpg` (`<= 64 KiB`), zero per-frame background redraw. Maximum room for custom boot animation (`~1.8 MiB` available for `boot/*.jpg`!).
4. **`solid` (Pure Color Canvas)**:
   - `background.color: "#0A0F1A"`. Zero JPEG overhead; ideal for ultra-minimal vector/box/bar themes.

### Step 2: Optional Custom Boot Animation (`boot_animation`)

Add an optional `"boot_animation"` block to `theme.json`:

```json
"boot_animation": {
  "fps": 20,
  "frame_count": 40
}
```

- Supported `fps` values: `15`, `20`, `24`, `30` (2-bit tier in `reserved0[7:6]`).
- Supported `frame_count`: `1..60` (6-bit count in `reserved0[5:0]`).
- Place frames at `boot/000.jpg .. boot/NNN.jpg` (`480x272` Baseline JFIF SOF0 4:2:0, each `<= 28 KiB`).
- **Stability guarantee**: Boot animation plays ONLY after low-level boot completes (`update_cockpit()`), decodes 1 frame at a time with immediate `lv_image_cache_drop()`, and aborts immediately on any movement, key press, turn signal, radar alert, fault, charging, password, or OTA. If any `boot/NNN.jpg` is corrupt or missing, firmware silently falls back to the built-in ASUKA intro while still loading the main theme!

### Step 3: FFmpeg Conversion Commands (Baseline SOF0, Zero Progressive)

Always pass `-pix_fmt yuvj420p` and `-vf ...` (never progressive JPEG; strip metadata with `-map_metadata -1`):

```bash
# 1. Static 480x272 wallpaper (<= 64 KiB)
ffmpeg -y -i input.png -vf "scale=480:272:force_original_aspect_ratio=increase,crop=480:272" -pix_fmt yuvj420p -map_metadata -1 -q:v 4 -frames:v 1 bg/000.jpg

# 2. 60 FPS VE Zero-Decode ROI animation (e.g. 96x64, 32 frames, 16px aligned -> hits reuse_tiles!)
ffmpeg -y -i clip.mp4 -vf "fps=60,scale=96:64:force_original_aspect_ratio=increase,crop=96:64" -pix_fmt yuvj420p -map_metadata -1 -q:v 5 -frames:v 32 -start_number 0 bg/%03d.jpg

# 3. 60 FPS Full-screen animation (480x272, 60 frames = 1.0s loop, <= 28 KiB/frame)
ffmpeg -y -i clip.mp4 -vf "fps=60,scale=480:272:force_original_aspect_ratio=increase,crop=480:272" -pix_fmt yuvj420p -map_metadata -1 -q:v 8 -frames:v 60 -start_number 0 bg/%03d.jpg

# 4. Custom Boot Animation (480x272, 20 FPS, 40 frames = 2.0s, <= 28 KiB/frame)
ffmpeg -y -i boot.mp4 -vf "fps=20,scale=480:272:force_original_aspect_ratio=increase,crop=480:272" -pix_fmt yuvj420p -map_metadata -1 -q:v 7 -frames:v 40 -start_number 0 boot/%03d.jpg
```

### Step 4: Design High-Freedom Widgets & Minimize LVGL Overhead

Read `./references/format-spec.md`, `./references/hw-render-guide.md`, and `./references/local-assets.md`.
Start from `./assets/examples/os31_60fps_boot_theme.json` or `./assets/examples/minimal_theme.json`.

Design rules for maximum freedom AND lowest CPU/LVGL load:
- **Minimize LVGL redraws**:
  - Firmware uses `used_inputs` bitmask gating and per-widget diff caches: widgets ONLY touch LVGL when their bound `prop` actually changes.
  - Prefer `box` and `bar` primitives (zero PNG decode, fast solid fill) over large alpha-blended PNG overlays.
  - Crop digit/icon PNGs tightly to their visible bounding box (never export 480×272 transparent PNGs!).
  - Avoid binding `pulse_opa` / `blink` to many widgets simultaneously (each time-driven rule wakes bit 31 every tick).
- **Custom Voltage dedup**: When you bind any widget to `"prop": "voltage_dv"` (0.1 V, e.g. `793` = `79.3 V`), OS3 V20/OS3.1 automatically hides the default Home voltage badge so voltage is never shown twice.
- **Free speed layout (`"free_speed_layout": true` -> `THFLAG_FREE_SPEED = 0x08`)**: Opt-in flag in OS3.1 allowing full freedom over the center area without forcing the stock shift badge cover (critical faults, OTA, and boot password remain strictly protected on `layer_top`).
- **Boolean lamps**: Set `"visible": false` initially (`TWFLAG_VISIBLE_INIT = 0`) and drive via `show` or `blink` rules.
- **Fault icon (`fault_mask`)**: Use `"op": "bit"` with `1`=ECU, `2`=ABS, `4`=CHG_ERR, `8`=HIGH_TEMP, `16`=LOW_TEMP and `"visible": false`.

### Step 5: Package Structure (`.nbtheme`)

```text
my_theme.nbtheme (Standard ZIP, <= 4.0 MiB)
├── manifest.json         # schema_version=1, name, author, target_screen="480x272", has_boot_animation
├── theme.json            # Canonical schema (background, optional boot_animation, palette, widgets, rules)
├── preview.jpg           # Optional 480x272 preview image
├── bg/
│   ├── base.jpg          # Required for anim_roi
│   └── 000.jpg .. NNN.jpg
├── boot/                 # OPTIONAL (V20/OS3.1+): omitted in legacy .nbtheme
│   └── 000.jpg .. 059.jpg
├── assets/
│   └── 000.png .. 254.png  # Mapped into ROMFS as a/000.png .. a/254.png
└── compiled/
    └── active.rfs        # Precompiled vehicle package (<= 2.0 MiB)
```

### Step 6: Compile, Validate, and Push (Python 3 Stdlib Only)

```bash
# 1. Self-test compiler & validator (covers legacy, 60 FPS ROI reuse, custom boot, OS3.1 props)
python scripts/theme_compiler.py --self-test
python scripts/validate_nbtheme.py --self-test

# 2. Compile theme.json + directory assets -> active.rfs or .nbtheme
python scripts/theme_compiler.py assets/examples/os31_60fps_boot_theme.json out_active.rfs

# 3. Validate before pushing (checks VE reuse eligibility, 60 FPS, boot frames, caps, CRC32)
python scripts/validate_nbtheme.py my_theme.nbtheme
python scripts/validate_nbtheme.py out_active.rfs

# 4. Wireless push to dashboard (TCP 16870, N3TP)
python scripts/push_theme.py --host 192.168.100.1 --push out_active.rfs
```
