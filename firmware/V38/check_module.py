"""Compile and compare the V38 RV32 module. No vehicle or stock ROM required."""
from pathlib import Path
import hashlib, os, subprocess, tempfile
here=Path(__file__).resolve().parent
prefix=os.getenv("CROSS_COMPILE","riscv32-esp-elf-")
gcc=[prefix+"gcc","-march=rv32imac","-mabi=ilp32"]
with tempfile.TemporaryDirectory() as tmp:
    obj=Path(tmp)/"frontend.o"
    elf=Path(tmp)/"module.elf"
    out=Path(tmp)/"module.bin"
    subprocess.run([*gcc,"-Os","-Wall","-Wextra","-ffreestanding","-fno-builtin","-fno-common","-fdata-sections","-ffunction-sections","-Icustom_c_sdk","-c","os2_v38/frontend.c","-o",obj],cwd=here,check=True)
    lib=Path(subprocess.check_output([*gcc,"-print-libgcc-file-name"],text=True).strip()).resolve()
    subprocess.run([*gcc,"-nostdlib","-Wl,--gc-sections","-Tcustom_c_sdk/linker.ld",obj,*([lib] if lib.is_file() else []),"-o",elf],cwd=here,check=True)
    subprocess.run([prefix+"objcopy","-O","binary",elf,out],check=True)
    sha=hashlib.sha256(out.read_bytes()).hexdigest()
    print("RV32 module SHA256",sha)
    if sha!="f8e5552ee9e93c8b993b094e18d5ed2563369c47d091fd5b4c810dce8b644ece":
        raise SystemExit("Module differs from release. Check compiler and source versions.")



