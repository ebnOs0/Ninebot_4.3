"""Compile custom RISC-V C firmware module, link into TFT 1945, and repack OTA .bin.

Pipeline:
  1. Compiles boot_reloc.S and custom_module.c (or any user .c sources) using
     the installed RISC-V 32-bit GCC toolchain (riscv32-esp-elf-gcc).
  2. Verifies entry point (0x40660000) and size bounds (< 128 KiB PSRAM).
  3. Reads unmodified unpacked/tft_main/firmware_rv32.bin (read-only!), applies
     the 3 verified hooks:
       - 0x40000048 (_start): boot-time relocator call before .bss zeroing
       - 0x401E2798 (rt_hw_board_init): reserve 0x40660000..0x40680000 from heap
       - 0x400512E0 (lvgl_main_loop): call custom_lvgl_hook() at 0x40660000
  4. Appends boot_reloc.bin + custom_module.bin at 0x4036CD00.
  5. Repacks a complete encrypted NinebotTea OTA .bin with updated FIT data-size,
     FIT MD5, partition CRC32/MD5, and NinebotTea checksum.

Never modifies the original OTA binary or unpacked/ originals.
"""
import argparse
import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path

SDK_DIR = Path(__file__).resolve().parent
KIT_DIR = SDK_DIR.parent
TFT_ROOT = KIT_DIR.parent
sys.path.insert(0, str(KIT_DIR))
sys.path.insert(0, str(TFT_ROOT / 'emulator'))

from fw_repack import repack_ota, load_decrypted_container  # noqa: E402
from rom import partitions, program  # noqa: E402

ORIGINAL_FW_SIZE = 0x36CCDC
APPEND_OFFSET = 0x36CD00
STUB_SIZE = 0x60
STUB_PAYLOAD_SIZE_OFF = 0x58
STUB_MAGIC_OFF = 0x5C
STUB_MAGIC = 0x4E33524C
CUSTOM_MAX_BYTES = 0x1FF00  # 0x40660000..0x4067FF00 (top 256B reserved for status)

# Verified original instruction bytes at hook sites (safety check against wrong base FW)
EXPECT_START_0048 = bytes.fromhex('1385810397c54a009385054e')  # addi a0,gp,56; auipc a1,0x4ac; addi a1,a1,1248
EXPECT_HEAP_1E2798 = bytes.fromhex('b7056840')                # lui a1, 0x40680
EXPECT_LVGL_512E0 = bytes.fromhex('97a01700e7804043')         # auipc ra,0x17a; jalr 1076(ra)

# Patched instruction bytes
PATCH_START_0048 = struct.pack('<3I', 0x4036D2B7, 0xD0028293, 0x00028367)  # lui t0,0x4036d; addi t0,t0,-0x300; jalr t1,0(t0)
PATCH_HEAP_1E2798 = struct.pack('<I', 0x406605B7)                           # lui a1, 0x40660
PATCH_LVGL_512E0 = struct.pack('<2I', 0x406600B7, 0x000080E7)               # lui ra, 0x40660; jalr 0(ra)


def find_toolchain(explicit_dir=None):
    candidates = []
    if explicit_dir:
        candidates.append(Path(explicit_dir))
    env_tc = os.environ.get('RISCV_TOOLCHAIN')
    if env_tc:
        candidates.append(Path(env_tc))
    home = Path.home()
    candidates.extend([
        home / '.platformio/packages/toolchain-riscv32-esp/bin',
        home / '.platformio/packages/toolchain-riscv/bin',
    ])
    prefixes = ('riscv32-esp-elf-', 'riscv32-unknown-elf-', 'riscv-none-embed-', 'riscv-none-elf-')
    for base in candidates:
        if not base.is_dir():
            continue
        for prefix in prefixes:
            gcc = base / f'{prefix}gcc.exe'
            objcopy = base / f'{prefix}objcopy.exe'
            size_tool = base / f'{prefix}size.exe'
            nm_tool = base / f'{prefix}nm.exe'
            if gcc.is_file() and objcopy.is_file():
                return {'gcc': gcc, 'objcopy': objcopy, 'size': size_tool, 'nm': nm_tool, 'prefix': prefix}
    for prefix in prefixes:
        gcc = shutil.which(f'{prefix}gcc')
        objcopy = shutil.which(f'{prefix}objcopy')
        if gcc and objcopy:
            return {
                'gcc': Path(gcc),
                'objcopy': Path(objcopy),
                'size': Path(shutil.which(f'{prefix}size') or ''),
                'nm': Path(shutil.which(f'{prefix}nm') or ''),
                'prefix': prefix,
            }
    raise FileNotFoundError('No riscv32 GCC toolchain found. Set RISCV_TOOLCHAIN or install PlatformIO riscv32.')


def run_cmd(cmd, cwd=None):
    res = subprocess.run([str(c) for c in cmd], cwd=cwd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f'Command failed ({res.returncode}): {cmd}\nSTDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}')
    return res.stdout.strip()


def build_custom_firmware(sources, unpacked_dir, build_dir, out_ota, *, rebuild_skins=False, toolchain_dir=None):
    tc = find_toolchain(toolchain_dir)
    gcc_ver = run_cmd([tc['gcc'], '--version']).splitlines()[0]
    build_dir = Path(build_dir)
    build_dir.mkdir(parents=True, exist_ok=True)

    # 1. Assemble boot_reloc.S -> boot_reloc.bin (exact 0x60 bytes)
    reloc_obj = build_dir / 'boot_reloc.o'
    reloc_elf = build_dir / 'boot_reloc.elf'
    reloc_bin = build_dir / 'boot_reloc.bin'
    run_cmd([tc['gcc'], '-march=rv32i_zifencei', '-mabi=ilp32', '-c', SDK_DIR / 'boot_reloc.S', '-o', reloc_obj])
    run_cmd([tc['gcc'], '-march=rv32i_zifencei', '-mabi=ilp32', '-nostdlib', '-Ttext=0x4036CD00', reloc_obj, '-o', reloc_elf])
    run_cmd([tc['objcopy'], '-O', 'binary', reloc_elf, reloc_bin])
    stub = bytearray(reloc_bin.read_bytes())
    if len(stub) != STUB_SIZE or struct.unpack_from('<I', stub, STUB_MAGIC_OFF)[0] != STUB_MAGIC:
        raise RuntimeError(f'Unexpected boot_reloc.bin layout: len={len(stub):#x}')

    # 2. Compile & link C sources -> custom_module.elf -> custom_module.bin
    objs = []
    for src in sources:
        src_path = Path(src).resolve()
        obj_path = build_dir / (src_path.stem + '.o')
        run_cmd([
            tc['gcc'], '-march=rv32imac', '-mabi=ilp32', '-Os', '-Wall', '-Wextra',
            '-ffreestanding', '-fno-builtin', '-fno-common', '-fdata-sections', '-ffunction-sections',
            f'-I{SDK_DIR}', '-c', src_path, '-o', obj_path,
        ])
        objs.append(obj_path)

    mod_elf = build_dir / 'custom_module.elf'
    mod_bin = build_dir / 'custom_module.bin'
    mod_map = build_dir / 'custom_module.map'
    libgcc = Path(run_cmd([tc['gcc'], '-march=rv32imac', '-mabi=ilp32', '-print-libgcc-file-name']))
    link_cmd = [
        tc['gcc'], '-march=rv32imac', '-mabi=ilp32', '-nostdlib', '-Wl,--gc-sections',
        f'-Wl,-Map={mod_map}', f'-T{SDK_DIR / "linker.ld"}', *objs,
    ]
    if libgcc.is_file():
        link_cmd.append(libgcc)
    link_cmd.extend(['-o', mod_elf])
    run_cmd(link_cmd)
    run_cmd([tc['objcopy'], '-O', 'binary', mod_elf, mod_bin])

    # Verify entry point and symbols via nm
    nm_out = run_cmd([tc['nm'], '-n', mod_elf]) if tc['nm'].is_file() else ''
    size_out = run_cmd([tc['size'], mod_elf]) if tc['size'].is_file() else ''
    if '40660000 T custom_lvgl_hook' not in nm_out:
        raise RuntimeError(f'Entry point custom_lvgl_hook must be at 0x40660000! nm:\n{nm_out}')

    payload = bytearray(mod_bin.read_bytes())
    if len(payload) % 4 != 0:
        payload.extend(bytes(4 - (len(payload) % 4)))
    if len(payload) > CUSTOM_MAX_BYTES:
        raise RuntimeError(f'Custom payload too large ({len(payload)} > {CUSTOM_MAX_BYTES} bytes)')

    # Patch payload size into boot_reloc header
    struct.pack_into('<I', stub, STUB_PAYLOAD_SIZE_OFF, len(payload))

    # 3. Load unmodified unpacked firmware_rv32.bin and apply 3 surgical hooks
    base_fw_path = Path(unpacked_dir) / 'tft_main' / 'firmware_rv32.bin'
    fw = bytearray(base_fw_path.read_bytes())
    if len(fw) != ORIGINAL_FW_SIZE:
        raise RuntimeError(f'Unexpected base firmware_rv32.bin size: {len(fw):#x}')
    if bytes(fw[0x48:0x54]) != EXPECT_START_0048:
        raise RuntimeError('Hook check failed at 0x40000048 (_start)')
    if bytes(fw[0x1E2798:0x1E279C]) != EXPECT_HEAP_1E2798:
        raise RuntimeError('Hook check failed at 0x401E2798 (rt_hw_board_init)')
    if bytes(fw[0x512E0:0x512E8]) != EXPECT_LVGL_512E0:
        raise RuntimeError('Hook check failed at 0x400512E0 (lvgl_main_loop)')

    fw[0x48:0x54] = PATCH_START_0048
    fw[0x1E2798:0x1E279C] = PATCH_HEAP_1E2798
    fw[0x512E0:0x512E8] = PATCH_LVGL_512E0

    # Pad to 0x36CD00 and append boot_reloc + compiled C payload
    fw.extend(bytes(APPEND_OFFSET - len(fw)))
    fw.extend(stub)
    fw.extend(payload)

    custom_fw_path = build_dir / 'custom_firmware_rv32.bin'
    custom_fw_path.write_bytes(fw)

    # 4. Repack complete NinebotTea OTA .bin
    repack_info = repack_ota(
        unpacked_dir,
        out_ota,
        rebuild_skins=rebuild_skins,
        firmware_override=custom_fw_path,
        encrypt=True,
    )

    # 5. Self-verify rebuilt OTA decrypts cleanly & FIT MD5 passes
    dec = load_decrypted_container(out_ota)
    parts = [p for _, p in partitions(dec)]
    extracted_code = program(parts[0])
    if extracted_code != bytes(fw):
        raise RuntimeError('Round-trip FIT extraction mismatch after OTA repack')

    report = {
        'toolchain': str(tc['gcc']),
        'gcc_version': gcc_ver,
        'sources': [str(Path(s).resolve()) for s in sources],
        'custom_module_bytes': len(payload),
        'custom_region': '0x40660000..0x40680000 (128 KiB reserved PSRAM)',
        'hooks': {
            'boot_reloc': '0x40000048 -> 0x4036CD00',
            'heap_limit': '0x401E2798 (0x40680000 -> 0x40660000)',
            'lvgl_tick': '0x400512E0 -> 0x40660000 (custom_lvgl_hook)',
        },
        'size_summary': size_out,
        'custom_firmware_path': str(custom_fw_path),
        'custom_firmware_size': len(fw),
        'custom_firmware_sha256': hashlib.sha256(fw).hexdigest(),
        'rebuilt_ota': repack_info,
        'fit_self_verify_ok': True,
        'qemu_verify_cmd': f'python qemu_board.py --ota "{Path(out_ota).resolve()}" --ticks 2600 --power-on --speed 42 --battery 78 --frame custom-rebuilt-fw-frame.png',
    }
    report_path = build_dir / 'build_report.json'
    report_path.write_text(json.dumps(report, indent=2), encoding='utf8')
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Compile custom RV32 C firmware and repack Ninebot N3 TFT 1945 OTA.')
    parser.add_argument('sources', nargs='*', default=[str(SDK_DIR / 'custom_module.c')],
                        help='C source files to compile (default: custom_module.c)')
    parser.add_argument('--unpacked', type=Path, default=TFT_ROOT / 'unpacked')
    parser.add_argument('--build-dir', type=Path, default=KIT_DIR / 'build')
    parser.add_argument('--out', type=Path, default=KIT_DIR / 'build' / 'custom_rebuilt_ota.bin')
    parser.add_argument('--rebuild-skins', action='store_true', help='Also rebuild skin .rfs from unpacked/skins/*')
    parser.add_argument('--toolchain', type=Path, help='Optional path to riscv32 GCC bin directory')
    args = parser.parse_args()
    result = build_custom_firmware(
        args.sources, args.unpacked, args.build_dir, args.out,
        rebuild_skins=args.rebuild_skins, toolchain_dir=args.toolchain,
    )
    print(json.dumps(result, indent=2))
