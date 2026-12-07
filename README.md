# qttc: lenguaje verificado sin runtime (QTT + MVS → C99) — Self-Hosted

Prototipo experimental y **autohospedado (self-hosted)** del diseño *"Lenguaje Verificado sin Runtime (MVS + QTT) para LLMs y Embebidos"*. Sin compilador externo ni dependencias:

* **Semilla C99 (`bootstrap/qttc.c`)**: salida C99 en punto fijo del compilador autohospedado (`stage0` se compila directamente con cualquier compilador ISO C99 como `cc`, `gcc`, `clang` o `zig cc`);
* **Compilador autohospedado (`selfhost/`, 8 módulos, 10.112 líneas)** escrito íntegramente en `qtt-lang`, con parser S-expr, kernel NbE, verificador QTT + MVS y backend C99;
* **Biblioteca estándar integrada (`std/`, 7 módulos, 5.184 líneas)** escrita en puro `qtt-lang` sin `extern` a librerías externas ([`std/README.md`](std/README.md));
* **Punto fijo bit-a-bit idéntico**: `stage0` (compilado desde `bootstrap/qttc.c`), `stage1` y `stage2` generan exactamente el mismo C99 (`stage1.c == stage2.c == bootstrap/qttc.c`, 535.771 bytes, SHA-256 `4f43e1ce73adcf56cccf0770359816c5505cf7e8e661d948163dacb0c3aa986e`) compilado con `-std=c99 -Wall -Werror -pedantic -O2`.

Características principales:

* sintaxis plana de S-expressions en A-Normal Form, con literales de cadena (`"..."`) y carácter (`'a'`), más `(import "...")` con normalización de rutas, resolución relativa/raíz del proyecto y deduplicación en diamante;
* **tipos dependientes** (`Nat`, `Vec n a`, igualdad proposicional `Eq`, `Π`) mediante normalización por evaluación (NbE), pattern matching dependiente con refinamiento de índices y comprobación de terminación estructural;
* **multiplicidades QTT** `{0, 1, w}` y modos **MVS** `read` / `inout` con Ley de Exclusividad (incluidos préstamos disjuntos por campos `(field x f)`), tipos algebraicos `enum` con `match` exhaustivo, buffers dinámicos lineales `(DynBuf T)` y E/S de ficheros lineal (`File`) + FFI mínima a C (`extern`, `c_include`);
* **C99 estricto** (`cc -std=c99 -Wall -Werror -pedantic`): los programas embebidos sin `DynBuf`/`File` no emiten `malloc`, `free`, `stdlib.h`, `stdio.h`, GC, RC ni runtime alguno, y todo término de multiplicidad `0` desaparece por completo.

## Biblioteca estándar (`std/`)

Implementación v1 modular y verificada en puro `qtt-lang` (sin `extern`, ver diseño completo y hoja de ruta en [`std/README.md`](std/README.md)):

| Módulo | Líneas | Qué aporta |
|---|---:|---|
| [`std/result.qtt`](std/result.qtt) | 352 | *Zero-heap / zero-stdio*: `ErrCode`, `Ord`, `SInt`, `Opt*` y `Res*` por valor |
| [`std/str.qtt`](std/str.qtt) | 1.129 | `StrSpan`, `OptBuf`, `ResBuf`, predicados ASCII, comparación, búsqueda, slices, parseo entero con detección de overflow, formateo y FNV-1a |
| [`std/map.qtt`](std/map.qtt) | 923 | `IntMap` (`U32 -> U32`) y `StrMap` (`String -> U32`) lineales por open addressing con compactación de tombstones y `pool` |
| [`std/json.qtt`](std/json.qtt) | 1.458 | Parser RFC 8259 (profundidad máx. 128, escapes y pares subrogados UTF-16→UTF-8), arena lineal `JsonDoc`, constructor/accesores y serializador compacto/pretty |
| [`std/io.qtt`](std/io.qtt) | 197 | Wrappers ergonómicos de `stdout`/`stderr`/`stdin` (`stdin_read_line` CRLF/LF) y argumentos CLI |
| [`std/fs.qtt`](std/fs.qtt) | 311 | `ResFile` lineal, lectura/escritura/append/copia/existencia/borrado y utilidades de ruta (`dirname`/`basename`/`ext`/`join`) |
| [`std/crypto.qtt`](std/crypto.qtt) | 814 | SHA-256 (FIPS 180-4) y HMAC-SHA-256 (RFC 2104) en puro `qtt-lang` con comparación en tiempo constante |

Fases planificadas en [`std/README.md`](std/README.md): v2 (`std/crypto` completo: SHA-512, HKDF, ChaCha20-Poly1305, AES-GCM, X25519/Ed25519), v3 (`std/net`: `Socket` lineal, DNS, HTTP/1.1, TLS 1.3) y v4 (`std/db`: Pager + WAL + B+Tree + motor SQL integrado sin dependencias externas).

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
| `tests/run_tests.sh` | Suite completa en shell (**28/28 grupos de test**): 19 grupos base de lenguaje/compilador/portabilidad + 9 grupos de `std/` (`std/result` zero-runtime, `std/str`, `std/map`, `std/json` con 8 inválidos, `std/io` con CLI+stdin CRLF/LF, `std/fs`, `std/crypto` FIPS 180-4 & RFC 4231, import en diamante combinado de los 7 módulos y 7 negativos de seguridad lineal). Verificado con `-std=c99 -Wall -Werror -pedantic -O2`, **ASan+UBSan** y `leaks --atExit` (0 fugas). | 28/28 OK |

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

**Tipos y expresiones lógicas** (`def`/`theorem` y argumentos `0`): `Type Nat Z (S n) U32 U8 Bool Unit Str File (DynBuf T)`, `(Pi (q x A) B)`, `(-> A B)`, `(Eq A x y)`, `refl`, `(Vec n A)`, `nil`, `(cons h t)`, `(Fin n)`, `(Array n A)`, `(lam (x ...) e)`, `(match x (Z e) ((S k) e))`, `(match xs (nil e) ((cons k h t) e))`, `(cong f p)`, `(sym p)`, `(trans p q)`, `(subst (lam (z) P) p e)`, `(the T e)` y aplicación `(f a b)`. El preludio define `add`, `ltb` y `Lt a b := Eq Nat (ltb a b) 1`.

**Sentencias y expresiones de `fn`** (ANF):
* Ligaduras y mutación MVS: `(let (q x [T]) e)`, `(unpack x (v1 v2 ...))` (desestructura y consume un struct lineal), `(local buf (Array N T) init)`, `(var x T init)`, `(assign x v)`, `(set! place f v)`, `(consume x)`, `(arr_set xs i v [prueba])`.
* Lugares y préstamos: variables `x` o caminos de campo `(field place f)` en `(read p)`, `(inout p)`, `(get p f)`, `(set! p f v)` y operaciones `dbuf_*`/`io_*`. Dos campos distintos del mismo struct (`(field st a)` y `(field st b)`) son disjuntos bajo la Ley de Exclusividad.
* Control de flujo: `(if c (then ...) (else ...))`, `(if_lt (h i n) (then ...) (else ...))`, `(match x ((V a b) ...) (_ ...))` (exhaustivo sobre `enum`, lineal si el enum es lineal), `(for (i n) ...)` (`i : Fin n`), `(while cond ...)`, `(break)`, `(continue)`, `(return [x])` (permitido en cualquier punto verificando consumo lineal).
* Operadores: `add32 sub32 mul32 div32 mod32 and32 or32 xor32 shl32 shr32 lt32 le32 gt32 ge32 eq32 ne32`, `eq8 ne8 lt8 le8 gt8 ge8`, `notb andb orb`, `nat_add`, `fin_weaken`, `fin_shift`, `fin_to_u32`, `fin_to_nat`, `nat_to_u32`, `u32_to_nat`, `u8_to_u32`, `u32_to_u8`.
* Strings (`Str`): literales `"..."` con escapes y `'c'` (byte literal); `str_len`, `str_get`, `str_eq` (sin heap ni runtime).
* Buffers dinámicos lineales (`(DynBuf T)`): `dbuf_new`, `dbuf_free` (consumo lineal obligatorio), `dbuf_len`, `dbuf_get`, `dbuf_set`, `dbuf_push`, `dbuf_pop`, `dbuf_clear`, `dbuf_trunc`. Solo emiten `#include <stdlib.h>` si el programa usa `DynBuf` o `File`.
* E/S lineal mínima (`File`): `io_open_read`, `io_open_write`, `io_open_append`, `io_is_valid`, `io_read_byte`, `io_read_stdin_byte`, `io_write_buf`, `io_remove`, `io_close` (consumo lineal obligatorio), `io_print_stdout`, `io_print_stderr`, `io_flush_stdout`, `io_flush_stderr`, `io_argc`, `io_argv`. Solo emiten `#include <stdio.h>` si se usan.

## Compilador Self-Hosted (`selfhost/`)

El compilador autohospedado sigue un diseño *data-oriented* sin GC ni RC: todas las arenas viven en un único `struct Comp linear` con `DynBuf` planos (AST Sexp, Terms, Vals, Closures, Elims, entornos persistentes por índices `U32`, tablas de defs/structs/enums/fns y buffers de emisión C99). Al terminar, `comp_free` desestructura `Comp` con `unpack` y libera deterministamente cada arena — verificado estáticamente por linealidad QTT.

| Módulo | Líneas | Responsabilidad |
|---|---:|---|
| `selfhost/types.qtt` | 441 | Estructuras de datos, arenas y `Comp` lineal (`comp_new`, `comp_free`) |
| `selfhost/util.qtt` | 592 | Pool de strings (`Span`), buffers, formateo, escape C99, errores, normalización y lectura de rutas |
| `selfhost/sexp.qtt` | 646 | Lexer/parser de S-expressions (strings/chars) y expansión de `(import ...)` con deduplicación |
| `selfhost/core.qtt` | 1.136 | Kernel QTT: NbE (`eval`, `app`, `nat_case`, `vec_case`), `quote`, `conv`, `show` |
| `selfhost/elab.qtt` | 1.849 | Verificador de tipos dependientes, match con refinamiento de índices, `cong`/`sym`/`trans`/`subst`, terminación estructural |
| `selfhost/rt_base.qtt` | 1.309 | Tipos de runtime, lugares `(field ...)`, exclusividad MVS, llamadas y registro de firmas (pasada 1) |
| `selfhost/rt.qtt` | 3.436 | Verificador de expresiones/sentencias QTT+MVS, `match` exhaustivo, mutación in-place y generación C99 (pasada 2) |
| `selfhost/qttc.qtt` | 703 | Preludio embebido, declaraciones de nivel superior, ensamblador C99 y CLI (`check`/`build`/`-o`) |
| **Total** | **10.112** | Compilador completo autohospedado |

## Portabilidad verificada

El C99 emitido usa exclusivamente tipos de ancho fijo (`uint8_t`, `uint32_t`, `bool`), literales sin signo (`u`), aritmética sin UB y conversiones explícitas independientes de la signedness de `char` y del tamaño de puntero/long (`ILP32`/`LP64`). Compila limpio con `-std=c99 -Wall -Werror -pedantic` (y también con `-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition`).

* **Ejecutado (punto fijo `bootstrap/qttc.c` + suite/ejemplos)**:
  * macOS `arm64` (Apple Clang 21, nativo, incluido `-funsigned-char`, `-fsigned-char`, ASan+UBSan y `leaks --atExit` con 0 fugas);
  * macOS `x86_64` (Apple Clang 21 vía Rosetta 2, suite base 19/19);
  * Linux `aarch64` (GNU GCC 12.2.0 / glibc en contenedor Docker, `./bootstrap.sh` 19/19);
  * Linux `i386` (32-bit `ILP32`, `zig cc -target x86-linux-musl` + QEMU);
  * Linux `x86_64` (64-bit `LP64`, `zig cc -target x86_64-linux-musl` + QEMU).
* **Compilación cruzada verificada** (`zig cc -std=c99 -Wall -Werror -pedantic -O2`, semilla y ejemplos): `riscv64-linux-musl`, `arm-linux-musleabihf` (32-bit LE), `s390x-linux-musl` (64-bit big-endian), `powerpc-linux-musleabihf` (32-bit big-endian).

## Limitaciones honestas

* **No es consistente como lógica.** Usa `Type : Type` (sin jerarquía de universos) y proof irrelevance ad hoc en `cong`/`sym`/`trans`.
* **Inductivos lógicos fijos.** En `def`/`theorem` solo existen `Nat`, `Vec`, `Eq`, `Bool`, `Unit` (los `enum` son tipos suma de runtime). No hay argumentos implícitos ni unificación.
* **Runtime de primer orden.** No hay clausuras en `fn`; `Nat` se representa como `uint32_t` sin modelar overflow; `std/net` (sockets/HTTP/TLS) y `std/db` (almacenamiento/SQL) quedan en la hoja de ruta de `std/README.md`.
* Probado en macOS (`arm64` nativo con `28/28` + ASan/UBSan + `leaks`; y en la fase anterior `x86_64` vía Rosetta 2, Linux `aarch64`/`i386`/`x86_64` vía Docker/QEMU y compilación cruzada 32/64-bit little/big-endian).
