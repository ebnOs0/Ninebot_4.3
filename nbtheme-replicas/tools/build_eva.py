"""EVA 战术蜂窝 (eva_system01) -> Ninebot N3 4.3" custom theme replica.

Static and overlay graphics are produced by replaying the original theme's traced draw calls through the
NTM1 simulator's own drawing helpers at 854x480, then downscaled to 480x272.
"""
from __future__ import annotations

import math
import sys
from collections import Counter
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
from nbt_common import (  # noqa: E402
    DH, DW, N3_GEARS, ROOT, SX, SY, TH, TW, AssetBank, Layer, contact_sheet, jpeg_bytes, load_ntm, package,
    render_engine, ttf, validate,
)
from ntm_preview import NtmSimulator  # noqa: E402
from build_ktm import icon  # noqa: E402

ORANGE = (242, 145, 51, 255)
ORANGE2 = (206, 128, 48, 255)
INK = (238, 229, 214, 255)
GRAY = (194, 182, 170, 255)
GREEN = (120, 235, 40, 255)
GREEN_T = (96, 228, 48, 255)
BLUE = (38, 188, 255, 255)
ORANGE_G = (255, 112, 38, 255)
RED = (242, 54, 62, 255)
PURPLE = (158, 112, 198, 255)
PURPLE2 = (136, 52, 204, 255)
HEX_ALT = (178, 134, 220, 96)
TAPE_BG = (22, 10, 4, 255)
TAPE_Y = (238, 180, 54, 255)

BOOST_W = 4250              # ~85 % of the 5 kW output column
BAR_MAX_W, BAR_MIN_W, BAR_STEP = 5000, -1500, 250
PWR_MIN, PWR_MAX = -2000, 6000
SCOPE_FRAMES, SCOPE_FPS = 18, 12

GEAR_STYLE = {
    "P": (INK, "駐車", "PARK", 11), "A": (GREEN, "助力", "ASSIST", 12), "E": (GREEN, "節能", "ECO", 13),
    "D": (BLUE, "標準", "DRIVE", 14), "S": (ORANGE_G, "運動", "SPORT", 15), "X1": (RED, "極速", "FULL", 16),
    "X2": (RED, "極速", "FULL", 17),
}

OUT = ROOT / "out/eva_system01"

pkg = load_ntm("eva_system01")
SCAN_FONTS = (5, 7)
for _i in SCAN_FONTS:
    pkg.fonts[_i]["scanline"] = False   # scanlines are re-applied at target resolution to avoid moire
vm = NtmSimulator(pkg)
vm.reset()
vm.boot_active = 0
F = pkg.fonts
SP = pkg.sprites


def base_color() -> tuple[int, int, int]:
    ref = Image.open(ROOT / "ref/eva_system01_gearD.png").convert("RGB").crop((240, 330, 600, 400))
    px = np.asarray(ref).reshape(-1, 3)
    return tuple(int(c) for c in Counter(map(tuple, px)).most_common(1)[0][0])


BG_RGB = base_color()


def text(fb, font: int, x: float, y: float, col, align: int, s: str) -> None:
    vm._draw_a8_text(fb, font, x, y, col, align, s)


def matte(draw) -> Image.Image:
    """Run a VM draw callback on black and white plates and recover straight RGBA."""
    plates = []
    for c in (0, 255):
        fb = Image.new("RGB", (DW, DH), (c, c, c))
        vm.arg[4] = 0.0
        draw(fb)
        plates.append(np.asarray(fb, dtype=np.float32))
    b, w = plates
    a = np.clip(255.0 - (w - b).mean(axis=2), 0, 255)
    rgb = np.where(a[..., None] > 0.5, b * 255.0 / np.maximum(a[..., None], 1e-3), 0)
    out = np.dstack([np.clip(rgb, 0, 255), a]).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def down(im: Image.Image) -> Image.Image:
    return im.convert("RGBa").resize((TW, TH), Image.Resampling.LANCZOS).convert("RGBA")


def scan(im: Image.Image, y0: int) -> Image.Image:
    """MiOS scanline texture at target resolution: darken every other row to 72 %."""
    arr = np.asarray(im, dtype=np.float32).copy()
    rows = [r for r in range(arr.shape[0]) if (y0 + r) % 2 == 0]
    arr[rows, :, :3] *= 0.72
    return Image.fromarray(arr.astype(np.uint8), "RGBA")


def tcrop(im: Image.Image, dx0: float, dy0: float, dx1: float, dy1: float) -> tuple[Image.Image, int, int]:
    x0, y0 = math.floor(dx0 * SX), math.floor(dy0 * SY)
    x1, y1 = min(TW, math.ceil(dx1 * SX)), min(TH, math.ceil(dy1 * SY))
    return im.crop((x0, y0, x1, y1)), x0, y0


def glyph_span(font: dict, chars: str) -> tuple[int, int, int, int]:
    gs = [font["glyphs"][ord(c)] for c in chars if ord(c) in font["glyphs"] and font["glyphs"][ord(c)]["img"]]
    return (min(g["off_x"] for g in gs), max(g["off_x"] + g["w"] for g in gs),
            min(g["off_y"] for g in gs), max(g["off_y"] + g["h"] for g in gs))


def digit_tiles(font_idx: int, cell_x: float, cy: float, col, scanline: bool, dash: bool = True,
                ghost_col=None) -> dict:
    """Digit tiles for one font cell whose pen origin is `cell_x` (design space, line-centre `cy`)."""
    font = F[font_idx]
    adv = font["glyphs"][ord("0")]["adv_x"]
    mnx, mxx, mny, mxy = glyph_span(font, "0123456789")
    base = cy - font["line_h"] / 2 + font["ascent"]
    box = (cell_x + mnx - 2, base + mny - 2, cell_x + mxx + 2, base + mxy + 2)

    def tile(draw) -> tuple[Image.Image, int, int]:
        L = Layer()
        draw(L)
        im, x0, y0 = tcrop(down(L.im), *box)
        return (scan(im, y0) if scanline else im), x0, y0

    tiles = []
    for d in "0123456789":
        im, x0, y0 = tile(lambda L, d=d: L.a8_text(font, cell_x, cy, col, 0, d, scanline=False))
        tiles.append(im)
    if dash and ord("-") in font["glyphs"]:
        tiles.append(tile(lambda L: L.a8_text(font, cell_x, cy, col, 0, "-", scanline=False))[0])
    else:
        h = font["line_h"]
        tiles.append(tile(lambda L: L.poly([(cell_x + adv * 0.30, base - h * 0.42), (cell_x + adv * 0.80, base - h * 0.42),
                                            (cell_x + adv * 0.74, base - h * 0.34), (cell_x + adv * 0.24, base - h * 0.34)],
                                           fill=col))[0])
    ghost = None
    if ghost_col:
        ghost = tile(lambda L: L.a8_text(font, cell_x, cy, ghost_col, 0, "0", scanline=False))[0]
    return {"tiles": tiles, "x0": x0, "y0": y0, "adv_t": round(adv * SX), "ghost": ghost}


def hazard_tape(fb, yL, yR, thick, scroll, bg, stripe, spr, stamp) -> None:
    vm.arg[4] = 0.0
    vm._draw_hazard_tape(fb, yL, yR, thick, scroll, bg, stripe, spr, stamp)


# ------------------------------------------------------------------------------------------------ background

def draw_static(fb: Image.Image) -> None:
    vm._draw_hex_grid(fb, 0, GREEN, HEX_ALT, 2.4, 0.9, 0.0)
    text(fb, 1, 74, 108, ORANGE, 0, "內部電源")
    text(fb, 0, 144, 109, ORANGE2, 0, "BATTERY")
    text(fb, 2, 173, 166, ORANGE, 0, "%")
    text(fb, 1, 74, 234, ORANGE, 0, "續航")
    text(fb, 0, 157, 237, INK, 0, "km")
    text(fb, 1, 74, 272, PURPLE, 0, "同步率")
    text(fb, 0, 128, 273, PURPLE, 0, "SYNC")
    text(fb, 4, 206, 271, PURPLE, 2, "100%")
    vm.arg[4] = 0.0
    vm._draw_seg_bar(fb, 74, 286, 132, 12, 10, 1.0, 4.0, PURPLE2, 0.2, PURPLE2)
    text(fb, 2, 418, 296, INK, 2, "KM/H")
    text(fb, 1, 428, 297, ORANGE, 0, "時速")
    text(fb, 1, 622, 238, ORANGE, 0, "輸出")
    text(fb, 0, 658, 239, ORANGE2, 0, "OUTPUT")
    text(fb, 1, 711, 281, INK, 0, "kW")
    text(fb, 0, 811, 314, ORANGE, 2, "0")
    text(fb, 0, 838, 399, GREEN, 2, "回收")
    text(fb, 0, 840, 41, RED, 2, "MAX")
    vm._fill_rect_alpha(fb, 0, 30, 854, 32, (206, 128, 48, 140))
    vm._draw_diag_bar(fb, 0, 854, 33.0, 10.0, 22, 62.4, (242, 145, 51, 130))
    vm._draw_diag_bar(fb, 0, 854, 412.0, 8.0, 22, -62.4, (242, 145, 51, 130))
    vm._fill_rect_alpha(fb, 0, 421, 854, 422, (206, 128, 48, 140))
    # bottom-left boxes: 燈 (lamps) / 警 (warnings) replace the original tyre boxes
    for bx in (22, 144):
        vm._draw_chamfer_panel(fb, bx, 430, 20, 38, 0.0, (18, 9, 26, 234), ORANGE, 2.0, 2)
    vm._draw_chamfer_panel(fb, 294, 426, 260, 46, 0.0, (18, 9, 26, 224), ORANGE2, 1.0, 2)
    text(fb, 0, 302, 436, ORANGE, 0, "SYNC")
    text(fb, 0, 48, 463, ORANGE2, 0, "LAMP")
    text(fb, 0, 170, 463, ORANGE2, 0, "SYSTEM")


def draw_scope(fb: Image.Image, phase: float) -> None:
    vm._draw_sine_scope(fb, 318, 430, 226, 38, phase, 0.7, ORANGE, (120, 235, 40, 215))
    vm._fill_rect_alpha(fb, 424, 427, 425, 471, (238, 229, 214, 140))


def native_box_chars(img: Image.Image) -> None:
    L = Layer((TW, TH))
    f = ttf("songti_tc", 11)
    for dx, ch in ((32, "燈"), (154, "警")):
        L.text(f, dx * SX, 449 * SY, ORANGE, ch, anchor="mm")
    img.alpha_composite(L.im)


def build() -> None:
    bank = AssetBank()
    widgets: list[dict] = []
    rules: list[dict] = []

    def W(**kw) -> int:
        widgets.append(kw)
        return len(widgets) - 1

    def R(widget: int, prop: str, op: str, threshold: int, action: str, param: int = 0) -> None:
        rules.append({"widget": widget, "prop": prop, "op": op, "threshold": threshold, "action": action, "param": param})

    def add_matte(draw, box, colors: int = 64) -> tuple[int, int, int]:
        im, x0, y0 = tcrop(down(matte(draw)), *box)
        return bank.add(im, colors), x0, y0

    # ---------------- background + animated SYNC scope (anim_roi)
    fb = Image.new("RGB", (DW, DH), BG_RGB)
    draw_static(fb)
    roi_box = (296, 428, 552, 470)
    rx0, ry0 = math.floor(roi_box[0] * SX), math.floor(roi_box[1] * SY)
    rx1, ry1 = math.ceil(roi_box[2] * SX), math.ceil(roi_box[3] * SY)
    bg_files: dict[str, bytes] = {}
    frames_t = []
    for k in range(SCOPE_FRAMES):
        f2 = fb.copy()
        draw_scope(f2, 2 * math.pi * k / SCOPE_FRAMES)
        t = down(f2.convert("RGBA"))
        native_box_chars(t)
        frames_t.append(t)
        bg_files[f"bg/{k:03d}.jpg"] = jpeg_bytes(t.crop((rx0, ry0, rx1, ry1)), 28 * 1024, q0=90)
    base_t = frames_t[0]
    bg_files["bg/base.jpg"] = jpeg_bytes(base_t, 64 * 1024)
    bg_img = base_t.convert("RGB")

    # ---------------- battery block
    seg = []
    for k in range(11):
        col = GREEN if k > 2 else RED
        seg.append(lambda fb, k=k, col=col: vm._draw_seg_bar(fb, 74, 194, 134, 20, 10, k / 10, 0.0, col, 0.1, col))
    a_seg0 = None
    for d in seg:
        a, sx0, sy0 = add_matte(d, (72, 192, 210, 216))
        a_seg0 = a if a_seg0 is None else a_seg0
    W(name="Battery Segments", type="frame_gauge", prop="soc", x=sx0, y=sy0, asset_base=a_seg0, asset_count=11, min=0, max=100)

    soc = digit_tiles(6, 168 - F[6]["glyphs"][ord("0")]["adv_x"], 154, ORANGE, False)
    a_soc = bank.add_run(soc["tiles"])
    W(name="SOC", type="digits", prop="soc", x=soc["x0"] + soc["adv_t"], y=soc["y0"], w=soc["adv_t"], align="right",
      asset_base=a_soc, asset_count=3)

    rng = digit_tiles(4, 152 - F[4]["glyphs"][ord("0")]["adv_x"], 234, INK, False)
    a_rng = bank.add_run(rng["tiles"])
    W(name="Range", type="digits", prop="range", x=rng["x0"] + rng["adv_t"], y=rng["y0"], w=rng["adv_t"], align="right",
      asset_base=a_rng, asset_count=3)

    # ---------------- gear hexagon (frame per N3 gear id)
    a_gear = None
    for g in N3_GEARS:
        col, zh, en, spi = GEAR_STYLE[g]

        def d(fb, col=col, zh=zh, en=en, spi=spi):
            vm._draw_hex_cell(fb, 686.0, 146.0, 48.0, (18, 9, 26, 183), col, 0)
            vm._draw_hex_cell(fb, 686.0, 146.0, 38.0, (0, 0, 0, 0), col, 0)
            sp = SP[spi]
            bx0, by0, bx1, by1 = sp["img"].getbbox()
            vm._paste_a8(fb, sp["img"], int(686 - (bx0 + bx1) / 2), int(146 - (by0 + by1) / 2), col)
            text(fb, 1, 684, 206, col, 2, zh)
            text(fb, 0, 690, 207, col, 0, en)
        a, gx0, gy0 = add_matte(d, (630, 92, 752, 216))
        a_gear = a if a_gear is None else a_gear
    W(name="Gear Hex", type="frame_gauge", prop="gear", x=gx0, y=gy0, asset_base=a_gear, asset_count=7, min=0, max=6)

    # ---------------- output kW (frame per 100 W, scanline font)
    pwr_n = (PWR_MAX - PWR_MIN) // 100 + 1
    a_pwr = None
    for k in range(pwr_n):
        v = PWR_MIN + k * 100
        s = f"{v / 1000:.1f}" if v >= 0 else f"-{abs(v) / 1000:.1f}"
        L = Layer()
        L.a8_text(F[5], 706, 272, INK, 2, s, scanline=False)
        im, px0, py0 = tcrop(down(L.im), 590, 248, 712, 298)
        a = bank.add(scan(im, py0), colors=32)
        a_pwr = a if a_pwr is None else a_pwr
    W(name="Output kW", type="frame_gauge", prop="power", x=px0, y=py0, asset_base=a_pwr, asset_count=pwr_n,
      min=PWR_MIN - 50, max=PWR_MAX - 50)

    # ---------------- vertical output column (frame per 250 W incl. regen)
    bar_n = (BAR_MAX_W - BAR_MIN_W) // BAR_STEP + 1
    a_bar = None
    for k in range(bar_n):
        v = BAR_MIN_W + k * BAR_STEP

        def d(fb, v=v):
            vm._draw_seg_bar(fb, 814, 52, 22, 336, 0, max(0, v) / BAR_MAX_W, 0.0, ORANGE, 0.1, RED)
        if v < 0:
            def d(fb, v=v):  # noqa: F811
                vm.arg[4] = -v / -BAR_MIN_W
                vm._draw_seg_bar(fb, 814, 52, 22, 336, 0, 0.0, 0.0, ORANGE, 0.1, RED)
        im, bx0, by0 = tcrop(down(matte(d)), 810, 49, 840, 391)
        a = bank.add(im, 32)
        a_bar = a if a_bar is None else a_bar
    W(name="Output Column", type="frame_gauge", prop="power", x=bx0, y=by0, asset_base=a_bar, asset_count=bar_n,
      min=BAR_MIN_W - BAR_STEP // 2, max=BAR_MAX_W - BAR_STEP // 2)

    # ---------------- top bar: clock, wifi bars, BT
    adv4 = F[4]["glyphs"][ord("0")]["adv_x"]
    colon_x = 18 + 2 * adv4
    hh = digit_tiles(4, colon_x - adv4, 16, ORANGE, False)
    a_hh = bank.add_run(hh["tiles"])
    W(name="Hour", type="digits", prop="hour", x=hh["x0"] + hh["adv_t"], y=hh["y0"], w=hh["adv_t"], align="right",
      asset_base=a_hh, asset_count=2)
    mm = digit_tiles(4, colon_x + F[4]["glyphs"][ord(":")]["adv_x"], 16, ORANGE, False)
    W(name="Minute", type="digits", prop="minute", x=mm["x0"], y=mm["y0"], w=mm["adv_t"], asset_base=a_hh,
      asset_count=2, zero_pad_2=True)
    clock_lbl = Layer()
    clock_lbl.a8_text(F[4], colon_x, 16, ORANGE, 0, ":")
    bg_img_rgba = bg_img.convert("RGBA")
    bg_img_rgba.alpha_composite(down(clock_lbl.im))

    def wifi(fb, on: bool):
        a = 242 if on else 60
        for i, x in enumerate((86, 91, 96, 101)):
            vm._fill_rect_alpha(fb, x, 17 - 3 * i, x + 3, 22, (242, 145, 51, a))
    a_wifi, wx0, wy0 = add_matte(lambda fb: wifi(fb, False), (84, 6, 106, 24))
    add_matte(lambda fb: wifi(fb, True), (84, 6, 106, 24))
    W(name="WiFi", type="frame_gauge", prop="wifi", x=wx0, y=wy0, asset_base=a_wifi, asset_count=2, min=0, max=1)
    bt_pos = (112, 6)
    a_bt, btx0, bty0 = add_matte(lambda fb: vm._paste_a8(fb, SP[9]["img"], *bt_pos, (90, 80, 100, 255)), (110, 4, 130, 28))
    add_matte(lambda fb: vm._paste_a8(fb, SP[9]["img"], *bt_pos, (56, 150, 255, 255)), (110, 4, 130, 28))
    W(name="BT", type="frame_gauge", prop="bt", x=btx0, y=bty0, asset_base=a_bt, asset_count=2, min=0, max=1)

    # ---------------- bottom-left: lamps (燈) and system warnings (警)
    lamp_defs = [("lamp_pos", "pos", GREEN), ("lamp_low", "low", GREEN), ("lamp_high", "high", (56, 150, 255, 255)),
                 ("lamp_fog", "fog", GREEN)]
    for i, (prop, kind, col) in enumerate(lamp_defs):
        a = bank.add_run([icon(kind, (90, 62, 40, 255)), icon(kind, col)])
        W(name=f"Lamp {prop}", type="frame_gauge", prop=prop, x=28 + i * 13, y=245, asset_base=a, asset_count=2,
          min=0, max=1)
    sys_ok = Layer()
    sys_ok.a8_text(F[0], 172, 444, GREEN, 0, "SYS OK")
    im, sx0, sy0 = tcrop(down(sys_ok.im), 170, 434, 250, 454)
    w_ok = W(name="System OK", type="icon", prop="fault_mask", x=sx0, y=sy0, asset_base=bank.add(im))
    R(w_ok, "fault_mask", "!=", 0, "show", 0)
    fx = 172
    for code, bit in (("ECU", 1), ("ABS", 2), ("CHG", 4), ("TMP", 24)):
        L = Layer()
        L.a8_text(F[0], fx, 444, RED, 0, code)
        im, cx0, cy0 = tcrop(down(L.im), fx - 2, 434, fx + 30, 454)
        wi = W(name=f"Fault {code}", type="icon", prop="fault_mask", visible=False, x=cx0, y=cy0, asset_base=bank.add(im))
        R(wi, "fault_mask", "bit", bit, "show", 1)
        fx += 30

    # ---------------- bottom-right: TCS (replaces ODO)
    a_tcs = None
    for txt, col in (("OFF", GRAY), ("ON", INK)):
        L = Layer()
        L.a8_text(F[0], 714, 456, ORANGE2, 2, "TCS")
        L.a8_text(F[1], 814, 454, col, 2, txt)
        im, tx0, ty0 = tcrop(down(L.im), 680, 438, 820, 470)
        a = bank.add(im)
        a_tcs = a if a_tcs is None else a_tcs
    w_tcs = W(name="TCS", type="frame_gauge", prop="tcs", visible=False, x=tx0, y=ty0, asset_base=a_tcs, asset_count=2,
              min=0, max=1)
    R(w_tcs, "tcs", ">=", 0, "show", 1)

    # ---------------- top-right status icons (replaces ambient temperature)
    for i, (prop, kind) in enumerate((("cruise", "cruise"), ("park", "park"), ("charging", "charge"))):
        wi = W(name=f"Status {prop}", type="icon", prop=prop, visible=False, x=430 + i * 15, y=3,
               asset_base=bank.add(icon(kind, GREEN if kind != "park" else ORANGE)))
        R(wi, prop, "==", 1, "show", 1)

    # ---------------- speed: ghost zeros + scanline digits
    f7 = F[7]
    adv7 = f7["glyphs"][ord("0")]["adv_x"]
    start_x = 427 - adv7 * 1.5
    spd = digit_tiles(7, start_x + 2 * adv7, 190, INK, True, ghost_col=(238, 229, 214, 34))
    a_ghost = bank.add(spd["ghost"])
    w_g100 = W(name="Ghost 100", type="icon", prop="speed", x=spd["x0"] - 2 * spd["adv_t"], y=spd["y0"], asset_base=a_ghost)
    w_g10 = W(name="Ghost 10", type="icon", prop="speed", x=spd["x0"] - spd["adv_t"], y=spd["y0"], asset_base=a_ghost)
    R(w_g100, "speed", ">=", 100, "show", 0)
    R(w_g10, "speed", ">=", 10, "show", 0)
    a_spd = bank.add_run(spd["tiles"])
    W(name="Speed", type="digits", prop="speed", x=spd["x0"] + spd["adv_t"], y=spd["y0"], w=spd["adv_t"], align="right",
      asset_base=a_spd, asset_count=3)

    # ---------------- park / charge overlays (crossing hazard tapes + plate)
    dim = Layer((TW, TH))
    dim.rect(0, 0, TW, round((419 - 31) * SY), (13, 5, 20, 107))
    w_dim = W(name="Park Dim", type="icon", prop="gear", visible=False, x=0, y=round(31 * SY),
              asset_base=bank.add(dim.im.crop((0, 0, TW, round((419 - 31) * SY))), 8))
    for prop, op, thr in (("gear", "==", 6), ("park", "==", 1), ("charging", "==", 1)):
        R(w_dim, prop, op, thr, "show", 1)

    def overlay(name: str, stripe, panel_col, plate_spr: int, caption: str, show_on, hide_on=None) -> None:
        for ya, yb, sc in ((194.0, 240.0, 67.2), (238.0, 192.0, -67.2)):
            a, ox, oy = add_matte(lambda fb, ya=ya, yb=yb, sc=sc: hazard_tape(fb, ya, yb, 34.0, sc, TAPE_BG, stripe, 255, TAPE_BG),
                                  (0, 170, 854, 264), colors=32)
            wi = W(name=f"{name} Tape", type="icon", prop="gear", visible=False, x=ox, y=oy, asset_base=a)
            for p, o, t in show_on:
                R(wi, p, o, t, "show", 1)
            for p, o, t in hide_on or ():
                R(wi, p, o, t, "show", 0)

        def plate(fb):
            vm._draw_chamfer_panel(fb, 250.0, 156.0, 354.0, 92.0, 0.0, (10, 4, 14, 239), panel_col, 2.0, 2)
            sp = SP[plate_spr]
            vm._paste_a8(fb, sp["img"], int(427 - sp["w"] / 2), int(192 - sp["h"] / 2 - 6), INK)
            text(fb, 0, 427, 228, panel_col, 1, caption)
        a, ox, oy = add_matte(plate, (248, 154, 606, 250), colors=48)
        wi = W(name=f"{name} Plate", type="icon", prop="gear", visible=False, x=ox, y=oy, asset_base=a)
        for p, o, t in show_on:
            R(wi, p, o, t, "show", 1)
        for p, o, t in hide_on or ():
            R(wi, p, o, t, "show", 0)

    overlay("Park", TAPE_Y, ORANGE, 6, "PARKED · 動力停止", [("gear", "==", 6), ("park", "==", 1)], [("charging", "==", 1)])
    overlay("Charge", GREEN_T, GREEN, 8, "CHARGING · 外部充電中", [("charging", "==", 1)])

    # ---------------- top badge
    def badge(kind: str):
        def d(fb):
            if kind == "ready":
                vm._draw_chamfer_panel(fb, 362.0, 4.0, 124.0, 24.0, 6.0, (120, 235, 40, 249), GREEN, 0.0, 1)
                text(fb, 1, 427, 16, (0, 0, 0, 255), 1, "READY")
                return
            fill, col, zh, en = {
                "park": ((10, 4, 14, 234), ORANGE, "駐車", "PARK"),
                "chg": ((24, 64, 12, 239), GREEN, "充電", "CHG"),
                "max": ((70, 8, 14, 239), RED, "全力", "MAX"),
            }[kind]
            vm._draw_chamfer_panel(fb, 358.0, 4.0, 138.0, 24.0, 0.0, fill, col, 2.0, 2)
            text(fb, 1, 408, 16, col, 1, zh)
            text(fb, 0, 447, 16, INK, 1, en)
        return d
    a_badge = None
    for k in ("ready", "park", "chg", "max"):
        a, bdx, bdy = add_matte(badge(k), (354, 1, 500, 31))
        a_badge = a if a_badge is None else a_badge
    w_badge = W(name="Status Badge", type="icon", prop="gear", x=bdx, y=bdy, asset_base=a_badge)
    R(w_badge, "gear", "==", 6, "set_asset", a_badge + 1)
    R(w_badge, "park", "==", 1, "set_asset", a_badge + 1)
    R(w_badge, "power", ">=", BOOST_W, "set_asset", a_badge + 3)
    R(w_badge, "charging", "==", 1, "set_asset", a_badge + 2)

    # ---------------- boost: nitro-style warning tapes when output is near the top of the column
    for spr, tapes, box in ((0, ((14.0, 68.0, 36.0, 163.2), (76.0, 18.0, 36.0, -163.2)), (0, 0, 854, 98)),
                            (2, ((392.0, 436.0, 32.0, -163.2), (454.0, 412.0, 32.0, 163.2)), (0, 388, 854, 480))):
        def d(fb, tapes=tapes, spr=spr):
            for yl, yr, th, sc in tapes:
                hazard_tape(fb, yl, yr, th, sc, TAPE_BG, TAPE_Y, spr, TAPE_BG)
        a, ox, oy = add_matte(d, box, colors=24)
        wi = W(name="Boost Tapes", type="icon", prop="power", visible=False, x=ox, y=oy, asset_base=a)
        R(wi, "power", ">=", BOOST_W, "show", 1)

    # ---------------- turn signals (EVA-styled chevrons beside the badge; always on top)
    def chevrons(fb, right: bool):
        for i in range(2):
            x = (340 - i * 14) if not right else (514 + i * 14)
            s = -1 if not right else 1
            pts = [(x, 6), (x + 7 * s, 6), (x + 17 * s, 16), (x + 7 * s, 26), (x, 26), (x + 10 * s, 16)]
            vm._draw_poly_rgba(fb, pts, fill=GREEN, stroke=None)
    a_tl, tlx, tly = add_matte(lambda fb: chevrons(fb, False), (304, 4, 344, 28))
    a_tr, trx, try_ = add_matte(lambda fb: chevrons(fb, True), (510, 4, 550, 28))
    w_tl = W(name="Turn L", type="icon", prop="turn_l", visible=False, x=tlx, y=tly, asset_base=a_tl)
    w_tr = W(name="Turn R", type="icon", prop="turn_r", visible=False, x=trx, y=try_, asset_base=a_tr)
    R(w_tl, "turn_l", "==", 1, "blink", 700)
    R(w_tr, "turn_r", "==", 1, "blink", 700)

    # ---------------- background finalize (clock colon baked in)
    bg_img = bg_img_rgba.convert("RGB")
    bg_files["bg/base.jpg"] = jpeg_bytes(bg_img, 64 * 1024)

    theme = {
        "name": "EVA 战术蜂窝 (4.3\" replica)",
        "slug": "eva_system01_43",
        "theme_id": 0x45564131,
        "keep_stock_safety_bar": False,
        "shift_pause_anim": True,
        "background": {"mode": "anim_roi", "fps": SCOPE_FPS, "frame_count": SCOPE_FRAMES,
                       "roi": [rx0, ry0, rx1 - rx0, ry1 - ry0], "color": "#%02X%02X%02X" % BG_RGB},
        "palette": [],
        "widgets": widgets,
        "rules": rules,
    }

    def bg_at(k: int) -> Image.Image:
        im = bg_img.copy()
        im.paste(frames_t[k].crop((rx0, ry0, rx1, ry1)).convert("RGB"), (rx0, ry0))
        return im

    scenes = [
        ("駐車 P", dict(gear=6, park=1, speed=0, power=0, soc=76, range=41, hour=13, minute=18, bt=1, wifi=1, tcs=1)),
        ("A 助力 · 0 km/h", dict(gear=1, speed=0, power=0, soc=76, range=41, hour=13, minute=18, bt=1, wifi=1, tcs=1, lamp_low=1, lamp_pos=1)),
        ("D 標準 28 · 1.3 kW", dict(gear=4, speed=28, power=1300, soc=76, range=41, hour=13, minute=18, bt=1, tcs=1, lamp_low=1)),
        ("S 運動 41 · 右转", dict(gear=5, speed=41, power=2600, soc=74, range=39, hour=13, minute=21, turn_r=1, tcs=1, lamp_high=1)),
        ("X1 極速 46 · 4.6 kW", dict(gear=2, speed=46, power=4600, soc=70, range=36, hour=13, minute=25, tcs=1)),
        ("S 24 · 回收 -0.9 kW", dict(gear=5, speed=24, power=-900, regen=1, soc=69, range=35, hour=13, minute=26, tcs=0)),
        ("充電 58%", dict(gear=6, park=1, speed=0, power=0, soc=58, range=30, hour=22, minute=40, charging=1)),
        ("低電量 15% · 故障", dict(gear=0, speed=7, power=300, soc=15, range=6, hour=9, minute=2, fault_mask=3, cruise=1, lamp_fog=1)),
        ("X2 112 · 無效時鐘", dict(gear=3, speed=112, power=3900, soc=52, range=22, hour=-1, minute=-1)),
    ]
    frames = [(t, render_engine(theme, bank.images, bg_at(i % SCOPE_FRAMES), p, now_ms=100)) for i, (t, p) in enumerate(scenes)]
    OUT.mkdir(parents=True, exist_ok=True)
    contact_sheet(frames, cols=3, scale=2).save(OUT / "preview_sheet.png")
    for i, (_, im) in enumerate(frames):
        im.save(OUT / f"preview_{i}.png")
    info = package(OUT, theme, bank, bg_files, frames[2][1])
    print("EVA", info, "base", len(bg_files["bg/base.jpg"]), "roi", max(len(v) for k, v in bg_files.items() if k != "bg/base.jpg"))
    print(validate([OUT / "active.rfs", OUT / f"{theme['slug']}.nbtheme"]))


if __name__ == "__main__":
    build()
