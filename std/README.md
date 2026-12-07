# Biblioteca estándar de `qtt-lang` (`std/`)

Biblioteca estándar **100% integrada en puro `qtt-lang`**, sin `extern` a librerías C de terceros, sin GC ni RC, verificada estáticamente mediante linealidad QTT + *Mutable Value Semantics* (MVS) y compilada a **C99 estricto** (`-std=c99 -Wall -Werror -pedantic`).

## Principios de diseño

1. **Todo integrado en puro `qtt-lang`**: las estructuras de datos, parsers, tablas hash, serializadores, algoritmos criptográficos (SHA-256, SHA-512/384, HMAC, HKDF, PBKDF2, ChaCha20-Poly1305 AEAD, AES-128/256 + GCM, X25519 y Ed25519), HTTP/1.1, resolver DNS RFC 1035, handshake y record layer TLS 1.3 RFC 8446, aritmética de calendario ISO-8601 (`std/time`), paginación con Write-Ahead Log CRC32 (`std/pager`) y motor relacional SQL + KV (`std/db`) están escritos íntegramente en `.qtt`. Solo las operaciones inevitables del sistema operativo (E/S de consola/ficheros/random-access/`fsync`/`truncate`, lectura de `/dev/urandom`, reloj del sistema y sockets TCP/UDP bloqueantes con timeout) usan primitivas mínimas del compilador (`File`, `Socket`, `time_now_*`).
2. **Ownership lineal sin fugas (`0 leaks` garantizado en compilación)**: todo recurso con heap, fichero o descriptor (`DynBuf`, `File`, `Socket`, `IntMap`, `StrMap`, `JsonDoc`, `Sha256State`, `Sha512State`, `EdPoint`, `HttpHeaders`, `HttpRequest`, `HttpResponse`, `DnsMessage`, `TlsClientPending`, `TlsServerPending`, `TlsConn`, `Pager`, `Db`, `DbResult`, y todos los `Res*` lineales) es un tipo `linear` que debe consumirse o liberarse deterministamente (`*_free`, `sha256_final`, `sha512_final`, `sha384_final`, `fs_close`, `tcp_close`, `udp_close`, `tls_close`, `pager_close`, `db_close`, `db_result_free`, `match` exhaustivo).
3. **Capas limpias y zero-runtime opcional**:
   * `std/result.qtt` es 100% *zero-heap* y *zero-stdio* (no emite `malloc`, `free`, `<stdlib.h>` ni `<stdio.h>`).
   * `std/str.qtt`, `std/map.qtt`, `std/json.qtt`, `std/sha512.qtt`, `std/aes.qtt` y `std/curve25519.qtt` son C99 puro **sin `<stdio.h>` ni POSIX** (`_POSIX_C_SOURCE = 0`, `<stdio.h> = 0`).
   * `std/crypto.qtt` mantiene ISO C99 puro (usa `/dev/urandom` vía `<stdio.h>` en `crypto_random_bytes`; cero `_POSIX_C_SOURCE` y cero dependencia de red).
   * `#define _POSIX_C_SOURCE 200112L` solo se emite cuando el programa usa `Socket`, `io_fsync`, `io_truncate` o `time_now_mono_ms`; `<unistd.h>` solo para `Socket`, `io_fsync` o `io_truncate`; `<sys/time.h>` solo para `Socket`; `<time.h>` solo para `time_now_unix_sec` o `time_now_mono_ms`.
4. **Espacios de nombres sin colisiones**: todos los constructores de `enum` y funciones llevan prefijos de módulo (`err_code_*`, `ord_*`, `sint_*`, `opt_*`, `res_*`, `byte_*`, `str_*`, `buf_*`, `span_*`, `hash_*`, `intmap_*`, `strmap_*`, `json_*`, `stdout_*`, `stderr_*`, `stdin_*`, `cli_*`, `fs_*`, `sha256_*`, `hmac_sha256_*`, `crypto_*`, `hkdf_*`, `pbkdf2_*`, `chacha20_*`, `poly1305_*`, `aead_*`, `u64_*`, `sha512_*`, `sha384_*`, `hmac_sha512_*`, `hmac_sha384_*`, `aes*`, `x25519_*`, `ed25519_*`, `ed_point_*`, `net_*`, `tcp_*`, `udp_*`, `http_*`, `dns_*`, `tls*`, `time_*`, `crc32_*`, `pager_*`, `db_*`, `sql_*`), permitiendo importar los **17 módulos** juntos (incluida deduplicación en diamante desde subdirectorios).
5. **C99 sin UB**: sin desplazamientos `>= 32`, sin aritmética con overflow indefinido (emulación explícita `U64` en `std/sha512.qtt`; Poly1305 en 13 limbs × 10 bits en puro `U32`; $\mathbb{F}_{2^{255}-19}$ en 32 limbs radix-$2^8$ en `std/curve25519.qtt`; parseo decimal/hex y conversión `DateTime` → Unix con detección de `ErrOverflow`), operaciones en tiempo constante (`crypto_ct_eq`, `aes_ct_eq`, `fe_cswap`, `fe_cmov`, `ed_point_cmov`), validación estricta de escalares/puntos Ed25519 ($S < \ell$, $y < p$), límites de saltos en punteros DNS (máx. 64) y comprobación CRC32 en páginas/WAL.

---

## Módulos disponibles en v1 + v2 + v3 + v4 (17 módulos, 17.853 líneas)

| Módulo | Líneas | Dependencias | Resumen |
|---|---:|---|---|
| [`result.qtt`](result.qtt) | 352 | *(ninguna — zero-heap)* | `ErrCode`, `Ord`, enteros con signo `SInt`, `Opt*` y `Res*` |
| [`str.qtt`](str.qtt) | 1.129 | `result.qtt` | `StrSpan`, `OptBuf`, `ResBuf`, ASCII, comparación, búsqueda, slicing, parseo y formateo, FNV-1a |
| [`map.qtt`](map.qtt) | 923 | `result.qtt`, `str.qtt` | `IntMap` (`U32 -> U32`) y `StrMap` (`String -> U32`) con open addressing y compactación |
| [`json.qtt`](json.qtt) | 1.458 | `result.qtt`, `str.qtt` | Parser RFC 8259, arena lineal `JsonDoc`, constructor/accesores y serializador compacto/pretty |
| [`io.qtt`](io.qtt) | 197 | `result.qtt`, `str.qtt` | `stdout`/`stderr`/`stdin` (`stdin_read_line` CRLF/LF) y argumentos CLI |
| [`fs.qtt`](fs.qtt) | 311 | `result.qtt`, `str.qtt` | `ResFile` lineal, lectura/escritura/append/copia/borrado y rutas |
| [`crypto.qtt`](crypto.qtt) | 1.670 | `result.qtt`, `str.qtt` (+ `<stdio.h>` CSPRNG) | SHA-256, HMAC-SHA-256, CSPRNG, hex, `crypto_ct_eq`, HKDF-SHA-256 (RFC 5869), PBKDF2-HMAC-SHA256 (RFC 6070), ChaCha20 + Poly1305 + AEAD (RFC 8439) |
| [`sha512.qtt`](sha512.qtt) | 738 | `result.qtt`, `str.qtt` *(zero-stdio/POSIX)* | Aritmética `U64` emulada en `U32`, FIPS 180-4 SHA-512 y SHA-384, HMAC-SHA-512 y HMAC-SHA-384 (RFC 4231) |
| [`aes.qtt`](aes.qtt) | 782 | `result.qtt`, `str.qtt` *(zero-stdio/POSIX)* | FIPS 197 AES-128 y AES-256 (bloque + expansión de claves) y NIST SP 800-38D GHASH + AES-128/256-GCM |
| [`curve25519.qtt`](curve25519.qtt) | 1.217 | `result.qtt`, `str.qtt`, `sha512.qtt` *(zero-stdio/POSIX)* | Aritmética $\mathbb{F}_{2^{255}-19}$ en 32 limbs, RFC 7748 X25519 y RFC 8032 Ed25519 (`EdPoint linear`) |
| [`net.qtt`](net.qtt) | 248 | `result.qtt`, `str.qtt` (+ `Socket` POSIX) | `ResSocket` lineal, IPv4/loopback, TCP (`tcp_*`), UDP (`udp_*`) y `net_set_timeout_ms` |
| [`http.qtt`](http.qtt) | 1.221 | `result.qtt`, `str.qtt`, `net.qtt` | `HttpHeaders`, `HttpRequest`, `HttpResponse`, `ResHttpReq`/`ResHttpResp` lineales, parser/serializador HTTP/1.1 (`Content-Length` y `Transfer-Encoding: chunked`), cliente/servidor sobre `Socket` |
| [`dns.qtt`](dns.qtt) | 666 | `result.qtt`, `str.qtt`, `crypto.qtt`, `net.qtt` | Codec binario RFC 1035 (punteros de compresión y rechazo de bucles), `DnsMessage` lineal y resolver UDP `A` (`dns_query_udp_a`) |
| [`tls.qtt`](tls.qtt) | 2.117 | `result.qtt`, `str.qtt`, `crypto.qtt`, `aes.qtt`, `curve25519.qtt`, `net.qtt` | TLS 1.3 (RFC 8446): key schedule, record layer AEAD (`0x1301` y `0x1303`), codec DER X.509 v3 Ed25519 y handshake cliente/servidor |
| [`time.qtt`](time.qtt) | 287 | `result.qtt`, `str.qtt` (+ `<time.h>`) | Reloj Unix/monotónico, años bisiestos, calendario gregoriano `U32` (`1970`–`2106`), formateo y parseo ISO-8601 UTC |
| [`pager.qtt`](pager.qtt) | 832 | `result.qtt`, `str.qtt`, `fs.qtt` (+ `io_{open_rw,seek,file_size,read_buf,fsync,truncate}`) | Páginas fijas de 4096 B, CRC32 IEEE 802.3, WAL (`-wal`), transacciones `begin`/`commit`/`rollback`, recuperación ante fallos y `checkpoint` |
| [`db.qtt`](db.qtt) | 3.705 | `result.qtt`, `str.qtt`, `map.qtt`, `pager.qtt` | Motor KV persistente y motor SQL (`CREATE/DROP TABLE`, `INSERT`, `SELECT`, `UPDATE`, `DELETE`, `WHERE`, `ORDER BY`, `LIMIT`/`OFFSET`, `COUNT(*)`, transacciones) |

---

## Referencia rápida

### `std/result.qtt` (zero-heap, zero-stdio)

* **Tipos**:
  * `(enum ErrCode (ErrNone) (ErrInvalid) (ErrOverflow) (ErrOutOfBounds) (ErrNotFound) (ErrIo) (ErrSyntax) (ErrType) (ErrEof) (ErrFull))`
  * `(enum Ord (OrdLt) (OrdEq) (OrdGt))`
  * `(struct SInt (neg Bool) (mag U32))` (normalizado: `-0` ≡ `+0`)
  * Opcionales y resultados por valor: `OptU32`, `OptU8`, `OptBool`, `OptSInt`, `ResU32`, `ResU8`, `ResBool`, `ResSInt`, `ResUnit`.
* **Funciones principales**:
  * `err_code_id`, `err_code_eq`, `err_code_str`
  * `ord_id`, `ord_eq`, `ord_is_lt`, `ord_is_eq`, `ord_is_gt`
  * `sint_zero`, `sint_pos`, `sint_neg`, `sint_is_zero`, `sint_is_neg`, `sint_mag`, `sint_eq`, `sint_lt`, `sint_cmp`
  * `opt_<t>_is_some`, `opt_<t>_unwrap_or`; `res_<t>_is_ok`, `res_<t>_unwrap_or`, `res_<t>_err`; `res_unit_is_ok`, `res_unit_err`.

### `std/str.qtt`

* **Tipos**: `StrSpan (off U32) (len U32)`, `OptSpan`, `OptBuf linear`, `ResBuf linear` (`opt_buf_free`, `res_buf_free`).
* **Predicados y caso ASCII**: `byte_is_space`, `byte_is_digit`, `byte_is_hex_digit`, `byte_hex_val`, `byte_is_alpha`, `byte_is_alnum`, `byte_to_lower`, `byte_to_upper`.
* **Comparación**: `str_cmp`, `buf_cmp`, `buf_eq`, `buf_eq_str`, `span_valid`, `span_eq`, `span_eq_str`, `span_cmp`.
* **Búsqueda**: `str_starts_with`, `str_ends_with`, `str_find_byte`, `str_rfind_byte`, `str_find`, `str_contains`, `buf_starts_with_str`, `buf_ends_with_str`, `buf_find_byte`, `buf_find_str`.
* **Construcción, subcadenas y transformación**: `buf_from_str`, `buf_clone`, `buf_push_str`, `buf_push_buf`, `buf_push_span`, `buf_push_repeat`, `str_slice_to_buf`, `buf_slice`, `buf_trim_span`, `buf_to_lower_inplace`, `buf_to_upper_inplace`.
* **Parseo entero (con `ErrOverflow` / `ErrInvalid` / `ErrOutOfBounds`)**: `str_parse_u32`, `buf_parse_u32`, `span_parse_u32`, `str_parse_sint`, `span_parse_sint`, `str_parse_hex_u32`, `span_parse_hex_u32`.
* **Formateo y hash**: `buf_push_u32`, `buf_push_sint`, `buf_push_hex_u8`, `buf_push_hex_u32`, `buf_push_hex_u32_pad8`, `buf_push_bool`, `hash_u32`, `hash_fnv1a_str`, `hash_fnv1a_span`, `hash_fnv1a_buf`.

### `std/map.qtt`

* **`IntMap linear` (`U32 -> U32`)**: `intmap_new`, `intmap_new_cap`, `intmap_free`, `intmap_len`, `intmap_is_empty`, `intmap_clear`, `intmap_get`, `intmap_contains`, `intmap_set` (devuelve `OptU32` previo), `intmap_remove` (devuelve `OptU32`), `intmap_slot_count`, `intmap_slot_occupied`, `intmap_slot_key`, `intmap_slot_val`.
* **`StrMap linear` (`String -> U32`)**: `strmap_new`, `strmap_new_cap`, `strmap_free`, `strmap_len`, `strmap_is_empty`, `strmap_clear`, `strmap_get_str`, `strmap_get_buf`, `strmap_get_span`, `strmap_contains_str`, `strmap_contains_buf`, `strmap_set_str`, `strmap_set_buf`, `strmap_remove_str`, `strmap_remove_buf`, `strmap_slot_count`, `strmap_slot_occupied`, `strmap_slot_val`, `strmap_slot_key_push`.
* El rehash automático al 75% de carga (contando tombstones) duplica capacidad si `len * 2 >= cap` o compacta tombstones y `pool` manteniendo capacidad si `len * 2 < cap`.

### `std/json.qtt`

* **Tipos**: `JsonKind`, `JsonDoc linear`, `ResJson linear` (`OkJson` / `ErrJson ErrCode U32`, `res_json_free`).
* **Parser RFC 8259**: `json_parse_buf`, `json_parse_str` (profundidad máxima 128 → `ErrOverflow`, números estrictos, rechazo de caracteres de control `< 0x20`, escapes `\" \\ \/ \b \f \n \r \t \uXXXX` incluyendo pares subrogados UTF-16 → UTF-8).
* **Construcción y acceso**: `json_doc_new`, `json_doc_free`, `json_doc_root`, `json_doc_set_root`, `json_new_null`, `json_new_bool`, `json_new_u32`, `json_new_sint`, `json_new_num_str`, `json_new_str`, `json_new_str_buf`, `json_new_arr`, `json_new_obj`, `json_arr_push`, `json_obj_set_str`, `json_obj_set_buf`, `json_kind`, `json_is_*`, `json_as_bool`, `json_as_u32`, `json_as_sint`, `json_num_push`, `json_str_eq`, `json_str_push`, `json_arr_len`, `json_arr_get`, `json_obj_len`, `json_obj_get_str`, `json_obj_get_buf`.
* **Serializador**: `json_write_compact`, `json_write_pretty`, `json_to_buf`, `json_to_pretty_buf`.

```lisp
(import "std/json.qtt")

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

### `std/io.qtt`

* **Consola**: `stdout_write_buf`, `stdout_write_str`, `stdout_writeln_str`, `stdout_writeln_buf`, `stdout_write_u32`, `stdout_flush`, `stderr_write_buf`, `stderr_write_str`, `stderr_writeln_str`, `stderr_writeln_buf`, `stderr_flush`, `stdin_read_byte`, `stdin_read_line` (recorta `\r\n` y `\n`), `stdin_read_all`.
* **CLI**: `cli_argc`, `cli_arg_push`, `cli_arg`, `cli_arg_eq`, `cli_has_flag`, `cli_flag_value`.

### `std/fs.qtt`

* **Handles lineales**: `ResFile linear`, `res_file_free`, `fs_open_read_buf`, `fs_open_read_str`, `fs_open_write_buf`, `fs_open_write_str`, `fs_open_append_buf`, `fs_open_append_str`, `fs_close`, `fs_read_byte`, `fs_read_all_file`, `fs_write_file_buf`, `fs_write_file_str`.
* **Alto nivel y rutas**: `fs_read_file_buf`, `fs_read_file_str`, `fs_write_file_all_buf`, `fs_write_file_all_str`, `fs_append_file_buf`, `fs_append_file_str`, `fs_exists_buf`, `fs_exists_str`, `fs_remove_buf`, `fs_remove_str`, `fs_copy_file_buf`, `fs_path_dirname`, `fs_path_basename`, `fs_path_ext`, `fs_path_join`.

### `std/crypto.qtt`

* **SHA-256 (FIPS 180-4)**: `Sha256Digest`, `Sha256State linear`, `sha256_init`, `sha256_update_byte`, `sha256_update_buf`, `sha256_update_str`, `sha256_final`, `sha256_buf`, `sha256_str`, `sha256_digest_eq`, `sha256_digest_to_bytes`, `sha256_digest_to_hex`.
* **HMAC-SHA-256 (RFC 2104)**: `hmac_sha256_buf`, `hmac_sha256_str`.
* **Entropía, hex y comparación constante (v2)**: `crypto_random_bytes` (`/dev/urandom` vía `<stdio.h>` ISO C99), `crypto_ct_eq`, `crypto_hex_encode`, `crypto_hex_decode_buf`, `crypto_hex_decode_str`.
* **Derivación de claves (v2)**: `hkdf_sha256_extract`, `hkdf_sha256_expand` (RFC 5869, máx. `255 * 32 = 8160` bytes), `pbkdf2_hmac_sha256` (RFC 2898 / RFC 6070).
* **Cifrado autenticado (v2, puro `qtt-lang` sobre `U32`)**: `chacha20_block`, `chacha20_xor` (RFC 8439 §2.3–2.4), `poly1305_mac` (RFC 8439 §2.5 en 13 limbs × 10 bits), `aead_chacha20_poly1305_encrypt`, `aead_chacha20_poly1305_decrypt` (RFC 8439 §2.8, verifica el tag en tiempo constante antes de escribir texto plano).

### `std/sha512.qtt` (zero-stdio, zero-POSIX)

* **`U64` emulado (`U64 { hi, lo }`)**: `u64_new`, `u64_zero`, `u64_eq`, `u64_not`, `u64_and`, `u64_or`, `u64_xor`, `u64_add`, `u64_shr`, `u64_rotr`, `u64_from_be_buf`, `u64_push_be`.
* **SHA-512 y SHA-384 (FIPS 180-4)**: `Sha512Digest`, `Sha384Digest`, `Sha512State linear`, `sha512_init`, `sha384_init`, `sha512_update_byte`, `sha512_update_buf`, `sha512_update_str`, `sha512_final`, `sha384_final`, `sha512_buf`, `sha512_str`, `sha384_buf`, `sha384_str`, `sha512_digest_eq`, `sha384_digest_eq`, `sha512_digest_to_bytes`, `sha384_digest_to_bytes`, `sha512_digest_to_hex`, `sha384_digest_to_hex`.
* **HMAC-SHA-512 / HMAC-SHA-384 (RFC 4231)**: `hmac_sha512_buf`, `hmac_sha512_str`, `hmac_sha384_buf`, `hmac_sha384_str`.

### `std/aes.qtt` (zero-stdio, zero-POSIX)

* **AES-128 y AES-256 en bloque (FIPS 197)**: `aes128_expand_key`, `aes256_expand_key`, `aes128_encrypt_block`, `aes128_decrypt_block`, `aes256_encrypt_block`, `aes256_decrypt_block`.
* **AES-GCM AEAD (NIST SP 800-38D)**: `aes_gcm_gf128_mul`, `aes_gcm_ghash`, `aes128_gcm_encrypt`, `aes128_gcm_decrypt`, `aes256_gcm_encrypt`, `aes256_gcm_decrypt` (nonce fijo de 12 bytes, AAD arbitrario, verificación de tag de 16 bytes en tiempo constante antes de escribir texto plano).

### `std/curve25519.qtt` (zero-stdio, zero-POSIX)

* **X25519 (RFC 7748)**: `x25519` (escalar 32B + coordenada `u` 32B → secreto compartido 32B), `x25519_base` (escalar 32B → clave pública 32B), `x25519_is_zero` (comprobación de punto nulo en tiempo constante).
* **Ed25519 (RFC 8032)**: `EdPoint linear` (`ed_point_new_identity`, `ed_point_new_base`, `ed_point_free`, `ed_point_clone`, `ed_point_add`, `ed_point_scalarmult`, `ed_point_encode`, `ed_point_decode`), `ed25519_public_key`, `ed25519_sign`, `ed25519_verify` (devuelve `ResBool`, exige $S < \ell$ y $y < p$ canónicos y rechaza $x = 0$ con bit de signo `1`).

### `std/net.qtt`

* **Handles lineales**: `ResSocket linear` (`OkSocket Socket` / `ErrSocket ErrCode`), `res_socket_free`.
* **Direcciones**: `net_ipv4(a, b, c, d)`, `net_ipv4_loopback()`, `net_ipv4_any()`.
* **Ciclo de vida y E/S TCP**: `tcp_listen_ipv4`, `tcp_listen_loopback`, `tcp_connect_buf`, `tcp_connect_str`, `tcp_accept`, `tcp_local_port`, `tcp_close`, `tcp_send_buf`, `tcp_send_str`, `tcp_recv_chunk`, `tcp_recv_exact`, `tcp_recv_all`.
* **UDP y timeouts (v4)**: `udp_bind_ipv4`, `udp_bind_loopback`, `udp_local_port`, `udp_send_to`, `udp_recv_from` (escribe `[ip_be, port]` en `meta_out`), `net_set_timeout_ms`, `udp_close`.

### `std/http.qtt`

* **Tipos lineales**: `HttpHeaders`, `HttpRequest`, `HttpResponse`, `ResHttpReq`, `ResHttpResp` (`http_headers_free`, `http_req_free`, `http_resp_free`, `res_http_req_free`, `res_http_resp_free`).
* **Cabeceras (insensibles a mayúsculas/minúsculas)**: `http_headers_new`, `http_headers_len`, `http_headers_add_buf`, `http_headers_add_str`, `http_headers_has_str`, `http_headers_get_str`, `http_headers_get_at`.
* **Construcción y serialización**: `http_status_reason`, `http_req_new`, `http_req_add_header`, `http_req_set_body_buf`, `http_req_set_body_str`, `http_resp_new`, `http_resp_add_header`, `http_resp_set_body_buf`, `http_resp_set_body_str`, `http_write_request`, `http_write_response`.
* **Parser y red HTTP/1.1 (RFC 9112)**: `http_parse_request_buf`, `http_parse_response_buf`, `http_decode_chunked`, `http_send_request`, `http_send_response`, `http_read_request`, `http_read_response`, `http_get_str`, `http_post_json_str`.

### `std/dns.qtt`

* **Tipos**: `DnsHeader`, `DnsQuestion`, `DnsRecord`, `DnsMessage linear`, `ResDnsMessage linear` (`dns_msg_free`, `res_dns_msg_free`).
* **Constantes y cabecera**: `dns_type_a` (`1`), `dns_type_ns` (`2`), `dns_type_cname` (`5`), `dns_type_txt` (`16`), `dns_type_aaaa` (`28`), `dns_class_in` (`1`), `dns_hdr_is_response`, `dns_hdr_rcode`, `dns_hdr_rd`, `dns_hdr_ra`.
* **Codec RFC 1035**: `dns_encode_name_buf`, `dns_encode_name_str`, `dns_decode_name` (soporta punteros de compresión `0xC0xx` y corta bucles > 64 saltos con `ErrSyntax`), `dns_build_query_type`, `dns_build_query_a`, `dns_build_response_a`, `dns_build_response_a_compressed`, `dns_parse_message`.
* **Accesores y resolver UDP**: `dns_msg_header`, `dns_msg_question_count`, `dns_msg_answer_count`, `dns_msg_question_name_push`, `dns_msg_question_type`, `dns_msg_answer_type`, `dns_msg_answer_class`, `dns_msg_answer_ttl`, `dns_msg_answer_name_push`, `dns_msg_answer_rdata_push`, `dns_msg_answer_ipv4`, `dns_msg_first_a`, `dns_query_udp_a` (con `timeout_ms` y reintentos sobre `Socket` UDP lineal).

### `std/tls.qtt`

* **Cipher suites (RFC 8446)**: `tls13_cs_aes128_gcm` (`4865` / `0x1301`), `tls13_cs_chacha20_poly1305` (`4867` / `0x1303`).
* **Tipos lineales**: `TlsClientPending`, `ResTlsClientPending`, `TlsServerPending`, `ResTlsServerPending`, `TlsConn`, `ResTlsConn` (`tls_client_pending_free`, `res_tls_client_pending_free`, `tls_server_pending_free`, `res_tls_server_pending_free`, `tls_close`, `res_tls_conn_free`).
* **Key schedule & record layer**: `tls13_hkdf_expand_label`, `tls13_derive_secret`, `tls13_early_secret`, `tls13_handshake_secret`, `tls13_master_secret`, `tls13_derive_traffic_keys`, `tls13_finished_verify_data`, `tls13_make_nonce`, `tls13_record_encrypt`, `tls13_record_decrypt`.
* **Certificados X.509 DER Ed25519**: `tls13_build_ed25519_cert_der`, `tls13_extract_ed25519_pubkey_der`.
* **Handshake y datos de aplicación**: `tls_client_start`, `tls_server_respond`, `tls_client_finish`, `tls_server_finish`, `tls_client_connect_ed25519` (verifica `CertificateVerify` + `Finished` + clave Ed25519 esperada), `tls_conn_cipher_suite`, `tls_send_app_data`, `tls_recv_app_data`, `tls_send_close_notify`.

```lisp
(import "std/tls.qtt")

(fn connect_and_ping (params (read expected_pk32 (DynBuf U8)) (w port U32)) (ret U32)
  (body
    (let (w cs) (tls13_cs_aes128_gcm))
    (let (1 cres) (tls_client_connect_ed25519 "127.0.0.1" port "localhost" cs (read expected_pk32)))
    (match cres
      ((ErrTlsConn _) (return 1))
      ((OkTlsConn conn)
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

### `std/time.qtt`

* **Tipos**: `DateTime (year month day hour min sec)` y `(enum ResDateTime (OkDateTime DateTime) (ErrDateTime ErrCode))`.
* **Relojes**: `time_unix_sec`, `time_mono_ms`, `time_elapsed_ms`.
* **Calendario e ISO-8601 UTC (`U32` `1970-01-01T00:00:00Z` – `2106-02-07T06:28:15Z`)**: `time_is_leap_year`, `time_days_in_year`, `time_days_in_month`, `time_from_unix_sec`, `time_to_unix_sec` (detecta fechas inválidas con `ErrInvalid` y `> UINT32_MAX` con `ErrOverflow`), `time_format_iso8601`, `time_parse_iso8601_buf`, `time_parse_iso8601_str`.

### `std/pager.qtt`

* **Formato y checksums**: páginas fijas de **4096 B** (`pager_page_size`), `crc32_buf_range`, `crc32_buf` (IEEE 802.3) y WAL en `<ruta>-wal` con frames CRC32 (solo se aceptan transacciones completas hasta el commit frame más reciente; colas truncadas o corruptas se ignoran/truncan al reabrir).
* **Tipos lineales**: `Pager`, `ResPager` (`res_pager_free`).
* **Ciclo de vida y transacciones**: `pager_open_buf`, `pager_open_str`, `pager_close`, `pager_page_count`, `pager_meta0`, `pager_meta1`, `pager_meta2`, `pager_commit_seq`, `pager_wal_frames`, `pager_in_tx`, `pager_begin_tx`, `pager_set_meta`, `pager_alloc_page`, `pager_read_page`, `pager_write_page`, `pager_rollback_tx`, `pager_commit_tx`, `pager_checkpoint`.

### `std/db.qtt`

* **Tipos**: `DbColType` (`DbNull`, `DbInt`, `DbText`, `DbBool`), `Db linear`, `ResDb linear` (`res_db_free`), `DbResult linear`, `ResDbResult linear` (`db_result_free`, `res_db_result_free`).
* **Conexión y transacciones**: `db_open_buf`, `db_open_str`, `db_close`, `db_begin`, `db_commit`, `db_rollback`, `db_checkpoint`.
* **KV persistente integrado**: `db_kv_put_buf`, `db_kv_put_str`, `db_kv_get_buf`, `db_kv_get_str`, `db_kv_delete_buf`, `db_kv_delete_str`, `db_kv_count`.
* **Motor SQL integrado sobre `Pager`**: `db_exec`, `db_exec_buf` (`CREATE TABLE (... [PRIMARY KEY])`, `DROP TABLE`, `INSERT INTO ... VALUES ...`, `SELECT ... [WHERE ...] [ORDER BY ... [ASC|DESC]] [LIMIT ...] [OFFSET ...]`, `SELECT COUNT(*)`, `UPDATE ... SET ... [WHERE ...]`, `DELETE FROM ... [WHERE ...]`, `BEGIN [TRANSACTION]`, `COMMIT`, `ROLLBACK`, `CHECKPOINT`).
* **Lectura de resultados**: `db_result_rows_affected`, `db_result_col_count`, `db_result_row_count`, `db_result_col_name_push`, `db_result_cell_type`, `db_result_cell_is_null`, `db_result_cell_sint`, `db_result_cell_u32`, `db_result_cell_bool`, `db_result_cell_text_push`.

```lisp
(import "std/db.qtt")

(fn main (params) (ret U32)
  (body
    (let (1 dr) (db_open_str "/tmp/ejemplo.db"))
    (match dr
      ((ErrDb _) (return 1))
      ((OkDb db)
        (let (1 r1) (db_exec (inout db) "CREATE TABLE t (id INT PRIMARY KEY, name TEXT)"))
        (res_db_result_free r1)
        (let (1 r2) (db_exec (inout db) "INSERT INTO t VALUES (1, 'qtt')"))
        (res_db_result_free r2)
        (let (1 q) (db_exec (inout db) "SELECT id FROM t WHERE id = 1"))
        (var val U32 99)
        (match q
          ((ErrDbResult _) (assign val 2))
          ((OkDbResult res)
            (let (w ov) (db_result_cell_u32 (read res) 0 0))
            (let (w v) (opt_u32_unwrap_or ov 99))
            (assign val v)
            (db_result_free res)))
        (db_close db)
        (return val)))))
```

---

## Hoja de ruta de `std/` (100% integrado en puro `qtt-lang`)

| Fase | Módulos / Alcance | Primitivas mínimas del SO/runtime | Implementación integrada en puro `qtt` |
|---|---|---|---|
| **v1 (hecho)** | `result`, `str`, `map`, `json`, `io`, `fs`, `crypto` (SHA-256 / HMAC) | `DynBuf`, `File`, `io_open_{read,write,append}`, `io_read_byte`, `io_read_stdin_byte`, `io_write_buf`, `io_remove`, `io_close`, `io_print_*`, `io_flush_*`, `io_arg*` | Tablas hash abiertas, parser/serializador RFC 8259, manejo de rutas y líneas, SHA-256 + HMAC-SHA-256 |
| **v2 (hecho)** | `crypto` (v2) + `net` (TCP) + `http` (HTTP/1.1) | `io_random_bytes` (`/dev/urandom` ISO C99) + `Socket` lineal (`net_tcp_listen`, `net_tcp_connect`, `net_tcp_accept`, `net_is_valid`, `net_local_port`, `net_send_buf`, `net_recv_buf`, `net_close`) | HKDF-SHA-256, PBKDF2-HMAC-SHA256, ChaCha20-Poly1305 AEAD (13×10-bit en puro `U32`), wrappers TCP, parser/serializador/cliente/servidor HTTP/1.1 (`Content-Length` y `chunked`) |
| **v3 (hecho)** | `time` + `pager` (4 KB CRC32 WAL) + `db` (KV + SQL) | `io_open_rw`, `io_seek`, `io_file_size`, `io_read_buf`, `io_fsync`, `io_truncate`, `time_now_unix_sec`, `time_now_mono_ms` | Relojes + calendario/ISO-8601 UTC, paginador 4096 B con CRC32 + WAL + crash recovery + checkpoint, motor KV persistente y motor SQL en puro `qtt` sin `libsqlite3` |
| **v4 (actual — hecho)** | `sha512` + `aes` + `curve25519` + `net` (UDP/timeout) + `dns` + `tls` | `net_udp_bind`, `net_udp_send_to`, `net_udp_recv_from`, `net_set_recv_timeout` (sobre `Socket` lineal + `<sys/time.h>`) | `U64` emulado, SHA-512/384 & HMAC, AES-128/256 + GCM, X25519 + Ed25519, UDP/timeout, resolver DNS RFC 1035 con compresión, handshake y record layer TLS 1.3 (`0x1301` y `0x1303`) |
| **v5 (próximo)** | PKI X.509 completo + `https` + compresión / regex | Ninguna (reutiliza `Socket`, `File`, `time` y criptografía v2/v4) | Validación completa de cadenas X.509/ASN.1 y fechas `std/time`, cliente/servidor HTTPS sobre `std/tls` + `std/http`, DEFLATE/zlib o regex DFA en puro `qtt` |
