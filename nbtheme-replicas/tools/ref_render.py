"""Render single 854x480 reference frames of the original MiOS .ntm themes via the NTM1 VM simulator."""
from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "_tools/MiOS-NTM-Theme-Design/tools"))
from ntm_preview import NtmPackage, NtmSimulator  # noqa: E402

THEMES = Path("/Users/e0420000/Desktop/git/ninebot-tft-miui-firmware/themes")

BASE = {
    "time_s": 0.0, "speed": 0.0, "power_w": 0.0, "peak_pwr_w": 3800.0,
    "bat_pct": 76.0, "range_km": 41.0, "nos_pct": 80.0, "gear_id": 0.0,
    "ready": 0.0, "nitro_act": 0.0, "hour": 13.0, "minute": 18.0, "has_hw_nos": 1.0,
}

SCENES = {
    "park": dict(ready=0.0, gear_id=0.0),
    "gearA": dict(ready=1.0, gear_id=1.0, speed=0.0),
    "gearE": dict(ready=1.0, gear_id=2.0, speed=18.0, power_w=600.0),
    "gearD": dict(ready=1.0, gear_id=3.0, speed=28.0, power_w=1300.0),
    "gearS": dict(ready=1.0, gear_id=4.0, speed=41.0, power_w=2600.0),
    "gearX1": dict(ready=1.0, gear_id=5.0, speed=52.0, power_w=3100.0),
    "gearX2": dict(ready=1.0, gear_id=6.0, speed=63.0, power_w=3300.0),
    "regen": dict(ready=1.0, gear_id=4.0, speed=24.0, power_w=-900.0),
    "full": dict(ready=1.0, gear_id=5.0, speed=46.0, power_w=6900.0),
}


def render(theme: str, scene: str, out_dir: Path, frames: int = 60) -> Path:
    pkg = NtmPackage((THEMES / f"{theme}.ntm").read_bytes())
    vm = NtmSimulator(pkg)
    vm.reset()
    vm.boot_active = 0
    telem = dict(BASE, **SCENES[scene])
    img = None
    for _ in range(frames):
        telem["time_s"] += 0.04
        img = vm.render_frame(telem, dt_s=0.04, dock_cursor=2, menu_pop_t=0.0)
    out = out_dir / f"{theme}_{scene}.png"
    img.save(out)
    return out


if __name__ == "__main__":
    out_dir = ROOT / "ref"
    out_dir.mkdir(exist_ok=True)
    theme = sys.argv[1]
    for sc in (sys.argv[2:] or SCENES):
        print(render(theme, sc, out_dir))
