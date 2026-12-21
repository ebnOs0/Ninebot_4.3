"""Offline preview of the Asuka V38 星环 (Ring) home HUD, ported from firmware/V38/os2_v35/hud.h + tiles.h."""
from __future__ import annotations

import re
import sys
from pathlib import Path

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parent))
from nbt_common import ROOT, contact_sheet  # noqa: E402

SRC = Path("/Users/e0420000/Desktop/git/Ninebot_4.3/firmware/V38/os2_v35")


def parse_tables() -> tuple[list[int], dict[str, int], list[tuple[int, int]]]:
    text = (SRC / "tiles.h").read_text()
    adv = [int(v) for v in re.search(r"advances\[\]=\{([^}]*)\}", text).group(1).split(",")]
    names = [n.strip() for n in re.search(r"enum \{([^}]*)\};", text).group(1).split(",") if n.strip()]
    xy = [tuple(map(int, p)) for p in re.findall(r"\{(-?\d+),(-?\d+)\}", text.split("tile_xy")[1])]
    return adv, {n: i for i, n in enumerate(names)}, xy


ADV, R, XY = parse_tables()
TILES = {i: Image.open(SRC / f"hud{i:03d}.png").convert("RGBA") for i in range(len(XY))}
MODE = [0, 0, 3, 3, 1, 2, 0]   # N3 gear -> rim colour set (E, D, S, X)


def render(gear: int, speed: int, soc: int, rng: int, clock: str, regen: int = 0, wifi: int = 1, bt: int = 1,
           turn_l: int = 0, turn_r: int = 0) -> Image.Image:
    fb = Image.open(SRC / "ring.jpg").convert("RGBA")

    def tile(tid: int, x: int, y: int, opa: int = 255) -> None:
        if tid < 0 or opa <= 0:
            return
        im = TILES[tid]
        if opa < 255:
            im = im.copy()
            im.putalpha(im.getchannel("A").point(lambda a: a * opa // 255))
        fb.alpha_composite(im, (x, y))

    def fixed(tid: int, opa: int = 255) -> None:
        tile(tid, *XY[tid], opa)

    color = MODE[gear]
    dial_max = 70
    silver_end, color_span = dial_max * 54, dial_max * 46
    v = max(0, min(dial_max, speed))
    silver = (v * 100 * 8 + silver_end // 2) // silver_end
    if v and not silver:
        silver = 1
    colored = 0 if v * 100 <= silver_end else ((v * 100 - silver_end) * 14 + color_span // 2) // color_span
    if v < dial_max and colored == 14:
        colored = 13
    for i in range(8):
        fixed(R["R_silver0"] + i, 0 if i >= silver else 255)
    for i in range(14):
        fixed(R["R_rimE0"] + color * 14 + i, 0 if i >= colored else 255)
    fixed(R["R_regen"], 255 if regen else 0)

    count = 0 if speed < 0 else 3 if speed >= 100 else 2 if speed >= 10 else 1
    idx = 10 if count == 3 else 0
    d, w, s = [0, 0, 0], 0, speed
    for i in range(count - 1, -1, -1):
        d[i] = idx + s % 10
        s //= 10
        w += ADV[d[i]]
    left = 240 - w // 2
    for i in range(count):
        a = ADV[d[i]]
        tile(R["R_speed780"] + d[i], left + a // 2 - 39, 85)
        left += a
    fixed(R["R_unit0"] + regen)
    fixed(R["R_mode0"] + gear)
    fixed(R["R_battery"])

    def small_value(v: int, x: int, suffix: int) -> None:
        cnt = 3 if v >= 100 else (2 if v < 0 or v >= 10 else 1)
        div = 100 if cnt == 3 else 10 if cnt == 2 else 1
        for i in range(cnt):
            dg = 10 if v < 0 else v // div % 10
            tile(R["R_num0"] + dg, x - 1, 246)
            x += 5 if dg == 10 else 8
            div = max(1, div // 10)
        tile(R["R_suffix0"] + suffix, x + (2 if suffix else 0), 246)

    small_value(soc, 242, 0)
    small_value(rng, 286, 1)
    for i, ch in enumerate(clock[:5]):
        dg = 11 if ch == ":" else 10 if ch == "-" else int(ch)
        tile(R["R_time0"] + dg, 13 + i * 6 - (3 if i > 2 else 0), 6)
    tile(R["R_wifi"], 190, 7, 255 if wifi else 78)
    tile(R["R_bt"], 210, 7, 255 if bt else 78)
    tile(R["R_status0"] + gear, 238, 6)
    fixed(R["R_cell"])
    fixed(R["R_bars"], 86)
    dr = ImageDraw.Draw(fb)
    for i in range(2):
        width = ((12 if i else 54) * soc + 50) // 100 if soc > 0 else 0
        if width:
            x, y, h = (431, 13, 5) if i else (176, 252, 7)
            dr.rectangle([x, y, x + width - 1, y + h - 1], fill=(0x22, 0xD3, 0xEE) if regen else (0xF5, 0xF8, 0xFC))
    fixed(R["R_side11"], 255 if turn_l else 0)
    fixed(R["R_side01"], 255 if turn_r else 0)
    return fb.convert("RGB")


if __name__ == "__main__":
    out = ROOT / "out/asuka_v38_ring"
    out.mkdir(parents=True, exist_ok=True)
    scenes = [
        ("P 驻车 0 km/h", dict(gear=6, speed=0, soc=82, rng=65, clock="13:18")),
        ("ECO 18 km/h", dict(gear=0, speed=18, soc=80, rng=63, clock="13:20")),
        ("D 标准 32 km/h · 左转", dict(gear=4, speed=32, soc=78, rng=60, clock="13:22", turn_l=1)),
        ("S 运动 48 km/h", dict(gear=5, speed=48, soc=74, rng=56, clock="13:25")),
        ("X1 70 km/h（满弧）", dict(gear=2, speed=70, soc=70, rng=52, clock="13:27")),
        ("S 回收 24 km/h", dict(gear=5, speed=24, soc=69, rng=51, clock="13:28", regen=1)),
        ("X2 105 km/h", dict(gear=3, speed=105, soc=60, rng=44, clock="09:05", wifi=0)),
        ("CarPlay 待机面板 v_cp29.jpg", None),
        ("星环底图 ring.jpg", "ring"),
    ]
    frames = []
    for title, p in scenes:
        if p is None:
            im = Image.open(SRC / "v_cp29.jpg").convert("RGB")
        elif p == "ring":
            im = Image.open(SRC / "ring.jpg").convert("RGB")
        else:
            im = render(**p)
        frames.append((title, im))
        im.save(out / f"{len(frames) - 1}.png")
    contact_sheet(frames, cols=3, scale=2).save(out / "preview_sheet.png")
    print(out / "preview_sheet.png")
