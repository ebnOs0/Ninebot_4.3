"""Shared helpers for building Ninebot N3 4.3" (.nbtheme / active.rfs) replicas of MiOS .ntm themes.

Design space = original MiOS 854x480 canvas. Graphics are drawn there and downscaled to the 480x272 target,
so coordinates traced from the original themes can be reused verbatim.
"""
from __future__ import annotations

import io
import json
import math
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
SKILL = Path("/Users/e0420000/Desktop/git/Ninebot_4.3/skills/nbtheme-creator-pack")
sys.path.insert(0, str(SKILL / "scripts"))
import theme_compiler as tc  # noqa: E402

sys.path.insert(0, str(ROOT / "_tools/MiOS-NTM-Theme-Design/tools"))
from ntm_preview import NtmPackage  # noqa: E402

THEMES_SRC = Path("/Users/e0420000/Desktop/git/ninebot-tft-miui-firmware/themes")
FONTS = ROOT / "fonts"

DW, DH = 854, 480
TW, TH = 480, 272
SX, SY = TW / DW, TH / DH

RGBA = tuple[int, int, int, int]

# N3 TPROP_GEAR order -> MiOS gear letter
N3_GEARS = ["E", "A", "X1", "X2", "D", "S", "P"]


def load_ntm(slug: str) -> NtmPackage:
    return NtmPackage((THEMES_SRC / f"{slug}.ntm").read_bytes())


def ttf(name: str, size: int, index: int = 0) -> ImageFont.FreeTypeFont:
    paths = {
        "chakra500": FONTS / "ChakraPetch-500.ttf",
        "chakra600": FONTS / "ChakraPetch-600.ttf",
        "chakra700": FONTS / "ChakraPetch-700.ttf",
        "hira3": Path("/System/Library/Fonts/Hiragino Sans GB.ttc"),
        "hira6": Path("/System/Library/Fonts/Hiragino Sans GB.ttc"),
        "songti_tc": Path("/System/Library/Fonts/Supplemental/Songti.ttc"),
        "din_cond": Path("/System/Library/Fonts/Supplemental/DIN Condensed Bold.ttf"),
    }
    idx = {"hira6": 2, "songti_tc": 2}.get(name, index)
    return ImageFont.truetype(str(paths[name]), size, index=idx)


class Layer:
    """RGBA drawing surface in a given coordinate space (854x480 design space by default)."""

    def __init__(self, size: tuple[int, int] = (DW, DH), fill: RGBA = (0, 0, 0, 0)):
        self.im = Image.new("RGBA", size, fill)

    @property
    def size(self) -> tuple[int, int]:
        return self.im.size

    def _over(self, ov: Image.Image, x: int = 0, y: int = 0) -> None:
        self.im.alpha_composite(ov, (int(x), int(y)))

    def rect(self, x0: float, y0: float, x1: float, y1: float, col: RGBA) -> None:
        if x1 <= x0 or y1 <= y0:
            return
        ov = Image.new("RGBA", self.size, (0, 0, 0, 0))
        ImageDraw.Draw(ov).rectangle([x0, y0, x1 - 1, y1 - 1], fill=col)
        self._over(ov)

    def rrect(self, x0: float, y0: float, x1: float, y1: float, r: float, fill: RGBA | None = None,
              outline: RGBA | None = None, width: int = 1) -> None:
        ov = Image.new("RGBA", self.size, (0, 0, 0, 0))
        ImageDraw.Draw(ov).rounded_rectangle([x0, y0, x1 - 1, y1 - 1], radius=r, fill=fill, outline=outline, width=width)
        self._over(ov)

    def box_outline(self, x0: float, y0: float, x1: float, y1: float, col: RGBA, lw: int = 2) -> None:
        self.rect(x0, y0, x1, y0 + lw, col)
        self.rect(x0, y1 - lw, x1, y1, col)
        self.rect(x0, y0, x0 + lw, y1, col)
        self.rect(x1 - lw, y0, x1, y1, col)

    def poly(self, pts: list[tuple[float, float]], fill: RGBA | None = None, stroke: RGBA | None = None,
             lw: float = 1.5) -> None:
        ov = Image.new("RGBA", self.size, (0, 0, 0, 0))
        dr = ImageDraw.Draw(ov)
        if fill is not None:
            dr.polygon(pts, fill=fill)
        if stroke is not None and lw > 0.1:
            dr.line(pts + [pts[0]], fill=stroke, width=max(1, int(round(lw))), joint="curve")
        self._over(ov)

    def line(self, pts: list[tuple[float, float]], col: RGBA, width: float) -> None:
        ov = Image.new("RGBA", self.size, (0, 0, 0, 0))
        ImageDraw.Draw(ov).line(pts, fill=col, width=max(1, int(round(width))))
        self._over(ov)

    def mask(self, m: Image.Image, x: float, y: float, col: RGBA, scanline: bool = False) -> None:
        """Composite an L-mode alpha mask in a solid colour (optionally with MiOS 1-in-3 scanlines)."""
        w, h = m.size
        a = m if col[3] >= 255 else m.point(lambda v: v * col[3] // 255)
        tile = Image.new("RGBA", (w, h), col[:3] + (255,))
        if scanline:
            dark = tuple((c * 184) >> 8 for c in col[:3]) + (255,)
            dr = ImageDraw.Draw(tile)
            for yy in range(h):
                if (int(y) + yy) % 3 == 0:
                    dr.line([(0, yy), (w - 1, yy)], fill=dark)
        tile.putalpha(a)
        ov = Image.new("RGBA", self.size, (0, 0, 0, 0))
        ov.paste(tile, (int(x), int(y)))
        self._over(ov)

    def a8_text(self, font: dict, x: float, y: float, col: RGBA, align: int, s: str,
                scanline: bool | None = None, scale: float = 1.0) -> None:
        """Draw text with a MiOS NTM font exactly like the firmware (`y` = line centre; align 0/1/2 = L/C/R)."""
        scan = font["scanline"] if scanline is None else scanline
        width = a8_width(font, s) * scale
        pen = x - (width / 2 if align == 1 else width if align == 2 else 0)
        base = y - font["line_h"] * scale / 2 + font["ascent"] * scale
        for ch in s:
            g = font["glyphs"].get(ord(ch))
            if not g:
                pen += font["line_h"] * scale / 3
                continue
            if g["img"] is not None:
                img = g["img"]
                if scale != 1.0:
                    img = img.resize((max(1, round(g["w"] * scale)), max(1, round(g["h"] * scale))), Image.Resampling.LANCZOS)
                self.mask(img, round(pen + g["off_x"] * scale), round(base + g["off_y"] * scale), col, scan)
            pen += g["adv_x"] * scale

    def sprite(self, sp: dict, x: float, y: float, col: RGBA, scale: float = 1.0, scanline: bool = False) -> None:
        img = sp["img"]
        if scale != 1.0:
            img = img.resize((max(1, round(sp["w"] * scale)), max(1, round(sp["h"] * scale))), Image.Resampling.LANCZOS)
        self.mask(img, x, y, col, scanline)

    def text(self, font: ImageFont.FreeTypeFont, x: float, y: float, col: RGBA, s: str, anchor: str = "ls",
             spacing: float = 0.0) -> float:
        """TrueType text; returns advance width. `spacing` adds letter-spacing in px."""
        ov = Image.new("RGBA", self.size, (0, 0, 0, 0))
        dr = ImageDraw.Draw(ov)
        if spacing:
            total = sum(font.getlength(c) for c in s) + spacing * (len(s) - 1)
            pen = x - (total / 2 if anchor[0] == "m" else total if anchor[0] == "r" else 0)
            for c in s:
                dr.text((pen, y), c, font=font, fill=col, anchor="l" + anchor[1])
                pen += font.getlength(c) + spacing
            self._over(ov)
            return total
        dr.text((x, y), s, font=font, fill=col, anchor=anchor)
        self._over(ov)
        return font.getlength(s)

    def down(self) -> Image.Image:
        """Downscale design space -> 480x272 target with premultiplied alpha."""
        return self.im.convert("RGBa").resize((TW, TH), Image.Resampling.LANCZOS).convert("RGBA")


def a8_width(font: dict, s: str) -> int:
    return sum((font["glyphs"][ord(c)]["adv_x"] if ord(c) in font["glyphs"] else font["line_h"] // 3) for c in s)


def chamfer_pts(x: float, y: float, w: float, h: float, ch: float, mode: int) -> list[tuple[float, float]]:
    if mode == 1:
        return [(x + ch, y), (x + w + ch, y), (x + w, y + h), (x, y + h)]
    if mode == 2 or ch <= 0.1:
        return [(x, y), (x + w, y), (x + w, y + h), (x, y + h)]
    if mode == 3:
        return [(x, y), (x + w - ch, y), (x + w, y + ch), (x + w, y + h), (x + ch, y + h), (x, y + h - ch)]
    return [(x + ch, y), (x + w, y), (x + w, y + h - ch), (x + w - ch, y + h), (x, y + h), (x, y + ch)]


def hex_pts(cx: float, cy: float, r: float) -> list[tuple[float, float]]:
    cs = (0.866025, 0.0, -0.866025, -0.866025, 0.0, 0.866025)
    sn = (-0.5, -1.0, -0.5, 0.5, 1.0, 0.5)
    return [(cx + r * cs[i], cy + r * sn[i]) for i in range(6)]


# --------------------------------------------------------------------------------------------
# Target-space (480x272) asset helpers
# --------------------------------------------------------------------------------------------

def tbox(dx0: float, dy0: float, dx1: float, dy1: float, pad: int = 0) -> tuple[int, int, int, int]:
    """Design-space rect -> integer target rect (x, y, w, h)."""
    x0 = max(0, math.floor(dx0 * SX) - pad)
    y0 = max(0, math.floor(dy0 * SY) - pad)
    x1 = min(TW, math.ceil(dx1 * SX) + pad)
    y1 = min(TH, math.ceil(dy1 * SY) + pad)
    return x0, y0, x1 - x0, y1 - y0


def crop(img: Image.Image, r: tuple[int, int, int, int]) -> Image.Image:
    x, y, w, h = r
    return img.crop((x, y, x + w, y + h))


def png_bytes(im: Image.Image, colors: int = 64, limit: int = tc.MAX_ICON_BYTES) -> bytes:
    """Encode PNG; palette-quantize (keeping alpha) when that fits the budget, else fall back to truecolor."""
    candidates = []
    for c in (colors, 32, 16):
        try:
            q = im.quantize(colors=c, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE)
            bio = io.BytesIO()
            q.save(bio, "PNG", optimize=True)
            candidates.append(bio.getvalue())
        except Exception:  # pragma: no cover - quantizer edge cases
            pass
        if candidates and len(candidates[-1]) <= limit:
            break
    bio = io.BytesIO()
    im.save(bio, "PNG", optimize=True)
    rgba = bio.getvalue()
    if len(rgba) <= limit and (not candidates or len(rgba) <= len(candidates[0]) * 1.5):
        return rgba
    best = min(candidates, key=len) if candidates else rgba
    if len(best) > limit:
        raise ValueError(f"PNG {im.size} too large: {len(best)} B > {limit} B")
    return best


def jpeg_bytes(im: Image.Image, limit: int, q0: int = 92) -> bytes:
    rgb = im.convert("RGB")
    for q in range(q0, 30, -3):
        bio = io.BytesIO()
        rgb.save(bio, "JPEG", quality=q, subsampling=2, progressive=False, optimize=False)
        if len(bio.getvalue()) <= limit:
            return bio.getvalue()
    raise ValueError("JPEG cannot fit budget")


class AssetBank:
    """Allocates sequential a/NNN.png slots."""

    def __init__(self) -> None:
        self.files: dict[str, bytes] = {}
        self.images: dict[int, Image.Image] = {}
        self.next = 0

    def add(self, im: Image.Image, colors: int = 64) -> int:
        idx = self.next
        if idx > 254:
            raise ValueError("asset budget (255) exceeded")
        self.files[f"a/{idx:03d}.png"] = png_bytes(im, colors)
        self.images[idx] = Image.open(io.BytesIO(self.files[f"a/{idx:03d}.png"])).convert("RGBA")
        self.next += 1
        return idx

    def add_run(self, ims: list[Image.Image], colors: int = 64) -> int:
        base = self.next
        for im in ims:
            self.add(im, colors)
        return base


# --------------------------------------------------------------------------------------------
# Python port of firmware theme_engine.h (for offline previews)
# --------------------------------------------------------------------------------------------

def _cond(v: int, op: str, thr: int) -> bool:
    return {
        "always": True, "==": v == thr, "!=": v != thr, "<": v < thr, "<=": v <= thr,
        ">": v > thr, ">=": v >= thr, "bit": (v & (thr & 0xFFFF)) != 0,
    }[op]


def render_engine(theme: dict, assets: dict[int, Image.Image], bg: Image.Image | None, props: dict[str, int],
                  now_ms: int = 0) -> Image.Image:
    fb = Image.new("RGBA", (TW, TH), tuple(int(theme["background"].get("color", "#000000").lstrip("#")[i:i + 2], 16)
                                           for i in (0, 2, 4)) + (255,))
    if bg is not None:
        fb.alpha_composite(bg.convert("RGBA"))
    pal = [tuple(int(c.lstrip("#")[i:i + 2], 16) for i in (0, 2, 4)) for c in theme.get("palette", [])]
    rules = theme.get("rules", [])

    def pv(name: str) -> int:
        return int(props.get(name, -1 if name in ("speed", "soc", "range", "hour", "minute") else 0))

    def blit(aid: int, x: int, y: int, opa: int) -> None:
        im = assets[aid]
        if opa < 255:
            im = im.copy()
            im.putalpha(im.getchannel("A").point(lambda a: a * opa // 255))
        fb.alpha_composite(im, (0, 0), (max(0, -x), max(0, -y))) if (x < 0 or y < 0) else fb.alpha_composite(im, (x, y))

    for i, w in enumerate(theme["widgets"]):
        vis = w.get("visible", True)
        opa = int(w.get("opa", 255))
        x, y = int(w.get("x", 0)), int(w.get("y", 0))
        asset = int(w.get("asset_base", 0))
        color = w.get("color", "#FFFFFF") if "color_idx" not in w else pal[int(w["color_idx"])]
        if isinstance(color, str):
            color = tuple(int(color.lstrip("#")[k:k + 2], 16) for k in (0, 2, 4))
        for r in rules:
            if r["widget"] != i or not _cond(pv(r.get("prop", "none")), r["op"], int(r.get("threshold", 0))):
                continue
            act, p = r["action"], int(r.get("param", 0))
            if act == "show":
                vis = bool(p)
            elif act == "set_asset":
                asset = p
            elif act == "set_opa":
                opa = max(0, min(255, p))
            elif act == "set_x":
                x = p
            elif act == "set_y":
                y = p
            elif act == "set_color" and p < len(pal):
                color = pal[p]
            elif act == "blink":
                period = p if p >= 100 else 700
                vis = (now_ms % period) < (period >> 1)
            elif act == "pulse_opa":
                period = p if p >= 100 else 1000
                ph = (now_ms % period) * 256 // period
                wv = (1 - math.cos(ph / 256 * 2 * math.pi)) / 2 * 255
                opa = int(100 + wv * 155 / 255) & ~7
        if not vis or opa == 0:
            continue
        val = pv(w.get("prop", "none"))
        t = w["type"]
        if t == "digits":
            base, maxd, adv = asset, min(4, int(w.get("asset_count", 1))), int(w.get("w", 12)) or 12
            toks: list[int] = []
            if val < 0 and not w.get("show_sign"):
                toks = [base + 10, base + 10]
            else:
                if val < 0:
                    toks.append(base + 10)
                ds = []
                m = abs(val)
                while True:
                    ds.append(m % 10)
                    m //= 10
                    if not m or len(ds) >= maxd:
                        break
                if w.get("zero_pad_2") and len(ds) < 2 <= maxd:
                    ds.append(0)
                toks += [base + d for d in reversed(ds)]
            if w.get("suffix_asset"):
                toks.append(base + 11)
            total = len(toks) * adv
            sx = x - (total // 2 if w.get("align") == "center" else total if w.get("align") == "right" else 0)
            for k, tok in enumerate(toks):
                blit(tok, sx + k * adv, y, opa)
        elif t in ("icon", "frame_gauge"):
            aid = asset
            n = int(w.get("asset_count", 1))
            if t == "frame_gauge" and n > 1:
                lo, hi = int(w.get("min", 0)), int(w.get("max", 100))
                if hi > lo:
                    cl = max(lo, min(hi, val))
                    aid = asset + (cl - lo) * (n - 1) // (hi - lo)
            blit(aid, x, y, opa)
        elif t in ("box", "bar"):
            rw, rh = int(w.get("w", 0)), int(w.get("h", 0))
            rx, ry = x, y
            if t == "bar":
                lo, hi = int(w.get("min", 0)), int(w.get("max", 100))
                if hi > lo:
                    num = max(lo, min(hi, val)) - lo
                    if w.get("vertical"):
                        fh = (num * rh + (hi - lo) // 2) // (hi - lo)
                        ry, rh = y + rh - fh, fh
                    else:
                        rw = (num * rw + (hi - lo) // 2) // (hi - lo)
            if rw > 0 and rh > 0:
                ov = Image.new("RGBA", (TW, TH), (0, 0, 0, 0))
                ImageDraw.Draw(ov).rounded_rectangle([rx, ry, rx + rw - 1, ry + rh - 1],
                                                     radius=int(w.get("radius", 0)) if t == "box" else 0,
                                                     fill=tuple(color) + (opa,))
                fb.alpha_composite(ov)
    return fb.convert("RGB")


# --------------------------------------------------------------------------------------------
# Packaging
# --------------------------------------------------------------------------------------------

# Field test: a 480x220 PNG (~412 KiB as ARGB8888) rendered garbage past ~250 KiB of decoded rows on the dashboard.
MAX_DECODED_BYTES = 128 * 1024


def firmware_checks(theme: dict, assets: dict[str, bytes]) -> None:
    """Mirror of the on-device acceptance checks in theme_loader.h (theme_load_path / theme_icon_ok)."""
    def icon_ok(i: int) -> bool:
        d = assets.get(f"a/{i:03d}.png")
        if i > 255 or d is None or not (24 <= len(d) <= tc.MAX_ICON_BYTES) or d[:8] != b"\x89PNG\r\n\x1a\n" or d[12:16] != b"IHDR":
            return False
        w, h = int.from_bytes(d[16:20], "big"), int.from_bytes(d[20:24], "big")
        assert w * h * 4 <= MAX_DECODED_BYTES, f"a/{i:03d}.png {w}x{h} decodes to {w * h * 4 // 1024} KiB"
        return 0 < w <= TW and 0 < h <= TH

    bg = theme["background"]
    frames = {"solid": 0, "static_full": 1}.get(bg["mode"], int(bg.get("frame_count", 0)))
    names = [f"bg/{i:03d}.jpg" for i in range(frames)] + (["bg/base.jpg"] if bg["mode"] == "anim_roi" else [])
    for n in names:
        d = assets.get(n)
        cap = tc.MAX_ANIM_FRAME_BYTES if (bg["mode"] in ("anim_full", "anim_roi") and n != "bg/base.jpg") else tc.MAX_STATIC_BG_BYTES
        assert d and 4 <= len(d) <= cap and d[:2] == b"\xff\xd8" and d[-2:] == b"\xff\xd9", f"bad {n}"
    pool = 0
    for i, w in enumerate(theme["widgets"]):
        base, t = int(w.get("asset_base", 0)), w["type"]
        count = {"icon": 1, "frame_gauge": int(w.get("asset_count", 1))}.get(t, 0)
        if t == "digits":
            count = 12 if w.get("suffix_asset") else 11
            pool += int(w.get("asset_count", 1)) + bool(w.get("suffix_asset")) + bool(w.get("show_sign"))
        for j in range(count):
            assert icon_ok(base + j), f"widget {i} ({w.get('name')}) missing/invalid asset {base + j}"
    assert pool <= 32, f"digit tile pool {pool} > 32"
    for r in theme["rules"]:
        if r["action"] == "set_asset":
            assert icon_ok(int(r["param"])), f"set_asset target {r['param']} invalid"


def package(out_dir: Path, theme: dict, bank: AssetBank, bg_files: dict[str, bytes], preview: Image.Image,
            author: str = "nbtheme-replicas") -> dict[str, Any]:
    out_dir.mkdir(parents=True, exist_ok=True)
    assets = dict(bank.files)
    assets.update(bg_files)
    firmware_checks(theme, assets)
    (out_dir / "theme.json").write_text(json.dumps(theme, ensure_ascii=False, indent=2), "utf-8")
    src = out_dir / "src"
    for rel, data in assets.items():
        p = src / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
    rfs = tc.compile_active_rfs(theme, assets)
    (out_dir / "active.rfs").write_bytes(rfs)
    (out_dir / "theme.bin").write_bytes(tc.compile_theme_bin(theme))
    bio = io.BytesIO()
    preview.convert("RGB").save(bio, "JPEG", quality=88)
    nb = tc.pack_nbtheme(theme, assets, preview_jpg=bio.getvalue(), meta={"author": author, "origin": "replica"})
    slug = theme.get("slug", out_dir.name)
    (out_dir / f"{slug}.nbtheme").write_bytes(nb)
    return {"rfs_bytes": len(rfs), "nbtheme_bytes": len(nb), "assets": len(bank.files),
            "widgets": len(theme["widgets"]), "rules": len(theme["rules"])}


def validate(paths: list[Path]) -> str:
    out = []
    for p in paths:
        res = subprocess.run([sys.executable, str(SKILL / "scripts/validate_nbtheme.py"), str(p)],
                             capture_output=True, text=True)
        out.append(f"--- {p.name} (exit {res.returncode})\n{res.stdout}{res.stderr}")
    return "\n".join(out)


def contact_sheet(frames: list[tuple[str, Image.Image]], cols: int = 3, scale: int = 1) -> Image.Image:
    w, h = TW * scale, TH * scale
    rows = (len(frames) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * (w + 8) + 8, rows * (h + 26) + 8), (24, 24, 28))
    dr = ImageDraw.Draw(sheet)
    f = ImageFont.truetype("/System/Library/Fonts/Hiragino Sans GB.ttc", 14)
    for i, (title, im) in enumerate(frames):
        cx, cy = 8 + (i % cols) * (w + 8), 8 + (i // cols) * (h + 26)
        dr.text((cx, cy), title, fill=(255, 220, 90), font=f)
        sheet.paste(im.resize((w, h), Image.Resampling.NEAREST), (cx, cy + 20))
    return sheet


SceneFn = Callable[[dict], Image.Image]
