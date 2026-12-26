# Flat-Tape JSON Parser Benchmark (`benchmarks/json/`)

Pure-Kernite RFC 8259 flat-tape JSON parser (`kjson.kn`, reusable `(DynBuf U64)` tape, `U8x16` SIMD unescaped string scanner, SWAR 8/4-digit fractional fast path via `slice_load_u64_le`, exact `std/float.kn` Eisel-Lemire `F64Table` parser with stack-allocated 800-digit decimal fallback, zero `strtod`, iterative container stack, zero C dependencies, zero GC/RC).

## Honest Positioning

Specialized C++ parsers such as **`simdjson`** remain faster overall on structural scanning and DOM throughput, while replacing `strtod` with pure-Kernite Eisel-Lemire + SWAR 8/4-digit parsing removes the `strtod` bottleneck on float-heavy datasets (`canada.json`, where 97.7% of numbers exceed 15 decimal digits) with zero `strtod` calls and 100% bit-for-bit IEEE 754 parity.

## Reproduce

```sh
cd benchmarks/json
make check      # kernc check -Werror + fmt --check
make verify     # generates 128 KiB synthetic JSON and verifies exact PARITY against Python json.loads
make bench      # generates 10 MiB synthetic JSON, verifies parity, runs 5 warmup + 15 timed runs
```

All generated datasets and binaries live in `../../build/bench/json/` (gitignored).

## Measured Results (Apple M1 Pro, Apple Clang 21 `-O3 -march=native`)

Binary size: **`127,992 B` (`125 KiB`)** (was `76,360 B`; includes the embedded 651-entry 128-bit `POW5` table and exact decimal fallback), `0` strict C99 warnings, `0 leaks for 0 total leaked bytes`, `0` calls to `strtod` / `kn_f64_parse`.

| Corpus | Size | Stage | Median (ms) | Best (ms) | Median (MB/s) | Best (MB/s) |
|---|---:|---|---:|---:|---:|---:|
| `synthetic_10mb.json` (`46,845` records) | `10.00 MiB` | parse | `16.112` | `16.050` | **620.7** | `623.1` |
| `synthetic_10mb.json` (`46,845` records) | `10.00 MiB` | walk | `17.112` | `16.981` | **584.4** | `588.9` |

Parity verified against Python `json.loads`: `93,691` objects, `93,691` arrays, `883,367` strings, `140,537` ints, `187,380` floats, `46,845` bools, `6,693` nulls, `sum=1098729232.0884`.

### `canada.json` Before vs After (`2,251,051 B`, `111,080` floats, 10 warmup / 25 runs)

| Variant | Binary (B) | Parse med / best (ms) | Parse med / best (MB/s) | Walk med (ms) | Walk med (MB/s) | Speedup (parse med) |
|---|---:|---:|---:|---:|---:|---:|
| Before (`strtod` fallback) | `76,360` | `10.140` / `9.555` | `211.7` / `224.7` | `10.062` | `213.4` | `1.00×` |
| After: Eisel-Lemire (scalar digits) | `127,992` | `4.716` / `4.692` | `455.2` / `457.5` | `4.896` | `438.5` | **`2.15×`** |
| After: Eisel-Lemire + SWAR 8/4-digit | `127,992` | **`3.220`** / **`3.204`** | **`666.7`** / **`670.0`** | **`3.387`** | **`633.8`** | **`3.15×`** |

Other reference corpora (same run, 20w/50r for `twitter.json`, 10w/25r for `citm_catalog.json`):
- `twitter.json` (`631,514 B`): `0.494 → 0.467 ms` (`1,219.1 → 1,289.6 MB/s`, **`+5.8%`**).
- `citm_catalog.json` (`1,727,204 B`): `1.052 → 1.001 ms` (`1,565.8 → 1,645.5 MB/s`, **`+5.1%`**).
- Bit-exactness: `111,126/111,126` numeric tokens in `canada.json` match Python `float()` bit-for-bit (`0` mismatches, both stateless and `F64Table` APIs, normal and ASan+UBSan).
