# ArtInChip D13x (TFT 1945) Hardware Rendering Guide: VE, DE VI, GE2D & Minimal-LVGL Architecture

This reference documents the **verified** hardware rendering engines on the Ninebot N3 4.3" TFT 1945 (`ArtInChip D13x`, `RV32IMAFC`, 8 MiB PSRAM, 1.5 MiB CMA `0x40680000..0x40800000`, 1 MiB LVGL image cache) so `.nbtheme` authors and firmware developers can achieve **60 FPS** with **minimal CPU and LVGL burden** without risking real-vehicle instability.

---

## 1. Architecture Overview: Offloading Work Away from LVGL/CPU

| Layer / Engine | Hardware Unit | Verified on 1945? | Best Use Case | LVGL CPU Cost |
| --- | --- | --- | --- | --- |
| **VE Hardware JPEG/PNG Decode** | ArtInChip D13x VE | Yes (stock + OS3) | `static_full`, `anim_full`, `anim_roi`, `boot/*.jpg` | Low (DMA decode) |
| **VE Zero-Decode ROI Tile Reuse** | VE + 1 MiB CMA Cache | Yes (OS3 V41/OS3.1) | **60 FPS `anim_roi` wallpapers** (`reuse_tiles=1`) | Near-Zero (0 decodes after loop 1) |
| **DE VI Hardware Dual-Layer + 2×CMA Ping-Pong** | ArtInChip D13x DE VI | Yes (`de_dual_layer.h`) | Full-screen 480×272 RGB565 video (CarPlay / fast blit) | **0 LVGL redraws** |
| **GE2D Safe Blit/Fill Wrapper** | Word-aligned 32-bit path | Yes (`ge2d_accel.h`) | Surface clear / RGB565 blit / ARGB8888 HUD clear (`< 1 ms`) | Very Low, 0 MMIO wedge risk |
| **Raw GE2D CMDQ MMIO** | ArtInChip D13x GE2D | **DISABLED (safety gate)** | Do NOT call raw cmdq on real vehicle until silicon-verified | Risk: `hw_running` wedge |

---

## 2. VE (Video Engine) Hardware JPEG Decoder & 60 FPS Zero-Decode Reuse

Stock 1945 firmware automatically dispatches compliant JPEGs to the **ArtInChip D13x VE hardware decoder**.

### 2.1 Mandatory JPEG Encoding Rules for Hardware VE
1. **Baseline Sequential DCT only (SOF0 = `0xFFC0`)** — NEVER progressive (`0xFFC2`).
2. **8-bit precision, 3-component YUV 4:2:0** (`-pix_fmt yuvj420p`).
3. **16-pixel aligned dimensions** (`w % 16 == 0` and `h % 16 == 0`). Full-screen `480x272` is `30 × 17` MCUs (already 16-pixel aligned!).
4. Strip EXIF/ICC/comments (`-map_metadata -1`) so the SOF0 marker appears inside the first `192` bytes checked by `tile_matches()` in `theme_loader.h`!

### 2.2 OS3.1 VE Zero-Decode ROI Reuse Pool (`reuse_tiles`)
In `theme_loader.h`, `theme_load_path()` inspects `anim_roi` frames at load time:

```c
/* OS3.1: Stock lv_image_cache is 1 MiB (0x100000 at 0x401b7852).
 * Doubled VE reuse pool: up to 60 frames, 16px-aligned SOF0 JFIF, <= 196,608 px total. */
reuse_tiles = (h->bg_mode == TBG_ANIM_ROI) && (frames <= 60u) && tw && th &&
              (tw <= 480u) && (th <= 272u) && !((tw | th) & 15u) &&
              (tw * th * frames <= 196608u);
```

When `reuse_tiles == 1`:
- `theme_engine.h` **skips** `lv_image_cache_drop(prev)` between ROI frames.
- Every tile is decoded ONCE by the VE on loop 1 and stays hot in CMA cache.
- Subsequent loops run at **60 FPS** with **0 Flash reads, 0 VE jobs, and minimal LVGL dirty-rect blits** (only `[roi_x, roi_y, roi_w, roi_h]` is invalidated!).

### 2.3 Single-Frame Eviction for `anim_full` & Custom Boot Animation
When `reuse_tiles == 0` (full-screen 480×272 `anim_full` or `boot/000.jpg..059.jpg`):
- Only ONE decoded 480×272 frame is held at a time.
- On every frame advance and on hide/stop/preemption, firmware calls `lv_image_cache_drop(prev)` so CMA fragmentation stays at **0**.

---

## 3. DE VI Hardware Dual-Layer + 2×CMA Ping-Pong (Zero-LVGL Full-Screen Path)

Verified stock 1945 symbols in `de_dual_layer.h`:

| Symbol | Address | Purpose |
| --- | --- | --- |
| `ASUKA_G_AIC_DE` | `*(void **)0x403C9A50` | Stock ArtInChip DE driver instance |
| `ASUKA_G_AICFB_INFO` | `*(void **)0x403C9A5C` | Stock `aicfb` framebuffer instance |
| `asuka_mpp_phy_alloc` | `0x401CFA28` | Allocate contiguous CMA physical buffer |
| `asuka_mpp_phy_free` | `0x401CFAF4` | Free CMA buffer (MUST call on OTA/exit -> 0 leak) |
| `asuka_dcache_clean` | `0x400AB1DA` | Flush D-cache range before DE DMA scanout |
| `asuka_de_vi_valid` | `0x400A1B86` | Validate `AsukaDeLayerData` (`0x5C` ABI) |
| `asuka_de_vi_config` | `0x400A1C50` | Program DE VI hardware layer registers |
| `asuka_de_vi_enable` | `0x400AA1A0` | Enable/disable DE VI layer |
| `asuka_de_upd_enable` | `0x400A9F6C` | Latch DE register update on VSYNC |
| `asuka_aicfb_ioctl` | `0x400A2610` | `AICFB_WAIT_VSYNC (0x4620)`, `AICFB_UPD_CK_CFG (0x4629)` |

### Safe Invocation Pattern (`asuka_de_vi_present_rgb565_ex` in OS3.1.1)
1. Allocate Ping-Pong CMA buffers once via `asuka_de_pp_ensure(261120)`:
   - **Tier 1**: 2× `261,120 B` (`480×272×2`) CMA buffers (`pp_buf[0]`, `pp_buf[1]`).
   - **Tier 2 (hybrid fallback)**: 1× CMA buffer + static `0x403270BC` mailbox buffer if CMA is fragmented.
2. Write/decode next frame into back buffer `pp_buf[pp_front ^ 1]` via direct VE callback (`asuka_navi_video_cb`), clean D-cache via `asuka_dcache_clean(phy, 261120)` (skip when DMA wrote directly).
3. Flip the proven `480×272` RGB565 DE UI plane address (`UI_RECT0_ADDR` at `ASUKA_DE_BASE_ADDR + 0xCC`, saving `saved_ui_addr` on first flip) wrapped in `asuka_de_upd_enable(base, 0)` -> write `0x18A000CC` -> `asuka_de_upd_enable(base, 1)`.
4. **Zero LVGL redraw**: While `vi_active == 1`, LVGL 40 ms UI redraw and ColorKey overhead are completely bypassed in hardware.
5. **Mandatory teardown**: On OTA preemption (`g_ota_visible`), password screen, page exit, or fault, call `asuka_de_dual_teardown()` to restore `ASUKA_STOCK_NAVI_CB`, restore `saved_ui_addr` to `0x18A000CC`, and free allocated CMA buffers via `asuka_mpp_phy_free`.

---

## 4. GE2D Engine ABI & Real-Vehicle Safety Policy

Stock 1945 GE2D driver structures are ABI-verified in `ge2d_accel.h`:
- `sizeof(AsukaGeData) == 0x6C`
- `sizeof(AsukaGeBatch) == 0x14`

**Real-Vehicle Safety Rule**:
- **DO NOT** submit raw GE2D cmdq packets directly to MMIO without stock `aicos_local_irq_save/restore` and on-silicon verification — an invalid cmdq word can leave `g_ge_data->hw_running == 1` permanently wedged.
- **DO** call the verified deterministic wrappers in `ge2d_accel.h`:
  - `asuka_ge2d_fillrect_rgb565(dst, w, h, color565)` — 4× unrolled 32-bit word fill (`< 1 ms` for full `480×272`).
  - `asuka_ge2d_bitblt_rgb565(dst, dst_stride, src, src_stride, w, h)` — 32-bit aligned fast copy.
  - `asuka_ge2d_fillrect_argb8888(dst, count, argb)` — fast ARGB HUD buffer clear.

---

## 5. Checklist: Minimizing LVGL Usage in `.nbtheme` Designs

1. **Use `anim_roi` + VE Zero-Decode Reuse** instead of `anim_full` whenever only part of the screen animates (saves ~80% Flash & VE bandwidth at 60 FPS).
2. **Rely on `used_inputs` & per-widget diff caches**: Bind each widget only to the telemetry property it actually displays; static decorative cards should use `"prop": "none"` (drawn once, 0 per-tick LVGL calls).
3. **Prefer `box` and `bar` over PNGs**: Rounded cards, dividers, and progress bars render without PNG decoding or CMA allocation.
4. **Keep PNGs tightly cropped**: Never use full-screen `480x272` alpha PNG masks over animated backgrounds (forces LVGL to software-blend 130,560 pixels on CPU every frame!).
5. **Limit time-driven rules**: Use `blink` / `pulse_opa` only on active alerts (turn signals, low SOC, faults), not on permanent decorative elements.
6. **Respect OS3.1 Priority Arbitration**: Never draw fake debug boxes or obstruct `layer_top` (OTA, Boot Password, High-Temp, and Radar Edge alerts always render above custom themes).
