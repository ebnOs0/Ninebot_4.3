"""
Ninebot N3 4.3" Custom Theme Compiler & Validator (Milestone 1)

Compiles a human-readable JSON theme manifest + assets into:
  1. Compact binary `theme.bin` matching `theme_format.h` byte-for-byte.
  2. Ready-to-mount ROMFS image (`active.rfs`) using the stock Ninebot ROMFS format
     (compatible with `n3_lv_fs_romfs_mount` at 0x401C4310).

Usage:
  python theme_compiler.py --self-test
  python theme_compiler.py <manifest.json> <output.rfs>
"""
from __future__ import annotations

import argparse
import json
import struct
import sys
import zlib
from pathlib import Path
from typing import Any

N3_THEME_MAGIC = 0x4854334E  # "N3TH"
N3_THEME_VERSION = 1
MAX_WIDGETS = 48
MAX_RULES = 96
MAX_BG_FRAMES = 120
MAX_BOOT_FRAMES = 60
BOOT_FPS_TIERS = {15: 0, 20: 1, 24: 2, 30: 3}
BOOT_FPS_FROM_TIER = (15, 20, 24, 30)
THFLAG_CUSTOM_BOOT = 0x04
THFLAG_FREE_SPEED = 0x08
VE_REUSE_MAX_FRAMES = 60
VE_REUSE_MAX_PX = 196608
MAX_PKG_BYTES = 2 * 1024 * 1024       # 2.0 MiB hard cap for vehicle active.rfs
MAX_NBTHEME_BYTES = 4 * 1024 * 1024   # 4.0 MiB hard cap for universal .nbtheme archive
MAX_STATIC_BG_BYTES = 64 * 1024
MAX_ANIM_FRAME_BYTES = 28 * 1024
MAX_ICON_BYTES = 16 * 1024

PROP_MAP = {
    "none": 0, "speed": 1, "gear": 2, "soc": 3, "range": 4, "power": 5,
    "regen": 6, "hour": 7, "minute": 8, "turn_l": 9, "turn_r": 10,
    "lamp_pos": 11, "lamp_low": 12, "lamp_high": 13, "lamp_fog": 14,
    "cruise": 15, "park": 16, "charging": 17, "tcs": 18, "fault_mask": 19,
    "wifi": 20, "bt": 21, "cp_state": 22, "radar_l": 23, "radar_r": 24,
    "shift_hold": 25, "voltage_dv": 26, "trip_km10": 27, "trip_min": 28,
    "nav_dir": 29, "music_on": 30,
}

BG_MODE_MAP = {"solid": 0, "static_full": 1, "anim_full": 2, "anim_roi": 3}
WIDGET_TYPE_MAP = {"icon": 0, "digits": 1, "bar": 2, "frame_gauge": 3, "box": 4}
RULE_OP_MAP = {"always": 0, "==": 1, "!=": 2, "<": 3, "<=": 4, ">": 5, ">=": 6, "bit": 7}
RULE_ACT_MAP = {
    "show": 0, "set_asset": 1, "set_opa": 2, "set_x": 3,
    "set_y": 4, "set_color": 5, "blink": 6, "pulse_opa": 7,
}

HDR_FMT = "<IHHIIBBHhhHHIBBBB7I"   # 64 bytes
WIDGET_FMT = "<BBBBhhHHHBBhhI"     # 24 bytes
RULE_FMT = "<BBBBhh"               # 8 bytes

assert struct.calcsize(HDR_FMT) == 64
assert struct.calcsize(WIDGET_FMT) == 24
assert struct.calcsize(RULE_FMT) == 8


def parse_color(val: Any) -> int:
    if isinstance(val, int):
        return val & 0xFFFFFF
    s = str(val).strip().lstrip("#")
    return int(s, 16) & 0xFFFFFF


def compile_theme_bin(manifest: dict[str, Any]) -> bytes:
    bg = manifest.get("background", {})
    bg_mode = BG_MODE_MAP[bg.get("mode", "solid")]
    bg_fps = int(bg.get("fps", 16))
    if not (1 <= bg_fps <= 60):
        raise ValueError(f"bg_fps out of range 1..60: {bg_fps}")
    bg_frames = int(bg.get("frame_count", 0))
    if bg_frames > MAX_BG_FRAMES:
        raise ValueError(f"bg_frame_count exceeds {MAX_BG_FRAMES}: {bg_frames}")
    roi = bg.get("roi", [0, 0, 480, 272])
    bg_color = parse_color(bg.get("color", "#000000"))

    palette_raw = [parse_color(c) for c in manifest.get("palette", [])]
    if len(palette_raw) > 7:
        raise ValueError("palette supports at most 7 colors")
    palette_cnt = len(palette_raw)
    palette = palette_raw + [0] * (7 - palette_cnt)

    widgets_raw = manifest.get("widgets", [])
    rules_raw = manifest.get("rules", [])
    if len(widgets_raw) > MAX_WIDGETS:
        raise ValueError(f"widget_count exceeds {MAX_WIDGETS}")
    if len(rules_raw) > MAX_RULES:
        raise ValueError(f"rule_count exceeds {MAX_RULES}")

    widget_blobs = bytearray()
    for idx, w in enumerate(widgets_raw):
        wtype = WIDGET_TYPE_MAP[w["type"]]
        prop = PROP_MAP[w.get("prop", "none")]
        flags = 0
        if w.get("visible", True):
            flags |= 0x01
        align = w.get("align", "left")
        if align == "center":
            flags |= 0x02
        elif align == "right":
            flags |= 0x04
        if w.get("vertical", False):
            flags |= 0x08
        if w.get("show_sign", False):
            flags |= 0x10
        if w.get("zero_pad_2", False):
            flags |= 0x20
        if w.get("suffix_asset", False):
            flags |= 0x40
        opa = max(0, min(255, int(w.get("opa", 255))))
        x = int(w.get("x", 0))
        y = int(w.get("y", 0))
        width = int(w.get("w", 0))
        height = int(w.get("h", 0))
        if wtype == 4 and "radius" in w:
            height = (height & 0xFF) | ((int(w["radius"]) & 0xFF) << 8)
        asset_base = int(w.get("asset_base", 0))
        asset_count = int(w.get("asset_count", 1))
        if "color_idx" in w:
            color_idx = int(w["color_idx"])
            color_rgb = 0
        else:
            color_idx = 0xFF
            color_rgb = parse_color(w.get("color", "#FFFFFF"))
        min_v = int(w.get("min", 0))
        max_v = int(w.get("max", 100))
        widget_blobs.extend(struct.pack(
            WIDGET_FMT,
            wtype, prop, flags, opa, x, y, width, height,
            asset_base, asset_count, color_idx, min_v, max_v, color_rgb,
        ))

    rule_blobs = bytearray()
    for r in rules_raw:
        widx = int(r["widget"])
        if not (0 <= widx < len(widgets_raw)):
            raise ValueError(f"rule widget index out of bounds: {widx}")
        prop = PROP_MAP[r.get("prop", "none")]
        op = RULE_OP_MAP[r["op"]]
        act = RULE_ACT_MAP[r["action"]]
        threshold = int(r.get("threshold", 0))
        param = int(r.get("param", 0))
        rule_blobs.extend(struct.pack(RULE_FMT, widx, prop, op, act, threshold, param))

    payload = bytes(widget_blobs + rule_blobs)
    crc = zlib.crc32(payload) & 0xFFFFFFFF

    flags = 0
    if manifest.get("keep_stock_safety_bar", True):
        flags |= 0x01
    if manifest.get("shift_pause_anim", True):
        flags |= 0x02
    if manifest.get("free_speed_layout", False):
        flags |= THFLAG_FREE_SPEED

    reserved0 = 0
    boot_cfg = manifest.get("boot_animation")
    if isinstance(boot_cfg, dict) and int(boot_cfg.get("frame_count", 0)) > 0:
        bf = int(boot_cfg["frame_count"])
        bfps = int(boot_cfg.get("fps", 20))
        if not (1 <= bf <= MAX_BOOT_FRAMES):
            raise ValueError(f"boot_animation.frame_count out of range 1..{MAX_BOOT_FRAMES}: {bf}")
        if bfps not in BOOT_FPS_TIERS:
            raise ValueError(f"boot_animation.fps must be one of {sorted(BOOT_FPS_TIERS)}: {bfps}")
        flags |= THFLAG_CUSTOM_BOOT
        reserved0 = (BOOT_FPS_TIERS[bfps] << 6) | bf

    theme_id = int(manifest.get("theme_id", zlib.crc32(manifest.get("name", "custom").encode()) & 0xFFFFFFFF))
    hdr = struct.pack(
        HDR_FMT,
        N3_THEME_MAGIC,
        N3_THEME_VERSION,
        flags,
        theme_id,
        crc,
        bg_mode,
        bg_fps,
        bg_frames,
        int(roi[0]), int(roi[1]), int(roi[2]), int(roi[3]),
        bg_color,
        len(widgets_raw),
        len(rules_raw),
        palette_cnt,
        reserved0,
        *palette,
    )
    return hdr + payload


def inspect_theme_bin(blob: bytes) -> dict[str, Any]:
    if len(blob) < 64:
        raise ValueError("theme.bin smaller than 64-byte header")
    fields = struct.unpack(HDR_FMT, blob[:64])
    magic, ver, flags, theme_id, crc = fields[:5]
    if magic != N3_THEME_MAGIC:
        raise ValueError(f"bad magic: 0x{magic:08x}")
    payload = blob[64:]
    calc_crc = zlib.crc32(payload) & 0xFFFFFFFF
    if calc_crc != crc:
        raise ValueError(f"CRC mismatch: header=0x{crc:08x} actual=0x{calc_crc:08x}")
    wcnt, rcnt, pcnt, reserved0 = fields[13], fields[14], fields[15], fields[16]
    expected_len = wcnt * 24 + rcnt * 8
    if len(payload) != expected_len:
        raise ValueError(f"payload size {len(payload)} != expected {expected_len}")
    boot_frames = (reserved0 & 0x3F) if (flags & THFLAG_CUSTOM_BOOT) else 0
    boot_fps = BOOT_FPS_FROM_TIER[(reserved0 >> 6) & 3] if boot_frames else 0
    roi = list(fields[8:12])
    ve_reuse = (fields[5] == 3 and 1 <= fields[7] <= VE_REUSE_MAX_FRAMES and
                roi[2] > 0 and roi[3] > 0 and (roi[2] % 16 == 0) and (roi[3] % 16 == 0) and
                roi[2] * roi[3] * fields[7] <= VE_REUSE_MAX_PX)
    return {
        "version": ver,
        "flags": f"0x{flags:04x}",
        "theme_id": f"0x{theme_id:08x}",
        "bg_mode": fields[5],
        "bg_fps": fields[6],
        "bg_frames": fields[7],
        "roi": roi,
        "ve_zero_decode_reuse": ve_reuse,
        "boot_frames": boot_frames,
        "boot_fps": boot_fps,
        "widgets": wcnt,
        "rules": rcnt,
        "total_bytes": len(blob),
        "crc32": f"0x{crc:08x}",
    }


def _align16(n: int) -> int:
    return (n + 15) & ~15


def _romfs_checksum(data: bytes) -> int:
    total = 0
    for i in range(0, len(data), 4):
        total = (total + struct.unpack_from(">I", data, i)[0]) & 0xFFFFFFFF
    return (-total) & 0xFFFFFFFF


def build_romfs(files: dict[str, bytes], volume_name: str = "utheme") -> bytes:
    """Build a stock-compatible Linux `-rom1fs-` image (readable by 1945 n3_lv_fs_romfs_mount)."""
    tree: dict[str, Any] = {}
    for rel, content in sorted(files.items()):
        parts = [p for p in rel.replace("\\", "/").strip("/").split("/") if p]
        if not parts:
            continue
        cur = tree
        for d in parts[:-1]:
            cur = cur.setdefault(d, {})
        cur[parts[-1]] = content

    vol_raw = volume_name.encode("ascii") + b"\x00"
    vol_pad = vol_raw.ljust(_align16(len(vol_raw)), b"\x00")
    buf = bytearray(16 + len(vol_pad))
    buf[0:8] = b"-rom1fs-"
    buf[16:16 + len(vol_pad)] = vol_pad

    def emit_dir(node_dict: dict[str, Any]) -> int:
        entries = list(node_dict.items())
        if not entries:
            return 0
        first_off = len(buf)
        prev_hdr_off = -1
        for idx, (name, val) in enumerate(entries):
            hdr_off = len(buf)
            if prev_hdr_off >= 0:
                prev_next = struct.unpack_from(">I", buf, prev_hdr_off)[0]
                struct.pack_into(">I", buf, prev_hdr_off, (prev_next & 0xF) | hdr_off)
            name_b = name.encode("utf-8") + b"\x00"
            name_pad = name_b.ljust(_align16(len(name_b)), b"\x00")
            if isinstance(val, dict):
                # Directory node (type=1)
                buf.extend(struct.pack(">IIII", 1, 0, 0, 0))
                buf.extend(name_pad)
                child_off = emit_dir(val)
                struct.pack_into(">I", buf, hdr_off + 4, child_off)
            else:
                # Regular file node (type=2)
                buf.extend(struct.pack(">IIII", 2, 0, len(val), 0))
                buf.extend(name_pad)
                buf.extend(val)
                pad = _align16(len(val)) - len(val)
                if pad:
                    buf.extend(bytes(pad))
            prev_hdr_off = hdr_off
        # Patch per-node header checksums after next pointers are finalized
        off = first_off
        while off:
            nxt_raw = struct.unpack_from(">I", buf, off)[0]
            end_name = buf.index(0, off + 16)
            hdr_end = (end_name + 16) & ~15
            struct.pack_into(">I", buf, off + 12, 0)
            csum = _romfs_checksum(bytes(buf[off:hdr_end]))
            struct.pack_into(">I", buf, off + 12, csum)
            off = nxt_raw & ~15
        return first_off

    emit_dir(tree)
    struct.pack_into(">I", buf, 8, len(buf))
    csum_len = min(len(buf), 512)
    struct.pack_into(">I", buf, 12, 0)
    struct.pack_into(">I", buf, 12, _romfs_checksum(bytes(buf[:csum_len])))
    return bytes(buf)


def compile_active_rfs(manifest: dict[str, Any], assets: dict[str, bytes]) -> bytes:
    """Compile theme.json + asset map (`bg/...`, `a/...`) into 4 KiB header + ROMFS `active.rfs`.
    Enforces per-asset and 2.0 MiB total hard caps."""
    for rel, data in assets.items():
        norm = rel.replace("\\", "/").lstrip("/")
        if norm == "bg/base.jpg" or (norm == "bg/000.jpg" and manifest.get("background", {}).get("mode") == "static_full"):
            if len(data) > MAX_STATIC_BG_BYTES:
                raise ValueError(f"{norm} exceeds {MAX_STATIC_BG_BYTES} B limit ({len(data)} B)")
        elif norm.startswith("bg/") or norm.startswith("boot/"):
            if len(data) > MAX_ANIM_FRAME_BYTES:
                raise ValueError(f"{norm} exceeds {MAX_ANIM_FRAME_BYTES} B frame limit ({len(data)} B)")
        elif norm.startswith("a/"):
            if len(data) > MAX_ICON_BYTES:
                raise ValueError(f"{norm} exceeds {MAX_ICON_BYTES} B icon limit ({len(data)} B)")

    theme_bin = compile_theme_bin(manifest)
    if len(theme_bin) > 4096:
        raise ValueError(f"theme.bin exceeds 4096 B ({len(theme_bin)} B)")
    header_block = theme_bin.ljust(4096, b"\x00")
    romfs_blob = build_romfs(assets, volume_name="utheme")
    full_rfs = header_block + romfs_blob
    if len(full_rfs) > MAX_PKG_BYTES:
        raise ValueError(f"active.rfs exceeds 2.0 MiB hard cap ({len(full_rfs)} > {MAX_PKG_BYTES} B)")
    return full_rfs


def pack_nbtheme(manifest: dict[str, Any], assets: dict[str, bytes], preview_jpg: bytes | None = None,
                 meta: dict[str, Any] | None = None, include_compiled: bool = True) -> bytes:
    """Pack a universal cross-platform `.nbtheme` ZIP archive (Windows / iOS / Android)."""
    import io
    import zipfile
    rfs_bytes = compile_active_rfs(manifest, assets) if include_compiled else None
    meta_doc = {
        "schema_version": 1,
        "name": manifest.get("name", "Custom Theme"),
        "author": (meta or {}).get("author", "User"),
        "origin": (meta or {}).get("origin", "windows_studio"),
        "rfs_bytes": len(rfs_bytes) if rfs_bytes else 0,
        "limits": {
            "max_rfs_bytes": MAX_PKG_BYTES,
            "max_nbtheme_bytes": MAX_NBTHEME_BYTES,
        },
    }
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        zf.writestr("manifest.json", json.dumps(meta_doc, ensure_ascii=False, indent=2))
        zf.writestr("theme.json", json.dumps(manifest, ensure_ascii=False, indent=2))
        if preview_jpg:
            zf.writestr("preview.jpg", preview_jpg)
        for rel, data in sorted(assets.items()):
            norm = rel.replace("\\", "/").lstrip("/")
            zf.writestr(f"assets/{norm}" if norm.startswith("a/") else norm, data)
        if rfs_bytes is not None:
            zf.writestr("compiled/active.rfs", rfs_bytes)
    out = bio.getvalue()
    if len(out) > MAX_NBTHEME_BYTES:
        raise ValueError(f".nbtheme exceeds 4.0 MiB hard cap ({len(out)} > {MAX_NBTHEME_BYTES} B)")
    return out


def unpack_nbtheme(nbtheme_bytes: bytes) -> tuple[dict[str, Any], dict[str, bytes], dict[str, Any]]:
    """Unpack a universal `.nbtheme` archive into (theme_json, assets_map, manifest_meta)."""
    import io
    import zipfile
    if len(nbtheme_bytes) > MAX_NBTHEME_BYTES:
        raise ValueError(f".nbtheme exceeds 4.0 MiB hard cap ({len(nbtheme_bytes)} B)")
    with zipfile.ZipFile(io.BytesIO(nbtheme_bytes), "r") as zf:
        meta = json.loads(zf.read("manifest.json").decode("utf-8"))
        theme_json = json.loads(zf.read("theme.json").decode("utf-8"))
        assets: dict[str, bytes] = {}
        for name in zf.namelist():
            if (name.startswith("bg/") or name.startswith("boot/")) and not name.endswith("/"):
                assets[name] = zf.read(name)
            elif name.startswith("assets/a/") and not name.endswith("/"):
                assets[name[len("assets/"):]] = zf.read(name)
    return theme_json, assets, meta


def self_test() -> None:
    sample = {
        "name": "CyberMinimal-Demo",
        "keep_stock_safety_bar": True,
        "shift_pause_anim": True,
        "background": {
            "mode": "anim_roi",
            "fps": 16,
            "frame_count": 2,
            "roi": [144, 0, 192, 272],
            "color": "#090B10",
        },
        "palette": ["#22D3EE", "#FF5434", "#46EE96", "#F8FAFC"],
        "widgets": [
            {"type": "box", "x": 8, "y": 8, "w": 128, "h": 256, "radius": 12, "opa": 190, "color": "#111622"},
            {"type": "digits", "prop": "speed", "x": 72, "y": 54, "w": 36, "align": "center", "asset_base": 0, "asset_count": 3},
            {"type": "bar", "prop": "soc", "x": 350, "y": 96, "w": 116, "h": 10, "min": 0, "max": 100, "color_idx": 2},
            {"type": "icon", "prop": "turn_l", "x": 164, "y": 8, "asset_base": 20, "visible": False},
            {"type": "frame_gauge", "prop": "power", "x": 16, "y": 160, "asset_base": 30, "asset_count": 16, "min": 0, "max": 4000},
        ],
        "rules": [
            {"widget": 3, "prop": "turn_l", "op": ">", "threshold": 0, "action": "blink", "param": 700},
            {"widget": 2, "prop": "soc", "op": "<=", "threshold": 20, "action": "set_color", "param": 1},
            {"widget": 2, "prop": "soc", "op": "<=", "threshold": 20, "action": "pulse_opa", "param": 1000},
        ],
    }
    blob = compile_theme_bin(sample)
    info = inspect_theme_bin(blob)
    assert info["widgets"] == 5 and info["rules"] == 3 and info["total_bytes"] == 64 + 5 * 24 + 3 * 8

    # Test active.rfs (4 KiB header + ROMFS) and universal .nbtheme roundtrip
    fake_assets = {
        "bg/base.jpg": b"\xff\xd8\xff\xe0BASE_JPEG_DATA\xff\xd9",
        "bg/000.jpg": b"\xff\xd8\xff\xe0FRAME0\xff\xd9",
        "bg/001.jpg": b"\xff\xd8\xff\xe0FRAME1\xff\xd9",
        "a/000.png": b"\x89PNG\r\n\x1a\nICON0",
    }
    rfs = compile_active_rfs(sample, fake_assets)
    assert rfs[:4] == b"N3TH" and rfs[4096:4104] == b"-rom1fs-"
    nb = pack_nbtheme(sample, fake_assets)
    t2, a2, m2 = unpack_nbtheme(nb)
    assert t2["name"] == sample["name"] and a2 == fake_assets and m2["schema_version"] == 1
    assert info["boot_frames"] == 0 and info["ve_zero_decode_reuse"] is True

    # Test OS3.1 60 FPS ROI + custom boot animation + voltage_dv/nav_dir/music_on
    v20_sample = dict(sample)
    v20_sample["background"] = {"mode": "anim_roi", "fps": 60, "frame_count": 2, "roi": [192, 104, 96, 64], "color": "#07090D"}
    v20_sample["boot_animation"] = {"fps": 20, "frame_count": 2}
    v20_sample["free_speed_layout"] = True
    v20_assets = dict(fake_assets)
    v20_assets["boot/000.jpg"] = b"\xff\xd8\xff\xe0BOOT0\xff\xd9"
    v20_assets["boot/001.jpg"] = b"\xff\xd8\xff\xe0BOOT1\xff\xd9"
    v20_bin = compile_theme_bin(v20_sample)
    v20_info = inspect_theme_bin(v20_bin)
    assert v20_info["bg_fps"] == 60 and v20_info["boot_frames"] == 2 and v20_info["boot_fps"] == 20 and v20_info["ve_zero_decode_reuse"] is True
    v20_nb = pack_nbtheme(v20_sample, v20_assets)
    _, v20_a2, _ = unpack_nbtheme(v20_nb)
    assert v20_a2 == v20_assets
    print("SELF-TEST PASS:", json.dumps({**v20_info, "rfs_bytes": len(rfs), "nbtheme_bytes": len(v20_nb)}, ensure_ascii=False))


def _collect_sibling_assets(manifest_path: Path) -> dict[str, bytes]:
    base = manifest_path.parent
    assets: dict[str, bytes] = {}
    for sub in ("bg", "boot", "a"):
        d = base / sub
        if d.is_dir():
            for p in sorted(d.iterdir()):
                if p.is_file():
                    assets[f"{sub}/{p.name}"] = p.read_bytes()
    assets_a = base / "assets" / "a"
    if assets_a.is_dir():
        for p in sorted(assets_a.iterdir()):
            if p.is_file():
                assets.setdefault(f"a/{p.name}", p.read_bytes())
    return assets


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("manifest", nargs="?")
    ap.add_argument("output", nargs="?")
    args = ap.parse_args()
    if args.self_test:
        self_test()
        return 0
    if not args.manifest or not args.output:
        ap.error("Provide <manifest.json> <output.rfs | output.nbtheme | output.bin> or --self-test")
    mpath = Path(args.manifest)
    opath = Path(args.output)
    m = json.loads(mpath.read_text("utf-8"))
    ext = opath.suffix.lower()
    if ext == ".rfs":
        assets = _collect_sibling_assets(mpath)
        rfs = compile_active_rfs(m, assets)
        opath.write_bytes(rfs)
        info = inspect_theme_bin(rfs[:4096].rstrip(b"\x00") if False else compile_theme_bin(m))
        print("COMPILED RFS:", json.dumps({**info, "rfs_bytes": len(rfs), "asset_files": len(assets)}, ensure_ascii=False))
    elif ext == ".nbtheme":
        assets = _collect_sibling_assets(mpath)
        preview = (mpath.parent / "preview.jpg").read_bytes() if (mpath.parent / "preview.jpg").is_file() else None
        nb = pack_nbtheme(m, assets, preview_jpg=preview)
        opath.write_bytes(nb)
        info = inspect_theme_bin(compile_theme_bin(m))
        print("PACKED NBTHEME:", json.dumps({**info, "nbtheme_bytes": len(nb), "asset_files": len(assets)}, ensure_ascii=False))
    else:
        blob = compile_theme_bin(m)
        opath.write_bytes(blob)
        print("COMPILED BIN:", json.dumps(inspect_theme_bin(blob), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
