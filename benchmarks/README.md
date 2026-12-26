# Kernite Benchmarks

All benchmarks in this directory are self-contained, use relative `../../std/...` imports, generate their own inputs under `../../build/bench/` (gitignored), compile cleanly under strict ISO C99 (`-Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror`), and verify output parity and `0 leaks`.

## Quick Verification

From the repository root (after building `./build/kern` with `cc -std=c99 -O2 bootstrap/kernc.c -o build/kern` or `./bootstrap.sh`):

```sh
make -C benchmarks check verify
```

## Suite Overview (Apple M1 Pro, `arm64`, Apple Clang 21)

| Benchmark | Pure Kernite Binary | Measured Result | Scope / Honest Comparison |
|---|---:|---|---|
| [`levenshtein/`](levenshtein/) | `56.5 KB` | `439.8 ms` (`1.01×` hand-written unsafe C with same `min3` order) | Exact `bddicken/languages` DP benchmark with microarchitectural control analysis |
| [`100m-rows/`](100m-rows/) | `98.4 KB` | `419.8 ms` (`3.13 GB/s`) vs `352.9 ms` (`3.73 GB/s`) C11+NEON (**`1.19×`**) | 4-cursor + shift-masked `U64` algorithmic parity; **100M rows (`1.28 GiB`)** due to deliberate `< 4 GiB` `U32` `Mmap`/`Slice` limit |
| [`deflate/`](deflate/) | `110.6 KB` | Inflate `649–1,013 MB/s`; L6 `67–104 MB/s`; L12 DP `2.4–6.8 MB/s` | Byte-exact vs Python `zlib(-15)`; `libdeflate` inflates ~1.6–2× faster and compresses ~2.6–5.5% tighter at L6 |
| [`json/`](json/) | `128.0 KB` | `620.7 MB/s` parse / `584.4 MB/s` walk on synthetic `10 MiB` JSON; `666.7 MB/s` parse on `canada.json` (**`3.15×`** vs `strtod`) | Exact parity vs Python `json.loads` & bit-exact `F64` via `std/float.kn` Eisel-Lemire + SWAR 8/4-digit (zero `strtod`); `simdjson` remains faster overall |
| [`vt/`](vt/) | `76.8 KB` | `347.7–1,356.2 MB/s` across 5 deterministic VT payloads | Core VT500 state machine + 80×24 ring/scrollback (not a full GUI terminal like `libghostty-vt`) |
| [`../examples/kgrep/`](../examples/kgrep/) | `173.9 KB` | `4.19–5.04 ms` multi (`1.80×–2.01×` `rg`, `2.2–2.5 MB` RSS); `8.02–12.23 ms` 64 MiB (`1.69×–2.10×` `rg`) | Byte/ASCII-oriented search + `.gitignore` + Pike VM + 237-line POSIX dir/fd shim (no full Unicode tables or PCRE2) |

*Binary size note:* macOS `arm64` Mach-O executables link dynamically against `libSystem.B.dylib` (zero language runtime) with 16 KB segment alignment (~33 KB minimum for an empty `main`). For freestanding bare-metal footprints, see [`docs/embedded.md`](../docs/embedded.md) (`1,228 B` `.text` on ARM Cortex-M0+ / RP2040).
