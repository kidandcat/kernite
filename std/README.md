# Biblioteca estándar de `qtt-lang` (`std/`)

Biblioteca estándar **100% integrada en puro `qtt-lang`**, sin `extern` a librerías C de terceros, sin GC ni RC, verificada estáticamente mediante linealidad QTT + *Mutable Value Semantics* (MVS) y compilada a **C99 estricto** (`-std=c99 -Wall -Werror -pedantic`).

## Principios de diseño

1. **Todo integrado en puro `qtt-lang`**: las estructuras de datos, parsers, tablas hash, serializadores y algoritmos criptográficos están escritos íntegramente en `.qtt`. Solo las operaciones inevitables del sistema operativo (E/S de consola/ficheros en ISO C99 `<stdio.h>` y, en fases futuras, sockets/entropía del SO) usan primitivas lineales mínimas del compilador.
2. **Ownership lineal sin fugas (`0 leaks` garantizado en compilación)**: todo recurso con heap o descriptor (`DynBuf`, `File`, `IntMap`, `StrMap`, `JsonDoc`, `Sha256State`, `ResBuf`, `ResFile`, `ResJson`) es un tipo `linear` que debe consumirse o liberarse deterministamente (`intmap_free`, `strmap_free`, `json_doc_free`, `sha256_final`, `fs_close`, `match` exhaustivo).
3. **Capas limpias y zero-runtime opcional**:
   * `std/result.qtt` es 100% *zero-heap* y *zero-stdio* (no emite `malloc`, `free`, `<stdlib.h>` ni `<stdio.h>`).
   * `std/str.qtt`, `std/map.qtt`, `std/json.qtt` y `std/crypto.qtt` no dependen de `<stdio.h>`.
4. **Espacios de nombres sin colisiones**: todos los constructores de `enum` y funciones llevan prefijos de módulo (`err_code_*`, `ord_*`, `sint_*`, `opt_*`, `res_*`, `byte_*`, `str_*`, `buf_*`, `span_*`, `hash_*`, `intmap_*`, `strmap_*`, `json_*`, `stdout_*`, `stderr_*`, `stdin_*`, `cli_*`, `fs_*`, `sha256_*`, `hmac_sha256_*`), permitiendo importar los 7 módulos juntos (incluida deduplicación en diamante desde subdirectorios).
5. **C99 sin UB**: sin desplazamientos `>= 32`, sin aritmética con overflow indefinido (parseo decimal/hex con detección explícita de `ErrOverflow`), y verificación de límites en índices y `StrSpan`.

---

## Módulos disponibles en v1 (5.184 líneas)

| Módulo | Líneas | Dependencias | Resumen |
|---|---:|---|---|
| [`result.qtt`](result.qtt) | 352 | *(ninguna — zero-heap)* | `ErrCode`, `Ord`, enteros con signo `SInt`, `Opt*` y `Res*` |
| [`str.qtt`](str.qtt) | 1.129 | `result.qtt` | `StrSpan`, `OptBuf`, `ResBuf`, ASCII, comparación, búsqueda, slicing, parseo y formateo, FNV-1a |
| [`map.qtt`](map.qtt) | 923 | `result.qtt`, `str.qtt` | `IntMap` (`U32 -> U32`) y `StrMap` (`String -> U32`) con open addressing y compactación |
| [`json.qtt`](json.qtt) | 1.458 | `result.qtt`, `str.qtt` | Parser RFC 8259, arena lineal `JsonDoc`, constructor/accesores y serializador compacto/pretty |
| [`io.qtt`](io.qtt) | 197 | `result.qtt`, `str.qtt` | `stdout`/`stderr`/`stdin` (`stdin_read_line` CRLF/LF) y argumentos CLI |
| [`fs.qtt`](fs.qtt) | 311 | `result.qtt`, `str.qtt` | `ResFile` lineal, apertura R/W/append, lectura/escritura/copia/borrado y rutas |
| [`crypto.qtt`](crypto.qtt) | 814 | `result.qtt`, `str.qtt` | SHA-256 (FIPS 180-4) y HMAC-SHA-256 (RFC 2104) en puro `qtt-lang` |

---

## Referencia rápida v1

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

* **SHA-256 (FIPS 180-4)**: `Sha256Digest`, `Sha256State linear`, `sha256_init`, `sha256_update_byte`, `sha256_update_buf`, `sha256_update_str`, `sha256_final`, `sha256_buf`, `sha256_str`, `sha256_digest_eq` (comparación en tiempo constante), `sha256_digest_to_bytes`, `sha256_digest_to_hex`.
* **HMAC-SHA-256 (RFC 2104)**: `hmac_sha256_buf`, `hmac_sha256_str`.

```lisp
(import "std/crypto.qtt")
(import "std/io.qtt")

(fn main (params) (ret U32)
  (body
    (let (w d) (sha256_str "abc"))
    (let (1 hex) (dbuf_new U8 64))
    (sha256_digest_to_hex d (inout hex))
    (stdout_writeln_buf (read hex))
    (dbuf_free hex)
    (return 0)))
```

---

## Hoja de ruta de `std/` (100% integrado en puro `qtt-lang`)

| Fase | Módulos / Alcance | Primitivas mínimas del SO/runtime | Implementación integrada en puro `qtt` |
|---|---|---|---|
| **v1 (actual)** | `result`, `str`, `map`, `json`, `io`, `fs`, `crypto` (SHA-256 / HMAC) | `DynBuf`, `File`, `io_open_{read,write,append}`, `io_read_byte`, `io_read_stdin_byte`, `io_write_buf`, `io_remove`, `io_close`, `io_print_*`, `io_flush_*`, `io_arg*` | Tablas hash abiertas, parser/serializador RFC 8259, manejo de rutas y líneas, SHA-256 + HMAC-SHA-256 |
| **v2** | `std/crypto` completo (`U64` opcional en runtime o aritmética 2×`U32`) | Fuente única de entropía CSPRNG del SO (`arc4random_buf` / `getrandom` / `BCryptGenRandom`) | SHA-512/384, HKDF, PBKDF2, ChaCha20-Poly1305, AES-GCM, X25519 y Ed25519 en puro `qtt` sin OpenSSL/libsodium |
| **v3** | `std/net` (sockets + HTTP + TLS 1.3) | Recurso lineal `Socket` (`net_tcp_connect`, `net_tcp_listen`, `net_tcp_accept`, `net_send`, `net_recv`, `net_close`, `net_udp_*`) | Resolver DNS sobre UDP, parser/cliente/servidor HTTP/1.1, handshake y record layer TLS 1.3 sobre `std/crypto` |
| **v4** | `std/db` (motor SQL/SQLite integrado) | Primitivas lineales `io_seek`, `io_fsync`, `io_file_size`, `io_truncate` | Pager de páginas fijas, Write-Ahead Log (WAL), B+Tree lineal, parser SQL, planificador y VM en puro `qtt` sin `libsqlite3` |
