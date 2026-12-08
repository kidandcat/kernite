# Kernite standard library (`std/`)

Standard library **100% built in pure Kernite**, with no `extern` to third-party C libraries and no GC or RC, statically verified through QTT linearity + *Mutable Value Semantics* (MVS) and compiled to **strict C99** (`-std=c99 -Wall -Werror -pedantic`).

## Design principles

1. **Everything built in pure Kernite**: data structures, parsers, hash tables, serializers, cryptographic algorithms (SHA-256, SHA-512/384, HMAC, HKDF, PBKDF2, ChaCha20-Poly1305 AEAD, AES-128/256 + GCM, X25519 and Ed25519), HTTP/1.1, the RFC 1035 DNS resolver, the RFC 8446 TLS 1.3 handshake and record layer, DEFLATE/zlib/gzip (`std/deflate`), regular expressions on a Pike VM (`std/regex`), big-number RSA and ECDSA verification (`std/bignum`, `std/rsa`, `std/ecdsa`), X.509 chain validation (`std/x509`), HTTPS client and server (`std/https`), ISO-8601 calendar arithmetic (`std/time`), paging with a CRC32 Write-Ahead Log (`std/pager`) and the SQL + KV relational engine (`std/db`) are written entirely in `.kn`. Only unavoidable operating-system operations (console/file/random-access I/O, `fsync`/`truncate`, reading `/dev/urandom`, the system clock and blocking TCP/UDP sockets with timeouts) use minimal compiler primitives (`File`, `Socket`, `time_now_*`).
2. **Leak-free linear ownership (`0 leaks` guaranteed at compile time)**: every resource that holds heap memory, a file or a descriptor (`DynBuf`, `File`, `Socket`, `IntMap`, `StrMap`, `JsonDoc`, `Sha256State`, `Sha512State`, `EdPoint`, `HttpHeaders`, `HttpRequest`, `HttpResponse`, `DnsMessage`, `TlsClientPending`, `TlsServerPending`, `TlsConn`, `Pager`, `Db`, `DbResult`, `Inflater`, `Regex`, `BnMont`, `RsaKey`, `EcPoint`, `CertPool`, and all linear `Res*`) is a `linear` type that must be consumed or freed deterministically (`*_free`, `sha256_final`, `sha512_final`, `sha384_final`, `fs_close`, `tcp_close`, `udp_close`, `tls_close`, `pager_close`, `db_close`, `db_result_free`, `regex_free`, `bn_mont_free`, `rsa_key_free`, `certpool_free`, exhaustive `match`).
3. **Clean layers and optional zero-runtime**:
   * `std/result.kn` is 100% *zero-heap* and *zero-stdio* (emits no `malloc`, `free`, `<stdlib.h>` or `<stdio.h>`).
   * `std/str.kn`, `std/map.kn`, `std/json.kn`, `std/sha512.kn`, `std/aes.kn`, `std/curve25519.kn`, `std/deflate.kn`, `std/regex.kn`, `std/bignum.kn` and `std/ecdsa.kn` are pure C99 **without `<stdio.h>` or POSIX** (`_POSIX_C_SOURCE = 0`, `<stdio.h> = 0`).
   * `std/crypto.kn` stays pure ISO C99 (it uses `/dev/urandom` via `<stdio.h>` in `crypto_random_bytes`; zero `_POSIX_C_SOURCE` and zero network dependency).
   * `#define _POSIX_C_SOURCE 200112L` is only emitted when the program uses `Socket`, `io_fsync`, `io_truncate` or `time_now_mono_ms`; `<unistd.h>` only for `Socket`, `io_fsync` or `io_truncate`; `<sys/time.h>` only for `Socket`; `<time.h>` only for `time_now_unix_sec` or `time_now_mono_ms`.
4. **Collision-free namespaces**: all `enum` constructors and functions carry module prefixes (`err_code_*`, `ord_*`, `sint_*`, `opt_*`, `res_*`, `byte_*`, `str_*`, `buf_*`, `span_*`, `hash_*`, `intmap_*`, `strmap_*`, `json_*`, `stdout_*`, `stderr_*`, `stdin_*`, `cli_*`, `fs_*`, `sha256_*`, `hmac_sha256_*`, `crypto_*`, `hkdf_*`, `pbkdf2_*`, `chacha20_*`, `poly1305_*`, `aead_*`, `u64_*`, `sha512_*`, `sha384_*`, `hmac_sha512_*`, `hmac_sha384_*`, `aes*`, `x25519_*`, `ed25519_*`, `ed_point_*`, `net_*`, `tcp_*`, `udp_*`, `http_*`, `dns_*`, `tls*`, `time_*`, `crc32_*`, `pager_*`, `db_*`, `sql_*`, `adler32_*`, `gzip_*`, `zlib_*`, `inflate_*`, `deflate_*`, `regex_*`, `bn_*`, `rsa_*`, `ec_*`, `ecdsa_*`, `pki_*`, `base64_*`, `der_*`, `x509_*`, `certpool_*`, `https_*`, `poll_*`, `nbio_*`, `env_*`, `sig_*`, `sha1_*`, `ws_*`, `chan_*`, `cpu_count`, `sleep_ms`, `thread_*`, `chunk_*`, `par_*`, `threadpool_*`, `computepool_*`), so all **28 modules** can be imported together (including diamond deduplication from subdirectories).
5. **UB-free C99**: no shifts `>= 32`, no arithmetic with undefined overflow (native `U64` with wrapping `add64`/`shr64` in `std/sha512.kn`; Poly1305 in 13 limbs × 10 bits in pure `U32`; $\mathbb{F}_{2^{255}-19}$ in 32 radix-$2^8$ limbs in `std/curve25519.kn`; decimal/hex parsing and `DateTime` → Unix conversion with `ErrOverflow` detection), explicit output limits on every decompressor (`max_out`), linear-time regex matching (no backtracking), constant-time operations (`crypto_ct_eq`, `aes_ct_eq`, `fe_cswap`, `fe_cmov`, `ed_point_cmov`), strict validation of Ed25519 scalars/points ($S < \ell$, $y < p$), jump limits on DNS pointers (max. 64) and CRC32 checks on pages/WAL.

---

## Modules available in v1..v0.8.0 (28 modules, 24,735 lines)

| Module | Lines | Dependencies | Summary |
|---|---:|---|---|
| [`result.kn`](result.kn) | 349 | *(none — zero-heap)* | `ErrCode`, `Ord`, signed integers `SInt`, `Opt*` and `Res*` |
| [`str.kn`](str.kn) | 1,104 | `result.kn` | `StrSpan`, `(Opt (DynBuf U8))`, `(Res (DynBuf U8))`, ASCII, comparison, search, slicing, parsing and formatting, FNV-1a |
| [`map.kn`](map.kn) | 914 | `result.kn`, `str.kn` | `IntMap` (`U32 -> U32`) and `StrMap` (`String -> U32`) with open addressing and compaction |
| [`json.kn`](json.kn) | 1,454 | `result.kn`, `str.kn` | RFC 8259 parser, linear `JsonDoc` arena, builder/accessors and compact/pretty serializer |
| [`io.kn`](io.kn) | 192 | `result.kn`, `str.kn` | `stdout`/`stderr`/`stdin` (`stdin_read_line` CRLF/LF) and CLI arguments |
| [`fs.kn`](fs.kn) | 304 | `result.kn`, `str.kn` | Linear `(Res File)`, read/write/append/copy/remove and paths |
| [`crypto.kn`](crypto.kn) | 1,864 | `result.kn`, `str.kn` (+ `<stdio.h>` CSPRNG) | SHA-256, HMAC-SHA-256, CSPRNG, hex, Base64 (RFC 4648), SHA-1 (RFC 3174, for WebSockets only), `crypto_ct_eq`, HKDF-SHA-256 (RFC 5869), PBKDF2-HMAC-SHA256 (RFC 6070), ChaCha20 + Poly1305 + AEAD (RFC 8439) |
| [`sha512.kn`](sha512.kn) | 461 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | FIPS 180-4 SHA-512 and SHA-384, HMAC-SHA-512 and HMAC-SHA-384 (RFC 4231) on native `U64` |
| [`aes.kn`](aes.kn) | 782 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | FIPS 197 AES-128 and AES-256 (block + key expansion) and NIST SP 800-38D GHASH + AES-128/256-GCM |
| [`curve25519.kn`](curve25519.kn) | 1,214 | `result.kn`, `str.kn`, `sha512.kn` *(zero-stdio/POSIX)* | $\mathbb{F}_{2^{255}-19}$ arithmetic in 32 limbs, RFC 7748 X25519 and RFC 8032 Ed25519 (`EdPoint linear`) |
| [`net.kn`](net.kn) | 399 | `result.kn`, `str.kn` (+ POSIX `Socket`, `poll(2)`) | Linear `(Res Socket)`, IPv4/loopback, TCP (`tcp_*`, `tcp_listen_reuseport_*` for `SO_REUSEPORT` share-nothing servers), UDP (`udp_*`), `net_set_timeout_ms`, non-blocking I/O (`tcp_*_nb`, `NbIo`) and a linear `PollSet` over `poll(2)` |
| [`http.kn`](http.kn) | 1,196 | `result.kn`, `str.kn`, `net.kn` | Linear `HttpHeaders`, `HttpRequest`, `HttpResponse`, `(Res HttpRequest)`/`(Res HttpResponse)`, HTTP/1.1 parser/serializer (`Content-Length` and `Transfer-Encoding: chunked`), client/server over `Socket` |
| [`dns.kn`](dns.kn) | 648 | `result.kn`, `str.kn`, `crypto.kn`, `net.kn` | RFC 1035 binary codec (compression pointers and loop rejection), linear `DnsMessage` and UDP `A` resolver (`dns_query_udp_a`) |
| [`tls.kn`](tls.kn) | 2,241 | `result.kn`, `str.kn`, `crypto.kn`, `aes.kn`, `curve25519.kn`, `net.kn`, `x509.kn` | TLS 1.3 (RFC 8446): key schedule, AEAD record layer (`0x1301` and `0x1303`), client/server handshake; the client either pins an Ed25519 key or validates the server chain against roots (RSA-PSS, ECDSA P-256/P-384 and Ed25519 `CertificateVerify`); the server sends a full chain |
| [`deflate.kn`](deflate.kn) | 1,193 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | RFC 1951 DEFLATE (inflate with an output limit; LZ77 + hash-chain encoder emitting stored/fixed/dynamic blocks), RFC 1950 zlib, RFC 1952 gzip (multi-member), Adler-32, CRC-32 |
| [`regex.kn`](regex.kn) | 935 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | Regular expressions compiled to a Thompson NFA and run on a Pike VM (linear time, leftmost-first, captures, lazy/counted quantifiers, `(?i)`, `\b`, replace) |
| [`bignum.kn`](bignum.kn) | 349 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | Fixed-width unsigned big integers in 32-bit limbs, Montgomery multiplication (`BnMont linear`), modular exponentiation and inversion |
| [`rsa.kn`](rsa.kn) | 303 | `bignum.kn`, `crypto.kn`, `sha512.kn` | RSA public keys (PKCS#1 DER), RSASSA-PKCS1-v1_5 and RSASSA-PSS verification with SHA-256/384/512 (`pki_hash*`) |
| [`ecdsa.kn`](ecdsa.kn) | 395 | `bignum.kn` *(zero-stdio/POSIX)* | ECDSA verification on NIST P-256 and P-384 (Jacobian coordinates, DER signatures) |
| [`x509.kn`](x509.kn) | 1,292 | `rsa.kn`, `ecdsa.kn`, `curve25519.kn`, `crypto.kn` | PEM, DER reader, X.509 v3 parser, linear `CertPool`, chain validation (`x509_verify_chain`: validity, RSA PKCS#1 v1.5/ECDSA/Ed25519 signatures, basicConstraints, pathLen, key usage, serverAuth EKU, DNS/IPv4 SAN with wildcards, dNSName nameConstraints, critical extensions) and an Ed25519 certificate builder |
| [`https.kn`](https.kn) | 375 | `tls.kn`, `http.kn`, `x509.kn`, `deflate.kn`, `fs.kn`, `time.kn`, `env.kn` | HTTPS client (`https_get`, `https_get_system`, `https_request`: verified TLS 1.3, SNI, gzip/deflate bodies, PEM roots or the system bundle via `$SSL_CERT_FILE`; verified live against `api.steampowered.com`) and server (`https_accept`, `https_serve_once` with a `Fn` handler) |
| [`env.kn`](env.kn) | 137 | `result.kn`, `str.kn` (+ `getenv`, `sigaction`) | Environment variables (`env_get`, `env_get_u32`, `env_get_bool`, defaults) and pollable signal flags (`sig_watch_shutdown`, `sig_shutdown_requested`, `sig_take`; SIGINT/SIGTERM/SIGHUP, SIGPIPE ignored) for services |
| [`ws.kn`](ws.kn) | 736 | `result.kn`, `str.kn`, `net.kn`, `crypto.kn`, `http.kn` | WebSockets (RFC 6455): handshake (client request, `Sec-WebSocket-Accept`, server 101), frame codec (text/binary/ping/pong/close, masking, 7/16/64-bit lengths, fragmentation, UTF-8), linear `WsConn` and `WsEvent`, blocking (`ws_recv`) and event-loop (`ws_feed`/`ws_next`) APIs |
| [`time.kn`](time.kn) | 282 | `result.kn`, `str.kn` (+ `<time.h>`) | Unix/monotonic clock, leap years, `U32` Gregorian calendar (`1970`–`2106`), ISO-8601 UTC formatting and parsing |
| [`pager.kn`](pager.kn) | 807 | `result.kn`, `str.kn`, `fs.kn` (+ `io_{open_rw,seek,file_size,read_buf,fsync,truncate}`) | Fixed 4096 B pages, 256-entry table CRC32 IEEE 802.3, WAL (`-wal`), `SyncFull`/`SyncNormal`, auto-checkpoint, bounded zero-copy page cache, `begin`/`commit`/`rollback`, crash recovery and `checkpoint` |
| [`db.kn`](db.kn) | 4,277 | `result.kn`, `str.kn`, `map.kn`, `pager.kn` | Persistent KV engine and SQL engine (`CREATE/DROP TABLE`, `CREATE/DROP INDEX`, `PRAGMA`, `INSERT`, `SELECT`, `UPDATE`, `DELETE`, `WHERE`, `ORDER BY`, `LIMIT`/`OFFSET`, `COUNT(*)`, transactions, automatic PK & secondary in-memory indexes, in-place `UPDATE`) |
| [`chan.kn`](chan.kn) | 162 | `result.kn` (+ POSIX `pthread`) | Linear bounded channels (`(Sender T)`, `(Receiver T)`, `(ChanPair T)`, `(ChanMsg T)`, `(ChanSend T)`, `(ChanTryRecv T)`, `(ChanTrySend T)`) and ergonomic `U32`/`U64`/linear-bytes (`(DynBuf U8)`) helpers with zero-copy ownership transfer |
| [`thread.kn`](thread.kn) | 370 | `chan.kn` (+ POSIX `pthread`) | Verified POSIX multithreading: `cpu_count`, `sleep_ms`, `thread_yield_now`, `thread_id`, `ChunkRange`, zero-copy structured parallel reducers (`par_reduce_u64`, `par_reduce_bytes_u64`, `par_reduce_u32_buf`, `par_for_ranges`) and linear channel-backed worker pools (`ThreadPool`, `ComputePool`) |

---

## Quick reference

### `std/result.kn` (zero-heap, zero-stdio)

* **Types**:
  * `(enum ErrCode (ErrNone) (ErrInvalid) (ErrOverflow) (ErrOutOfBounds) (ErrNotFound) (ErrIo) (ErrSyntax) (ErrType) (ErrEof) (ErrFull) (ErrTimeout))`
  * `(enum Ord (OrdLt) (OrdEq) (OrdGt))`
  * `(struct SInt (neg Bool) (mag U32))` (normalized: `-0` ≡ `+0`)
  * Generic option and result: `(enum (Opt T) (Some T) (None))` and `(enum (Res T) (Ok T) (Err ErrCode))`, monomorphized per use (`(Opt U32)`, `(Res SInt)`, `(Res File)`...; an instance with a linear payload is linear). Every module in `std/` uses them instead of the former per-type `OptU32`/`ResU32`/`ResFile`/... enums.
  * `(enum ResUnit (OkUnit) (ErrUnit ErrCode))` for fallible operations without a result (`Unit` is not a field type).
* **Main functions**:
  * `err_code_id`, `err_code_eq`, `err_code_str`
  * `ord_id`, `ord_eq`, `ord_is_lt`, `ord_is_eq`, `ord_is_gt`
  * `sint_zero`, `sint_pos`, `sint_neg`, `sint_is_zero`, `sint_is_neg`, `sint_mag`, `sint_to_f64`, `f64_to_sint`, `sint_eq`, `sint_lt`, `sint_cmp`
  * `opt_<t>_is_some`, `opt_<t>_unwrap_or`; `res_<t>_is_ok`, `res_<t>_unwrap_or`, `res_<t>_err`; `res_unit_is_ok`, `res_unit_err`.

### `std/str.kn`

* **Types**: `StrSpan (off U32) (len U32)`, `(Opt StrSpan)`, `(Opt (DynBuf U8))` and `(Res (DynBuf U8))` (both linear) (`opt_buf_free`, `res_buf_free`).
* **ASCII predicates and case**: `byte_is_space`, `byte_is_digit`, `byte_is_hex_digit`, `byte_hex_val`, `byte_is_alpha`, `byte_is_alnum`, `byte_to_lower`, `byte_to_upper`.
* **Comparison**: `str_cmp`, `buf_cmp`, `buf_eq`, `buf_eq_str`, `span_valid`, `span_eq`, `span_eq_str`, `span_cmp`.
* **Search**: `str_starts_with`, `str_ends_with`, `str_find_byte`, `str_rfind_byte`, `str_find`, `str_contains`, `buf_starts_with_str`, `buf_ends_with_str`, `buf_find_byte`, `buf_find_str`.
* **Building, substrings and transformation**: `buf_from_str`, `buf_clone`, `buf_push_str`, `buf_push_buf`, `buf_push_span`, `buf_push_repeat`, `str_slice_to_buf`, `buf_slice`, `buf_trim_span`, `buf_to_lower_inplace`, `buf_to_upper_inplace`.
* **Integer parsing (with `ErrOverflow` / `ErrInvalid` / `ErrOutOfBounds`)**: `str_parse_u32`, `buf_parse_u32`, `span_parse_u32`, `str_parse_sint`, `span_parse_sint`, `str_parse_hex_u32`, `span_parse_hex_u32`.
* **Formatting and hashing**: `buf_push_u32`, `buf_push_sint`, `buf_push_hex_u8`, `buf_push_hex_u32`, `buf_push_hex_u32_pad8`, `buf_push_bool`, `hash_u32`, `hash_fnv1a_str`, `hash_fnv1a_span`, `hash_fnv1a_buf`.

### `std/map.kn`

* **`IntMap linear` (`U32 -> U32`)**: `intmap_new`, `intmap_new_cap`, `intmap_free`, `intmap_len`, `intmap_is_empty`, `intmap_clear`, `intmap_get`, `intmap_contains`, `intmap_set` (returns the previous `(Opt U32)`), `intmap_remove` (returns `(Opt U32)`), `intmap_slot_count`, `intmap_slot_occupied`, `intmap_slot_key`, `intmap_slot_val`.
* **`StrMap linear` (`String -> U32`)**: `strmap_new`, `strmap_new_cap`, `strmap_free`, `strmap_len`, `strmap_is_empty`, `strmap_clear`, `strmap_get_str`, `strmap_get_buf`, `strmap_get_span`, `strmap_contains_str`, `strmap_contains_buf`, `strmap_set_str`, `strmap_set_buf`, `strmap_remove_str`, `strmap_remove_buf`, `strmap_slot_count`, `strmap_slot_occupied`, `strmap_slot_val`, `strmap_slot_key_push`.
* Automatic rehash at 75% load (counting tombstones) doubles the capacity if `len * 2 >= cap`, or compacts tombstones and `pool` keeping the capacity if `len * 2 < cap`.

### `std/json.kn`

* **Types**: `JsonKind`, `JsonDoc linear`, `ResJson linear` (`OkJson` / `ErrJson ErrCode U32`, `res_json_free`).
* **RFC 8259 parser**: `json_parse_buf`, `json_parse_str` (max depth 128 → `ErrOverflow`, strict numbers, rejection of control characters `< 0x20`, escapes `\" \\ \/ \b \f \n \r \t \uXXXX` including UTF-16 surrogate pairs → UTF-8).
* **Building and access**: `json_doc_new`, `json_doc_free`, `json_doc_root`, `json_doc_set_root`, `json_new_null`, `json_new_bool`, `json_new_u32`, `json_new_sint`, `json_new_num_str`, `json_new_str`, `json_new_str_buf`, `json_new_arr`, `json_new_obj`, `json_arr_push`, `json_obj_set_str`, `json_obj_set_buf`, `json_kind`, `json_is_*`, `json_as_bool`, `json_as_u32`, `json_as_sint`, `json_num_push`, `json_str_eq`, `json_str_push`, `json_arr_len`, `json_arr_get`, `json_obj_len`, `json_obj_get_str`, `json_obj_get_buf`.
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
* **High level and paths**: `fs_read_file_buf`, `fs_read_file_str`, `fs_write_file_all_buf`, `fs_write_file_all_str`, `fs_append_file_buf`, `fs_append_file_str`, `fs_exists_buf`, `fs_exists_str`, `fs_remove_buf`, `fs_remove_str`, `fs_copy_file_buf`, `fs_path_dirname`, `fs_path_basename`, `fs_path_ext`, `fs_path_join`.

### `std/crypto.kn`

* **SHA-256 (FIPS 180-4)**: `Sha256Digest`, `Sha256State linear`, `sha256_init`, `sha256_update_byte`, `sha256_update_buf`, `sha256_update_str`, `sha256_final`, `sha256_buf`, `sha256_str`, `sha256_digest_eq`, `sha256_digest_to_bytes`, `sha256_digest_to_hex`.
* **HMAC-SHA-256 (RFC 2104)**: `hmac_sha256_buf`, `hmac_sha256_str`.
* **Base64 and SHA-1 (v6)**: `base64_encode`, `base64_decode`/`base64_decode_span` (strict, padding-aware; moved here from `x509.kn`), `sha1_buf`, `sha1_str`, `sha1_hex` (RFC 3174; only for the RFC 6455 `Sec-WebSocket-Accept`, not for signatures or passwords).
* **Entropy, hex and constant-time comparison (v2)**: `crypto_random_bytes` (`/dev/urandom` via ISO C99 `<stdio.h>`), `crypto_ct_eq`, `crypto_hex_encode`, `crypto_hex_decode_buf`, `crypto_hex_decode_str`.
* **Key derivation (v2)**: `hkdf_sha256_extract`, `hkdf_sha256_expand` (RFC 5869, max. `255 * 32 = 8160` bytes), `pbkdf2_hmac_sha256` (RFC 2898 / RFC 6070).
* **Authenticated encryption (v2, pure Kernite on `U32`)**: `chacha20_block`, `chacha20_xor` (RFC 8439 §2.3–2.4), `poly1305_mac` (RFC 8439 §2.5 in 13 limbs × 10 bits), `aead_chacha20_poly1305_encrypt`, `aead_chacha20_poly1305_decrypt` (RFC 8439 §2.8, verifies the tag in constant time before writing any plaintext).

### `std/sha512.kn` (zero-stdio, zero-POSIX)

* **`U64` helpers (native `U64` since v5; the old `U64 { hi, lo }` emulation and `u64_new`/`u64_add`/... are gone, use `add64`, `xor64`, `shr64`, ...)**: `u64_rotr`, `u64_from_be_buf`, `u64_push_be`. The round constants are built once per hash state (`Sha512State.k`), and the message length is a `U64` byte count.
* **SHA-512 and SHA-384 (FIPS 180-4)**: `Sha512Digest`, `Sha384Digest`, `Sha512State linear`, `sha512_init`, `sha384_init`, `sha512_update_byte`, `sha512_update_buf`, `sha512_update_str`, `sha512_final`, `sha384_final`, `sha512_buf`, `sha512_str`, `sha384_buf`, `sha384_str`, `sha512_digest_eq`, `sha384_digest_eq`, `sha512_digest_to_bytes`, `sha384_digest_to_bytes`, `sha512_digest_to_hex`, `sha384_digest_to_hex`.
* **HMAC-SHA-512 / HMAC-SHA-384 (RFC 4231)**: `hmac_sha512_buf`, `hmac_sha512_str`, `hmac_sha384_buf`, `hmac_sha384_str`.

### `std/aes.kn` (zero-stdio, zero-POSIX)

* **AES-128 and AES-256 block cipher (FIPS 197)**: `aes128_expand_key`, `aes256_expand_key`, `aes128_encrypt_block`, `aes128_decrypt_block`, `aes256_encrypt_block`, `aes256_decrypt_block`.
* **AES-GCM AEAD (NIST SP 800-38D)**: `aes_gcm_gf128_mul`, `aes_gcm_ghash`, `aes128_gcm_encrypt`, `aes128_gcm_decrypt`, `aes256_gcm_encrypt`, `aes256_gcm_decrypt` (fixed 12-byte nonce, arbitrary AAD, constant-time 16-byte tag verification before writing any plaintext).

### `std/curve25519.kn` (zero-stdio, zero-POSIX)

* **X25519 (RFC 7748)**: `x25519` (32B scalar + 32B `u` coordinate → 32B shared secret), `x25519_base` (32B scalar → 32B public key), `x25519_is_zero` (constant-time all-zero point check).
* **Ed25519 (RFC 8032)**: `EdPoint linear` (`ed_point_new_identity`, `ed_point_new_base`, `ed_point_free`, `ed_point_clone`, `ed_point_add`, `ed_point_scalarmult`, `ed_point_encode`, `ed_point_decode`), `ed25519_public_key`, `ed25519_sign`, `ed25519_verify` (returns `(Res Bool)`, requires canonical $S < \ell$ and $y < p$, and rejects $x = 0$ with sign bit `1`).

### `std/net.kn`

* **Linear handles**: `(Res Socket)` (linear: `Ok Socket` / `Err ErrCode`), `res_socket_free`.
* **Addresses**: `net_ipv4(a, b, c, d)`, `net_ipv4_loopback()`, `net_ipv4_any()`.
* **TCP lifecycle and I/O**: `tcp_listen_ipv4`, `tcp_listen_loopback`, `tcp_connect_buf`, `tcp_connect_str`, `tcp_accept`, `tcp_local_port`, `tcp_close`, `tcp_send_buf`, `tcp_send_str`, `tcp_recv_chunk`, `tcp_recv_exact`, `tcp_recv_all`.
* **UDP and timeouts (v4)**: `udp_bind_ipv4`, `udp_bind_loopback`, `udp_local_port`, `udp_send_to`, `udp_recv_from` (writes `[ip_be, port]` to `meta_out`), `net_set_timeout_ms`, `udp_close`. A receive timeout now yields `Err ErrTimeout`.
* **Event loops (v6)**: `(struct PollSet linear ...)` with `poll_new`, `poll_free`, `poll_clear`, `poll_add (inout p) (read s) want -> U32` (`poll_in`/`poll_out`/`poll_err` masks), `poll_wait (inout p) timeout_ms -> (Res U32)` (`0xFFFFFFFF` = forever; `0` ready on timeout or a signal), `poll_mask`/`poll_readable`/`poll_writable`/`poll_hangup`/`poll_ready (read p) i`; `tcp_set_nonblocking`, `tcp_set_timeout_ms`; non-blocking I/O `(enum NbIo (NbDone U32) (NbAgain) (NbClosed) (NbErr ErrCode))` with `tcp_recv_nb`, `tcp_send_nb (inout s) (read data) off` and `tcp_accept_nb` (`Err ErrTimeout` when nothing is pending; accepted sockets are always blocking). See `examples/poll_echo_server.kn`.

### `std/http.kn`

* **Linear types**: `HttpHeaders`, `HttpRequest`, `HttpResponse`, `(Res HttpRequest)`, `(Res HttpResponse)` (`http_headers_free`, `http_req_free`, `http_resp_free`, `res_http_req_free`, `res_http_resp_free`).
* **Headers (case-insensitive)**: `http_headers_new`, `http_headers_len`, `http_headers_add_buf`, `http_headers_add_str`, `http_headers_has_str`, `http_headers_get_str`, `http_headers_get_at`.
* **Building and serialization**: `http_status_reason`, `http_req_new`, `http_req_add_header`, `http_req_set_body_buf`, `http_req_set_body_str`, `http_resp_new`, `http_resp_add_header`, `http_resp_set_body_buf`, `http_resp_set_body_str`, `http_write_request`, `http_write_response`.
* **HTTP/1.1 parser and networking (RFC 9112)**: `http_parse_request_buf`, `http_parse_response_buf`, `http_decode_chunked`, `http_send_request`, `http_send_response`, `http_read_request`, `http_read_response`, `http_get_str`, `http_post_json_str`.

### `std/dns.kn`

* **Types**: `DnsHeader`, `DnsQuestion`, `DnsRecord`, `DnsMessage linear`, `(Res DnsMessage)` (`dns_msg_free`, `res_dns_msg_free`).
* **Constants and header**: `dns_type_a` (`1`), `dns_type_ns` (`2`), `dns_type_cname` (`5`), `dns_type_txt` (`16`), `dns_type_aaaa` (`28`), `dns_class_in` (`1`), `dns_hdr_is_response`, `dns_hdr_rcode`, `dns_hdr_rd`, `dns_hdr_ra`.
* **RFC 1035 codec**: `dns_encode_name_buf`, `dns_encode_name_str`, `dns_decode_name` (supports `0xC0xx` compression pointers and cuts loops after > 64 jumps with `ErrSyntax`), `dns_build_query_type`, `dns_build_query_a`, `dns_build_response_a`, `dns_build_response_a_compressed`, `dns_parse_message`.
* **Accessors and UDP resolver**: `dns_msg_header`, `dns_msg_question_count`, `dns_msg_answer_count`, `dns_msg_question_name_push`, `dns_msg_question_type`, `dns_msg_answer_type`, `dns_msg_answer_class`, `dns_msg_answer_ttl`, `dns_msg_answer_name_push`, `dns_msg_answer_rdata_push`, `dns_msg_answer_ipv4`, `dns_msg_first_a`, `dns_query_udp_a` (with `timeout_ms` and retries over a linear UDP `Socket`).

### `std/tls.kn`

* **Cipher suites (RFC 8446)**: `tls13_cs_aes128_gcm` (`4865` / `0x1301`), `tls13_cs_chacha20_poly1305` (`4867` / `0x1303`).
* **Linear types**: `TlsClientPending`, `(Res TlsClientPending)`, `TlsServerPending`, `(Res TlsServerPending)`, `TlsConn`, `(Res TlsConn)` (`tls_client_pending_free`, `res_tls_client_pending_free`, `tls_server_pending_free`, `res_tls_server_pending_free`, `tls_close`, `res_tls_conn_free`).
* **Key schedule & record layer**: `tls13_hkdf_expand_label`, `tls13_derive_secret`, `tls13_early_secret`, `tls13_handshake_secret`, `tls13_master_secret`, `tls13_derive_traffic_keys`, `tls13_finished_verify_data`, `tls13_make_nonce`, `tls13_record_encrypt`, `tls13_record_decrypt`.
* **Ed25519 X.509 DER certificates**: `tls13_build_ed25519_cert_der`, `tls13_extract_ed25519_pubkey_der`.
* **Handshake and application data**: `tls_client_start`, `tls_server_respond`, `tls_client_finish`, `tls_server_finish`, `tls_client_connect_ed25519` (verifies `CertificateVerify` + `Finished` + the expected Ed25519 key), `tls_conn_cipher_suite`, `tls_send_app_data`, `tls_recv_app_data` (skips post-handshake `NewSessionTicket`), `tls_send_close_notify`.
* **PKI mode (v5)**: `tls_client_start_buf` (SNI from a buffer), `tls_client_finish_verified (1 pend) (read roots CertPool) (read host) now (inout status)` and `tls_client_connect_verified (read host) port cs (read roots) now (inout status)` validate the server chain with `x509_verify_chain` and check `CertificateVerify` with the leaf key (`0x0807` Ed25519, `0x0403`/`0x0503` ECDSA, `0x0804`-`0x0806` RSA-PSS); `status[0]` gets the `x509_status_id` (`2` when the Certificate message is malformed). No SNI is sent for an IPv4 literal. `tls_server_respond_chain (1 sock) (read seed32) (read chain CertPool) cs` sends a chain (leaf first) whose leaf must hold the Ed25519 key of `seed32`; handshake messages are split across records.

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
        (let (w sok) (res_unit_is_ok sr))
        (let (w sbad) (notb sok))
        (if sbad (then (tls_close conn) (return 2)) (else))
        (let (1 reply) (dbuf_new U8 64))
        (let (w rr) (tls_recv_app_data (inout conn) (inout reply)))
        (let (w got_pong) (buf_eq_str (read reply) "pong"))
        (dbuf_free reply)
        (let (w _cn) (tls_send_close_notify (inout conn)))
        (tls_close conn)
        (let (w rok) (res_bool_is_ok rr))
        (let (w ok) (andb rok got_pong))
        (if ok (then (return 0)) (else (return 3)))))))
```

### `std/deflate.kn` (zero-stdio, zero-POSIX)

* **One-shot API** (append to `out`; decoders stop with `ErrOverflow` past `max_out` bytes and reject bad checksums, truncated input and invalid codes): `inflate_raw (read src) max_out (inout out) -> ResUnit`, `deflate_raw (read src) level (inout out)` (level 0 = stored, 1-3 greedy, 4-9 lazy matching), `zlib_compress`/`zlib_decompress`, `gzip_compress`/`gzip_decompress` (concatenated members are decoded in sequence).
* **Checksums**: `adler32_buf`, `adler32_update`, `gzip_crc32_buf`, `gzip_crc32_update`.

### `std/regex.kn` (zero-stdio, zero-POSIX)

* **Syntax**: literals, `.`, `[a-z]`, `[^...]`, `\d \w \s \D \W \S`, `^ $` (whole text), `\b \B`, `(...)` (numbered from 1), `(?:...)`, `|`, `* + ? {n} {n,} {n,m}` (m <= 1000) and lazy `*? +? ?? {n,m}?`, `\n \t \r \f \v \0 \xHH`, a leading `(?i)` (ASCII case-insensitive). Byte-oriented (one byte = one character).
* **API**: `regex_compile_str`/`regex_compile -> (Res Regex)` (`ErrSyntax`, or `ErrOverflow` past 50,000 instructions), `regex_free`, `regex_group_count`, `regex_is_match`/`regex_is_match_str`, `regex_full_match`, `regex_find (read re) (read text) start -> (Opt StrSpan)`, `regex_captures (read re) (read text) start (inout caps) -> Bool` (`2*(groups+1)` offsets, unset = `0xFFFFFFFF`), `regex_count`, `regex_replace_all (read re) (read text) (read repl) (inout out) -> U32` (`$0`..`$9`, `$$`).
* **Semantics**: leftmost-first like Perl/RE2; matching is O(text × program) with no backtracking. An empty match advances the search by one byte. A `*`/`+` loop whose body can match empty stops after an empty iteration, so matches have the same span as Perl, but a group inside such a loop may report an earlier iteration than a backtracking engine would.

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
* **RSA** (verification only, 1024-8192-bit moduli): `rsa_key_from_der` (PKCS#1 `RSAPublicKey`), `rsa_key_from_be`, `rsa_verify_pkcs1v15 (read key) hid (read digest) (read sig) off len`, `rsa_verify_pss` (MGF1, salt length = hash length), `rsa_key_free`. Hash ids: `pki_sha256`, `pki_sha384`, `pki_sha512`, with `pki_hash`/`pki_hash_span`.
* **ECDSA** (verification only): `ecdsa_verify curve (read key) koff klen (read digest) (read sig) off len` with `ec_p256`/`ec_p384`, an uncompressed SEC1 point and a DER `Ecdsa-Sig-Value`.
* These verify public data only; none of them handles secrets, so they are not constant-time.

### `std/x509.kn`

* **Encodings**: `x509_push_pem` (Base64 lives in `crypto.kn`),  `der_read`/`der_expect` (`DerItem`), `x509_parse_time`, `x509_push_time`.
* **Certificates**: `x509_parse (read b) off len -> (Res X509Cert)` (fields: validity as `U64` Unix seconds, `key_kind` `x509_key_rsa`/`x509_key_ec`/`x509_key_ed25519`, `sig_scheme` as a TLS SignatureScheme, `is_ca`, `path_len`, `key_usage`, `eku`, SAN and nameConstraints spans), `x509_subject_cn`, `x509_is_self_issued`, `x509_verify_sig`, `x509_signed_by`.
* **Pools** (`CertPool linear`, DER copies): `certpool_new`, `certpool_add_der`, `certpool_add_pem -> U32` (count; bad blocks skipped), `certpool_count`, `certpool_cert`, `certpool_push_der`, `certpool_contains`, `certpool_free`.
* **Validation**: `x509_verify_chain (read chain) (read roots) (read host) now -> X509Status` and `x509_verify_chain_str` (chain = leaf first, then intermediates in any order; depth-first path building, at most 16 certificates). `X509Status`: `X509Ok` 0, `X509Empty` 1, `X509BadEncoding` 2, `X509Expired` 3, `X509UnknownIssuer` 4, `X509BadSignature` 5, `X509NotCa` 6, `X509PathLen` 7, `X509KeyUsage` 8, `X509ExtKeyUsage` 9, `X509HostMismatch` 10, `X509NameConstraint` 11, `X509UnsupportedAlg` 12, `X509CriticalExt` 13, `X509TooDeep` 14 (`x509_status_id`, `x509_status_from_id`, `x509_status_is_ok`, `x509_status_str`). Host: DNS name (ASCII case-insensitive, trailing dot ignored, `*.` wildcard for one left-most label) or IPv4 literal (IP SAN); an empty host skips the name check.
* **Builder** (tests and private PKIs): `x509_make_ed25519_cert (read subject_pk32) subject_cn (read issuer_seed32) issuer_cn flags path_len names not_before not_after (inout out)` with flags `x509_mk_ca`, `x509_mk_server_auth`, `x509_mk_client_auth`, `x509_mk_nc_permit`/`x509_mk_nc_exclude` (then `names` are dNSName subtrees) and the negative-test flags `x509_mk_wrong_ku`, `x509_mk_unknown_crit`; `names` is a comma-separated list of DNS names and IPv4 addresses.

### `std/https.kn`

* **Roots**: `certpool_add_pem_file`/`certpool_add_pem_file_str -> (Res U32)`, `certpool_add_system_roots -> U32` (`$SSL_CERT_FILE` if set, else the first of `/etc/ssl/cert.pem`, `/etc/ssl/certs/ca-certificates.crt`, `/etc/pki/tls/certs/ca-bundle.crt`, `/etc/ssl/ca-bundle.pem`), `https_now -> U64`. `https_get_system (read url) (inout status)` / `https_get_system_str` load the system roots and fetch in one call; `tests/live/https_live.kn` (opt-in `KERNITE_LIVE=1` in `tests/run_tests.sh`) verifies it against `api.steampowered.com`, `www.google.com` and `www.cloudflare.com`.
* **Client**: `https_get (read url) (read roots) now (inout status) -> (Res HttpResponse)` and `https_get_str` (adds `User-Agent` and `Accept-Encoding: gzip`, 8 MiB limit), `https_request (read url) (1 req) (read roots) now max_bytes (inout status)` (adds `Host` and `Connection: close`, decodes a `gzip`/`deflate` body), `https_connect`, `https_parse_url` (`https://host[:port][/path][?query]`, no userinfo or IPv6). `status[0]` is the `x509_status_id` of the server chain (`1` before the handshake).
* **Messages over a `TlsConn`**: `https_send_request`, `https_read_request`, `https_send_response`, `https_read_response` (Content-Length, chunked or close-delimited), `https_decode_body` (headers are not rewritten), `https_msg_state`.
* **Server**: `https_accept (inout listener) (read seed32) (read chain) -> (Res TlsConn)`, `https_serve_once (inout listener) (read seed32) (read chain) max_bytes handler` where `handler : (Fn ((read HttpRequest) (inout HttpResponse)) Unit)` fills a response created as 200 (a request that does not parse gets 400).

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

* **Environment**: `env_get (read name) (inout out) -> Bool`, `env_has`, `env_get_str -> (Res (DynBuf U8))` (`Err ErrNotFound`), `env_get_or (name default) -> (DynBuf U8)`, `env_parse_u32`/`env_get_u32 (name default) -> U32`, `env_parse_bool`/`env_get_bool` (`1/true/yes/on`, `0/false/no/off`).
* **Signals as pollable flags** (no handler code runs in Kernite; the C handler only sets a `volatile sig_atomic_t` mask): `sig_watch mask -> ResUnit` with `sig_int`/`sig_term`/`sig_hup`/`sig_pipe_ignore`, `sig_watch_shutdown` (SIGINT + SIGTERM, SIGPIPE ignored), `sig_pending -> U32`, `sig_shutdown_requested -> Bool`, `sig_take -> U32` (reads and clears), `sig_raise which -> ResUnit`. A signal also interrupts `poll_wait`, which returns `Ok 0`, so a loop checks `sig_shutdown_requested` once per iteration.

### `std/ws.kn` (RFC 6455)

* **Handshake**: `ws_accept_key (read key) (inout out)`, `ws_client_key (inout out) -> ResUnit` (16 random bytes, Base64), `ws_client_request (read host) (read path) (read key) (inout out)`, `ws_server_check_request (read req HttpRequest) (inout key_out) -> ResUnit`, `ws_server_response (read key) (inout out)` (hand-written 101 without `Content-Length`), `ws_check_server_response (read resp HttpResponse) (read key) -> ResUnit` (constant-time accept comparison).
* **Frame codec** (buffer to buffer): `ws_frame_write fin opcode (read payload) masked (inout out) -> ResUnit` (random mask), `ws_frame_write_with_mask ... mask_key`, `ws_frame_parse (read b) off max_len -> WsParse` (`WsNeedMore` / `WsBad` / `WsFrame WsFrameHead`; rejects RSV bits, reserved opcodes, non-minimal lengths, fragmented or > 125-byte control frames and payloads over `max_len`, `0` = 16 MiB), `ws_frame_payload (read b) head (inout out)` (unmasks), `ws_utf8_valid`. Opcodes `ws_op_text`... and close codes `ws_close_normal`...
* **Connections**: `(struct WsConn linear (sock Socket) (rbuf ...) (frag ...) (frag_op U32) (is_client Bool) (close_sent Bool) (close_received Bool))`; `ws_connect (read host) port (read path) -> (Res WsConn)` / `ws_connect_str`, `ws_accept (1 sock) -> (Res WsConn)` (reads the request, answers 101, or sends 400 and closes), `ws_upgrade (1 sock) (read req)` for servers that already parsed the request, `ws_conn_new`, `ws_socket (read c) -> U32` (fd for `poll_add`), `ws_close (1 c)`, `ws_shutdown (1 c) code`.
* **Sending**: `ws_send_text`/`ws_send_text_str`, `ws_send_binary`, `ws_send_ping`, `ws_send_pong`, `ws_send_close (inout c) code (read reason)`, `ws_send_frame (inout c) fin opcode (read payload)` (clients mask automatically; after a close was sent every send is `Err ErrEof`).
* **Receiving**: `(enum WsEvent linear (WsText (DynBuf U8)) (WsBinary (DynBuf U8)) (WsPing (DynBuf U8)) (WsPong (DynBuf U8)) (WsClosed U32))`, `ws_event_free`; blocking `ws_recv (inout c) max_len -> (Res WsEvent)` (`Err ErrEof` when TCP closes, `Err ErrInvalid` on a protocol violation); for `PollSet` loops `ws_feed (inout c) (read bytes)` then `ws_next (inout c) max_len -> (Res (Opt WsEvent))` until `None`. Pings are answered automatically (and still reported), continuation frames are reassembled, text is UTF-8 checked, a peer close is echoed once and reported as `WsClosed code`.

### `std/time.kn`

* **Types**: `DateTime (year month day hour min sec)` and `(Res DateTime)`.
* **Clocks**: `time_unix_sec`, `time_mono_ms`, `time_elapsed_ms`.
* **Calendar and ISO-8601 UTC (`U32` `1970-01-01T00:00:00Z` – `2106-02-07T06:28:15Z`)**: `time_is_leap_year`, `time_days_in_year`, `time_days_in_month`, `time_from_unix_sec`, `time_to_unix_sec` (detects invalid dates with `ErrInvalid` and `> UINT32_MAX` with `ErrOverflow`), `time_format_iso8601`, `time_parse_iso8601_buf`, `time_parse_iso8601_str`.

### `std/pager.kn`

* **Format and checksums**: fixed **4096 B** pages (`pager_page_size`), `crc32_buf_range`, `crc32_buf` (IEEE 802.3, accelerated via 256-entry lookup table on `Pager`), coalesced single-write WAL commits at `<path>-wal` with CRC32 frames (only complete transactions up to the most recent commit frame are accepted; truncated or corrupt tails are ignored/truncated on reopen).
* **Durability, auto-checkpoint and page cache**: `PagerSync` (`SyncFull` default — `fsync` per commit; `SyncNormal` — no per-commit `fsync`, syncing on `checkpoint` and `pager_close` like SQLite WAL `synchronous=NORMAL`), configurable WAL auto-checkpoint threshold (default 256 frames, `0` disables), and a bounded 512-page in-memory cache with zero-copy offset lookup (`pager_get_cached_off`).
* **Linear types**: `Pager`, `(Res Pager)` (`res_pager_free`).
* **Lifecycle and transactions**: `pager_open_buf`, `pager_open_str`, `pager_close`, `pager_page_count`, `pager_meta0`, `pager_meta1`, `pager_meta2`, `pager_commit_seq`, `pager_checkpoint_seq`, `pager_wal_frames`, `pager_in_tx`, `pager_set_sync_mode`, `pager_sync_mode`, `pager_set_auto_checkpoint`, `pager_auto_checkpoint`, `pager_get_cached_off`, `pager_begin_tx`, `pager_set_meta`, `pager_alloc_page`, `pager_read_page`, `pager_write_page`, `pager_rollback_tx`, `pager_commit_tx`, `pager_checkpoint`.

### `std/db.kn`

* **Types**: `DbColType` (`DbNull`, `DbInt`, `DbText`, `DbBool`), `Db linear`, `(Res Db)` (`res_db_free`), `DbResult linear`, `(Res DbResult)` (`db_result_free`, `res_db_result_free`).
* **Connection, tuning and transactions**: `db_open_buf`, `db_open_str`, `db_close`, `db_set_sync_mode`, `db_set_auto_checkpoint`, `db_wal_frames`, `db_checkpoint_seq`, `db_index_count`, `db_begin`, `db_commit`, `db_rollback`, `db_checkpoint`.
* **Built-in persistent KV**: `db_kv_put_buf`, `db_kv_put_str`, `db_kv_get_buf`, `db_kv_get_str`, `db_kv_delete_buf`, `db_kv_delete_str`, `db_kv_count`.
* **Built-in SQL engine on top of `Pager`**: `db_exec`, `db_exec_buf` (`CREATE TABLE (... [PRIMARY KEY])`, `DROP TABLE`, `CREATE INDEX [IF NOT EXISTS] name ON tbl (col)`, `DROP INDEX [IF EXISTS] name`, `PRAGMA synchronous = NORMAL|FULL`, `PRAGMA wal_autocheckpoint = N`, `INSERT INTO ... VALUES ...`, `SELECT ... [WHERE ...] [ORDER BY ... [ASC|DESC]] [LIMIT ...] [OFFSET ...]`, `SELECT COUNT(*)`, `UPDATE ... SET ... [WHERE ...]`, `DELETE FROM ... [WHERE ...]`, `BEGIN [TRANSACTION]`, `COMMIT`, `ROLLBACK`, `CHECKPOINT`).
* **Indexing and in-place updates**: automatic O(1) in-memory `PRIMARY KEY` index plus persisted secondary indexes (`CREATE INDEX`, used by `SELECT`/`UPDATE`/`DELETE` on `=` / `AND` / `OR` predicates and by `INSERT`/`UPDATE` PK uniqueness checks), zero-copy reads from the pager page cache, and in-place `UPDATE` when the updated record fits in its existing slot (zero tombstones, zero catalog rewrites when table metadata is unchanged).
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
            (let (w v) (opt_u32_unwrap_or ov 99))
            (assign val v)
            (db_result_free res)))
        (db_close db)
        (return val)))))
```

---

## `std/` roadmap (100% built in pure Kernite)

| Phase | Modules / Scope | Minimal OS/runtime primitives | Built-in implementation in pure Kernite |
|---|---|---|---|
| **v1 (done)** | `result`, `str`, `map`, `json`, `io`, `fs`, `crypto` (SHA-256 / HMAC) | `DynBuf`, `File`, `io_open_{read,write,append}`, `io_read_byte`, `io_read_stdin_byte`, `io_write_buf`, `io_remove`, `io_close`, `io_print_*`, `io_flush_*`, `io_arg*` | Open-addressing hash tables, RFC 8259 parser/serializer, path and line handling, SHA-256 + HMAC-SHA-256 |
| **v2 (done)** | `crypto` (v2) + `net` (TCP) + `http` (HTTP/1.1) | `io_random_bytes` (ISO C99 `/dev/urandom`) + linear `Socket` (`net_tcp_listen`, `net_tcp_connect`, `net_tcp_accept`, `net_is_valid`, `net_local_port`, `net_send_buf`, `net_recv_buf`, `net_close`) | HKDF-SHA-256, PBKDF2-HMAC-SHA256, ChaCha20-Poly1305 AEAD (13×10-bit in pure `U32`), TCP wrappers, HTTP/1.1 parser/serializer/client/server (`Content-Length` and `chunked`) |
| **v3 (done)** | `time` + `pager` (4 KB CRC32 WAL) + `db` (KV + SQL) | `io_open_rw`, `io_seek`, `io_file_size`, `io_read_buf`, `io_fsync`, `io_truncate`, `time_now_unix_sec`, `time_now_mono_ms` | Clocks + calendar/ISO-8601 UTC, 4096 B pager with CRC32 + WAL + crash recovery + checkpoint, persistent KV engine and SQL engine in pure Kernite without `libsqlite3` |
| **v4 (done)** | `sha512` + `aes` + `curve25519` + `net` (UDP/timeout) + `dns` + `tls` | `net_udp_bind`, `net_udp_send_to`, `net_udp_recv_from`, `net_set_recv_timeout` (on linear `Socket` + `<sys/time.h>`) | Emulated `U64`, SHA-512/384 & HMAC, AES-128/256 + GCM, X25519 + Ed25519, UDP/timeout, RFC 1035 DNS resolver with compression, TLS 1.3 handshake and record layer (`0x1301` and `0x1303`) |
| **v5 (done)** | `deflate` + `regex` + `bignum` + `rsa` + `ecdsa` + `x509` + `https` | None (reuses `Socket`, `File`, `time` and v2/v4 cryptography) | DEFLATE/zlib/gzip both ways, Pike-VM regex, RSA PKCS#1/PSS and ECDSA P-256/P-384 verification, X.509 chain validation against PEM/system roots, verified TLS 1.3 client and chain-sending server, HTTPS client and server |
| **v6 (current — done)** | `net` (poll + non-blocking) + `env` + `https` (system roots, live verification) + `crypto` (SHA-1, Base64) + `ws` | `net_set_nonblocking`, `net_fd`, `net_poll` (`poll(2)`), `net_send_some`, `os_getenv`, `os_signal_watch`/`os_signal_pending`/`os_signal_take`/`os_signal_raise` (`sigaction`), `DynBuf` of linear elements + `dbuf_take` | Single-threaded event loops over linear `PollSet` and `(DynBuf Conn)`, environment/signal handling for services, `$SSL_CERT_FILE`/system CA bundles, RFC 6455 WebSockets (handshake, frames, fragmentation, UTF-8, close handshake) |
| **v7 (ideas)** | `wss://`, TLS 1.2, revocation, more curves | None | Revocation (CRL/OCSP stapling), P-521 and Ed448, RSA/ECDSA server keys and client certificates, TLS `KeyUpdate`/session resumption, HTTP keep-alive |
