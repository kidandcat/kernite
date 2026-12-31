# AGENTS.md: writing Kernite as an AI agent

Kernite is a verified language with no runtime: QTT multiplicities + mutable value semantics, compiled by `kernc` to strict C99 with no GC and no reference counting. This page is what an agent needs to write code that passes `kernc check` on the first or second try. For the full language description see [README.md](README.md); the standard library is in [std/README.md](std/README.md).

## Workflow

```sh
./bootstrap.sh                                   # once: builds build/stage2 (the compiler) from the C99 seed
K=./build/kernc                                  # symlink to build/stage2, the compiler
$K check --json [--bce-report] my.kn             # type/linearity check (+ optional BCE/trap report); JSON diagnostics on stderr, exit 1 on error
$K build my.kn -o my.c && cc -std=c99 my.c -o my
$K sig std/str.kn                                # every declaration of a module (and its imports), bodies omitted
$K sig std/map.kn strmap_                        # only names starting with a prefix
$K doc selfhost/kernc.kn diag_                   # like sig, plus the ; comment block above each declaration
$K explain E0601                                 # what an error code means and the usual fix
$K test my_test.kn -o t.c && cc -std=c99 t.c -o t && ./t   # runs every (fn test_x (params) (ret Bool)); exit 1 if one fails
$K fmt -w my.kn                                  # canonical layout in place (--check: list unformatted files, exit 1)
$K lsp                                           # Language Server (stdin/stdout): diagnostics, hover, definition, formatting, completion, references
./tests/run_tests.sh ./build/stage2              # full test suite
```

The unified CLI `./build/kern` wraps native compilation (`kern build [--emit-lib] [--entry <sym>] [--target <os>-<arch>] [--fast-math]`), `kern emit-c`, `kern run`, `kern test`, and Go-style modules (`kern.mod` supports declarative `c_source`, `c_framework`, and `c_lib` for `darwin`, `linux`, `windows`, `android`, `ios`, and `all`; see [docs/cli-and-modules.md](docs/cli-and-modules.md)).

* `check` reports every broken fn body in one run (up to 20). Fix them all, then re-run.
* With `--json`, each diagnostic carries `code`, `file`, `range` (1-based `line`/`col`), `message`, `expected`/`found` (arity and type mismatches) and `hint`. The format is documented in README.md, section "Diagnostics".
* With an MCP client, register `tools/kernc_mcp.py` (`python3 tools/kernc_mcp.py`) to get the same commands as tools: `kernc_check`, `kernc_sig`, `kernc_doc`, `kernc_explain`, `kernc_fmt`, `kernc_build`, `kernc_test`.
* In an editor, `kernc lsp` gives the same diagnostics (codes and hints) as you type, hover with the signature and doc comment of a declaration, go to definition (also into imports), formatting, completion (locals, declarations, variants, struct fields, built-ins, and import paths), and references (local, struct-field, and project-wide).
* Put unit tests in a file without `main` that imports the module under test: `(fn test_x (params) (ret Bool) ...)`. `kernc test` emits a runner that prints `test_x ... ok`/`FAIL` and a summary (see `tests/unit/`).
* Run `kernc fmt -w` on files you write. Layout is canonical (two spaces per open list, one space between tokens); line breaks stay where you put them.
* Look up signatures with `kernc sig` instead of guessing parameter modes; it reads only the source, so it works even when the file does not type-check.

## The rules that cause most errors

1. **Nested calls are fine; the compiler flattens them (automatic ANF).** In `let`, `return`, `var`, `assign`, `set!`, call statements and the heads of `if`, `while` and `match`, every nested call is bound to a fresh temporary before the statement, left to right:
   ```lisp
   (let (w y) (mul32 (add32 x 1) 2))
   (while (lt32 (mul32 i i) n) (assign i (add32 i 1)))   ; re-evaluated every iteration
   (return (Box (dbuf_new U8 4) (add32 n k)))
   ```
   Not flattened (bind with `let` first, E0701): arguments to `read`/`inout`/erased (`0`) parameters, and compound arguments that are not calls. A linear value returned by a nested call must be consumed by the enclosing call; `(dbuf_len (dbuf_new U8 3))` leaks it (E0601). `(let (~ x) e)` binds with multiplicity `1` if the value is linear and `w` otherwise.
   A call whose result is not `Unit` must be bound or used: `(let (w ok) (io_write_buf f b))`. A `Unit` call is a statement on its own: `(dbuf_push b 1)`.
2. **`if` takes `(then ...)` and an optional `(else ...)`** (E0002): `(if (lt32 i n) (then ...))`. Empty branches are fine.
   **Error propagation with `try`:** `(try x (parse_u32 s))` binds `x` to the payload of the first (success) variant of a two-variant enum (`(Res U32)`, `(Opt U32)`, `(Res Db)`, ...). On the second (failure) variant it runs the optional cleanup statements and returns the second variant of the fn's own return type, carrying the error: `(try v (pd a) (dbuf_free buf))`. Free the linear values that are alive at the `try` in its cleanup (E0601 otherwise). Use `_` for a success variant without payload (`ResUnit`).
3. **Every path of a non-`Unit` fn ends in `(return x)`** (E0702). Nothing may follow `return`, `break` or `continue` in the same block. `Unit` fns may fall off the end or use `(return)`.
4. **Binders carry a multiplicity**: `(let (w x) e)`, `(let (1 b) (dbuf_new U8 16))`, `(let (0 p) proof)`, optional type `(let (w x U32) e)`. Mutable locals: `(var i U32 0)` then `(assign i v)`.
5. **Linear values (multiplicity `1`) are used exactly once (E0601).** `DynBuf`, `File`, `Socket` and every `struct`/`enum` declared `linear` must be consumed on every path: passed to a `(1 x T)` parameter, returned, freed (`dbuf_free`, `io_close`, `net_close`), or destructured with `(unpack s (f1 f2 ...))`. On early `return`, free the linear values that are still alive first.
6. **Borrowing user fns vs primitives.** User fn parameters have modes `0`, `1`, `w`, `read`, `inout`, and the call site must say how it passes:
   ```lisp
   (fn stack_push (params (inout s Stack) (w v U32)) (ret Unit) ...)
   (stack_push (inout st) 10)       ; inout param: (inout place)
   (let (w n) (stack_sum (read st)))  ; read param:  (read place)
   (stack_free st)                  ; 1 param: bare variable (moves it)
   ```
   Built-in primitives (`dbuf_*`, `io_*`, `net_*`, `str_*`, `get`) take places and accept both styles: bare `(dbuf_push b 1)` or wrapped `(dbuf_push (inout b) 1)`, `(dbuf_len (read (field s items)))`. So one rule always works: **pass places as `(read p)` / `(inout p)`, and linear values you give away as bare names.**
7. **Two `inout` borrows of the same place in one call are rejected** (E0602, Law of Exclusivity). Distinct fields of one struct, `(field s a)` and `(field s b)`, are disjoint and fine.
8. **`add` vs `add32` vs `nat_add`.** `add` (and `ltb`, `Lt`) are prelude `def`s on `Nat`, usable only in types and proofs. At runtime, use `add32` for `U32` and `nat_add` for a runtime `Nat`; a runtime `Nat` is 32 bits and `nat_add`/`fin_shift` call `KN_TRAP()` on overflow instead of wrapping.
9. **No implicit conversions** (E0401): `U8`, `U16`, `U32`, `U64`, `I32`, `I64`, `F64`, `Bool`, `Nat` and `Fin n` are distinct. Convert numbers with `(cast T x)` (integer-to-integer wraps modulo 2^width; `F64`-to-integer saturates cleanly with NaN→0 and no UB; `Nat`/`Fin` sources allowed) and test first with `(fits T x) -> Bool` when exact representability must be preserved. Float literals (`0.0`, `3.14`, `-2.5e-3`, `1_000.5`) infer `F64` directly. `nat_to_u32`, `u32_to_nat`, `fin_to_u32`, `fin_to_nat` remain. Character literals `'a'` take the expected type like any literal (`U8` where a `U8` is expected, `U32` when untyped). An untyped literal is a `U32`; give negative or 64-bit literals a type: `(let (w x I64) -5)`, `(var m U64 0xFFFF_FFFF_FFFF)`.
10. **Names are global** across all imported files (E0202). `std/` prefixes every name with its module (`str_`, `strmap_`, `json_`, `tls_`, ...); do the same.
11. **Erased (`0`) things never reach runtime** (E0603): `def`/`theorem` results and `0` parameters exist only for types and proofs.

## Declarations

```lisp
(import "../std/str.kn")                         ; relative to this file, then to the current directory
(struct Point (x U32) (y U32))                    ; value struct: copied freely
(struct Stack linear (items (DynBuf U32)) (n U32)); linear: owns resources
(enum Shape (Dot Point) (Rect Point Point))       ; tagged union; add `linear` if a payload is linear
(enum (Opt T) (Some T) (None))                    ; generic: (Opt U32), (Opt Point)... one C type per instance
(struct (Pair A B) (a A) (b B))                   ; generic struct; std/result.kn has (Opt T) and (Res T)
(const MAX_CONNS U32 1024)                        ; module constant (U8..I64, F64, Bool, Str, Nat)
(fn name (params (w a U32) (read b (DynBuf U8)) (inout c Stack)) (ret U32) [(requires C...)] [(no_trap [allow_alloc]) | (allow_traps ["reason"])] (body ...))
(extern c_name (params (w a U32)) (ret U32) [(trusted_no_trap)]) ; trusted_no_trap marks audited C FFI/HAL calls as non-trapping
(fn (id T) (params (~ x T)) (ret T) (body (return x))) ; generic fn: inferred `(id x)`, explicit `((id U64) 5)`, Fn value `(@ id U32)`
(def name (params (w n Nat)) (ret Nat) expr)      ; compile-time only (erased), total, structurally recursive
(theorem name (params ...) (ret (Eq Nat a b)) proof)
(inductive Or (params (0 A Prop) (0 B Prop)) (ret Prop) (inl (a A)) (inr (b B)))  ; logic only, erased
```

Statements inside `(body ...)`:

| Form | Meaning |
|---|---|
| `(let (q x [T]) e)` | bind (q = `0`, `1`, `w`, or `~` = `1` if linear else `w`) |
| `(var x T init)` / `(assign x v)` | mutable local |
| `(get p f)` / `(set! p f v)` | read / write a struct field of place `p` |
| `(setf s f v)` | functional update: new struct with field `f` replaced (consumes `s` if linear) |
| `(unpack s (a b ...))` / `(unpack s (:f1 a :f2 b))` | destructure a struct positionally or by field name (consumes `s`; named unpack may omit non-linear fields) |
| `(defer stmt...)` | QTT-verified LIFO cleanup run on every scope exit (`return`, `break`, `continue`, `try`, block end) |
| `(dbuf_borrow_read b i x ...)` / `(dbuf_borrow_mut b i x ...)` | scoped bounds-checked borrow of `b[i]` freezing `b` for the block; inline place form is `(at b i)` in `(read (at b i))`, `(inout (at b i))`, `(get (at b i) f)`, `(set! (at b i) f v)` |
| `(try x e [cleanup...])` | `e` is a two-variant enum: bind the success payload to `x`, or run active `defer`s + cleanup and return the failure in the fn's return type |
| `(match x ((V a b) ...) (_ ...))` | exhaustive over the enum's variants; `_` is the wildcard clause |
| `(if c (then ...) [(else ...)])` | `c` is a `Bool` variable or call; `else` is optional |
| `(while c ...)`, `(for (i 0..n) ...)`, `(for (i a b) ...)`, `(for (i n) ...)`, `(break)`, `(continue)` | loops; `0..n` / `a..b` / `a .. b` / `a b` / integer `n` iterate `[start, end)` with `end` evaluated once; `(for (i n) ...)` with `Nat`/literal gives `i : Fin n` |
| `(local a (Array N T) init)`, `(arr_get a i [h])`, `(arr_set a i v [h])` | stack arrays: the index is a `Fin N`, a `Nat` with `h : Lt i N`, or a `U32` with `h : Lt32 i N` |
| `(if_lt (h i n) (then ...) (else ...))` | runtime comparison (`Nat`, `U32`, `U64`) binding `h : Lt i n` / `Lt32 i n` / `Lt64 i n` in `then` |
| `(if_ne (h a b) (then ...) (else ...))` | runtime inequality (`U32`, `U64`) binding `h : Ne32 a b` / `Ne64 a b` (e.g. `NonZero32`) in `then` |
| `(return x)` / `(return)` | |

Constructors are called like fns positionally `(Point 1 2)` or by field name `(Point :y 2 :x 1)` (order-independent, all fields required, works with generics `(Pair :b "hi" :a 1)`); nullary variants are bare atoms: `None`.

**Generics** (`std/result.kn`: `(enum (Opt T) (Some T) (None))`, `(enum (Res T) (Ok T) (Err ErrCode))`): write the instance as a type, `(ret (Res U32))`, `(params (1 f (Res File)))`, `(dbuf_new (Opt U8) 4)`. Constructors are the shared variant names; the instance comes from the expected type (let/var annotation, fn argument, return value, `dbuf_push`, `match` scrutinee) or from an argument whose field type is the parameter: `(return (Err ErrIo))` and `(Some x)` just work, but `(let (w x) None)` needs `(let (w x (Opt U32)) None)` (E0402). Untyped literals are `U32`: `(let (w c (Opt U8)) (Some 'a'))`. `(Res File)` is linear because `File` is. Generic `fn`s `(fn (f A B) (params (~ x A) (w g (Fn (A) B))) (ret B) ...)` infer type parameters from arguments and expected return type (`(f x g)`), accept explicit type arguments `((f U32 U64) 5 g)`, and yield first-class `Fn` values via `(@ f U32 U64)`.

**Fn values and closures** (`tests/unit/fn_test.kn`): `(Fn (U32 (read P) (inout Q)) R)` is a pointer to a top-level fn with those parameter modes. A fn name is a value: `(let (w f) inc)`, `(map_in_place (inout b) dbl)`, `(Some inc)`. Call a local, parameter or `var` of `Fn` type like a fn: `(f x)`, `(code (inout (field cl env)) 5)`. Same arity, modes, exclusivity and linearity checks as a direct call. A `Fn` has no environment and is copyable. For a closure, declare the environment explicitly:
```lisp
(struct (Clo E) (env E) (code (Fn ((inout E) U32) U32)))   ; (read E): pure, E by value: one-shot
(let (1 cl) (Clo (dbuf_new U32 4) log_push))               ; linear because the env is a DynBuf
(let (w code) (get cl code))
(let (w n) (code (inout (field cl env)) 7))
(unpack cl (env code2)) (dbuf_free env)
```
There is no capturing `lam` at runtime. Fns with `0` or `Array` parameters, and `main`, are not values (E0603).

**Logic** (`examples/logic.kn`, only in `def`/`theorem`, all erased): universes `Prop : Type`, `Type` = `(Type 0) : (Type 1) : ...` (no `Type : Type`; a `Pi` over `Type` is in `(Type 1)`, a `Pi` into a `Prop` is a `Prop`). Any two proofs of the same `Prop` are equal (`refl` proves it). `(inductive Name (params (0 P T) ...) (ret Prop|Type|(Type n)) (ctor (field T) ...) ...)`: parameters are `0` and uniform, recursive fields only as `(Name P ...)` (strict positivity), field types must fit in the declared universe, and a `match` on an `Or`/`Exists`-like proof can only prove a `Prop` (E0504). Constructors take the parameters implicitly: `(conj x y)`, `(lcons 1 lnil)`; `(match f)` on `False`. **Implicit parameters** `(imp A Type)` come first in a `def`/`theorem` and are omitted at call sites (`(id 5)`, `(len xs)`); if one cannot be inferred (E0402) pass everything with `(@ id Nat 5)`. `imp`, `Prop`, `@` and `inductive` are reserved.

## Primitives

Every integer type has the same operations, named *op* + *suffix*. Suffixes: `8` = `U8`, `16` = `U16`, `32` = `U32`, `64` = `U64`, `i32` = `I32`, `i64` = `I64` (so `add64`, `lti32`, `ovf_mul16`). Arithmetic wraps (two's complement for `I32`/`I64`) and never has undefined behaviour: **division and modulo trap via `KN_TRAP()` on a zero divisor** (signed `div MIN -1 = MIN`, `mod MIN -1 = 0`), shifts by the width or more (or by a negative amount) give `0` (`shr` of a negative signed value gives `-1`). Signed `div`/`mod` truncate toward zero, signed `shr` is arithmetic. For unguarded C99 division/modulo, pass a `(NonZero32 d)`/`(NonZero64 d)` proof to `div32_proved`/`mod32_proved`/`div64_proved`/`mod64_proved` (or 3-arg `div32..mod64`); for non-trapping `(Opt T)`, use `div32_checked`..`modi64_checked` and `(dbuf_pop_opt (inout b))` in `std/result.kn`. Under `kern.mod` `traps = allow | warn | deny` (local `allow_alloc` check, `test_*` exempt in `kern test`), guard untrusted/external inputs with `if lt32` + `Opt`/`Res`, and use `(allow_traps "reason")` (clause or lexical block) for internal arena/SoA `U32` handles instead of hiding bugs with fake `else (return 0)`; explicit `(no_trap)` / `(no_trap allow_alloc)` remain 100% transitive and reject any callee using `(allow_traps)`.

| Group | Primitives |
|---|---|
| Arithmetic | `addW subW mulW divW modW andW orW xorW shlW shrW` : `T T -> T` (shift count has the same type) |
| Compare | `ltW leW gtW geW eqW neW` : `T T -> Bool` |
| Overflow test | `ovf_addW ovf_subW ovf_mulW` : `T T -> Bool`, true when the exact result does not fit in `T` |
| Conversions | `(cast T x)`: any integer, `Nat` or `Fin` to integer type `T`, wrapping; `(fits T x) -> Bool`: is `x` exactly representable in `T`. Also `nat_to_u32 u32_to_nat fin_to_u32 fin_to_nat fin_weaken fin_shift nat_add`, and `u8_to_u32 u32_to_u8`. |
| Literals | `42`, `-7`, `0xFF`, `1_000_000`, up to 64 bits; the expected type decides (`(let (w x U64) 0xFFFF_FFFF_FFFF_FFFF)`), an untyped literal is `U32`; out-of-range literals are compile errors (E0401). |
| `F32` / `F64` (IEEE 754) | `F32` mirrors `F64` with `f32` suffixes (`addf32`, `sqrtf32`, `eqf32`, `f32_to_bits`/`f32_from_bits`, `(cast T x)`); `F64` arithmetic: `addf64 subf64 mulf64 divf64 modf64 minf64 maxf64 powf64 atan2f64` (`F64 F64 -> F64`), `negf64 absf64 sqrtf64 floorf64 ceilf64 roundf64 truncf64 sinf64 cosf64 tanf64 asinf64 acosf64 expf64 logf64` (`F64 -> F64`). Compare/classify: `eqf64 nef64 ltf64 lef64 gtf64 gef64` (`F64 F64 -> Bool`), `f64_is_nan f64_is_inf f64_is_finite` (`F64 -> Bool`). Bitcasts: `f64_to_bits : F64 -> U64`, `f64_from_bits : U64 -> F64`. Format/parse: `(f64_to_buf x out)`, `(f64_to_buf_fixed x prec out)` (`-> Unit`), `(f64_parse_ok src off len) -> Bool`, `(f64_parse src off len) -> F64`. Conversions: `(cast T x)` and `(fits T x)` with `U8`..`I64`/`Nat`/`Fin` (saturating, zero UB). |
| Constant-time `(Secret T)`, `with_hardware_dit`, `asm_ct` | `T` in `U8`/`U16`/`U32`/`U64` (and `(DynBuf (Secret U8))`, `(Array N (Secret U8))`, `var`). Boundary: `(secret_wrap x) -> (Secret T)`, `(secret_declassify s) -> T`, `(cast (Secret U) s) -> (Secret U)`. Arithmetic/bitwise: `ct_add ct_sub ct_mul ct_and ct_or ct_xor` (`(Secret T) (Secret T) -> (Secret T)`), `(ct_not a) -> (Secret T)`, `ct_shl ct_shr` (`(Secret T) U32 -> (Secret T)`, public shift count only). Barrier/compare/select: `(ct_barrier s)` (`(Secret T) -> (Secret T)` or public `U8..U64 -> T`), `ct_eq ct_ne ct_lt` (`(Secret T) (Secret T) -> (Secret U64)` mask `0`/`~0`), `(ct_is_zero a) -> (Secret U64)`, `(ct_select mask a b) -> (Secret T)`, `(ct_cmov mask dst src)` (statement on mutable `(Secret T)` place), `(secure_zero place)` (DSE-immune volatile zeroing on `DynBuf`, `Array`, or scalar/struct place). Hardware timing & verified asm: `(with_hardware_dit stmt...)` (enables ARMv8.4-A `PSTATE.DIT` via `mrs`/`msr dit, #1` and restores it on every exit including `return`/`break`/`continue`/`try`/`thread_trap`, `lfence` on `x86_64`, C99 `volatile` fallback; `(hardware_dit_supported) -> Bool`, `(hardware_dit_active) -> Bool`), `(asm_ct (inout (sym place)...) (out (sym place)...) (in (sym expr)...) (temp t...) (flags cc) (arm64 "...") (fallback stmt...))` over `(Secret U64)`/`U64` (verifies ARM64 `FEAT_DIT` GPR whitelist and QTT/`E0901`-checks `fallback`). Branching, secret indexing, `div`/`mod`, secret shifts, implicit leaks, and non-DIT `asm_ct` instructions (`cbz`/`cbnz`/`b.*`/`udiv`/`sdiv`/`ldr [...]`) fail with `E0901`. |
| Bool | `notb` : `Bool -> Bool`; `andb orb` : `Bool Bool -> Bool` |
| `Str` (static literals) | `(str_len s) -> U32`, `(str_get s i) -> U8` (0 past the end), `(str_eq s t) -> Bool` |
| Layout & `Slice`/`SliceMut` | Struct layout supports `(align N)` (power of 2), `(size_of T)`, `(offset_of T field)`, and `(static_assert_size T N)`. Non-escaping zero-copy views `(Slice T)`/`(SliceMut T)` (`slice_split_mut`, `slice_as_bytes`, `dbuf_reserve`/`resize`/`extend_slice`, `fs_read_file_into`) obey MVS freeze/invalidation rules. Unaligned LE 8-byte access & bit-scans: `slice_load_u64_le`/`slice_store_u64_le`, `dbuf_load_u64_le`/`dbuf_store_u64_le` (single bounds check, portable `memcpy`), `ctz32`, `ctz64`, `popcount32`. Persistent `ScopedPool` lives in `std/thread.kn`. |
| Read-only `Mmap` (linear) | `(mmap_open_read path) -> Mmap`, `(mmap_is_valid m) -> Bool`, `(mmap_len m) -> U32`, `(mmap_as_slice m) -> (Slice U8)` (borrow-tracked to `m`), `(mmap_close m)`. Prefer `std/fs.kn` (`fs_mmap_open_str`/`buf`, `fs_mmap_close`). |
| SIMD `U8x16` (128-bit) | Portable value type `U8x16` (ARM64 NEON, x86_64 SSE2, ISO C99 scalar fallback via `-DKN_SIMD_SCALAR=1`): `u8x16_zero`, `u8x16_splat`, `u8x16_extract` (bounds-trapped), `u8x16_load_slice`/`u8x16_store_slice`, `u8x16_load_dbuf`/`u8x16_store_dbuf` (single 16-byte bounds check), `u8x16_{add,sub,and,or,xor,not,min,max,select,eq,lt,gt,le,ge}`, `u8x16_movemask`, `u8x16_any_nonzero`, `u8x16_all_zero`, `u8x16_sum`. |
| `(DynBuf T)` (linear) | `(dbuf_new T cap)`, `(dbuf_free b)`, `(dbuf_len b) -> U32`, `(dbuf_get b i) -> T`, `(dbuf_set b i v)`, `(dbuf_push b v)`, `(dbuf_pop b) -> T`, `(dbuf_clear b)`, `(dbuf_trunc b n)`, `(dbuf_take b i) -> T` (swap-remove). Out-of-range `get`/`set`/`trunc`/`take` and `pop` on empty call `KN_TRAP()` (default `abort()`). If `T` is linear (`(DynBuf Socket)`, `(DynBuf Conn)`), `push`/`pop`/`take` move the element, `get`/`set`/`clear`/`trunc` are compile errors and `dbuf_free` automatically releases any remaining elements via drop glue (and `consume` is forbidden on any type owning a `DynBuf`, `File`, `Socket`, thread handle, or channel endpoint). |
| Files (`File`, linear) | `(io_open_read path)`, `io_open_write`, `io_open_append`, `io_open_rw` (`path` is a `(DynBuf U8)`) -> `File`; `(io_is_valid f) -> Bool`; `(io_read_byte f) -> U32` (256 = EOF); `(io_read_buf f out n) -> U32`; `(io_write_buf f data) -> Bool`; `(io_seek f off) -> Bool`; `(io_file_size f) -> U32`; `(io_flush f)`, `(io_fsync f)`, `(io_lock_ex f)`, `(io_truncate f n)` -> `Bool`; `(io_remove path) -> Bool`; `(io_rename old_path new_path) -> Bool`; `(io_close f)` |
| Process | `(io_print_stdout b)`, `(io_print_stderr b)` (b: `(DynBuf U8)`), `io_flush_stdout`, `io_flush_stderr`, `(io_argc) -> U32`, `(io_argv i out) -> Bool` (appends argument `i` to `out`), `(io_read_stdin_byte) -> U32` (256 = EOF), `(io_random_bytes out n) -> Bool`, `(time_now_unix_sec) -> U32`, `(time_now_mono_ms) -> U64`, `(time_now_mono_us) -> U64`, `(os_getenv name out) -> Bool` (appends the value), `(os_getpid) -> U32`, `(os_pid_alive pid) -> Bool`, `(os_getcwd out) -> Bool`, `(os_mkdir path) -> Bool`, `(os_stat_kind path) -> U32` (0 missing, 1 file, 2 dir, 3 other), `(os_list_dir path out) -> Bool` (`kind\tname\n` using `lstat`: `f`/`d`/`l`/`o`), `(os_exec argv_nul cwd out_stdout out_stderr) -> U32`, `(os_exec_inherit argv_nul cwd) -> U32` (direct `fork`+`execvp`, no shell), `(os_signal_watch mask) -> Bool` (1 SIGINT, 2 SIGTERM, 4 SIGHUP, 8 ignore SIGPIPE), `(os_signal_pending) -> U32`, `(os_signal_take) -> U32` (read and clear), `(os_signal_raise which) -> Bool`. Prefer `std/env.kn` (`env_get_u32`, `sig_watch_shutdown`, `sig_shutdown_requested`). |
| Sockets (`Socket`, linear) | `(net_tcp_listen ipv4_be port), `(net_tcp_listen_reuseport ipv4_be port)``, `(net_tcp_connect host port)`, `(net_tcp_accept listener)`, `(net_udp_bind ipv4_be port)` -> `Socket`; `(net_is_valid s) -> Bool`; `(net_local_port s) -> U32`; `(net_send_buf s data) -> Bool`; `(net_recv_buf s out max) -> U32` (0xFFFFFFFF on error); `(net_udp_send_to s ip port data) -> Bool`; `(net_udp_recv_from s out max meta) -> U32`; `(net_set_recv_timeout s ms) -> Bool`; `(net_set_send_timeout s ms) -> Bool`; `(net_set_nonblocking s on) -> Bool`; `(net_fd s) -> U32`; `(net_poll fds events timeout_ms) -> U32` (`fds`/`events`: parallel `(DynBuf U32)`, masks 1 in / 2 out / 4 err; returns the ready count, 0 on timeout or signal, 0xFFFFFFFF on error); `(net_send_some s data off) -> U32` (0xFFFFFFFE = would block); `net_recv_buf`/`net_udp_recv_from` return 0xFFFFFFFE when a non-blocking socket has nothing yet; `(net_close s)`. IPv6/dual-stack & peer addr: `(net_tcp_listen_ipv6 hi lo port dual_stack)`, `(net_tcp_listen_reuseport_ipv6 hi lo port dual_stack)`, `(net_tcp_connect_ipv6 hi lo port)`, `(net_udp_bind_ipv6 hi lo port dual_stack)`, `(net_udp_send_to_ipv6 s hi lo port data)`, `(net_udp_recv_from_ipv6 s out max meta_u64)`, `(net_peer_addr s out_u64)`. Linear kernel event mux `EventMux` (`kqueue` on macOS/BSD, `epoll` on Linux, `poll` fallback): `(net_mux_new) -> EventMux`, `(net_mux_is_valid m) -> Bool`, `(net_mux_backend) -> U32`, `(net_mux_add m s tok want)`, `(net_mux_mod m s tok want)`, `(net_mux_del m s)`, `(net_mux_wait m out_tokens out_events max_events timeout_ms) -> U32`, `(net_mux_close m)`. Prefer `std/net.kn` (`EventLoop`, `Ipv6Addr`, `PeerAddr`, `PollSet`, `ConnTracker`, `tcp_set_io_timeouts_ms`, `tcp_recv_nb`, `tcp_send_nb`, `tcp_accept_nb`, `tcp_accept_capped_nb`), `std/http.kn` (`HttpConn`, `http_serve_conn`, `HttpClient`), and `std/ws.kn` for WebSockets. |

Open calls always return a `File`/`Socket` that must be closed, even when `io_is_valid`/`net_is_valid` says it failed. The `std/` wrappers (`std/fs.kn`, `std/net.kn`) return `(Res File)`/`(Res Socket)` instead and are easier to use.

## Which `std/` module

Run `kernc sig std/<module>.kn <prefix>` for exact signatures; [std/README.md](std/README.md) has a quick reference per module.

| Need | Module and entry points |
|---|---|
| Strings, parsing, formatting | `std/str.kn` (`buf_*`, `str_*`, `span_*`) |
| Exact `F64` parsing | `std/float.kn` (`f64_table_*`, `f64_eisel_lemire*`, `str/buf/span/slice_parse_f64*`, zero `strtod`) |
| Maps, JSON | `std/map.kn` (`intmap_*`, `strmap_*`), `std/json.kn` (`json_*`, `json_as_f64`/`json_new_f64`, `json_obj_first`/`next`) |
| 3D math & binary pack | `std/math3d.kn` (`f64_to_f32_bits`, `f64_to_f16_bits`, `pack_*_le`/`unpack_*_le`, `Vec2`, `Vec3`, `Quat`) |
| Cross-platform UI & SW rasterizer | `std/ui.kn` (`ui_*`, `DrawCmd`, `UiEvent`, Flexbox `Row`/`Column`/`Stack`, widgets), `std/ui_sw.kn` (`UiFramebuffer`, `ui_sw_render`, `RGB565`, `PPM`/`PNG`); contract in [`docs/ui.md`](docs/ui.md) |
| Files, console, arguments | `std/fs.kn` (`fs_*`), `std/io.kn` (`stdout_*`, `cli_*`) |
| Hashes, MAC, AEAD, signatures | `std/crypto.kn` (SHA-256, HMAC, HKDF, ChaCha20-Poly1305), `std/sha512.kn`, `std/aes.kn` (GCM), `std/curve25519.kn` (X25519, Ed25519) |
| Compression | `std/compress.kn`: `compress_buf`/`decompress_buf`/`decompress_auto` (`CompressGzip`/`CompressZlib`/`CompressDeflate`/`CompressZstd`), `zstd_compress`/`zstd_decompress` (RFC 8878), `xxh64_buf`; `std/deflate.kn`: `zlib_*`, `gzip_*`, `deflate_raw`/`inflate_raw` (decoders take a `max_out` limit) |
| Regular expressions | `std/regex.kn`: `regex_compile_str -> (Res Regex)`, `regex_is_match`, `regex_find`, `regex_captures`, `regex_replace_all`, `regex_free` (linear time, no backtracking) |
| Certificates | `std/x509.kn`: `certpool_new`, `certpool_add_pem`, `x509_verify_chain_str chain roots host now -> X509Status`; RSA/ECDSA verification in `std/rsa.kn`, `std/ecdsa.kn` |
| TCP, UDP, DNS, HTTP, WebSockets | `std/net.kn` (`tcp_*`, `udp_*`, `net_ipv6_*`, `event_loop_*`, `poll_*`, `conn_tracker_*`), `std/dns.kn`, `std/http.kn` (`http_request_*`, `http_conn_*`, `http_serve_conn`, `http_client_*`, `http_get/post/put/delete_url`, `http_encode_chunked`, `http_req_accepts_gzip/zstd`, `http_resp_compress_auto/gzip/zstd`, `http_resp_decode_body`, `HttpMetrics`), `std/ws.kn` (`ws_*` + TLS 1.3 `wss_*`, `ws_parse_url`) |
| Environment & signals | `std/env.kn` (`env_*`, `sig_*`) |
| TLS 1.3, HTTPS | `std/tls.kn` (`tls_client_connect_verified`, `tls_server_respond_chain`), `std/https.kn`: `certpool_add_system_roots`, `https_get/post/put/delete_str`, `https_request_with_config`, `http_client_fetch` (`http://`+`https://`), `https_serve_once_timed` |
| Time, storage, SQL | `std/time.kn`, `std/pager.kn` (`pager_free_page`, `pager_stats`), `std/db.kn` (`db_exec`, >4 KB overflow rows/KV, `db_vacuum` / SQL `VACUUM`, `db_stats`) |
| Multithreading & channels | `std/thread.kn` (`cpu_count`, `sleep_ms`, `par_reduce_*`, `ThreadPool`, `ComputePool`), `std/chan.kn` (`chan_u32_*`, `chan_u64_*`, `chan_bytes_*`); compiler primitives `(thread_spawn f args...) -> (Handle R)`, `(thread_scope [((read x)...)] ...)`, `(scope_spawn f (read x)...) -> (ScopedHandle R)`, `(thread_join h) -> R`, `(thread_join_try h) -> (JoinRes R)` / `JoinUnit` (per-thread trap isolation with automatic LIFO linear resource unwinding), `(thread_trap code) -> Unit`, `(chan_new T cap) -> (ChanPair T)`, `(chan_send tx v)`, `(chan_try_send tx v)`, `(chan_recv rx)`, `(chan_try_recv rx)`, `(chan_sender_clone tx)`, `(chan_receiver_clone rx)`, `(chan_sender_close tx)`, `(chan_receiver_close rx)` (link with `-lpthread`) |

## Error codes

Run `kernc explain all` for the current list. In short: E0001 syntax, E0002 malformed form, E0101 import, E0201 unknown name, E0202 duplicate, E0301 argument count, E0401 type mismatch, E0402 cannot infer (annotate with `(the T e)`), E0501 proof, E0502 termination, E0503 match coverage, E0504 logic rule (universe level, positivity, Prop elimination), E0601 linearity, E0602 borrow conflict, E0603 erased at runtime, E0701 ANF, E0702 control flow, E0801 other declaration rules, E0505 trap remains inside no_trap, E0506 unproven requires contract, E0507 division/modulo by literal zero, E0901 secret timing violation (branch/index/div/mod/shift/implicit leak on `(Secret T)` or forbidden non-DIT instruction/leak in `asm_ct`), W0001 misleading indentation (warning by default; turn into error with `-Werror` or disable with `--no-warn-indent`), W0002 potential runtime trap under `kern.mod` `traps = warn` (warning by default; turn into error with `-Werror`).

## A complete example

[`examples/agent_tour.kn`](examples/agent_tour.kn) shows value and linear structs, an enum with `match`, `inout`/`read`/`1` parameters, a `while` loop and `unpack`. The test suite builds and runs it (exit code 42). For bigger, idiomatic code read `std/str.kn`, `std/map.kn` and `std/json.kn`.
