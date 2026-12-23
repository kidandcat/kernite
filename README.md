# Kernite

[![CI](https://github.com/kidandcat/kernite/actions/workflows/ci.yml/badge.svg)](https://github.com/kidandcat/kernite/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Kernite (`v0.12.1`)** is a self-hosted, statically verified systems programming language combining **Quantitative Type Theory (QTT)** and **Mutable Value Semantics (MVS)**. Its unified self-hosted toolchain (`kern`, backward-compatible with `kernc`) compiles `.kn` source files to strict ISO C99 with zero garbage collector, zero reference counting, zero runtime overhead, and zero external dependencies.

> **Case study & benchmarks:** [Rewriting a Production Rust Server in My Own Language](https://jairo.cloud/blog/kernite-vs-rust-desktop-empires.html) — head-to-head benchmarks of a real production game backend and deterministic simulator rewritten from Rust (Axum + Tokio + SQLx + SQLite) to pure Kernite.

## Overview

* **Self-hosted C99 seed (`bootstrap/kernc.c`)**: builds `stage0` directly with any ISO C99 compiler (`cc`, `gcc`, `clang`, or `zig cc`) with zero external toolchain dependencies;
* **Self-hosted compiler & unified toolchain (`selfhost/`, 14 modules, 34,067 lines)**: written entirely in Kernite, including an S-expression parser, NbE dependent type kernel, QTT + MVS borrow/linearity/concurrency checker, monomorphizer, canonical formatter, LSP server, ARM64 `PSTATE.DIT` instruction verifier, Go-style module/dependency manager (`kern mod` / `kern get` / `kern.mod` / `kern.sum`), explicit code generator (`kern generate`), unified CLI (`kern`), and C99 backend;
* **Built-in standard library (`std/`, 32 modules, 33,539 lines)**: pure Kernite with no `extern` calls to third-party C libraries ([`std/README.md`](std/README.md));
* **Type- & hardware-hardened constant-time cryptography (`(Secret T)`, `with_hardware_dit`, `asm_ct`, `E0901`)**: compile-time taint tracking rejects branching (`if`/`while`/`match`/`for`), memory indexing (`at`/`dbuf_get`/`arr_get`), division/modulo, secret shift counts, and implicit public leaks on `(Secret U8|U16|U32|U64)` and `(DynBuf (Secret U8))`, complemented by `(with_hardware_dit body...)` (ARMv8.4-A `PSTATE.DIT` `mrs`/`msr dit, #1` with LIFO restore on every exit including `return`/`break`/`continue`/`try`/`thread_trap`, `lfence` on `x86_64`, and pure C99 fallback), compile-time whitelisted ARM64 DIT `(asm_ct ...)` blocks (powering 5×51-bit `Field25519` `fe_mul`/`fe_sq`/`fe_cswap`/`fe_cmov` with zero heap and ~40–50× X25519 speedup), branchless `ct_barrier`/`ct_eq`/`ct_ne`/`ct_lt`/`ct_is_zero`/`ct_select`/`ct_cmov`, and DSE-immune `secure_zero`;
* **Bit-for-bit reproducible fixed point**: `stage0` (from `bootstrap/kernc.c`), `stage1`, and `stage2` produce identical C99 (`stage1.c == stage2.c == bootstrap/kernc.c`, **2,645,381 bytes**, SHA-256 `dd86693836de5b5cdb6b76aebeb80ac438f323badf322a424508814e6eea3eff`), compiling cleanly under `-std=c99 -Wall -Werror -pedantic -O2`.

Core capabilities:

* **Regular S-expression syntax** with automatic A-Normal Form flattening for nested calls, string (`"..."`) and character (`'a'`) literals, and `(import "...")` with path normalization and diamond deduplication;
* **Dependent types & compile-time proofs** (`Nat`, `Vec n a`, `Fin n`, `Array n a`, propositional equality `Eq`, `Π`, universe hierarchy, impredicative `Prop` with definitional proof irrelevance, user `inductive` types, and implicit arguments) checked via NbE with structural termination and completely erased from emitted C;
* **QTT multiplicities (`0`, `1`, `w`, `~`) + MVS borrows (`read`, `inout`)** enforcing the Law of Exclusivity (including disjoint per-field borrows `(field x f)` and bounds-checked indexed `DynBuf` borrows `(at buf i)` / `dbuf_borrow_read` / `dbuf_borrow_mut`), QTT-verified lexical `defer`, linear resources (`DynBuf`, `File`, `Socket`, `Handle`, `Sender`/`Receiver`), monomorphized generic `struct`/`enum`/`fn` templates, ergonomic range `for` loops (`0..n`, `a..b`), module `const`, named struct construction/unpack (`:field`), first-class `Fn` pointers, explicit closures, native `U8`–`U64`/`I32`/`I64`/`F32`/`F64`, non-escaping zero-copy `Slice`/`SliceMut` views, and a minimal C FFI (`extern`, `c_include`);
* **Verified multithreading & linear channels**: static prevention of data races, use-after-move, and resource leaks via linear `Handle`, structured `thread_scope` zero-copy `read` borrows, and bounded linear channels (`Sender`/`Receiver`), verified with ThreadSanitizer (`0 data races`);
* **Zero-runtime strict C99**: embedded programs without `DynBuf`/`File`/`Socket`/threads emit no `malloc`, `free`, `<stdlib.h>`, `<stdio.h>`, `<pthread.h>`, `<math.h>`, or `_POSIX_C_SOURCE`. Every multiplicity-`0` term disappears completely.

## Quick Start

Only an ISO C99 compiler is required (`cc`, `gcc`, `clang`, or `zig cc`):

```sh
git clone https://github.com/kidandcat/kernite.git
cd kernite

# Build stage0 from bootstrap/kernc.c, verify 3-stage fixed point, and run all 104 test groups
./bootstrap.sh

# Compile and run a zero-runtime example (erased bounds proof -> minimal C99)
./build/kernc build examples/set_pixel.kn -o build/set_pixel.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/set_pixel.c -o build/set_pixel
./build/set_pixel; echo "exit: $?"   # exit: 7
```

To build just the compiler binary in one command without running the full bootstrap:

```sh
cc -std=c99 -O2 bootstrap/kernc.c -o kernc
./kernc check examples/proofs.kn
```

### Unified CLI (`kern`) & Go-Style Dependency Manager

`./bootstrap.sh` builds `build/stage2` and creates both `build/kern` (unified developer CLI) and `build/kernc` (backward-compatible C99-emitting compiler). See [`docs/cli-and-modules.md`](docs/cli-and-modules.md) for the full specification of `kern`, `kern.mod`, `kern.sum`, and the zero-code-execution security model.

```sh
# Build, run, check, test, format, and inspect
./build/kern version                                # toolchain version
./build/kern build examples/set_pixel.kn -o app     # native binary (use --emit-c or -o out.c for C99)
./build/kern build --emit-lib --target android-arm64 app.kn -o libapp.so  # cross-target shared lib
./build/kern emit-c --entry android_main app.kn -o app.c                  # ISO C99 with custom entry
./build/kern run examples/set_pixel.kn -- arg1      # compile, run with args, and clean up
./build/kern check [--json] examples/proofs.kn      # type, linearity, borrow, and proof check
./build/kern test [tests/unit/std_str_test.kn]      # run test_* (or discover *_test.kn)
./build/kern fmt --check selfhost/*.kn std/*.kn     # canonical layout (-w rewrites in place)
./build/kern sig std/str.kn                         # declarations with parameter modes
./build/kern doc std/map.kn strmap_                 # signatures + doc comments filtered by prefix
./build/kern explain E0601                          # explanation and fix for an error code
./build/kern lsp                                    # Language Server (JSON-RPC over stdin/stdout)

# Go-style modules & dependencies (zero code execution on get/build; SHA-256 verified)
./build/kern mod init example.com/myapp             # initialize kern.mod
./build/kern get github.com/user/lib@v1.2.0         # fetch Git dep (tag, @latest, or commit SHA)
./build/kern mod tidy                               # sync kern.mod & kern.sum with source imports
./build/kern mod verify                             # verify cached deps against kern.sum SHA-256
./build/kern mod graph                              # print module dependency graph
./build/kern list [-m [all]]                        # list current module and dependencies

# Explicit opt-in code generation (never runs during get or build)
./build/kern generate [-n|--dry-run] [path...]      # execute '; kern:generate <cmd>' directives

# Backward-compatible C99 compiler interface & full test suite
./build/kernc build examples/set_pixel.kn -o set_pixel.c
./tests/run_tests.sh ./build/kernc
```

*Linking notes:* programs using `F64` math primitives emit `#include <math.h>` (link with `-lm` on Linux glibc), and programs using threads or channels emit `#include <pthread.h>` (link with `-lpthread`). Programs that do not use them emit neither header.

### Regenerating `bootstrap/kernc.c`

After modifying compiler code in `selfhost/*.kn`, stabilize the new fixed point and update `bootstrap/kernc.c` (see also [`bootstrap/README.md`](bootstrap/README.md)):

```sh
mkdir -p build/regen
cc -std=c99 -Wall -Werror -pedantic -O2 bootstrap/kernc.c -o build/regen/stage0
./build/regen/stage0 build selfhost/kernc.kn -o build/regen/new1.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new1.c -o build/regen/new1
./build/regen/new1 build selfhost/kernc.kn -o build/regen/new2.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new2.c -o build/regen/new2
./build/regen/new2 build selfhost/kernc.kn -o build/regen/new3.c
cmp build/regen/new2.c build/regen/new3.c   # must be bit-for-bit identical
cp build/regen/new2.c bootstrap/kernc.c
rm -rf build/regen
./bootstrap.sh
```

## Verified Concurrency & Multithreading

Kernite enforces data-race freedom, linear ownership across threads, and zero leaks at compile time through QTT + MVS—eliminating `Arc<Mutex<T>>` on hot paths—and compiles directly to strict C99 + POSIX `pthread` (emitted only when concurrency primitives are used):

* **Linear thread handles & per-thread trap isolation**: `(thread_spawn f args...) -> (Handle R)` moves `1`-mode arguments linearly (rejecting use-after-spawn with `E0601`), forbids `read`/`inout` borrows on unscoped threads (`E0602`), and returns a linear `(Handle R)` consumed by `(thread_join h) -> R` or `(thread_join_try h) -> (JoinRes R)` / `JoinUnit` (`E0601` on handle leak). When `thread_join_try` or `(thread_trap code)` is used, each spawned thread runs inside a POSIX `pthread_key_t` + `sigsetjmp`/`siglongjmp` frame with automatic LIFO unwinding of all live linear resources (`DynBuf`, `File`, `Socket`, channels, `thread_scope`) before unwinding, so a `KN_TRAP()` in a worker thread never kills the host process and leaks zero bytes.
* **Structured concurrency with zero-copy `read` borrows**: `(thread_scope [((read x) ...)] body...)` freezes outer places as read-only for the entire scope (rejecting mutation, moves, or `dbuf_free` with `E0602`), allows `(scope_spawn f (read x) ...)` to share immutable pointers across threads with zero copies and zero atomic refcounts, returns a non-escaping linear `(ScopedHandle R)` (cannot appear in `fn` signatures, channels, or outer buffers; no `return`/`break`/`continue` out of `thread_scope`), and structurally joins every child thread before unfreezing (enforced both statically by linearity and dynamically via a per-scope thread registry).
* **Linear bounded channels**: `(chan_new T cap) -> (ChanPair T)` creates linear `(Sender T)` and `(Receiver T)` endpoints over a bounded ring buffer (`chan_send`, `chan_try_send`, `chan_recv`, `chan_try_recv`, `chan_sender_clone`, `chan_receiver_clone`, `chan_sender_close`, `chan_receiver_close`, `chan_len`, `chan_cap`). Sending consumes `T` linearly (`1`); if a channel is closed or full, ownership of `T` is returned via `(ChanRejected T)` / `(TrySendFull T)` / `(TrySendClosed T)` and destroying a channel with queued linear elements automatically drops them via generated drop glue so linear values never leak or abort.
* **Standard library & share-nothing scaling**: [`std/thread.kn`](std/thread.kn) (`cpu_count`, `sleep_ms`, `par_reduce_u64`, `par_reduce_bytes_u64`, `par_reduce_u32_buf`, `par_for_ranges`, linear `ThreadPool` and `ComputePool`), [`std/chan.kn`](std/chan.kn) (typed `U32`/`U64`/linear-bytes channel helpers), and `SO_REUSEPORT` (`tcp_listen_reuseport_*` in [`std/net.kn`](std/net.kn)) for multi-core share-nothing servers.

Run the multi-core zero-copy parallel benchmark:

```sh
./build/kernc build examples/parallel_bench.kn -o build/parallel_bench.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/parallel_bench.c -o build/parallel_bench -lpthread
./build/parallel_bench
```

## Standard Library (`std/`)

Pure Kernite standard library (**32 modules, 33,513 lines**) with zero external C library dependencies (full API reference in [`std/README.md`](std/README.md)):

| Module | Lines | What it provides |
|---|---:|---|
| [`std/result.kn`](std/result.kn) | 349 | *Zero-heap / zero-stdio*: `ErrCode`, `Ord`, `SInt`, generic `(Opt T)` and `(Res T)`, `ResUnit` |
| [`std/str.kn`](std/str.kn) | 1,104 | `StrSpan`, `(Opt (DynBuf U8))`, `(Res (DynBuf U8))`, ASCII predicates, comparison, search, slices, integer parsing with overflow detection, formatting, and FNV-1a |
| [`std/map.kn`](std/map.kn) | 914 | Linear `IntMap` (`U32 -> U32`) and `StrMap` (`String -> U32`) using open addressing with tombstone and pool compaction |
| [`std/json.kn`](std/json.kn) | 1,568 | RFC 8259 parser (max depth 128, escapes, UTF-16→UTF-8 surrogate pairs), linear `JsonDoc` arena, builder/accessors (`json_as_f64`/`json_new_f64`/`json_new_num_buf`), O(1) object/array iterators, and compact/pretty serializer |
| [`std/io.kn`](std/io.kn) | 192 | `stdout`/`stderr`/`stdin` wrappers (`stdin_read_line` CRLF/LF) and CLI arguments |
| [`std/fs.kn`](std/fs.kn) | 357 | Linear `(Res File)`, read/write/append/copy/exists/remove/rename (`fs_rename_*`), and path utilities (`dirname`/`basename`/`ext`/`join`) |
| [`std/crypto.kn`](std/crypto.kn) | 1,882 | SHA-256 (FIPS 180-4), HMAC-SHA-256 (RFC 2104), CSPRNG (`crypto_random_bytes`), hex, Base64 (RFC 4648), SHA-1 (RFC 3174, WebSockets only), `(with_hardware_dit ...)` + `(Secret T)` `crypto_ct_eq` / `crypto_ct_eq_secret`, HKDF-SHA-256 (RFC 5869), PBKDF2-HMAC-SHA256 (RFC 6070), ChaCha20 + Poly1305 (`ct_select`) + AEAD (RFC 8439) with `secure_zero` key wiping |
| [`std/sha512.kn`](std/sha512.kn) | 473 | *Zero-stdio / zero-POSIX*: FIPS 180-4 SHA-512 / SHA-384 and `(with_hardware_dit ...)` HMAC-SHA-512 / HMAC-SHA-384 (RFC 4231) on native `U64` with `secure_zero` pad/key wiping |
| [`std/aes.kn`](std/aes.kn) | 801 | *Zero-stdio / zero-POSIX*: FIPS 197 AES-128 / AES-256 block cipher and NIST SP 800-38D GHASH (`ct_barrier`) + `(with_hardware_dit ...)` constant-time `(Secret T)` AES-128/256-GCM with `secure_zero` round-key wiping |
| [`std/curve25519.kn`](std/curve25519.kn) | 1,046 | *Zero-stdio / zero-POSIX*: zero-heap 5×51-bit radix-$2^{51}$ `Field25519` over `(Secret U64)` with verified ARM64 `PSTATE.DIT` `asm_ct` (`mul`/`umulh`/`adds`/`adc`/`extr`/`cmp`/`csel`/`eor`/`and`) + C99 `ct_barrier` fallback, `(with_hardware_dit ...)` RFC 7748 X25519 & RFC 8032 Ed25519 (`EdPoint linear`, canonical $S < \ell, y < p$, `secure_zero` wiping) |
| [`std/net.kn`](std/net.kn) | 623 | Linear `(Res Socket)`, IPv4/loopback, TCP (`tcp_*`, `tcp_listen_reuseport_*`), UDP (`udp_*`), `SO_RCVTIMEO`/`SO_SNDTIMEO` timeouts (`tcp_set_io_timeouts_ms`), non-blocking I/O (`tcp_recv_nb`/`tcp_send_nb`/`tcp_accept_nb`, `NbIo`), linear `PollSet` over `poll(2)`, and `ConnTracker` (connection caps, idle timeout reaping, `NetServerMetrics`) ([`examples/poll_echo_server.kn`](examples/poll_echo_server.kn)) |
| [`std/http.kn`](std/http.kn) | 1,843 | Linear `HttpHeaders`, `HttpRequest`, `HttpResponse`, RFC 9112 parser/serializer (`Content-Length` and `Transfer-Encoding: chunked`), `Accept-Encoding`/`Content-Encoding` (`gzip`/`deflate`/`zstd`) negotiation & auto-decoding, URL parser, `HttpClientConfig`, full HTTP/1.1 client (`GET`/`POST`/`PUT`/`DELETE`, custom headers, bodies, timeouts), and `HttpMetrics` |
| [`std/dns.kn`](std/dns.kn) | 648 | RFC 1035 wire codec with compression pointers (loop-safe jump limit), linear `DnsMessage`, and UDP `A` resolver (`dns_query_udp_a`) |
| [`std/tls.kn`](std/tls.kn) | 2,248 | RFC 8446 TLS 1.3: `(with_hardware_dit ...)` HKDF key schedule & AEAD record layer (`0x1301` AES-128-GCM and `0x1303` ChaCha20-Poly1305), linear client/server handshake with Ed25519 key pinning or full X.509 chain verification (`RSA-PSS`, `ECDSA`, `Ed25519`) and `secure_zero` wiping of ephemeral/traffic keys |
| [`std/deflate.kn`](std/deflate.kn) | 1,193 | *Zero-stdio / zero-POSIX*: RFC 1951 DEFLATE (inflate with `max_out` limit; LZ77 + hash chains, stored/fixed/dynamic blocks), RFC 1950 zlib, RFC 1952 gzip, Adler-32, CRC-32 |
| [`std/compress.kn`](std/compress.kn) | 1,429 | *Zero-stdio / zero-POSIX*: unified `CompressFormat` facade (`gzip`/`zlib`/`deflate`/`zstd`, auto-detection), XXH64, and full pure-Kernite RFC 8878 Zstandard encoder (RLE, LZ77 + predefined FSE, Raw fallback) & decoder (multi-frame, skippable frames, Huffman 1-/4-stream literals, FSE/RLE/repeat tables, repeat offsets, XXH64 checksum, `max_out` guard) |
| [`std/regex.kn`](std/regex.kn) | 935 | *Zero-stdio / zero-POSIX*: Thompson NFA / Pike VM regular expressions (guaranteed linear time, no backtracking): classes, anchors, `\b`, captures, greedy/lazy/counted quantifiers, `(?i)`, find/count/replace |
| [`std/bignum.kn`](std/bignum.kn) | 349 | *Zero-stdio / zero-POSIX*: fixed-width unsigned big integers, Montgomery arithmetic (`BnMont linear`), modular exponentiation and inversion |
| [`std/rsa.kn`](std/rsa.kn) | 303 | RSA public keys (PKCS#1 DER), RSASSA-PKCS1-v1_5 and RSASSA-PSS verification (SHA-256/384/512) |
| [`std/ecdsa.kn`](std/ecdsa.kn) | 395 | *Zero-stdio / zero-POSIX*: ECDSA signature verification on NIST P-256 and P-384 |
| [`std/x509.kn`](std/x509.kn) | 1,292 | PEM, DER, X.509 v3 parsing, linear `CertPool`, RFC 5280 chain validation (validity, signatures, `basicConstraints`/`pathLen`, key usage, `serverAuth` EKU, DNS/IPv4 SAN with wildcards, `dNSName` `nameConstraints`, critical extensions; 15 `X509Status` codes), and Ed25519 certificate builder |
| [`std/https.kn`](std/https.kn) | 542 | Full HTTPS/TLS 1.3 client (`GET`/`POST`/`PUT`/`DELETE`, custom headers, chunked & `Content-Length`, `SO_RCVTIMEO`/`SO_SNDTIMEO`, SNI, gzip/deflate/zstd, PEM or system roots, unified `http_client_fetch`) and timed server (`https_accept_timed`, `https_serve_once_timed`) |
| [`std/env.kn`](std/env.kn) | 137 | Environment variables (`env_get`, `env_get_u32`, `env_get_bool`, defaults) and pollable signal flags (`sig_watch_shutdown`, `sig_shutdown_requested`, `sig_take`) for services |
| [`std/ws.kn`](std/ws.kn) | 1,138 | WebSockets (RFC 6455) over plain TCP (`ws://`, linear `WsConn`) and verified TLS 1.3 (`wss://`, linear `WssConn`): URL parser, client/server handshakes, frame codec (text/binary/ping/pong/close, masking, 7/16/64-bit lengths, fragmentation, UTF-8), blocking `ws_recv`/`wss_recv`, and event-loop `ws_feed`/`ws_next` |
| [`std/time.kn`](std/time.kn) | 290 | Unix/monotonic clocks (`time_unix_sec`, `time_mono_ms`, `time_mono_us`, `time_elapsed_ms`/`us`), leap years, Gregorian calendar, and ISO-8601 UTC formatting/parsing (`U32` 1970–2106) |
| [`std/math3d.kn`](std/math3d.kn) | 1,440 | IEEE 754 `f32`/`f16` exact bit conversion, LE binary pack/unpack, `Vec2`..`Vec4f`, `Quat`/`Quatf`, `Mat3f`/`Mat4f`, Reverse-Z, CSM, Frustum, Ray, collision, and deterministic trig *(zero-stdio/POSIX)* |
| [`std/ui.kn`](std/ui.kn) | 2,696 | Pure Kernite UI core: deterministic 2-pass Flexbox (`Row`/`Column`/`Stack`), normalized `UiEvent` (including mobile multitouch `UiEvtTouch*` / `UiTouchPoint`), `safe_area` & `dpi_scale`, hit-testing (`hover`/`active`/`focus`), desktop widgets & 2D CAD canvas, and backend-agnostic `DrawCmd` output *(zero-stdio/POSIX)* |
| [`std/ui_sw.kn`](std/ui_sw.kn) | 778 | Pure Kernite software rasterizer (`RGBA8888`, `RGB565` BE/LE/`U16`, 8×8 ASCII bitmap font, clipping, `PPM`/`PNG` export) *(zero-stdio/POSIX)* |
| [`std/pager.kn`](std/pager.kn) | 1,004 | Linear 4096 B page store, table-accelerated CRC32 IEEE 802.3, WAL (`-wal`), `SyncFull`/`SyncNormal`, auto-checkpoint, bounded zero-copy page cache, transactional persistent freelist (`pager_free_page`), atomic compaction truncation, crash recovery, and `PagerStats` |
| [`std/db.kn`](std/db.kn) | 4,988 | Persistent KV store and SQL engine (`CREATE/DROP TABLE`, `CREATE/DROP INDEX`, `PRAGMA`, `VACUUM`, `PRIMARY KEY`, `INSERT`, `SELECT`, `WHERE`, `ORDER BY`, `LIMIT`/`OFFSET`, `COUNT(*)`, `UPDATE`, `DELETE`, transactions) with unlimited-size overflow pages (>4 KB rows/KV), tombstone coalescing & freelist page reuse, crash-safe `db_vacuum`, automatic PK & secondary indexes, zero-copy cached reads, in-place `UPDATE`, and `DbStats` |
| [`std/chan.kn`](std/chan.kn) | 162 | Bounded linear channel wrappers (`(Sender T)`, `(Receiver T)`) and typed `U32`/`U64`/linear-bytes (`(DynBuf U8)`) helpers with zero-copy ownership transfer |
| [`std/thread.kn`](std/thread.kn) | 394 | Verified POSIX multithreading: `cpu_count`, `sleep_ms`, `thread_id`, `ChunkRange`, zero-copy structured parallel reducers (`par_reduce_u64`, `par_reduce_bytes_u64`, `par_reduce_u32_buf`, `par_for_ranges`), and linear worker pools (`ThreadPool`, `ComputePool`) |

Live HTTPS verification against real production servers (`api.steampowered.com`, `www.google.com`, `www.cloudflare.com`, `github.com`, `letsencrypt.org`, `wikipedia.org`, `httpbin.org/gzip`, etc., with system CA bundles and `X509Ok` chain validation) is available as an opt-in suite via `KERNITE_LIVE=1 ./tests/run_tests.sh ./build/kernc`.

## Examples and Test Suite

| File / Suite | What it demonstrates | Result |
|---|---|---|
| [`examples/proofs.kn`](examples/proofs.kn) | `plus_zero`, `plus_succ`, `add_comm`, `add_assoc` by induction; `append : Vec n a → Vec m a → Vec (add n m) a`; total `head` on `Vec (S n) a`; `append_nil` with `subst`; equalities by computation (`refl`). Erased completely. | `ok` (0 C symbols) |
| [`examples/logic.kn`](examples/logic.kn) | User inductives (`And`, `Or`, `True`, `False`, `Exists`, `List`), commutativity, ex falso, proof irrelevance by `refl`, impredicative `Prop`, `len (app xs ys) = len xs + len ys` with implicit arguments, `(Type 1)`. Erased completely. | `ok` (0 C symbols) |
| [`examples/set_pixel.kn`](examples/set_pixel.kn) | Proof-indexed buffer write: `n` and `h_ok : Lt idx n` (multiplicity `0`) disappear at compile time, emitting minimal zero-runtime C99. | exit `7` |
| [`examples/vec_append.kn`](examples/vec_append.kn) | Length-indexed stack arrays (`Array (add n m) U32`), `Fin` indices with `fin_weaken`/`fin_shift`, zero heap allocation. | exit `27` |
| [`examples/uart_driver.kn`](examples/uart_driver.kn) | Linear peripheral handle (`struct Uart linear`): `setf` consumes and compiles *in place*, `inout` → `Uart* restrict`, `consume` closes the resource. | exit `8` |
| [`examples/agent_tour.kn`](examples/agent_tour.kn) | Everyday `fn`-level tour: value and linear structs, enums with `match`, `inout`/`read`/`1` parameters, loops, and `unpack`. | exit `42` |
| [`examples/poll_echo_server.kn`](examples/poll_echo_server.kn) | Single-threaded non-blocking TCP echo server using `PollSet` (`poll(2)`), `(DynBuf Conn)` of linear connections, and graceful signal shutdown. | builds & runs |
| [`examples/parallel_bench.kn`](examples/parallel_bench.kn) | Multi-core benchmark using `thread_scope` zero-copy `read` borrows and `par_reduce_u64` scaling across CPU cores. | builds & runs |
| [`examples/embedded/esp32_tdisplay/`](examples/embedded/esp32_tdisplay/) | Live LilyGO T-Display ESP32 UI using `std/ui` + `std/ui_sw` (`ui_sw_fb_to_rgb565_be`) over 40 MHz ST7789 SPI DMA (verified on real ESP32-D0WDQ6 hardware: 8–9 FPS, 64,800 B RGB565, 0 heap leaks). See [`docs/embedded.md`](docs/embedded.md). | verified on ESP32 |
| [`examples/embedded/rp2040/`](examples/embedded/rp2040/) | Pure zero-heap freestanding RP2040 (ARM Cortex-M0+) firmware core (`<stdint.h>` + `<stdbool.h>` only, 1.2 KB `.text`, linear state + CRC-16 + LED patterns + USB-CDC CLI) packaged as a verified `.uf2`. See [`docs/embedded.md`](docs/embedded.md). | builds `.uf2` |
| `tests/fail/*.kn` | 99 negative programs testing compile-time rejection of linearity violations, **CVE 1** termination/positivity and **RT-01..RT-09** soundness/memory-safety regressions (23 `rt0*.kn` tests), **20 constant-time `(Secret T)` & `asm_ct` `E0901` violations** (branching `if`/`while`/`match`, indexing `at`/`dbuf_get`/`arr_get`, `div`/`mod`, secret shift counts, implicit secret/public mixing/casts, and `asm_ct` branches `cbz`/`cbnz`/`b.eq`, divisions `udiv`/`sdiv`, memory loads `ldr [...]`, variable register shifts, and secret-to-public output leaks), `defer` double-free/use-after-free/wrong LIFO order, `DynBuf` indexed borrow aliasing, generic `fn` inference/linearity/recursion limits, `const` mutation, named struct/unpack errors, `DynBuf`/`File`/`Handle`/`Sender`/`Receiver` leaks, use-after-spawn, scope borrow mutation, non-exhaustive `match`, unproven array indexing, and non-termination. | 99/99 rejected |
| `tests/unit/*.kn` | 37 native unit test suites run with `kernc test`: `std_str_test.kn`, `ints_test.kn`, `generics_test.kn`, `fn_test.kn`, `f32_test.kn`, `f64_test.kn`, `deflate_test.kn`, `regex_test.kn`, `pki_test.kn`, `https_test.kn`, `poll_test.kn`, `env_test.kn`, `ws_test.kn`, `db_opt_test.kn`, `thread_test.kn`, `drop_test.kn`, `http_smuggling_test.kn`, `defer_test.kn`, `gen_fn_test.kn`, `dbuf_borrow_test.kn`, `for_range_test.kn`, `const_named_test.kn`, `db_overflow_vacuum_test.kn`, `net_http_client_test.kn`, `thread_trap_test.kn`, `wss_test.kn`, `compress_http_test.kn`, `secret_ct_test.kn`, `dit_asm_ct_test.kn`, `server_prims_test.kn`, `math3d_test.kn`, `ui_test.kn`, `embedded_test.kn`, `slice_bulk_test.kn`, `u64_mmap_test.kn`, `simd_u8x16_test.kn`, and `bce_test.kn`. | all ok |
| [`tests/run_tests.sh`](tests/run_tests.sh) | Full shell suite (**104/104 test groups**) covering the compiler kernel, logic/universes/inductives, QTT+MVS safety, **type- & hardware-hardened constant-time `(Secret T)` + `(with_hardware_dit ...)` + verified ARM64 `PSTATE.DIT` `(asm_ct ...)` + 5×51-bit `Field25519` + `E0901` + `-O2`/`-std=c99` branchless assembly & DSE-immune `secure_zero` verification**, QTT-verified `defer`, monomorphized generic `fn`s, indexed `DynBuf` borrows (`(at buf i)` & `dbuf_borrow_read`/`dbuf_borrow_mut`), range `for` loops, module `const` & named struct/unpack, runtime safety & per-thread `KN_TRAP` isolation (`thread_join_try`), multi-error JSON diagnostics, automatic ANF, `try`, canonical `fmt`, `kernc test`, `kernc lsp`, MCP server, integers, `F64`, `Nat` soundness, first-class `Fn`/closures, all 32 `std/` modules (including diamond-import `std_all`, 36 linearity negatives, overflow rows/KV & `VACUUM` stress/crash tests, production HTTP/HTTPS clients & `ConnTracker`, `std/compress.kn` DEFLATE/gzip/Zstandard + Python `gzip`/`zstd` interop, `ws://` & `wss://` over TLS 1.3, PKI/poll/DB), and 26 compile-time concurrency negatives + multithreading tests. plus unified `kern` CLI, offline Git dependency manager (`kern.mod`/`kern.sum`/SemVer/pseudo-versions/transitive deps/`replace`/`tidy`/`graph`/`list`), zero-code-execution/tampering/symlink security, explicit `kern generate` (groups 85–88), and server primitives + `std/json` F64/iterators + `std/math3d` + conditional emission (groups 89–91), `std/ui` + `std/ui_sw` + `examples/ui_demo/demo.kn` (group 92), embedded ESP32 T-Display + RP2040 zero-heap freestanding firmware cores (group 93), `F32` / layout directives / `Slice`/`SliceMut` / `ScopedPool` / native `.o`-cached builds (groups 94–97), RT-01..RT-09 soundness regressions (group 98), mobile cross-targets (`android`/`ios`), `--emit-lib`, `--entry`, and `kern emit-c` (group 99), misleading-indentation warnings `W0001` with `-Werror`/`--no-warn-indent` (group 100), unaligned `U64` load/store + `ctz32`/`ctz64`/`popcount32` + read-only `Mmap` (group 101), portable `U8x16` SIMD native & `-DKN_SIMD_SCALAR=1` fallback (group 102), `Mmap`/`U8x16` MVS/CT/LSP/freestanding negatives (group 103), and static Bounds Check Elimination (BCE) with zero-check positive `emit-c` and conserved-check exit-77 negatives (group 104). Verified under `-std=c99 -Wall -Werror -pedantic -O2`, **ASan+UBSan**, **TSan** (`0 data races`, 14 suites), and `leaks --atExit` (`0 leaks`). | 104/104 OK |

## Language Reference

### Top-level forms

```lisp
(import "module.kn")                                   ; module inclusion (normalized and deduplicated)
(def name (params (q x T) ...) (ret T) expr)            ; logical/total, σ=0: always erased
(theorem name (params ...) (ret T) expr)                ; synonym for def
(inductive Name (params (0 P T) ...) (ret Prop|Type|(Type n)) (ctor (field T) ...) ...) ; logical inductive (erased)
(struct Name [linear] (field T) ...)                    ; value struct (or linear if it holds linear resources)
(enum Name [linear] (Variant T1 T2 ...) ...)            ; sum type (tagged union in C99)
(enum (Opt T) (Some T) (None))                          ; generic enum/struct: (Name P ...), monomorphized per use
(const NAME Type value)                                 ; module-level typed constant (scalars & Nat)
(c_include "<header.h>")                                ; conditional C include
(extern name (params (q x T) ...) (ret T))              ; minimal FFI to C99 functions
(fn name (params (q x T) ...) (ret T) (body stmt...))   ; runtime, σ=1 (supports mutual recursion)
(fn (name T ...) (params (q x T) ...) (ret R) (body ...)) ; generic fn, monomorphized per call
```

Parameters carry `q ∈ {0, 1, w, ~, inout, read, imp}`. The `inout`, `read`, and `~` (`1` if linear else `w`) modes are allowed in `fn` (and `inout`/`read` in `extern`); `imp` (implicit, erased) is allowed as leading parameters of `def`/`theorem` and in `Pi`.

### Logic: dependent types, universes, `Prop`, inductives, and implicits

**Logical types and expressions** (`def`/`theorem` and `0` arguments; see [`examples/logic.kn`](examples/logic.kn) and [`examples/proofs.kn`](examples/proofs.kn)): `Type Nat Z (S n) U8 U16 U32 U64 I32 I64 F64 Bool Unit Str File Socket (DynBuf T) (Handle T) (ScopedHandle T) (Sender T) (Receiver T)`, `(Pi (q x A) B)`, `(-> A B)`, `(Eq A x y)`, `refl`, `(Vec n A)`, `nil`, `(cons h t)`, `(Fin n)`, `(Array n A)`, `(lam (x ...) e)`, `(match x (Z e) ((S k) e))`, `(match xs (nil e) ((cons k h t) e))`, `(cong f p)`, `(sym p)`, `(trans p q)`, `(subst (lam (z) P) p e)`, `(the T e)`, application `(f a b)`, explicit application `(@ f a b)`, `Prop`, `(Type n)`, and user `inductive` types. The prelude defines `add`, `ltb`, and `Lt a b := Eq Nat (ltb a b) 1` (a `Prop`).

* **Universes.** `Type` is `(Type 0)`, and `(Type n) : (Type n+1)` for `n` up to 999; `Prop : Type`. There is no `Type : Type` (`(the Type Type)` fails with `E0504`). A `Pi`/`->` lives in the largest universe of its domain and codomain, except that a `Pi` whose codomain is a `Prop` is itself a `Prop` (impredicative `Prop`: `(Pi (0 P Prop) (-> P P)) : Prop`). Universes are cumulative: `Prop ≤ (Type 0) ≤ (Type 1) ≤ ...`. `Nat`, `Bool`, `Unit`, integers, `F64`, `Vec`, `Array`, and runtime types live in `Type`; `(Eq A x y)` is a `Prop`; `(Vec n A)`/`(Array n A)` take the universe of `A`.
* **Definitional proof irrelevance.** Any term checked against a type of sort `Prop` is marked as a proof; conversion treats any two proofs of the same proposition as equal (`(theorem t (params (0 p (And A B)) (0 q (And A B))) (ret (Eq (And A B) p q)) refl)` checks directly).
* **User inductives.** `(inductive Name (params (0 P T) ...) (ret S) (ctor (field T) ...) ...)` declares a logical type former and its constructors (erased; runtime use in `fn` is `E0603`). `S` is `Prop`, `Type`, or `(Type n)`. Parameters have mode `0` and are uniform. The checker enforces **strict positivity**, the **universe rule**, and the **Prop elimination rule** (only subsingleton `Prop`s such as `And`, `True`, `False` eliminate into `Type`; `Or` and `Exists` eliminate only into `Prop`, reporting `E0504`). Constructors take parameters implicitly (`(conj x y)`, `(lcons 1 lnil)`, `(ex_intro Z refl)`). `match` requires full coverage (`E0503`) and structural recursion (`E0502`). `False` is eliminated by `(match f)`.
* **Implicit arguments.** Leading `(imp A Type)` parameters are erased and omitted at call sites; the checker solves metavariables by first-order unification against explicit argument types and the expected type (`(id 5)` solves `A := Nat`). If inference fails (`E0402`), pass all arguments explicitly with `(@ f A x)`.

### Runtime statements, expressions, and types (`fn`)

* **Automatic ANF.** In `let`, `return`, `var`, `assign`, `set!`, call statements, and the heads of `if`, `while`, and `match`, nested calls are flattened left-to-right into fresh temporaries (`(let (w y) (mul32 (add32 x 1) 2))`). A `while` condition that is a call is re-evaluated on every iteration. Arguments to `read`/`inout`/erased parameters and non-call compound arguments are not flattened (`E0701`). Diagnostics inside nested calls point directly at the call. `(let (~ x) e)` binds with multiplicity `1` if the value is linear and `w` otherwise.
* **Bindings, named structs, and MVS mutation:** `(let (q x [T]) e)` (`q` is `0`, `1`, `w`, or `~`), positional `(Point 1 2)` or named `(Point :y 2 :x 1)` struct construction (order-independent, every field required), positional `(unpack x (v1 v2 ...))` or named `(unpack x (:f1 v1 :f2 v2))` destructuring (non-linear fields optional, linear fields required), `(local buf (Array N T) init)`, `(var x T init)`, `(assign x v)`, `(set! place f v)`, `(setf s f v)`, `(consume x)`, `(arr_set xs i v [proof])`.
* **Places and indexed `DynBuf` borrows:** variables `x`, field paths `(field place f)`, and bounds-checked `DynBuf` element places `(at place i)` (including linear elements!) in `(read p)`, `(inout p)`, `(get p f)`, `(set! p f v)`, and `dbuf_*`/`io_*`/`net_*` primitives. Scoped element borrows `(dbuf_borrow_read buf i x body...)` and `(dbuf_borrow_mut buf i x body...)` check bounds once and freeze the parent buffer for the block (`E0602` on aliasing or parent mutation). Distinct fields (`(field st a)` vs `(field st b)`, `(field (at buf i) x)` vs `(field (at buf j) y)`) remain disjoint under the Law of Exclusivity.
* **QTT-verified `defer`:** `(defer stmt...)` registers lexically scoped cleanup (e.g., `(defer (dbuf_free b))`, `(defer (io_close f))`, `(defer (net_close s))`) that runs in LIFO order on every scope exit (normal exit, `return`, `break`, `continue`, `try`) with zero runtime overhead. Because `defer` is verified by the QTT linearity checker at every exit point, double-free, returning a deferred resource, wrong LIFO order, and shadowing bugs are rejected at compile time (`E0601`).
* **Error propagation (`try`):** `(try x e [cleanup...])` expects `e` to be a two-variant enum, success first and failure second (`(Res U32)`, `(Opt U8)`, `(Res Db)`, `ResUnit`, ...). On success, `x` binds to the payload and execution continues. On failure, any active `defer`s and optional cleanup statements run and the function returns the failure variant of its own return type.
* **Control flow:** `(if c (then ...) [(else ...)])`, `(if_lt (h i n) (then ...) (else ...))`, `(match x ((V a b) ...) (_ ...))` (exhaustive over `enum`, linear if the enum is linear), ergonomic range loops `(for (i 0..n) ...)`, `(for (i a..b) ...)`, `(for (i a .. b) ...)`, `(for (i start end) ...)`, `(for (i n) ...)` (`Fin n` for `Nat`/literals; integer range `[0, n)` for `U8`–`I64`, evaluating `end` once), `(while cond ...)`, `(break)` (works inside `match` arms within loops via labeled `goto`), `(continue)`, `(return [x])`.
* **Integers:** `U8`, `U16`, `U32`, `U64` (unsigned) and `I32`, `I64` (two's complement), emitted as `uint8_t` ... `int64_t`. Operations follow `<op><suffix>` (`8`, `16`, `32`, `64`, `i32`, `i64`): `add sub mul div mod and or xor shl shr`, `lt le gt ge eq ne`, and `ovf_add ovf_sub ovf_mul`. All are total and UB-free in C: wrapping arithmetic, `div x 0 = 0`, `mod x 0 = x`, `div MIN -1 = MIN`, shifts by width or more yield `0` (`-1` for negative signed `shr`). Explicit conversions: `(cast T x)` and `(fits T x)`. Literals support decimal, `0x` hex, `_` separators, and leading `-` up to 64 bits (untyped default is `U32`).
* **Type- & hardware-hardened constant-time secrets (`(Secret T)`, `with_hardware_dit`, `asm_ct`, `E0901`):** `(Secret T)` wraps unsigned integers `U8`, `U16`, `U32`, `U64` (and composes cleanly with `(DynBuf (Secret U8))`, `(Array N (Secret U8))`, `(Opt (Secret U64))`, structs, `var`, and generic `fn`s). The type checker enforces compile-time taint rules (`E0901`): branching (`if`/`while`/`match`/`if_lt`/`for`), memory indexing (`at`, `dbuf_get`/`dbuf_set`/`dbuf_take`/`dbuf_trunc`/`dbuf_borrow_*`, `arr_get`/`arr_set`, `str_get`), division/modulo (`div*`/`mod*`), secret shift amounts, public comparisons, and implicit conversions between `(Secret T)` and public `T` are rejected at compile time. Explicit boundaries `(secret_wrap x)` / `(secret_declassify s)` and constant-time primitives (`ct_add`, `ct_sub`, `ct_mul`, `ct_and`, `ct_or`, `ct_xor`, `ct_not`, `ct_shl`/`ct_shr` with public shift count, `ct_barrier`, `ct_eq`/`ct_ne`/`ct_lt`/`ct_is_zero -> (Secret U64)`, `ct_select`, `ct_cmov`, and DSE-immune `secure_zero`) emit `kn_ct_barrier_u8..u64` (`__asm__ __volatile__("" : "+r"(a) : :);` under GCC/Clang with ISO C99 `volatile` fallback under `-pedantic`) and `kn_secure_zero` (`volatile unsigned char*` + memory barrier, zero `<stdio.h>` / zero POSIX). At the silicon level, `(with_hardware_dit stmt...)` enables ARMv8.4-A **PSTATE.DIT** (`mrs prev, dit; msr dit, #1`) on Apple Silicon / ARMv8.4+ `aarch64` and restores `msr dit, prev` on every lexical or non-local exit (`return`, `break`, `continue`, `try`, and `thread_trap` / `kn_trap_unwind`), emits `lfence` on `x86_64`, and falls back to a portable `volatile` fence under `-std=c99 -pedantic` (emitting 0 bytes when unused; queryable via `(hardware_dit_supported)` and `(hardware_dit_active)`). `(asm_ct (inout|out|in|temp|flags ...)* (arm64 "...") (fallback stmt...))` verifies every ARM64 instruction against the architectural `FEAT_DIT` GPR whitelist (`mul`, `umulh`, `adds`, `adc`, `extr`, `csel`, `eor`, `and`, etc. — rejecting branches `cbz`/`cbnz`/`b.*`, divisions `udiv`/`sdiv`, memory accesses `[...]`, variable register shifts, and secret-to-public output leaks with `E0901`) while QTT- and `E0901`-typechecking the portable C99 `(fallback ...)` block.
* **Native IEEE 754 `F64` (`double`):** float literals (`3.14`, `-0.5`, `1_000.5`, `2.5e-3`), arithmetic & `<math.h>` ops (`addf64`/`subf64`/`mulf64`/`divf64`/`negf64`/`modf64`/`minf64`/`maxf64`/`powf64`/`atan2f64`/`absf64`/`sqrtf64`/`floorf64`/`ceilf64`/`roundf64`/`truncf64`/`sinf64`/`cosf64`/`tanf64`/`asinf64`/`acosf64`/`expf64`/`logf64`), IEEE 754 comparisons & classification (`eqf64`/`nef64`/`ltf64`/`lef64`/`gtf64`/`gef64`/`f64_is_nan`/`f64_is_inf`/`f64_is_finite`), UB-free bitcasts (`f64_to_bits`/`f64_from_bits`), total saturating `(cast T x)` / `(fits T x)` with `U8`..`I64`/`Nat`/`Fin` (plus `sint_to_f64`/`f64_to_sint`), and formatting/parsing (`f64_to_buf`, `f64_to_buf_fixed`, `f64_parse_ok`, `f64_parse`).
* **Monomorphized generics (types & functions):** `(struct (Pair A B) (a A) (b B))`, `(enum (Opt T) (Some T) (None))`, and `(fn (map_buf A B) (params (read src (DynBuf A)) (w f (Fn (A) B))) (ret (DynBuf B)) (body ...))` instantiate concrete C99 types and functions on first use with zero runtime cost (`Opt_U32_`, `map_buf_U32_U64_`). Generic `fn` parameters support auto-mode `~` (`1` when instantiated with a linear type, `w` otherwise), two-pass structural type inference across arguments and expected return type, explicit instantiation `((f T1 T2) args...)`, first-class `Fn` values via `(@ f T1 T2)`, recursion, and `thread_spawn`/`scope_spawn`. An instance is linear if the template is `linear` or any substituted field is linear (`(Res File)` is linear; `(Res U32)` is not). Self-recursive value templates and infinite polymorphic recursion (> 64 instances per template) are rejected (`E0801`).
* **First-class functions and explicit closures:** `(Fn (T1 (read T2) (inout T3)) R)` compiles to a C function pointer typedef with zero allocation or trampoline overhead. Top-level `fn` names are copyable values and locals of `Fn` type are invoked with full mode, borrow, and linearity checking. A **closure** is a struct pairing an explicit environment with a `Fn`: `(struct (Clo E) (env E) (code (Fn ((inout E) U32) U32)))`. The environment's mode determines whether the closure is pure `(read E)`, stateful `(inout E)`, or one-shot `E`, and a linear environment makes the closure linear automatically (see [`tests/unit/fn_test.kn`](tests/unit/fn_test.kn)).
  *Why explicit closures:* implicit capturing lambdas require hidden environments with GC, RC, or lifetime tracking. An explicit environment keeps every closure an ordinary value whose linearity, borrows, memory layout, and cost are checked by the existing QTT+MVS rules and remain transparent in emitted C.
* **Strings (`Str`) & linear dynamic buffers (`(DynBuf T)`):** static string literals (`str_len`, `str_get`, `str_eq`, zero heap) and linear buffers (`dbuf_new`, `dbuf_free`, `dbuf_len`, `dbuf_get`, `dbuf_set`, `dbuf_push`, `dbuf_pop`, `dbuf_clear`, `dbuf_trunc`, `dbuf_take`). `T` may itself be linear (`(DynBuf Socket)`, `(DynBuf Conn)`): `push`/`pop`/`take` move, copying/overwriting accessors (`get`/`set`/`clear`/`trunc`) are rejected at compile time, and `dbuf_free` (as well as channel destruction) automatically releases any remaining owned resources via generated drop glue.
* **Linear I/O, networking, signals, and clocks:** linear `File` (`io_open_*`, `io_read_*`, `io_write_buf`, `io_seek`, `io_file_size`, `io_flush`, `io_fsync`, `io_lock_ex`, `io_truncate`, `io_remove`, `io_rename`, `io_close`, `io_random_bytes`), process/time (`io_print_*`, `io_argc`/`io_argv`, `os_getenv`, `os_getpid`, `os_pid_alive`, `os_signal_*`, `time_now_unix_sec`, `time_now_mono_ms`, `time_now_mono_us`), and linear `Socket` (`net_tcp_listen`, `net_tcp_listen_reuseport`, `net_tcp_connect`, `net_tcp_accept`, `net_udp_bind`, `net_udp_send_to`, `net_udp_recv_from`, `net_set_recv_timeout`, `net_set_send_timeout`, `net_set_nonblocking`, `net_fd`, `net_poll`, `net_send_some`, `net_send_buf`, `net_recv_buf`, `net_close`). Each C header (`<stdlib.h>`, `<stdio.h>`, `<time.h>`, `<unistd.h>`, `<sys/time.h>`, `<poll.h>`, `<pthread.h>`, `<math.h>`, `_POSIX_C_SOURCE`) and `static inline` helper is emitted only when used.

### Runtime safety (no UB outside proofs)

Every runtime primitive that could trigger C undefined behavior is either total or traps deterministically:

* Integer division/modulo and shifts are total (`div x 0 = 0`, `mod x 0 = x`, over-wide shifts yield `0`); guards are elided automatically when the right-hand side is an in-range literal.
* `str_get s i` returns `0` past the end (zero runtime, no `<stdlib.h>`).
* Out-of-bounds `dbuf_get`/`dbuf_set`/`dbuf_trunc`/`dbuf_take`, `dbuf_pop` on an empty buffer, and allocation/overflow failures call `KN_TRAP()` (defaults to `abort()`, overridable via `-DKN_TRAP()=my_panic()` for freestanding firmware).
* Runtime `Nat` is `uint32_t`; `nat_add` and `fin_shift` trap via `KN_TRAP()` on 32-bit overflow. In proofs, `Nat` numerals are compact O(1) values up to $2^{64}-2$.
* `Array` indexing requires a static `Lt`/`Fin` proof and emits zero runtime bounds checks.
* Static Bounds Check Elimination (**BCE**, `selfhost/bce.kn`) elides `DynBuf`/`Slice`/`SliceMut`/`Str`/`(at ...)`/`dbuf_borrow_*`/wide-load/SIMD bounds checks when proven safe over $\mathbb{Z}_{\ge 0}$ without `U32` overflow or underflow (`i < len`, `i + k <= len`, `i <= len - k`, `k <= len - i`, masked/shifted/mod/`U8`/`ctz32` bounds, `if`-clamp merges, and Pattern A/B loop invariants), invalidating facts on mutations and conserving `KN_TRAP()` whenever unproven.

### Diagnostics

`kernc check` and `kernc build` report all broken `fn` bodies in one pass (up to 20 diagnostics), with stable error codes, source ranges, file locations across imports, Levenshtein suggestions, and fix hints:

```text
multi.kn:3:16: error[E0301]: wrong number of arguments to 'add32': expected 2, found 1
  in fn 'f'
  hint: `kernc sig <file> <name>` prints the expected parameters
multi.kn:8:16: error[E0201]: unknown function or operation 'ad32'; did you mean 'add32'?
  in fn 'g'
  hint: check the spelling; `kernc sig <file>` lists every fn with its parameter modes
2 errors
```

* `--json` outputs `{"version": 1, "ok": false, "file": ..., "error_count": N, "diagnostics": [...]}` (plus `"warning_count": M` when warnings are emitted, with `ok: true` and `error_count: 0` when there are warnings only) with `code`, `severity`, `file`, `range.start`/`range.end`, `title`, `message`, `expected`, `found`, and `hint`.
* `kernc explain <CODE|all>` documents every error/warning code (`E0001`–`E0901`, `W0001`): `E0001` syntax, `E0002` malformed form, `E0101` import, `E0201` unknown name, `E0202` duplicate definition, `E0301` argument count, `E0401` type mismatch, `E0402` cannot infer, `E0501` proof, `E0502` termination, `E0503` match coverage, `E0504` logic rule, `E0601` linearity, `E0602` borrow conflict, `E0603` erased value at runtime, `E0701` ANF argument, `E0702` control flow, `E0801` declaration/typing rules, `E0901` secret timing violation, and `W0001` misleading indentation (warning by default; promote to error with `-Werror`/`--werror` or suppress with `--no-warn-indent`; LSP severity `2`).
* Module imports are deduplicated by both normalized path and file content.

### Agent and Editor Tooling

[`AGENTS.md`](AGENTS.md) is a compact language guide designed for AI agents, and [`llms.txt`](llms.txt) indexes all documentation and examples.

* `kernc sig <file> [prefix]` & `kernc doc <file> [prefix]`: print declarations (with parameter modes and optional `;` doc comments) across a file and its imports without requiring the file to type-check.
* `kernc test <file> [-o runner.c]`: generates a standalone C99 test runner executing every top-level `(fn test_* (params) (ret Bool))` in source order with `ok`/`FAIL` output and exit status `1` on failure.
* `kernc fmt [--check | -w] <file>...`: canonical formatter (preserves line breaks, 2 spaces per open list, single space between tokens, re-parses and compares AST forms before writing). Verified by CI across `selfhost/`, `std/`, `examples/`, and `tests/unit/`.
* **Language Server (`kernc lsp`)**: built directly into `kernc` (`selfhost/lsp.kn`), speaking JSON-RPC over stdin/stdout with `Content-Length` framing. Provides live diagnostics, hover (`kernc doc`), go-to-definition (including imports and enum variants), whole-document formatting, and UTF-16/UTF-8 position encoding. Configure any editor with command `kernc lsp` for `*.kn` files.
* **MCP Server ([`tools/kernc_mcp.py`](tools/kernc_mcp.py))**: zero-dependency Python stdlib Model Context Protocol server over stdio exposing `kernc_check`, `kernc_sig`, `kernc_doc`, `kernc_explain`, `kernc_fmt`, `kernc_build`, and `kernc_test` (with automatic `-lm` / `-lpthread` linking). Configure with `{"command": "python3", "args": ["<repo>/tools/kernc_mcp.py"]}`; `KERNC` selects the compiler binary (default `build/stage2`).

## Self-Hosted Compiler (`selfhost/`)

The compiler uses a data-oriented architecture without GC or RC: all arenas live inside a single `struct Comp linear` of flat `DynBuf`s (Sexp AST, Terms, Vals, Closures, Elims, persistent environments, declaration tables, and C99 emission buffers). On exit, `comp_free` unpacks `Comp` and frees every arena deterministically—statically verified by QTT linearity.

| Module | Lines | Responsibility |
|---|---:|---|
| `selfhost/types.kn` | 852 | Data structures, arenas, and linear `Comp` (`comp_new`, `comp_free`) |
| `selfhost/util.kn` | 1,149 | String pool (`Span`), buffers, formatting, injective C99 escaping, diagnostics (text/JSON, `E0001`–`E0901`, `W0001`), and path utilities |
| `selfhost/sexp.kn` | 1,129 | S-expression lexer/parser, misleading-indentation checker (`W0001`), keyword/range helpers, and `(import ...)` expansion with deduplication |
| `selfhost/core.kn` | 1,945 | QTT kernel: NbE (`eval`, `app`, `nat_case`, `vec_case`), `quote`, `conv`, `show`, `(Secret T)` |
| `selfhost/elab.kn` | 4,192 | Dependent type checker, index-refining `match`, `cong`/`sym`/`trans`/`subst`, structural termination, positivity, and checked/thread/channel C99 emitters |
| `selfhost/bce.kn` | 1,789 | Static Bounds Check Elimination (BCE): SSA value numbering, overflow/underflow-safe range & relational difference analysis, guard materialization, mutation invalidation, branch merging, and Pattern A/B loop invariants |
| `selfhost/rt_base.kn` | 2,706 | Runtime types, `(Secret T)` taint boundary, `(field ...)`/`(at ...)` places, `Slice`/`SliceMut`, MVS exclusivity, borrow/scope freezing, and signature registration (pass 1) |
| `selfhost/rt.kn` | 11,430 | QTT+MVS statement/expression checker, `ct_*`/`secure_zero`/`with_hardware_dit`/`asm_ct` ARM64 DIT verifier/`E0901`, `defer`, range `for`, `dbuf_borrow_*`, `Slice`/`SliceMut`, named structs/unpack, multithreading/channels, and C99 generation (pass 2) |
| `selfhost/generic.kn` | 990 | Generic `struct`/`enum`/`fn` templates, structural unification, monomorphization, and inference |
| `selfhost/fmt.kn` | 254 | Canonical formatter (`kernc fmt`) with re-parse safety check |
| `selfhost/lsp.kn` | 979 | Language server (`kernc lsp`): JSON-RPC framing, diagnostics, hover, definition, and formatting |
| `selfhost/mod.kn` | 2,376 | Go-style module manifest/lockfile (`kern.mod`/`kern.sum`), SemVer, SHA-256 tree hashing, Git fetcher, and native directive parser |
| `selfhost/cli.kn` | 2,552 | Unified `kern` CLI (`build`, `emit-c`, `run`, `check`, `test`, `mod`, `get`, `list`, `generate`), mobile cross-target discovery, `.o` cache, and `--emit-lib`/`--entry` |
| `selfhost/kernc.kn` | 1,724 | Embedded prelude, top-level declarations (`const`, `struct`, `enum`, `fn`), C99 assembler (including conditional `kn_ct_*`/`kn_secure_zero`/`kn_dit_*` and custom `--entry`), and `kernc` entrypoint |
| **Total** | **34,067** | Complete self-hosted compiler & unified toolchain |

## Portability & Verification

Emitted C99 uses fixed-width integer types (`uint8_t`..`uint64_t`, `int32_t`, `int64_t`, `bool`, `UINT64_C`/`INT64_C`), UB-free arithmetic, and explicit conversions independent of `char` signedness or pointer width (`ILP32`/`LP64`). It compiles cleanly under `-std=c99 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror`.

* **Primary verified platforms**:
  * **macOS `arm64`** (Apple Clang): full 3-stage fixed point, `104/104` tests, strict warnings, **ASan+UBSan**, **TSan** (`0 data races` across 14 multithreaded suites including `dit_asm_ct_test`, `secret_ct_test`, `thread_trap_test`, `wss_test`, `compress_http_test`, `net_http_client_test`, `thread_test`, `defer_test`, `gen_fn_test`, `dbuf_borrow_test`, `slice_bulk_test`, `u64_mmap_test`, `simd_u8x16_test`, and `bce_test`), `-O2`/`-std=c99` hardware `PSTATE.DIT` `mrs`/`msr` + `Field25519` `asm_ct` branchless assembly & DSE-immune `secure_zero` verification, and `leaks --atExit` (`0 leaks`);
  * **Linux `x86_64`** (GitHub Actions CI with both `gcc` and `clang`): `./bootstrap.sh` (`103/103`), strict warnings, canonical formatting check, and ThreadSanitizer (14 suites).
* **Additional tested targets**: `android-arm64` (Android NDK ELF `.so` shared library via `--target android-arm64 --emit-lib`), `ios-arm64` (Xcode `iphoneos` SDK via `--target ios-arm64`), macOS `x86_64`, Linux `aarch64` (GCC/glibc), Linux `i386` (`ILP32`, musl), Linux `x86_64` (`LP64`, musl), and cross-compilation to `riscv64-linux-musl`, `arm-linux-musleabihf`, `s390x-linux-musl`, and `powerpc-linux-musleabihf`.

## Current Scope & Limitations

* **Type theory kernel.** Kernite includes a universe hierarchy, impredicative `Prop` with definitional proof irrelevance, and user inductives with positivity, universe, and elimination checks, but the checker and elaborator are one program (not a separate small proof kernel) and have not been formally proven consistent. Inductives support uniform parameters only (no indexed families, no mutual/nested inductives, at most 32 fields per constructor), no universe polymorphism, and no `Prop`/function extensionality or quotients. Implicit arguments apply only to `def`/`theorem` via first-order unification without postponement (use `(@ f ...)` when inference fails).
* **Monomorphized generics without trait bounds.** `struct`, `enum`, and `fn` templates are monomorphized per concrete type tuple (up to 64 instances per generic `fn` to prevent infinite polymorphic recursion), without typeclasses or trait bounds (pass operations explicitly as `Fn` parameters). `Unit` is not a field type (hence `ResUnit` in `std/result.kn`), recursive value types are disallowed, and generic instances exist only at runtime.
* **Integers & runtime `Nat`.** There are no `I8`/`I16` or 128-bit integer types; fixed-width integer arithmetic is opaque to proofs (beyond literal value comparison). A runtime `Nat` is `uint32_t` and traps on overflow via `KN_TRAP()`.
* **Closures.** Runtime closures carry an explicit environment struct alongside a `Fn` pointer rather than implicit capturing lambdas.
* **Language server.** `kernc lsp` checks the open document as a whole program (reading imports from disk) and supports diagnostics, top-level/variant hover & go-to-definition, and whole-document formatting (no completion, rename, references, or incremental sync yet).
* **TLS, PKI, HTTPS, regex, and DEFLATE.** TLS 1.3 only (no TLS 1.2), X25519 key exchange, no HelloRetryRequest, session resumption, 0-RTT, `KeyUpdate`, or client certificates; TLS server signing uses Ed25519. X.509 validation has no CRL/OCSP revocation, no P-521/Ed448/RSA-PSS cert signatures, `nameConstraints` for `dNSName` only (other forms fail closed), and byte-wise issuer/subject matching. RSA and ECDSA are verification-only on public inputs. `https_*` uses `Connection: close` without redirects, and `https_serve_once` handles one connection at a time. Regex is byte-oriented without backreferences or lookaround. DEFLATE is whole-buffer with an explicit `max_out`.
* **Networking & servers.** Event loops use `poll(2)` (multi-core scaling uses `std/thread.kn` + `SO_REUSEPORT`; no `kqueue`/`epoll` or IPv6 yet); WebSockets support both `ws://` and verified TLS 1.3 `wss://` (without `permessage-deflate`); HTTP supports `gzip`/`deflate`/`zstd` `Content-Encoding` negotiation (without persistent keep-alive connections yet); signals are observed as pollable flags between loop iterations.

## Contributing

Contributions, bug reports, and ideas are welcome. See [`CONTRIBUTING.md`](CONTRIBUTING.md) for build instructions, formatting rules, and how to regenerate `bootstrap/kernc.c` when changing the compiler.

## License

Kernite is released under the [MIT License](LICENSE).
