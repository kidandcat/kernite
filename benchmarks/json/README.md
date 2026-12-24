# Flat-Tape JSON Parser Benchmark (`benchmarks/json/`)

Pure-Kernite RFC 8259 flat-tape JSON parser (`kjson.kn`, reusable `(DynBuf U64)` tape, `U8x16` SIMD unescaped string scanner, 23-entry IEEE 754 `pow10` fast decimal path with `f64_parse` fallback, iterative container stack, zero C dependencies, zero GC/RC).

## Honest Positioning

Specialized C++ parsers such as **`simdjson`** remain **~2–2.5× faster** overall, and float-heavy datasets where most numbers exceed 15 decimal digits (such as `canada.json`) are currently **`strtod`-bound** (~216 MB/s) pending an Eisel-Lemire implementation.

## Reproduce

```sh
cd benchmarks/json
make check      # kernc check -Werror + fmt --check
make verify     # generates 128 KiB synthetic JSON and verifies exact PARITY against Python json.loads
make bench      # generates 10 MiB synthetic JSON, verifies parity, runs 5 warmup + 15 timed runs
```

All generated datasets and binaries live in `../../build/bench/json/` (gitignored).

## Measured Results (Apple M1 Pro, Apple Clang 21 `-O3 -march=native`)

Binary size: **`76,360 B` (`75 KB`)**, `0` strict C99 warnings, `0 leaks for 0 total leaked bytes`.

| Corpus | Size | Stage | Median (ms) | Best (ms) | Median (MB/s) | Best (MB/s) |
|---|---:|---|---:|---:|---:|---:|
| `synthetic_10mb.json` (`46,845` records) | `10.00 MiB` | parse | `16.464` | `15.913` | **607.4** | `628.4` |
| `synthetic_10mb.json` (`46,845` records) | `10.00 MiB` | walk | `17.536` | `17.073` | **570.3** | `585.7` |

Parity verified against Python `json.loads`: `93,691` objects, `93,691` arrays, `883,367` strings, `140,537` ints, `187,380` floats, `46,845` bools, `6,693` nulls, `sum=1098729232.0884`.
