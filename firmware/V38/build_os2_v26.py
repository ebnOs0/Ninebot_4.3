"""Build Asuka OS 2.6 Safe-Slot Custom Firmware + Stock 1945 OS-Only Fast Restore.

Key Safety Architecture (verified by RV32 disassembly of TFT 1945 luban-lite_nand.c & bootloader.aic):
  1. Asuka-OS2-V26-SAFE-SLOT.bin (2 partitions ONLY, ~8.3 MB):
     - Part 0 (RAW TFT): Compiled os2_v26/frontend.c (NO ASUKA_QEMU), built on GPT's v2.2
       boot-animation (intro.h) + v2.1 CarPlay zero-occlusion & RTCP handlebar reverse-control.
       Written ONLY to the inactive A/B OS slot; active stock 1945 OS slot stays 100% untouched.
     - Part 1 (RAW TFATFS): target_path = "/data/asuka/asuka_os26.rfs" (ONLY the Asuka assets).
       Mounted at boot into LVGL ROMFS slot 1 ("asuka") via stock lv_fs_romfs_mount (0x401C4310).
     - NEVER modifies /data/romfs/default.rfs (eliminates TFATFS unlink->rename power-loss risk!).
     - NEVER modifies /data/romfs/00000001_0001.rfs, RAW4BLE (BLE chip), Fonts, or /data/bootloader.aic.
     - Pre-commit trial-boot fail-safe: if /data/asuka/asuka_os26.rfs fails to mount while
       upgrade_available == "1", reboots immediately BEFORE stock main()'s 25-second
       aic_ota_status_update() commits the slot, so SPL bootlimit=5 auto-rolls back to
       100% untouched Stock 1945 OS + 100% untouched Stock default.rfs!

  2. Stock-1945-OS-Only-Restore.bin (1 partition ONLY, ~3.6 MB):
     - Part 0 (RAW TFT): 100% bit-exact stock 1945 FIT (SHA-256 94cd65df...).
     - Flashes ONLY stock 1945 OS to the inactive A/B slot (~28k packets vs 146k full package),
       NEVER touching BLE, default.rfs, fonts, or bootloader.

  3. Asuka-OS2-V26-QEMU.bin (2 partitions, links os2_v26/qemu_only.c — simulator only; never install).
"""
import hashlib
import json
import struct
import zlib
from pathlib import Path

import build_asuka_os as base
from rom import partitions_with_headers, read_rom

OUT = base.KIT / "build" / "asuka-os2-v26"
SRC = base.KIT / "os2_v26"
OLD_V21_REAL = base.KIT / "build" / "asuka-os2-v21" / "Asuka-OS2-V21-REAL-CANDIDATE.bin"
SAFE_SLOT_BIN = OUT / "Asuka-OS2-V26-SAFE-SLOT.bin"
QEMU_BIN = OUT / "Asuka-OS2-V26-QEMU.bin"
STOCK_OS_ONLY_BIN = OUT / "Stock-1945-OS-Only-Restore.bin"

ASUKA_RFS_TARGET_PATH = b"/data/asuka/asuka_os26.rfs"
assert len(ASUKA_RFS_TARGET_PATH) <= 31, "TFATFS header target_path must fit in 31 bytes + NUL"


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def ninebot_ota_checksums(data: bytes) -> dict:
    """Exact Ninebot App Firmware.java checkCode, iapCRC (~sum), MD5, and SHA-256."""
    s = sum(data) & 0xFFFFFFFF
    inv_u32 = (~s) & 0xFFFFFFFF
    signed_inv = inv_u32 - 0x100000000 if inv_u32 >= 0x80000000 else inv_u32
    prod32 = (signed_inv * 17) & 0xFFFFFFFF
    signed_prod = prod32 - 0x100000000 if prod32 >= 0x80000000 else prod32
    check_code = abs(signed_prod) % 100000000
    return {
        "size": len(data),
        "packets_128b": (len(data) + 127) // 128,
        "iap_crc_u32": inv_u32,
        "iap_crc_hex": f"0x{inv_u32:08x}",
        "app_check_code": check_code,
        "md5": hashlib.md5(data).hexdigest(),
        "sha256": sha256_hex(data),
    }


def extract_asuka_only_files(unpacked: Path) -> dict[str, bytes]:
    """Deterministically extract ONLY the Asuka assets (zero stock files)."""
    if sha256_hex(OLD_V21_REAL.read_bytes()) != "b98b5b3f5ebd198e569532d32570ec9d6ec93a1ff6368f5b8d381c4b9dafdb3c":
        raise RuntimeError("Pinned v2.1 real candidate SHA-256 mismatch")
    v21_parts = [p for _, p in base.partitions(base.load_decrypted_container(OLD_V21_REAL))]
    stock_parts = [p for _, p in base.partitions(base.load_image())]
    v21_files = read_rom(v21_parts[2][128:])
    stock_files = read_rom(stock_parts[2][128:])

    asuka_only = {}
    for rel, content in sorted(v21_files.items()):
        if rel not in stock_files:
            asuka_only[rel] = content
    # Include a minimal skin_config.json + md5 ONLY if absent, keeping our ROMFS self-contained
    if not asuka_only:
        raise RuntimeError("No Asuka-specific assets found")
    # Use exactly the glyphs referenced by 1945 system_status_bottom_bar_view.
    from PIL import Image, ImageFont, ImageDraw
    import io
    font = ImageFont.truetype(str(unpacked/"fonts/Ninebot_Icon.ttf"),22)
    folder = next(x.rsplit("/",1)[0] for x in asuka_only if x.endswith("/tt_hibeam.png"))
    for label,glyph in (("position",0xe022),("low",0xe024),("high",0xe035)):
        for active in (0,):
            im=Image.new("RGBA",(28,24))
            color=((90,190,255) if label=="high" else (97,194,1)) if active else (82,88,96)
            draw=ImageDraw.Draw(im)
            l,t,r,b=draw.textbbox((0,0),chr(glyph),font=font)
            draw.text(((28-r-l)//2,(24-b-t)//2),chr(glyph),font=font,fill=color+(255,))
            out=io.BytesIO()
            im.save(out,format="PNG")
            asuka_only[f"{folder}/lamp_{label}_{active}.png"]=out.getvalue()
    # Copy the unmodified 1945 PNG data. Only the dim states above need the OEM font.
    oem_png = {'position_1': 'skin/image/fd60ffd031548b415c6e1f054aea1455b1bcd94b.png', 'low_1': 'skin/image/e47edc68eb407076914cb2ea1aad9898d062dd86.png', 'high_1': 'skin/image/6005574c356242f22c443fc438d56aec5d4f13ec.png', 'fog_0': 'skin/image/54fc7a6a7f7615dca37793766fc7b2340c806859.png', 'fog_1': 'skin/image/7cb883237749c485d68fc45cf89e6fa80b6c08b0.png'}
    for state, path in oem_png.items():
        asuka_only[f"{folder}/lamp_{state}.png"]=stock_files[path]
    label=Image.new('RGBA',(240,32))
    ImageDraw.Draw(label).text((0,0),"投屏中 · 确定",font=ImageFont.truetype("msyhbd.ttc",21),fill="white")
    out=io.BytesIO()
    label.save(out,"PNG")
    asuka_only[folder+"/cp_select.png"]=out.getvalue()
    # JPEG MCU-aligned lossless tile packing. No resizing, no re-encoding.
    import sys
    sys.path.insert(0,str(base.KIT.parents[4]/"tmp/n3-codec-v25"))
    import turbojpeg
    prefix="skin/ani_frames/asuka24/"
    first=asuka_only[prefix+"000.jpg"]
    for name,x in (("left",0),("right",336)):
        asuka_only[prefix+name+".jpg"]=turbojpeg.transform(first,crop=True,x=x,y=0,w=144,h=272)
    for i in range(192):
        path=prefix+f"{i:03}.jpg"
        asuka_only[path]=turbojpeg.transform(asuka_only[path],crop=True,x=144,y=0,w=192,h=272)
    return asuka_only


def build_tfatfs_header(template_hdr: bytes, target_path: bytes) -> bytearray:
    assert len(template_hdr) == 128
    assert template_hdr[:12] == b"RAW TFATFS\x00\x00"
    hdr = bytearray(template_hdr)
    hdr[48:80] = b"\x00" * 32
    hdr[48:48 + len(target_path)] = target_path
    return hdr


def pack_custom_container(parts_specs: list[tuple[bytearray, bytes, bool]], dest: Path) -> dict:
    """Pack an arbitrary-length (1..N) Ninebot TEA OTA container and verify roundtrip."""
    plain = bytearray()
    for i, (hdr_tpl, payload, write_crc32) in enumerate(parts_specs):
        hdr = bytearray(hdr_tpl)
        off = len(plain)
        hdr_size = len(hdr)
        size = len(payload)
        if i == len(parts_specs) - 1:
            next_off, gap = 0, 0
        else:
            end_off = off + hdr_size + size
            next_off = (end_off + 127) & ~127
            gap = next_off - end_off
        struct.pack_into("<I", hdr, 12, size)
        if write_crc32:
            struct.pack_into("<I", hdr, 16, zlib.crc32(payload) & 0xFFFFFFFF)
        struct.pack_into("<I", hdr, 20, next_off)
        struct.pack_into("<I", hdr, 24, hdr_size)
        hdr[28:44] = hashlib.md5(payload).digest()
        plain.extend(hdr)
        plain.extend(payload)
        if gap:
            plain.extend(bytes(gap))

    # Align so (len(plain) + 4-byte TEA checksum) is multiple of 8 bytes
    rem = (len(plain) + 4) % 8
    if rem:
        plain.extend(bytes(8 - rem))

    blob = base.encrypt_ninebot_tea(bytes(plain))
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(".pending")
    tmp.write_bytes(blob)

    # Strict round-trip container decrypt + partition header/MD5 verification
    dec = base.load_decrypted_container(tmp)
    parsed = list(partitions_with_headers(dec))
    if len(parsed) != len(parts_specs):
        raise RuntimeError(f"Partition count mismatch: {len(parsed)} != {len(parts_specs)}")
    for idx, ((pname, rhdr, target, payload), (_, expected_payload, _)) in enumerate(zip(parsed, parts_specs)):
        if payload != expected_payload:
            raise RuntimeError(f"Roundtrip payload mismatch on partition {idx} ({pname})")
        if pname == "RAW TFATFS":
            if target != ASUKA_RFS_TARGET_PATH:
                raise RuntimeError(f"Unexpected TFATFS target_path: {target!r}")
    tmp.replace(dest)
    return {
        "path": str(dest),
        "partition_count": len(parsed),
        "partitions": [
            {
                "index": i,
                "name": pname,
                "target_path": target.decode("ascii"),
                "size": len(payload),
                "md5": hashlib.md5(payload).hexdigest(),
                "sha256": sha256_hex(payload),
            }
            for i, (pname, _, target, payload) in enumerate(parsed)
        ],
        "checksums": ninebot_ota_checksums(blob),
    }


def compile_os2_v26(unpacked: Path, src_file: Path, work_dir: Path) -> tuple[Path, dict, int]:
    fw_path, info = base.compile_clean_slate_firmware(unpacked, work_dir, src_file)
    used = int(info["size_summary"].splitlines()[1].split()[3])
    if used > 0x1FF00:
        raise RuntimeError(f"IPC overlap: {used} > {0x1FF00}")
    return fw_path, info, used


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    unpacked = base.TFT / "unpacked"
    manifest = json.loads((unpacked / "manifest.json").read_text(encoding="utf8"))
    entries = manifest["partitions"]

    part0_hdr = (unpacked / entries[0]["header_file"]).read_bytes()
    part2_hdr_tpl = (unpacked / entries[2]["header_file"]).read_bytes()
    skin_hdr_tpl = (unpacked / entries[2]["skin"]["skin_header_file"]).read_bytes()

    # 1. Build dedicated /data/asuka/asuka_os26.rfs (ONLY Asuka assets, zero stock files!)
    asuka_files = extract_asuka_only_files(unpacked)
    asuka_rfs = base.build_skin_rfs(skin_hdr_tpl, asuka_files)
    # Verify SKIN header MD5
    _, shdr_len, _, sbody_len = struct.unpack_from("<IIII", asuka_rfs, 12)
    if asuka_rfs[28:44] != hashlib.md5(asuka_rfs[shdr_len:shdr_len + sbody_len]).digest():
        raise RuntimeError("asuka_os26.rfs SKIN MD5 mismatch")
    (OUT / "asuka_os26.rfs").write_bytes(asuka_rfs)
    asuka_tfatfs_hdr = build_tfatfs_header(part2_hdr_tpl, ASUKA_RFS_TARGET_PATH)

    # 2. Build Asuka-OS2-V26-SAFE-SLOT.bin (Real-car Safe-Slot, NO ASUKA_QEMU, 2 partitions ONLY)
    real_fw, real_info, real_used = compile_os2_v26(unpacked, SRC / "frontend.c", OUT / "fw_real")
    real_fit = base.rebuild_fit(unpacked, entries[0], firmware_override=real_fw)
    if len(real_fit) > 6 * 1024 * 1024:
        raise RuntimeError("OS FIT exceeds 6 MiB slot")
    safe_slot_meta = pack_custom_container(
        [
            (bytearray(part0_hdr), real_fit, True),
            (asuka_tfatfs_hdr, asuka_rfs, True),
        ],
        SAFE_SLOT_BIN,
    )
    safe_slot_meta.update(
        module_bytes=real_used,
        remaining_bytes=0x1FF00 - real_used,
        asuka_asset_files=len(asuka_files),
        touches_stock_default_rfs=False,
        touches_ble=False,
        touches_fonts=False,
        touches_bootloader=False,
    )

    # 3. Build Asuka-OS2-V26-QEMU.bin (QEMU workstation build, simulator only; never install)
    qemu_fw, qemu_info, qemu_used = compile_os2_v26(unpacked, SRC / "qemu_only.c", OUT / "fw_qemu")
    qemu_fit = base.rebuild_fit(unpacked, entries[0], firmware_override=qemu_fw)
    qemu_meta = pack_custom_container(
        [
            (bytearray(part0_hdr), qemu_fit, True),
            (asuka_tfatfs_hdr, asuka_rfs, True),
        ],
        QEMU_BIN,
    )
    qemu_meta.update(
        module_bytes=qemu_used,
        remaining_bytes=0x1FF00 - qemu_used,
        asuka_asset_files=len(asuka_files),
    )

    # 4. Build Stock-1945-OS-Only-Restore.bin (1-partition Stock 1945 OS-only fast restore, ~3.6 MB)
    stock_fit = (unpacked / entries[0]["payload_file"]).read_bytes()
    assert sha256_hex(stock_fit) == entries[0]["sha256"]
    stock_os_only_meta = pack_custom_container(
        [
            (bytearray(part0_hdr), stock_fit, True),
        ],
        STOCK_OS_ONLY_BIN,
    )
    stock_os_only_meta.update(
        touches_stock_default_rfs=False,
        touches_ble=False,
        touches_fonts=False,
        touches_bootloader=False,
    )

    stock_full_checks = ninebot_ota_checksums((base.TFT / "tft_Z0GXBYX26F2C0121_1945.bin").read_bytes())

    report = {
        "name": "Asuka OS 2.6 Safe-Slot (Boot Animation + Isolated /data/asuka/asuka_os26.rfs + Pre-Commit Fail-Safe)",
        "vehicle_release": False,
        "safe_slot_candidate": safe_slot_meta,
        "qemu_build": qemu_meta,
        "stock_1945_os_only_restore": stock_os_only_meta,
        "stock_1945_full_restore": stock_full_checks,
    }
    (OUT / "build_report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf8")

    print(f"[OK] Asuka OS 2.6 Safe-Slot   : {SAFE_SLOT_BIN}")
    print(f"     Size / Packets           = {safe_slot_meta['checksums']['size']:,} B ({safe_slot_meta['checksums']['packets_128b']:,} pkts)")
    print(f"     SHA-256                  = {safe_slot_meta['checksums']['sha256']}")
    print(f"     MD5 / iapCRC             = {safe_slot_meta['checksums']['md5']} / {safe_slot_meta['checksums']['iap_crc_hex']} (checkCode={safe_slot_meta['checksums']['app_check_code']})")
    print(f"     Module bytes             = {real_used} / {0x1FF00} (headroom {0x1FF00 - real_used} B)")
    print(f"     Partitions               = 2 ONLY: [RAW TFT, RAW TFATFS -> /data/asuka/asuka_os26.rfs ({len(asuka_files)} files)]")
    print(f"[OK] Stock 1945 OS-Only Fast  : {STOCK_OS_ONLY_BIN}")
    print(f"     Size / Packets           = {stock_os_only_meta['checksums']['size']:,} B ({stock_os_only_meta['checksums']['packets_128b']:,} pkts)")
    print(f"     SHA-256                  = {stock_os_only_meta['checksums']['sha256']}")
    print(f"     MD5 / iapCRC             = {stock_os_only_meta['checksums']['md5']} / {stock_os_only_meta['checksums']['iap_crc_hex']}")
    print(f"[OK] Asuka OS 2.6 QEMU (BLOCK): {QEMU_BIN}")
    print(f"     SHA-256                  = {qemu_meta['checksums']['sha256']}")


if __name__ == "__main__":
    main()
    import subprocess, sys
    subprocess.run([sys.executable, "-X", "utf8", "-B", "-S", str(base.KIT.parents[4]/"scripts/check-asuka-v26.py")],check=True)
