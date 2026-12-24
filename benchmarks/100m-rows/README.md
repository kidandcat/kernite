# 100M-Row Station Aggregation (`benchmarks/100m-rows/`)

Pure-Kernite **8-core 100M-row station aggregation** (`k100m_rows.kn`, 0 C shims) paired with an **algorithmically matched C11 + portable SIMD reference** (`c_100m_rows.c`), using the exact 413 weather stations from the One Billion Row Challenge (`gen_rows.c`).

## Why 100M Rows (1.28 GiB), Not 1B Rows (13.8 GB)?

Kernite's `Mmap` and `Slice` types deliberately use `U32` byte offsets and lengths (`< 4 GiB` maximum per file/mapping), keeping headers and spans compact for embedded systems and small services. Because the full 1B-row dataset is ~13.8 GB, `k100m_rows` is explicitly scoped and named for **100M rows (`1.28 GiB` / `1,315.6 MiB`)** rather than projecting a 1B-row time.

## Algorithmic Parity Control

To ensure an apples-to-apples comparison rather than measuring a C-vs-Kernite algorithm difference, `c_100m_rows.c` mirrors `k100m_rows.kn` directly:

- `4 MiB` segments distributed via dynamic work-stealing (`chan_new U32` in Kernite; `_Atomic uint64_t` in C11).
- Portable 16-byte `;` scan (`U8x16` in Kernite; ARM64 NEON / x86_64 SSE2 / scalar fallback in C11).
- Shift-masked unaligned `U64` key loads (`slice_load_u64_le` + shift mask in Kernite; `memcpy` + shift mask in C11, with safe byte-by-byte fallback near EOF).
- Cache-line-aligned 64-byte AoS hash table (`16,384` slots, `(align 64)` + `(static_assert_size Entry 64)` in Kernite; `__attribute__((aligned(64)))` in C11).
- **4 interleaved cursors (`p0, p1, p2, p3`)** per segment aligned at newline boundaries for ILP across cache/memory latency.

## Reproduce

```sh
cd benchmarks/100m-rows
make check      # kernc check -Werror + fmt --check
make verify     # generates 1M rows, asserts empty diff -u between k100m_rows and c_100m_rows
make bench      # generates 10M and 100M rows, verifies parity, runs 3 warmup + 7 timed runs, deletes temp files
```

All generated files stay inside `../../build/bench/100m-rows/` (gitignored), and `verify`/`bench` delete the generated `.txt` datasets on exit.

## Measured Results (Apple M1 Pro, 8 cores, Apple Clang 21)

Flags: `k100m_rows` compiled with `-std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror -lpthread` (`98,408 B`, `0` warnings, `0` leaks); `c_100m_rows` compiled with `-std=c11 -O3 -march=native -flto -Wall -Wextra -Werror -pthread` (`34,728 B`).

### Interleaved ABBA comparison (100M rows, `1,315.6 MiB`, 2 warmup + 7 rounds)

| Implementation | Binary Size | Median (ms) | Best (ms) | Throughput | Ratio vs C11+NEON | Parity |
|---|---:|---:|---:|---:|---:|---|
| **`c_100m_rows`** (C11 + NEON, `-flto`) | `34.7 KB` | **352.90 ms** | 314.86 ms | **3,728.1 MB/s** | `1.00×` | — |
| **`k100m_rows`** (pure Kernite, 0 C shims) | `98.4 KB` | 419.78 ms | 380.29 ms | 3,134.1 MB/s | **1.19×** (~84%) | exact `diff -u` |

### Sequential `make bench` run (10M & 100M rows, 3 warmup + 7 runs)

| Dataset | `k100m_rows` Median (Best) | `c_100m_rows` Median (Best) |
|---|---:|---:|
| **10M rows** (`131.6 MiB`) | `46.12 ms` (`40.85 ms`, `2,852.7 MB/s`) | `38.16 ms` (`36.44 ms`, `3,447.3 MB/s`) |
| **100M rows** (`1,315.6 MiB`) | `458.94 ms` (`402.19 ms`, `2,866.7 MB/s`) | `310.82 ms` (`286.03 ms`, `4,232.7 MB/s`) |

The remaining ~19% gap reflects raw-pointer arithmetic + `-flto` in C11 versus Kernite's safe `Slice`/hash-table indexing (where static BCE conservatively retains the `q + 16 <= total` overflow guard inside `find_semi_simd`) and bounded `chan_new U32` work-stealing.
