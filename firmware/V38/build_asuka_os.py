"""Build Ninebot N3 TFT 1945 Asuka OS Clean-Slate Firmware (Zero Stock Themes / Zero Page-Switching).

Bottom-up firmware rebuild:
  - Compiles custom_c_sdk/asuka_os_frontend.c (v0x00050001) to RV32 (128 KiB PSRAM).
  - Applies the 3 verified reloc/heap/LVGL hooks PLUS 4 surgical stock-UI bypass NOPs:
      * 0x40050F96 (init_views_logic)       -> NOP (deletes all stock views & hardkey page switchers)
      * 0x40050FA6 (init_popup_views_logic) -> NOP (deletes all stock popups)
      * 0x400512D0 (0x400486D6 pre-tick)    -> NOP (deletes stock skin loader & page switcher)
      * 0x400512F6 (0x40048E54 post-tick)   -> NOP (deletes stock easter-egg skin loader; backlight
                                                    now driven directly by asuka_os_frontend.c)
    While keeping RT-Thread, LVGL v9.1, VE/DE, MiSans font, watchdog, reboot handler,
    CAN/VCU exchanged_data, BLE/Wi-Fi, and CarWithin H.264/RTP decoder (0x40036766) 100% intact.
  - Rebuilds Partition 2 (default.rfs) from scratch with ZERO stock PNGs / ZERO stock boot frames:
      ONLY skin_config.json, md5, 192 frames @ 24 FPS Asuka wallpaper, and ~67 Asuka OS UI sprites.
  - Rebuilds Partition 3 (00000001_0001.rfs) stripped to minimal skin_config.json + md5
      (deletes all 542 stock secondary theme files, saving ~3.1 MB!).

Never modifies original OTA binaries, unpacked/ originals, bootloader.aic, V1, or V2 builds.
"""
import hashlib
import io
import json
import math
import struct
import sys
import zlib
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageOps

KIT = Path(__file__).resolve().parent
TFT = KIT.parent
CARPLAY = KIT.parents[4]
EMULATOR = TFT / "emulator"
SDK = KIT / "custom_c_sdk"
SUPPORT = CARPLAY / "upstream" / "CarWithin-latest" / "App" / "Support"

VIDEO_SRC = SUPPORT / "asuka_wallpaper.mp4"
FONT_CHAKRA = str(SUPPORT / "ChakraPetch-BoldItalic.ttf")
FONT_MISANS = str(TFT / "unpacked" / "fonts" / "MiSans_Demibold.ttf")

OUT = KIT / "build" / "asuka-os"
STAGE = OUT / "stage"
DEFAULT_RFS_DIR = STAGE / "default_rfs"
OTA = OUT / "Asuka-OS-QEMU.bin"

ANI_REL_DIR = "skin/ani_frames/asuka24"
UI_REL_DIR = "skin/asuka_os"
ANIM_FRAMES = 192
SCREEN_SIZE = (480, 272)

# Verified original instruction bytes for the 4 surgical stock-UI removal patches:
#   - 0x40050F92..0x40050F9A (log + init_views_logic) -> call 0x40660000 with a0=0x40222824
#     to install safe no-op vtables at 0x403806CC & 0x403850C4 BEFORE CAN/BLE threads start!
#   - 0x40050FA6 (init_popup_views_logic) -> NOP
#   - 0x400512D0 (stock_pre_tick 0x400486D6) -> NOP
#   - 0x400512F6 (stock_post_tick 0x40048E54) -> NOP
RV32_NOP = struct.pack("<I", 0x00000013)  # addi x0, x0, 0
CALL_EARLY_INIT_40660000 = struct.pack("<2I", 0x406600B7, 0x000080E7)  # lui ra, 0x40660; jalr 0(ra)

STOCK_UI_BYPASS_PATCHES = [
    (0x50F92, "early_vtable_and_bypass_views", bytes.fromhex("eff06426efd01fea"), CALL_EARLY_INIT_40660000),
    (0x50FA6, "init_popup_views_logic",        bytes.fromhex("eff0aeed"),         RV32_NOP),
    (0x512D0, "stock_pre_tick",                bytes.fromhex("ef706fc0"),         RV32_NOP),
    (0x512F6, "stock_post_tick",               bytes.fromhex("ef70ffb5"),         RV32_NOP),
]

sys.path[:0] = [str(EMULATOR), str(SDK), str(KIT)]
from build_custom_firmware import (  # noqa: E402
    APPEND_OFFSET,
    CUSTOM_MAX_BYTES,
    EXPECT_HEAP_1E2798,
    EXPECT_LVGL_512E0,
    EXPECT_START_0048,
    ORIGINAL_FW_SIZE,
    PATCH_HEAP_1E2798,
    PATCH_LVGL_512E0,
    PATCH_START_0048,
    STUB_MAGIC,
    STUB_MAGIC_OFF,
    STUB_PAYLOAD_SIZE_OFF,
    STUB_SIZE,
    find_toolchain,
    run_cmd,
)
from custom_theme import build_skin_rfs  # noqa: E402
from fw_repack import encrypt_ninebot_tea, load_decrypted_container, rebuild_fit  # noqa: E402
from rom import load_image, partitions, program, read_rom  # noqa: E402


def render_2x_text_png(text, font_path, pt, fill, size, anchor="mm", pos=None, shadow=None):
    s = 2
    w, h = size
    im = Image.new("RGBA", (w * s, h * s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    font = ImageFont.truetype(font_path, int(round(pt * s)))
    if pos is None:
        if anchor == "lm":
            px, py = 0, h * s // 2
        elif anchor == "rm":
            px, py = w * s, h * s // 2
        else:
            px, py = w * s // 2, h * s // 2
    else:
        px, py = int(round(pos[0] * s)), int(round(pos[1] * s))
    if shadow is not None:
        scol, (ox, oy) = shadow
        d.text((px + ox * s, py + oy * s), text, font=font, fill=scol, anchor=anchor)
    d.text((px, py), text, font=font, fill=fill, anchor=anchor)
    return im.resize((w, h), Image.Resampling.LANCZOS)


def render_digit_set(chars, font_path, pt, fill, box_h, out_dir, prefix, shadow=None):
    s = 2
    font = ImageFont.truetype(font_path, int(round(pt * s)))
    probe = Image.new("RGBA", (200 * s, box_h * s), (0, 0, 0, 0))
    dp = ImageDraw.Draw(probe)
    b0 = dp.textbbox((40 * s, box_h * s // 2), "0", font=font, anchor="lm")
    dy = (box_h * s // 2) - (b0[1] + b0[3]) // 2

    widths, advances = [], []
    for ch in chars:
        adv_2x = dp.textlength(ch, font=font)
        pad_x = 12 * s
        tmp_w = int(math.ceil(adv_2x)) + pad_x * 2 + 12 * s
        im = Image.new("RGBA", (tmp_w, box_h * s), (0, 0, 0, 0))
        d = ImageDraw.Draw(im)
        tx, ty = pad_x, box_h * s // 2 + dy
        if shadow is not None:
            scol, (ox, oy) = shadow
            d.text((tx + ox * s, ty + oy * s), ch, font=font, fill=scol, anchor="lm")
        d.text((tx, ty), ch, font=font, fill=fill, anchor="lm")
        alpha = np.asarray(im)[:, :, 3]
        cols = np.where(alpha.max(axis=0) > 2)[0]
        if len(cols):
            x0 = max(0, int(cols[0]) - 2)
            x1 = min(tmp_w, int(cols[-1]) + 3)
        else:
            x0, x1 = pad_x, pad_x + max(4, int(round(adv_2x)))
        if (x1 - x0) % 2:
            x1 = min(tmp_w, x1 + 1)
        cropped = im.crop((x0, 0, x1, box_h * s))
        out_w = max(2, cropped.width // s)
        out_im = cropped.resize((out_w, box_h), Image.Resampling.LANCZOS)
        name = "pct" if ch == "%" else ch
        out_im.save(out_dir / f"{prefix}_{name}.png", format="PNG", optimize=True)
        widths.append(out_w)
        advances.append(max(2, int(round(adv_2x / s))))
    return widths, advances


def render_split_radar_arcs(ui_dir):
    s = 2
    rw, rh = 52, 64
    rx0, ry0 = 412, 123

    def make_arc_pair(box, a0, a1, col, lw, suffix):
        im = Image.new("RGBA", (rw * s, rh * s), (0, 0, 0, 0))
        d = ImageDraw.Draw(im)
        rel = [(box[0] - rx0) * s, (box[1] - ry0) * s, (box[2] - rx0) * s, (box[3] - ry0) * s]
        d.arc(rel, start=a0, end=a1, fill=col, width=max(2, int(round(lw * s))))
        out_r = im.resize((rw, rh), Image.Resampling.LANCZOS)
        out_r.save(ui_dir / f"arc_r_{suffix}.png", format="PNG", optimize=True)
        out_r.transpose(Image.Transpose.FLIP_LEFT_RIGHT).save(
            ui_dir / f"arc_l_{suffix}.png", format="PNG", optimize=True
        )

    make_arc_pair([412, 132, 450, 178], 310, 50, (76, 215, 142, 185), 2.4, "in_ok")
    make_arc_pair([412, 132, 450, 178], 310, 50, (255, 176, 48, 245), 3.0, "in_caut")
    make_arc_pair([412, 132, 450, 178], 310, 50, (255, 64, 34, 255), 3.4, "in_warn")
    make_arc_pair([420, 124, 462, 186], 315, 45, (255, 204, 72, 230), 2.2, "out_caut")
    make_arc_pair([420, 124, 462, 186], 315, 45, (255, 148, 42, 255), 2.6, "out_warn")


def render_edge_glows(ui_dir):
    w, h = 48, 272
    xs = np.linspace(0.0, 1.0, w, dtype=np.float32)
    ys = np.linspace(-1.0, 1.0, h, dtype=np.float32)
    intensity = (xs ** 1.85)[None, :] * np.clip(1.0 - (ys / 0.88) ** 2, 0.0, 1.0)[:, None]
    for name, rgb in [("glow", (255, 48, 28)), ("glow_caut", (255, 168, 36))]:
        arr = np.zeros((h, w, 4), dtype=np.uint8)
        arr[:, :, 0], arr[:, :, 1], arr[:, :, 2] = rgb
        arr[:, :, 3] = np.clip(intensity * 235.0, 0, 255).astype(np.uint8)
        im_r = Image.fromarray(arr, "RGBA")
        im_r.save(ui_dir / f"{name}_r.png", format="PNG", optimize=True)
        im_r.transpose(Image.Transpose.FLIP_LEFT_RIGHT).save(
            ui_dir / f"{name}_l.png", format="PNG", optimize=True
        )


def extract_24fps_frames(ani_dir):
    ani_dir.mkdir(parents=True, exist_ok=True)
    cap = cv2.VideoCapture(str(VIDEO_SRC))
    raw_frames = []
    while True:
        ok, frame = cap.read()
        if not ok:
            break
        raw_frames.append(Image.fromarray(cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)))
    cap.release()
    if len(raw_frames) < ANIM_FRAMES:
        raise RuntimeError(f"Expected >= {ANIM_FRAMES} frames in {VIDEO_SRC}, got {len(raw_frames)}")

    total_bytes = 0
    frame_hashes = []
    for idx in range(ANIM_FRAMES):
        im = ImageOps.fit(raw_frames[idx], SCREEN_SIZE, method=Image.Resampling.LANCZOS, centering=(0.5, 0.28))
        buf = io.BytesIO()
        im.save(buf, format="JPEG", quality=80, subsampling=2, progressive=False)
        data = buf.getvalue()
        (ani_dir / f"{idx:03d}.jpg").write_bytes(data)
        total_bytes += len(data)
        frame_hashes.append(hashlib.sha256(data).hexdigest())
    return {
        "source_frames": len(raw_frames),
        "exported_frames": ANIM_FRAMES,
        "fps": 24,
        "total_jpeg_bytes": total_bytes,
        "avg_frame_bytes": total_bytes // ANIM_FRAMES,
        "first_frame_sha256": frame_hashes[0],
        "mid_frame_sha256": frame_hashes[ANIM_FRAMES // 2],
    }


def build_misans_glyph_header(header_path, spd2_w, spd2_adv, spd3_w, spd3_adv, soc_w, soc_adv):
    charset = " 0123456789:.-+/%kWmABCDEFGHIJKLMNOPQRSTUVWXYZ·"
    s = 2
    font = ImageFont.truetype(FONT_MISANS, int(round(10.2 * s)))
    box_h = 16
    probe = Image.new("RGBA", (64 * s, box_h * s), (0, 0, 0, 0))
    dp = ImageDraw.Draw(probe)
    b0 = dp.textbbox((8 * s, box_h * s // 2), "0", font=font, anchor="lm")
    dy = (box_h * s // 2) - (b0[1] + b0[3]) // 2

    bitmap_data = bytearray()
    entries = []
    for ch in charset:
        code = 0x7F if ch == "·" else ord(ch)
        adv = max(2, int(round(dp.textlength(ch, font=font) / s)))
        if ch == " ":
            entries.append((code, 0, 0, 0, 0, adv, 0))
            continue
        im = Image.new("RGBA", (40 * s, box_h * s), (0, 0, 0, 0))
        d = ImageDraw.Draw(im)
        d.text((6 * s, box_h * s // 2 + dy), ch, font=font, fill=(255, 255, 255, 255), anchor="lm")
        small = im.resize((40, box_h), Image.Resampling.LANCZOS)
        alpha = np.asarray(small)[:, :, 3]
        ys, xs = np.where(alpha > 4)
        if len(xs) == 0:
            entries.append((code, 0, 0, 0, 0, adv, 0))
            continue
        x0, x1 = int(xs.min()), int(xs.max()) + 1
        y0, y1 = int(ys.min()), int(ys.max()) + 1
        data_off = len(bitmap_data)
        bitmap_data.extend(alpha[y0:y1, x0:x1].tobytes())
        entries.append((code, x1 - x0, y1 - y0, x0 - 6, y0, adv, data_off))

    lines = [
        "/* Auto-generated by build_asuka_os.py - do not edit by hand */",
        "#ifndef ASUKA_OS_GLYPHS_H",
        "#define ASUKA_OS_GLYPHS_H",
        "#include <stdint.h>",
        "",
        f"#define AOS_ANIM_FRAMES {ANIM_FRAMES}u",
        f"static const uint8_t AOS_SPD2_W[10] = {{{','.join(map(str, spd2_w))}}};",
        f"static const uint8_t AOS_SPD2_ADV[10] = {{{','.join(map(str, spd2_adv))}}};",
        f"static const uint8_t AOS_SPD3_W[10] = {{{','.join(map(str, spd3_w))}}};",
        f"static const uint8_t AOS_SPD3_ADV[10] = {{{','.join(map(str, spd3_adv))}}};",
        f"static const uint8_t AOS_SOC_W[11] = {{{','.join(map(str, soc_w))}}};",
        f"static const uint8_t AOS_SOC_ADV[11] = {{{','.join(map(str, soc_adv))}}};",
        "",
        "typedef struct {",
        "    uint8_t code, w, h;",
        "    int8_t  x_off;",
        "    uint8_t y_off, adv;",
        "    uint16_t off;",
        "} aos_glyph_t;",
        "",
        f"#define AOS_GLYPH_COUNT {len(entries)}u",
        "static const aos_glyph_t AOS_GLYPHS[AOS_GLYPH_COUNT] = {",
    ]
    for code, w, h, xo, yo, adv, off in entries:
        lines.append(f"    {{{code}, {w}, {h}, {xo}, {yo}, {adv}, {off}}},")
    lines.append("};")
    lines.append(f"static const uint8_t AOS_GLYPH_ALPHA[{len(bitmap_data)}] = {{")
    for i in range(0, len(bitmap_data), 24):
        lines.append("    " + ",".join(str(b) for b in bitmap_data[i : i + 24]) + ",")
    lines.append("};")
    lines.append("#endif")
    header_path.write_text("\n".join(lines) + "\n", encoding="ascii")
    return {"glyph_count": len(entries), "glyph_bitmap_bytes": len(bitmap_data)}


def render_ui_sprites(ui_dir):
    ui_dir.mkdir(parents=True, exist_ok=True)
    spd2_w, spd2_adv = render_digit_set("0123456789", FONT_CHAKRA, 68, (255, 255, 255, 255), 86, ui_dir, "s2", shadow=((0, 0, 0, 175), (0, 2)))
    spd3_w, spd3_adv = render_digit_set("0123456789", FONT_CHAKRA, 48, (255, 255, 255, 255), 62, ui_dir, "s3", shadow=((0, 0, 0, 175), (0, 2)))
    soc_w, soc_adv   = render_digit_set("0123456789%", FONT_CHAKRA, 24, (70, 242, 152, 255), 34, ui_dir, "b_ok", shadow=((0, 0, 0, 145), (0, 1)))
    render_digit_set("0123456789%", FONT_CHAKRA, 24, (255, 180, 48, 255), 34, ui_dir, "b_mid", shadow=((0, 0, 0, 145), (0, 1)))
    render_digit_set("0123456789%", FONT_CHAKRA, 24, (255, 68, 48, 255), 34, ui_dir, "b_low", shadow=((0, 0, 0, 145), (0, 1)))

    render_2x_text_png("KM/H", FONT_MISANS, 10.5, (238, 174, 154, 242), (52, 16), anchor="mm").save(ui_dir / "lbl_kmh.png", optimize=True)
    render_2x_text_png("POWER", FONT_MISANS, 9.2, (216, 198, 194, 230), (50, 14), anchor="lm").save(ui_dir / "lbl_pwr.png", optimize=True)
    render_2x_text_png("BATTERY", FONT_MISANS, 9.2, (216, 198, 194, 230), (56, 14), anchor="lm").save(ui_dir / "lbl_bat.png", optimize=True)
    render_2x_text_png("24GHz RADAR", FONT_MISANS, 9.0, (255, 172, 134, 240), (120, 14), anchor="mm").save(ui_dir / "lbl_radar.png", optimize=True)
    render_2x_text_png("TCS ON", FONT_MISANS, 9.5, (92, 242, 162, 245), (60, 14), anchor="rm").save(ui_dir / "tcs_on.png", optimize=True)
    render_2x_text_png("TCS OFF", FONT_MISANS, 9.5, (255, 170, 42, 255), (60, 14), anchor="rm").save(ui_dir / "tcs_off.png", optimize=True)

    for code, txt in [("eco", "ECO"), ("ast", "ASSIST"), ("x1", "X1"), ("x2", "X2"), ("drv", "DRIVE"), ("spt", "SPORT"), ("nil", "--")]:
        render_2x_text_png(txt, FONT_CHAKRA, 14.5, (255, 255, 255, 255), (114, 32), anchor="mm", shadow=((0, 0, 0, 145), (0, 1))).save(
            ui_dir / f"m_{code}.png", optimize=True
        )

    for code, txt, col in [
        ("stby", "CARPLAY STANDBY", (196, 206, 224, 220)),
        ("link", "CARPLAY LINKED",  (118, 220, 255, 250)),
        ("live", "CARPLAY LIVE",    (92, 246, 166, 255)),
    ]:
        s = 2
        im = Image.new("RGBA", (116 * s, 26 * s), (0, 0, 0, 0))
        d = ImageDraw.Draw(im)
        d.rounded_rectangle([0, 0, 116 * s - 1, 26 * s - 1], radius=8 * s, fill=(14, 20, 32, 198), outline=(col[0], col[1], col[2], 130), width=2)
        d.ellipse([9 * s, 9 * s, 16 * s, 16 * s], fill=col)
        font = ImageFont.truetype(FONT_MISANS, int(round(8.6 * s)))
        d.text((22 * s, 13 * s), txt, font=font, fill=col, anchor="lm")
        im.resize((116, 26), Image.Resampling.LANCZOS).save(ui_dir / f"cp_{code}.png", optimize=True)

    # Top-down scooter icon
    s = 2
    im = Image.new("RGBA", (36 * s, 56 * s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rounded_rectangle([13 * s, 6 * s, 23 * s, 17 * s], radius=4 * s, fill=(242, 246, 252, 245))
    d.rounded_rectangle([8 * s, 15 * s, 28 * s, 44 * s], radius=8 * s, fill=(36, 44, 58, 235), outline=(238, 244, 252, 235), width=3)
    d.rounded_rectangle([14 * s, 42 * s, 22 * s, 51 * s], radius=3 * s, fill=(255, 86, 46, 255))
    im.resize((36, 56), Image.Resampling.LANCZOS).save(ui_dir / "bike_icon.png", optimize=True)

    render_split_radar_arcs(ui_dir)
    render_edge_glows(ui_dir)
    return spd2_w, spd2_adv, spd3_w, spd3_adv, soc_w, soc_adv


def compile_clean_slate_firmware(unpacked_dir, build_dir, src_path):
    tc = find_toolchain()
    gcc_ver = run_cmd([tc["gcc"], "--version"]).splitlines()[0]
    build_dir.mkdir(parents=True, exist_ok=True)

    # 1. Assemble boot_reloc.S -> 0x60 byte stub
    reloc_obj = build_dir / "boot_reloc.o"
    reloc_elf = build_dir / "boot_reloc.elf"
    reloc_bin = build_dir / "boot_reloc.bin"
    run_cmd([tc["gcc"], "-march=rv32i_zifencei", "-mabi=ilp32", "-c", SDK / "boot_reloc.S", "-o", reloc_obj])
    run_cmd([tc["gcc"], "-march=rv32i_zifencei", "-mabi=ilp32", "-nostdlib", "-Ttext=0x4036CD00", reloc_obj, "-o", reloc_elf])
    run_cmd([tc["objcopy"], "-O", "binary", reloc_elf, reloc_bin])
    stub = bytearray(reloc_bin.read_bytes())
    if len(stub) != STUB_SIZE or struct.unpack_from("<I", stub, STUB_MAGIC_OFF)[0] != STUB_MAGIC:
        raise RuntimeError(f"Unexpected boot_reloc.bin layout: len={len(stub):#x}")

    # 2. Compile & link asuka_os_frontend.c
    obj_path = build_dir / "asuka_os_frontend.o"
    run_cmd([
        tc["gcc"], "-march=rv32imac", "-mabi=ilp32", "-Os", "-Wall", "-Wextra",
        "-ffreestanding", "-fno-builtin", "-fno-common", "-fdata-sections", "-ffunction-sections",
        f"-I{SDK}", "-c", src_path, "-o", obj_path,
    ])
    mod_elf = build_dir / "custom_module.elf"
    mod_bin = build_dir / "custom_module.bin"
    mod_map = build_dir / "custom_module.map"
    libgcc = Path(run_cmd([tc["gcc"], "-march=rv32imac", "-mabi=ilp32", "-print-libgcc-file-name"]))
    link_cmd = [
        tc["gcc"], "-march=rv32imac", "-mabi=ilp32", "-nostdlib", "-Wl,--gc-sections",
        f"-Wl,-Map={mod_map}", f"-T{SDK / 'linker.ld'}", obj_path,
    ]
    if libgcc.is_file():
        link_cmd.append(libgcc)
    link_cmd.extend(["-o", mod_elf])
    run_cmd(link_cmd)
    run_cmd([tc["objcopy"], "-O", "binary", mod_elf, mod_bin])

    nm_out = run_cmd([tc["nm"], "-n", mod_elf]) if tc["nm"].is_file() else ""
    size_out = run_cmd([tc["size"], mod_elf]) if tc["size"].is_file() else ""
    if "40660000 T custom_lvgl_hook" not in nm_out:
        raise RuntimeError(f"Entry point custom_lvgl_hook must be at 0x40660000!\n{nm_out}")

    payload = bytearray(mod_bin.read_bytes())
    if len(payload) % 4 != 0:
        payload.extend(bytes(4 - (len(payload) % 4)))
    if len(payload) > CUSTOM_MAX_BYTES:
        raise RuntimeError(f"Custom payload too large ({len(payload)} > {CUSTOM_MAX_BYTES})")
    struct.pack_into("<I", stub, STUB_PAYLOAD_SIZE_OFF, len(payload))

    # 3. Load unmodified firmware_rv32.bin, verify & apply 3 hooks + 4 stock-UI removal NOPs
    fw = bytearray((unpacked_dir / "tft_main" / "firmware_rv32.bin").read_bytes())
    if len(fw) != ORIGINAL_FW_SIZE:
        raise RuntimeError(f"Unexpected base firmware_rv32.bin size: {len(fw):#x}")
    if bytes(fw[0x48:0x54]) != EXPECT_START_0048:
        raise RuntimeError("Hook check failed at 0x40000048")
    if bytes(fw[0x1E2798:0x1E279C]) != EXPECT_HEAP_1E2798:
        raise RuntimeError("Hook check failed at 0x401E2798")
    if bytes(fw[0x512E0:0x512E8]) != EXPECT_LVGL_512E0:
        raise RuntimeError("Hook check failed at 0x400512E0")

    fw[0x48:0x54] = PATCH_START_0048
    fw[0x1E2798:0x1E279C] = PATCH_HEAP_1E2798
    fw[0x512E0:0x512E8] = PATCH_LVGL_512E0

    bypass_report = {}
    for off, name, expect, repl in STOCK_UI_BYPASS_PATCHES:
        actual = bytes(fw[off : off + len(expect)])
        if actual != expect:
            raise RuntimeError(f"Stock-UI bypass check failed at {hex(0x40000000 + off)} ({name}): got {actual.hex()}, expect {expect.hex()}")
        fw[off : off + len(repl)] = repl
        bypass_report[name] = f"{hex(0x40000000 + off)}: {expect.hex()} -> {repl.hex()}"

    fw.extend(bytes(APPEND_OFFSET - len(fw)))
    fw.extend(stub)
    fw.extend(payload)

    out_fw = build_dir / "custom_firmware_rv32.bin"
    out_fw.write_bytes(fw)
    return out_fw, {
        "gcc_version": gcc_ver,
        "custom_module_bytes": len(payload),
        "size_summary": size_out,
        "stock_ui_bypasses": bypass_report,
        "custom_firmware_size": len(fw),
        "custom_firmware_sha256": hashlib.sha256(fw).hexdigest(),
    }


def build_zero_stock_ota(unpacked_dir, custom_fw_path, default_files, secondary_files, out_ota):
    manifest = json.loads((unpacked_dir / "manifest.json").read_text(encoding="utf8"))
    parts_data = []
    for entry in manifest["partitions"]:
        idx = entry["index"]
        hdr = bytearray((unpacked_dir / entry["header_file"]).read_bytes())
        if idx == 0:
            payload = rebuild_fit(unpacked_dir, entry, firmware_override=custom_fw_path)
        elif idx == 2:
            tpl = (unpacked_dir / entry["skin"]["skin_header_file"]).read_bytes()
            payload = build_skin_rfs(tpl, default_files)
        elif idx == 3:
            tpl = (unpacked_dir / entry["skin"]["skin_header_file"]).read_bytes()
            payload = build_skin_rfs(tpl, secondary_files)
        else:
            payload = (unpacked_dir / entry["payload_file"]).read_bytes()
        parts_data.append((entry, hdr, payload))

    plain = bytearray()
    for i, (entry, hdr, payload) in enumerate(parts_data):
        off = len(plain)
        hdr_size = len(hdr)
        size = len(payload)
        if i == len(parts_data) - 1:
            next_off, gap = 0, 0
        else:
            end_off = off + hdr_size + size
            next_off = (end_off + 127) & ~127
            gap = next_off - end_off
        struct.pack_into("<I", hdr, 12, size)
        if entry["crc32_matches_payload"]:
            struct.pack_into("<I", hdr, 16, zlib.crc32(payload) & 0xFFFFFFFF)
        struct.pack_into("<I", hdr, 20, next_off)
        struct.pack_into("<I", hdr, 24, hdr_size)
        hdr[28:44] = hashlib.md5(payload).digest()
        plain.extend(hdr)
        plain.extend(payload)
        if gap:
            plain.extend(bytes(gap))

    rem = (len(plain) + 4) % 8
    if rem:
        plain.extend(bytes(8 - rem))

    plain_bytes = bytes(plain)
    enc_bytes = encrypt_ninebot_tea(plain_bytes)
    out_ota.parent.mkdir(parents=True, exist_ok=True)
    out_ota.write_bytes(enc_bytes)
    return {
        "output": str(out_ota),
        "decrypted_size": len(plain_bytes),
        "output_size": len(enc_bytes),
        "output_sha256": hashlib.sha256(enc_bytes).hexdigest(),
        "part2_default_rfs_bytes": len(parts_data[2][2]),
        "part3_secondary_rfs_bytes": len(parts_data[3][2]),
    }


def main():
    unpacked = TFT / "unpacked"
    OUT.mkdir(parents=True, exist_ok=True)

    # Clean stage directory so ZERO stale files can leak into default.rfs
    if DEFAULT_RFS_DIR.exists():
        import shutil
        shutil.rmtree(DEFAULT_RFS_DIR)
    DEFAULT_RFS_DIR.mkdir(parents=True, exist_ok=True)

    ani_dir = DEFAULT_RFS_DIR / ANI_REL_DIR
    ui_dir = DEFAULT_RFS_DIR / UI_REL_DIR

    print("[1/5] Extracting 192 full-motion 24 FPS Asuka frames...")
    ani_info = extract_24fps_frames(ani_dir)
    print(f"      -> {ani_info['exported_frames']} frames @ 24 FPS, {ani_info['total_jpeg_bytes']:,} B")

    print("[2/5] Rendering Asuka OS clean-slate sprites & MiSans glyph table...")
    spd2_w, spd2_adv, spd3_w, spd3_adv, soc_w, soc_adv = render_ui_sprites(ui_dir)
    glyph_info = build_misans_glyph_header(SDK / "asuka_os_glyphs.h", spd2_w, spd2_adv, spd3_w, spd3_adv, soc_w, soc_adv)
    print(f"      -> {glyph_info['glyph_count']} glyphs ({glyph_info['glyph_bitmap_bytes']} B)")

    print("[3/5] Compiling asuka_os_frontend.c & applying 4 stock-UI removal NOPs...")
    custom_fw_path, fw_info = compile_clean_slate_firmware(unpacked, STAGE / "fw", SDK / "asuka_os_frontend.c")
    print(f"      -> RV32 module: {fw_info['custom_module_bytes']:,} B / 128 KiB")

    print("[4/5] Packing ZERO-stock-theme default.rfs (part 2) & stripped 00000001_0001.rfs (part 3)...")
    default_files = {}
    for p in sorted(DEFAULT_RFS_DIR.rglob("*")):
        if p.is_file():
            default_files[p.relative_to(DEFAULT_RFS_DIR).as_posix()] = p.read_bytes()
    cfg_def = json.dumps({
        "skeleton": 1,
        "resourceVersion": "0000",
        "resourceType": "1",
        "resourceCode": "00000000",
        "asuka_os_clean_slate": True,
        "stock_themes_deleted": True,
        "ani_frames_fps": 24,
        "ani_frames_count": ANIM_FRAMES,
    }, separators=(",", ":")).encode("utf-8")
    default_files["skin_config.json"] = cfg_def
    default_files["md5"] = hashlib.md5(cfg_def).hexdigest().encode("ascii")

    cfg_sec = json.dumps({
        "skeleton": 1,
        "resourceVersion": "0001",
        "resourceType": "1",
        "resourceCode": "00000001",
        "stock_themes_deleted": True,
    }, separators=(",", ":")).encode("utf-8")
    secondary_files = {
        "skin_config.json": cfg_sec,
        "md5": hashlib.md5(cfg_sec).hexdigest().encode("ascii"),
    }

    ota_info = build_zero_stock_ota(unpacked, custom_fw_path, default_files, secondary_files, OTA)
    print(f"      -> OTA size: {ota_info['output_size']:,} B (part2={ota_info['part2_default_rfs_bytes']:,} B, part3={ota_info['part3_secondary_rfs_bytes']:,} B)")

    print("[5/5] Self-verifying OTA container, partition integrity & zero stock assets...")
    orig_parts = [p for _, p in partitions(load_image())]
    new_dec = load_decrypted_container(OTA)
    new_parts = [p for _, p in partitions(new_dec)]
    changed = [i for i, (a, b) in enumerate(zip(orig_parts, new_parts)) if a != b]
    if changed != [0, 2, 3]:
        raise RuntimeError(f"Expected changed partitions [0, 2, 3], got {changed}")
    if program(new_parts[0]) != custom_fw_path.read_bytes():
        raise RuntimeError("FIT firmware round-trip mismatch!")

    def read_skin_files(part_bytes):
        off = part_bytes.index(b"-rom1fs-")
        return read_rom(part_bytes[off:])

    p2_files = read_skin_files(new_parts[2])
    p3_files = read_skin_files(new_parts[3])
    allowed_p2 = {"skin_config.json", "md5"}
    leaked_p2 = [k for k in p2_files if k not in allowed_p2 and not k.startswith(ANI_REL_DIR + "/") and not k.startswith(UI_REL_DIR + "/")]
    leaked_p3 = [k for k in p3_files if k not in allowed_p2]
    if leaked_p2 or leaked_p3:
        raise RuntimeError(f"Stock files leaked! p2={leaked_p2[:10]} p3={leaked_p3[:10]}")

    report = {
        "name": "Asuka OS Clean-Slate Frontend (Zero Stock Themes / Zero Page-Switching)",
        "ota_path": str(OTA),
        "ota_sha256": ota_info["output_sha256"],
        "ota_size": ota_info["output_size"],
        "orig_ota_size": sum(len(p) for p in orig_parts),
        "changed_partitions": changed,
        "bootloader_untouched": orig_parts[1] == new_parts[1],
        "part2_default_rfs_files": len(p2_files),
        "part2_default_rfs_bytes": ota_info["part2_default_rfs_bytes"],
        "part3_secondary_rfs_files": len(p3_files),
        "part3_secondary_rfs_bytes": ota_info["part3_secondary_rfs_bytes"],
        "stock_theme_files_remaining": 0,
        "animation": ani_info,
        "glyphs": glyph_info,
        "firmware": fw_info,
    }
    (OUT / "build_report.json").write_text(json.dumps(report, indent=2), encoding="utf8")
    print(f"DONE! Clean-Slate Asuka OS OTA verified: {OTA}")
    print(f"      Changed partitions: {changed} | Bootloader untouched: {report['bootloader_untouched']}")
    print(f"      part2 files: {len(p2_files)} (0 stock!) | part3 files: {len(p3_files)} (0 stock!)")


if __name__ == "__main__":
    main()
