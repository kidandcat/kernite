# Biblioteca estándar de `qtt-lang` (`std/`)

Biblioteca estándar **100% integrada en puro `qtt-lang`**, sin `extern` a librerías C de terceros, sin GC ni RC, verificada estáticamente mediante linealidad QTT + *Mutable Value Semantics* (MVS) y compilada a **C99 estricto** (`-std=c99 -Wall -Werror -pedantic`).

## Principios de diseño

1. **Todo integrado en puro `qtt-lang`**: las estructuras de datos, parsers, tablas hash, serializadores, algoritmos criptográficos (SHA-256, HMAC, HKDF, PBKDF2, ChaCha20, Poly1305, AEAD) y el protocolo HTTP/1.1 están escritos íntegramente en `.qtt`. Solo las operaciones inevitables del sistema operativo (E/S de consola/ficheros y lectura de `/dev/urandom` en ISO C99 `<stdio.h>`, y sockets TCP bloqueantes sobre `Socket` lineal con `<sys/socket.h>`/`<netdb.h>` únicamente cuando se usa `std/net`) usan primitivas lineales mínimas del compilador.
2. **Ownership lineal sin fugas (`0 leaks` garantizado en compilación)**: todo recurso con heap o descriptor (`DynBuf`, `File`, `Socket`, `IntMap`, `StrMap`, `JsonDoc`, `Sha256State`, `HttpHeaders`, `HttpRequest`, `HttpResponse`, `ResBuf`, `ResFile`, `ResSocket`, `ResJson`, `ResHttpReq`, `ResHttpResp`) es un tipo `linear` que debe consumirse o liberarse deterministamente (`*_free`, `sha256_final`, `fs_close`, `tcp_close`, `match` exhaustivo).
3. **Capas limpias y zero-runtime opcional**:
   * `std/result.qtt` es 100% *zero-heap* y *zero-stdio* (no emite `malloc`, `free`, `<stdlib.h>` ni `<stdio.h>`).
   * `std/str.qtt`, `std/map.qtt` y `std/json.qtt` no dependen de `<stdio.h>` ni de POSIX.
   * `std/crypto.qtt` mantiene ISO C99 puro (usa `/dev/urandom` vía `<stdio.h>` en `crypto_random_bytes`; cero `_POSIX_C_SOURCE` y cero dependencia de red).
   * `#define _POSIX_C_SOURCE 200112L` y cabeceras POSIX de sockets **solo** se emiten cuando el programa usa `Socket` (`std/net.qtt`, `std/http.qtt`).
4. **Espacios de nombres sin colisiones**: todos los constructores de `enum` y funciones llevan prefijos de módulo (`err_code_*`, `ord_*`, `sint_*`, `opt_*`, `res_*`, `byte_*`, `str_*`, `buf_*`, `span_*`, `hash_*`, `intmap_*`, `strmap_*`, `json_*`, `stdout_*`, `stderr_*`, `stdin_*`, `cli_*`, `fs_*`, `sha256_*`, `hmac_sha256_*`, `crypto_*`, `hkdf_*`, `pbkdf2_*`, `chacha20_*`, `poly1305_*`, `aead_*`, `net_*`, `tcp_*`, `http_*`), permitiendo importar los 9 módulos juntos (incluida deduplicación en diamante desde subdirectorios).
5. **C99 sin UB**: sin desplazamientos `>= 32`, sin aritmética con overflow indefinido (parseo decimal/hex con detección explícita de `ErrOverflow`; Poly1305 en 13 limbs × 10 bits en puro `U32` por debajo del 2,2% de `UINT32_MAX`), comparación en tiempo constante y verificación de límites.

---

## Módulos disponibles en v1 + v2 (9 módulos, 7.448 líneas)

| Módulo | Líneas | Dependencias | Resumen |
|---|---:|---|---|
| [`result.qtt`](result.qtt) | 352 | *(ninguna — zero-heap)* | `ErrCode`, `Ord`, enteros con signo `SInt`, `Opt*` y `Res*` |
| [`str.qtt`](str.qtt) | 1.129 | `result.qtt` | `StrSpan`, `OptBuf`, `ResBuf`, ASCII, comparación, búsqueda, slicing, parseo y formateo, FNV-1a |
| [`map.qtt`](map.qtt) | 923 | `result.qtt`, `str.qtt` | `IntMap` (`U32 -> U32`) y `StrMap` (`String -> U32`) con open addressing y compactación |
| [`json.qtt`](json.qtt) | 1.458 | `result.qtt`, `str.qtt` | Parser RFC 8259, arena lineal `JsonDoc`, constructor/accesores y serializador compacto/pretty |
| [`io.qtt`](io.qtt) | 197 | `result.qtt`, `str.qtt` | `stdout`/`stderr`/`stdin` (`stdin_read_line` CRLF/LF) y argumentos CLI |
| [`fs.qtt`](fs.qtt) | 311 | `result.qtt`, `str.qtt` | `ResFile` lineal, apertura R/W/append, lectura/escritura/copia/borrado y rutas |
| [`crypto.qtt`](crypto.qtt) | 1.670 | `result.qtt`, `str.qtt` (+ `<stdio.h>` CSPRNG) | SHA-256, HMAC-SHA-256, CSPRNG, hex, `crypto_ct_eq`, HKDF-SHA-256 (RFC 5869), PBKDF2-HMAC-SHA256 (RFC 6070), ChaCha20 + Poly1305 + AEAD (RFC 8439) |
| [`net.qtt`](net.qtt) | 187 | `result.qtt`, `str.qtt` (+ `Socket` POSIX) | `ResSocket` lineal, IPv4/loopback, `tcp_listen_*`, `tcp_connect_*`, `tcp_accept`, `tcp_local_port`, `tcp_send_*`, `tcp_recv_{chunk,exact,all}`, `tcp_close` |
| [`http.qtt`](http.qtt) | 1.221 | `result.qtt`, `str.qtt`, `net.qtt` | `HttpHeaders`, `HttpRequest`, `HttpResponse`, `ResHttpReq`/`ResHttpResp` lineales, parser/serializador HTTP/1.1 (`Content-Length` y `Transfer-Encoding: chunked`), cliente/servidor sobre `Socket` |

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

```lisp
(import "std/crypto.qtt")

(fn main (params) (ret U32)
  (body
    (let (1 key) (dbuf_new U8 32))
    (let (1 nonce) (dbuf_new U8 12))
    (let (w _) (crypto_random_bytes (inout key) 32))
    (let (w _2) (crypto_random_bytes (inout nonce) 12))
    (let (1 aad) (buf_from_str "hdr"))
    (let (1 pt) (buf_from_str "hola qtt"))
    (let (1 ct) (dbuf_new U8 32))
    (let (1 tag) (dbuf_new U8 16))
    (let (1 out) (dbuf_new U8 32))
    (let (w _3) (aead_chacha20_poly1305_encrypt (read key) (read nonce) (read aad) (read pt) (inout ct) (inout tag)))
    (let (w dr) (aead_chacha20_poly1305_decrypt (read key) (read nonce) (read aad) (read ct) (read tag) (inout out)))
    (let (w drok) (res_unit_is_ok dr))
    (let (w peq) (buf_eq (read out) (read pt)))
    (let (w ok) (andb drok peq))
    (dbuf_free out) (dbuf_free tag) (dbuf_free ct)
    (dbuf_free pt) (dbuf_free aad) (dbuf_free nonce) (dbuf_free key)
    (if ok (then (return 0)) (else (return 1)))))
```

### `std/net.qtt`

* **Handles lineales**: `ResSocket linear` (`OkSocket Socket` / `ErrSocket ErrCode`), `res_socket_free`.
* **Direcciones**: `net_ipv4(a, b, c, d)`, `net_ipv4_loopback()`, `net_ipv4_any()`.
* **Ciclo de vida y E/S TCP**: `tcp_listen_ipv4`, `tcp_listen_loopback`, `tcp_connect_buf`, `tcp_connect_str`, `tcp_accept`, `tcp_local_port`, `tcp_close`, `tcp_send_buf`, `tcp_send_str`, `tcp_recv_chunk`, `tcp_recv_exact`, `tcp_recv_all`.

### `std/http.qtt`

* **Tipos lineales**: `HttpHeaders`, `HttpRequest`, `HttpResponse`, `ResHttpReq`, `ResHttpResp` (`http_headers_free`, `http_req_free`, `http_resp_free`, `res_http_req_free`, `res_http_resp_free`).
* **Cabeceras (insensibles a mayúsculas/minúsculas)**: `http_headers_new`, `http_headers_len`, `http_headers_add_buf`, `http_headers_add_str`, `http_headers_has_str`, `http_headers_get_str`, `http_headers_get_at`.
* **Construcción y serialización**: `http_status_reason`, `http_req_new`, `http_req_add_header`, `http_req_set_body_buf`, `http_req_set_body_str`, `http_resp_new`, `http_resp_add_header`, `http_resp_set_body_buf`, `http_resp_set_body_str`, `http_write_request`, `http_write_response`.
* **Parser y red HTTP/1.1 (RFC 9112)**: `http_parse_request_buf`, `http_parse_response_buf`, `http_decode_chunked`, `http_send_request`, `http_send_response`, `http_read_request`, `http_read_response`, `http_get_str`, `http_post_json_str`.

```lisp
(import "std/http.qtt")

(fn main (params) (ret U32)
  (body
    (let (1 raw) (buf_from_str "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nHola\r\n0\r\n\r\n"))
    (let (1 pr) (http_parse_response_buf (read raw)))
    (dbuf_free raw)
    (match pr
      ((ErrHttpResp _) (return 1))
      ((OkHttpResp resp)
        (let (w st) (get resp status))
        (http_resp_free resp)
        (return st)))))
```

---

## Hoja de ruta de `std/` (100% integrado en puro `qtt-lang`)

| Fase | Módulos / Alcance | Primitivas mínimas del SO/runtime | Implementación integrada en puro `qtt` |
|---|---|---|---|
| **v1 (hecho)** | `result`, `str`, `map`, `json`, `io`, `fs`, `crypto` (SHA-256 / HMAC) | `DynBuf`, `File`, `io_open_{read,write,append}`, `io_read_byte`, `io_read_stdin_byte`, `io_write_buf`, `io_remove`, `io_close`, `io_print_*`, `io_flush_*`, `io_arg*` | Tablas hash abiertas, parser/serializador RFC 8259, manejo de rutas y líneas, SHA-256 + HMAC-SHA-256 |
| **v2 (actual — hecho)** | `crypto` (v2) + `net` (TCP) + `http` (HTTP/1.1) | `io_random_bytes` (`/dev/urandom` ISO C99) + `Socket` lineal (`net_tcp_listen`, `net_tcp_connect`, `net_tcp_accept`, `net_is_valid`, `net_local_port`, `net_send_buf`, `net_recv_buf`, `net_close`) | HKDF-SHA-256, PBKDF2-HMAC-SHA256, ChaCha20-Poly1305 AEAD (13×10-bit en puro `U32`), wrappers TCP, parser/serializador/cliente/servidor HTTP/1.1 (`Content-Length` y `chunked`) |
| **v3 (próximo)** | Cripto asimétrica/AES + DNS/TLS 1.3 + `std/time` | Sockets UDP (`net_udp_*`), reloj monotónico/UTC (`time_now_*`) | SHA-512/384, AES-GCM, X25519 y Ed25519 en puro `qtt`, resolver DNS sobre UDP, handshake y record layer TLS 1.3 sobre `std/crypto` |
| **v4** | `std/db` (motor SQL/SQLite integrado) | Primitivas lineales `io_seek`, `io_fsync`, `io_file_size`, `io_truncate` | Pager de páginas fijas, Write-Ahead Log (WAL), B+Tree lineal, parser SQL, planificador y VM en puro `qtt` sin `libsqlite3` |
