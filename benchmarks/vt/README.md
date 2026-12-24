# VT500 Terminal State Machine Benchmark (`benchmarks/vt/`)

Pure-Kernite VT500/xterm parser and 80×24 ring-buffer scrollback engine (`kvt.kn`, `16,384`-row ring, SGR styles, UTF-8 decoding, `U8x16` ASCII/OSC fast paths, zero C dependencies, zero GC/RC).

## Scope Note

This benchmark measures **core VT500 state-machine parsing + 80×24 cell ring-buffer updates** (SGR, cursor motion, scrolling, UTF-8, OSC/CSI). It does **not** claim full feature parity with production GUI terminal emulators such as `libghostty-vt` (which additionally handle Unicode UAX#29 grapheme clustering, Kitty graphics/keyboard protocols, line reflow, and full OSC/DCS semantics).

## Reproduce

```sh
cd benchmarks/vt
make check      # kernc check -Werror + fmt --check
make verify     # generates deterministic payloads, verifies deterministic --dump + smoke run
make bench      # 3 warmup + 11 timed runs on all 5 payloads
```

All generated payloads and binaries live in `../../build/bench/vt/` (gitignored).

## Measured Results (Apple M1 Pro, Apple Clang 21 `-O3 -march=native`)

Binary size: **`76,800 B` (`75 KB`)**, `0` strict C99 warnings, `0 leaks for 0 total leaked bytes`.

| Payload | Size | Median (ms) | Best (ms) | Median (MB/s) | Best (MB/s) |
|---|---:|---:|---:|---:|---:|
| `ascii_plain.vt` | `16.00 MiB` | `11.798` | `11.511` | **1,356.2** | `1,390.0` |
| `utf8_dense.vt` | `8.00 MiB` | `23.006` | `22.623` | **347.7** | `353.6` |
| `sgr_heavy.vt` | `8.00 MiB` | `14.263` | `13.919` | **560.9** | `574.8` |
| `csi_cursor_scroll.vt` | `8.00 MiB` | `19.442` | `19.190` | **411.5** | `416.9` |
| `mixed_real.vt` | `12.00 MiB` | `21.389` | `21.124` | **561.0** | `568.1` |
