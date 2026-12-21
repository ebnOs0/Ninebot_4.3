# Ninebot N3 `.nbtheme` / `theme.bin` / `active.rfs` Format Specification (OS3 V20 / OS3.1)

Source of truth: `references/theme_format.h`, `references/hw-render-guide.md`, and `scripts/theme_compiler.py`.

## 1. File Layout of `/data/themes/active.rfs`

| Offset | Size | Content |
| --- | --- | --- |
| `0x0000 .. 0x0FFF` | `4,096 B` | `theme.bin` (`ThemeHeader` + `ThemeWidgetDesc[]` + `ThemeRuleDesc[]`, zero-padded to 4096 B) |
| `0x1000 .. EOF` | variable | Standard big-endian `-rom1fs-` image mounted read-only to LVGL drive `U:` (`bg/`, `a/`, optional `boot/`) |

Hard cap: `active.rfs <= 2,097,152 B` (2.0 MiB). Recommended: `<= 1.4 MiB`.

## 2. `theme.bin` Binary Structures (Packed Little-Endian)

### `ThemeHeader` (64 bytes)

| Offset | Type | Field | Constraints |
| --- | --- | --- | --- |
| `0x00` | `uint32` | `magic` | `0x4854334E` (`"N3TH"`) |
| `0x04` | `uint16` | `version` | `1` (kept at `1` for 100% backward compatibility with legacy apps/themes) |
| `0x06` | `uint16` | `flags` | `0x01`=`THFLAG_SAFETY_BAR`, `0x02`=`THFLAG_SHIFT_PAUSE`, `0x04`=`THFLAG_CUSTOM_BOOT`, `0x08`=`THFLAG_FREE_SPEED` |
| `0x08` | `uint32` | `theme_id` | Unique uint32 hash/ID |
| `0x0C` | `uint32` | `payload_crc32` | IEEE 802.3 CRC32 over bytes immediately after header (`widget_count*24 + rule_count*8`) |
| `0x10` | `uint8` | `bg_mode` | `0=solid`, `1=static_full`, `2=anim_full`, `3=anim_roi` |
| `0x11` | `uint8` | `bg_fps` | `1..60` (60 FPS supported; see VE ROI reuse rules in `hw-render-guide.md`) |
| `0x12` | `uint16` | `bg_frame_count` | `0..120` (must be `>= 1` for `anim_full` and `anim_roi`) |
| `0x14` | `int16` | `bg_roi_x` | ROI X offset |
| `0x16` | `int16` | `bg_roi_y` | ROI Y offset |
| `0x18` | `uint16` | `bg_roi_w` | ROI width (`480` for full; 16-px aligned for VE reuse) |
| `0x1A` | `uint16` | `bg_roi_h` | ROI height (`272` for full; 16-px aligned for VE reuse) |
| `0x1C` | `uint32` | `bg_color` | Solid RGB888 (`0x00RRGGBB`) |
| `0x20` | `uint8` | `widget_count` | `0..48` |
| `0x21` | `uint8` | `rule_count` | `0..96` |
| `0x22` | `uint8` | `palette_count` | `0..7` |
| `0x23` | `uint8` | `reserved0` | `0` if no custom boot anim. When `flags & 0x04`: bits `[5:0]` = boot frames `1..60`, bits `[7:6]` = FPS tier (`0=15, 1=20, 2=24, 3=30`) |
| `0x24` | `uint32[7]` | `palette[7]` | 7 reusable RGB888 accent colors (28 bytes) |

### `ThemeWidgetDesc` (24 bytes each, max 48)

| Offset | Type | Field | Notes |
| --- | --- | --- | --- |
| `0x00` | `uint8` | `type` | `0=icon`, `1=digits`, `2=bar`, `3=frame_gauge`, `4=box` |
| `0x01` | `uint8` | `prop_id` | `0..30` (`TPROP_*`) |
| `0x02` | `uint8` | `flags` | `TWFLAG_*` |
| `0x03` | `uint8` | `opa` | Initial opacity `0..255` |
| `0x04` | `int16` | `x` | X position |
| `0x06` | `int16` | `y` | Y position |
| `0x08` | `uint16` | `w` | Width (`box`/`bar`) or digit advance px (`digits`) |
| `0x0A` | `uint16` | `h` | Height (`box`/`bar`); for `box`, high byte encodes corner radius |
| `0x0C` | `uint16` | `asset_base` | Starting asset ID `a/NNN.png` |
| `0x0E` | `uint8` | `asset_count` | Frame count (`frame_gauge`, `>=1`) or max digits (`digits`, `1..4`) |
| `0x0F` | `uint8` | `color_idx` | `0..6` for `palette[idx]`, or `0xFF` to use `color_rgb` |
| `0x10` | `int16` | `min_val` | Lower bound for `bar` / `frame_gauge` |
| `0x12` | `int16` | `max_val` | Upper bound for `bar` / `frame_gauge` |
| `0x14` | `uint32` | `color_rgb` | Direct RGB888 color (used only when `color_idx == 0xFF`) |

### `ThemeRuleDesc` (8 bytes each, max 96)

| Offset | Type | Field | Notes |
| --- | --- | --- | --- |
| `0x00` | `uint8` | `widget_idx` | `0 .. widget_count - 1` |
| `0x01` | `uint8` | `prop_id` | `0..30` (`TPROP_*`) |
| `0x02` | `uint8` | `op` | `0=always`, `1===`, `2=!=`, `3=<`, `4=<=`, `5=>`, `6=>=`, `7=bit` |
| `0x03` | `uint8` | `action` | `0=show`, `1=set_asset`, `2=set_opa`, `3=set_x`, `4=set_y`, `5=set_color`, `6=blink`, `7=pulse_opa` |
| `0x04` | `int16` | `threshold` | Comparison threshold (bitmask when `op=7`) |
| `0x06` | `int16` | `param` | Action parameter (`show`: `0/1`; `set_color`: `0..6`; `blink`/`pulse_opa`: period ms `>=100`) |

## 3. Telemetry Property IDs (`TPROP_*`)

| ID | JSON Name | Type | Range / Values |
| --- | --- | --- | --- |
| `0` | `none` | const | Always `0` |
| `1` | `speed` | number | `0..199` km/h, `-1` invalid |
| `2` | `gear` | enum | `0=ECO, 1=AST, 2=X1, 3=X2, 4=DRV, 5=SPT, 6=NIL/P` |
| `3` | `soc` | number | `0..100` %, `-1` invalid |
| `4` | `range` | number | `0..999` km, `-1` invalid |
| `5` | `power` | number | signed watts (`-2000..+6000`) |
| `6` | `regen` | bool | `0/1` (`power < -30W`) |
| `7` | `hour` | number | `0..23`, `-1` invalid |
| `8` | `minute` | number | `0..59`, `-1` invalid |
| `9` | `turn_l` | bool | `0/1` left turn signal |
| `10` | `turn_r` | bool | `0/1` right turn signal |
| `11` | `lamp_pos` | bool | `0/1` position/marker lamp |
| `12` | `lamp_low` | bool | `0/1` low beam |
| `13` | `lamp_high` | bool | `0/1` high beam |
| `14` | `lamp_fog` | bool | `0/1` fog lamp |
| `15` | `cruise` | bool | `0/1` cruise control |
| `16` | `park` | bool | `0/1` parking / side stand |
| `17` | `charging` | bool | `0/1` charging |
| `18` | `tcs` | enum | `-2=unsup, -1=unknown, 0=OFF, 1=ON` |
| `19` | `fault_mask` | bitmask | `bit0=1` ECU, `bit1=2` ABS, `bit2=4` CHG_ERR, `bit3=8` HIGH_TEMP, `bit4=16` LOW_TEMP |
| `20` | `wifi` | bool | `0/1` Wi-Fi connected |
| `21` | `bt` | bool | `0/1` BLE connected |
| `22` | `cp_state` | enum | `0=standby, 1=linked, 2=live` |
| `23` | `radar_l` | enum | `0=none, 1=caution, 2=warn` |
| `24` | `radar_r` | enum | `0=none, 1=caution, 2=warn` |
| `25` | `shift_hold` | bool | `0/1` within 200 ms after gear shift |
| `26` | `voltage_dv` | number | **V20+**: Pack voltage in `0.1 V` (`793` = `79.3 V`), `-1` invalid. Auto-hides default Home voltage! |
| `27` | `trip_km10` | number | **V20+**: Single-ride estimated distance in `0.1 km`, `-1` idle |
| `28` | `trip_min` | number | **V20+**: Single-ride active riding minutes |
| `29` | `nav_dir` | enum | **OS3.1+**: Compact turn-by-turn direction (`0=none, 1=straight, 2=left, 3=right, 4=uturn, 5=arrive`) |
| `30` | `music_on` | bool | **OS3.1+**: `0/1` authorized music capsule playing |

## 4. Wireless Hot-Load Protocol (TCP 16870, `N3TP`)

16-byte little-endian header: `magic=0x5054334E`, `cmd (u8)`, `flags (u8)`, `payload_len (u16, 0..4096)`, `param0 (u32)`, `param1 (u32)`.

Commands: `0x01 HELLO`, `0x02 BEGIN_PKG`, `0x03 DATA_CHUNK`, `0x04 COMMIT_PKG`, `0x05 RESET_DEF`, `0x06 LIVE_LAYOUT`, `0x80 ACK`, `0x81 ERR`.
