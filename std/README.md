# Kernite Standard Library (`std/`)

> [!WARNING]
> **Experimental / educational cryptography, PKI, TLS, and network protocol modules — unaudited.** Modules with a wide security surface — specifically `std/crypto.kn`, `std/sha512.kn`, `std/aes.kn`, `std/curve25519.kn`, `std/bignum.kn`, `std/rsa.kn`, `std/ecdsa.kn`, `std/x509.kn`, `std/tls.kn`, `std/https.kn`, `std/ws.kn`, `std/dkim.kn`, `std/spf.kn`, `std/dmarc.kn`, and `std/smtp.kn` — are custom pure-Kernite implementations written for language/compiler research and self-hosting experiments. They have **not** undergone an independent external security or cryptographic audit. **Do not use them in production systems without an external audit.**

Pure Kernite standard library (**38 modules, 43,229 lines**) with no `extern` calls to third-party C libraries, no GC, and no RC—checked statically for QTT linearity + *Mutable Value Semantics* (MVS) borrow exclusivity and compiled to **strict C99** (`-std=c99 -Wall -Werror -pedantic`).

## Design principles

1. **Pure Kernite implementation**: data structures, parsers, hash tables, serializers, experimental/unaudited cryptography (SHA-256, SHA-512/384, HMAC, HKDF, PBKDF2, ChaCha20-Poly1305 AEAD, AES-128/256 + GCM, X25519, Ed25519, RSA/ECDSA), HTTP/1.1, DNS (RFC 1035), TLS 1.2/1.3 (RFC 8446), DEFLATE/zlib/gzip (`std/deflate`), Zstandard RFC 8878 + XXH64 (`std/compress`), Pike-VM regular expressions (`std/regex`), X.509 chain validation (`std/x509`), HTTPS (`std/https`), WebSockets (`std/ws`), ISO-8601 calendar arithmetic (`std/time`), CRC32 WAL paging (`std/pager`), the KV + SQL storage engine (`std/db`), and multithreaded worker pools & parallel reducers (`std/chan`, `std/thread`) are written entirely in `.kn`. Only unavoidable OS operations (console/file I/O, `fsync`/`truncate`, `/dev/urandom`, clocks, POSIX sockets/`poll(2)`, `getenv`/`sigaction`, and POSIX `pthread`) use minimal compiler primitives.
2. **Leak-free linear ownership (`0 leaks` at compile time)**: every resource holding heap memory, a file, a socket, a thread handle, or a channel endpoint (`DynBuf`, `File`, `Socket`, `Handle`, `Sender`, `Receiver`, `IntMap`, `StrMap`, `JsonDoc`, `Sha256State`, `Sha512State`, `EdPoint`, `HttpHeaders`, `HttpRequest`, `HttpResponse`, `DnsMessage`, `TlsClientPending`, `TlsServerPending`, `TlsConn`, `PollSet`, `WsConn`, `WssConn`, `WsEvent`, `Pager`, `Db`, `DbResult`, `Regex`, `BnMont`, `RsaKey`, `CertPool`, `ThreadPool`, `ComputePool`, `UiContext`, `UiFramebuffer`, and all linear `(Res T)` / `(Opt T)`) is `linear` and must be deterministically consumed or freed.
3. **Clean layers and optional zero-runtime**:
   * `std/result.kn` is 100% *zero-heap*, *zero-stdio*, and *zero-`KN_TRAP`* (emits no `malloc`, `free`, `<stdlib.h>`, or `<stdio.h>`), and includes `div32_checked`..`modi64_checked` plus generic `(dbuf_pop_opt (inout b))` (`(no_trap)`) returning `(Opt T)`.
   * `std/str.kn`, `std/float.kn`, `std/map.kn`, `std/math3d.kn`, `std/ui.kn`, `std/ui_sw.kn`, `std/sha512.kn`, `std/aes.kn`, `std/curve25519.kn`, `std/deflate.kn`, `std/compress.kn`, `std/regex.kn`, `std/bignum.kn`, and `std/ecdsa.kn` are pure C99 **without `<stdio.h>` or POSIX** (`_POSIX_C_SOURCE = 0`, `<stdio.h> = 0`).
   * `std/crypto.kn` stays pure ISO C99 (uses `/dev/urandom` via `<stdio.h>` in `crypto_random_bytes`; zero `_POSIX_C_SOURCE` and zero network dependency).
   * `#define _POSIX_C_SOURCE 200112L`, `<unistd.h>`, `<sys/time.h>`, `<time.h>`, `<poll.h>`, `<pthread.h>`, and `<math.h>` are emitted only when a program uses primitives that require them.
4. **Collision-free namespaces**: all `enum` constructors and functions carry module prefixes (`err_code_*`, `ord_*`, `sint_*`, `opt_*`, `res_*`, `byte_*`, `str_*`, `buf_*`, `span_*`, `f64_*`, `hash_*`, `intmap_*`, `strmap_*`, `json_*`, `stdout_*`, `stderr_*`, `stdin_*`, `cli_*`, `fs_*`, `sha256_*`, `hmac_sha256_*`, `crypto_*`, `hkdf_*`, `pbkdf2_*`, `chacha20_*`, `poly1305_*`, `aead_*`, `u64_*`, `sha512_*`, `sha384_*`, `hmac_sha512_*`, `hmac_sha384_*`, `aes*`, `x25519_*`, `ed25519_*`, `ed_point_*`, `net_*`, `tcp_*`, `udp_*`, `http_*`, `dns_*`, `tls*`, `time_*`, `crc32_*`, `pager_*`, `db_*`, `sql_*`, `adler32_*`, `gzip_*`, `zlib_*`, `inflate_*`, `deflate_*`, `regex_*`, `bn_*`, `rsa_*`, `ec_*`, `ecdsa_*`, `pki_*`, `base64_*`, `der_*`, `x509_*`, `certpool_*`, `https_*`, `poll_*`, `nbio_*`, `env_*`, `sig_*`, `sha1_*`, `ws_*`, `chan_*`, `cpu_count`, `sleep_ms`, `thread_*`, `chunk_*`, `par_*`, `threadpool_*`, `computepool_*`), plus `xxh64_*`, `zstd_*`, `compress_*`, `decompress_*`, `wss_*`, `pack_*`, `unpack_*`, `vec2_*`, `vec3_*`, `quat_*`, `ui_*`, `draw_cmd_*`, and `ui_sw_*`, so all **38 modules** can be imported together with diamond deduplication.
5. **UB-free C99 & hardware constant-time cryptography**: trapping `div*`/`mod*` (zero-`KN_TRAP` `*_checked` in `std/result.kn`), total wrapping arithmetic and shifts, native wrapping `U64` in `std/sha512.kn`, Poly1305 in 13×10-bit `U32` limbs, zero-heap 5×51-bit radix-$2^{51}$ `Field25519` over `(Secret U64)` with verified ARM64 `PSTATE.DIT` `asm_ct` (`mul`/`umulh`/`adds`/`adc`/`extr`/`cmp`/`csel`/`eor`/`and`) + pure C99 `ct_barrier` fallback in `std/curve25519.kn`, `(with_hardware_dit ...)` silicon timing boundaries across `std/{crypto,sha512,aes,curve25519,tls}.kn`, overflow-checked decimal/hex/calendar parsing, explicit `max_out` decompression bounds, linear-time regex matching, type-checked `(Secret T)` comparisons & selects (`crypto_ct_eq`, `crypto_ct_eq_secret`, `aes_ct_eq`, `fe_cswap`, `fe_cmov`, `fe_reduce_canonical`, `x25519_is_zero`, `ed_point_cmov`), DSE-immune `secure_zero` wiping of ephemeral keys and round-key buffers, canonical Ed25519 validation ($S < \ell$, $y < p$), DNS compression jump limits (max 64), and CRC32 page/WAL integrity checks.

---

## Modules (38 modules, 43,221 lines)

| Module | Lines | Dependencies | Summary |
|---|---:|---|---|
| [`result.kn`](result.kn) | 425 | *(none — zero-heap)* | `ErrCode`, `Ord`, signed integers `SInt`, generic `(Opt T)` and `(Res T)`, `ResUnit`, `div32_checked`..`modi64_checked` |
| [`str.kn`](str.kn) | 789 | `result.kn` | `StrSpan`, `(Opt (DynBuf U8))`, `(Res (DynBuf U8))`, ASCII, comparison, search, slicing, parsing, formatting, FNV-1a |
| [`float.kn`](float.kn) | 1,150 | `result.kn`, `str.kn` *(zero-stdio/math/POSIX/strtod)* | Exact IEEE 754 `F64` parser via Clinger fast path, 651-entry 128-bit `POW5` Eisel-Lemire (`F64Table` + stateless), ARM64 `mul`/`umulh`/`clz` via `asm_ct` + C99 fallback, and stack-allocated 800-digit decimal fallback |
| [`map.kn`](map.kn) | 682 | `result.kn`, `str.kn` | `IntMap` (`U32 -> U32`) and `StrMap` (`String -> U32`) with open addressing and compaction |
| [`json.kn`](json.kn) | 1,291 | `result.kn`, `str.kn`, `float.kn` | RFC 8259 parser, linear `JsonDoc` arena, builder/accessors (`F64` + O(1) iterators), and compact/pretty serializer |
| [`io.kn`](io.kn) | 167 | `result.kn`, `str.kn` | `stdout`/`stderr`/`stdin` (`stdin_read_line` CRLF/LF) and CLI arguments |
| [`fs.kn`](fs.kn) | 348 | `result.kn`, `str.kn` | Linear `(Res File)`, `(Res Mmap)` read-only memory-mapped files (`fs_mmap_open_str`/`buf`, `fs_mmap_close`, `mmap_as_slice`), read/write/append/copy/remove/rename, and path utilities |
| [`crypto.kn`](crypto.kn) | 1,671 | `result.kn`, `str.kn` (+ `<stdio.h>` CSPRNG) | SHA-256, HMAC-SHA-256, CSPRNG, hex, Base64 (RFC 4648), SHA-1 (RFC 3174, WebSockets only), `(Secret T)` `crypto_ct_eq`/`crypto_ct_eq_secret`, HKDF-SHA-256 (RFC 5869), PBKDF2-HMAC-SHA256 (RFC 6070), ChaCha20 + Poly1305 (`ct_select`) + AEAD (RFC 8439) with `secure_zero` |
| [`sha512.kn`](sha512.kn) | 449 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | FIPS 180-4 SHA-512 and SHA-384, `(with_hardware_dit ...)` HMAC-SHA-512 and HMAC-SHA-384 (RFC 4231) on native `U64` |
| [`aes.kn`](aes.kn) | 714 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | FIPS 197 AES-128 and AES-256 (block + key expansion) and `(with_hardware_dit ...)` NIST SP 800-38D GHASH + AES-128/256-GCM |
| [`curve25519.kn`](curve25519.kn) | 1,046 | `result.kn`, `str.kn`, `sha512.kn` *(zero-stdio/POSIX)* | Zero-heap 5×51-bit `Field25519` over `(Secret U64)` with ARM64 `PSTATE.DIT` `asm_ct` + C99 `ct_barrier` fallback, `(with_hardware_dit ...)` RFC 7748 X25519 & RFC 8032 Ed25519 (`EdPoint linear`) |
| [`net.kn`](net.kn) | 1,082 | `result.kn`, `str.kn` (+ POSIX `Socket`, `EventMux`, `poll(2)`) | Linear `(Res Socket)`, IPv4 & IPv6 (`Ipv6Addr` RFC 4291/5952), dual-stack TCP/UDP (`tcp_*_ipv6`, `tcp_listen_dual_stack`, `udp_*_ipv6`, `PeerAddr`), `SO_RCVTIMEO`/`SO_SNDTIMEO`, non-blocking I/O (`NbIo`), `PollSet`, `EventLoop`/`MuxBackend` (`kqueue`/`epoll`/`poll`), and `ConnTracker` |
| [`http.kn`](http.kn) | 2,363 | `result.kn`, `str.kn`, `net.kn`, `compress.kn` | Linear `HttpHeaders`, `HttpRequest`, `HttpResponse`, RFC 9112 parser/serializer (`Content-Length`, chunked, bodyless `1xx`/`204`/`304`), compression negotiation, IPv4/IPv6 URL parser, keep-alive (`HttpConn`, `http_serve_conn`, pooled `HttpClient`), `HttpClientConfig`, full HTTP/1.1 client, and `HttpMetrics` |
| [`dns.kn`](dns.kn) | 1,423 | `result.kn`, `str.kn`, `crypto.kn`, `net.kn` | RFC 1035 binary codec (compression pointers and loop rejection), linear `DnsMessage`, and UDP `A` resolver (`dns_query_udp_a`) |
| [`tls.kn`](tls.kn) | 4,394 | `result.kn`, `str.kn`, `crypto.kn`, `aes.kn`, `curve25519.kn`, `net.kn`, `x509.kn` | TLS 1.3 (RFC 8446): key schedule, AEAD record layer (`0x1301` and `0x1303`), client/server handshake with Ed25519 key pinning or full X.509 chain verification (`RSA-PSS`, `ECDSA` P-256/P-384, `Ed25519`), chain-sending server |
| [`deflate.kn`](deflate.kn) | 1,193 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | RFC 1951 DEFLATE (inflate with output limit; LZ77 + hash-chain encoder emitting stored/fixed/dynamic blocks), RFC 1950 zlib, RFC 1952 gzip (multi-member), Adler-32, CRC-32 |
| [`compress.kn`](compress.kn) | 1,429 | `result.kn`, `str.kn`, `deflate.kn` *(zero-stdio/POSIX)* | Unified `CompressFormat` facade (`gzip`/`zlib`/`deflate`/`zstd` + magic auto-detection), XXH64, and full RFC 8878 Zstandard encoder (RLE, LZ77 + predefined FSE, Raw fallback) & decoder (multi-frame, skippable, Huffman 1-/4-stream literals, FSE/RLE/repeat tables, repeat offsets, XXH64 checksum) |
| [`regex.kn`](regex.kn) | 935 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | Thompson NFA / Pike VM regular expressions (linear time, leftmost-first, captures, lazy/counted quantifiers, `(?i)`, `\b`, replace) |
| [`bignum.kn`](bignum.kn) | 768 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | Fixed-width unsigned big integers in 32-bit limbs, Montgomery multiplication (`BnMont linear`), modular exponentiation and inversion |
| [`rsa.kn`](rsa.kn) | 1,161 | `bignum.kn`, `crypto.kn`, `sha512.kn` | RSA public keys (PKCS#1 DER), RSASSA-PKCS1-v1_5 and RSASSA-PSS verification with SHA-256/384/512 (`pki_hash*`) |
| [`ecdsa.kn`](ecdsa.kn) | 881 | `bignum.kn` *(zero-stdio/POSIX)* | ECDSA verification on NIST P-256 and P-384 (Jacobian coordinates, DER signatures) |
| [`x509.kn`](x509.kn) | 1,499 | `rsa.kn`, `ecdsa.kn`, `curve25519.kn`, `crypto.kn` | PEM, DER reader, X.509 v3 parser, linear `CertPool`, RFC 5280 chain validation (`x509_verify_chain`), and Ed25519 certificate builder |
| [`https.kn`](https.kn) | 542 | `tls.kn`, `http.kn`, `x509.kn`, `deflate.kn`, `fs.kn`, `time.kn`, `env.kn` | Full verified TLS 1.3 HTTPS client (`GET`/`POST`/`PUT`/`DELETE`, custom headers, chunked & `Content-Length`, socket I/O timeouts, gzip/deflate/zstd, PEM/system roots, unified `http_client_fetch`) and timed server (`https_accept_timed`, `https_serve_once_timed`) |
| [`env.kn`](env.kn) | 137 | `result.kn`, `str.kn` (+ `getenv`, `sigaction`) | Environment variables (`env_get`, `env_get_u32`, `env_get_bool`, defaults) and pollable signal flags (`sig_watch_shutdown`, `sig_shutdown_requested`, `sig_take`; SIGINT/SIGTERM/SIGHUP, SIGPIPE ignored) |
| [`ws.kn`](ws.kn) | 1,138 | `result.kn`, `str.kn`, `net.kn`, `crypto.kn`, `http.kn`, `https.kn` | WebSockets (RFC 6455) over plain TCP (`ws://`, `WsConn`) and verified TLS 1.3 (`wss://`, `WssConn`): URL parser, client/server handshakes, frame codec (text/binary/ping/pong/close, masking, 7/16/64-bit lengths, fragmentation, UTF-8), blocking (`ws_recv`/`wss_recv`), and event-loop (`ws_feed`/`ws_next`) APIs |
| [`time.kn`](time.kn) | 220 | `result.kn`, `str.kn` (+ `<time.h>`) | Unix/monotonic clocks (`ms` & `us`), leap years, `U32` Gregorian calendar (`1970`–`2106`), ISO-8601 UTC formatting and parsing |
| [`math3d.kn`](math3d.kn) | 1,440 | `result.kn` *(zero-stdio/POSIX)* | IEEE 754 `f32`/`f16` bit conversion, LE binary pack/unpack, `Vec2`..`Vec4f`, `Quat`/`Quatf`, `Mat3f`/`Mat4f`, Reverse-Z, CSM, Frustum, Ray, collision, and deterministic trig |
| [`pager.kn`](pager.kn) | 1,004 | `result.kn`, `str.kn`, `fs.kn` (+ `io_{open_rw,seek,file_size,read_buf,fsync,truncate}`) | Fixed 4096 B pages, 256-entry table CRC32 IEEE 802.3, WAL (`-wal`), `SyncFull`/`SyncNormal`, auto-checkpoint, bounded zero-copy page cache, transactional persistent freelist (`pager_free_page`), atomic compaction truncation, crash recovery, and `PagerStats` |
| [`db.kn`](db.kn) | 4,625 | `result.kn`, `str.kn`, `map.kn`, `pager.kn` | Persistent KV engine and SQL engine (`CREATE/DROP TABLE`, `CREATE/DROP INDEX`, `PRAGMA`, `VACUUM`, `INSERT`, `SELECT`, `UPDATE`, `DELETE`, `WHERE`, `ORDER BY`, `LIMIT`/`OFFSET`, `COUNT(*)`, transactions) with >4 KB overflow pages (rows & KV), freelist reuse, crash-safe `db_vacuum`, automatic PK & secondary indexes, in-place `UPDATE`, and `DbStats` |
| [`chan.kn`](chan.kn) | 162 | `result.kn` (+ POSIX `pthread`) | Linear bounded channels (`(Sender T)`, `(Receiver T)`, `(ChanPair T)`, `(ChanMsg T)`, `(ChanSend T)`, `(ChanTryRecv T)`, `(ChanTrySend T)`) and typed `U32`/`U64`/linear-bytes (`(DynBuf U8)`) helpers with zero-copy ownership transfer |
| [`thread.kn`](thread.kn) | 394 | `chan.kn` (+ POSIX `pthread`) | Verified POSIX multithreading: `cpu_count`, `sleep_ms`, `thread_yield_now`, `thread_id`, `ChunkRange`, zero-copy structured parallel reducers (`par_reduce_u64`, `par_reduce_bytes_u64`, `par_reduce_u32_buf`, `par_for_ranges`), and linear worker pools (`ThreadPool`, `ComputePool`) |
| [`ui.kn`](ui.kn) | 2,697 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | Pure Kernite UI core: 2-pass Flexbox (`Row`/`Column`/`Stack`), `UiEvent` (including mobile multitouch `UiEvtTouch*` / `UiTouchPoint`), `safe_area` & `dpi_scale`, hit-testing, desktop widgets (tabs, split/panes, toolbar, statusbar, lists/tables, badges, tooltips, 2D pan+zoom CAD canvas), and `DrawCmd` |
| [`ui_sw.kn`](ui_sw.kn) | 778 | `result.kn`, `str.kn`, `deflate.kn`, `ui.kn` *(zero-stdio/POSIX)* | Pure Kernite software rasterizer over `DrawCmd`: RGBA8888, rounded rects, thick lines, filled/stroked circles, 8×8 ASCII font, clipping, `RGB565` SPI export, and `PPM`/`PNG` encoders |

---

## Quick Reference

### `std/result.kn` (zero-heap, zero-stdio)

* **Types**:
  * `(enum ErrCode (ErrNone) (ErrInvalid) (ErrOverflow) (ErrOutOfBounds) (ErrNotFound) (ErrIo) (ErrSyntax) (ErrType) (ErrEof) (ErrFull) (ErrTimeout))`
  * `(enum Ord (OrdLt) (OrdEq) (OrdGt))`
  * `(struct SInt (neg Bool) (mag U32))` (normalized: `-0` ≡ `+0`)
  * Generic option and result: `(enum (Opt T) (Some T) (None))` and `(enum (Res T) (Ok T) (Err ErrCode))`, monomorphized per use (`(Opt U32)`, `(Res SInt)`, `(Res File)`, ...; an instance with a linear payload is linear). Used across `std/` for optional and fallible results.
  * `(enum ResUnit (OkUnit) (ErrUnit ErrCode))` for fallible operations without a return payload (`Unit` is not a field type).
* **Main functions**:
  * `err_code_id`, `err_code_eq`, `err_code_str`
  * `ord_id`, `ord_eq`, `ord_is_lt`, `ord_is_eq`, `ord_is_gt`
  * `sint_zero`, `sint_pos`, `sint_neg`, `sint_is_zero`, `sint_is_neg`, `sint_mag`, `sint_to_f64`, `f64_to_sint`, `sint_eq`, `sint_lt`, `sint_cmp`
  * `opt_<t>_is_some`, `opt_<t>_unwrap_or`; `res_<t>_is_ok`, `res_<t>_unwrap_or`, `res_<t>_err`; `res_unit_is_ok`, `res_unit_err`.

### `std/str.kn`

* **Types**: `StrSpan (off U32) (len U32)`, `(Opt StrSpan)`, `(Opt (DynBuf U8))` and `(Res (DynBuf U8))` (both linear; `opt_buf_free`, `res_buf_free`).
* **ASCII predicates and case**: `byte_is_space`, `byte_is_digit`, `byte_is_hex_digit`, `byte_hex_val`, `byte_is_alpha`, `byte_is_alnum`, `byte_to_lower`, `byte_to_upper`.
* **Comparison**: `str_cmp`, `buf_cmp`, `buf_eq`, `buf_eq_str`, `span_valid`, `span_eq`, `span_eq_str`, `span_cmp`.
* **Search**: `str_starts_with`, `str_ends_with`, `str_find_byte`, `str_rfind_byte`, `str_find`, `str_contains`, `buf_starts_with_str`, `buf_ends_with_str`, `buf_find_byte`, `buf_find_str`.
* **Building, substrings, and transformation**: `buf_from_str`, `buf_clone`, `buf_push_str`, `buf_push_buf`, `buf_push_span`, `buf_push_repeat`, `str_slice_to_buf`, `buf_slice`, `buf_trim_span`, `buf_to_lower_inplace`, `buf_to_upper_inplace`.
* **Integer parsing (with `ErrOverflow` / `ErrInvalid` / `ErrOutOfBounds`)**: `str_parse_u32`, `buf_parse_u32`, `span_parse_u32`, `str_parse_sint`, `span_parse_sint`, `str_parse_hex_u32`, `span_parse_hex_u32`.
* **Formatting and hashing**: `buf_push_u32`, `buf_push_sint`, `buf_push_hex_u8`, `buf_push_hex_u32`, `buf_push_hex_u32_pad8`, `buf_push_bool`, `hash_u32`, `hash_fnv1a_str`, `hash_fnv1a_span`, `hash_fnv1a_buf`.

### `std/map.kn`

* **`IntMap linear` (`U32 -> U32`)**: `intmap_new`, `intmap_new_cap`, `intmap_free`, `intmap_len`, `intmap_is_empty`, `intmap_clear`, `intmap_get`, `intmap_contains`, `intmap_set` (returns previous `(Opt U32)`), `intmap_remove` (returns `(Opt U32)`), `intmap_slot_count`, `intmap_slot_occupied`, `intmap_slot_key`, `intmap_slot_val`.
* **`StrMap linear` (`String -> U32`)**: `strmap_new`, `strmap_new_cap`, `strmap_free`, `strmap_len`, `strmap_is_empty`, `strmap_clear`, `strmap_get_str`, `strmap_get_buf`, `strmap_get_span`, `strmap_contains_str`, `strmap_contains_buf`, `strmap_set_str`, `strmap_set_buf`, `strmap_remove_str`, `strmap_remove_buf`, `strmap_slot_count`, `strmap_slot_occupied`, `strmap_slot_val`, `strmap_slot_key_push`.
* Automatic rehash at 75% load (counting tombstones) doubles capacity if `len * 2 >= cap`, or compacts tombstones and `pool` in place otherwise.

### `std/float.kn`

* **Types**: `F64U128`, `F64Table linear` (`f64_table_new`, `f64_table_free` — pre-decodes the 651-entry 128-bit `POW5` table for `q in [-342, +308]` with separate `pow5_hi`/`pow5_lo` buffers and exact `1e0..1e22`).
* **Low-level & Eisel-Lemire**: `f64_mul128`/`f64_mul128_c99`, `f64_clz64`/`f64_clz64_c99`, `f64_floor_log2_pow10`, `f64_exact_pow10`, `f64_eisel_lemire`, `f64_eisel_lemire_table`, `f64_parse_decimal_exact_slice`, `f64_parse_decimal_exact_str` (zero heap, stack `(Array 816 U8)`, 800 digits + sticky bit).
* **High-level parsers**: `str_parse_f64[_table]`, `buf_parse_f64[_table]`, `span_parse_f64[_table]`, `slice_parse_f64[_table]`, `slice_parse_f64_sub[_table]` (accepts signed decimals, exponents, case-insensitive `inf`/`infinity`/`nan`; rejects whitespace/malformed tokens with `ErrInvalid` and invalid spans with `ErrOutOfBounds`).

### `std/json.kn`

* **Types**: `JsonKind`, `JsonDoc linear`, `ResJson linear` (`OkJson` / `ErrJson ErrCode U32`, `res_json_free`).
* **RFC 8259 parser**: `json_parse_buf`, `json_parse_str` (max depth 128 → `ErrOverflow`, strict numbers, rejection of control characters `< 0x20`, escapes `\" \\ \/ \b \f \n \r \t \uXXXX` including UTF-16 surrogate pairs → UTF-8).
* **Building and access**: `json_doc_new`, `json_doc_free`, `json_doc_root`, `json_doc_set_root`, `json_new_null`, `json_new_bool`, `json_new_u32`, `json_new_sint`, `json_new_num_str`, `json_new_num_buf`, `json_new_f64` (non-finite → `null`), `json_new_str`, `json_new_str_buf`, `json_new_arr`, `json_new_obj`, `json_arr_push`, `json_obj_set_str`, `json_obj_set_buf`, `json_kind`, `json_is_*`, `json_as_bool`, `json_as_u32`, `json_as_sint`, `json_as_f64`, `json_num_push`, `json_str_eq`, `json_str_push`, `json_arr_len`, `json_arr_get`, `json_obj_len`, `json_obj_get_str`, `json_obj_get_buf`.
* **O(1) iterators**: `json_obj_first`, `json_obj_next`, `json_pair_key_push`, `json_pair_key_eq`, `json_pair_val`, `json_arr_first`, `json_arr_next`, `json_elem_val`.
* **Serializer**: `json_write_compact`, `json_write_pretty`, `json_to_buf`, `json_to_pretty_buf`.

```lisp
(import "std/json.kn")

(fn main (params) (ret U32)
  (body
    (let (1 parsed) (json_parse_str "{\"n\":42}"))
    (match parsed
      ((ErrJson _ _) (return 1))
      ((OkJson doc)
        (let (w root) (json_doc_root (read doc)))
        (let (w on) (json_obj_get_str (read doc) root "n"))
        (let (w nid) (opt_u32_unwrap_or on 0))
        (let (w ov) (json_as_u32 (read doc) nid))
        (let (w val) (opt_u32_unwrap_or ov 0))
        (json_doc_free doc)
        (return val)))))
```

### `std/io.kn`

* **Console**: `stdout_write_buf`, `stdout_write_str`, `stdout_writeln_str`, `stdout_writeln_buf`, `stdout_write_u32`, `stdout_flush`, `stderr_write_buf`, `stderr_write_str`, `stderr_writeln_str`, `stderr_writeln_buf`, `stderr_flush`, `stdin_read_byte`, `stdin_read_line` (strips `\r\n` and `\n`), `stdin_read_all`.
* **CLI**: `cli_argc`, `cli_arg_push`, `cli_arg`, `cli_arg_eq`, `cli_has_flag`, `cli_flag_value`.

### `std/fs.kn`

* **Linear handles**: `(Res File)` (linear), `res_file_free`, `fs_open_read_buf`, `fs_open_read_str`, `fs_open_write_buf`, `fs_open_write_str`, `fs_open_append_buf`, `fs_open_append_str`, `fs_close`, `fs_read_byte`, `fs_read_all_file`, `fs_write_file_buf`, `fs_write_file_str`.
* **High-level helpers and paths**: `fs_read_file_buf`, `fs_read_file_str`, `fs_write_file_all_buf`, `fs_write_file_all_str`, `fs_append_file_buf`, `fs_append_file_str`, `fs_exists_buf`, `fs_exists_str`, `fs_remove_buf`, `fs_remove_str`, `fs_rename_buf`, `fs_rename_str`, `fs_copy_file_buf`, `fs_path_dirname`, `fs_path_basename`, `fs_path_ext`, `fs_path_join`.

### `std/crypto.kn`

* **SHA-256 (FIPS 180-4)**: `Sha256Digest`, `Sha256State linear`, `sha256_init`, `sha256_update_byte`, `sha256_update_buf`, `sha256_update_str`, `sha256_final`, `sha256_buf`, `sha256_str`, `sha256_digest_eq`, `sha256_digest_to_bytes`, `sha256_digest_to_hex`.
* **HMAC-SHA-256 (RFC 2104)**: `hmac_sha256_buf`, `hmac_sha256_str`.
* **Base64 and SHA-1**: `base64_encode`, `base64_decode`/`base64_decode_span` (strict, padding-aware), `sha1_buf`, `sha1_str`, `sha1_hex` (RFC 3174; intended only for RFC 6455 `Sec-WebSocket-Accept`).
* **Entropy, hex, and constant-time comparison**: `crypto_random_bytes` (`/dev/urandom` via ISO C99 `<stdio.h>`), `crypto_ct_eq` (backed by `(Secret U64)` + `ct_is_zero`), `crypto_ct_eq_secret (read a (DynBuf (Secret U8))) (read b (DynBuf (Secret U8))) -> (Secret U64)`, `crypto_hex_encode`, `crypto_hex_decode_buf`, `crypto_hex_decode_str`. Temporary HMAC/HKDF/PBKDF2/Poly1305/ChaCha20-Poly1305 key buffers are wiped via `secure_zero` before freeing.
* **Key derivation**: `hkdf_sha256_extract`, `hkdf_sha256_expand` (RFC 5869, max `255 * 32 = 8160` bytes), `pbkdf2_hmac_sha256` (RFC 2898 / RFC 6070).
* **Authenticated encryption (RFC 8439)**: `chacha20_block`, `chacha20_xor`, `poly1305_mac` (13×10-bit limbs in `U32`), `aead_chacha20_poly1305_encrypt`, `aead_chacha20_poly1305_decrypt` (constant-time tag verification before writing plaintext).

### `std/sha512.kn` (zero-stdio, zero-POSIX)

* **`U64` byte helpers** (built on native `U64` arithmetic: `add64`, `xor64`, `shr64`, ...): `u64_rotr`, `u64_from_be_buf`, `u64_push_be`. Round constants are stored on `Sha512State.k` and message length is tracked as a `U64` byte count.
* **SHA-512 and SHA-384 (FIPS 180-4)**: `Sha512Digest`, `Sha384Digest`, `Sha512State linear`, `sha512_init`, `sha384_init`, `sha512_update_byte`, `sha512_update_buf`, `sha512_update_str`, `sha512_final`, `sha384_final`, `sha512_buf`, `sha512_str`, `sha384_buf`, `sha384_str`, `sha512_digest_eq`, `sha384_digest_eq`, `sha512_digest_to_bytes`, `sha384_digest_to_bytes`, `sha512_digest_to_hex`, `sha384_digest_to_hex`.
* **HMAC-SHA-512 / HMAC-SHA-384 (RFC 4231)**: `hmac_sha512_buf`, `hmac_sha512_str`, `hmac_sha384_buf`, `hmac_sha384_str` (wiping `kblock`, `ipad`, `opad`, and inner digest buffers via `secure_zero`).

### `std/aes.kn` (zero-stdio, zero-POSIX)

* **AES-128 and AES-256 block cipher (FIPS 197)**: `aes128_expand_key`, `aes256_expand_key`, `aes128_encrypt_block`, `aes128_decrypt_block`, `aes256_encrypt_block`, `aes256_decrypt_block`.
* **AES-GCM AEAD (NIST SP 800-38D)**: `aes_gcm_gf128_mul` (hardened with `ct_barrier`), `aes_gcm_ghash`, `aes128_gcm_encrypt`, `aes128_gcm_decrypt`, `aes256_gcm_encrypt`, `aes256_gcm_decrypt` (12-byte nonce, arbitrary AAD, `(Secret U64)` constant-time 16-byte tag verification before writing plaintext, `secure_zero` on round keys and keystream/hash intermediates).

### `std/curve25519.kn` (zero-stdio, zero-POSIX)

* **5×51-bit `Field25519` (`(Secret U64)`) & X25519 (RFC 7748)**: zero-heap value struct `Field25519` (`fe_zero`, `fe_one`, `fe_from_bytes32`, `fe_to_bytes32`, `fe_add`, `fe_sub`, `fe_neg`, `fe_mul`, `fe_sq`, `fe_mul_small`, `fe_cswap`, `fe_cmov`, `fe_inv`, `fe_eq`, `fe_is_zero`) accelerated and hardened with verified ARM64 `PSTATE.DIT` `asm_ct` (`mul`/`umulh`/`adds`/`adc`/`extr`/`cmp`/`csel`/`eor`/`and`) + pure C99 `ct_barrier` fallback (~40–50× faster than 32-limb radix-$2^8$); `(with_hardware_dit ...)` `x25519` (32B scalar + 32B `u` coordinate → 32B shared secret with `secure_zero` cleanup), `x25519_base` (32B scalar → 32B public key), `x25519_is_zero` (`(Secret U64)` constant-time all-zero point check).
* **Ed25519 (RFC 8032)**: `EdPoint linear` (`ed_point_new_identity`, `ed_point_new_base`, `ed_point_free`, `ed_point_clone`, `ed_point_add`, `ed_point_scalarmult`, `ed_point_encode`, `ed_point_decode`), `ed25519_public_key`, `ed25519_sign`, `ed25519_verify` (returns `(Res Bool)`, enforces canonical $S < \ell$ and $y < p$, rejects $x = 0$ with sign bit `1`).

### `std/net.kn`

* **Linear handles**: `(Res Socket)` (linear: `Ok Socket` / `Err ErrCode`), `res_socket_free`.
* **Addresses**: `net_ipv4(a, b, c, d)`, `net_ipv4_loopback()`, `net_ipv4_any()`.
* **TCP lifecycle and I/O**: `tcp_listen_ipv4`, `tcp_listen_loopback`, `tcp_listen_reuseport_ipv4`, `tcp_listen_reuseport_loopback`, `tcp_connect_buf`, `tcp_connect_str`, `tcp_accept`, `tcp_local_port`, `tcp_close`, `tcp_send_buf`, `tcp_send_str`, `tcp_recv_chunk`, `tcp_recv_exact`, `tcp_recv_all`.
* **UDP and socket I/O timeouts**: `udp_bind_ipv4`, `udp_bind_loopback`, `udp_local_port`, `udp_send_to`, `udp_recv_from` (writes `[ip_be, port]` to `meta_out`), `udp_close`; `SO_RCVTIMEO`/`SO_SNDTIMEO` timeouts via `net_set_timeout_ms`, `net_set_recv_timeout_ms`, `net_set_send_timeout_ms`, `net_set_io_timeouts_ms` (and `tcp_set_*_timeout_ms` aliases). Receive and send timeouts yield `Err ErrTimeout` / `ErrUnit ErrTimeout`.
* **IPv6 & dual-stack addresses/sockets**: `Ipv6Addr` (`net_ipv6_loopback`, `net_ipv6_any`, `net_ipv6_from_u16`, `net_ipv6_from_ipv4_mapped`, `net_ipv6_eq`, `net_ipv6_is_loopback`, `net_ipv6_is_any`, `net_ipv6_is_v4_mapped`, `net_ipv6_to_ipv4_mapped`, `net_ipv6_parse_buf`/`str`, `net_ipv6_format` RFC 5952); `tcp_listen_ipv6`, `tcp_listen_ipv6_loopback`, `tcp_listen_dual_stack`, `tcp_listen_reuseport_ipv6`, `tcp_listen_reuseport_ipv6_loopback`, `tcp_listen_reuseport_dual_stack`, `tcp_connect_ipv6`, `tcp_connect_ipv6_loopback`; `udp_bind_ipv6`, `udp_bind_ipv6_loopback`, `udp_bind_dual_stack`, `udp_send_to_ipv6`, `udp_recv_from_ipv6` (`meta_u64` `[family, hi, lo, port]`); `PeerAddr` (`PeerV4`/`PeerV6`) + `net_peer_addr_get`.
* **Event loops (`EventLoop` over `kqueue`/`epoll`/`poll`, plus `PollSet`), connection caps & idle timeout tracking**: `(enum MuxBackend (MuxKqueue) (MuxEpoll) (MuxPoll))`, `mux_backend`, `mux_backend_name`; linear `EventLoop` (`event_loop_new`, `event_loop_free`, `res_event_loop_free`, `event_loop_add`, `event_loop_mod`, `event_loop_del`, `event_loop_wait`, `event_loop_ready_len`, `event_loop_token`, `event_loop_mask`, `event_loop_readable`, `event_loop_writable`, `event_loop_hangup`); `(struct PollSet linear ...)` with `poll_new`, `poll_free`, `poll_clear`, `poll_add (inout p) (read s) want -> U32` (`poll_in`/`poll_out`/`poll_err` masks), `poll_wait (inout p) timeout_ms -> (Res U32)` (`0xFFFFFFFF` = forever; `0` ready on timeout or signal), `poll_mask`/`poll_readable`/`poll_writable`/`poll_hangup`/`poll_ready (read p) i`; `tcp_set_nonblocking`; non-blocking I/O `(enum NbIo (NbDone U32) (NbAgain) (NbClosed) (NbErr ErrCode))` with `tcp_recv_nb`, `tcp_send_nb (inout s) (read data) off`, and `tcp_accept_nb` (`Err ErrTimeout` when nothing is pending; accepted sockets are always blocking). `ConnTracker linear` + `NetServerMetrics` (`conn_tracker_new`, `conn_tracker_free`, `conn_tracker_can_accept`, `conn_tracker_add`, `conn_tracker_touch`, `conn_tracker_remove_swap`, `conn_tracker_record_io`, `conn_tracker_collect_expired` in descending order for safe swap-remove, `conn_tracker_next_timeout_ms`, `conn_tracker_metrics`, and `tcp_accept_capped_nb` returning `Err ErrOverflow` at `max_conns`). See [`examples/poll_echo_server.kn`](../examples/poll_echo_server.kn).

### `std/http.kn`

* **Linear types**: `HttpHeaders`, `HttpRequest`, `HttpResponse`, `(Res HttpRequest)`, `(Res HttpResponse)` (`http_headers_free`, `http_req_free`, `http_resp_free`, `res_http_req_free`, `res_http_resp_free`).
* **Headers (case-insensitive)**: `http_headers_new`, `http_headers_clone`, `http_headers_merge`, `http_headers_len`, `http_headers_add_buf`, `http_headers_add_str`, `http_headers_set_str`, `http_headers_has_str`, `http_headers_get_str`, `http_headers_get_at`.
* **Building and serialization (including chunked encoding)**: `http_status_reason`, `http_req_new`, `http_req_add_header`, `http_req_set_header`, `http_req_set_body_buf`, `http_req_set_body_str`, `http_resp_new`, `http_resp_add_header`, `http_resp_set_header`, `http_resp_set_body_buf`, `http_resp_set_body_str`, `http_encode_chunked`, `http_write_request`, `http_write_request_chunked`, `http_write_response`, `http_write_response_chunked`.
* **HTTP/1.1 keep-alive, IPv6 URLs, parser, compression, full client, and metrics (RFC 9112)**: `http_parse_url` (accepts bracketed IPv6 like `http://[::1]:8080/path`), `http_push_host_header_val`, `http_status_is_bodyless` (`1xx`/`204`/`304`), `http_headers_connection_has`, `http_req_keep_alive`, `http_resp_keep_alive`; persistent linear `HttpConn` (`http_conn_from_socket`, `http_conn_connect_buf`/`str`, `http_conn_close`, `res_http_conn_free`, `http_conn_is_alive`, `http_conn_requests`, `http_conn_fd`, `http_conn_local_port`, `http_conn_set_max_requests`, `http_conn_read_request`, `http_conn_read_response`, `http_conn_send_request[_chunked]`, `http_conn_send_response[_chunked]`, `http_conn_roundtrip`, `http_serve_conn`); pooled linear `HttpClient` (`http_client_new`, `http_client_default`, `http_client_free`, `http_client_close_idle`, `http_client_connect_count`, `http_client_reused_count`, `http_client_idle_count`, `http_client_request`, `http_client_request_method`, `http_client_get`, `http_client_post`, `http_client_get_str`); `http_parse_request_buf`, `http_parse_response_buf`, `http_decode_chunked`, `http_send_request`, `http_send_request_chunked`, `http_send_response`, `http_send_response_chunked`, `http_read_request`, `http_read_response`; **Content-Encoding / Accept-Encoding**: `http_accept_encoding_has`, `http_req_accepts_encoding`, `http_req_accepts_gzip`, `http_req_accepts_zstd`, `http_resp_compress_gzip`, `http_resp_compress_deflate`, `http_resp_compress_zstd`, `http_resp_compress_auto` (sets `Content-Encoding` + `Vary: Accept-Encoding`), `http_resp_decode_body` (`gzip`/`x-gzip`/`deflate`/`zstd`); `HttpClientConfig` (`http_client_config_default`), `http_request`, `http_request_with_config` (sends `Accept-Encoding: gzip, zstd` by default and auto-decodes responses), `http_request_method`, `http_get_url`, `http_post_url`, `http_put_url`, `http_delete_url`, `http_get_str`, `http_post_json_str`, `http_put_json_str`, `http_delete_str`; `HttpMetrics` (`http_metrics_new`, `http_metrics_record_response`, `http_metrics_record_error`).

### `std/dns.kn`

* **Types**: `DnsHeader`, `DnsQuestion`, `DnsRecord`, `DnsMessage linear`, `(Res DnsMessage)` (`dns_msg_free`, `res_dns_msg_free`).
* **Constants and header**: `dns_type_a` (`1`), `dns_type_ns` (`2`), `dns_type_cname` (`5`), `dns_type_txt` (`16`), `dns_type_aaaa` (`28`), `dns_class_in` (`1`), `dns_hdr_is_response`, `dns_hdr_rcode`, `dns_hdr_rd`, `dns_hdr_ra`.
* **RFC 1035 codec**: `dns_encode_name_buf`, `dns_encode_name_str`, `dns_decode_name` (supports `0xC0xx` compression pointers and rejects loops > 64 jumps with `ErrSyntax`), `dns_build_query_type`, `dns_build_query_a`, `dns_build_response_a`, `dns_build_response_a_compressed`, `dns_parse_message`.
* **Accessors and UDP resolver**: `dns_msg_header`, `dns_msg_question_count`, `dns_msg_answer_count`, `dns_msg_question_name_push`, `dns_msg_question_type`, `dns_msg_answer_type`, `dns_msg_answer_class`, `dns_msg_answer_ttl`, `dns_msg_answer_name_push`, `dns_msg_answer_rdata_push`, `dns_msg_answer_ipv4`, `dns_msg_first_a`, `dns_query_udp_a` (with `timeout_ms` and retries over a linear UDP `Socket`).

### `std/tls.kn`

* **Cipher suites (RFC 8446)**: `tls13_cs_aes128_gcm` (`4865` / `0x1301`), `tls13_cs_chacha20_poly1305` (`4867` / `0x1303`).
* **Linear types**: `TlsClientPending`, `(Res TlsClientPending)`, `TlsServerPending`, `(Res TlsServerPending)`, `TlsConn`, `(Res TlsConn)` (`tls_client_pending_free`, `res_tls_client_pending_free`, `tls_server_pending_free`, `res_tls_server_pending_free`, `tls_close`, `res_tls_conn_free` — all wiping ephemeral private keys, shared secrets, and traffic keys/IVs with `secure_zero` before freeing).
* **Key schedule & record layer**: `tls13_hkdf_expand_label`, `tls13_derive_secret`, `tls13_early_secret`, `tls13_handshake_secret`, `tls13_master_secret`, `tls13_derive_traffic_keys`, `tls13_finished_verify_data`, `tls13_make_nonce`, `tls13_record_encrypt`, `tls13_record_decrypt`.
* **Ed25519 X.509 DER certificates**: `tls13_build_ed25519_cert_der`, `tls13_extract_ed25519_pubkey_der`.
* **Handshake and application data**: `tls_client_start`, `tls_server_respond`, `tls_client_finish`, `tls_server_finish`, `tls_client_connect_ed25519` (verifies `CertificateVerify` + `Finished` + pinned Ed25519 key), `tls_conn_cipher_suite`, `tls_send_app_data`, `tls_recv_app_data` (skips post-handshake `NewSessionTicket`), `tls_send_close_notify`.
* **PKI verification & server chains**: `tls_client_start_buf` (SNI from buffer), `tls_client_finish_verified (1 pend) (read roots CertPool) (read host) now (inout status)`, and `tls_client_connect_verified (read host) port cs (read roots) now (inout status)` validate the server chain with `x509_verify_chain` and verify `CertificateVerify` (`0x0807` Ed25519, `0x0403`/`0x0503` ECDSA, `0x0804`–`0x0806` RSA-PSS); `status[0]` receives `x509_status_id`. `tls_server_respond_chain (1 sock) (read seed32) (read chain CertPool) cs` sends a full certificate chain (leaf first).

```lisp
(import "std/tls.kn")

(fn connect_and_ping (params (read expected_pk32 (DynBuf U8)) (w port U32)) (ret U32)
  (body
    (let (w cs) (tls13_cs_aes128_gcm))
    (let (1 cres) (tls_client_connect_ed25519 "127.0.0.1" port "localhost" cs (read expected_pk32)))
    (match cres
      ((Err _) (return 1))
      ((Ok conn)
        (let (1 msg) (buf_from_str "ping"))
        (let (w sr) (tls_send_app_data (inout conn) (read msg)))
        (dbuf_free msg)
        (if (notb (res_unit_is_ok sr)) (then (tls_close conn) (return 2)))
        (let (1 reply) (dbuf_new U8 64))
        (let (w rr) (tls_recv_app_data (inout conn) (inout reply)))
        (let (w got_pong) (buf_eq_str (read reply) "pong"))
        (dbuf_free reply)
        (let (w _cn) (tls_send_close_notify (inout conn)))
        (tls_close conn)
        (if (andb (res_bool_is_ok rr) got_pong) (then (return 0)) (else (return 3)))))))
```

### `std/compress.kn` (zero-stdio, zero-POSIX)

* **Unified API**: `CompressFormat` (`CompressGzip`, `CompressZlib`, `CompressDeflate`, `CompressZstd`), `compress_buf`, `decompress_buf`, `compress_detect_format`, `decompress_auto`.
* **XXH64**: `xxh64_buf`, `xxh64_buf_seed`.
* **Zstandard (RFC 8878)**: `zstd_compress (read src) level (inout out)` (RLE, LZ77 + predefined FSE compressed blocks, Raw fallback, XXH64 checksum) and `zstd_decompress (read src) max_out (inout out) -> ResUnit` (multi-frame, skippable frames, Raw/RLE/Compressed blocks, Raw/RLE/Huffman 1- & 4-stream literals with FSE or direct weights, Predefined/RLE/FSE/Repeat sequence tables, repeat offsets, XXH64 verification, `max_out` limit).

### `std/deflate.kn` (zero-stdio, zero-POSIX)

* **One-shot API** (appends to `out`; decoders fail with `ErrOverflow` past `max_out` and reject bad checksums, truncated input, and invalid codes): `inflate_raw (read src) max_out (inout out) -> ResUnit`, `deflate_raw (read src) level (inout out)` (level 0 = stored, 1–3 greedy, 4–9 lazy matching), `zlib_compress`/`zlib_decompress`, `gzip_compress`/`gzip_decompress` (supports concatenated members).
* **Checksums**: `adler32_buf`, `adler32_update`, `gzip_crc32_buf`, `gzip_crc32_update`.

### `std/regex.kn` (zero-stdio, zero-POSIX)

* **Syntax**: literals, `.`, `[a-z]`, `[^...]`, `\d \w \s \D \W \S`, `^ $`, `\b \B`, `(...)` (numbered from 1), `(?:...)`, `|`, `* + ? {n} {n,} {n,m}` (`m <= 1000`) and lazy `*? +? ?? {n,m}?`, `\n \t \r \f \v \0 \xHH`, leading `(?i)` (ASCII case-insensitive). Byte-oriented.
* **API**: `regex_compile_str`/`regex_compile -> (Res Regex)` (`ErrSyntax`, or `ErrOverflow` past 50,000 instructions), `regex_free`, `regex_group_count`, `regex_is_match`/`regex_is_match_str`, `regex_full_match`, `regex_find (read re) (read text) start -> (Opt StrSpan)`, `regex_captures (read re) (read text) start (inout caps) -> Bool` (`2*(groups+1)` offsets, unset = `0xFFFFFFFF`), `regex_count`, `regex_replace_all (read re) (read text) (read repl) (inout out) -> U32` (`$0`..`$9`, `$$`).
* **Semantics**: leftmost-first (RE2/Perl style), O(`len(text) × len(program)`) with no backtracking.

```lisp
(import "std/regex.kn")

(fn year_of (params (read text (DynBuf U8))) (ret U32)
  (body
    (match (regex_compile_str "(\\d{4})-(\\d{2})-(\\d{2})")
      ((Err _) (return 0))
      ((Ok re)
        (let (1 caps) (dbuf_new U32 8))
        (var year U32 0)
        (if (regex_captures (read re) (read text) 0 (inout caps))
          (then (assign year (sub32 (dbuf_get caps 3) (dbuf_get caps 2)))))
        (dbuf_free caps)
        (regex_free re)
        (return year)))))
```

### `std/bignum.kn`, `std/rsa.kn`, `std/ecdsa.kn`

* **Big numbers** (little-endian `(DynBuf U32)` limbs, fixed width): `bn_from_hex`, `bn_from_be`, `bn_to_be`, `bn_cmp`/`bn_eq`/`bn_lt`, `bn_add_in`/`bn_sub_in`, `bn_mont_new (read n) -> (Res BnMont)` (odd modulus), `bn_mod_pow_in`, `bn_mod_add_in`, `bn_mod_sub_in`, `bn_mont_inv_prime_in`, `bn_mont_free`.
* **RSA** (verification only, 1024–8192-bit moduli): `rsa_key_from_der` (PKCS#1 `RSAPublicKey`), `rsa_key_from_be`, `rsa_verify_pkcs1v15 (read key) hid (read digest) (read sig) off len`, `rsa_verify_pss` (MGF1, salt length = hash length), `rsa_key_free`. Hash IDs: `pki_sha256`, `pki_sha384`, `pki_sha512`, with `pki_hash`/`pki_hash_span`.
* **ECDSA** (verification only): `ecdsa_verify curve (read key) koff klen (read digest) (read sig) off len` with `ec_p256`/`ec_p384`, uncompressed SEC1 point, and DER `Ecdsa-Sig-Value`.
* All three verify public inputs only (not constant-time).

### `std/x509.kn`

* **Encodings**: `x509_push_pem` (Base64 is in `std/crypto.kn`), `der_read`/`der_expect` (`DerItem`), `x509_parse_time`, `x509_push_time`.
* **Certificates**: `x509_parse (read b) off len -> (Res X509Cert)` (validity as `U64` Unix seconds, `key_kind` `x509_key_rsa`/`x509_key_ec`/`x509_key_ed25519`, `sig_scheme`, `is_ca`, `path_len`, `key_usage`, `eku`, SAN and `nameConstraints` spans), `x509_subject_cn`, `x509_is_self_issued`, `x509_verify_sig`, `x509_signed_by`.
* **Pools (`CertPool linear`)**: `certpool_new`, `certpool_add_der`, `certpool_add_pem -> U32`, `certpool_count`, `certpool_cert`, `certpool_push_der`, `certpool_contains`, `certpool_free`.
* **Validation**: `x509_verify_chain (read chain) (read roots) (read host) now -> X509Status` and `x509_verify_chain_str` (leaf first, depth-first path building up to 16 certificates). `X509Status` codes: `X509Ok` (0), `X509Empty` (1), `X509BadEncoding` (2), `X509Expired` (3), `X509UnknownIssuer` (4), `X509BadSignature` (5), `X509NotCa` (6), `X509PathLen` (7), `X509KeyUsage` (8), `X509ExtKeyUsage` (9), `X509HostMismatch` (10), `X509NameConstraint` (11), `X509UnsupportedAlg` (12), `X509CriticalExt` (13), `X509TooDeep` (14) (`x509_status_id`, `x509_status_from_id`, `x509_status_is_ok`, `x509_status_str`).
* **Certificate builder** (tests and private PKIs): `x509_make_ed25519_cert` with flags `x509_mk_ca`, `x509_mk_server_auth`, `x509_mk_client_auth`, `x509_mk_nc_permit`/`x509_mk_nc_exclude`, `x509_mk_wrong_ku`, `x509_mk_unknown_crit`.

### `std/https.kn`

* **Roots**: `certpool_add_pem_file`/`certpool_add_pem_file_str -> (Res U32)`, `certpool_add_system_roots -> U32` (`$SSL_CERT_FILE` if set, else the first existing bundle among `/etc/ssl/cert.pem`, `/etc/ssl/certs/ca-certificates.crt`, `/etc/pki/tls/certs/ca-bundle.crt`, `/etc/ssl/ca-bundle.pem`), `https_now -> U64`. `https_get_system` / `https_get_system_str` load system roots and fetch in one call (`KERNITE_LIVE=1` in `tests/run_tests.sh` runs `tests/live/https_live.kn` against real hosts).
* **Client**: `https_get`, `https_get_str`, `https_get_with_headers_str`, `https_post_str`, `https_put_str`, `https_delete_str`, `https_request`, `https_request_with_config`, `https_request_method` (all HTTP methods, custom headers, request bodies, `Content-Length` or `chunked`, `SO_RCVTIMEO`/`SO_SNDTIMEO`, gzip/deflate decoding), unified `http_client_fetch` (`http://` + `https://`), `https_connect`, `https_connect_timed`, `https_parse_url`.
* **Messages over `TlsConn`**: `https_send_request`, `https_send_request_chunked`, `https_read_request`, `https_send_response`, `https_send_response_chunked`, `https_read_response`, `https_decode_body`, `https_msg_state`.
* **Server**: `https_accept`, `https_accept_timed`, `https_serve_once`, `https_serve_once_timed` where `handler : (Fn ((read HttpRequest) (inout HttpResponse)) Unit)`.

```lisp
(import "std/https.kn")

(fn fetch_status (params (w url Str)) (ret U32)
  (body
    (let (1 roots) (certpool_new))
    (let (w _n) (certpool_add_system_roots (inout roots)))
    (let (1 status) (dbuf_new U32 1))
    (var code U32 0)
    (match (https_get_str url (read roots) (https_now) (inout status))
      ((Err _))
      ((Ok resp) (assign code (get resp status)) (http_resp_free resp)))
    (dbuf_free status)
    (certpool_free roots)
    (return code)))
```

### `std/env.kn`

* **Environment**: `env_get (read name) (inout out) -> Bool`, `env_has`, `env_get_str -> (Res (DynBuf U8))`, `env_get_or (name default) -> (DynBuf U8)`, `env_parse_u32`/`env_get_u32`, `env_parse_bool`/`env_get_bool` (`1/true/yes/on`, `0/false/no/off`).
* **Signals as pollable flags** (C handler only sets a `volatile sig_atomic_t` mask): `sig_watch mask -> ResUnit` (`sig_int`/`sig_term`/`sig_hup`/`sig_pipe_ignore`), `sig_watch_shutdown`, `sig_pending -> U32`, `sig_shutdown_requested -> Bool`, `sig_take -> U32`, `sig_raise which -> ResUnit`. Signals interrupt `poll_wait` (`Ok 0`), allowing graceful shutdown on the next loop iteration.

### `std/ws.kn` (RFC 6455)

* **Handshake**: `ws_accept_key`, `ws_client_key`, `ws_client_request`, `ws_server_check_request`, `ws_server_response`, `ws_check_server_response`.
* **Frame codec**: `ws_frame_write`, `ws_frame_write_with_mask`, `ws_frame_parse -> WsParse` (`WsNeedMore` / `WsBad` / `WsFrame WsFrameHead`), `ws_frame_payload`, `ws_utf8_valid`, opcodes (`ws_op_text`, ...), close codes (`ws_close_normal`, ...).
* **Connections (`WsConn linear`)**: `ws_connect`, `ws_connect_str`, `ws_accept`, `ws_upgrade`, `ws_conn_new`, `ws_socket`, `ws_close`, `ws_shutdown`.
* **Sending & receiving (`ws://`)**: `ws_send_text`/`ws_send_text_str`, `ws_send_binary`, `ws_send_ping`, `ws_send_pong`, `ws_send_close`, `ws_send_frame`; linear `WsEvent` (`WsText`, `WsBinary`, `WsPing`, `WsPong`, `WsClosed`, `ws_event_free`); blocking `ws_recv` and event-loop `ws_feed` + `ws_next` (automatic pong replies, continuation reassembly, UTF-8 validation, close echo).
* **Secure WebSockets (`wss://` over verified TLS 1.3)**: `ws_parse_url` (`WsUrl`), linear `WssConn`, client `wss_connect`, `wss_connect_str`, `wss_connect_timed`, `wss_connect_url`, `wss_connect_url_str`, `wss_client_handshake`; server `wss_accept`, `wss_accept_timed`, `wss_server_handshake`, `wss_upgrade`; messaging `wss_send_text`/`wss_send_text_str`, `wss_send_binary`, `wss_send_ping`, `wss_send_pong`, `wss_send_close`, `wss_send_frame`, `wss_feed`, `wss_next`, `wss_recv`, `wss_shutdown`, `wss_close`, `wss_socket`, `wss_cipher_suite`.

### `std/time.kn`

* **Types**: `DateTime (year month day hour min sec)` and `(Res DateTime)`.
* **Clocks**: `time_unix_sec` (`U32`), `time_mono_ms` (`U64`), `time_elapsed_ms` (`U64`), `time_mono_us` (`U64`), `time_elapsed_us` (`U64`).
* **Calendar and ISO-8601 UTC (`U32` `1970-01-01T00:00:00Z` – `2106-02-07T06:28:15Z`)**: `time_is_leap_year`, `time_days_in_year`, `time_days_in_month`, `time_from_unix_sec`, `time_to_unix_sec`, `time_format_iso8601`, `time_parse_iso8601_buf`, `time_parse_iso8601_str`.

### `std/math3d.kn` (zero-stdio, zero-POSIX)

* **Constants & scalar math**: `MATH_PI`, `MATH_TAU`, `MATH_HALF_PI`, `MATH_DEG2RAD`, `MATH_RAD2DEG`, `f64_clamp`, `f64_lerp`, `f64_approx_eq`, `f64_wrap_angle`.
* **IEEE 754 `f32`/`f16` & little-endian binary pack/unpack**: exact round-to-nearest-ties-to-even `f64_to_f32_bits`/`f32_bits_to_f64` and `f64_to_f16_bits`/`f16_bits_to_f64` (subnormals, signed zero, Inf, NaN), `pack_{u16,u32,i32,u64,f16,f32,f64}_le`, and bounds-checked `unpack_{u16,u32,i32,u64,f16,f32,f64}_le -> (Opt T)`.
* **3D geometry**: `Vec2` (`vec2_*`), `Vec3` (`vec3_*`, `vec3_dist_xz`, `vec3_project`, `vec3_reflect`, `vec3_closest_on_segment`, `vec3_dist_point_segment_sq`, `vec3_segment_intersects_sphere`), and `Quat (x y z qw)` (`quat_identity`, `quat_norm`, `quat_conj`, `quat_inv`, `quat_mul`, `quat_rotate_vec3`, `quat_from_axis_angle`, `quat_from_euler_yxz`, `quat_slerp`, `quat_approx_eq`).

### `std/pager.kn`

* **Format and checksums**: fixed **4096 B** pages (`pager_page_size`), `crc32_buf_range`, `crc32_buf` (IEEE 802.3, 256-entry table on `Pager`), coalesced single-write WAL commits at `<path>-wal` with CRC32 frames and automatic crash recovery.
* **Durability, freelist, auto-checkpoint, page cache & stats**: `PagerSync` (`SyncFull` default, `SyncNormal` for SQLite-WAL-style deferred sync), configurable WAL auto-checkpoint threshold (default 256 frames), bounded 512-page cache with zero-copy offset lookup (`pager_get_cached_off`), backward-compatible transactional persistent freelist (`pager_free_page`, automatically reused by `pager_alloc_page`), atomic WAL-logged compaction (`pager_reset_for_compact` + `io_truncate` in `pager_checkpoint`), and lightweight `PagerStats`.
* **Linear API**: `Pager`, `(Res Pager)` (`res_pager_free`), `PagerStats`, `pager_open_buf`, `pager_open_str`, `pager_close`, `pager_page_count`, `pager_free_count`, `pager_stats`, `pager_meta0..2`, `pager_commit_seq`, `pager_checkpoint_seq`, `pager_wal_frames`, `pager_in_tx`, `pager_set_sync_mode`, `pager_sync_mode`, `pager_set_auto_checkpoint`, `pager_auto_checkpoint`, `pager_get_cached_off`, `pager_begin_tx`, `pager_reset_for_compact`, `pager_set_meta`, `pager_alloc_page`, `pager_free_page`, `pager_read_page`, `pager_write_page`, `pager_rollback_tx`, `pager_commit_tx`, `pager_checkpoint`.

### `std/db.kn`

* **Types**: `DbColType` (`DbNull`, `DbInt`, `DbText`, `DbBool`), `Db linear`, `(Res Db)` (`res_db_free`), `DbResult linear`, `(Res DbResult)` (`db_result_free`, `res_db_result_free`).
* **Connection, tuning, compaction, stats, and transactions**: `db_open_buf`, `db_open_str`, `db_close`, `db_set_sync_mode`, `db_set_auto_checkpoint`, `db_wal_frames`, `db_checkpoint_seq`, `db_index_count`, `db_page_count`, `db_free_pages`, `db_pager_stats`, `db_stats` (`DbStats`), `db_begin`, `db_commit`, `db_rollback`, `db_checkpoint`, `db_vacuum`.
* **Persistent KV (unlimited value/key size via overflow pages)**: `db_kv_put_buf`, `db_kv_put_str`, `db_kv_get_buf`, `db_kv_get_str`, `db_kv_delete_buf`, `db_kv_delete_str`, `db_kv_count`.
* **SQL engine**: `db_exec`, `db_exec_buf` (`CREATE/DROP TABLE`, `CREATE/DROP INDEX`, `PRAGMA synchronous = NORMAL|FULL`, `PRAGMA wal_autocheckpoint = N`, `VACUUM`, `INSERT`, `SELECT ... [WHERE ...] [ORDER BY ... [ASC|DESC]] [LIMIT ...] [OFFSET ...]`, `SELECT COUNT(*)`, `UPDATE`, `DELETE`, `BEGIN`, `COMMIT`, `ROLLBACK`, `CHECKPOINT`) with transparent overflow pages for rows > 4,064 B (backward compatible with v0.7–v0.9 databases), in-place tombstone coalescing & slot reuse, automatic empty-page & overflow-chain reclamation to the freelist, crash-safe `db_vacuum` / SQL `VACUUM`, automatic in-memory PK & secondary indexes, zero-copy cached page reads, and in-place `UPDATE`.
* **Reading results**: `db_result_rows_affected`, `db_result_col_count`, `db_result_row_count`, `db_result_col_name_push`, `db_result_cell_type`, `db_result_cell_is_null`, `db_result_cell_sint`, `db_result_cell_u32`, `db_result_cell_bool`, `db_result_cell_text_push`.

```lisp
(import "std/db.kn")

(fn main (params) (ret U32)
  (body
    (let (1 dr) (db_open_str "/tmp/example.db"))
    (match dr
      ((Err _) (return 1))
      ((Ok db)
        (let (1 r1) (db_exec (inout db) "CREATE TABLE t (id INT PRIMARY KEY, name TEXT)"))
        (res_db_result_free r1)
        (let (1 r2) (db_exec (inout db) "INSERT INTO t VALUES (1, 'kernite')"))
        (res_db_result_free r2)
        (let (1 q) (db_exec (inout db) "SELECT id FROM t WHERE id = 1"))
        (var val U32 99)
        (match q
          ((Err _) (assign val 2))
          ((Ok res)
            (let (w ov) (db_result_cell_u32 (read res) 0 0))
            (assign val (opt_u32_unwrap_or ov 99))
            (db_result_free res)))
        (db_close db)
        (return val)))))
```

### `std/chan.kn` (POSIX `pthread`)

* **Built-in linear channel types**: `(Sender T)`, `(Receiver T)`, `(ChanPair T)`, `(ChanMsg T)`, `(ChanSend T)`, `(ChanTryRecv T)`, `(ChanTrySend T)` backed by bounded ring buffers (`chan_new`, `chan_send`, `chan_try_send`, `chan_recv`, `chan_try_recv`, `chan_sender_clone`, `chan_receiver_clone`, `chan_sender_close`, `chan_receiver_close`, `chan_len`, `chan_cap`).
* **Typed `U32` & `U64` helpers**: `chan_u32_new`, `chan_u32_send`, `chan_u32_try_send`, `chan_u32_recv`, `chan_u32_try_recv`, `chan_u32_drain_sum`; `chan_u64_new`, `chan_u64_send`, `chan_u64_try_send`, `chan_u64_recv`, `chan_u64_try_recv`, `chan_u64_drain_sum`.
* **Zero-copy linear-bytes (`(DynBuf U8)`) helpers**: `chan_bytes_new`, `chan_bytes_send` (consumes buffer linearly, returning `(ChanRejected buf)` if closed), `chan_bytes_recv`, `chan_bytes_close_drain`.

### `std/thread.kn` (POSIX `pthread`)

* **Runtime utilities**: `cpu_count`, `sleep_ms`, `thread_yield_now`, `thread_id`, `ChunkRange`, `chunk_range`, `worker_count_for`.
* **Structured zero-copy parallel combinators** (built on `thread_scope` + `scope_spawn`): `par_reduce_u64`, `par_reduce_bytes_u64`, `par_reduce_u32_buf`, `par_for_ranges`.
* **Linear worker pools**:
  * `ThreadPool linear` (`PoolTask`): `threadpool_new`, `threadpool_submit`, `threadpool_worker_count`, `threadpool_shutdown` (mandatory linear cleanup).
  * `ComputePool linear` (`ComputeTask`, `ComputeResult`): `computepool_new`, `computepool_submit`, `computepool_try_submit`, `computepool_recv`, `computepool_try_recv`, `computepool_shutdown`.

### `std/ui.kn` & `std/ui_sw.kn` (zero-stdio, zero-POSIX)

Architecture: **1 Pure Kernite Core + Thin Swappable Backends** (see [`docs/ui.md`](../docs/ui.md) for the full `DrawCmd` + `UiEvent` ABI contract and backend migration guide).

* **Core (`std/ui.kn`)**:
  * **Lifecycle & theming**: `UiContext linear` (`ui_new`, `ui_free`, `ui_begin_frame`, `ui_end_frame`, `ui_set_theme`, `ui_theme_dark`, `ui_theme_light`, `ui_id`, `ui_id_index`).
  * **2-pass Flexbox layout**: `UiLayout` (`UiLayoutRow`/`UiLayoutColumn`/`UiLayoutStack`), `UiSize` (`UiSizeFit`/`UiSizeFixed`/`UiSizeGrow`), `UiEdge` (`ui_edge_all`/`ui_edge_xy`), `UiAlign`, `UiJustify`, `UiStyle` (`ui_style_default`/`ui_style_row`/`ui_style_col`/`ui_style_stack`).
  * **Normalized `UiEvent` contract**: `UiEvtPointerMove`, `UiEvtPointerDown`, `UiEvtPointerUp`, `UiEvtScroll` (positive `dy` scrolls down in logical px), `UiEvtKeyDown`/`UiEvtKeyUp` (`UI_KEY_*`), `UiEvtText` (codepoint), `UiEvtResize`, plus mobile multitouch events `UiEvtTouchDown` (`9`), `UiEvtTouchMove` (`10`), `UiEvtTouchUp` (`11`), and `UiEvtTouchCancel` (`12`) (`ui_event_touch_down`/`move`/`up`/`cancel`). `UiEvent` appends `pointer_id: U32` and `pressure: F32` (fields 10–11; `ui_event_*` constructors are unaffected); `UiTouchPoint` tracks active fingers in `UiContext.touches` (`ui_touch_count`, `ui_touch_get`, `ui_touch_find`). Removing the primary touch (`index 0`) promotes touch `1 -> 0` without triggering a spurious click (`pointer_down` resets to `false`). Also includes `safe_area: UiEdge` (`ui_set_safe_area`, `ui_safe_area`), `dpi_scale: F32` (`ui_set_dpi_scale`, `ui_dpi_scale`, non-positive/NaN → `1.0`), `ui_push_event`, `ui_is_hovered`, `ui_is_active`, `ui_is_focused`, `ui_was_clicked`, `ui_scroll_offset`, `ui_find_rect`.
  * **Base widgets**: `ui_begin_box`, `ui_begin_panel`, `ui_begin_row`, `ui_begin_column`, `ui_begin_stack`, `ui_begin_card`, `ui_begin_scroll`, `ui_end`, `ui_text`, `ui_text_buf`, `ui_text_styled`, `ui_button`, `ui_checkbox`, `ui_progress`, `ui_input`, `ui_image`, `ui_spacer`.
  * **Backend-agnostic `DrawCmd` contract**: flat `(DynBuf DrawCmd)` + `(DynBuf U8)` `text_pool` (`ui_cmd_count`, `ui_cmd_get`, `ui_text_pool_len`, `ui_text_pool_get`) with 6 command kinds: `DrawCmdRect` (0), `DrawCmdBorder` (1), `DrawCmdText` (2), `DrawCmdClipPush` (3), `DrawCmdClipPop` (4), `DrawCmdImage` (5); colors packed `0xRRGGBBAA`.
* **Software backend (`std/ui_sw.kn`, Embedded & GPU-less tests)**:
  * `UiFramebuffer linear` (`ui_sw_fb_new`, `ui_sw_fb_free`, `ui_sw_fb_resize`, `ui_sw_fb_clear`, `ui_sw_fb_get_pixel`, `ui_sw_fb_set_pixel`, `ui_sw_blit_rgba`).
  * Rasterizer: `ui_sw_render`, `ui_sw_render_cmds`, `ui_sw_glyph_row` (built-in 8×8 ASCII 32..126 bitmap font, rounded rects, alpha blending, clip stack).
  * Embedded SPI / DMA `RGB565`: `ui_sw_rgb_to_rgb565`, `ui_sw_rgba_to_rgb565`, `ui_sw_fb_to_rgb565_be`, `ui_sw_fb_to_rgb565_le`, `ui_sw_fb_to_rgb565_u16`.
  * Image export (0 external deps): `ui_sw_encode_ppm` (binary `P6`), `ui_sw_encode_png` (RFC 2083 8-bit RGBA PNG via `std/deflate.kn`).
* **Interactive desktop demo**: [`examples/ui_demo/`](../examples/ui_demo/) pairs a 100% pure Kernite app (`demo.kn`) with an isolated ~320-line C99 Sokol Metal adapter (`sokol_ui_adapter.c`) that can be replaced later by native Kernite GPU/WASM backends without changing app or `std/ui.kn` code.

---

## Future Directions

Potential additions under consideration: X.509 CRL/OCSP revocation, P-521 and Ed448 curves, TLS client certificates, TLS `KeyUpdate`, and session resumption.

### Transactional Mail & Extended PKI/TLS Additions

* `std/dns.kn`: EDNS0, `TC=1` automatic TCP fallback, CSPRNG TXID & source validation, `NXDOMAIN`/`NoData`/`TempFail` status, `MX`/`TXT`/`A`/`AAAA`/`PTR`/`CNAME`, RFC 7505 Null MX.
* `std/bignum.kn`, `std/rsa.kn`, `std/ecdsa.kn`, `std/x509.kn`: constant-time Montgomery mul/pow (`with_hardware_dit`), RSA-2048..4096 keygen/PEM/PKCS#8/PKCS#1 & blinded Garner CRT + Bellcore fault-check signing (PKCS#1 v1.5 & PSS), ECDSA P-256 keygen/PEM/signing & ECDHE P-256, IPv6 SAN matching, RSA & ECDSA X.509 cert builders.
* `std/tls.kn`: TLS 1.3 `TLS_AES_256_GCM_SHA384` (`0x1302`) + dual `x25519`/`secp256r1` `key_share`, TLS 1.2 client & server (AEAD ECDHE suites only), RFC 7627 EMS, RFC 5746 `renegotiation_info`, RFC 8446 downgrade sentinel, RFC 7507 `TLS_FALLBACK_SCSV`, multi-identity SNI (`TlsServerConfig`), `STARTTLS` upgrade (`tls_client_upgrade`, `tls_server_upgrade_ex`).
* `std/mime.kn`: RFC 5322/MIME parse & build with strict limits, header-injection defense, QP/base64 76-col, RFC 2047 UTF-8/Latin-1/Win-1252, RFC 2231 `filename*`, filename sanitization, RFC 3464 DSN build/parse.
* `std/dkim.kn`: RFC 6376 / RFC 8301 `rsa-sha256` (default min 2048-bit) and RFC 8463 `ed25519-sha256` sign & verify, `from` oversigning, bottom-up duplicate match, revoked `p=` and `i=`/`d=` checks.
* `std/spf.kn`: RFC 7208 IPv4/IPv6 CIDR, mechanisms/qualifiers/`redirect=`/macros, 10 DNS lookup & 2 void lookup limits, duplicate `v=spf1` PermError.
* `std/dmarc.kn`: RFC 7489 DMARC with embedded Mozilla Public Suffix List (MPL-2.0, 10,637 punycode rules in `<= 3400`-byte C99 literals), strict/relaxed alignment, `p=`/`sp=`, sanitized `Authentication-Results`.
* `std/smtp.kn`: RFC 5321/3207 client & server with bare CR/LF/NUL anti-smuggling rejection (strict `<CRLF>.<CRLF>`), dot-stuffing, and `STARTTLS` pipelining guard.
