"""KTM 赛道 · 大数字 (ktm_track_big) -> Ninebot N3 4.3" custom theme replica."""
from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parent))
from nbt_common import (  # noqa: E402
    DH, DW, N3_GEARS, ROOT, SX, SY, TH, TW, AssetBank, Layer, contact_sheet, jpeg_bytes, load_ntm, package,
    render_engine, ttf, validate,
)

INK = (244, 244, 242, 255)
GRAY = (140, 140, 140, 255)
GHOST = (44, 44, 44, 255)
LINE = (46, 46, 46, 255)
TRACK = (34, 34, 34, 255)
TAPE_BG = (11, 11, 11, 255)
TAPE_EDGE = (40, 40, 40, 255)
TICK = (69, 69, 69, 255)
LABEL = (122, 122, 122, 255)
ACC = (255, 95, 31, 255)
HOT = (255, 42, 26, 255)
HOT_BG = (90, 14, 8, 255)
REGEN = (69, 230, 122, 255)
REGEN_BG = (16, 44, 26, 255)
DARK = (26, 26, 26, 255)
BLACK = (0, 0, 0, 255)
BEAM = (56, 180, 255, 255)

TAPE_MAX_W = 4000          # fixed full-scale (original auto-scales from 2000 W upward)
HOT_W = 3400               # 85 % of full scale -> "满功率"
REGEN_FULL_W = 1500
# frame_gauge floors its frame index, so gauge min/max are shifted by half a step (-50 W) to round to nearest.
TAPE_MIN, TAPE_STEP = -1500, 100
PWR_MIN, PWR_MAX = -2000, 6000

LADDER = ["X2", "X1", "S", "D", "E", "A", "P"]
MODE_NAME = {"E": "节能", "A": "助力", "X1": "极速", "X2": "狂暴", "D": "标准", "S": "运动", "P": "驻车"}

OUT = ROOT / "out/ktm_track_big"


def T() -> Layer:
    return Layer((TW, TH))


def crop(layer: Layer | Image.Image, x: int, y: int, w: int, h: int) -> Image.Image:
    im = layer.im if isinstance(layer, Layer) else layer
    return im.crop((x, y, x + w, y + h))


def fade(c: tuple, a: float) -> tuple:
    return c[:3] + (int(c[3] * a),)


# ---------------------------------------------------------------- fonts
F_TOP = ttf("chakra600", 11)
F_SMALL = ttf("chakra600", 10)
F_TAPE = ttf("chakra600", 10)
F_UNIT = ttf("chakra500", 9)
F_BIG = ttf("chakra700", 36)
F_BADGE = ttf("chakra700", 8)
F_CJK = ttf("hira6", 10)
F_CJK_S = ttf("hira6", 9)

# ---------------------------------------------------------------- geometry (target px)
TOP_LINE_Y, BOT_LINE_Y = 20, 251
TAPE_X0, TAPE_X1, TAPE_Y0, TAPE_Y1 = 11, 469, 143, 186
TAPE_CROP = (9, 139, 463, 51)
SPD_BAR = (266, 131, 203, 2)
PWR_BASE_Y = 238
SOC_X, SOC_TILE_Y = 186, 209
BADGE = (212, 4, 56, 13)
TURN_L, TURN_R = (176, 4, 31, 13), (273, 4, 31, 13)


def speed_tiles(pkg) -> tuple[list[Image.Image], Image.Image, int, int, int]:
    """Big speed digits from the original F6 glyphs (opaque black cells) + ghost slashed-zero cell."""
    f6 = pkg.fonts[6]
    adv = f6["glyphs"][ord("0")]["adv_x"]
    cx, cy = 654.0, 100.0
    start_x = cx - adv * 1.5
    base = cy - f6["line_h"] / 2 + f6["ascent"]
    d_top, d_bot = 46, 210
    adv_t = round(adv * SX)
    cell_h = round((d_bot - d_top) * SY)

    def cell(ch: str, col, slash: bool = False) -> Image.Image:
        L = Layer((adv, d_bot - d_top), fill=BLACK)
        g = f6["glyphs"][ord(ch)]
        L.mask(g["img"], g["off_x"], base - d_top + g["off_y"], col)
        if slash:
            L.line([(491 - start_x, 202.5 - d_top), (581 - start_x, 54.5 - d_top)], GHOST, 13)
        return L.im.resize((adv_t, cell_h), Image.Resampling.LANCZOS)

    tiles = [cell(str(d), INK) for d in range(10)]
    dash = Layer((adv, d_bot - d_top), fill=BLACK)
    dash.rect(adv * 0.18, (base - d_top) - 70, adv * 0.82, (base - d_top) - 52, INK)
    tiles.append(dash.im.resize((adv_t, cell_h), Image.Resampling.LANCZOS))
    right = round((cx + adv * 1.5) * SX)
    return tiles, cell("0", GHOST, slash=True), adv_t, right, round(d_top * SY)


def digit_run(font, col, adv: int, h: int, base: int, suffix: tuple | None = None) -> list[Image.Image]:
    out = []
    for ch in "0123456789-":
        L = Layer((adv, h))
        L.text(font, adv / 2, base, col, ch, anchor="ms")
        out.append(L.im)
    if suffix:
        text, f, c, w = suffix
        L = Layer((w, h))
        L.text(f, 3, base, c, text, anchor="ls")
        out.append(L.im)
    return out


def gear_frames(pkg) -> list[Image.Image]:
    sprite_of = {"P": 0, "A": 1, "E": 2, "D": 3, "S": 4, "X1": 5, "X2": 6}
    frames = []
    for g in N3_GEARS:
        sp = pkg.sprites[sprite_of[g]]
        bx0, by0, bx1, by1 = sp["img"].getbbox()
        L = Layer((DW, DH))
        L.sprite(sp, 100 - (bx0 + bx1) / 2, 130 - (by0 + by1) / 2, INK if g == "P" else ACC)
        frames.append(crop(L.down(), 7, 27, 94, 94))
    return frames


def ladder_frames() -> list[Image.Image]:
    frames = []
    cx, cy, step = 111, 74, 16
    for g in N3_GEARS:
        L = T()
        pos = LADDER.index(g)
        for k in range(-2, 3):
            j = pos + k
            if 0 <= j < len(LADDER):
                col = INK if k == 0 else fade(GRAY, 0.76 if abs(k) == 1 else 0.28)
                L.text(F_SMALL, cx, cy + k * step + 4, col, LADDER[j], anchor="ms")
        L.box_outline(cx - 8, cy - 7, cx + 8, cy + 7, INK if g == "P" else ACC, 1)
        frames.append(crop(L, 100, 36, 24, 78))
    return frames


def tape_frame(value_w: int | None = None, regen_w: int = 0, soc: int | None = None) -> Image.Image:
    """Full-width inverted power tape (or green SOC charge tape when `soc` is given)."""
    L = T()
    x0, x1, y0, y1 = TAPE_X0, TAPE_X1, TAPE_Y0, TAPE_Y1
    w = x1 - x0
    L.rect(x0, y0, x1, y1, TAPE_BG)
    if soc is None:
        hot = value_w is not None and value_w >= HOT_W
        fill_x = x0 + w * max(0, min(TAPE_MAX_W, value_w or 0)) / TAPE_MAX_W
        zone_x = x0 + w * 7 / 8
        if regen_w > 0:
            rx = x0 + w * min(regen_w, REGEN_FULL_W) / REGEN_FULL_W
            L.rect(x0, y0, rx, y1, REGEN_BG)
            L.rect(x0, y1 - 4, rx, y1, REGEN)
        n_ticks = 32
        for i in range(n_ticks + 1):
            tx = round(x0 + i * w / n_ticks)
            tx = min(tx, x1 - 1)
            major = i % 4 == 0
            in_zone = tx >= zone_x - 0.5
            inside = tx < fill_x
            col = DARK if inside else (ACC if in_zone else TICK)
            L.rect(tx, y0 + (24 if major else 30), tx + 1, y1 - 1, col)
        if fill_x > x0 + 0.5:
            fill_col = HOT if hot else INK
            L.rect(x0, y0, min(fill_x, zone_x), y1, fill_col)
            if fill_x > zone_x:
                L.rect(zone_x, y0, fill_x, y1, HOT if hot else ACC)
            for i in range(n_ticks + 1):
                tx = min(round(x0 + i * w / n_ticks), x1 - 1)
                if tx < fill_x:
                    L.rect(tx, y0 + (24 if i % 4 == 0 else 30), tx + 1, y1 - 1, DARK)
        for m in range(8):
            v = m * 0.5
            lx = x0 + m * w / 8
            in_fill = lx < fill_x - 6
            col = (20, 20, 20, 255) if in_fill else (ACC if m == 7 else LABEL)
            txt = "0" if m == 0 else f"{v:.1f}"
            L.text(F_TAPE, lx + 3 if m == 0 else lx, y0 + 13, col, txt, anchor="ls" if m == 0 else "ms")
        L.box_outline(x0, y0, x1, y1, TAPE_EDGE, 1)
        L.box_outline(round(zone_x), y0, x1, y1, ACC, 1)
        if fill_x > x0 + 0.5:
            px = round(min(fill_x, x1)) - 1
            L.rect(px, y0 - 2, px + 2, y1 + 2, ACC if not hot else INK)
    else:
        fx = x0 + w * soc / 100
        L.rect(x0, y0, fx, y1, REGEN_BG)
        L.rect(x0, y1 - 6, fx, y1, REGEN)
        for i in range(21):
            tx = min(round(x0 + i * w / 20), x1 - 1)
            L.rect(tx, y0 + (24 if i % 4 == 0 else 30), tx + 1, y1 - 1, REGEN if tx < fx else TICK)
        for m in range(6):
            lx = x0 + m * w / 5
            txt = str(m * 20)
            anchor = "ls" if m == 0 else ("rs" if m == 5 else "ms")
            L.text(F_TAPE, lx + (3 if m == 0 else -3 if m == 5 else 0), y0 + 13, REGEN if lx <= fx else LABEL, txt, anchor=anchor)
        L.box_outline(x0, y0, x1, y1, REGEN, 1)
        if fx > x0:
            L.rect(round(fx) - 1, y0 - 2, round(fx) + 1, y1 + 2, INK)
    return crop(L, *TAPE_CROP)


def power_frame(v_display: int) -> Image.Image:
    L = Layer((100, 36))
    kw = v_display / 1000
    txt = f"{kw:.1f}" if v_display >= 0 else f"-{abs(kw):.1f}"
    col = REGEN if v_display < 0 else (HOT if v_display >= HOT_W else INK)
    adv = L.text(F_BIG, 1, 30, col, txt, anchor="ls")
    L.text(F_UNIT, adv + 7, 30, GRAY, "kW", anchor="ls")
    return L.im


def badge_frames() -> list[Image.Image]:
    x, y, w, h = BADGE
    out = []
    # READY
    L = Layer((w, h), fill=ACC)
    L.text(F_BADGE, w / 2, h / 2 + 0.5, BLACK, "READY", anchor="mm", spacing=2.6)
    out.append(L.im)
    # P 驻车
    L = Layer((w, h), fill=BLACK)
    L.box_outline(0, 0, w, h, INK, 1)
    L.text(F_BADGE, 13, h / 2 + 0.5, INK, "P", anchor="mm")
    L.text(F_CJK_S, 32, h / 2 + 0.5, INK, "驻车", anchor="mm")
    out.append(L.im)
    # 满功率
    L = Layer((w, h), fill=HOT_BG)
    L.box_outline(0, 0, w, h, HOT, 1)
    L.text(F_CJK_S, w / 2, h / 2 + 0.5, (255, 90, 70, 255), "满功率", anchor="mm")
    out.append(L.im)
    # 充电中
    L = Layer((w, h), fill=BLACK)
    L.box_outline(0, 0, w, h, REGEN, 1)
    L.text(F_CJK_S, w / 2, h / 2 + 0.5, REGEN, "充电中", anchor="mm")
    out.append(L.im)
    return out


def turn_box(right: bool) -> Image.Image:
    _, _, w, h = TURN_L
    S = 4
    L = Layer((w * S, h * S), fill=(10, 34, 18, 255))
    L.box_outline(0, 0, w * S, h * S, REGEN, S)
    for i in range(3):
        cx = (8 + i * 8) * S if not right else (w - 8 - i * 8) * S
        d = 3 * S if not right else -3 * S
        cy = h * S / 2
        pts = [(cx + d, cy - 3.5 * S), (cx, cy), (cx + d, cy + 3.5 * S)]
        L.line(pts, fade(REGEN, 1.0 - i * 0.25), 2 * S)
    return L.im.resize((w, h), Image.Resampling.LANCZOS)


def icon(kind: str, col) -> Image.Image:
    S, N = 4, 12
    L = Layer((N * S, N * S))
    if kind in ("high", "low", "fog"):
        dr = ImageDraw.Draw(L.im)
        dr.chord([18, 6, 46, 42], -90, 90, fill=col)
        dr.rectangle([18, 6, 24, 42], fill=col)
        for k, yy in enumerate((10, 19, 28, 37)):
            if kind == "low":
                dr.line([(2, yy + 6), (14, yy)], fill=col, width=4)
            else:
                dr.line([(2, yy), (14, yy)], fill=col, width=4)
        if kind == "fog":
            pts = [(8 + 3 * ((-1) ** k), 4 + k * 5) for k in range(9)]
            dr.line(pts, fill=col, width=3)
    elif kind == "pos":
        dr = ImageDraw.Draw(L.im)
        dr.chord([14, 12, 34, 36], -90, 90, fill=col)
        dr.chord([14, 12, 34, 36], 90, 270, fill=col)
        for yy in (14, 24, 34):
            dr.line([(2, yy), (10, yy)], fill=col, width=4)
            dr.line([(38, yy), (46, yy)], fill=col, width=4)
    elif kind == "cruise":
        dr = ImageDraw.Draw(L.im)
        dr.arc([4, 6, 44, 46], 150, 30, fill=col, width=5)
        dr.line([(24, 28), (36, 14)], fill=col, width=5)
        dr.ellipse([20, 24, 28, 32], fill=col)
    elif kind == "park":
        dr = ImageDraw.Draw(L.im)
        dr.rounded_rectangle([3, 3, 45, 45], radius=8, outline=col, width=4)
        L.text(ttf("chakra700", 34), 24, 25, col, "P", anchor="mm")
    elif kind == "charge":
        L.poly([(28, 2), (8, 27), (22, 27), (18, 46), (40, 19), (26, 19), (32, 2)], fill=col)
    return L.im.resize((N, N), Image.Resampling.LANCZOS)


def fault_badge(text: str, col) -> Image.Image:
    w = 30 if len(text) > 3 else 25
    L = Layer((w, 12), fill=(col[0] // 5, col[1] // 6, col[2] // 6, 255))
    L.box_outline(0, 0, w, 12, col, 1)
    L.text(F_BADGE, w / 2, 6.5, col, text, anchor="mm", spacing=0.6)
    return L.im


def label_frame(w: int, h: int, parts: list[tuple]) -> Image.Image:
    L = Layer((w, h))
    for x, y, font, col, txt, anchor in parts:
        L.text(font, x, y, col, txt, anchor=anchor)
    return L.im


def build() -> None:
    pkg = load_ntm("ktm_track_big")
    bank = AssetBank()
    widgets: list[dict] = []
    rules: list[dict] = []

    def W(**kw) -> int:
        widgets.append(kw)
        return len(widgets) - 1

    def R(widget: int, prop: str, op: str, threshold: int, action: str, param: int = 0) -> None:
        rules.append({"widget": widget, "prop": prop, "op": op, "threshold": threshold, "action": action, "param": param})

    # ---------------- assets
    spd, ghost, spd_adv, spd_right, spd_y = speed_tiles(pkg)
    a_speed = bank.add_run(spd)
    a_small = bank.add_run(digit_run(F_TOP, INK, 7, 13, 10, ("km", F_UNIT, GRAY, 16)))
    soc_adv = 22
    a_soc = bank.add_run(digit_run(F_BIG, INK, soc_adv, 32, 29, ("%", F_SMALL, GRAY, 14)))
    a_soc_red = bank.add_run(digit_run(F_BIG, HOT, soc_adv, 32, 29, ("%", F_SMALL, GRAY, 14)))
    a_gear = bank.add_run(gear_frames(pkg))
    a_ladder = bank.add_run(ladder_frames())
    tape_n = (TAPE_MAX_W - TAPE_MIN) // TAPE_STEP + 1
    tape_imgs = []
    for k in range(tape_n):
        v = TAPE_MIN + k * TAPE_STEP
        tape_imgs.append(tape_frame(v, 0) if v >= 0 else tape_frame(0, -v))
    a_tape = bank.add_run(tape_imgs, colors=48)
    pwr_n = (PWR_MAX - PWR_MIN) // 100 + 1
    pwr_imgs = []
    for k in range(pwr_n):
        v = PWR_MIN + k * 100
        pwr_imgs.append(power_frame(v))
    a_pwr = bank.add_run(pwr_imgs, colors=32)
    regen_lbl = Layer((60, 14), fill=BLACK)
    regen_lbl.text(F_CJK_S, 0, 11, REGEN, "能量回收", "ls")
    a_regen_lbl = bank.add(regen_lbl.im)
    a_badge = bank.add_run(badge_frames())
    a_turn = bank.add_run([turn_box(False), turn_box(True)])
    lamp_defs = [("lamp_pos", "pos", REGEN), ("lamp_low", "low", REGEN), ("lamp_high", "high", BEAM),
                 ("lamp_fog", "fog", REGEN), ("cruise", "cruise", REGEN), ("park", "park", ACC),
                 ("charging", "charge", REGEN)]
    a_lamps = bank.add_run([icon(k, c) for _, k, c in lamp_defs])
    fault_defs = [("ECU", 1, (255, 62, 44, 255)), ("ABS", 2, (255, 158, 44, 255)), ("CHG", 4, (255, 62, 44, 255)),
                  ("TEMP", 24, (255, 62, 44, 255))]
    a_faults = bank.add_run([fault_badge(t, c) for t, _, c in fault_defs])
    conn = []
    for txt in ("BT", "WIFI"):
        for on in (0, 1):
            conn.append(label_frame(26, 12, [(0, 10, F_UNIT, INK if on else (64, 64, 64, 255), txt, "ls")]))
    a_conn = bank.add_run(conn)
    a_mode = bank.add_run([label_frame(70, 14, [(0, 11, F_CJK_S, GRAY, "挡位", "ls"), (24, 11, F_TOP, INK, g, "ls"),
                                                (24 + F_TOP.getlength(g) + 4, 11, F_CJK, INK, MODE_NAME[g], "ls")])
                           for g in N3_GEARS])
    a_tcs = bank.add_run([label_frame(50, 14, [(0, 11, F_UNIT, GRAY, "TCS", "ls"), (24, 11, F_TOP, c, t, "ls")])
                          for t, c in (("OFF", GRAY), ("ON", INK))])
    cp_status = (("未连接", (90, 90, 90, 255)), ("已连接", INK), ("投屏中", REGEN))
    # Bottom row: four items laid out by their widest content with equal gaps between them.
    rng_digit_dx = round(F_CJK_S.getlength("续航")) + 3
    widths = [
        max(24 + F_TOP.getlength(g) + 4 + F_CJK.getlength(MODE_NAME[g]) for g in N3_GEARS),
        F_UNIT.getlength("CarPlay") + 5 + 9 + max(F_CJK_S.getlength(t) for t, _ in cp_status),
        rng_digit_dx + 3 * 7 + 3 + F_UNIT.getlength("km"),
        24 + F_TOP.getlength("OFF"),
    ]
    gap = (TW - 2 * 9 - sum(widths)) / 3
    bot_x, x = [], 9.0
    for wd in widths:
        bot_x.append(round(x))
        x += wd + gap
    mode_x, cp_x, rng_x, tcs_x = bot_x
    cp_frames = []
    for status, col in cp_status:
        L = Layer((round(widths[1]) + 2, 14))
        x = L.text(F_UNIT, 0, 11, GRAY, "CarPlay", "ls") + 5
        if col == REGEN:
            L.rrect(x, 4, x + 6, 10, 3, fill=REGEN)
            x += 9
        L.text(F_CJK_S, x, 11, col, status, "ls")
        cp_frames.append(L.im)
    a_cp = bank.add_run(cp_frames)
    # Parking/side-stand keeps the last riding gear in TPROP_GEAR, and frame_gauge ignores set_asset,
    # so P is drawn by opaque overlays shown on park==1.
    p = N3_GEARS.index("P")
    a_park_overlay = bank.add_run([Image.alpha_composite(Image.new("RGBA", bank.images[a + p].size, BLACK), bank.images[a + p])
                                   for a in (a_gear, a_ladder, a_mode)])
    a_chg = bank.add_run([tape_frame(soc=s) for s in range(0, 101, 10)], colors=48)

    # ---------------- background
    bgL = T()
    bgL.rect(0, 0, TW, TH, BLACK)
    bgL.rect(0, TOP_LINE_Y, TW, TOP_LINE_Y + 1, LINE)
    bgL.rect(0, BOT_LINE_Y, TW, BOT_LINE_Y + 1, LINE)
    for i in range(3):
        bgL.im.paste(ghost, (spd_right - (3 - i) * spd_adv, spd_y))
    bgL.text(F_UNIT, 253, 128, GRAY, "km/h", anchor="rs")
    bgL.rect(SPD_BAR[0], SPD_BAR[1], SPD_BAR[0] + SPD_BAR[2], SPD_BAR[1] + SPD_BAR[3], TRACK)
    bgL.text(F_CJK_S, 14, 202, GRAY, "实时功率", anchor="ls")
    bgL.text(F_CJK_S, SOC_X, 202, GRAY, "电量", anchor="ls")
    bgL.text(F_TOP, 25, 15, INK, ":", anchor="ms")
    bgL.text(F_CJK_S, rng_x, 263, GRAY, "续航", anchor="ls")
    bg_img = bgL.im.convert("RGB")
    bg_files = {"bg/000.jpg": jpeg_bytes(bg_img, 64 * 1024)}

    # ---------------- widgets (z-order = index order)
    W(name="Speed Rail", type="bar", prop="speed", x=SPD_BAR[0], y=SPD_BAR[1], w=SPD_BAR[2], h=SPD_BAR[3],
      min=0, max=75, color="#F4F4F2")
    w_tape = W(name="Power Tape", type="frame_gauge", prop="power", x=TAPE_CROP[0], y=TAPE_CROP[1],
               asset_base=a_tape, asset_count=tape_n, min=TAPE_MIN - 50, max=TAPE_MAX_W - 50)
    w_chg = W(name="Charge Tape", type="frame_gauge", prop="soc", visible=False, x=TAPE_CROP[0], y=TAPE_CROP[1],
              asset_base=a_chg, asset_count=11, min=0, max=100)
    W(name="Gear Letter", type="frame_gauge", prop="gear", x=7, y=27, asset_base=a_gear, asset_count=7, min=0, max=6)
    W(name="Gear Ladder", type="frame_gauge", prop="gear", x=100, y=36, asset_base=a_ladder, asset_count=7, min=0, max=6)
    W(name="Speed", type="digits", prop="speed", x=spd_right, y=spd_y, w=spd_adv, align="right",
      asset_base=a_speed, asset_count=3)
    w_pwr = W(name="Power kW", type="frame_gauge", prop="power", x=13, y=PWR_BASE_Y - 30,
              asset_base=a_pwr, asset_count=pwr_n, min=PWR_MIN - 50, max=PWR_MAX - 50)
    w_regen = W(name="Regen Label", type="icon", prop="regen", visible=False, x=14, y=191, asset_base=a_regen_lbl)
    w_soc = W(name="SOC", type="digits", prop="soc", x=SOC_X, y=SOC_TILE_Y, w=soc_adv, asset_base=a_soc,
              asset_count=3, suffix_asset=True)
    w_soc_r = W(name="SOC Low", type="digits", prop="soc", visible=False, x=SOC_X, y=SOC_TILE_Y, w=soc_adv,
                asset_base=a_soc_red, asset_count=3, suffix_asset=True)
    W(name="Hour", type="digits", prop="hour", x=23, y=4, w=7, align="right", asset_base=a_small, asset_count=2)
    W(name="Minute", type="digits", prop="minute", x=27, y=4, w=7, asset_base=a_small, asset_count=2, zero_pad_2=True)
    W(name="Range", type="digits", prop="range", x=rng_x + rng_digit_dx, y=252, w=7, asset_base=a_small, asset_count=3, suffix_asset=True)
    lamp_x0 = 86
    for i, (prop, _, _) in enumerate(lamp_defs):
        wi = W(name=f"Lamp {prop}", type="icon", prop=prop, visible=False, x=lamp_x0 + i * 13, y=5,
               asset_base=a_lamps + i)
        R(wi, prop, "==", 1, "show", 1)
    w_tl = W(name="Turn L", type="icon", prop="turn_l", visible=False, x=TURN_L[0], y=TURN_L[1], asset_base=a_turn)
    w_tr = W(name="Turn R", type="icon", prop="turn_r", visible=False, x=TURN_R[0], y=TURN_R[1], asset_base=a_turn + 1)
    w_tll = W(name="Turn L Rail", type="box", prop="turn_l", visible=False, x=0, y=TOP_LINE_Y - 1, w=BADGE[0], h=2,
              color="#45E67A")
    w_trl = W(name="Turn R Rail", type="box", prop="turn_r", visible=False, x=BADGE[0] + BADGE[2], y=TOP_LINE_Y - 1,
              w=TW - BADGE[0] - BADGE[2], h=2, color="#45E67A")
    for wi, prop in ((w_tl, "turn_l"), (w_tr, "turn_r"), (w_tll, "turn_l"), (w_trl, "turn_r")):
        R(wi, prop, "==", 1, "blink", 840)
    w_badge = W(name="Status Badge", type="icon", prop="gear", x=BADGE[0], y=BADGE[1], asset_base=a_badge)
    R(w_badge, "gear", "==", 6, "set_asset", a_badge + 1)
    R(w_badge, "park", "==", 1, "set_asset", a_badge + 1)
    R(w_badge, "power", ">=", HOT_W, "set_asset", a_badge + 2)
    R(w_badge, "charging", "==", 1, "set_asset", a_badge + 3)
    W(name="BT", type="frame_gauge", prop="bt", x=434, y=6, asset_base=a_conn, asset_count=2, min=0, max=1)
    W(name="WIFI", type="frame_gauge", prop="wifi", x=448, y=6, asset_base=a_conn + 2, asset_count=2, min=0, max=1)
    fx = 312
    for i, (txt, bit, _) in enumerate(fault_defs):
        wi = W(name=f"Fault {txt}", type="icon", prop="fault_mask", visible=False, x=fx, y=5, asset_base=a_faults + i)
        R(wi, "fault_mask", "bit", bit, "show", 1)
        fx += 27 if len(txt) <= 3 else 32
    W(name="Mode Name", type="frame_gauge", prop="gear", x=mode_x, y=252, asset_base=a_mode, asset_count=7, min=0, max=6)
    W(name="CarPlay", type="frame_gauge", prop="cp_state", x=cp_x, y=252, asset_base=a_cp, asset_count=3, min=0, max=2)
    for k, (name, x, y) in enumerate((("Gear Letter P", 7, 27), ("Gear Ladder P", 100, 36), ("Mode Name P", mode_x, 252))):
        wi = W(name=name, type="icon", prop="park", visible=False, x=x, y=y, asset_base=a_park_overlay + k)
        R(wi, "park", "==", 1, "show", 1)
    w_tcs = W(name="TCS", type="frame_gauge", prop="tcs", visible=False, x=tcs_x, y=252, asset_base=a_tcs,
              asset_count=2, min=0, max=1)

    R(w_tape, "power", ">=", HOT_W, "pulse_opa", 250)
    R(w_pwr, "power", ">=", HOT_W, "pulse_opa", 250)
    R(w_chg, "charging", "==", 1, "show", 1)
    R(w_regen, "power", "<=", -100, "show", 1)
    R(w_soc, "soc", "<=", 20, "show", 0)
    R(w_soc, "soc", "<", 0, "show", 1)
    R(w_soc_r, "soc", "<=", 20, "show", 1)
    R(w_soc_r, "soc", "<", 0, "show", 0)
    R(w_tcs, "tcs", ">=", 0, "show", 1)

    theme = {
        "name": "KTM 赛道 · 大数字 (4.3\" replica)",
        "slug": "ktm_track_big_43",
        "theme_id": 0x4B544D31,
        "keep_stock_safety_bar": False,
        "shift_pause_anim": False,
        "background": {"mode": "static_full", "fps": 1, "frame_count": 1, "roi": [0, 0, TW, TH], "color": "#000000"},
        "palette": [],
        "widgets": widgets,
        "rules": rules,
    }

    scenes = [
        ("驻车 P（gear 仍为 D，park=1）", dict(gear=4, park=1, speed=0, power=0, soc=76, range=41, hour=13, minute=18, bt=1, tcs=1)),
        ("D 28 km/h · 后台投屏中", dict(gear=4, cp_state=2, speed=28, power=1300, soc=76, range=41, hour=13, minute=18, bt=1, wifi=1, lamp_low=1, lamp_pos=1, tcs=1)),
        ("S 41 · 左转", dict(gear=5, speed=41, power=2600, soc=74, range=39, hour=13, minute=21, turn_l=1, lamp_low=1, tcs=1)),
        ("X1 46 · 满功率 3.6 kW", dict(gear=2, speed=46, power=3600, soc=70, range=36, hour=13, minute=25, lamp_high=1, tcs=1)),
        ("S 24 · 回收 -0.9 kW", dict(gear=5, speed=24, power=-900, regen=1, soc=69, range=35, hour=13, minute=26, tcs=0)),
        ("X2 112 · 4.4 kW", dict(gear=3, speed=112, power=4400, soc=52, range=22, hour=9, minute=5, cruise=1)),
        ("充电 58%", dict(gear=6, speed=0, power=0, soc=58, range=30, hour=22, minute=40, charging=1, park=1)),
        ("低电量 15% · 故障", dict(gear=0, speed=7, power=300, soc=15, range=6, hour=18, minute=2, fault_mask=3, lamp_fog=1)),
        ("A 0 · 无效数据", dict(gear=1, speed=-1, power=0, soc=-1, range=-1, hour=-1, minute=-1)),
    ]
    frames = [(t, render_engine(theme, bank.images, bg_img, p, now_ms=100)) for t, p in scenes]
    OUT.mkdir(parents=True, exist_ok=True)
    sheet = contact_sheet(frames, cols=3, scale=2)
    sheet.save(OUT / "preview_sheet.png")
    for i, (_, im) in enumerate(frames):
        im.save(OUT / f"preview_{i}.png")
    info = package(OUT, theme, bank, bg_files, frames[1][1])
    print("KTM", info, "bg", len(bg_files["bg/000.jpg"]))
    print(validate([OUT / "active.rfs", OUT / f"{theme['slug']}.nbtheme"]))


if __name__ == "__main__":
    build()
