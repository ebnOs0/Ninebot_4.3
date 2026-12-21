#!/usr/bin/env python3
"""
Ninebot N3 4.3" (480x272) Custom Theme Validator

Validates:
  - .nbtheme universal ZIP packages (<= 4.0 MiB)
  - theme.json canonical schema
  - theme.bin compiled binary (<= 4 KiB, magic, version, CRC32, bounds)
  - active.rfs vehicle ROMFS packages (<= 2.0 MiB, header + -rom1fs- image + checksums)

Usage:
  python validate_nbtheme.py <file.nbtheme | active.rfs | theme.bin | theme.json>
  python validate_nbtheme.py --self-test
"""
from __future__ import annotations

import argparse
import io
import json
import struct
import sys
import zipfile
import zlib
from pathlib import Path
from typing import Any

N3_THEME_MAGIC = 0x4854334E  # "N3TH"
N3_THEME_VERSION = 1
ROMFS_OFFSET = 4096
MAX_BIN_BYTES = 4096
MAX_WIDGETS = 48
MAX_RULES = 96
MAX_BG_FRAMES = 120
MAX_BOOT_FRAMES = 60
THFLAG_CUSTOM_BOOT = 0x04
BOOT_FPS_TIERS = (15, 20, 24, 30)
VE_REUSE_MAX_FRAMES = 60
VE_REUSE_MAX_PX = 196608
MAX_PKG_BYTES = 2 * 1024 * 1024
MAX_NBTHEME_BYTES = 4 * 1024 * 1024
MAX_STATIC_BG_BYTES = 64 * 1024
MAX_ANIM_FRAME_BYTES = 28 * 1024
MAX_ICON_BYTES = 16 * 1024

HDR_FMT = "<IHHIIBBHhhHHIBBBB7I"
WIDGET_FMT = "<BBBBhhHHHBBhhI"
RULE_FMT = "<BBBBhh"

PROP_NAMES = {
    "none": 0, "speed": 1, "gear": 2, "soc": 3, "range": 4, "power": 5,
    "regen": 6, "hour": 7, "minute": 8, "turn_l": 9, "turn_r": 10,
    "lamp_pos": 11, "lamp_low": 12, "lamp_high": 13, "lamp_fog": 14,
    "cruise": 15, "park": 16, "charging": 17, "tcs": 18, "fault_mask": 19,
    "wifi": 20, "bt": 21, "cp_state": 22, "radar_l": 23, "radar_r": 24,
    "shift_hold": 25, "voltage_dv": 26, "trip_km10": 27, "trip_min": 28,
    "nav_dir": 29, "music_on": 30,
}
BOOL_PROPS = {
    "regen", "turn_l", "turn_r", "lamp_pos", "lamp_low", "lamp_high",
    "lamp_fog", "cruise", "park", "charging", "wifi", "bt", "shift_hold", "music_on",
}
BOOL_PROP_IDS = {PROP_NAMES[p] for p in BOOL_PROPS}
BG_MODES = {"solid": 0, "static_full": 1, "anim_full": 2, "anim_roi": 3}
WIDGET_TYPES = {"icon": 0, "digits": 1, "bar": 2, "frame_gauge": 3, "box": 4}
RULE_OPS = {"always": 0, "==": 1, "!=": 2, "<": 3, "<=": 4, ">": 5, ">=": 6, "bit": 7}
RULE_ACTS = {
    "show": 0, "set_asset": 1, "set_opa": 2, "set_x": 3,
    "set_y": 4, "set_color": 5, "blink": 6, "pulse_opa": 7,
}


class Report:
    def __init__(self) -> None:
        self.errors: list[str] = []
        self.warnings: list[str] = []
        self.info: list[str] = []

    def err(self, msg: str) -> None:
        self.errors.append(msg)

    def warn(self, msg: str) -> None:
        self.warnings.append(msg)

    def note(self, msg: str) -> None:
        self.info.append(msg)

    @property
    def ok(self) -> bool:
        return len(self.errors) == 0


def _is_jpeg(data: bytes) -> bool:
    return len(data) >= 4 and data[:2] == b"\xFF\xD8"


def _is_progressive_jpeg(data: bytes) -> bool:
    i = 2
    while i + 3 < len(data):
        if data[i] != 0xFF:
            i += 1
            continue
        marker = data[i + 1]
        if marker == 0xC2:
            return True
        if marker in (0xC0, 0xDA):
            return False
        if marker in (0xD8, 0xD9, 0x01) or (0xD0 <= marker <= 0xD7):
            i += 2
            continue
        seg_len = struct.unpack_from(">H", data, i + 2)[0]
        i += 2 + max(2, seg_len)
    return False


def _is_png(data: bytes) -> bool:
    return len(data) >= 24 and data[:8] == b"\x89PNG\r\n\x1a\n"


def _romfs_checksum_ok(data: bytes) -> bool:
    if len(data) < 32 or len(data) % 4 != 0:
        return False
    check_len = min(512, len(data))
    if check_len % 4 != 0:
        return False
    total = 0
    for off in range(0, check_len, 4):
        total = (total + struct.unpack_from(">I", data, off)[0]) & 0xFFFFFFFF
    return total == 0


def validate_theme_bin(blob: bytes, rep: Report, label: str = "theme.bin") -> dict[str, Any] | None:
    if len(blob) < 64:
        rep.err(f"{label}: size {len(blob)} B < 64 B header")
        return None
    fields = struct.unpack(HDR_FMT, blob[:64])
    magic, ver, flags, theme_id, crc = fields[:5]
    bg_mode, bg_fps, bg_frames = fields[5], fields[6], fields[7]
    roi_x, roi_y, roi_w, roi_h = fields[8], fields[9], fields[10], fields[11]
    wcnt, rcnt, pcnt, reserved0 = fields[13], fields[14], fields[15], fields[16]

    if magic != N3_THEME_MAGIC:
        rep.err(f"{label}: bad magic 0x{magic:08X} (expected 0x{N3_THEME_MAGIC:08X} 'N3TH')")
        return None
    if ver != N3_THEME_VERSION:
        rep.err(f"{label}: unsupported version {ver} (expected {N3_THEME_VERSION})")
    if wcnt > MAX_WIDGETS:
        rep.err(f"{label}: widget_count {wcnt} > {MAX_WIDGETS}")
    if rcnt > MAX_RULES:
        rep.err(f"{label}: rule_count {rcnt} > {MAX_RULES}")
    if pcnt > 7:
        rep.err(f"{label}: palette_count {pcnt} > 7")
    if bg_mode > 3:
        rep.err(f"{label}: invalid bg_mode {bg_mode}")
    if not (1 <= bg_fps <= 60):
        rep.err(f"{label}: bg_fps {bg_fps} out of range 1..60")
    if bg_frames > MAX_BG_FRAMES:
        rep.err(f"{label}: bg_frame_count {bg_frames} > {MAX_BG_FRAMES}")
    if bg_mode in (2, 3) and bg_frames == 0:
        rep.err(f"{label}: animated bg_mode={bg_mode} requires bg_frame_count >= 1")
    if bg_mode == 3 and (roi_w == 0 or roi_h == 0 or roi_x + roi_w > 480 or roi_y + roi_h > 272):
        rep.warn(f"{label}: ROI ({roi_x},{roi_y},{roi_w},{roi_h}) extends outside 480x272")
    if bg_mode == 3 and bg_frames > 0:
        if (roi_w % 16 == 0) and (roi_h % 16 == 0) and bg_frames <= VE_REUSE_MAX_FRAMES and (roi_w * roi_h * bg_frames <= VE_REUSE_MAX_PX):
            rep.note(f"{label}: VE Zero-Decode ROI reuse ENABLED ({roi_w}x{roi_h}x{bg_frames}={roi_w*roi_h*bg_frames:,} px <= {VE_REUSE_MAX_PX:,})")
        elif bg_fps >= 30:
            rep.warn(f"{label}: {bg_fps} FPS ROI exceeds VE reuse pool ({roi_w}x{roi_h}x{bg_frames}); align w/h to 16px & <= {VE_REUSE_MAX_PX:,} px for zero-decode 60 FPS")
    boot_frames = (reserved0 & 0x3F) if (flags & THFLAG_CUSTOM_BOOT) else 0
    boot_fps = BOOT_FPS_TIERS[(reserved0 >> 6) & 3] if boot_frames else 0
    if (flags & THFLAG_CUSTOM_BOOT) and not (1 <= boot_frames <= MAX_BOOT_FRAMES):
        rep.err(f"{label}: THFLAG_CUSTOM_BOOT set with invalid boot frame count {boot_frames} (must be 1..{MAX_BOOT_FRAMES})")

    payload_len = wcnt * 24 + rcnt * 8
    if 64 + payload_len > len(blob) or 64 + payload_len > MAX_BIN_BYTES:
        rep.err(f"{label}: payload length {64 + payload_len} B exceeds buffer {len(blob)} B / {MAX_BIN_BYTES} B")
        return None

    payload = blob[64:64 + payload_len]
    actual_crc = zlib.crc32(payload) & 0xFFFFFFFF
    if actual_crc != crc:
        rep.err(f"{label}: CRC32 mismatch header=0x{crc:08X} actual=0x{actual_crc:08X}")

    widgets = []
    for i in range(wcnt):
        off = i * 24
        wt, pid, wf, opa, x, y, w, h, abase, acnt, cidx, minv, maxv, crgb = struct.unpack_from(WIDGET_FMT, payload, off)
        widgets.append((wt, pid, wf, abase, acnt))
        if wt > 4:
            rep.err(f"{label}: widget[{i}] invalid type {wt}")
        if pid >= 31:
            rep.err(f"{label}: widget[{i}] invalid prop_id {pid}")
        if cidx != 0xFF and cidx >= 7:
            rep.err(f"{label}: widget[{i}] invalid color_idx {cidx} (must be 0..6 or 0xFF)")
        if wt == 1 and not (1 <= acnt <= 4):
            rep.err(f"{label}: widget[{i}] digits asset_count {acnt} must be 1..4")
        if wt == 3 and acnt == 0:
            rep.err(f"{label}: widget[{i}] frame_gauge asset_count must be >= 1")
        if wt == 0 and pid in BOOL_PROP_IDS and (wf & 0x01):
            rep.warn(f"{label}: widget[{i}] boolean lamp (prop={pid}) has VISIBLE_INIT=1; set visible=false to hide when OFF")
        if wt == 0 and bg_mode in (2, 3) and w >= 400 and h >= 200:
            rep.warn(f"{label}: widget[{i}] large {w}x{h} PNG overlay over animated bg forces full-screen LVGL CPU alpha-blend; bake vignette/mask into bg/*.jpg for 60 FPS")

    for i in range(rcnt):
        off = wcnt * 24 + i * 8
        widx, pid, op, act, thr, param = struct.unpack_from(RULE_FMT, payload, off)
        if widx >= wcnt:
            rep.err(f"{label}: rule[{i}] widget_idx {widx} >= widget_count {wcnt}")
        if pid >= 31:
            rep.err(f"{label}: rule[{i}] invalid prop_id {pid}")
        if op > 7:
            rep.err(f"{label}: rule[{i}] invalid op {op}")
        if act > 7:
            rep.err(f"{label}: rule[{i}] invalid action {act}")
        if act == 5 and not (0 <= param < 7):
            rep.err(f"{label}: rule[{i}] set_color param {param} must be 0..6")
        if act in (6, 7) and param < 100:
            rep.warn(f"{label}: rule[{i}] blink/pulse period {param}ms < 100ms (firmware clamps to default)")

    rep.note(
        f"{label}: id=0x{theme_id:08X} bg_mode={bg_mode} fps={bg_fps} frames={bg_frames} "
        f"boot={boot_frames}@{boot_fps}fps widgets={wcnt} rules={rcnt} crc=0x{crc:08X}"
    )
    return {"bg_mode": bg_mode, "bg_frames": bg_frames, "boot_frames": boot_frames, "boot_fps": boot_fps, "widgets": widgets, "wcnt": wcnt, "rcnt": rcnt}


def validate_active_rfs(data: bytes, rep: Report, label: str = "active.rfs") -> None:
    if len(data) > MAX_PKG_BYTES:
        rep.err(f"{label}: size {len(data):,} B exceeds 2.0 MiB vehicle cap ({MAX_PKG_BYTES:,} B)")
    elif len(data) > int(1.2 * 1024 * 1024):
        rep.warn(f"{label}: size {len(data):,} B > 1.2 MiB recommended wireless push size")
    if len(data) < ROMFS_OFFSET + 32:
        rep.err(f"{label}: truncated ({len(data)} B < {ROMFS_OFFSET + 32} B)")
        return
    validate_theme_bin(data[:ROMFS_OFFSET], rep, f"{label}:theme.bin")
    rfs = data[ROMFS_OFFSET:]
    if rfs[:8] != b"-rom1fs-":
        rep.err(f"{label}: missing '-rom1fs-' magic at offset {ROMFS_OFFSET}")
        return
    rfs_sz = struct.unpack_from(">I", rfs, 8)[0]
    if rfs_sz > len(rfs):
        rep.err(f"{label}: ROMFS size field {rfs_sz} > available {len(rfs)}")
    if not _romfs_checksum_ok(rfs):
        rep.err(f"{label}: ROMFS header checksum failed")
    rep.note(f"{label}: total={len(data):,} B romfs={len(rfs):,} B (header_size={rfs_sz:,} B)")


def validate_theme_json(obj: dict[str, Any], rep: Report, label: str = "theme.json") -> None:
    bg = obj.get("background")
    if not isinstance(bg, dict):
        rep.err(f"{label}: missing 'background' object")
        return
    mode = str(bg.get("mode", "solid"))
    if mode not in BG_MODES:
        rep.err(f"{label}: invalid background.mode '{mode}'")
    fps = int(bg.get("fps", 12))
    if not (1 <= fps <= 60):
        rep.err(f"{label}: background.fps {fps} out of range 1..60")
    fcnt = int(bg.get("frame_count", 0))
    if fcnt > MAX_BG_FRAMES:
        rep.err(f"{label}: background.frame_count {fcnt} > {MAX_BG_FRAMES}")
    if mode in ("anim_full", "anim_roi") and fcnt == 0:
        rep.err(f"{label}: mode '{mode}' requires frame_count >= 1")
    if mode == "anim_roi" and fcnt > 0:
        roi = bg.get("roi", [0, 0, 480, 272])
        if isinstance(roi, list) and len(roi) == 4:
            rx, ry, rw, rh = [int(v) for v in roi]
            if rw <= 0 or rh <= 0 or rx + rw > 480 or ry + rh > 272:
                rep.warn(f"{label}: ROI ({rx},{ry},{rw},{rh}) extends outside 480x272")
            if rw > 0 and rh > 0 and (rw % 16 == 0) and (rh % 16 == 0) and fcnt <= VE_REUSE_MAX_FRAMES and (rw * rh * fcnt <= VE_REUSE_MAX_PX):
                rep.note(f"{label}: VE Zero-Decode ROI reuse ENABLED ({rw}x{rh}x{fcnt}={rw*rh*fcnt:,} px <= {VE_REUSE_MAX_PX:,})")
            elif fps >= 30:
                rep.warn(f"{label}: {fps} FPS ROI exceeds VE reuse pool ({rw}x{rh}x{fcnt}); align w/h to 16px & <= {VE_REUSE_MAX_PX:,} px for zero-decode 60 FPS")

    boot_cfg = obj.get("boot_animation")
    if isinstance(boot_cfg, dict) and int(boot_cfg.get("frame_count", 0)) > 0:
        bf = int(boot_cfg["frame_count"])
        bfps = int(boot_cfg.get("fps", 20))
        if not (1 <= bf <= MAX_BOOT_FRAMES):
            rep.err(f"{label}: boot_animation.frame_count {bf} out of range 1..{MAX_BOOT_FRAMES}")
        if bfps not in BOOT_FPS_TIERS:
            rep.err(f"{label}: boot_animation.fps {bfps} must be one of {list(BOOT_FPS_TIERS)}")
        else:
            rep.note(f"{label}: custom boot animation {bf} frames @ {bfps} FPS")

    widgets = obj.get("widgets", [])
    rules = obj.get("rules", [])
    if len(widgets) > MAX_WIDGETS:
        rep.err(f"{label}: {len(widgets)} widgets > {MAX_WIDGETS}")
    if len(rules) > MAX_RULES:
        rep.err(f"{label}: {len(rules)} rules > {MAX_RULES}")
    if len(obj.get("palette", [])) > 7:
        rep.err(f"{label}: palette has > 7 colors")

    for i, w in enumerate(widgets):
        wt = str(w.get("type", ""))
        prop = str(w.get("prop", "none"))
        if wt not in WIDGET_TYPES:
            rep.err(f"{label}: widgets[{i}] invalid type '{wt}'")
        if prop not in PROP_NAMES:
            rep.err(f"{label}: widgets[{i}] invalid prop '{prop}'")
        if wt == "icon" and prop in BOOL_PROPS and w.get("visible", True):
            rep.warn(f"{label}: widgets[{i}] ({w.get('name', prop)}) boolean lamp has visible=true; set false to hide when OFF")

    for i, r in enumerate(rules):
        widx = int(r.get("widget", -1))
        if not (0 <= widx < len(widgets)):
            rep.err(f"{label}: rules[{i}] widget index {widx} out of range")
        if str(r.get("prop", "none")) not in PROP_NAMES:
            rep.err(f"{label}: rules[{i}] invalid prop '{r.get('prop')}'")
        if str(r.get("op", "")) not in RULE_OPS:
            rep.err(f"{label}: rules[{i}] invalid op '{r.get('op')}'")
        if str(r.get("action", "")) not in RULE_ACTS:
            rep.err(f"{label}: rules[{i}] invalid action '{r.get('action')}'")


def validate_nbtheme_bytes(raw: bytes, rep: Report, label: str = "package.nbtheme") -> None:
    if len(raw) > MAX_NBTHEME_BYTES:
        rep.err(f"{label}: size {len(raw):,} B exceeds 4.0 MiB .nbtheme cap ({MAX_NBTHEME_BYTES:,} B)")
    try:
        zf = zipfile.ZipFile(io.BytesIO(raw), "r")
    except zipfile.BadZipFile as exc:
        rep.err(f"{label}: invalid ZIP archive: {exc}")
        return

    with zf:
        names = set(zf.namelist())
        for req in ("manifest.json", "theme.json"):
            if req not in names:
                rep.err(f"{label}: missing required entry '{req}'")
        if "preview.jpg" not in names:
            rep.warn(f"{label}: missing optional 'preview.jpg'")

        if "manifest.json" in names:
            try:
                man = json.loads(zf.read("manifest.json").decode("utf-8"))
                if int(man.get("schema_version", 0)) != 1:
                    rep.warn(f"{label}: manifest.schema_version != 1")
            except Exception as exc:
                rep.err(f"{label}: invalid manifest.json: {exc}")

        theme_obj: dict[str, Any] | None = None
        if "theme.json" in names:
            try:
                theme_obj = json.loads(zf.read("theme.json").decode("utf-8"))
                validate_theme_json(theme_obj, rep, f"{label}:theme.json")
            except Exception as exc:
                rep.err(f"{label}: invalid theme.json: {exc}")

        bg_entries = sorted(n for n in names if n.startswith("bg/") and not n.endswith("/"))
        boot_entries = sorted(n for n in names if n.startswith("boot/") and not n.endswith("/"))
        asset_entries = sorted(n for n in names if (n.startswith("assets/") or n.startswith("a/")) and not n.endswith("/"))
        is_multi_bg = sum(1 for n in bg_entries if Path(n).name != "base.jpg") > 1

        for n in bg_entries:
            b = zf.read(n)
            cap = MAX_STATIC_BG_BYTES if (Path(n).name == "base.jpg" or not is_multi_bg) else MAX_ANIM_FRAME_BYTES
            if len(b) > cap:
                rep.err(f"{label}: {n} is {len(b):,} B > cap {cap:,} B")
            if n.lower().endswith((".jpg", ".jpeg")):
                if not _is_jpeg(b):
                    rep.err(f"{label}: {n} is not a valid JPEG")
                elif _is_progressive_jpeg(b):
                    rep.warn(f"{label}: {n} is progressive JPEG; use baseline JPEG for faster LVGL decode")

        for n in boot_entries:
            b = zf.read(n)
            if len(b) > MAX_ANIM_FRAME_BYTES:
                rep.err(f"{label}: {n} is {len(b):,} B > boot frame cap {MAX_ANIM_FRAME_BYTES:,} B")
            if n.lower().endswith((".jpg", ".jpeg")):
                if not _is_jpeg(b):
                    rep.err(f"{label}: {n} is not a valid JPEG")
                elif _is_progressive_jpeg(b):
                    rep.err(f"{label}: {n} is progressive JPEG; firmware boot_jpeg_ok() requires baseline SOF0")

        for n in asset_entries:
            b = zf.read(n)
            if len(b) > MAX_ICON_BYTES:
                rep.err(f"{label}: {n} is {len(b):,} B > icon cap {MAX_ICON_BYTES:,} B")
            if n.lower().endswith(".png") and not _is_png(b):
                rep.err(f"{label}: {n} is not a valid PNG")

        if theme_obj and isinstance(theme_obj.get("background"), dict):
            mode = theme_obj["background"].get("mode", "solid")
            if mode == "static_full" and "bg/000.jpg" not in names:
                rep.err(f"{label}: mode=static_full requires bg/000.jpg")
            if mode == "anim_roi" and "bg/base.jpg" not in names:
                rep.err(f"{label}: mode=anim_roi requires bg/base.jpg")
        if theme_obj and isinstance(theme_obj.get("boot_animation"), dict):
            bf = int(theme_obj["boot_animation"].get("frame_count", 0))
            if bf > 0:
                missing_boot = [f"boot/{i:03d}.jpg" for i in range(bf) if f"boot/{i:03d}.jpg" not in names]
                if missing_boot:
                    rep.err(f"{label}: boot_animation expects {bf} frames but missing {missing_boot[:3]}")

        if "compiled/active.rfs" in names:
            validate_active_rfs(zf.read("compiled/active.rfs"), rep, f"{label}:compiled/active.rfs")
        else:
            rep.note(f"{label}: no compiled/active.rfs embedded (app/studio will compile on push)")


def _self_test() -> int:
    w = struct.pack(WIDGET_FMT, 0, 13, 0x00, 255, 224, 14, 28, 24, 0, 1, 0xFF, 0, 100, 0xFFFFFF)
    r = struct.pack(RULE_FMT, 0, 13, 1, 0, 1, 1)
    payload = w + r
    crc = zlib.crc32(payload) & 0xFFFFFFFF
    hdr = struct.pack(
        HDR_FMT, N3_THEME_MAGIC, N3_THEME_VERSION, 1, 1001, crc,
        0, 12, 0, 0, 0, 480, 272, 0x0A0F1A, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    )
    rep_ok = Report()
    validate_theme_bin(hdr + payload, rep_ok, "selftest.bin")
    assert rep_ok.ok and not rep_ok.warnings, f"unexpected: {rep_ok.errors} {rep_ok.warnings}"

    rep_bad = Report()
    bad = bytearray(hdr + payload)
    bad[-1] ^= 0xFF
    validate_theme_bin(bytes(bad), rep_bad, "corrupt.bin")
    assert not rep_bad.ok, "corrupt CRC should fail"

    rep_os31 = Report()
    hdr_os31 = struct.pack(
        HDR_FMT, N3_THEME_MAGIC, N3_THEME_VERSION, 0x0F, 1002, crc,
        3, 60, 32, 192, 104, 96, 64, 0x07090D, 1, 1, 0, (1 << 6) | 30, 0, 0, 0, 0, 0, 0, 0,
    )
    validate_theme_bin(hdr_os31 + payload, rep_os31, "os31_60fps.bin")
    assert rep_os31.ok and any("VE Zero-Decode ROI reuse ENABLED" in x for x in rep_os31.info), f"unexpected: {rep_os31.errors} {rep_os31.info}"

    print("[PASS] validate_nbtheme self-test: valid=OK, os31_60fps_ve_reuse=OK, corrupt_crc=REJECTED")
    return 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description="Validate Ninebot N3 .nbtheme / active.rfs / theme.bin / theme.json")
    ap.add_argument("path", nargs="?", help="Path to theme file")
    ap.add_argument("--self-test", action="store_true", help="Run built-in validator tests")
    args = ap.parse_args(argv)

    if args.self_test:
        return _self_test()
    if not args.path:
        ap.error("path is required (or use --self-test)")

    p = Path(args.path)
    if not p.is_file():
        print(f"[ERROR] File not found: {p}")
        return 2

    raw = p.read_bytes()
    rep = Report()
    ext = p.suffix.lower()

    if ext == ".nbtheme" or ext == ".zip":
        validate_nbtheme_bytes(raw, rep, p.name)
    elif ext == ".rfs":
        validate_active_rfs(raw, rep, p.name)
    elif ext == ".json":
        validate_theme_json(json.loads(raw.decode("utf-8")), rep, p.name)
    else:
        validate_theme_bin(raw, rep, p.name)

    for line in rep.info:
        print(f"[INFO]  {line}")
    for line in rep.warnings:
        print(f"[WARN]  {line}")
    for line in rep.errors:
        print(f"[ERROR] {line}")

    if rep.ok:
        print(f"[PASS] {p.name} valid (warnings={len(rep.warnings)})")
        return 0
    print(f"[FAIL] {p.name} invalid (errors={len(rep.errors)}, warnings={len(rep.warnings)})")
    return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
