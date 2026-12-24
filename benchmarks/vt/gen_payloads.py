#!/usr/bin/env python3
"""Deterministic vtebench-style VT payload generator for 80x24 terminal benchmarking."""
import os
import random
import sys

OUT_DIR = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "bench", "vt", "data")
os.makedirs(OUT_DIR, exist_ok=True)


def write_payload(name, data_bytes):
    path = os.path.join(OUT_DIR, name)
    with open(path, "wb") as f:
        f.write(data_bytes)
    print(f"  {name}: {len(data_bytes):,} bytes ({len(data_bytes)/1048576:.2f} MiB)")


def gen_ascii_plain(target=16 * 1024 * 1024):
    # 72-char printable ASCII lines + CRLF, realistic build log style
    lines = [
        b"2026-12-23T07:30:01Z INFO  [worker-0] compiled module kernel/sched.c ok\r\n",
        b"2026-12-23T07:30:02Z DEBUG [worker-1] optimizing loop pass=licm len=128\r\n",
        b"2026-12-23T07:30:03Z WARN  [worker-2] cache miss ratio=0.0412 hits=98412\r\n",
        b"2026-12-23T07:30:04Z INFO  [worker-3] flushed ring buffer pages=64 ok! \r\n",
        b"abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_-./:=+()!\r\n",
        b"    static inline uint32_t hash_mix(uint32_t x) { return x * 2654435u; }\r\n",
        b"    struct Cell { uint32_t cp; uint16_t style; uint8_t width; uint8_t; }\r\n",
        b"------------------------------------------------------------------------\r\n",
    ]
    out = bytearray()
    i = 0
    while len(out) < target:
        out.extend(lines[i & 7])
        i += 1
    out.extend(b"\r\n[END ASCII PLAIN]\r\n")
    return bytes(out)


def gen_utf8_dense(target=8 * 1024 * 1024):
    lines = [
        "Español: ¡Pingüino cigüeña! ÁÉÍÓÚ áéíóú ñÑ ¿Qué tal? €12,50\r\n".encode("utf-8"),
        "┌──────────────────────────┬──────────────────────────┬────────────────┐\r\n".encode("utf-8"),
        "│ Módulo VT                │ Estado: correcto ✓       │ Rendimiento: 1 │\r\n".encode("utf-8"),
        "├──────────────────────────┼──────────────────────────┼────────────────┤\r\n".encode("utf-8"),
        "│ 日本語テスト文字列       │ 中文字符宽度双倍测试     │ 한국어 테스트  │\r\n".encode("utf-8"),
        "└──────────────────────────┴──────────────────────────┴────────────────┘\r\n".encode("utf-8"),
        "Café naïve résumé über straße — «Kernite» • 100% ≠ 0°C ≈ 2πr\r\n".encode("utf-8"),
        "════════════════════════════════════════════════════════════════════════\r\n".encode("utf-8"),
    ]
    out = bytearray()
    i = 0
    while len(out) < target:
        out.extend(lines[i & 7])
        i += 1
    out.extend("[FIN UTF-8 ✓ 中文]\r\n".encode("utf-8"))
    return bytes(out)


def gen_sgr_heavy(target=8 * 1024 * 1024):
    # Dense ANSI SGR sequences (reset, bold+16-color, 256-color, 24-bit RGB fg/bg)
    chunks = [
        b"\x1b[1;32mdrwxr-xr-x\x1b[0m \x1b[38;5;208mjairo\x1b[0m \x1b[38;2;120;180;255mstaff\x1b[0m \x1b[48;2;20;30;40;38;2;255;220;100m 4096\x1b[0m \x1b[1;34msrc/\x1b[0m\r\n",
        b"\x1b[31mERR\x1b[0m \x1b[2m07:30\x1b[0m \x1b[3;36mparse\x1b[0m \x1b[4;33mtoken\x1b[0m \x1b[38;5;196m0xFF\x1b[0m \x1b[48;5;236;38;5;46m OK \x1b[0m \x1b[9mold\x1b[0m \x1b[7minv\x1b[0m\r\n",
        b"\x1b[38;2;255;128;64ma\x1b[38;2;64;255;128mb\x1b[38;2;128;64;255mc\x1b[0m \x1b[32;1mfn\x1b[0m \x1b[33mmain\x1b[0m(\x1b[35mparams\x1b[0m) \x1b[36m->\x1b[0m \x1b[34mUnit\x1b[0m \x1b[90m// ok\x1b[0m\r\n",
        b"\x1b[1;37;44m[PASS]\x1b[0m \x1b[32mvt_sgr\x1b[0m \x1b[38;5;244m1.23ms\x1b[0m \x1b[38;2;80;200;120m100%\x1b[0m \x1b[48;2;10;20;30;37m  cell  \x1b[0m\r\n",
    ]
    out = bytearray()
    i = 0
    while len(out) < target:
        out.extend(chunks[i & 3])
        i += 1
    out.extend(b"\x1b[0m\x1b[1;32m[SGR DONE]\x1b[0m\r\n")
    return bytes(out)


def gen_csi_cursor_scroll(target=8 * 1024 * 1024):
    rng = random.Random(42)
    out = bytearray()
    step = 0
    while len(out) < target:
        op = step % 10
        if op == 0:
            out.extend(b"\x1b[2;23r\x1b[2;1H")
            for k in range(4):
                r = 2 + ((step + k) % 22)
                c = 1 + ((step * 7 + k * 13) % 60)
                out.extend(f"\x1b[{r};{c}Hrow={r:02d}c={c:02d}".encode("ascii"))
        elif op == 1:
            out.extend(b"\x1b[10;1H\x1b[Khello\x1b[5Cworld\x1b[3D!\x1b[2Bdown\x1b[1Aup")
        elif op == 2:
            out.extend(b"\x1b[24;1Hscroll line one\r\nscroll line two\r\nscroll line three\r\n")
        elif op == 3:
            out.extend(b"\x1b[5;1H\x1b[2L\x1b[3;1Hinserted-A\x1b[4;1Hinserted-B\x1b[10;1H\x1b[2M")
        elif op == 4:
            out.extend(b"\x1b[2S\x1b[1T\x1b[1;1H\x1b[2KHeader Bar v1.0")
        elif op == 5:
            out.extend(b"\x1b7\x1b[12;30HSAVED\x1b8RESTORED")
        elif op == 6:
            out.extend(b"\x1b[r\x1b[1;1H\x1b[2J\x1b[1;1Hcleared screen")
        elif op == 7:
            r = 1 + rng.randrange(24)
            out.extend(f"\x1b[{r}d\x1b[15Gcol15\x1b[4X\x1b[2@IN\x1b[1P".encode("ascii"))
        elif op == 8:
            out.extend(b"\x1b[3;20r\x1b[20;1H")
            out.extend(b"margin-scroll\r\n" * 6)
            out.extend(b"\x1b[r")
        else:
            out.extend(b"\x1b[1;1Hframe-end\x1b[24;1Hstatus: ok\x1b[K")
        step += 1
    out.extend(b"\x1b[r\x1b[24;1H[CSI DONE]\x1b[K")
    return bytes(out)


def gen_mixed_real(target=12 * 1024 * 1024):
    chunks = [
        b"\x1b]0;build: kernite v0.12.1\x07\x1b[1;34m==>\x1b[0m \x1b[1mCompiling 13 modules (ARM64)\x1b[0m\r\n",
        b"    [01/13] selfhost/util.kn       ok (12.4 ms)  line_count=1420\r\n",
        b"    [02/13] selfhost/sexp.kn       ok (15.1 ms)  line_count=1680\r\n",
        "    [03/13] \x1b[32m✓\x1b[0m selfhost/core.kn  \x1b[38;5;208m(checked)\x1b[0m — café\r\n".encode("utf-8"),
        b"    [04/13] selfhost/elab.kn       ok (42.8 ms)  proofs=verified\r\n",
        b"\x1b[38;2;100;220;160mINFO\x1b[0m  allocated ring page 0x1000..0x5000 (20 KiB)\r\n",
        "┌──────────────────────────────────────────┐\r\n".encode("utf-8"),
        "│ \x1b[1mSummary\x1b[0m: 13 ok, 0 errors, 0 warnings │\r\n".encode("utf-8"),
        "└──────────────────────────────────────────┘\r\n".encode("utf-8"),
        b"\x1b[1A\x1b[2K\x1b[32mDONE\x1b[0m elapsed=184ms binary=895736B\r\n",
    ]
    out = bytearray()
    i = 0
    while len(out) < target:
        out.extend(chunks[i % len(chunks)])
        i += 1
    out.extend(b"\x1b[0m\r\n[MIXED DONE]\r\n")
    return bytes(out)


if __name__ == "__main__":
    print("Generating VT payloads in", OUT_DIR)
    write_payload("ascii_plain.vt", gen_ascii_plain())
    write_payload("utf8_dense.vt", gen_utf8_dense())
    write_payload("sgr_heavy.vt", gen_sgr_heavy())
    write_payload("csi_cursor_scroll.vt", gen_csi_cursor_scroll())
    write_payload("mixed_real.vt", gen_mixed_real())
