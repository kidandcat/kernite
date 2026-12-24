# `kgrep` — Parallel Byte-Oriented Code Search in Kernite

`kgrep` is a parallel code search tool written in **Kernite** (`2,434` lines of QTT/MVS `.kn` + a `237`-line minimal POSIX syscall shim `kgrep_sys.c` for `opendir`/`readdir`/`open`/`read`/`write` that Kernite's minimal C99 runtime does not expose). It compiles via `kern` to strict ISO C99 with **zero GC, zero RC, zero external libraries, zero compiler warnings, zero data races (TSan), and zero memory leaks (`leaks --atExit`)**.

## Scope Note

`kgrep` implements **ASCII/UTF-8 byte-oriented code search** with `.gitignore`/`.ignore`/`.rgignore` support, ASCII case-folding (`-i`), and linear-time regex matching via `std/regex.kn` (Thompson NFA / Pike VM). Unlike `ripgrep`, it does **not** include full Unicode case-folding tables, UTF-16 BOM transcoding, or PCRE2 backtracking/lookaround.

## Key Architecture Highlights

1. **Zero-copy verified concurrency (`thread_scope` + `scope_spawn` + MPMC `chan_new`)**:
   - Compiled `Matcher`, `KgrepConfig`, and global `IgnoreSet` are shared read-only across all worker threads via `(thread_scope ((read cfg) (read matcher) (read global_ign)) ...)` with zero copies and zero atomic reference counts.
   - Multi-file directory walks stream files in **32 KB reusable chunks** (`dbuf_as_slice`), keeping peak RSS around `2.2–2.5 MB`.
   - Single regular files `>= 512 KiB` use native read-only **`fs_mmap_open_buf` + `mmap_as_slice`**, split across worker threads on newline boundaries inside `thread_scope`.
2. **4-tier pure-Kernite search engine with explicit `U8x16` SIMD (`Slice U8`)**:
   - **Tier 1 / 2**: Single exact or ASCII case-insensitive literal — 64-byte `4×U8x16` first+last pair filter using `ctz32(u8x16_movemask)`.
   - **Tier 3**: Multi-literal alternation (`a|b|c`) — 64-byte `4×U8x16` 2/3-way filter with Wu-Manber fallback for wider alternations.
   - **Tier 4**: General regex via `std/regex.kn` (guaranteed linear-time Thompson NFA / Pike VM) with optional literal prefilter.
   - Fast `U8x16` NUL-byte binary detection and newline counting (`u8x16_sum`).
3. **`.gitignore` / `.ignore` / `.rgignore` support**:
   - `kgrep_sys_readdir` records a bitmask of ignore files seen during `readdir` and uses `d_type` to skip unnecessary `lstat` calls.
   - Fast-path exact basename and `*.ext` matching, full `*`/`?`/`[...]`/`**`/`!` negation, ancestor git-root discovery, and O(1) DFS rule marks.

## Build & Verify

```sh
cd examples/kgrep
make check      # kernc check -Werror + fmt --check
make verify     # builds ../../build/kgrep and checks sorted line-by-line parity over selfhost/ + std/ (vs rg when installed)
```

Direct build:

```sh
./build/kern build --emit-c examples/kgrep/kgrep.kn -o build/kgrep.c
clang -std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion \
  -Wstrict-prototypes -Wold-style-definition -pedantic -Werror \
  build/kgrep.c examples/kgrep/kgrep_sys.c -o build/kgrep -lpthread
```

## Measured Results (Apple M1 Pro, Apple Clang 21 `-O3 -march=native`)

- **Baseline**: `ripgrep 15.2.0` (`/opt/homebrew/bin/rg`, `+pcre2`, NEON SIMD)
- **Methodology**: 3 warmup runs + **11 interleaved ABBA rounds** (median wall-clock ms), Peak RSS from `/usr/bin/time -l`, exact sorted line-by-line parity verified on every query.
- **Binary size**: `kgrep` = **`173,944 B` (`170 KB`)** dynamically linked against `libSystem.B.dylib` vs `rg 15.2.0` = `6.2 MB` (which bundles PCRE2 and Unicode tables statically).

### Multi-file search (`selfhost/` + `std/`, 47 files, ~67.6k lines)

| Workload | `kgrep` Median (RSS) | `rg 15.2.0` Median (RSS) | Speedup | Matched Lines (exact parity) |
|---|---:|---:|---:|---:|
| `-c "return"` | **4.31 ms** (`2.16 MB`) | `8.59 ms` (`6.45 MB`) | **1.99×** | `47` |
| `-c "KN_TRAP"` | **4.19 ms** (`2.22 MB`) | `7.93 ms` (`6.42 MB`) | **1.89×** | `3` |
| `-c -i "error\|warn\|fail"` | **4.52 ms** (`2.22 MB`) | `9.07 ms` (`6.47 MB`) | **2.01×** | `26` |
| `-n "return\|struct\|import"` | **5.04 ms** (`2.48 MB`) | `9.08 ms` (`6.88 MB`) | **1.80×** | `8,247` |

### Single 64 MiB file (repeated `bootstrap/kernc.c`)

| Workload | `kgrep` Median (RSS\*) | `rg 15.2.0` Median (RSS) | Speedup |
|---|---:|---:|---:|
| `-c "ZZZ_NEVER_MATCHES"` | **8.02 ms** (`65.59 MB`) | `13.58 ms` (`4.70 MB`) | **1.69×** |
| `-c "KN_TRAP"` | **8.21 ms** (`65.61 MB`) | `14.09 ms` (`4.72 MB`) | **1.72×** |
| `-c "return"` | **8.77 ms** (`65.56 MB`) | `17.91 ms` (`4.75 MB`) | **2.04×** |
| `-c "return\|struct\|import"` | **12.23 ms** (`65.59 MB`) | `25.70 ms` (`4.80 MB`) | **2.10×** |

*\*macOS counts read-only `mmap` pages in process RSS. On multi-file streaming walks (`< 512 KiB` per file), `kgrep` uses **`2.16–2.48 MB`** RSS (~2.8–3.0× lower than `rg`).*
