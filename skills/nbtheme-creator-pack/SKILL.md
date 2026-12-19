---
name: nbtheme-creator
description: Create, compile, inspect, validate, and push Ninebot N3 4.3-inch (480x272) custom dashboard themes (.nbtheme, theme.json, theme.bin, active.rfs). Use whenever the user asks to create, design, convert, package, debug, or validate a Ninebot dashboard theme, wallpaper (static JPG, animated frames, video-to-frames, ROI), icon/lamp layout, digit font bitmap set, or .nbtheme package for Asuka OS V37 / Windows / Android / iOS.
---

# nbtheme-creator

Create cross-platform `.nbtheme` custom theme packages and vehicle-ready `active.rfs` binaries for the 4.3-inch (480x272 RGB565) Ninebot N3 dashboard running Asuka OS V37.

## When to Use

- Designing or generating a custom `.nbtheme` package (static wallpaper, animated frame sequence, or ROI animation)
- Converting images, GIFs, or video clips into compliant `480x272` wallpaper assets
- Building `theme.json` widget layouts and boolean/numeric rules for speed, SOC, gear, turn signals, lamps, cruise, park, charging, or fault indicators
- Validating `.nbtheme`, `theme.json`, `theme.bin`, or `active.rfs` before pushing over TCP 16870
- Checking which built-in dashboard sprites (`R:asuka/skin/asuka_os/...`) already exist locally on the scooter

## Hard Limits and Safety Constraints

Always stay within these limits enforced by firmware (`references/theme_format.h`) and companion apps:

- Vehicle `active.rfs`: `<= 2.0 MiB` (`2,097,152 B`), recommended `<= 1.2 MiB` for 2-4s Wi-Fi push
- Cross-platform `.nbtheme` ZIP: `<= 4.0 MiB` (`4,194,304 B`)
- Single static wallpaper `bg/000.jpg` or `bg/base.jpg`: `<= 64 KiB` (`65,536 B`)
- Single animated frame `bg/000.jpg .. bg/119.jpg`: `<= 28 KiB` (`28,672 B`), max `120` frames, `fps` in `1..24`
- Single widget icon/digit PNG `a/000.png .. a/254.png`: `<= 16 KiB` (`16,384 B`), max `255` assets
- Max widgets: `48`; max rules: `96`; max palette colors: `7`
- Never touch BL, BLE, recovery slot, `/data/romfs/default.rfs`, or `asuka_os26.rfs`. Custom themes use only `/data/themes/active.rfs` (mounted on dedicated read-only LVGL drive `U:`).

## Workflow

### 1. Choose Wallpaper Mode and Prepare Images

Select one `background.mode` in `theme.json`:

- `solid`: Solid RGB fallback (`background.color`, e.g. `#0A0F1A`). Zero JPEG overhead.
- `static_full`: Single `480x272` baseline JPEG at `bg/000.jpg` (`<= 64 KiB`).
- `anim_full`: Sequential `480x272` baseline JPEGs `bg/000.jpg .. bg/NNN.jpg` (`<= 28 KiB` each, `<= 120` frames, `fps` 8-16 recommended).
- `anim_roi`: Static `480x272` base `bg/base.jpg` (`<= 64 KiB`) plus smaller cropped animated frames `bg/000.jpg .. bg/NNN.jpg` placed at `background.roi: [x, y, w, h]`.

Conversion commands (baseline JPEG, no progressive scan, 4:2:0 chroma):

```bash
# Static photo -> 480x272 baseline JPEG (<= 64 KiB)
ffmpeg -y -i input.png -vf "scale=480:272:force_original_aspect_ratio=increase,crop=480:272" -q:v 4 -frames:v 1 bg/000.jpg

# Video/GIF -> 12 fps, max 24 frames, 480x272 animated frames (<= 28 KiB each)
ffmpeg -y -i input.mp4 -vf "fps=12,scale=480:272:force_original_aspect_ratio=increase,crop=480:272" -t 2 -q:v 7 -start_number 0 bg/%03d.jpg

# ROI animation (e.g. 200x200 animated region at x=140, y=36)
ffmpeg -y -i input.mp4 -vf "fps=12,scale=200:200:force_original_aspect_ratio=increase,crop=200:200" -t 3 -q:v 6 -start_number 0 bg/%03d.jpg
```

If any frame exceeds its size cap (`64 KiB` static / `28 KiB` anim), increase `-q:v`, reduce frame count, or switch to `anim_roi`.

### 2. Design Widgets and Indicator Logic

Read `./references/format-spec.md` for full binary field definitions, `TPROP_*` IDs, widget types, and rule operators/actions.

Read `./references/local-assets.md` for the complete list of built-in local sprites already stored on the dashboard (`R:asuka/skin/asuka_os/...`).

Start from `./assets/examples/minimal_theme.json` when building a new theme.

Follow these rules to avoid common UI bugs:

- Boolean lamps (`turn_l`, `turn_r`, `lamp_pos`, `lamp_low`, `lamp_high`, `lamp_fog`, `cruise`, `park`, `charging`): set `"visible": false` initially (`TWFLAG_VISIBLE_INIT` cleared) and add a rule `{"widget": i, "prop": "lamp_high", "op": "==", "threshold": 1, "action": "show", "param": 1}` (or `"action": "blink", "param": 700` for turn signals). Never bind a `0..100` bar range to a boolean lamp.
- Fault icon (`fault_mask`): use `"op": "bit"` with bitmask thresholds (`1`=ECU, `2`=ABS, `4`=CHG_ERR, `8`=HIGH_TEMP, `16`=LOW_TEMP) and `"visible": false`.
- Custom RGB color on `box` or `bar`: omit `"color_idx"` and provide `"color": "#RRGGBB"` (compiler automatically writes `color_idx = 0xFF`). Setting `"color_idx": 0..6` uses `palette[color_idx]`.
- Digits widget (`type: "digits"`): provide an 11-tile PNG run `a/BASE.png .. a/(BASE+10).png` representing `0..9` and `-`. If `"suffix_asset": true`, add `a/(BASE+11).png`. Set `asset_count` to `1..4`.
- Keep `"keep_stock_safety_bar": true` unless you explicitly replicate all turn-signal, high-beam, and fault indicators.

### 3. Assemble `.nbtheme` Package

Package structure (standard ZIP, DEFLATE):

```text
my_theme.nbtheme
├── manifest.json         # Metadata: schema_version=1, name, author, target_screen="480x272"
├── theme.json            # Canonical cross-platform theme schema
├── preview.jpg           # Optional 480x272 preview image
├── bg/
│   ├── base.jpg          # Required only for anim_roi
│   └── 000.jpg .. NNN.jpg
├── assets/
│   └── 000.png .. 254.png  # Mapped into ROMFS as a/000.png .. a/254.png
└── compiled/
    └── active.rfs        # Optional precompiled vehicle package (<= 2.0 MiB)
```

Notice the path mapping: inside `.nbtheme` ZIP, widget PNGs live under `assets/NNN.png`; inside `active.rfs` ROMFS (mounted at `U:`), they live under `a/NNN.png` and are referenced as `U:a/NNN.png`.

### 4. Compile, Validate, and Push (Zero External Dependencies)

All three bundled scripts in `./scripts/` use Python 3 standard library only:

```bash
# 1. Compile theme.json -> active.rfs (example)
python scripts/theme_compiler.py assets/examples/minimal_theme.json out_active.rfs

# 2. Validate .nbtheme / active.rfs / theme.bin / theme.json
python scripts/validate_nbtheme.py my_theme.nbtheme
python scripts/validate_nbtheme.py out_active.rfs
python scripts/validate_nbtheme.py --self-test

# 3. Wireless push to dashboard (TCP 16870, N3TP)
python scripts/push_theme.py --host 192.168.100.1 --push out_active.rfs
```

Fix every `[ERROR]` before pushing. On Asuka OS V37 firmware, switch between imported custom themes and built-in themes under **Settings -> Theme/Wallpaper -> Wallpaper Mode -> CUSTOM THEME**. Switching back to built-in `Dynamic / Static / Black / Ring` hides the custom theme without deleting `/data/themes/active.rfs`.
