"""
Ninebot N3 4.3" Custom Theme Wireless Hot-Load Client (TCP 16870, N3TP protocol)

Supports:
  - Full theme package push (`active.rfs` or `.nbtheme`) -> atomic persist to `/data/themes/active.rfs`
    with immediate hot-reload on dashboard (zero reboot, zero firmware reflash, survives power-off).
  - Live layout RAM preview (`TCMD_LIVE_LAYOUT`) for instant drag-and-drop sync.
  - One-click reset to built-in default theme (`TCMD_RESET_DEF`).
  - Built-in `--self-test` using a local loopback mock server.

Usage:
  python push_theme.py --self-test
  python push_theme.py --host 192.168.43.1 --push active.rfs
  python push_theme.py --host 192.168.43.1 --live-layout theme.bin
  python push_theme.py --host 192.168.43.1 --reset
"""
from __future__ import annotations

import argparse
import socket
import struct
import sys
import threading
import zlib
from pathlib import Path

N3_THEME_TCP_PORT = 16870
N3_THEME_PKT_MAGIC = 0x5054334E  # "N3TP"
N3_THEME_MAX_PKG_BYTES = 2 * 1024 * 1024  # 2.0 MiB hard cap
CHUNK_SIZE = 4096

TCMD_HELLO = 0x01
TCMD_BEGIN_PKG = 0x02
TCMD_DATA_CHUNK = 0x03
TCMD_COMMIT_PKG = 0x04
TCMD_RESET_DEF = 0x05
TCMD_LIVE_LAYOUT = 0x06
TCMD_ACK = 0x80
TCMD_ERR = 0x81

HDR_FMT = "<IBBHII"
HDR_SIZE = struct.calcsize(HDR_FMT)
assert HDR_SIZE == 16


def pack_pkt(cmd: int, payload: bytes = b"", param0: int = 0, param1: int = 0, flags: int = 0) -> bytes:
    if len(payload) > 4096:
        raise ValueError(f"payload too large: {len(payload)}")
    hdr = struct.pack(HDR_FMT, N3_THEME_PKT_MAGIC, cmd, flags, len(payload), param0, param1)
    return hdr + payload


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("connection closed prematurely")
        buf.extend(chunk)
    return bytes(buf)


def recv_pkt(sock: socket.socket) -> tuple[int, int, int, bytes]:
    raw_hdr = recv_exact(sock, HDR_SIZE)
    magic, cmd, _flags, plen, param0, param1 = struct.unpack(HDR_FMT, raw_hdr)
    if magic != N3_THEME_PKT_MAGIC:
        raise ValueError(f"bad packet magic: 0x{magic:08x}")
    payload = recv_exact(sock, plen) if plen else b""
    return cmd, param0, param1, payload


def send_and_expect_ack(sock: socket.socket, cmd: int, payload: bytes = b"",
                        param0: int = 0, param1: int = 0) -> tuple[int, int]:
    sock.sendall(pack_pkt(cmd, payload, param0, param1))
    rcmd, rp0, rp1, _ = recv_pkt(sock)
    if rcmd == TCMD_ERR:
        raise RuntimeError(f"device returned TCMD_ERR code={rp0} detail=0x{rp1:08x}")
    if rcmd != TCMD_ACK:
        raise RuntimeError(f"unexpected reply cmd=0x{rcmd:02x}")
    return rp0, rp1


def push_rfs_bytes(host: str, port: int, rfs_bytes: bytes, timeout: float = 10.0,
                   progress_cb=None) -> tuple[int, int]:
    if len(rfs_bytes) < 4096:
        raise ValueError("active.rfs smaller than 4096-byte header")
    if len(rfs_bytes) > N3_THEME_MAX_PKG_BYTES:
        raise ValueError(f"active.rfs exceeds 2.0 MiB hard cap ({len(rfs_bytes)} > {N3_THEME_MAX_PKG_BYTES})")
    crc = zlib.crc32(rfs_bytes) & 0xFFFFFFFF
    theme_id = struct.unpack_from("<I", rfs_bytes, 8)[0]

    with socket.create_connection((host, port), timeout=timeout) as s:
        s.settimeout(timeout)
        send_and_expect_ack(s, TCMD_HELLO)
        send_and_expect_ack(s, TCMD_BEGIN_PKG, param0=len(rfs_bytes), param1=crc)
        off = 0
        total = len(rfs_bytes)
        while off < total:
            chunk = rfs_bytes[off:off + CHUNK_SIZE]
            send_and_expect_ack(s, TCMD_DATA_CHUNK, payload=chunk, param0=off,
                                param1=zlib.crc32(chunk) & 0xFFFFFFFF)
            off += len(chunk)
            if progress_cb:
                progress_cb(off, total)
        return send_and_expect_ack(s, TCMD_COMMIT_PKG, param0=total, param1=theme_id)


def push_live_layout(host: str, port: int, theme_bin: bytes, timeout: float = 5.0) -> tuple[int, int]:
    if len(theme_bin) > 4096:
        raise ValueError("theme.bin exceeds 4096 bytes")
    crc = zlib.crc32(theme_bin) & 0xFFFFFFFF
    with socket.create_connection((host, port), timeout=timeout) as s:
        s.settimeout(timeout)
        return send_and_expect_ack(s, TCMD_LIVE_LAYOUT, payload=theme_bin,
                                   param0=len(theme_bin), param1=crc)


def reset_to_default(host: str, port: int, timeout: float = 5.0) -> tuple[int, int]:
    with socket.create_connection((host, port), timeout=timeout) as s:
        s.settimeout(timeout)
        return send_and_expect_ack(s, TCMD_RESET_DEF)


def self_test() -> None:
    """Verify full TCP 16870 N3TP framing, chunking, CRC32, live layout & reset via loopback."""
    received = bytearray()
    state = {"total": 0, "crc": 0, "committed": False, "live_len": 0, "reset": False}

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.bind(("127.0.0.1", 0))
    srv.listen(4)
    port = srv.getsockname()[1]

    def handle_loop():
        for _ in range(3):
            conn, _ = srv.accept()
            with conn:
                while True:
                    try:
                        cmd, p0, p1, payload = recv_pkt(conn)
                    except ConnectionError:
                        break
                    if cmd == TCMD_HELLO:
                        conn.sendall(pack_pkt(TCMD_ACK, param0=1, param1=0))
                    elif cmd == TCMD_BEGIN_PKG:
                        if p0 > N3_THEME_MAX_PKG_BYTES:
                            conn.sendall(pack_pkt(TCMD_ERR, param0=10))
                            continue
                        received.clear()
                        state["total"], state["crc"] = p0, p1
                        conn.sendall(pack_pkt(TCMD_ACK, param0=p0, param1=p1))
                    elif cmd == TCMD_DATA_CHUNK:
                        if (zlib.crc32(payload) & 0xFFFFFFFF) != p1:
                            conn.sendall(pack_pkt(TCMD_ERR, param0=11))
                            continue
                        received.extend(payload)
                        conn.sendall(pack_pkt(TCMD_ACK, param0=len(received)))
                    elif cmd == TCMD_COMMIT_PKG:
                        actual_crc = zlib.crc32(received) & 0xFFFFFFFF
                        if len(received) == state["total"] and actual_crc == state["crc"]:
                            state["committed"] = True
                            conn.sendall(pack_pkt(TCMD_ACK, param0=0, param1=p1))
                        else:
                            conn.sendall(pack_pkt(TCMD_ERR, param0=12))
                    elif cmd == TCMD_LIVE_LAYOUT:
                        state["live_len"] = len(payload)
                        conn.sendall(pack_pkt(TCMD_ACK, param0=len(payload)))
                    elif cmd == TCMD_RESET_DEF:
                        state["reset"] = True
                        conn.sendall(pack_pkt(TCMD_ACK))

    t = threading.Thread(target=handle_loop, daemon=True)
    t.start()
    try:
        fake_rfs = b"N3TH" + b"\x01\x00\x00\x00" + struct.pack("<I", 0xCAFEBABE) + bytes(10000)
        push_rfs_bytes("127.0.0.1", port, fake_rfs)
        assert state["committed"] and bytes(received) == fake_rfs
        push_live_layout("127.0.0.1", port, fake_rfs[:256])
        assert state["live_len"] == 256
        reset_to_default("127.0.0.1", port)
        assert state["reset"]
        print("SELF-TEST PASS: push_theme.py TCP 16870 N3TP protocol verified")
    finally:
        srv.close()
        t.join(timeout=2.0)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--host", default="192.168.43.1")
    ap.add_argument("--port", type=int, default=N3_THEME_TCP_PORT)
    ap.add_argument("--push", help="Path to active.rfs to hot-load and persist")
    ap.add_argument("--live-layout", help="Path to theme.bin for instant RAM preview")
    ap.add_argument("--reset", action="store_true", help="Disable custom theme & restore default")
    args = ap.parse_args()

    if args.self_test:
        self_test()
        return 0
    if args.reset:
        reset_to_default(args.host, args.port)
        print("OK: reset to built-in default theme")
        return 0
    if args.live_layout:
        push_live_layout(args.host, args.port, Path(args.live_layout).read_bytes())
        print("OK: live layout applied in RAM")
        return 0
    if args.push:
        data = Path(args.push).read_bytes()
        push_rfs_bytes(args.host, args.port, data,
                       progress_cb=lambda cur, tot: print(f"\rPushing: {cur}/{tot} B ({cur*100//tot}%)", end=""))
        print("\nOK: theme hot-loaded and persisted to /data/themes/active.rfs")
        return 0
    ap.print_help()
    return 1


if __name__ == "__main__":
    sys.exit(main())
