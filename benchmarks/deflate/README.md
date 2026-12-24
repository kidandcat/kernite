# RFC 1951 DEFLATE Benchmark (`benchmarks/deflate/`)

Pure-Kernite RFC 1951 raw DEFLATE compressor (L6 hash-chain lazy matcher + L12 backwards-DP near-optimal parser) and decompressor (64-bit LSB bit-buffer, 2-level packed Huffman tables, `U8x16` SIMD LZ77 copy/RLE, zero C dependencies, zero GC/RC).

## Honest Positioning

Specialized C libraries such as **`libdeflate`** inflate **~1.6–2× faster** and produce **~2.6–5.5% tighter L6 ratios**. `kdeflate` is a self-contained **108 KB** pure-Kernite implementation with zero third-party C dependencies.

## Reproduce

Corpora are generated straight from this repository (`bootstrap/kernc.c`, concatenated `std/*.kn`, and a deterministic 2 MiB structured binary):

```sh
cd benchmarks/deflate
make check      # kernc check -Werror + fmt --check
make verify     # L6 and L12 round-trip + Python zlib.decompress(..., -15) byte-exact cross-check
make bench      # decomp (3w/15r), L6 (2w/7r), and L12 DP (1w/3r) on all 3 corpora
```

All generated files and binaries live in `../../build/bench/deflate/` (gitignored).

## Measured Results (Apple M1 Pro, Apple Clang 21 `-O3 -march=native`)

Binary size: **`110,584 B` (`108 KB`)**, `0` strict C99 warnings, `0 leaks for 0 total leaked bytes`.

| Corpus | Orig (B) | L6 Size (Ratio) | Inflate Median | L6 Median | L12 Size (Ratio) | L12 Median |
|---|---:|---:|---:|---:|---:|---:|
| `kernc_c.txt` (`bootstrap/kernc.c`) | `2,646,365` | `406,924` (`15.38%`) | **1,013.2 MB/s** (`2.491 ms`) | `104.0 MB/s` (`24.278 ms`) | `369,591` (`13.97%`) | `2.4 MB/s` (`1,056.3 ms`) |
| `std_concat.txt` (`std/*.kn`) | `1,333,572` | `243,952` (`18.29%`) | **911.7 MB/s** (`1.395 ms`) | `91.2 MB/s` (`13.948 ms`) | `223,485` (`16.76%`) | `2.8 MB/s` (`458.6 ms`) |
| `structured_bin.bin` (deterministic) | `2,097,152` | `642,863` (`30.65%`) | **649.4 MB/s** (`3.080 ms`) | `67.2 MB/s` (`29.748 ms`) | `614,870` (`29.32%`) | `6.8 MB/s` (`292.4 ms`) |
