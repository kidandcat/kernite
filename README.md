# qttc: lenguaje verificado sin runtime (QTT + MVS → C99)

Prototipo experimental del diseño "Lenguaje Verificado sin Runtime (MVS + QTT) para
LLMs y Embebidos". Es un compilador pequeño, pero funcional, escrito en Rust
(unas 2.500 líneas y sin dependencias). Hace lo siguiente:

* lee una sintaxis plana de S-expressions en A-Normal Form, como la que propone el PDF;
* comprueba **tipos dependientes** (Nat, `Vec n a`, igualdad proposicional, Π) mediante
  normalización por evaluación, con pattern matching dependiente y comprobación de
  terminación estructural;
* comprueba **multiplicidades QTT** `{0, 1, w}` y los modos MVS `read` / `inout`, incluida
  la Ley de Exclusividad;
* genera **C99 estricto**, que compila con `cc -std=c99 -Wall -Werror -pedantic`. El C
  generado no usa malloc, GC, RC ni runtime, y en él no queda nada con multiplicidad 0.

## Uso

```sh
cargo build --release
./target/release/qttc check examples/proofs.qtt          # solo verifica
./target/release/qttc build examples/set_pixel.qtt -o set_pixel.c
cc -std=c99 -Wall -Werror -pedantic set_pixel.c -o set_pixel && ./set_pixel; echo $?   # 7
cargo test        # ejemplos (compila con cc y ejecuta) + 18 tests negativos + unitarios
```

## Ejemplos

| Fichero | Qué muestra | Exit code |
|---|---|---|
| `examples/proofs.qtt` | `plus_zero`, `plus_succ`, `add_comm`, `add_assoc` por inducción; `append : Vec n a → Vec m a → Vec (add n m) a`; `head` total sobre `Vec (S n) a`; `append_nil` con `subst` a lo largo de `plus_zero`; igualdades por cómputo (`refl`). No genera C. | (solo `-c`) |
| `examples/vec_append.qtt` | Arrays en runtime con la longitud en el tipo: `vappend` exige `out : Array (add n m) U32`, y los índices `Fin` se construyen con `fin_weaken`/`fin_shift`. | 27 |
| `examples/uart_driver.qtt` | Driver UART como `struct linear`: `setf` consume el handle y se compila *in-place* (`u.baud = baud;`), `inout` se convierte en `Uart* restrict` y `consume` marca el fin de vida. | 8 |
| `examples/set_pixel.qtt` | Ejemplo 1 del PDF: `n` y la prueba `h_ok : Lt idx n` son 0 y desaparecen. El C es idéntico al del PDF. `if_lt` convierte una comparación en runtime en una prueba. | 7 |
| `tests/fail/*.qtt` | 18 programas que **deben** fallar. La primera línea dice el error esperado. | — |

Ejemplos de diagnósticos (con línea:columna):

```
use_after_send.qtt:12:18: Linear variable 'pkt' consumed at statement 2, cannot be accessed at statement 3
aliasing_inout_read.qtt:7:24: Variable 'data' borrowed as 'read' while already borrowed as 'inout'
erased_at_runtime.qtt:3:17: erased variable 'n' (multiplicity 0) cannot be used at runtime (statement 1)
linear_never_used.qtt:3:1: Linear parameter 'u' is never consumed in fn 'leak'
out_of_bounds.qtt:7:33: refl cannot prove 0 = 1   (Lt 20 16 se reduce a ltb 20 16 = 1, que es falso)
append_wrong_length.qtt:8:20: type mismatch in 'j': expected (Fin (add m n)), found (Fin (add n m))
vec_append_wrong.qtt:6:19: expected (Vec (S (add k m)) a), found (Vec (add k m) a)
non_terminating.qtt:3:3: termination check failed: ...
```

## El lenguaje

Hay cuatro formas de nivel superior:

```lisp
(def name (params (q x T) ...) (ret T) expr)      ; lógico/total, σ=0: se borra siempre
(theorem name (params ...) (ret T) expr)          ; sinónimo de def
(struct Name [linear] (field T) ...)              ; POD (U8/U32/Nat/Bool), sin punteros interiores
(fn name (params (q x T) ...) (ret T) (body stmt...))   ; runtime, σ=1: genera C
```

Los parámetros llevan `q ∈ {0, 1, w, inout, read}`. Los modos `inout` y `read` solo se
admiten en `fn`.

**Expresiones lógicas** (tipos, defs y argumentos 0): `Type Nat Z (S n) U32 U8 Bool Unit`,
`(Pi (q x A) B)`, `(-> A B)`, `(Eq A x y)`, `refl`, `(Vec n A)`, `nil`, `(cons h t)`,
`(Fin n)`, `(Array n A)`, `(lam (x ...) e)`, `(match x (Z e) ((S k) e))`,
`(match xs (nil e) ((cons k h t) e))`, `(cong f p)`, `(sym p)`, `(trans p q)`,
`(subst (lam (z) P) p e)`, `(the T e)`, y aplicación `(f a b)`.
El preludio (`src/prelude.qtt`) define `add`, `ltb` y `Lt a b := Eq Nat (ltb a b) 1`.

**Sentencias de `fn`** (ANF: los argumentos son variables o literales):
`(let (q x [T]) e)` con q ∈ {0,1,w} (`let 0` sirve para pruebas locales), `(return x)`,
`(f args...)` / `(call f args...)` con `(inout x)` / `(read x)` explícitos,
`(set! x field v)`, `(consume x)`, `(local buf (Array N T) init)`, `(var x T init)`,
`(assign x v)`, `(arr_set xs i v [prueba])`, `(if c (then ...) (else ...))`,
`(if_lt (h i n) (then ...) (else ...))` y `(for (i n) ...)` (donde `i : Fin n`).
Expresiones: `(get x f)`, `(setf x f v)`, `(Struct a b ...)`, `(arr_get xs i [prueba])`,
`add32 sub32 mul32 and32 or32 xor32 shl32 shr32 lt32 le32 eq32`, `nat_add`,
`fin_weaken`, `fin_shift`, `fin_to_u32`, `fin_to_nat`, `nat_to_u32`, `u8_to_u32`,
`u32_to_u8`. `fn main (params) (ret U32)` se convierte en `int main(void)`.

## Decisiones tomadas

* **Rust y sin dependencias.** El kernel usa NbE con índices y niveles de de Bruijn, en
  la línea de la "Ruta B" del PDF (núcleo QTT puro, sin SMT).
* **σ ∈ {0,1}, como en Atkey.** Los `def`/`theorem` se comprueban a σ=0: son lógica pura,
  se pueden usar en tipos y pruebas, y no generan código. Las `fn` se comprueban a σ=1:
  ahí se cuenta el uso de cada variable. Llamar a una `def` en runtime es un error.
  Pasar a una `fn` un argumento en posición 0 sí está permitido, y desaparece de la
  firma y de la llamada.
* **Reglas de uso a σ=1.** Una variable `0` no puede aparecer en ninguna posición de
  runtime. Una variable `1` se consume exactamente una vez (pasándola a un parámetro `1`,
  devolviéndola, con `setf` o con `consume`) y no puede ir a una posición `w`, pero
  `read`/`get`/`inout` la toman prestada sin consumirla. Una variable `w` es libre. En un
  `if`, las dos ramas deben consumir el mismo conjunto de variables lineales. Dentro de
  un `for` no se puede consumir nada ligado fuera del bucle.
* **`struct linear`.** Hay recursos (periféricos) que no deben poder copiarse nunca:
  ligarlos con `w` es un error.
* **MVS.** Hay tres modos de paso: `read` (`const T* restrict`, o por valor si es
  escalar), `inout` (`T* restrict`) y `1` (por valor, se mueve). La exclusividad se
  comprueba de forma local en cada llamada, sin análisis de lifetimes. Los arrays solo
  existen como "lugares": se declaran en la pila con `local` y se pasan prestados, nunca
  por valor. Por eso no hacen falta heap ni punteros colgantes.
* **Mutación in-place de valores lineales.** `(let (1 u2) (setf u f v))` consume `u`, y
  como nadie más puede verlo, el backend reutiliza su almacenamiento: genera
  `u.f = v;` y no una copia.
* **Dos "vectores".** `Vec n a` es el inductivo lógico, para especificar y demostrar
  (append n+m, head total…). `Array n a` es la versión de runtime: memoria contigua del
  llamador, indexada con `Fin n` o con `Nat` más una prueba `Lt i n` borrada. La longitud
  vive en el tipo en ambos casos.
* **Normalización con plegado de definiciones.** `add n m` se queda como `add n m`
  cuando el `match` interno está bloqueado, en lugar de expandirse. Así los mensajes de
  error son legibles.

## Limitaciones honestas

* **No es consistente como lógica.** Usa `Type : Type` (no hay jerarquía de universos).
  Además, `cong`/`sym`/`trans` se reducen a `refl` cuando sus pruebas ya son `refl`
  (proof irrelevance ad hoc). Basta para los ejemplos, pero no es un kernel de confianza.
* **Los tipos inductivos están fijados en el código.** Solo existen Nat, Vec, Eq, Bool y
  Unit: no hay `data` definido por el usuario, ni argumentos implícitos (todo se pasa
  explícito, al estilo ANF del PDF), ni unificación ni metavariables.
* **Match dependiente limitado.** Solo refina cuando el escrutinio es una variable y el
  índice del `Vec` es una variable o Z/S. No hay matching en código de runtime (para eso
  están `if`, `if_lt` y `for`), y las ramas imposibles solo se omiten en casos evidentes.
* **Terminación.** Se exige recursión estructural en las `def`. Las `fn` de runtime
  pueden recursar sin comprobación, así que la parcialidad queda solo en runtime.
* **Nat se representa como `uint32_t` en C.** El desbordamiento no se modela, y la
  aritmética `U32` es modular, como en C. Los literales Nat grandes son lentos para el
  type checker (son unarios).
* **El runtime es de primer orden.** No hay lambdas ni clausuras en `fn`. Los arrays
  solo admiten escalares y los structs solo campos POD. Las `let w` de llamadas a `fn`
  son opacas en los tipos (solo `nat_add` y los átomos son transparentes), y no hay
  slices disjuntos ni paralelismo (secciones 5/6.3 del PDF: canales, núcleos).
* **Restricciones del linaje.** No hay `return` anticipado: el `return` va al final de
  la `fn`. Una variable `1` de tipo escalar (p. ej. `U32`) no se puede usar en
  aritmética, porque es una posición `w`. Es la regla estricta de QTT.
* Solo lo he probado con el `cc` de macOS (clang), en C99 y con `-pedantic`.
