# Built-In Local Dashboard Resources (`asuka_os26.rfs`)

These assets already exist on the scooter inside `/data/asuka/asuka_os26.rfs` (mounted on LVGL read-only drive `R:`).

Prefix: `R:asuka/skin/asuka_os/`

Note: Custom themes rendered by `theme_engine.h` load widget images from drive `U:` (`U:a/NNN.png` and `U:bg/NNN.jpg`) inside `/data/themes/active.rfs`. To reuse any built-in icon inside a custom theme layout, copy that PNG into your `.nbtheme`'s `assets/NNN.png` (and ensure it is `<= 16 KiB`). Keeping `"keep_stock_safety_bar": true` renders the built-in `R:` top safety sprites directly with zero extra ROMFS size cost.

## 1. Lamps and Tell-Tales (Indicator Icons)

| Function | Built-In Path (`R:asuka/skin/asuka_os/...`) | Telemetry Prop | Notes |
| --- | --- | --- | --- |
| Left turn signal | `tt_turn_l.png` | `turn_l` (9) | Stock top safety bar or custom `U:a/` copy |
| Right turn signal | `tt_turn_r.png` | `turn_r` (10) | Stock top safety bar or custom `U:a/` copy |
| Position / marker lamp (OFF / ON) | `lamp_position_0.png` / `lamp_position_1.png` | `lamp_pos` (11) | 2-state lamp (`28x24` / `24x24`) |
| Low beam (OFF / ON) | `lamp_low_0.png` / `lamp_low_1.png` | `lamp_low` (12) | 2-state lamp |
| High beam (OFF / ON) | `lamp_high_0.png` / `lamp_high_1.png` | `lamp_high` (13) | 2-state lamp |
| Fog lamp (OFF / ON) | `lamp_fog_0.png` / `lamp_fog_1.png` | `lamp_fog` (14) | 2-state lamp (`36x36`) |
| Cruise control | `tt_cruise.png` | `cruise` (15) | Show when `cruise == 1` |
| Parking / side stand | `tt_park.png` | `park` (16) | Show when `park == 1` |
| Charging | `tt_charge.png` | `charging` (17) | Show when `charging == 1` |
| Charger error | `tt_chg_err.png` | `fault_mask` (19) | Bitmask `bit2` (`4`) |
| ABS fault | `tt_abs_err.png` | `fault_mask` (19) | Bitmask `bit1` (`2`) |
| ECU fault | `tt_ecu_err.png` | `fault_mask` (19) | Bitmask `bit0` (`1`) |
| OTA icon | `tt_ota.png` | system | Used by top-priority OTA overlay |
| TCS ON / OFF | `tcs_on.png` / `tcs_off.png` | `tcs` (18) | `1=ON`, `0=OFF` |

## 2. Gear Mode Badges and Connectivity Icons

| Function | Built-In Path (`R:asuka/skin/asuka_os/...`) | Telemetry Prop |
| --- | --- | --- |
| Gear badges (0..6) | `m_eco.png`, `m_ast.png`, `m_x1.png`, `m_x2.png`, `m_drv.png`, `m_spt.png`, `m_nil.png` | `gear` (2) |
| CarPlay states (0..2) | `cp_stby.png`, `cp_link.png`, `cp_live.png` | `cp_state` (22) |
| Scooter icon | `bike_icon.png` | static |

Default gear badge colors in firmware (`MODE_COLORS`):

- `0 ECO`: `#1F9D68`
- `1 AST`: `#3A78C2`
- `2 X1`: `#C85A1E`
- `3 X2`: `#D9451A`
- `4 DRV`: `#C83E28`
- `5 SPT`: `#E63918`
- `6 NIL/P`: `#4A3A3A`

## 3. Radar Arcs and Static Labels

| Function | Built-In Path (`R:asuka/skin/asuka_os/...`) | Telemetry Prop |
| --- | --- | --- |
| Left inner arc (ok/caution/warn) | `arc_l_in_ok.png`, `arc_l_in_caut.png`, `arc_l_in_warn.png` | `radar_l` (23) |
| Right inner arc (ok/caution/warn) | `arc_r_in_ok.png`, `arc_r_in_caut.png`, `arc_r_in_warn.png` | `radar_r` (24) |
| Left outer arc (caution/warn) | `arc_l_out_caut.png`, `arc_l_out_warn.png` | `radar_l` (23) |
| Right outer arc (caution/warn) | `arc_r_out_caut.png`, `arc_r_out_warn.png` | `radar_r` (24) |
| Unit / section labels | `lbl_kmh.png`, `lbl_pwr.png`, `lbl_bat.png`, `lbl_radar.png` | static |

## 4. Built-In Digit Bitmaps

| Set | Built-In Path Pattern | Count |
| --- | --- | --- |
| Speed digits (2-digit large) | `s2_0.png .. s2_9.png` | 10 |
| Speed digits (3-digit) | `s3_0.png .. s3_9.png` | 10 |
| Battery digits (OK green) | `b_ok_0.png .. b_ok_9.png`, `b_ok_pct.png` | 11 |
| Battery digits (MID amber) | `b_mid_0.png .. b_mid_9.png`, `b_mid_pct.png` | 11 |
| Battery digits (LOW red) | `b_low_0.png .. b_low_9.png`, `b_low_pct.png` | 11 |

## 5. Built-In Wallpapers and Panel Backgrounds

| Asset | Built-In Path | Notes |
| --- | --- | --- |
| Center ring background | `R:asuka/skin/asuka_os/ring.jpg` | `480x272` static JPEG (~27.6 KiB) |
| Animated Asuka frames | `R:asuka/skin/ani_frames/asuka24/000.jpg ..` | `192x272` center strip + `left.jpg` / `right.jpg` |
| Panel backgrounds | `v_cp29.jpg`, `v_rad.jpg`, `v_info.jpg`, `v_settings.jpg`, `v_menu.jpg` | System pages (never overridden by custom themes) |
