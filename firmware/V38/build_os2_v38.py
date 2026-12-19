"""V38 OTA cleanup and recoverable theme imports."""
import build_os2_v26 as pack
from build_os2_v26 import base, read_rom, OLD_V21_REAL

OUT = pack.OUT.parent / 'asuka-os2-v38-theme-net'
SAFE_SLOT_BIN = OUT / 'Asuka-OS2-V38-SAFE-SLOT.bin'
STOCK_OS_ONLY_BIN = OUT / pack.STOCK_OS_ONLY_BIN.name

if __name__ == '__main__':
    import hashlib
    stock = base.KIT.parent / 'unpacked/tft_main/firmware_rv32.bin'
    if hashlib.sha256(stock.read_bytes()).hexdigest() != '06aa1058279661b3d5b52501406e9ecdab3339b4d4e768c31594db4d7379fff3':
        raise RuntimeError('CPU counters require verified stock 1945')

    original = pack.OUT / 'asuka_os26.rfs'
    asset_src = base.KIT / 'os2_v35'
    pack.OUT, pack.SRC = OUT, base.KIT / 'os2_v38'
    pack.SAFE_SLOT_BIN, pack.STOCK_OS_ONLY_BIN = SAFE_SLOT_BIN, STOCK_OS_ONLY_BIN
    pack.QEMU_BIN = OUT / 'simulator' / 'Asuka-OS2-V38-QEMU.sim'

    original_assets = pack.extract_asuka_only_files
    additions = ["ring.jpg", "ring_hint.png", "ring_row.png", "ring_sel.png", "ring_val.png", "ring_big.png"]
    additions.extend(sorted(p.name for p in asset_src.glob("hud*.png")))

    import base64, subprocess, json
    compact = {}
    def with_standby(root):
        files = original_assets(root)
        files['skin/asuka_os/v_cp29.jpg'] = (asset_src / 'v_cp29.jpg').read_bytes()
        for name in additions:
            files["skin/asuka_os/" + name] = (asset_src / name).read_bytes()
        icons = [base64.b64encode(files[f"skin/asuka_os/lamp_{key}_1.png"]).decode()
                 for key in ("position", "low", "high", "fog")]
        encoded = subprocess.check_output(
            ["node", str(asset_src / "compact.cjs")],
            input=json.dumps(icons).encode()
        ).splitlines()
        assert len(encoded) == 6
        for i, data in enumerate(encoded):
            compact[f"skin/asuka_os/small{i}.png"] = base64.b64decode(data)
        files.update(compact)
        return files

    pack.extract_asuka_only_files = with_standby

    import io, contextlib
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        pack.main()
    print(output.getvalue().replace('Asuka OS 2.6', 'Asuka OS 3.8'))

    assets = read_rom((OUT / original.name).read_bytes()[128:])
    for name in additions:
        if assets.pop("skin/asuka_os/" + name) != (asset_src / name).read_bytes():
            raise RuntimeError(name)
    del assets['skin/asuka_os/v_cp29.jpg']
    for path, data in compact.items():
        assert assets.pop(path) == data
    if assets != read_rom(original.read_bytes()[128:]):
        raise RuntimeError('resource partition differs from V26')

    report = OUT / 'build_report.json'
    report.write_text(report.read_text('utf8').replace('Asuka OS 2.6', 'Asuka OS 3.8'), 'utf8')
