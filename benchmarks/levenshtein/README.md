# Levenshtein Distance Benchmark (`bddicken/languages`)

Pure-Kernite implementation of the [`bddicken/languages`](https://github.com/bddicken/languages/tree/main/levenshtein) **Levenshtein Distance** benchmark, verified bit-for-bit against the official C reference (`c/legacy/code.c`).

## Algorithm & Compliance

Follows the exact `bddicken/languages` Levenshtein specification with zero shortcuts:

- **Algorithm**: Wagner–Fischer dynamic programming in $O(\min(m, n))$ space using two rows (`row_a`, `row_b`) of `U32`.
- **Shorter string as columns**: swaps inputs when $m > n$ so the shorter string always defines the row width.
- **No pre-allocated memory across calls**: `levenshtein_distance` allocates both `(DynBuf U32)` rows fresh on entry and frees both via linear `dbuf_free` before returning.
- **Row swapping without $O(m)$ copy**: alternates `(read row_a) (inout row_b)` and `(read row_b) (inout row_a)` across iterations, leveraging Kernite's MVS borrow exclusivity (which compiles to C99 `restrict` pointers).
- **Exact CLI & verification**: takes the 88 strings from [`input.txt`](input.txt) as CLI arguments (`argv[1..]`), computes all $88 \times 87 = 7{,}656$ ordered pairs ($i \neq j$), and prints:

```text
times: 7656
min_distance: 7
```

- **Memory safety & zero runtime**: 100% pure Kernite (`levenshtein.kn`, 162 lines) — zero `extern` shims, zero GC, zero RC, bounds-checked linear `DynBuf`s.

## Build & Verification

```sh
cd benchmarks/levenshtein
make check
make verify
```

Or directly:

```sh
./build/kern build --emit-c benchmarks/levenshtein/levenshtein.kn -o build/levenshtein.c
clang -std=c99 -O3 -Wall -Wextra -Wconversion -Wsign-conversion \
  -Wstrict-prototypes -Wold-style-definition -pedantic -Werror \
  build/levenshtein.c -o build/levenshtein
./build/levenshtein $(cat benchmarks/levenshtein/input.txt)
```

Verification summary:
- **Output parity**: bit-for-bit identical (`diff -u` empty) against official `bddicken/languages` `c/legacy/code.c` (`times: 7656`, `min_distance: 7`).
- **Strict C99**: `0` warnings under `-std=c99 -O3 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror` on both Apple Clang 21 and GCC 15.
- **Sanitizers & leaks**: clean under `-fsanitize=address,undefined` and macOS `leaks --atExit` (`0 leaks for 0 total leaked bytes`).
- **Binary size**: `55 KB` (vs `33 KB` C, `53 KB` Swift, `296 KB` Rust, `387 KB` Zig, `1.5 MB` Go).

## Benchmark Environment & Methodology

- **Machine**: Apple M1 Pro (`arm64`), macOS 26.6.2
- **Input**: Official `bddicken/languages/levenshtein/input.txt` (`88` unique ASCII strings, length `3..750`, average `246.4` bytes, `7,656` ordered pairs)
- **Reference code**: Unmodified implementations from `https://github.com/bddicken/languages` (`levenshtein/`), except a minimal Zig 0.16 `main` CLI shim calling the unmodified `zig/levenshtein.zig` and `#include <span>` for `clang++` libc++.
- **Flags**: Fair portable optimization flags (`-O3` without `-march=native` for Kernite, C, and C++; `cargo --release` with LTO/codegen-units=1 as in `Cargo.toml`; `zig build-exe -O ReleaseFast`; `swiftc -O`; `go build -ldflags "-s -w"`).
- **Timing**: Wall-clock `time.perf_counter()` after warmup (`2` warmups + `7` timed runs for compiled/JIT; `2` warmups + `5` runs for LuaJIT; `1` warmup + `3` runs for Ruby/Python), checking exact stdout equality on every run.

## Results (Apple M1 Pro, `arm64`)

| Language / Compiler | Flags / Runtime | Median (ms) | Mean (ms) | Min (ms) | Std Dev (ms) | Runs | vs Kernite |
|---|---|---:|---:|---:|---:|---:|---:|
| **Kernite 0.10 (Clang)** | `kernc` + Apple Clang 21 `-std=c99 -O3` | **439.77** | 440.00 | 438.76 | 1.09 | 7 | **1.00×** |
| **Kernite 0.10 (`kern build`)** | default `kern build` (`-std=c99 -O2`) | **440.00** | 440.06 | 439.23 | 0.57 | 7 | **1.00×** |
| C++ (G++ 15) | `g++-15 -std=c++23 -O3` | 582.13 | 582.32 | 581.83 | 0.56 | 7 | 1.32× |
| C (GCC 15) | `gcc-15 -O3` (official `code.c`) | 586.21 | 586.35 | 585.30 | 0.75 | 7 | 1.33× |
| Zig 0.16 | `zig build-exe -O ReleaseFast` | 703.51 | 703.98 | 701.79 | 1.54 | 7 | 1.60× |
| Rust 1.97 | `rustc 1.97.1 --release` (LTO, cgu=1) | 705.69 | 712.49 | 704.42 | 18.70 | 7 | 1.60× |
| C++ (Clang++ 21) | `clang++ -std=c++23 -O3` | 706.82 | 706.74 | 706.04 | 0.54 | 7 | 1.61× |
| Kernite 0.10 (GCC 15) | `kernc` + `gcc-15 -std=c99 -O3` | 717.97 | 717.64 | 715.07 | 1.22 | 7 | 1.63× |
| C (Clang 21) | `clang -O3` (official `code.c`) | 733.56 | 733.66 | 732.09 | 1.29 | 7 | 1.67× |
| Swift 6.4 | `swiftc -O -parse-as-library` | 751.73 | 751.66 | 750.76 | 0.74 | 7 | 1.71× |
| Java 17 | OpenJDK 17.0.16 (`jvm.code`) | 1,014.93 | 1,015.31 | 1,012.89 | 1.84 | 7 | 2.31× |
| Go 1.25 | `go build -ldflags "-s -w"` | 1,199.25 | 1,199.61 | 1,198.63 | 1.02 | 7 | 2.73× |
| LuaJIT 2.1 | `luajit lua/code.lua` | 1,256.37 | 1,256.84 | 1,254.81 | 2.61 | 5 | 2.86× |
| Deno 2.9 | `deno run js/code.js` (V8) | 1,781.49 | 1,781.69 | 1,781.05 | 0.70 | 7 | 4.05× |
| Node.js 26 | `node js/code.js` (V8) | 1,818.24 | 1,818.10 | 1,816.88 | 1.07 | 7 | 4.13× |
| Ruby 4.0 (YJIT) | `ruby --yjit ruby/code.rb` | 16,713.95 | 16,710.40 | 16,701.44 | 7.82 | 3 | 38.01× |
| Python 3.12 | `python3 py/code.py` (CPython 3.12.9) | 93,452.81 | 93,226.03 | 92,598.36 | 550.50 | 3 | 212.50× |

## Microarchitectural Control Analysis

Why is Kernite (`439.8 ms`) faster than the unmodified `bddicken/languages` C (Clang `733.6 ms`), Zig (`703.5 ms`), and Rust (`705.7 ms`) implementations on Apple M1 Pro?

In the inner DP recurrence $\text{curr}[j] = \min(\text{up} + 1,\ \text{diag} + \text{cost},\ \text{left} + 1)$, only `left + 1` depends on the previous column's result (`curr[j - 1]`):

- The official `bddicken/languages` C, Rust, and Zig files evaluate `min(min(up + 1, left + 1), diag + cost)`, placing **two** serial `cmp + csel` instructions on the loop-carried dependency chain of `left` (~4 cycles/iteration on M1 Pro).
- `levenshtein.kn` evaluates `min3(up + 1, diag + cost, left + 1)`, so `min(up + 1, diag + cost)` executes in parallel with `left`, leaving only a single `add + cmp + csel` on the critical path (~2 cycles/iteration on M1 Pro).

To separate compiler/language overhead from that operand order, we ran two direct controls on Apple Clang 21 (`-std=c99 -O3`):

| Control Variant (Apple Clang 21 `-std=c99 -O3`) | Median (ms) | Ratio |
|---|---:|---:|
| Hand-written unsafe C (pointer swap + `min(del, sub, ins)`) | **436.61** | 1.00× |
| **Kernite 0.10** (safe bounds-checked `DynBuf` + `min(del, sub, ins)`) | **439.77** | **1.01×** |
| **Kernite 0.10** (same `min(del, ins, sub)` order as official `bddicken` C/Rust/Zig) | **695.32** | 0.95× of C Clang |
| Official `bddicken/languages` C (`c/legacy/code.c`, row copy + `min(del, ins, sub)`) | 733.56 | 1.00× |

Even with full QTT linearity, MVS borrowing, and bounds-checked dynamic arrays, Kernite runs within **0.7% (`1.01×`)** of equivalent hand-written unsafe C.
