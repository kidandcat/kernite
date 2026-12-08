# Kernite: a verified language without a runtime (QTT + MVS → C99) — Self-Hosted

[![CI](https://github.com/kidandcat/kernite/actions/workflows/ci.yml/badge.svg)](https://github.com/kidandcat/kernite/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

*Kernite was called `qtt-lang` until December 2026. The compiler is `kernc` (formerly `qttc`) and source files use the `.kn` extension (formerly `.qtt`). The MCP server still accepts `QTTC` as an alias of `KERNC`.*

Experimental, **self-hosted** programming language combining **Quantitative Type Theory (QTT)** and **Mutable Value Semantics (MVS)**, compiling to strict ISO C99 with zero garbage collector, zero reference counting, and zero external dependencies.

> **Case study & benchmarks:** [Rewriting a Production Rust Server in My Own Language (Kernite v0.7.0)](https://jairo.cloud/blog/kernite-vs-rust-desktop-empires.html) — head-to-head benchmarks of a real production game backend & deterministic simulator rewritten from Rust (Axum + Tokio + SQLx + SQLite) to pure Kernite.

* **C99 seed (`bootstrap/kernc.c`)**: fixed-point C99 output of the self-hosted compiler (`stage0` is built directly with any ISO C99 compiler such as `cc`, `gcc`, `clang` or `zig cc`);
* **Self-hosted compiler (`selfhost/`, 11 modules, 19,209 lines)** written entirely in Kernite, with an S-expr parser, NbE kernel, QTT + MVS checker (including verified multithreading & linear channels), formatter, LSP server, and C99 backend;
* **Built-in standard library (`std/`, 28 modules, 24,735 lines)** written in pure Kernite with no `extern` to external libraries ([`std/README.md`](std/README.md));
* **Bit-for-bit identical fixed point**: `stage0` (built from `bootstrap/kernc.c`), `stage1` and `stage2` generate exactly the same C99 (`stage1.c == stage2.c == bootstrap/kernc.c`, **1,228,596 bytes**, SHA-256 `feab04df59d1175177a0af75c20a3f4cdcb371e4af4256298466100d47a4512c`) compiled with `-std=c99 -Wall -Werror -pedantic -O2`.

Main features:

* flat S-expression syntax; nested calls in `fn` bodies are flattened to A-Normal Form by the compiler (automatic ANF), with string (`"..."`) and character (`'a'`) literals, plus `(import "...")` with path normalization, relative/project-root resolution and diamond deduplication;
* **dependent types** (`Nat`, `Vec n a`, propositional equality `Eq`, `Π`) via normalization by evaluation (NbE), dependent pattern matching with index refinement, and structural termination checking;
* **QTT multiplicities** `{0, 1, w}` and **MVS** modes `read` / `inout` with the Law of Exclusivity (including disjoint per-field borrows `(field x f)`), algebraic `enum` types with exhaustive `match`, linear dynamic buffers `(DynBuf T)`, linear file I/O (`File`), linear TCP/UDP sockets (`Socket`) and a minimal C FFI (`extern`, `c_include`);
* **strict C99** (`cc -std=c99 -Wall -Werror -pedantic`): embedded programs without `DynBuf`/`File`/`Socket` emit no `malloc`, `free`, `stdlib.h`, `stdio.h`, GC, RC or runtime of any kind, and every multiplicity-`0` term disappears completely. `_POSIX_C_SOURCE 200112L` is only emitted if the program uses `Socket`, `io_fsync`, `io_truncate` or `time_now_mono_ms`.

## Quick Start

Only an ISO C99 compiler is required (`cc`, `gcc`, `clang`, or `zig cc`):

```sh
git clone https://github.com/kidandcat/kernite.git
cd kernite

# Build stage0 from bootstrap/kernc.c, verify 3-stage fixed point, and run all 69 test groups
./bootstrap.sh

# Compile and run an example (erased bounds proof + zero-runtime C99 output)
./build/kernc build examples/set_pixel.kn -o build/set_pixel.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/set_pixel.c -o build/set_pixel
./build/set_pixel; echo "exit: $?"   # exit: 7
```

Or build just the compiler binary in one command without running the full bootstrap:

```sh
cc -std=c99 -O2 bootstrap/kernc.c -o kernc
./kernc check examples/proofs.kn
```

## Standard library (`std/`)

Modular, verified **v1–v6** implementation in pure Kernite (no `extern` to third-party libraries; see the full design and roadmap in [`std/README.md`](std/README.md)):

| Module | Lines | What it provides |
|---|---:|---|
| [`std/result.kn`](std/result.kn) | 349 | *Zero-heap / zero-stdio*: `ErrCode`, `Ord`, `SInt`, by-value `Opt*` and `Res*` |
| [`std/str.kn`](std/str.kn) | 1,104 | `StrSpan`, `(Opt (DynBuf U8))`, `(Res (DynBuf U8))`, ASCII predicates, comparison, search, slices, integer parsing with overflow detection, formatting and FNV-1a |
| [`std/map.kn`](std/map.kn) | 914 | Linear `IntMap` (`U32 -> U32`) and `StrMap` (`String -> U32`) using open addressing with tombstone and `pool` compaction |
| [`std/json.kn`](std/json.kn) | 1,454 | RFC 8259 parser (max depth 128, escapes and UTF-16→UTF-8 surrogate pairs), linear `JsonDoc` arena, builder/accessors and compact/pretty serializer |
| [`std/io.kn`](std/io.kn) | 192 | Ergonomic `stdout`/`stderr`/`stdin` wrappers (`stdin_read_line` CRLF/LF) and CLI arguments |
| [`std/fs.kn`](std/fs.kn) | 304 | Linear `(Res File)`, read/write/append/copy/exists/remove and path utilities (`dirname`/`basename`/`ext`/`join`) |
| [`std/crypto.kn`](std/crypto.kn) | 1,864 | SHA-256 (FIPS 180-4), HMAC-SHA-256 (RFC 2104), CSPRNG (`crypto_random_bytes`), hex, Base64 (RFC 4648), SHA-1 (RFC 3174, for WebSockets only), `crypto_ct_eq`, HKDF-SHA-256 (RFC 5869), PBKDF2-HMAC-SHA256 (RFC 6070), ChaCha20 + Poly1305 (13×10-bit in pure `U32`) + AEAD (RFC 8439) |
| [`std/sha512.kn`](std/sha512.kn) | 461 | *Zero-stdio / zero-POSIX*: FIPS 180-4 SHA-512 / SHA-384 and HMAC-SHA-512 / HMAC-SHA-384 (RFC 4231) on native `U64` |
| [`std/aes.kn`](std/aes.kn) | 782 | *Zero-stdio / zero-POSIX*: FIPS 197 AES-128 / AES-256 block cipher and NIST SP 800-38D GHASH + constant-time AES-128/256-GCM |
| [`std/curve25519.kn`](std/curve25519.kn) | 1,214 | *Zero-stdio / zero-POSIX*: $\mathbb{F}_{2^{255}-19}$ in 32 limbs, RFC 7748 X25519 and RFC 8032 Ed25519 (`EdPoint linear`, canonical check $S < \ell, y < p$) |
| [`std/net.kn`](std/net.kn) | 383 | Linear `(Res Socket)`, IPv4/loopback, TCP (`tcp_*`), UDP (`udp_bind_*`, `udp_local_port`, `udp_send_to`, `udp_recv_from`, `udp_close`), `net_set_timeout_ms`, non-blocking I/O (`tcp_recv_nb`/`tcp_send_nb`/`tcp_accept_nb`, `NbIo`) and a linear `PollSet` over `poll(2)` for single-threaded event loops ([`examples/poll_echo_server.kn`](examples/poll_echo_server.kn)) |
| [`std/http.kn`](std/http.kn) | 1,196 | Linear `HttpHeaders`, `HttpRequest`, `HttpResponse`, `(Res HttpRequest)`/`(Res HttpResponse)`, HTTP/1.1 parser/serializer (`Content-Length` and `Transfer-Encoding: chunked`) and client/server helpers (`http_get_str`, `http_post_json_str`) |
| [`std/dns.kn`](std/dns.kn) | 648 | RFC 1035 codec with compression pointers (jump limit against loops), linear `DnsMessage` and UDP `A` resolver (`dns_query_udp_a`) |
| [`std/tls.kn`](std/tls.kn) | 2,241 | RFC 8446 TLS 1.3: HKDF key schedule, AEAD record layer (`0x1301` AES-128-GCM and `0x1303` ChaCha20-Poly1305), linear client/server handshake; the client pins an Ed25519 key or validates the server chain (RSA-PSS, ECDSA, Ed25519 `CertificateVerify`), the server sends a full chain |
| [`std/deflate.kn`](std/deflate.kn) | 1,193 | *Zero-stdio / zero-POSIX*: RFC 1951 DEFLATE both ways (inflate with an output limit; LZ77 + hash chains, stored/fixed/dynamic blocks), RFC 1950 zlib, RFC 1952 gzip, Adler-32/CRC-32 |
| [`std/regex.kn`](std/regex.kn) | 935 | *Zero-stdio / zero-POSIX*: regular expressions on a Pike VM (Thompson NFA, linear time, no backtracking): classes, anchors, `\b`, groups and captures, greedy/lazy/counted quantifiers, `(?i)`, find/count/replace |
| [`std/bignum.kn`](std/bignum.kn) | 349 | *Zero-stdio / zero-POSIX*: fixed-width big integers, Montgomery arithmetic (`BnMont linear`), modular exponentiation |
| [`std/rsa.kn`](std/rsa.kn) | 303 | RSA public keys, RSASSA-PKCS1-v1_5 and RSASSA-PSS verification (SHA-256/384/512) |
| [`std/ecdsa.kn`](std/ecdsa.kn) | 395 | *Zero-stdio / zero-POSIX*: ECDSA verification on P-256 and P-384 |
| [`std/x509.kn`](std/x509.kn) | 1,292 | PEM, DER, X.509 v3 parsing, linear `CertPool` and RFC 5280 chain validation (validity, signatures, basicConstraints/pathLen, key usage, serverAuth EKU, DNS/IPv4 SAN with wildcards, dNSName nameConstraints, critical extensions; 15 `X509Status` codes), Ed25519 certificate builder |
| [`std/https.kn`](std/https.kn) | 375 | HTTPS client (`https_get`/`https_get_system`/`https_request`: verified TLS 1.3, SNI, gzip/deflate bodies, PEM roots or the system bundle via `$SSL_CERT_FILE`) and server (`https_serve_once` with a `Fn` handler) |
| [`std/env.kn`](std/env.kn) | 137 | Environment variables (`env_get`, `env_get_u32`, `env_get_bool`, defaults) and signals as pollable flags (`sig_watch_shutdown`, `sig_shutdown_requested`, `sig_take`) for long-running services |
| [`std/ws.kn`](std/ws.kn) | 736 | WebSockets (RFC 6455): handshake, frame codec (text/binary/ping/pong/close, masking, 7/16/64-bit lengths, fragmentation, UTF-8), linear `WsConn`/`WsEvent`, blocking `ws_recv` and event-loop `ws_feed`/`ws_next` |
| [`std/time.kn`](std/time.kn) | 282 | Unix/monotonic clock (`time_unix_sec`, `time_mono_ms`, `time_elapsed_ms`), leap years, Gregorian calendar and ISO-8601 UTC formatting/parsing (`U32` 1970–2106) |
| [`std/pager.kn`](std/pager.kn) | 807 | Linear store of fixed 4096 B pages, 256-entry table CRC32 IEEE 802.3, WAL (`-wal`), `SyncFull`/`SyncNormal`, auto-checkpoint, bounded zero-copy page cache, `begin`/`commit`/`rollback`, crash recovery and `checkpoint` |
| [`std/db.kn`](std/db.kn) | 4,277 | Persistent KV engine and SQL engine (`CREATE/DROP TABLE`, `CREATE/DROP INDEX`, `PRAGMA`, `PRIMARY KEY`, `INSERT`, `SELECT`, `WHERE`, `ORDER BY`, `LIMIT`/`OFFSET`, `COUNT(*)`, `UPDATE`, `DELETE`, transactions) with automatic PK & secondary in-memory indexes, zero-copy cached reads, and in-place `UPDATE` |

v5 was checked against real servers: `https_get` with the macOS system roots fetched (and gunzipped) the home pages of google.com, github.com, cloudflare.com, letsencrypt.org, wikipedia.org, amazon.com, microsoft.com, example.com, api.github.com and httpbin.org/gzip, all with `X509Ok` chains (RSA and ECDSA roots and intermediates, RSA-PSS and ECDSA `CertificateVerify`), and under ASan+UBSan.

v6 adds what a long-running network service needs: `poll(2)` event loops over non-blocking linear sockets, environment variables and signals as pollable flags, system CA bundles (`$SSL_CERT_FILE`, verified live against `api.steampowered.com`, `www.google.com` and `www.cloudflare.com` with `KERNITE_LIVE=1 tests/run_tests.sh`) and RFC 6455 WebSockets. The design is in [`std/PLAN-SERVER.md`](std/PLAN-SERVER.md); possible next steps are listed under **v7** in [`std/README.md`](std/README.md).

## Usage and Bootstrap

Only a C99 compiler is required (`cc`, `gcc`, `clang`, `zig cc`):

```sh
# Full bootstrap from the C99 seed:
#   bootstrap/kernc.c -> build/stage0 -> stage1 -> stage2
#   Checks stage1.c == stage2.c == bootstrap/kernc.c and runs tests/run_tests.sh
./bootstrap.sh

# Direct use of the generated compiler (build/stage2)
./build/stage2 check examples/proofs.kn
./build/stage2 check --json examples/proofs.kn   # machine-readable diagnostics
./build/stage2 explain E0601                      # what an error code means and how to fix it
./build/stage2 sig std/str.kn                    # declarations with parameter modes, bodies omitted
./build/stage2 doc std/map.kn strmap_            # same, filtered by name prefix, with doc comments
./build/stage2 build examples/set_pixel.kn -o set_pixel.c
./build/stage2 lsp                                # Language Server on stdin/stdout, for editors
cc -std=c99 -Wall -Werror -pedantic set_pixel.c -o set_pixel && ./set_pixel; echo $?   # 7

# Run only the test suite manually against a kernc binary
./tests/run_tests.sh ./build/stage2
```

*Note: programs that use `F64` math primitives emit `#include <math.h>` (link with `-lm` on Linux glibc), and programs that use threads or channels emit `#include <pthread.h>` (link with `-lpthread`). Programs that do not use them emit neither header.*

### Updating the seed (`bootstrap/kernc.c`) after changing `selfhost/*.kn`

When you edit the compiler in `selfhost/*.kn`, `stage1.c` will reflect the changes relative to the previous seed. To stabilize the new fixed point and update `bootstrap/kernc.c` (see also [`bootstrap/README.md`](bootstrap/README.md)):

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

## Examples and Tests

| File / Suite | What it shows | Result |
|---|---|---|
| `examples/proofs.kn` | `plus_zero`, `plus_succ`, `add_comm`, `add_assoc` by induction; `append : Vec n a → Vec m a → Vec (add n m) a`; total `head` on `Vec (S n) a`; `append_nil` with `subst` along `plus_zero`; equalities by computation (`refl`). Generates no C. | `ok` (0 symbols in C) |
| `examples/vec_append.kn` | Runtime arrays with the length in the type (`Array (add n m) U32`), `Fin` indices with `fin_weaken`/`fin_shift`, no heap. | exit `27` |
| `examples/uart_driver.kn` | UART driver as a `struct linear`: `setf` consumes the handle and is compiled *in place*, `inout` → `Uart* restrict`, `consume` closes the resource. | exit `8` |
| `examples/set_pixel.kn` | Example 1 from the PDF: `n` and `h_ok : Lt idx n` (multiplicity `0`) disappear; C identical to the PDF. | exit `7` |
| `tests/fail/*.kn` | 25 negative programs (linearity, variable and field aliasing, `DynBuf`/`File` leaks, use-after-free, non-exhaustive `match`, indices without proof, non-termination, etc.). | 25/25 rejected by `stage2` |
| `examples/logic.kn` | User inductives (`And`, `Or`, `True`, `False`, `Exists`, `List`), commutativity of `And`/`Or`, ex falso, proof irrelevance by `refl`, impredicative `Prop`, `len (app xs ys) = len xs + len ys` with implicit arguments, `(Type 1)`. Generates no C. | `ok` (0 symbols in C) |
| `tests/unit/*.kn` | Native unit tests run with `kernc test`: `std_str_test.kn` (9), `ints_test.kn`, `generics_test.kn` (8), `fn_test.kn` (9), `deflate_test.kn` (12), `regex_test.kn` (14), `pki_test.kn` (20), `https_test.kn` (9), `poll_test.kn` (6), `env_test.kn` (9), `ws_test.kn` (10), `db_opt_test.kn` (3: `SyncNormal`, auto-checkpoint, page cache, `CREATE/DROP INDEX`, `PRAGMA`, in-place `UPDATE`) `f64_test.kn` (4: IEEE 754 `F64` literals, arithmetic/math, NaN/Inf, bitcasts, total `cast`/`fits`, formatting/parsing, containers) and `thread_test.kn` (10: `thread_spawn`/`thread_join`, `thread_scope` zero-copy read borrows, bounded SPSC/MPSC/linear-bytes pipelines, try ops & linear rejection, `par_reduce_*`, `ThreadPool`, `ComputePool`, `SO_REUSEPORT`). | all ok |
| `tests/run_tests.sh` | Full shell suite (**69/69 test groups**): 19 base groups + 21 `std/` groups + `runtime_safety` (total arithmetic, `str_get`, and trapping `DynBuf` access) + `diagnostics` (several errors per run, codes, `--json`, import paths, `explain`) + `agent_tooling` (`kernc sig`/`doc`, the AGENTS.md example) + `auto_anf` (nested calls flattened, error positions inside them) + `try_and_break_in_match` (`try` propagation with cleanup; `break` inside a `match` inside a loop) + `regularity` (primitives take `(read p)`/`(inout p)`; `add`/`ltb` runtime hints) + `fmt` (canonical layout, idempotence, `--check`/`-w`, the repository is canonical) + `kernc_test` (generated runner, exit codes, `tests/unit/`, rejected files) + `mcp_server` (MCP stdio smoke test of every tool; skipped without `python3`) + `int_widths` (`tests/unit/ints_test.kn`: every integer width and op family, 64-bit/hex literals, `cast`/`fits`, total division/shifts, range errors) + `generics` (`tests/unit/generics_test.kn`: monomorphized `(Opt T)`/`(Res T E)`/`(Pair A B)`, inference from fields and expected types, `try`, linear instances; recursion/arity/bare-name/linearity errors) + `nat_soundness` (O(1) numerals up to 2^64-2 in proofs, `add` beyond 32 bits, wrong big equalities rejected, runtime `Nat` overflow traps through a user `KN_TRAP`, freestanding build without `abort`) + `first_class_fns` (`tests/unit/fn_test.kn`, the emitted function pointer typedefs, mismatched/arity/aliasing/erased/`main` errors, a leaked linear closure, `Fn` in the logic) + `lsp` (a scripted `kernc lsp` session: initialize, diagnostics on open/change/close, hover, definition into an import and an enum variant, formatting, UTF-16 and UTF-8 columns, framing; unknown fns nested in `return`/`assign` are named) + `logic` (`examples/logic.kn` erased completely; about 25 negatives: `Type : Type`, universe of a `Pi` and of inductive fields, positivity, non-uniform parameters, large elimination of `Or`/`Exists`, coverage, termination, unsolved/misplaced implicits, inductives at runtime) + the v5 `std/` suites `std_deflate`, `std_regex`, `std_pki` (bignum, RSA PKCS#1/PSS and ECDSA vectors from Python `cryptography`, base64/PEM/DER, an RSA-root/ECDSA-leaf chain and Ed25519 chains for every `X509Status` rejection), `std_https` (URL parsing, framing, body decoding, an in-process loopback HTTPS exchange with chain validation, wrong host and unknown root rejected) and `std_https_serve` (two processes: `https_serve_once` with a `Fn` handler and `https_get` with a PEM root) (zero-runtime `std_result`, `std_str`, `std_map`, `std_json`, `std_io`, `std_fs`, `std_crypto`, `std_all` combining all **28 modules** in a diamond, **35/35** linearity negatives including `Socket`/`Http*`/`Pager`/`Db`/`DbResult`/`DnsMessage`/`Tls*`/`PollSet` and `DynBuf`s of linear elements, `std_crypto_v2`, `std_net_tcp`, `std_http`, `std_time`, `std_pager_wal`, `std_db_sql`, `std_sha512`, `std_aes_gcm`, `std_curve25519`, `std_net_udp_dns`, `std_tls_vectors` and `std_tls_handshake`) + the v6 groups `std_net_poll` (`tests/unit/poll_test.kn`), `poll_echo_server_example`, `std_env` and `std_ws` (`tests/unit/ws_test.kn`: SHA-1/Base64 vectors, RFC 6455 frames and a loopback session) + `std_db_opt` (`tests/unit/db_opt_test.kn`: `SyncNormal`, auto-checkpoint, page cache, `PRAGMA`, in-place `UPDATE`, `CREATE/DROP INDEX`, `AND`/`OR` index scans, rollback) + `f64_native` (`tests/unit/f64_test.kn`: IEEE 754 `F64` literals, arithmetic/math, NaN/Inf, bitcasts, saturating `cast`/`fits`, format/parse, containers) + the v0.8.0 verified multithreading groups `thread_safety_negatives` (18/18 compile-time concurrency rejections), `std_thread_chan` (`tests/unit/thread_test.kn`, 10/10 tests verified under **TSan**, **ASan+UBSan** and `leaks --atExit`) and `parallel_bench_example` (`examples/parallel_bench.kn`) + an opt-in live HTTPS group (`KERNITE_LIVE=1`). Verified with `-std=c99 -Wall -Werror -pedantic -O2`, **ASan+UBSan** (`69/69`), **TSan** (`0 data races`) and `leaks --atExit` (`0 leaks`). | 69/69 OK |

## The language

Top-level forms:

```lisp
(import "module.kn")                                   ; module inclusion (normalized and deduplicated)
(def name (params (q x T) ...) (ret T) expr)            ; logical/total, σ=0: always erased
(theorem name (params ...) (ret T) expr)                ; synonym for def
(inductive Name (params (0 P T) ...) (ret Prop|Type|(Type n)) (ctor (field T) ...) ...) ; logical inductive (erased)
(struct Name [linear] (field T) ...)                    ; value struct (or linear if it holds linear resources)
(enum Name [linear] (Variant T1 T2 ...) ...)            ; sum type (tagged union in C99)
(enum (Opt T) (Some T) (None))                          ; generic enum/struct: (Name P ...), monomorphized per use
(c_include "<header.h>")                                ; conditional C include
(extern name (params (q x T) ...) (ret T))              ; minimal FFI to C99 functions
(fn name (params (q x T) ...) (ret T) (body stmt...))   ; runtime, σ=1 (supports mutual recursion)
```

Parameters carry `q ∈ {0, 1, w, inout, read, imp}`. The `inout` and `read` modes are only allowed in `fn` and `extern`; `imp` (implicit, erased) only as leading parameters of `def`/`theorem` and in `Pi`.

**Logical types and expressions** (`def`/`theorem` and `0` arguments): `Type Nat Z (S n) U8 U16 U32 U64 I32 I64 F64 Bool Unit Str File Socket (DynBuf T) (Handle T) (ScopedHandle T) (Sender T) (Receiver T)`, `(Pi (q x A) B)`, `(-> A B)`, `(Eq A x y)`, `refl`, `(Vec n A)`, `nil`, `(cons h t)`, `(Fin n)`, `(Array n A)`, `(lam (x ...) e)`, `(match x (Z e) ((S k) e))`, `(match xs (nil e) ((cons k h t) e))`, `(cong f p)`, `(sym p)`, `(trans p q)`, `(subst (lam (z) P) p e)`, `(the T e)`, application `(f a b)`, explicit application `(@ f a b)`, `Prop`, `(Type n)` and user `inductive` types. The prelude defines `add`, `ltb` and `Lt a b := Eq Nat (ltb a b) 1` (a `Prop`).

**Logic: universes, `Prop`, inductives and implicit arguments** ([`examples/logic.kn`](examples/logic.kn)).
* **Universes.** `Type` is `(Type 0)`, and `(Type n) : (Type n+1)` for `n` up to 999; `Prop : Type`. There is no `Type : Type`: `(the Type Type)` is rejected (E0504, "universe level too small"), so Girard's paradox cannot be written. A `Pi`/`->` lives in the largest universe of its domain and codomain, except that a `Pi` whose codomain is a `Prop` is itself a `Prop` (impredicative `Prop`: `(Pi (0 P Prop) (-> P P))` is a `Prop`). Universes are cumulative: `Prop ≤ (Type 0) ≤ (Type 1) ≤ ...`, so a type of a lower universe is accepted where a higher one is expected. `Nat`, `Bool`, `Unit`, the integers, `Vec`, `Array` and the runtime types are in `Type`; `(Eq A x y)` is a `Prop`; `(Vec n A)`/`(Array n A)` take the universe of `A`.
* **Proof irrelevance with a basis.** Whenever a term is checked against a type whose sort is `Prop`, the checker marks it as a proof; conversion treats any two proofs of the same proposition as equal. It is a rule of the type theory (definitional proof irrelevance for `Prop`), not special cases in `cong`/`sym`/`trans`: `(theorem t (params (0 p (And A B)) (0 q (And A B))) (ret (Eq (And A B) p q)) refl)` checks, and so does the same for two proofs of an `Eq`.
* **User inductives.** `(inductive Name (params (0 P T) ...) (ret S) (ctor (field T) ...) ...)` declares a type former `Name` and its constructors for the logic (`def`/`theorem` only; they are erased and generate no C, and using one in a `fn` is an E0603 error). `S` is `Prop`, `Type` or `(Type n)`. Parameters use mode `0` and are uniform (every recursive occurrence is `(Name P ...)` with the same parameters). The checker enforces **strict positivity** (`Name` may not appear to the left of an arrow in a field type, nor as an argument of another type), the **universe rule** (each field type must live in `S`, or anywhere if `S` is `Prop`), and the **Prop elimination rule**: a `match` on a proof of an inductive `Prop` may produce something that is not a `Prop` only if the inductive is a subsingleton (at most one constructor whose fields are all `Prop`s, like `And`, `True` or `False`); otherwise (`Or`, `Exists`) it may only prove a `Prop`. These rules report E0504. Constructors take the parameters as implicit arguments: `(conj x y)`, `(lcons 1 lnil)`, `(ex_intro Z refl)`. `(match p ((conj x y) ...))` must cover every constructor (E0503) and recursion on a recursive field is structural (E0502). An inductive without constructors (`False`) is eliminated by `(match f)`.
* **Implicit arguments.** A parameter `(imp A Type)` is erased and omitted at call sites; the checker creates a metavariable for it and solves it by first-order unification against the types of the explicit arguments and the expected type: `(id 5)` solves `A := Nat`, `(and_comm p)` solves `A` and `B` from the type of `p`. `imp` parameters must come first and are allowed only in `def`/`theorem`/`Pi`. If a metavariable is left unsolved the error names it (E0402, "cannot infer the implicit argument 'A' of 'f'"); then pass all arguments explicitly with `(@ f A x)`.

**`fn` statements and expressions.** The checker works on A-Normal Form, but you do not have to write it: in `let`, `return`, `var`, `assign`, `set!`, call statements and the heads of `if`, `while` and `match`, each nested call is bound to a fresh temporary just before the statement, left to right (`(let (w y) (mul32 (add32 x 1) 2))`). A `while` condition that is a call is re-evaluated on every iteration (`(while true (let ...) (if t (then) (else (break))) ...)`). Arguments to `read`/`inout`/erased parameters and compound arguments that are not calls are not flattened (E0701). Type and linearity errors inside a nested call point at that call and print it (`type mismatch in '(add32 2 3)'`, `Linear variable '(dbuf_new U8 3)' ... is never consumed`). The binder `(let (~ x) e)` takes multiplicity `1` if the value is linear and `w` otherwise.
* Bindings and MVS mutation: `(let (q x [T]) e)` (`q` is `0`, `1`, `w` or `~`), `(unpack x (v1 v2 ...))` (destructures and consumes a linear struct), `(local buf (Array N T) init)`, `(var x T init)`, `(assign x v)`, `(set! place f v)`, `(consume x)`, `(arr_set xs i v [proof])`.
* Places and borrows: variables `x` or field paths `(field place f)` in `(read p)`, `(inout p)`, `(get p f)`, `(set! p f v)` and `dbuf_*`/`io_*`/`net_*` operations. Primitives accept a bare place or the same `(read p)`/`(inout p)` wrapper that user fns require, so the user-fn style works everywhere. Two distinct fields of the same struct (`(field st a)` and `(field st b)`) are disjoint under the Law of Exclusivity.
* Error propagation: `(try x e [cleanup...])`. `e` must be a two-variant enum, success first and failure second (`(Res U32)`, `(Opt U8)`, `(Res Db)`, `ResUnit`, ...). On success, `x` is bound to the payload and the rest of the block runs. On failure, the cleanup statements run and the fn returns the second variant of its own return type with the failure payload. It is lowered to a `match` whose success arm holds the rest of the block, so linearity is checked as usual: linear values alive at the `try` must be freed in the cleanup.
* Control flow: `(if c (then ...) [(else ...)])` (the `else` is optional), `(if_lt (h i n) (then ...) (else ...))`, `(match x ((V a b) ...) (_ ...))` (exhaustive over `enum`, linear if the enum is linear), `(for (i n) ...)` (`i : Fin n`), `(while cond ...)`, `(break)`, `(continue)`, `(return [x])` (allowed anywhere, with linear consumption checked). A `match` compiles to a C `switch`, so a `break` inside a `match` arm inside a loop is emitted as `goto kn_brk_N` to the end of the loop (before this fix it only left the `switch`).
* Native IEEE 754 `F64` (`double` in C99): float literals (`3.14`, `-0.5`, `1_000.5`, `2.5e-3`), arithmetic and `<math.h>` ops (`addf64`/`subf64`/`mulf64`/`divf64`/`negf64`/`modf64`/`minf64`/`maxf64`/`powf64`/`atan2f64`/`absf64`/`sqrtf64`/`floorf64`/`ceilf64`/`roundf64`/`truncf64`/`sinf64`/`cosf64`/`expf64`/`logf64`), IEEE 754 comparisons & classification (`eqf64`/`nef64`/`ltf64`/`lef64`/`gtf64`/`gef64`/`f64_is_nan`/`f64_is_inf`/`f64_is_finite`), UB-free bitcasts (`f64_to_bits`/`f64_from_bits`), total saturating `(cast T x)` / `(fits T x)` conversions with `U8`..`I64`/`Nat`/`Fin` (plus `sint_to_f64`/`f64_to_sint`), and buffer formatting/parsing (`f64_to_buf`, `f64_to_buf_fixed`, `f64_parse_ok`, `f64_parse`). Headers (`<math.h>`, `<stdio.h>`, `<stdlib.h>`, `<string.h>`) and inline helpers are emitted only when used.
* **Verified multithreading & linear channels (v0.8.0)**: zero data races, zero use-after-move, zero leaks, and no `Arc<Mutex<T>>` on hot paths, enforced statically by QTT + MVS and compiled to strict C99 + POSIX `pthread` (headers emitted only when used):
  * **Linear thread handles**: `(thread_spawn f args...) -> (Handle R)` consumes `1`-mode arguments linearly (E0601 on use-after-spawn), forbids `read`/`inout` borrows on unscoped threads (E0602), and returns a linear `(Handle R)` that must be consumed by `(thread_join h) -> R` (E0601 on handle leak).
  * **Structured concurrency with zero-copy read borrows**: `(thread_scope [((read x) ...)] body...)` freezes outer places as read-only for the entire scope (rejecting mutation, move or `dbuf_free` with E0602), allows `(scope_spawn f (read x) ...)` to share immutable pointers across threads with zero copies and zero atomic refcounts, returns a non-escaping linear `(ScopedHandle R)` (cannot appear in `fn` signatures, channels or outer buffers; no `return`/`break`/`continue` out of `thread_scope`), and enforces joining all children before exiting and unfreezing.
  * **Linear bounded channels**: `(chan_new T cap) -> (ChanPair T)` splits into linear `(Sender T)` and `(Receiver T)` over a bounded ring buffer (`chan_send`, `chan_try_send`, `chan_recv`, `chan_try_recv`, `chan_sender_clone`, `chan_receiver_clone`, `chan_sender_close`, `chan_receiver_close`, `chan_len`, `chan_cap`). Sending consumes `T` linearly (`1`); on closed/full channels ownership of `T` is returned via `(ChanRejected T)` / `(TrySendFull T)` / `(TrySendClosed T)` so linear values never leak.
  * **Standard library & share-nothing servers**: [`std/thread.kn`](std/thread.kn) (`cpu_count`, `sleep_ms`, `par_reduce_*`, linear `ThreadPool` and `ComputePool`), [`std/chan.kn`](std/chan.kn) (typed `U32`/`U64`/linear-bytes channel helpers), `SO_REUSEPORT` (`tcp_listen_reuseport_*` in [`std/net.kn`](std/net.kn)), and [`examples/parallel_bench.kn`](examples/parallel_bench.kn).
* Integers: `U8`, `U16`, `U32`, `U64` (unsigned) and `I32`, `I64` (two's complement), emitted as `uint8_t` ... `int64_t`. Each has the same family of operations named op + width suffix (`8 16 32 64 i32 i64`): `add sub mul div mod and or xor shl shr` (`T T -> T`), `lt le gt ge eq ne` (`T T -> Bool`) and `ovf_add ovf_sub ovf_mul` (`T T -> Bool`, the exact result does not fit). All are total and UB-free in C: wrapping arithmetic, `div x 0 = 0`, `mod x 0 = x`, `div MIN -1 = MIN`, shifts by the width or more give `0`; `U8`/`U16` compute in `uint32_t`, signed operations go through small `static inline` helpers (`kn_add_i32`, ...) emitted only when used; a literal right operand that is already in range drops the guard. Conversions are explicit: `(cast T x)` wraps modulo 2^width (sources: any integer, `Nat`, `Fin`), `(fits T x)` tells whether `x` is exactly representable in `T` and emits only the comparisons that can fail. Literals are decimal or `0x` hex with optional `_` separators and a leading `-`, up to 64 bits; the expected type decides their type (an untyped literal is `U32`) and out-of-range literals are rejected at compile time. `struct`/`enum` fields, `var`s, `DynBuf` elements and parameters may have any integer type.
* Generic types: `(struct (Pair A B) (a A) (b B))` and `(enum (Opt T) (Some T) (None))` declare templates; each use with concrete type arguments, `(Opt U32)`, `(Pair U8 (Opt U32))`, `(Res File)`, declares one concrete type (C name `Opt_U32_`, `Pair_U8__Opt_U32__`) the first time it is seen, by checking the template's fields with the parameters substituted. An instance is linear if the template says `linear` or if a field turns out linear (`(Res File)` is linear, `(Res U32)` is not). Variant names of a template are shared by its instances (`Some`, `None`); the instance is chosen by the expected type (a `let`/`var` annotation, the parameter type of a user fn argument, the fn's return type, the element type of `dbuf_push`, the scrutinee of a `match`) or, failing that, inferred from the constructor's arguments whose declared field type is exactly a parameter (`(Some 5)` is `(Opt U32)`, `(Some x)` takes the type of `x`). Untyped literals, including `'c'` byte literals, are `U32`, so write `(let (w o (Opt U8)) (Some 'k'))`. When nothing determines a parameter (`(let (w x) None)`) the error says which one and how to annotate it (E0402). A template that would contain itself by value (`(enum (List T) (Cons T (List T)) (Nil))`) is rejected when instantiated (E0801): values are stored inline and there are no pointers. Type parameters are only allowed in `struct`/`enum` templates: there are no generic `fn`s, so helpers stay per type (`opt_u32_is_some`).
* First-class fns and closures: `(Fn (T1 (read T2) (inout T3)) R)` is the type of a pointer to a top-level fn, written with the same parameter modes as a `fn` (a bare `T` is by value; a linear `T` is moved). The name of a `fn` is a value of that type (`(let (w f) inc)`, `(apply_twice inc 5)`, a struct field, `(Some inc)`), and a local, parameter or `var` of `Fn` type is called like a fn, `(f x)`, with the same modes, borrow exclusivity, linearity and type checks as a direct call. In C a `Fn` is a function pointer typedef named after its signature (`typedef uint32_t (*KnFn_mAcc_vuint32_t__uint32_t)(Acc*, uint32_t);`), so there is no allocation, trampoline or runtime. A `Fn` has no environment and is copyable. A **closure** is a struct that carries its environment explicitly next to a `Fn` that receives it first: `(struct (Clo E) (env E) (code (Fn ((inout E) U32) U32)))`, called as `(code (inout (field cl env)) x)` after `(let (w code) (get cl code))`. The mode of the environment parameter says what kind of closure it is: `(read E)` pure, `(inout E)` stateful, `E` by value one-shot (consumes it). A linear environment (a `DynBuf`, a `File`, a linear struct) makes the closure struct linear, so the checker proves it is freed exactly once (`(unpack cl (env code))`). A `fn` with erased (`0`) or `Array` parameters, and `main`, cannot be used as a value. The logic cannot apply a `Fn` or build one with `lam`. See [`tests/unit/fn_test.kn`](tests/unit/fn_test.kn).

  *Why not implicit closures.* A `lam` that captures variables needs a hidden environment, which has to live somewhere (heap, arena or a stack frame that may die first) and has a multiplicity of its own: capturing a linear value makes the closure linear, capturing a borrow ties it to a lifetime. Kernite has no GC, no RC and no lifetimes, and its QTT checker counts uses of named variables. An explicit environment keeps the closure an ordinary value. Its linearity, its borrows (`read`/`inout`) and its C layout (a struct plus a function pointer) are checked and emitted by rules that already exist, the cost is visible in the source, and the C stays readable. The price is one struct per closure shape and passing the environment by hand, which is a few tokens for an agent and no new concepts.
* Other operators: `notb andb orb`, `nat_add`, `fin_weaken`, `fin_shift`, `fin_to_u32`, `fin_to_nat`, `nat_to_u32`, `u32_to_nat`, `u8_to_u32`, `u32_to_u8`.
* Strings (`Str`): `"..."` literals with escapes and `'c'` (byte literal); `str_len`, `str_get`, `str_eq` (no heap or runtime).
* Linear dynamic buffers (`(DynBuf T)`): `dbuf_new`, `dbuf_free` (mandatory linear consumption), `dbuf_len`, `dbuf_get`, `dbuf_set`, `dbuf_push`, `dbuf_pop`, `dbuf_clear`, `dbuf_trunc`, `dbuf_take` (swap-remove). `T` may itself be linear (`(DynBuf Socket)`, `(DynBuf Conn)`): then `push`/`pop`/`take` move, `get`/`set`/`clear`/`trunc` are rejected at compile time and `dbuf_free` traps on a non-empty buffer. `#include <stdlib.h>` is only emitted if the program uses `DynBuf`, `File` or `Socket`.
* Linear I/O, random access, entropy and clocks: `io_open_read`, `io_open_write`, `io_open_append`, `io_open_rw`, `io_is_valid`, `io_read_byte`, `io_read_stdin_byte`, `io_read_buf`, `io_write_buf`, `io_seek`, `io_file_size`, `io_fsync`, `io_truncate`, `io_remove`, `io_close` (mandatory linear consumption), `io_print_stdout`, `io_print_stderr`, `io_flush_stdout`, `io_flush_stderr`, `io_argc`, `io_argv`, `io_random_bytes`, `time_now_unix_sec`, `time_now_mono_ms`. Each C99 helper and header (`<stdio.h>`, `<time.h>`, `<unistd.h>`, `_POSIX_C_SOURCE`) is only emitted if its primitives are used.
* Minimal linear TCP/UDP networking (`Socket`): `net_tcp_listen`, `net_tcp_connect`, `net_tcp_accept`, `net_udp_bind`, `net_udp_send_to`, `net_udp_recv_from`, `net_set_recv_timeout`, `net_set_nonblocking`, `net_fd`, `net_poll` (`poll(2)` over parallel `(DynBuf U32)`s of fds and event masks), `net_send_some`, `net_is_valid`, `net_local_port`, `net_send_buf`, `net_recv_buf` (`0xFFFFFFFE` = would block), `net_close` (mandatory linear consumption). `net_tcp_accept` always returns a blocking socket, even from a non-blocking listener. Service primitives: `os_getenv`, `os_signal_watch`/`os_signal_pending`/`os_signal_take`/`os_signal_raise` (a `sigaction` handler only sets a `volatile sig_atomic_t` mask; `SIGPIPE` can be ignored, and `send` uses `MSG_NOSIGNAL` where available). `#define _POSIX_C_SOURCE 200112L` and POSIX socket headers (including `<sys/time.h>`) are only emitted if `Socket` is used.

**Runtime safety (no UB outside proofs).** Every primitive that could hit undefined behaviour in C is either total or traps:
* `div32 x 0 = 0`, `mod32 x 0 = x`, and `shl32`/`shr32` by 32 or more give `0`. The guard is a single inline ternary and is elided when the right operand is a literal that is already in range (for example `(div32 x 4)` stays `x / 4u`).
* `str_get s i` returns `0` when `i >= str_len s` (zero runtime: no `<stdlib.h>`).
* `dbuf_get`, `dbuf_set` and `dbuf_trunc` past the length, and `dbuf_pop` on an empty buffer, call `KN_TRAP()`. So does an allocation failure or size overflow in `dbuf_new`/`dbuf_push`. `KN_TRAP()` defaults to `abort()`; define it before the include (for example `-DKN_TRAP()=my_panic()`) to route traps to a firmware handler. The handler must not return.
* A runtime `Nat` is a `uint32_t`. `nat_add` and `fin_shift` (the only primitives that build a larger `Nat`) call `KN_TRAP()` when the sum does not fit in 32 bits, through a `static inline kn_nat_add` helper that is emitted only when used. A program that needs no other runtime keeps `<stdlib.h>` inside the `#ifndef KN_TRAP` guard, so a freestanding build that defines `KN_TRAP` pulls in no libc header. In types and proofs a `Nat` literal is a compact numeral (O(1) to build, compare and print) up to 2^64-2, and the prelude `add`/`ltb` compute closed numerals directly; a sum that would reach 2^64-1 stays a stuck term (sound, never wrong, just not reduced).
* `Array` indexing still needs a static `Lt`/`Fin` proof and has no runtime check.

**Diagnostics.** `kernc check`/`build` report every broken fn body in one run (up to 20), not only the first error. Parse errors, imports and top-level declarations still stop at the first error, to avoid cascades. Each diagnostic has a stable code, a range and a hint:

```text
multi.kn:3:16: error[E0301]: wrong number of arguments to 'add32': expected 2, found 1
  in fn 'f'
  hint: `kernc sig <file> <name>` prints the expected parameters
multi.kn:8:16: error[E0201]: unknown function or operation 'ad32'; did you mean 'add32'?
  in fn 'g'
  hint: check the spelling; `kernc sig <file>` lists every fn with its parameter modes
2 errors
```

* The position names the file the error is in. An error inside an imported module points into that module, not into the main file.
* A failed `(import ...)` lists the paths it tried.
* `--json` prints one object: `{"version": 1, "ok": false, "file": ..., "error_count": N, "diagnostics": [...]}`. Each diagnostic carries `code`, `severity`, `file`, `range.start`/`range.end` (`line`, `col`), `title`, `message`, `expected`, `found` (for arity and type mismatches, else `null`) and `hint`. On failure it goes to stderr with exit code 1. `check --json` on success prints `{"ok": true, ...}` to stdout.
* `kernc explain <CODE>` prints the title and the usual fix for one code; `kernc explain all` lists them all.

The codes are E0001 syntax, E0002 malformed form, E0101 import, E0201 unknown name, E0202 duplicate definition, E0301 argument count, E0401 type mismatch, E0402 cannot infer, E0501 proof, E0502 termination, E0503 match coverage, E0504 logic rule (universe level, positivity, Prop elimination), E0601 linearity, E0602 borrow conflict, E0603 erased value at runtime, E0701 compound argument that is not a call (not flattened), E0702 control flow and E0801 other declaration or typing rules.

One file reached through two different paths (for example a symlink, or `std/x.kn` from two directories) is imported once. Deduplication is by content as well as by normalized path.

**Agent tooling.** [`AGENTS.md`](AGENTS.md) is a compact guide for AI agents: the rules behind most compile errors, the primitive table with modes and return types, and the workflow. [`llms.txt`](llms.txt) indexes the docs.

* `kernc sig <file> [prefix]` lists every `fn`, `def`, `theorem`, `struct`, `enum` and `extern` of a file and of everything it imports. Bodies are omitted and the output is grouped by file. It reads only the source, so it also works on files that do not type-check.
* `kernc doc` adds the `;` comment block directly above each declaration.
* `kernc test <file> [-o runner.c]` emits a test runner: every top-level `(fn test_x (params) (ret Bool) ...)` of the file runs in source order, printing `test_x ... ok` or `... FAIL` and then `N passed, M failed`; the program exits 1 if a test failed, and a trap stops it right after the name of the test that caused it. The file must not define `main`; imported modules' tests are not run. `kernc` itself never calls a C compiler, so the runner is compiled like any `build` output (`cc -std=c99 t.c -o t && ./t`). Example: [`tests/unit/std_str_test.kn`](tests/unit/std_str_test.kn).
* `kernc fmt [--check | -w] <file>...` makes the layout canonical. Line breaks are kept; each line is indented two spaces per list still open at its start, tokens are separated by one space (none after `(` or before `)`), trailing whitespace goes and blank-line runs collapse to one. Strings, chars and comments are copied byte for byte. A file that does not parse is rejected, and the result is re-parsed and compared with the original forms before anything is printed or written. `--check` lists the files that would change and exits 1; `-w` rewrites them. All of `selfhost/`, `std/` and `examples/` is in this format (the test suite checks it), and formatting `selfhost/` left the generated seed byte-identical.
* **Language server**: `kernc lsp` speaks the Language Server Protocol (JSON-RPC over stdin/stdout, `Content-Length` framing) and is written in Kernite inside the compiler (`selfhost/lsp.kn`), so it reuses the real checker and formatter instead of duplicating them. It offers diagnostics (the `check --json` diagnostics with their codes and hints, published on every open/change/save; an error inside an imported file is shown at the top of the document, prefixed with `file:line:col`), hover (the declaration under the cursor as `kernc doc` prints it: doc comment plus signature without body), go to definition (top-level `fn`/`def`/`theorem`/`struct`/`enum`/`extern` names and enum variants, also inside imported files), and whole-document formatting with `fmt` (with the same re-parse safety check; a document that does not parse is left alone). Documents are synced whole; positions are UTF-16 code units unless the client offers `utf-8` in `general.positionEncodings`. Configure any LSP client with the command `kernc lsp` for `*.kn` files (for example Neovim: `vim.lsp.start({name = "kernc", cmd = {"kernc", "lsp"}, root_dir = vim.fn.getcwd()})`; Helix: a `[language-server.kernc]` with `command = "kernc"`, `args = ["lsp"]`).
* **MCP server**: [`tools/kernc_mcp.py`](tools/kernc_mcp.py) (Python standard library only) speaks the Model Context Protocol over stdio and exposes `kernc_check` (JSON diagnostics), `kernc_sig`, `kernc_doc`, `kernc_explain`, `kernc_fmt`, `kernc_build` and `kernc_test` (builds the runner, compiles it with `cc` and returns the results). Each tool takes a `path` or the `source` text. Register it with `{"command": "python3", "args": ["<repo>/tools/kernc_mcp.py"]}`; `KERNC` selects the compiler (default `build/stage2`). `tools/kernc_mcp_smoke.py` exercises it as a client.

## Self-Hosted Compiler (`selfhost/`)

The self-hosted compiler follows a *data-oriented* design without GC or RC: every arena lives in a single `struct Comp linear` with flat `DynBuf`s (Sexp AST, Terms, Vals, Closures, Elims, persistent environments indexed by `U32`, def/struct/enum/fn tables and C99 emission buffers). At the end, `comp_free` destructures `Comp` with `unpack` and deterministically frees each arena — statically verified by QTT linearity.

| Module | Lines | Responsibility |
|---|---:|---|
| `selfhost/types.kn` | 646 | Data structures, arenas and linear `Comp` (`comp_new`, `comp_free`) |
| `selfhost/util.kn` | 1,028 | String pool (`Span`), buffers, formatting, C99 escaping, diagnostics (codes, hints, text/JSON rendering), path normalization and reading |
| `selfhost/sexp.kn` | 899 | S-expression lexer/parser (strings/chars) and `(import ...)` expansion with deduplication |
| `selfhost/core.kn` | 1,803 | QTT kernel: NbE (`eval`, `app`, `nat_case`, `vec_case`), `quote`, `conv`, `show` |
| `selfhost/elab.kn` | 3,231 | Dependent type checker, match with index refinement, `cong`/`sym`/`trans`/`subst`, structural termination, thread/channel C99 emitters |
| `selfhost/rt_base.kn` | 1,683 | Runtime types, `(field ...)` places, MVS exclusivity, `thread_scope` borrow freezing, calls and signature registration (pass 1) |
| `selfhost/rt.kn` | 6,671 | QTT+MVS expression/statement checker, exhaustive `match`, in-place mutation, `thread_spawn`/`thread_scope`/channels and C99 generation (pass 2) |
| `selfhost/generic.kn` | 475 | Generic `struct`/`enum` templates: validation, instantiation on first use (monomorphization), type-argument inference for constructors |
| `selfhost/fmt.kn` | 254 | Canonical formatter (`kernc fmt`) with a re-parse safety check |
| `selfhost/lsp.kn` | 972 | Language server (`kernc lsp`): JSON-RPC framing, open documents, diagnostics, hover, definition, formatting |
| `selfhost/kernc.kn` | 1,547 | Embedded prelude, top-level declarations, C99 assembler and CLI (`check`/`build`/`-o`/`--json`, `sig`, `doc`, `explain`, `fmt`, `test`, `lsp`) |
| **Total** | **19,209** | Complete self-hosted compiler |

## Verified portability

The emitted C99 uses only fixed-width types (`uint8_t`, `uint16_t`, `uint32_t`, `uint64_t`, `int32_t`, `int64_t`, `bool`; 64-bit literals through `UINT64_C`/`INT64_C`), unsigned literals (`u`), UB-free arithmetic and explicit conversions independent of `char` signedness and pointer/long size (`ILP32`/`LP64`). It compiles cleanly with `-std=c99 -Wall -Werror -pedantic` (and also with `-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition`).

* **Run in v0.8.0 (fixed point `bootstrap/kernc.c` + full suite)**:
  * macOS `arm64` (Apple Clang, native, `69/69`, including `-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -Werror`, **ASan+UBSan** `69/69`, **TSan** `0 data races` on `thread_test` & `parallel_bench`, and `leaks --atExit` with `0 leaks`);
  * Linux `x86_64` (GitHub Actions CI with `gcc` and `clang`, `./bootstrap.sh` `69/69` + strict warnings + canonical formatting check + ThreadSanitizer).
* **Run in earlier phases**:
  * macOS `x86_64` (Apple Clang via Rosetta 2, base suite `19/19`), Linux `aarch64` (GNU GCC 12.2.0 / glibc in a Docker container, `./bootstrap.sh` `19/19`), Linux `i386` (32-bit `ILP32`, `zig cc -target x86-linux-musl` + QEMU), Linux `x86_64` (64-bit `LP64`, `zig cc -target x86_64-linux-musl` + QEMU), and cross-compilation (`riscv64-linux-musl`, `arm-linux-musleabihf`, `s390x-linux-musl`, `powerpc-linux-musleabihf`).

## Honest limitations

* **Logic: what the type theory still lacks.** There is a universe hierarchy, an impredicative `Prop` with definitional proof irrelevance and user inductives with positivity, universe and elimination checks, but the kernel has not been proven consistent and is not a small separate kernel: the checker and the elaborator are one program. Inductives have uniform parameters only, no indices (an indexed family is encoded with `Eq` fields, as `Vec` itself is built in), no mutual or nested inductives, at most 32 fields per constructor, and no eliminator beyond `match` plus structural recursion. Large elimination is allowed only out of subsingleton `Prop`s. There is no universe polymorphism (a definition lives at fixed levels; write `(Type 1)` copies if needed) and no `Prop` extensionality, function extensionality or quotient types. Implicit arguments exist only in `def`/`theorem` (not `fn`), must be leading, and are solved by first-order unification against metavariables created at the same binder depth (no higher-order patterns, no postponement): when inference fails, use `(@ f ...)`. `enum`s are runtime sum types, distinct from logical `inductive`s.
* **Generics are only on data.** `struct`/`enum` take type parameters and are monomorphized, but `fn`s cannot be generic, so per-type helpers remain (`opt_u32_is_some`, `res_file_free`) and there are no trait-like constraints. Type arguments are inferred only from constructor fields whose type is exactly a parameter (a payload of type `(DynBuf T)` does not determine `T`) or from the expected type; otherwise annotate. `Unit` is not a field type, so `(Res Unit)` does not exist and `std/result.kn` keeps the monomorphic `ResUnit`; `ResJson` keeps its extra error offset. Recursive generic types are impossible (no indirection), and instances do not exist in the logic (`def`/`theorem` cannot mention `(Opt U32)`).
* **Integers.** There is no `I8`/`I16` and no 128-bit type; `Nat`, `Fin` and the logic only know the integer types as opaque values (literals compare by value in proofs, but there are no lemmas about `add64` and friends). Most of `std/` still uses `U32` lengths and counters.
* **Language server scope.** `kernc lsp` checks the open document as a whole program (like `kernc check`), reading its imports from disk, so unsaved changes in another open file are not seen until saved, and a file that only makes sense as part of another program is reported as it stands. Hover and definition work for top-level declarations and enum variants, not for locals, parameters, struct fields or primitives; there is no completion, references, rename or incremental sync.
* **TLS, PKI and HTTPS scope (v5).** TLS 1.3 only (no TLS 1.2, so servers such as badssl.com cannot be reached), x25519 key exchange only and no HelloRetryRequest, no session resumption, 0-RTT or `KeyUpdate` (a received `KeyUpdate` ends the connection), no client certificates. The server signs with Ed25519 only (it can send any chain, but its own key is Ed25519). Certificate validation has no revocation (CRL/OCSP), no P-521, Ed448 or RSA-PSS certificate signatures, no policy processing, nameConstraints only for dNSName (other name forms fail closed), and compares issuer/subject names byte for byte (like Go). RSA and ECDSA are verification only and not constant-time (they only see public data). `https_*` opens one connection per request (`Connection: close`, no keep-alive or redirects), and `https_serve_once` serves one connection at a time. Regex matching is byte-oriented (no Unicode classes) without backreferences or lookaround; inside a loop whose body can match empty, a capture may report an earlier iteration than Perl/Python. DEFLATE has no streaming API (whole buffers, with an explicit `max_out`).
* **Server scope (v6–v0.8.0).** The event loop uses `poll(2)` (multi-core share-nothing scaling is supported via `std/thread.kn` + `SO_REUSEPORT`, though there is no `kqueue`/`epoll` or IPv6 yet); WebSockets run over plain TCP only (`wss://` would need a transport abstraction over `TlsConn`; the handshake and frame codec are transport-independent) and without `permessage-deflate`; HTTP has no keep-alive. Signals are only observed as flags between loop iterations.
* **Closures are explicit; runtime `Nat`.** There are no capturing `lam`s at runtime: a closure is a struct with its environment and a `Fn` (see the language reference for why), and `fn`s cannot be generic over the environment type, so a higher-order helper that takes closures is written once per closure struct type; a runtime `Nat` is a `uint32_t` whose overflow traps (`KN_TRAP()`) instead of being modeled in the types, so proofs about a runtime `Nat` assume no trap happened.

## Contributing

Contributions, bug reports, and ideas are welcome. See [`CONTRIBUTING.md`](CONTRIBUTING.md) for build instructions, formatting rules, and how to regenerate `bootstrap/kernc.c` when changing the compiler.

## License

Kernite is released under the [MIT License](LICENSE).
