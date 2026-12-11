# `kgrep` — Parallel `ripgrep` Replacement in Kernite

`kgrep` is a drop-in parallel code search tool written in **Kernite** (`2,257` lines of QTT/MVS `.kn` + a `237`-line minimal POSIX syscall shim `kgrep_sys.c` for `opendir`/`readdir`/`open`/`read`/`write` that Kernite's minimal C99 runtime does not expose). It compiles via `kernc` to strict ISO C99 with **zero GC, zero RC, zero external libraries, zero compiler warnings, zero data races (TSan), and zero memory leaks (`leaks --atExit` / ASan+UBSan)**.

## Key Architecture Highlights

1. **Zero-copy verified concurrency (`thread_scope` + `scope_spawn` + MPMC `chan_new`)**:
   - Compiled `Matcher`, `KgrepConfig`, and global `IgnoreSet` are shared read-only across all worker threads via Kernite's `(thread_scope ((read cfg) (read matcher) (read global_ign)) ...)` with zero copies and zero atomic reference counts.
   - Spawns `N - 1` worker threads; the main thread fans out top-level directory subtrees into a bounded 64-slot MPMC channel (`WorkItem linear`) using non-blocking `chan_try_send` with inline fallback when full (avoiding producer stalls at low `-j`), then drains the channel alongside the workers.
2. **Ultra-low Peak RSS**:
   - Streams every file in **32 KB reusable chunks** (`WorkerScratch`) with partial-line carryover and automatic buffer shrinking after pathological single-line files (>64 KB minified SVG/JSON) — zero per-file or per-line heap allocations.
   - `--files` mode skips allocating file read/line buffers altogether.
   - Thread-local 8 KB–16 KB output buffers flushed atomically to `stdout`.
3. **4-tier pure-Kernite search engine (auto-vectorized to ARM64 NEON)**:
   - **Tier 1 / 2**: Single exact or case-insensitive literal — whole-buffer 64-byte branchless pair scan (`(b[i+k] ^ c0) | (b[i+k+d] ^ c1) == 0` with proven-in-bounds clamped limits so LLVM eliminates `KN_TRAP()` and emits 16-byte ARM64 NEON `cmeq.16b` / `umaxv.16b`), with lazy newline counting only on matching lines.
   - **Tier 3**: Multi-literal alternation (`a|b|c`, case-sensitive or `-i`) — specialized 64-byte ARM64 NEON pair filter for 2–3 branches, falling back to Wu-Manber/Horspool with a `U64` bucket bitmask for 4–64 branches.
   - **Tier 4**: General basic/extended regex via `std/regex.kn` (linear-time Thompson NFA / Pike VM, zero backtracking) accelerated with automatic required-literal prefilter extraction.
   - Fast 64-byte NEON NUL-byte binary detection (`kg_has_nul`).
4. **Full `.gitignore` / `.ignore` / `.rgignore` / `.git/info/exclude` / `~/.config/git/ignore` support**:
   - `kgrep_sys_readdir` records a bitmask of ignore files seen during `readdir`, eliminating ~98% of wasted `open()` syscalls in subdirectories without ignore files, and uses `d_type` to skip `lstat`.
   - Fast-path classification for exact basenames and `*.ext` rules, full `*`/`?`/`[...]`/`**`/`!` negation support, ancestor git-root discovery, and O(1) DFS rule marks.

## Build & Verification

```sh
cd examples/kgrep && make
# or directly:
./build/kernc build examples/kgrep/kgrep.kn -o build/kgrep.c
clang -std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion \
  -Wstrict-prototypes -Wold-style-definition -pedantic -Werror \
  build/kgrep.c examples/kgrep/kgrep_sys.c -o build/kgrep -lpthread
```

- **Compiler warnings**: `0` under `-std=c99 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror`.
- **Correctness parity**: `100%` exact sorted line-by-line equality (`diff -u` empty) against `rg 15.2.0` across every tested flag (`--files`, `-n`, `-i`, `-F`, `-l`, `-c`, `-H`, `-j`, alternations, regex, single files, cwd/`.`/subdirs) on up to **5,539 files / 65,455 matching lines**.
- **Sanitizers & leaks**:
  - `ASan + UBSan`: clean across all modes (`-j 1`, `-j 2`, `-j 8`, `--files`, literal, multi-literal, `-i`, `-F`, `-l`, `-c`, regex).
  - `TSan` (`-fsanitize=thread`): `0` data races across 8 threads.
  - macOS `leaks --atExit`: `0 leaks for 0 total leaked bytes`.

---

## Benchmark Environment

- **Hardware**: Apple M1 Pro (8 CPU cores, 16 GB RAM, macOS)
- **Baseline**: `ripgrep 15.2.0` (`+pcre2`, `simd(compile):+NEON`, `simd(runtime):+NEON`); `fd` is not installed on this machine
- **Methodology**:
  - Warm disk cache: 4 warmup runs + **20 timed runs** per workload (`time.perf_counter()`, mean wall-clock ms)
  - Memory: median of **7 runs** of `/usr/bin/time -l` (`maximum resident set size` = Peak RSS; `peak memory footprint` = macOS Footprint)
  - Output parity verified line-for-line (`sorted(rg) == sorted(kgrep)`) on every single row

## Binary Size

| Binary | Size | Ratio |
|---|---|---|
| `rg 15.2.0` (`/opt/homebrew/bin/rg`) | **6.21 MB** (`6,512,544 B`) | `1.0×` |
| `kgrep` (`-O3 -march=native` / `-O3`) | **150.4 KB** (`154,024 B`) | **`42.3×` smaller** |

## Corpus A — 4 Real Repositories (`~/qtt-lang`, `~/displai`, `~/animux`, `~/fecha`)

- **3,102 non-ignored files**, **171 MB** of non-ignored content sitting inside **22+ GB** on disk (with 25+ nested `.gitignore` files pruning `node_modules`, `build`, `Pods`, `.venv`, `target`, etc.).

| Workload | `rg` mean | `kgrep` mean | Speedup | `rg` Peak RSS | `kgrep` Peak RSS | RSS Reduction | `rg` Footprint | `kgrep` Footprint | Matched Lines (exact parity) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `--files` | 18.18 ms | **14.02 ms** | **1.30×** | 7.67 MB | **2.94 MB** | **2.61× lower** | 5.41 MB | 2.47 MB | 3,102 |
| `-n "fn"` | 44.86 ms | **41.00 ms** | **1.09×** | 10.12 MB | **4.38 MB** | **2.31× lower** | 7.55 MB | 3.91 MB | 5,184 |
| `-n "return\|struct\|import"` | 49.14 ms | **42.23 ms** | **1.16×** | 10.14 MB | **4.41 MB** | **2.30× lower** | 7.56 MB | 3.94 MB | 41,056 |
| `-n -i "todo\|fixme\|hack"` | 45.84 ms | **41.61 ms** | **1.10×** | 9.55 MB | **3.88 MB** | **2.46× lower** | 6.97 MB | 3.41 MB | 428 |
| `-c "fn"` | 45.47 ms | **40.80 ms** | **1.11×** | 9.41 MB | **3.80 MB** | **2.48× lower** | 6.91 MB | 3.33 MB | 320 |
| `-l "fn"` | 45.20 ms | **40.86 ms** | **1.11×** | 9.23 MB | **3.72 MB** | **2.48× lower** | 6.73 MB | 3.25 MB | 320 |
| `-F -n "(fn "` | 45.25 ms | **41.05 ms** | **1.10×** | 9.48 MB | **4.03 MB** | **2.35× lower** | 6.91 MB | 3.56 MB | 2,781 |
| `-n 'fn\s+[a-z]+'` (regex) | **45.32 ms** | 46.36 ms | 0.98× | 9.52 MB | **4.64 MB** | **2.05× lower** | 6.94 MB | 4.17 MB | 3,899 |

## Corpus B — 7 Real Repositories (`Corpus A` + `~/animux-wt`, `~/animux-refocus-app`, `~/alchemist`)

- **5,539 non-ignored files**, **302 MB** of non-ignored content.

| Workload | `rg` mean | `kgrep` mean | Speedup | `rg` Peak RSS | `kgrep` Peak RSS | RSS Reduction | `rg` Footprint | `kgrep` Footprint | Matched Lines (exact parity) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `--files` | 26.55 ms | **21.97 ms** | **1.21×** | 9.28 MB | **3.19 MB** | **2.91× lower** | 7.02 MB | 2.72 MB | 5,539 |
| `-n "fn"` | 75.28 ms | **70.91 ms** | **1.06×** | 11.47 MB | **4.67 MB** | **2.45× lower** | 8.89 MB | 4.20 MB | 5,312 |
| `-n "return\|struct\|import"` | 82.54 ms | **72.53 ms** | **1.14×** | 11.50 MB | **4.67 MB** | **2.46× lower** | 8.92 MB | 4.22 MB | 65,455 |
| `-n -i "todo\|fixme\|hack"` | 75.33 ms | **71.97 ms** | **1.05×** | 10.80 MB | **4.17 MB** | **2.59× lower** | 8.22 MB | 3.70 MB | 650 |
| `-c "fn"` | 74.88 ms | **71.24 ms** | **1.05×** | 10.62 MB | **3.97 MB** | **2.68× lower** | 8.13 MB | 3.50 MB | 374 |
| `-l "fn"` | 75.15 ms | **71.39 ms** | **1.05×** | 10.03 MB | **3.94 MB** | **2.55× lower** | 7.53 MB | 3.47 MB | 374 |
| `-F -n "(fn "` | 74.87 ms | **71.54 ms** | **1.05×** | 10.64 MB | **4.22 MB** | **2.52× lower** | 8.06 MB | 3.75 MB | 2,781 |
| `-n 'fn\s+[a-z]+'` (regex) | 74.94 ms | **74.00 ms** | **1.01×** | 10.75 MB | **4.89 MB** | **2.20× lower** | 8.17 MB | 4.42 MB | 3,935 |

## Multi-Core Scaling (`-j 1, 2, 4, 8` on Corpus B, `-n "return|struct|import"`)

| Threads | `rg` mean | `kgrep` mean | Speedup vs `rg` | `rg` Peak RSS | `kgrep` Peak RSS | RSS Reduction |
|---|---:|---:|---:|---:|---:|---:|
| `-j 1` | 213.82 ms | **198.37 ms** | **1.08×** | 6.86 MB | **2.22 MB** | **3.09× lower** |
| `-j 2` | 126.41 ms | **115.35 ms** | **1.10×** | 8.34 MB | **3.42 MB** | **2.44× lower** |
| `-j 4` | 89.29 ms | **78.11 ms** | **1.14×** | 9.59 MB | **3.91 MB** | **2.46× lower** |
| `-j 8` | 82.24 ms | **72.43 ms** | **1.14×** | 11.62 MB | **4.73 MB** | **2.46× lower** |

## Portable `-O3` vs `-O3 -march=native` (Corpus B)

| Workload | `clang -O3` | `clang -O3 -march=native` |
|---|---:|---:|
| `--files` | 21.95 ms | 21.92 ms |
| `-n "fn"` | 71.05 ms | 71.41 ms |
| `-n "return\|struct\|import"` | 72.61 ms | 72.84 ms |
