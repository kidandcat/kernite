# qttc: lenguaje verificado sin runtime (QTT + MVS → C99) — Self-Hosted

Prototipo experimental y **autohospedado (self-hosted)** del diseño *"Lenguaje Verificado sin Runtime (MVS + QTT) para LLMs y Embebidos"*. Sin compilador externo ni dependencias:

* **Semilla C99 (`bootstrap/qttc.c`)**: salida C99 en punto fijo del compilador autohospedado (`stage0` se compila directamente con cualquier compilador ISO C99 como `cc`, `gcc`, `clang` o `zig cc`);
* **Compilador autohospedado (`selfhost/`, 8 módulos, 11.057 líneas)** escrito íntegramente en `qtt-lang`, con parser S-expr, kernel NbE, verificador QTT + MVS y backend C99;
* **Biblioteca estándar integrada (`std/`, 17 módulos, 17.853 líneas)** escrita en puro `qtt-lang` sin `extern` a librerías externas ([`std/README.md`](std/README.md));
* **Punto fijo bit-a-bit idéntico**: `stage0` (compilado desde `bootstrap/qttc.c`), `stage1` y `stage2` generan exactamente el mismo C99 (`stage1.c == stage2.c == bootstrap/qttc.c`, **602.351 bytes**, SHA-256 `1d32ef48780dd7a48c22669d53daa71929ca37231254f287c7a4361c7513b480`) compilado con `-std=c99 -Wall -Werror -pedantic -O2`.

Características principales:

* sintaxis plana de S-expressions en A-Normal Form, con literales de cadena (`"..."`) y carácter (`'a'`), más `(import "...")` con normalización de rutas, resolución relativa/raíz del proyecto y deduplicación en diamante;
* **tipos dependientes** (`Nat`, `Vec n a`, igualdad proposicional `Eq`, `Π`) mediante normalización por evaluación (NbE), pattern matching dependiente con refinamiento de índices y comprobación de terminación estructural;
* **multiplicidades QTT** `{0, 1, w}` y modos **MVS** `read` / `inout` con Ley de Exclusividad (incluidos préstamos disjuntos por campos `(field x f)`), tipos algebraicos `enum` con `match` exhaustivo, buffers dinámicos lineales `(DynBuf T)`, E/S de ficheros lineal (`File`), sockets TCP/UDP lineales (`Socket`) y FFI mínima a C (`extern`, `c_include`);
* **C99 estricto** (`cc -std=c99 -Wall -Werror -pedantic`): los programas embebidos sin `DynBuf`/`File`/`Socket` no emiten `malloc`, `free`, `stdlib.h`, `stdio.h`, GC, RC ni runtime alguno, y todo término de multiplicidad `0` desaparece por completo. `_POSIX_C_SOURCE 200112L` solo se emite si el programa usa `Socket`, `io_fsync`, `io_truncate` o `time_now_mono_ms`.

## Biblioteca estándar (`std/`)

Implementación **v1 + v2 + v3 + v4** modular y verificada en puro `qtt-lang` (sin `extern` a librerías de terceros; ver diseño completo y hoja de ruta en [`std/README.md`](std/README.md)):

| Módulo | Líneas | Qué aporta |
|---|---:|---|
| [`std/result.qtt`](std/result.qtt) | 352 | *Zero-heap / zero-stdio*: `ErrCode`, `Ord`, `SInt`, `Opt*` y `Res*` por valor |
| [`std/str.qtt`](std/str.qtt) | 1.129 | `StrSpan`, `OptBuf`, `ResBuf`, predicados ASCII, comparación, búsqueda, slices, parseo entero con detección de overflow, formateo y FNV-1a |
| [`std/map.qtt`](std/map.qtt) | 923 | `IntMap` (`U32 -> U32`) y `StrMap` (`String -> U32`) lineales por open addressing con compactación de tombstones y `pool` |
| [`std/json.qtt`](std/json.qtt) | 1.458 | Parser RFC 8259 (profundidad máx. 128, escapes y pares subrogados UTF-16→UTF-8), arena lineal `JsonDoc`, constructor/accesores y serializador compacto/pretty |
| [`std/io.qtt`](std/io.qtt) | 197 | Wrappers ergonómicos de `stdout`/`stderr`/`stdin` (`stdin_read_line` CRLF/LF) y argumentos CLI |
| [`std/fs.qtt`](std/fs.qtt) | 311 | `ResFile` lineal, lectura/escritura/append/copia/existencia/borrado y utilidades de ruta (`dirname`/`basename`/`ext`/`join`) |
| [`std/crypto.qtt`](std/crypto.qtt) | 1.670 | SHA-256 (FIPS 180-4), HMAC-SHA-256 (RFC 2104), CSPRNG (`crypto_random_bytes`), hex, `crypto_ct_eq`, HKDF-SHA-256 (RFC 5869), PBKDF2-HMAC-SHA256 (RFC 6070), ChaCha20 + Poly1305 (13×10-bit en puro `U32`) + AEAD (RFC 8439) |
| [`std/sha512.qtt`](std/sha512.qtt) | 738 | *Zero-stdio / zero-POSIX*: `U64` emulado en `U32`, FIPS 180-4 SHA-512 / SHA-384 y HMAC-SHA-512 / HMAC-SHA-384 (RFC 4231) |
| [`std/aes.qtt`](std/aes.qtt) | 782 | *Zero-stdio / zero-POSIX*: FIPS 197 AES-128 / AES-256 en bloque y NIST SP 800-38D GHASH + AES-128/256-GCM en tiempo constante |
| [`std/curve25519.qtt`](std/curve25519.qtt) | 1.217 | *Zero-stdio / zero-POSIX*: $\mathbb{F}_{2^{255}-19}$ en 32 limbs, RFC 7748 X25519 y RFC 8032 Ed25519 (`EdPoint linear`, verificación canónica $S < \ell, y < p$) |
| [`std/net.qtt`](std/net.qtt) | 248 | `ResSocket` lineal, IPv4/loopback, TCP (`tcp_*`), UDP (`udp_bind_*`, `udp_local_port`, `udp_send_to`, `udp_recv_from`, `udp_close`) y `net_set_timeout_ms` |
| [`std/http.qtt`](std/http.qtt) | 1.221 | `HttpHeaders`, `HttpRequest`, `HttpResponse`, `ResHttpReq`/`ResHttpResp` lineales, parser/serializador HTTP/1.1 (`Content-Length` y `Transfer-Encoding: chunked`) y helpers cliente/servidor (`http_get_str`, `http_post_json_str`) |
| [`std/dns.qtt`](std/dns.qtt) | 666 | Codec RFC 1035 con punteros de compresión (límite de saltos contra bucles), `DnsMessage` lineal y resolver UDP `A` (`dns_query_udp_a`) |
| [`std/tls.qtt`](std/tls.qtt) | 2.117 | RFC 8446 TLS 1.3: key schedule HKDF, record layer AEAD (`0x1301` AES-128-GCM y `0x1303` ChaCha20-Poly1305), codec DER X.509 v3 Ed25519 y handshake cliente/servidor lineal |
| [`std/time.qtt`](std/time.qtt) | 287 | Reloj Unix/monotónico (`time_unix_sec`, `time_mono_ms`, `time_elapsed_ms`), años bisiestos, calendario gregoriano y formateo/parseo ISO-8601 UTC (`U32` 1970–2106) |
| [`std/pager.qtt`](std/pager.qtt) | 832 | Almacén lineal de páginas fijas de 4096 B, CRC32 IEEE 802.3, WAL (`-wal`), transacciones `begin`/`commit`/`rollback`, recuperación ante colas truncadas y `checkpoint` |
| [`std/db.qtt`](std/db.qtt) | 3.705 | Motor KV persistente y motor SQL (`CREATE/DROP TABLE`, `PRIMARY KEY`, `INSERT`, `SELECT`, `WHERE`, `ORDER BY`, `LIMIT`/`OFFSET`, `COUNT(*)`, `UPDATE`, `DELETE`, `BEGIN`/`COMMIT`/`ROLLBACK`/`CHECKPOINT`) sobre `Pager` |

Próxima fase en [`std/README.md`](std/README.md): **v5** (validación completa de cadenas X.509/PKI, cliente/servidor HTTPS sobre `std/tls` + `std/http`, compresión DEFLATE/zlib y/o regex en puro `qtt`).

## Uso y Bootstrap

Solo se requiere un compilador C99 (`cc`, `gcc`, `clang`, `zig cc`):

```sh
# Bootstrap completo desde la semilla C99:
#   bootstrap/qttc.c -> build/stage0 -> stage1 -> stage2
#   Verifica stage1.c == stage2.c == bootstrap/qttc.c y ejecuta tests/run_tests.sh
./bootstrap.sh

# Uso directo con el compilador generado (build/stage2)
./build/stage2 check examples/proofs.qtt
./build/stage2 build examples/set_pixel.qtt -o set_pixel.c
cc -std=c99 -Wall -Werror -pedantic set_pixel.c -o set_pixel && ./set_pixel; echo $?   # 7

# Ejecutar manualmente solo la suite de tests sobre un binario qttc
./tests/run_tests.sh ./build/stage2
```

### Cómo actualizar la semilla (`bootstrap/qttc.c`) al modificar `selfhost/*.qtt`

Al editar el compilador en `selfhost/*.qtt`, `stage1.c` reflejará los cambios respecto a la semilla anterior. Para estabilizar el nuevo punto fijo y actualizar `bootstrap/qttc.c` (ver también [`bootstrap/README.md`](bootstrap/README.md)):

```sh
mkdir -p build/regen
cc -std=c99 -Wall -Werror -pedantic -O2 bootstrap/qttc.c -o build/regen/stage0
./build/regen/stage0 build selfhost/qttc.qtt -o build/regen/new1.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new1.c -o build/regen/new1
./build/regen/new1 build selfhost/qttc.qtt -o build/regen/new2.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new2.c -o build/regen/new2
./build/regen/new2 build selfhost/qttc.qtt -o build/regen/new3.c
cmp build/regen/new2.c build/regen/new3.c   # debe ser idéntico bit a bit
cp build/regen/new2.c bootstrap/qttc.c
rm -rf build/regen
./bootstrap.sh
```

## Ejemplos y Tests

| Fichero / Suite | Qué muestra | Resultado |
|---|---|---|
| `examples/proofs.qtt` | `plus_zero`, `plus_succ`, `add_comm`, `add_assoc` por inducción; `append : Vec n a → Vec m a → Vec (add n m) a`; `head` total sobre `Vec (S n) a`; `append_nil` con `subst` a lo largo de `plus_zero`; igualdades por cómputo (`refl`). No genera C. | `ok` (0 símbolos en C) |
| `examples/vec_append.qtt` | Arrays en runtime con longitud en el tipo (`Array (add n m) U32`), índices `Fin` con `fin_weaken`/`fin_shift`, sin heap. | exit `27` |
| `examples/uart_driver.qtt` | Driver UART como `struct linear`: `setf` consume el handle y se compila *in-place*, `inout` → `Uart* restrict`, `consume` cierra el recurso. | exit `8` |
| `examples/set_pixel.qtt` | Ejemplo 1 del PDF: `n` y `h_ok : Lt idx n` (multiplicidad `0`) desaparecen; C idéntico al PDF. | exit `7` |
| `tests/fail/*.qtt` | 25 programas negativos (linealidad, aliasing de variables y campos, fugas de `DynBuf`/`File`, use-after-free, `match` no exhaustivo, índices sin prueba, no terminación, etc.). | 25/25 rechazados en `stage2` |
| `tests/run_tests.sh` | Suite completa en shell (**40/40 grupos de test**): 19 grupos base + 21 grupos de `std/` (`std_result` zero-runtime, `std_str`, `std_map`, `std_json`, `std_io`, `std_fs`, `std_crypto`, `std_all` combinado en diamante de los **17 módulos**, **28/28** negativos de linealidad incluyendo `Socket`/`Http*`/`Pager`/`Db`/`DbResult`/`DnsMessage`/`Tls*`, `std_crypto_v2`, `std_net_tcp`, `std_http`, `std_time`, `std_pager_wal`, `std_db_sql`, `std_sha512`, `std_aes_gcm`, `std_curve25519`, `std_net_udp_dns`, `std_tls_vectors` y `std_tls_handshake`). Verificado con `-std=c99 -Wall -Werror -pedantic -O2`, **ASan+UBSan** (`40/40`) y `leaks --atExit` (`0 leaks`). | 40/40 OK |

## El lenguaje

Formas de nivel superior:

```lisp
(import "modulo.qtt")                                   ; inclusión de módulos (normalizada y deduplicada)
(def name (params (q x T) ...) (ret T) expr)            ; lógico/total, σ=0: se borra siempre
(theorem name (params ...) (ret T) expr)                ; sinónimo de def
(struct Name [linear] (field T) ...)                    ; struct valor (o linear si contiene recursos lineales)
(enum Name [linear] (Variant T1 T2 ...) ...)            ; sum type (unión etiquetada en C99)
(c_include "<header.h>")                                ; include C condicional
(extern name (params (q x T) ...) (ret T))              ; FFI mínima a funciones C99
(fn name (params (q x T) ...) (ret T) (body stmt...))   ; runtime, σ=1 (soporta recursión mutua)
```

Los parámetros llevan `q ∈ {0, 1, w, inout, read}`. Los modos `inout` y `read` solo se admiten en `fn` y `extern`.

**Tipos y expresiones lógicas** (`def`/`theorem` y argumentos `0`): `Type Nat Z (S n) U32 U8 Bool Unit Str File Socket (DynBuf T)`, `(Pi (q x A) B)`, `(-> A B)`, `(Eq A x y)`, `refl`, `(Vec n A)`, `nil`, `(cons h t)`, `(Fin n)`, `(Array n A)`, `(lam (x ...) e)`, `(match x (Z e) ((S k) e))`, `(match xs (nil e) ((cons k h t) e))`, `(cong f p)`, `(sym p)`, `(trans p q)`, `(subst (lam (z) P) p e)`, `(the T e)` y aplicación `(f a b)`. El preludio define `add`, `ltb` y `Lt a b := Eq Nat (ltb a b) 1`.

**Sentencias y expresiones de `fn`** (ANF):
* Ligaduras y mutación MVS: `(let (q x [T]) e)`, `(unpack x (v1 v2 ...))` (desestructura y consume un struct lineal), `(local buf (Array N T) init)`, `(var x T init)`, `(assign x v)`, `(set! place f v)`, `(consume x)`, `(arr_set xs i v [prueba])`.
* Lugares y préstamos: variables `x` o caminos de campo `(field place f)` en `(read p)`, `(inout p)`, `(get p f)`, `(set! p f v)` y operaciones `dbuf_*`/`io_*`/`net_*`. Dos campos distintos del mismo struct (`(field st a)` y `(field st b)`) son disjuntos bajo la Ley de Exclusividad.
* Control de flujo: `(if c (then ...) (else ...))`, `(if_lt (h i n) (then ...) (else ...))`, `(match x ((V a b) ...) (_ ...))` (exhaustivo sobre `enum`, lineal si el enum es lineal), `(for (i n) ...)` (`i : Fin n`), `(while cond ...)`, `(break)`, `(continue)`, `(return [x])` (permitido en cualquier punto verificando consumo lineal).
* Operadores: `add32 sub32 mul32 div32 mod32 and32 or32 xor32 shl32 shr32 lt32 le32 gt32 ge32 eq32 ne32`, `eq8 ne8 lt8 le8 gt8 ge8`, `notb andb orb`, `nat_add`, `fin_weaken`, `fin_shift`, `fin_to_u32`, `fin_to_nat`, `nat_to_u32`, `u32_to_nat`, `u8_to_u32`, `u32_to_u8`.
* Strings (`Str`): literales `"..."` con escapes y `'c'` (byte literal); `str_len`, `str_get`, `str_eq` (sin heap ni runtime).
* Buffers dinámicos lineales (`(DynBuf T)`): `dbuf_new`, `dbuf_free` (consumo lineal obligatorio), `dbuf_len`, `dbuf_get`, `dbuf_set`, `dbuf_push`, `dbuf_pop`, `dbuf_clear`, `dbuf_trunc`. Solo emiten `#include <stdlib.h>` si el programa usa `DynBuf`, `File` o `Socket`.
* E/S lineal, acceso aleatorio, entropía y relojes: `io_open_read`, `io_open_write`, `io_open_append`, `io_open_rw`, `io_is_valid`, `io_read_byte`, `io_read_stdin_byte`, `io_read_buf`, `io_write_buf`, `io_seek`, `io_file_size`, `io_fsync`, `io_truncate`, `io_remove`, `io_close` (consumo lineal obligatorio), `io_print_stdout`, `io_print_stderr`, `io_flush_stdout`, `io_flush_stderr`, `io_argc`, `io_argv`, `io_random_bytes`, `time_now_unix_sec`, `time_now_mono_ms`. Cada helper C99 y cabecera (`<stdio.h>`, `<time.h>`, `<unistd.h>`, `_POSIX_C_SOURCE`) se emite solo si se usan sus primitivas.
* Red TCP/UDP lineal mínima (`Socket`): `net_tcp_listen`, `net_tcp_connect`, `net_tcp_accept`, `net_udp_bind`, `net_udp_send_to`, `net_udp_recv_from`, `net_set_recv_timeout`, `net_is_valid`, `net_local_port`, `net_send_buf`, `net_recv_buf`, `net_close` (consumo lineal obligatorio). Solo emiten `#define _POSIX_C_SOURCE 200112L` y cabeceras POSIX de sockets (`<sys/time.h>` incluido) si se usa `Socket`.

## Compilador Self-Hosted (`selfhost/`)

El compilador autohospedado sigue un diseño *data-oriented* sin GC ni RC: todas las arenas viven en un único `struct Comp linear` con `DynBuf` planos (AST Sexp, Terms, Vals, Closures, Elims, entornos persistentes por índices `U32`, tablas de defs/structs/enums/fns y buffers de emisión C99). Al terminar, `comp_free` desestructura `Comp` con `unpack` y libera deterministamente cada arena — verificado estáticamente por linealidad QTT.

| Módulo | Líneas | Responsabilidad |
|---|---:|---|
| `selfhost/types.qtt` | 470 | Estructuras de datos, arenas y `Comp` lineal (`comp_new`, `comp_free`) |
| `selfhost/util.qtt` | 592 | Pool de strings (`Span`), buffers, formateo, escape C99, errores, normalización y lectura de rutas |
| `selfhost/sexp.qtt` | 646 | Lexer/parser de S-expressions (strings/chars) y expansión de `(import ...)` con deduplicación |
| `selfhost/core.qtt` | 1.142 | Kernel QTT: NbE (`eval`, `app`, `nat_case`, `vec_case`), `quote`, `conv`, `show` |
| `selfhost/elab.qtt` | 1.855 | Verificador de tipos dependientes, match con refinamiento de índices, `cong`/`sym`/`trans`/`subst`, terminación estructural |
| `selfhost/rt_base.qtt` | 1.312 | Tipos de runtime, lugares `(field ...)`, exclusividad MVS, llamadas y registro de firmas (pasada 1) |
| `selfhost/rt.qtt` | 4.215 | Verificador de expresiones/sentencias QTT+MVS, `match` exhaustivo, mutación in-place y generación C99 (pasada 2) |
| `selfhost/qttc.qtt` | 825 | Preludio embebido, declaraciones de nivel superior, ensamblador C99 y CLI (`check`/`build`/`-o`) |
| **Total** | **11.057** | Compilador completo autohospedado |

## Portabilidad verificada

El C99 emitido usa exclusivamente tipos de ancho fijo (`uint8_t`, `uint32_t`, `bool`), literales sin signo (`u`), aritmética sin UB y conversiones explícitas independientes de la signedness de `char` y del tamaño de puntero/long (`ILP32`/`LP64`). Compila limpio con `-std=c99 -Wall -Werror -pedantic` (y también con `-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition`).

* **Ejecutado en v4 (punto fijo `bootstrap/qttc.c` + suite completa)**:
  * macOS `arm64` (Apple Clang, nativo, `40/40`, incluido `-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -Werror`, **ASan+UBSan** `40/40` y `leaks --atExit` con `0 leaks`).
* **Ejecutado en fases anteriores**:
  * macOS `x86_64` (Apple Clang vía Rosetta 2, suite base `19/19`), Linux `aarch64` (GNU GCC 12.2.0 / glibc en contenedor Docker, `./bootstrap.sh` `19/19`), Linux `i386` (32-bit `ILP32`, `zig cc -target x86-linux-musl` + QEMU), Linux `x86_64` (64-bit `LP64`, `zig cc -target x86_64-linux-musl` + QEMU), y compilación cruzada (`riscv64-linux-musl`, `arm-linux-musleabihf`, `s390x-linux-musl`, `powerpc-linux-musleabihf`).

## Limitaciones honestas

* **No es consistente como lógica.** Usa `Type : Type` (sin jerarquía de universos) y proof irrelevance ad hoc en `cong`/`sym`/`trans`.
* **Inductivos lógicos fijos.** En `def`/`theorem` solo existen `Nat`, `Vec`, `Eq`, `Bool`, `Unit` (los `enum` son tipos suma de runtime). No hay argumentos implícitos ni unificación.
* **Runtime de primer orden y PKI pendiente.** No hay clausuras en `fn`; `Nat` se representa como `uint32_t` sin modelar overflow; `std/tls.qtt` autentica mediante pinning Ed25519 / certificado DER v3 de clave única (quedan pendientes para v5 en `std/README.md` la validación completa de cadenas X.509/PKI y HTTPS completo).
