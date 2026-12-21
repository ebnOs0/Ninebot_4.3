"""Log every high-level draw call the NTM1 VM simulator makes for one frame of an original theme."""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ref_render import BASE, SCENES, THEMES, NtmPackage, NtmSimulator  # noqa: E402

HOOKS = [
    "_draw_a8_text", "_fill_rect_alpha", "_draw_poly_rgba", "_draw_chamfer_panel", "_draw_hex_cell",
    "_draw_hex_grid", "_draw_diag_bar", "_draw_hazard_tape", "_draw_seg_bar", "_draw_slant_speed",
    "_draw_sine_scope", "_draw_polyline_rgba", "_draw_arc_rgba", "_draw_rrect_rgba", "_draw_radial_glow",
    "_draw_linear_grad", "_draw_sprite_rot", "_draw_dyn_text", "_draw_navi_icon",
]


def trace(theme: str, scene: str, frames: int = 60) -> list[tuple[str, tuple]]:
    vm = NtmSimulator(NtmPackage((THEMES / f"{theme}.ntm").read_bytes()))
    vm.reset()
    vm.boot_active = 0
    log: list[tuple[str, tuple]] = []
    depth = [0]
    for name in HOOKS:
        orig = getattr(vm, name)

        def wrapper(*a, _o=orig, _n=name, **k):
            if depth[0] == 0 and rec[0]:
                log.append((_n, tuple(x for x in a if not hasattr(x, "paste")), vm.alpha_mul, vm.ofs_x, vm.ofs_y))
            depth[0] += 1
            try:
                return _o(*a, **k)
            finally:
                depth[0] -= 1
        setattr(vm, name, wrapper)
    rec = [False]
    telem = dict(BASE, **SCENES[scene])
    for i in range(frames):
        rec[0] = i == frames - 1
        telem["time_s"] += 0.04
        vm.render_frame(telem, dt_s=0.04, dock_cursor=2, menu_pop_t=0.0)
    return log


if __name__ == "__main__":
    for name, args, am, ox, oy in trace(sys.argv[1], sys.argv[2]):
        fmt = []
        for a in args:
            fmt.append(f"{a:.1f}" if isinstance(a, float) else repr(a))
        extra = f" am={am:.2f}" if am < 0.999 else ""
        extra += f" ofs=({ox:.0f},{oy:.0f})" if (ox or oy) else ""
        print(name[1:], ", ".join(fmt) + extra)
