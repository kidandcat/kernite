# Kernite standard library (`std/`)

Standard library **100% built in pure Kernite**, with no `extern` to third-party C libraries and no GC or RC, statically verified through QTT linearity + *Mutable Value Semantics* (MVS) and compiled to **strict C99** (`-std=c99 -Wall -Werror -pedantic`).

## Design principles

1. **Everything built in pure Kernite**: data structures, parsers, hash tables, serializers, cryptographic algorithms (SHA-256, SHA-512/384, HMAC, HKDF, PBKDF2, ChaCha20-Poly1305 AEAD, AES-128/256 + GCM, X25519 and Ed25519), HTTP/1.1, the RFC 1035 DNS resolver, the RFC 8446 TLS 1.3 handshake and record layer, ISO-8601 calendar arithmetic (`std/time`), paging with a CRC32 Write-Ahead Log (`std/pager`) and the SQL + KV relational engine (`std/db`) are written entirely in `.kn`. Only unavoidable operating-system operations (console/file/random-access I/O, `fsync`/`truncate`, reading `/dev/urandom`, the system clock and blocking TCP/UDP sockets with timeouts) use minimal compiler primitives (`File`, `Socket`, `time_now_*`).
2. **Leak-free linear ownership (`0 leaks` guaranteed at compile time)**: every resource that holds heap memory, a file or a descriptor (`DynBuf`, `File`, `Socket`, `IntMap`, `StrMap`, `JsonDoc`, `Sha256State`, `Sha512State`, `EdPoint`, `HttpHeaders`, `HttpRequest`, `HttpResponse`, `DnsMessage`, `TlsClientPending`, `TlsServerPending`, `TlsConn`, `Pager`, `Db`, `DbResult`, and all linear `Res*`) is a `linear` type that must be consumed or freed deterministically (`*_free`, `sha256_final`, `sha512_final`, `sha384_final`, `fs_close`, `tcp_close`, `udp_close`, `tls_close`, `pager_close`, `db_close`, `db_result_free`, exhaustive `match`).
3. **Clean layers and optional zero-runtime**:
   * `std/result.kn` is 100% *zero-heap* and *zero-stdio* (emits no `malloc`, `free`, `<stdlib.h>` or `<stdio.h>`).
   * `std/str.kn`, `std/map.kn`, `std/json.kn`, `std/sha512.kn`, `std/aes.kn` and `std/curve25519.kn` are pure C99 **without `<stdio.h>` or POSIX** (`_POSIX_C_SOURCE = 0`, `<stdio.h> = 0`).
   * `std/crypto.kn` stays pure ISO C99 (it uses `/dev/urandom` via `<stdio.h>` in `crypto_random_bytes`; zero `_POSIX_C_SOURCE` and zero network dependency).
   * `#define _POSIX_C_SOURCE 200112L` is only emitted when the program uses `Socket`, `io_fsync`, `io_truncate` or `time_now_mono_ms`; `<unistd.h>` only for `Socket`, `io_fsync` or `io_truncate`; `<sys/time.h>` only for `Socket`; `<time.h>` only for `time_now_unix_sec` or `time_now_mono_ms`.
4. **Collision-free namespaces**: all `enum` constructors and functions carry module prefixes (`err_code_*`, `ord_*`, `sint_*`, `opt_*`, `res_*`, `byte_*`, `str_*`, `buf_*`, `span_*`, `hash_*`, `intmap_*`, `strmap_*`, `json_*`, `stdout_*`, `stderr_*`, `stdin_*`, `cli_*`, `fs_*`, `sha256_*`, `hmac_sha256_*`, `crypto_*`, `hkdf_*`, `pbkdf2_*`, `chacha20_*`, `poly1305_*`, `aead_*`, `u64_*`, `sha512_*`, `sha384_*`, `hmac_sha512_*`, `hmac_sha384_*`, `aes*`, `x25519_*`, `ed25519_*`, `ed_point_*`, `net_*`, `tcp_*`, `udp_*`, `http_*`, `dns_*`, `tls*`, `time_*`, `crc32_*`, `pager_*`, `db_*`, `sql_*`), so all **17 modules** can be imported together (including diamond deduplication from subdirectories).
5. **UB-free C99**: no shifts `>= 32`, no arithmetic with undefined overflow (native `U64` with wrapping `add64`/`shr64` in `std/sha512.kn`; Poly1305 in 13 limbs × 10 bits in pure `U32`; $\mathbb{F}_{2^{255}-19}$ in 32 radix-$2^8$ limbs in `std/curve25519.kn`; decimal/hex parsing and `DateTime` → Unix conversion with `ErrOverflow` detection), constant-time operations (`crypto_ct_eq`, `aes_ct_eq`, `fe_cswap`, `fe_cmov`, `ed_point_cmov`), strict validation of Ed25519 scalars/points ($S < \ell$, $y < p$), jump limits on DNS pointers (max. 64) and CRC32 checks on pages/WAL.

---

## Modules available in v1 + v2 + v3 + v4 (17 modules, 17,364 lines)

| Module | Lines | Dependencies | Summary |
|---|---:|---|---|
| [`result.kn`](result.kn) | 331 | *(none — zero-heap)* | `ErrCode`, `Ord`, signed integers `SInt`, `Opt*` and `Res*` |
| [`str.kn`](str.kn) | 1,104 | `result.kn` | `StrSpan`, `(Opt (DynBuf U8))`, `(Res (DynBuf U8))`, ASCII, comparison, search, slicing, parsing and formatting, FNV-1a |
| [`map.kn`](map.kn) | 914 | `result.kn`, `str.kn` | `IntMap` (`U32 -> U32`) and `StrMap` (`String -> U32`) with open addressing and compaction |
| [`json.kn`](json.kn) | 1,454 | `result.kn`, `str.kn` | RFC 8259 parser, linear `JsonDoc` arena, builder/accessors and compact/pretty serializer |
| [`io.kn`](io.kn) | 192 | `result.kn`, `str.kn` | `stdout`/`stderr`/`stdin` (`stdin_read_line` CRLF/LF) and CLI arguments |
| [`fs.kn`](fs.kn) | 304 | `result.kn`, `str.kn` | Linear `(Res File)`, read/write/append/copy/remove and paths |
| [`crypto.kn`](crypto.kn) | 1,670 | `result.kn`, `str.kn` (+ `<stdio.h>` CSPRNG) | SHA-256, HMAC-SHA-256, CSPRNG, hex, `crypto_ct_eq`, HKDF-SHA-256 (RFC 5869), PBKDF2-HMAC-SHA256 (RFC 6070), ChaCha20 + Poly1305 + AEAD (RFC 8439) |
| [`sha512.kn`](sha512.kn) | 461 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | FIPS 180-4 SHA-512 and SHA-384, HMAC-SHA-512 and HMAC-SHA-384 (RFC 4231) on native `U64` |
| [`aes.kn`](aes.kn) | 782 | `result.kn`, `str.kn` *(zero-stdio/POSIX)* | FIPS 197 AES-128 and AES-256 (block + key expansion) and NIST SP 800-38D GHASH + AES-128/256-GCM |
| [`curve25519.kn`](curve25519.kn) | 1,214 | `result.kn`, `str.kn`, `sha512.kn` *(zero-stdio/POSIX)* | $\mathbb{F}_{2^{255}-19}$ arithmetic in 32 limbs, RFC 7748 X25519 and RFC 8032 Ed25519 (`EdPoint linear`) |
| [`net.kn`](net.kn) | 240 | `result.kn`, `str.kn` (+ POSIX `Socket`) | Linear `(Res Socket)`, IPv4/loopback, TCP (`tcp_*`), UDP (`udp_*`) and `net_set_timeout_ms` |
| [`http.kn`](http.kn) | 1,196 | `result.kn`, `str.kn`, `net.kn` | Linear `HttpHeaders`, `HttpRequest`, `HttpResponse`, `(Res HttpRequest)`/`(Res HttpResponse)`, HTTP/1.1 parser/serializer (`Content-Length` and `Transfer-Encoding: chunked`), client/server over `Socket` |
| [`dns.kn`](dns.kn) | 648 | `result.kn`, `str.kn`, `crypto.kn`, `net.kn` | RFC 1035 binary codec (compression pointers and loop rejection), linear `DnsMessage` and UDP `A` resolver (`dns_query_udp_a`) |
| [`tls.kn`](tls.kn) | 2,089 | `result.kn`, `str.kn`, `crypto.kn`, `aes.kn`, `curve25519.kn`, `net.kn` | TLS 1.3 (RFC 8446): key schedule, AEAD record layer (`0x1301` and `0x1303`), Ed25519 X.509 v3 DER codec and client/server handshake |
| [`time.kn`](time.kn) | 282 | `result.kn`, `str.kn` (+ `<time.h>`) | Unix/monotonic clock, leap years, `U32` Gregorian calendar (`1970`–`2106`), ISO-8601 UTC formatting and parsing |
| [`pager.kn`](pager.kn) | 820 | `result.kn`, `str.kn`, `fs.kn` (+ `io_{open_rw,seek,file_size,read_buf,fsync,truncate}`) | Fixed 4096 B pages, CRC32 IEEE 802.3, WAL (`-wal`), `begin`/`commit`/`rollback` transactions, crash recovery and `checkpoint` |
| [`db.kn`](db.kn) | 3,663 | `result.kn`, `str.kn`, `map.kn`, `pager.kn` | Persistent KV engine and SQL engine (`CREATE/DROP TABLE`, `INSERT`, `SELECT`, `UPDATE`, `DELETE`, `WHERE`, `ORDER BY`, `LIMIT`/`OFFSET`, `COUNT(*)`, transactions) |

---

## Quick reference

### `std/result.kn` (zero-heap, zero-stdio)

* **Types**:
  * `(enum ErrCode (ErrNone) (ErrInvalid) (ErrOverflow) (ErrOutOfBounds) (ErrNotFound) (ErrIo) (ErrSyntax) (ErrType) (ErrEof) (ErrFull))`
  * `(enum Ord (OrdLt) (OrdEq) (OrdGt))`
  * `(struct SInt (neg Bool) (mag U32))` (normalized: `-0` ≡ `+0`)
  * Generic option and result: `(enum (Opt T) (Some T) (None))` and `(enum (Res T) (Ok T) (Err ErrCode))`, monomorphized per use (`(Opt U32)`, `(Res SInt)`, `(Res File)`...; an instance with a linear payload is linear). Every module in `std/` uses them instead of the former per-type `OptU32`/`ResU32`/`ResFile`/... enums.
  * `(enum ResUnit (OkUnit) (ErrUnit ErrCode))` for fallible operations without a result (`Unit` is not a field type).
* **Main functions**:
  * `err_code_id`, `err_code_eq`, `err_code_str`
  * `ord_id`, `ord_eq`, `ord_is_lt`, `ord_is_eq`, `ord_is_gt`
  * `sint_zero`, `sint_pos`, `sint_neg`, `sint_is_zero`, `sint_is_neg`, `sint_mag`, `sint_eq`, `sint_lt`, `sint_cmp`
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
* **UDP and timeouts (v4)**: `udp_bind_ipv4`, `udp_bind_loopback`, `udp_local_port`, `udp_send_to`, `udp_recv_from` (writes `[ip_be, port]` to `meta_out`), `net_set_timeout_ms`, `udp_close`.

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
* **Handshake and application data**: `tls_client_start`, `tls_server_respond`, `tls_client_finish`, `tls_server_finish`, `tls_client_connect_ed25519` (verifies `CertificateVerify` + `Finished` + the expected Ed25519 key), `tls_conn_cipher_suite`, `tls_send_app_data`, `tls_recv_app_data`, `tls_send_close_notify`.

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

### `std/time.kn`

* **Types**: `DateTime (year month day hour min sec)` and `(Res DateTime)`.
* **Clocks**: `time_unix_sec`, `time_mono_ms`, `time_elapsed_ms`.
* **Calendar and ISO-8601 UTC (`U32` `1970-01-01T00:00:00Z` – `2106-02-07T06:28:15Z`)**: `time_is_leap_year`, `time_days_in_year`, `time_days_in_month`, `time_from_unix_sec`, `time_to_unix_sec` (detects invalid dates with `ErrInvalid` and `> UINT32_MAX` with `ErrOverflow`), `time_format_iso8601`, `time_parse_iso8601_buf`, `time_parse_iso8601_str`.

### `std/pager.kn`

* **Format and checksums**: fixed **4096 B** pages (`pager_page_size`), `crc32_buf_range`, `crc32_buf` (IEEE 802.3) and a WAL at `<path>-wal` with CRC32 frames (only complete transactions up to the most recent commit frame are accepted; truncated or corrupt tails are ignored/truncated on reopen).
* **Linear types**: `Pager`, `(Res Pager)` (`res_pager_free`).
* **Lifecycle and transactions**: `pager_open_buf`, `pager_open_str`, `pager_close`, `pager_page_count`, `pager_meta0`, `pager_meta1`, `pager_meta2`, `pager_commit_seq`, `pager_wal_frames`, `pager_in_tx`, `pager_begin_tx`, `pager_set_meta`, `pager_alloc_page`, `pager_read_page`, `pager_write_page`, `pager_rollback_tx`, `pager_commit_tx`, `pager_checkpoint`.

### `std/db.kn`

* **Types**: `DbColType` (`DbNull`, `DbInt`, `DbText`, `DbBool`), `Db linear`, `(Res Db)` (`res_db_free`), `DbResult linear`, `(Res DbResult)` (`db_result_free`, `res_db_result_free`).
* **Connection and transactions**: `db_open_buf`, `db_open_str`, `db_close`, `db_begin`, `db_commit`, `db_rollback`, `db_checkpoint`.
* **Built-in persistent KV**: `db_kv_put_buf`, `db_kv_put_str`, `db_kv_get_buf`, `db_kv_get_str`, `db_kv_delete_buf`, `db_kv_delete_str`, `db_kv_count`.
* **Built-in SQL engine on top of `Pager`**: `db_exec`, `db_exec_buf` (`CREATE TABLE (... [PRIMARY KEY])`, `DROP TABLE`, `INSERT INTO ... VALUES ...`, `SELECT ... [WHERE ...] [ORDER BY ... [ASC|DESC]] [LIMIT ...] [OFFSET ...]`, `SELECT COUNT(*)`, `UPDATE ... SET ... [WHERE ...]`, `DELETE FROM ... [WHERE ...]`, `BEGIN [TRANSACTION]`, `COMMIT`, `ROLLBACK`, `CHECKPOINT`).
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
| **v4 (current — done)** | `sha512` + `aes` + `curve25519` + `net` (UDP/timeout) + `dns` + `tls` | `net_udp_bind`, `net_udp_send_to`, `net_udp_recv_from`, `net_set_recv_timeout` (on linear `Socket` + `<sys/time.h>`) | Emulated `U64`, SHA-512/384 & HMAC, AES-128/256 + GCM, X25519 + Ed25519, UDP/timeout, RFC 1035 DNS resolver with compression, TLS 1.3 handshake and record layer (`0x1301` and `0x1303`) |
| **v5 (next)** | Full X.509 PKI + `https` + compression / regex | None (reuses `Socket`, `File`, `time` and v2/v4 cryptography) | Full X.509/ASN.1 chain validation and `std/time` dates, HTTPS client/server on top of `std/tls` + `std/http`, DEFLATE/zlib or DFA regex in pure Kernite |
