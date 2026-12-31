#!/usr/bin/env bash
# Full kernc test suite (ported from the former Cargo integration tests + stage2 feature tests).
# Usage: tests/run_tests.sh [kernc-bin]
# Respects env: CC, CC_ARCH_FLAGS, CC_OPT_FLAGS, RUN_PREFIX, TEST_OUT_DIR

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

KERNC="${1:-$ROOT/build/stage2}"
if [ ! -x "$KERNC" ]; then
    echo "FAIL: kernc binary not found or not executable: $KERNC" >&2
    exit 1
fi

CC="${CC:-cc}"
CC_ARCH_FLAGS="${CC_ARCH_FLAGS:-}"
CC_OPT_FLAGS="${CC_OPT_FLAGS:--O2}"
RUN_PREFIX="${RUN_PREFIX:-}"
OUT_DIR="${TEST_OUT_DIR:-$ROOT/build/tests}"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

TOTAL=116

check_no_runtime() {
    local cfile="$1"
    # A <stdlib.h> guarded by #ifndef KN_TRAP (default trap for Nat overflow)
    # is not runtime: freestanding builds define KN_TRAP and never include it.
    for bad in "malloc" "calloc" "realloc" "free(" "refcount" "gc_" "#include <stdlib.h>" "#include <stdio.h>"; do
        if sed '/^#ifndef KN_TRAP$/,/^#endif$/d' "$cfile" | grep -Fq -- "$bad"; then
            echo "FAIL: $cfile mentions forbidden runtime symbol '$bad'" >&2
            exit 1
        fi
    done
}

compile_c() {
    local cfile="$1"
    local out="$2"
    local extra="${3:-}"
    local libs=""
    case " $extra " in
        *" -c "*) ;;
        *)
            if grep -Fq "#include <math.h>" "$cfile"; then
                libs="$libs -lm"
            fi
            if grep -Fq "#include <pthread.h>" "$cfile"; then
                libs="$libs -lpthread"
            fi
            ;;
    esac
    # shellcheck disable=SC2086
    $CC $CC_ARCH_FLAGS $CC_OPT_FLAGS -std=c99 -Wall -Werror -pedantic $extra "$cfile" -o "$out" $libs
}

run_bin() {
    local bin="$1"
    shift
    if [ -n "$RUN_PREFIX" ]; then
        # shellcheck disable=SC2086
        $RUN_PREFIX "$bin" "$@"
    else
        "$bin" "$@"
    fi
}

assert_ok() {
    local name="$1"
    local src="$2"
    local qfile="$OUT_DIR/${name}.kn"
    printf '%s\n' "$src" > "$qfile"
    if ! err="$("$KERNC" check "$qfile" 2>&1)"; then
        echo "FAIL: $name expected success, got:" >&2
        printf '%s\n' "$err" >&2
        exit 1
    fi
}

assert_fails() {
    local name="$1"
    local src="$2"
    local expect="$3"
    local qfile="$OUT_DIR/${name}.kn"
    printf '%s\n' "$src" > "$qfile"
    set +e
    err="$("$KERNC" check "$qfile" 2>&1)"
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
        echo "FAIL: $name expected failure containing '$expect', but succeeded" >&2
        exit 1
    fi
    if [[ "$err" != *"$expect"* ]]; then
        echo "FAIL: $name expected error containing '$expect', got:" >&2
        printf '%s\n' "$err" >&2
        exit 1
    fi
}

build_and_run() {
    local name="$1"
    local qfile="$2"
    local expect_rc="$3"
    local no_rt="$4"
    shift 4
    local cfile="$OUT_DIR/${name}.c"
    local bin="$OUT_DIR/${name}"
    "$KERNC" build "$qfile" -o "$cfile"
    if [ "$no_rt" -eq 1 ]; then
        check_no_runtime "$cfile"
    fi
    compile_c "$cfile" "$bin"
    set +e
    run_bin "$bin" "$@"
    local rc=$?
    set -e
    if [ "$rc" -ne "$expect_rc" ]; then
        echo "FAIL: $name returned $rc, expected $expect_rc" >&2
        exit 1
    fi
}

# 1. example_vec_append_runs
build_and_run vec_append "$ROOT/examples/vec_append.kn" 27 1
if ! grep -Fq "uint32_t* restrict out" "$OUT_DIR/vec_append.c"; then
    echo "FAIL: vec_append.c missing 'uint32_t* restrict out'" >&2
    exit 1
fi
echo "  [1/$TOTAL] ok: example_vec_append_runs -> exit 27 (zero runtime)"

# 2. example_uart_driver_runs_in_place
build_and_run uart_driver "$ROOT/examples/uart_driver.kn" 8 1
if ! grep -Fq "u.baud = baud; /* in-place update of linear 'u' */" "$OUT_DIR/uart_driver.c"; then
    echo "FAIL: uart_driver.c missing in-place update comment" >&2
    exit 1
fi
if ! grep -Fq "void uart_enable(Uart* restrict u)" "$OUT_DIR/uart_driver.c"; then
    echo "FAIL: uart_driver.c missing uart_enable signature" >&2
    exit 1
fi
echo "  [2/$TOTAL] ok: example_uart_driver_runs_in_place -> exit 8 (zero runtime)"

# 3. example_set_pixel_erases_proofs
build_and_run set_pixel "$ROOT/examples/set_pixel.kn" 7 1
if ! awk '
    /void set_pixel\(uint8_t\* restrict buf, uint32_t idx, uint8_t val\) \{/ {
        if (getline l2 > 0 && l2 == "    buf[idx] = val;" && getline l3 > 0 && l3 == "}") {
            found = 1
        }
    }
    END { exit(found ? 0 : 1) }
' "$OUT_DIR/set_pixel.c"; then
    echo "FAIL: set_pixel.c missing exact erased set_pixel function body" >&2
    exit 1
fi
if grep -Eq "h_ok|Lt|refl" "$OUT_DIR/set_pixel.c"; then
    echo "FAIL: erased proof symbols leaked into set_pixel.c" >&2
    exit 1
fi
if ! head -n 3 "$OUT_DIR/set_pixel.c" | grep -Fq "No heap, no GC, no reference counting, no external runtime library."; then
    echo "FAIL: set_pixel.c missing zero-heap banner" >&2
    exit 1
fi
if grep -Eq "<stdlib\.h>|malloc" "$OUT_DIR/set_pixel.c"; then
    echo "FAIL: set_pixel.c unexpectedly emitted <stdlib.h> or malloc" >&2
    exit 1
fi
echo "  [3/$TOTAL] ok: example_set_pixel_erases_proofs -> exit 7 (zero runtime)"

# 4. example_proofs_check_and_vanish
"$KERNC" check "$ROOT/examples/proofs.kn" >/dev/null
"$KERNC" build "$ROOT/examples/proofs.kn" -o "$OUT_DIR/proofs.c"
for erased in plus_zero add_comm append head vmap; do
    if grep -Fq -- "$erased" "$OUT_DIR/proofs.c"; then
        echo "FAIL: erased proof '$erased' leaked into proofs.c" >&2
        exit 1
    fi
done
compile_c "$OUT_DIR/proofs.c" "$OUT_DIR/proofs.o" "-c"
echo "  [4/$TOTAL] ok: example_proofs_check_and_vanish (all proofs erased, cc -c ok)"

# 5. negative_tests_fail_with_expected_error
neg_count=0
for f in "$ROOT"/tests/fail/*.kn; do
    first_line="$(head -n 1 "$f")"
    case "$first_line" in
        "; expect: "*)
            expect="${first_line#; expect: }"
            ;;
        *)
            echo "FAIL: $f missing '; expect: ' first line" >&2
            exit 1
            ;;
    esac
    set +e
    err="$("$KERNC" check "$f" 2>&1)"
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
        echo "FAIL: $f should have failed (expected '$expect')" >&2
        exit 1
    fi
    if [[ "$err" != *"$expect"* ]]; then
        echo "FAIL: $f error mismatch" >&2
        echo "  expected: $expect" >&2
        echo "  got:      $err" >&2
        exit 1
    fi
    neg_count=$((neg_count + 1))
done
if [ "$neg_count" -lt 25 ]; then
    echo "FAIL: only $neg_count negative tests found (expected >= 25)" >&2
    exit 1
fi
echo "  [5/$TOTAL] ok: negative_tests_fail_with_expected_error ($neg_count/$neg_count rejected)"

# 6. definitional_equality_by_computation
assert_ok defeq_1 "(theorem t (params) (ret (Eq Nat (add 10 20) 30)) refl)"
assert_ok defeq_2 "(theorem t (params (0 m Nat)) (ret (Eq Nat (add 0 m) m)) refl)"
assert_fails defeq_3 "(theorem t (params (0 m Nat)) (ret (Eq Nat (add m 0) m)) refl)" "refl cannot prove"
assert_ok defeq_4 "(theorem t (params) (ret (Lt 3 4)) refl)"
assert_fails defeq_5 "(theorem t (params) (ret (Lt 4 4)) refl)" "refl cannot prove"
echo "  [6/$TOTAL] ok: definitional_equality_by_computation"

# 7. vec_length_is_enforced
assert_ok vec_1 "(def v (params) (ret (Vec 2 Nat)) (cons 1 (cons 2 nil)))"
assert_fails vec_2 "(def v (params) (ret (Vec 3 Nat)) (cons 1 (cons 2 nil)))" "nil has length 0"
assert_ok vec_3 "(def hd (params (0 n Nat) (w xs (Vec (S n) Nat))) (ret Nat) (match xs ((cons k h t) h)))"
assert_fails vec_4 "(def hd (params (0 n Nat) (w xs (Vec n Nat))) (ret Nat) (match xs ((cons k h t) h)))" "missing clause nil"
echo "  [7/$TOTAL] ok: vec_length_is_enforced"

# 8. erased_params_cost_nothing
printf '%s\n' "(fn id (params (0 T Type) (0 n Nat) (w x U32) (0 p (Eq Nat n n))) (ret U32) (body (return x)))" > "$OUT_DIR/erased_params.kn"
"$KERNC" build "$OUT_DIR/erased_params.kn" -o "$OUT_DIR/erased_params.c"
if ! grep -Fq "uint32_t id(uint32_t x)" "$OUT_DIR/erased_params.c"; then
    echo "FAIL: erased_params_cost_nothing missing 'uint32_t id(uint32_t x)'" >&2
    exit 1
fi
compile_c "$OUT_DIR/erased_params.c" "$OUT_DIR/erased_params.o" "-c"
echo "  [8/$TOTAL] ok: erased_params_cost_nothing"

# 9. erased_let_proofs_and_theorem_calls_in_fn
cat << 'EOF' > "$OUT_DIR/erased_let.kn"
(theorem pz (params (0 n Nat)) (ret (Eq Nat (add n Z) n)) (match n (Z refl) ((S k) (cong S (pz k)))))
(fn f (params (w n Nat)) (ret Nat) (body (let (0 h) (pz n)) (return n)))
EOF
"$KERNC" build "$OUT_DIR/erased_let.kn" -o "$OUT_DIR/erased_let.c"
if grep -Fq "pz" "$OUT_DIR/erased_let.c"; then
    echo "FAIL: erased_let_proofs_and_theorem_calls_in_fn leaked 'pz' into C" >&2
    exit 1
fi
compile_c "$OUT_DIR/erased_let.c" "$OUT_DIR/erased_let.o" "-c"
echo "  [9/$TOTAL] ok: erased_let_proofs_and_theorem_calls_in_fn"

# 10. exclusivity_two_inouts
assert_fails excl_1 \
"(fn sw (params (inout a (Array 2 U8)) (inout b (Array 2 U8))) (ret Unit) (body))
(fn main (params) (ret U32) (body (local x (Array 2 U8) 0) (sw (inout x) (inout x)) (return 0)))" \
"Variable 'x' borrowed as 'inout' while already borrowed as 'inout'"
assert_ok excl_2 \
"(fn r2 (params (read a (Array 2 U8)) (read b (Array 2 U8))) (ret Unit) (body))
(fn main (params) (ret U32) (body (local x (Array 2 U8) 0) (r2 (read x) (read x)) (return 0)))"
echo "  [10/$TOTAL] ok: exclusivity_two_inouts"

# 11. anf_auto_flattening (nested calls are bound to temporaries; while
#     conditions are re-evaluated each iteration and must stay atomic)
assert_ok anf_1 \
"(fn f (params (w a U32)) (ret U32) (body (let (w b) (add32 a (add32 a a))) (return b)))"
assert_ok anf_2 \
"(fn f (params (w a U32)) (ret U32) (body (var i U32 0) (while (lt32 i a) (assign i (add32 i 1))) (return i)))"
assert_fails anf_3 \
"(fn f (params (w a U32)) (ret U32) (body (let (w b) (add32 a (1 2))) (return b)))" \
"A-Normal Form"
echo "  [11/$TOTAL] ok: anf_auto_flattening"

# 12. strings_and_chars_run
cat << 'EOF' > "$OUT_DIR/strings_chars.kn"
(fn main (params) (ret U32)
  (body
    (let (w s) "hello\n")
    (let (w n) (str_len s))
    (let (w c0) (str_get s 0))
    (let (w c5) (str_get s 5))
    (let (w eq1) (eq8 c0 'h'))
    (let (w eq2) (eq8 c5 '\n'))
    (let (w eq3) (str_eq s "hello\n"))
    (let (w ok1) (andb eq1 eq2))
    (let (w ok2) (andb ok1 eq3))
    (if ok2
      (then (return n))
      (else (return 99)))))
EOF
build_and_run strings_chars "$OUT_DIR/strings_chars.kn" 6 1
echo "  [12/$TOTAL] ok: strings_and_chars_run -> exit 6 (zero runtime)"

# 13. enums_and_match_run
cat << 'EOF' > "$OUT_DIR/enums_match.kn"
(enum Expr
  (Num U32)
  (Add U32 U32)
  (Zero))

(fn eval_expr (params (w e Expr)) (ret U32)
  (body
    (match e
      ((Num x) (return x))
      ((Add a b)
        (let (w s) (add32 a b))
        (return s))
      (Zero (return 0)))))

(fn main (params) (ret U32)
  (body
    (let (w e1) (Num 10))
    (let (w e2) (Add 7 5))
    (let (w e3) Zero)
    (let (w r1) (eval_expr e1))
    (let (w r2) (eval_expr e2))
    (let (w r3) (eval_expr e3))
    (let (w s1) (add32 r1 r2))
    (let (w s2) (add32 s1 r3))
    (return s2)))
EOF
build_and_run enums_match "$OUT_DIR/enums_match.kn" 22 1
echo "  [13/$TOTAL] ok: enums_and_match_run -> exit 22 (zero runtime)"

# 14. linear_enum_and_dynbuf_and_field_borrows_run
cat << 'EOF' > "$OUT_DIR/dynbuf_fields.kn"
(struct Item (key U32) (val U32))
(struct State linear
  (items (DynBuf Item))
  (bytes (DynBuf U8))
  (count U32))

(enum MaybeBuf linear
  (SomeBuf (DynBuf U32))
  (NoBuf))

(fn copy_count (params (inout xs (DynBuf Item)) (read bs (DynBuf U8))) (ret U32)
  (body
    (let (w n) (dbuf_len bs))
    (let (w it) (Item n 7))
    (dbuf_push xs it)
    (let (w len) (dbuf_len xs))
    (return len)))

(fn consume_maybe (params (1 mb MaybeBuf)) (ret U32)
  (body
    (match mb
      ((SomeBuf b)
        (let (w v) (dbuf_get b 0))
        (dbuf_free b)
        (return v))
      (NoBuf (return 0)))))

(fn main (params) (ret U32)
  (body
    (let (1 b1) (dbuf_new Item 2))
    (let (1 b2) (dbuf_new U8 2))
    (let (1 st) (State b1 b2 0))
    (dbuf_push (field st bytes) 65)
    (dbuf_push (field st bytes) 66)
    (dbuf_push (field st bytes) 67)
    ; Disjoint field borrows on same linear struct: allowed by MVS!
    (let (w k) (copy_count (inout (field st items)) (read (field st bytes))))
    (let (w it) (dbuf_get (field st items) 0))
    (let (w key) (get it key))
    (let (w val) (get it val))
    (unpack st (items bytes _))
    (dbuf_free items)
    (dbuf_free bytes)
    (let (1 nb) (dbuf_new U32 1))
    (dbuf_push nb 11)
    (let (1 mb) (SomeBuf nb))
    (let (w mv) (consume_maybe mb))
    ; k=1, key=3, val=7, mv=11 -> sum = 22
    (let (w s1) (add32 k key))
    (let (w s2) (add32 s1 val))
    (let (w s3) (add32 s2 mv))
    (return s3)))
EOF
build_and_run dynbuf_fields "$OUT_DIR/dynbuf_fields.kn" 22 0
if ! head -n 3 "$OUT_DIR/dynbuf_fields.c" | grep -Fq "No GC, no reference counting, no external runtime library."; then
    echo "FAIL: dynbuf_fields.c missing heap-using banner" >&2
    exit 1
fi
if head -n 3 "$OUT_DIR/dynbuf_fields.c" | grep -Fq "No heap"; then
    echo "FAIL: dynbuf_fields.c falsely claimed No heap" >&2
    exit 1
fi
echo "  [14/$TOTAL] ok: linear_enum_and_dynbuf_and_field_borrows_run -> exit 22"

# 15. mutual_recursion_while_break_continue_run
cat << 'EOF' > "$OUT_DIR/mutual_while.kn"
(fn is_even (params (w n U32)) (ret Bool)
  (body
    (let (w z) (eq32 n 0))
    (if z
      (then (return true))
      (else
        (let (w m) (sub32 n 1))
        (let (w r) (is_odd m))
        (return r)))))

(fn is_odd (params (w n U32)) (ret Bool)
  (body
    (let (w z) (eq32 n 0))
    (if z
      (then (return false))
      (else
        (let (w m) (sub32 n 1))
        (let (w r) (is_even m))
        (return r)))))

(fn main (params) (ret U32)
  (body
    (var i U32 0)
    (var sum U32 0)
    (while true
      (let (w done) (ge32 i 10))
      (if done (then (break)) (else))
      (let (w cur) i)
      (let (w nxt) (add32 i 1))
      (assign i nxt)
      (let (w ev) (is_even cur))
      (let (w odd) (notb ev))
      (if odd (then (continue)) (else))
      (let (w s2) (add32 sum cur))
      (assign sum s2))
    ; even numbers < 10: 0 + 2 + 4 + 6 + 8 = 20
    (return sum)))
EOF
build_and_run mutual_while "$OUT_DIR/mutual_while.kn" 20 1
echo "  [15/$TOTAL] ok: mutual_recursion_while_break_continue_run -> exit 20 (zero runtime)"

# 16. file_io_and_cli_args_run
cat << 'EOF' > "$OUT_DIR/file_io.kn"
(fn push_str (params (inout b (DynBuf U8)) (w s Str)) (ret Unit)
  (body
    (let (w n) (str_len s))
    (var i U32 0)
    (while true
      (let (w done) (ge32 i n))
      (if done (then (break)) (else))
      (let (w c) (str_get s i))
      (dbuf_push b c)
      (let (w i2) (add32 i 1))
      (assign i i2))))

(fn main (params) (ret U32)
  (body
    (let (w argc) (io_argc))
    (let (w ok_argc) (ge32 argc 2))
    (if ok_argc (then) (else (return 91)))
    (let (1 path) (dbuf_new U8 64))
    (let (w got) (io_argv 1 path))
    (if got (then) (else (dbuf_free path) (return 92)))
    (let (1 msg) (dbuf_new U8 32))
    (push_str (inout msg) "hello kernite")
    (let (1 wf) (io_open_write path))
    (let (w wv) (io_is_valid wf))
    (if wv (then) (else (io_close wf) (dbuf_free msg) (dbuf_free path) (return 93)))
    (let (w wok) (io_write_buf wf msg))
    (io_close wf)
    (dbuf_free msg)
    (if wok (then) (else (dbuf_free path) (return 94)))
    (let (1 rf) (io_open_read path))
    (let (w rv) (io_is_valid rf))
    (if rv (then) (else (io_close rf) (dbuf_free path) (return 95)))
    (var cnt U32 0)
    (while true
      (let (w ch) (io_read_byte rf))
      (let (w eof) (eq32 ch 256))
      (if eof (then (break)) (else))
      (let (w c2) (add32 cnt 1))
      (assign cnt c2))
    (io_close rf)
    (dbuf_free path)
    ; "hello kernite" has 13 bytes
    (return cnt)))
EOF
IO_TEST_FILE="$OUT_DIR/io_test.txt"
rm -f "$IO_TEST_FILE"
build_and_run file_io "$OUT_DIR/file_io.kn" 13 0 "$IO_TEST_FILE"
if [ "$(cat "$IO_TEST_FILE")" != "hello kernite" ] || [ "$(wc -c < "$IO_TEST_FILE" | tr -d ' ')" -ne 13 ]; then
    echo "FAIL: file_io.txt content mismatch" >&2
    exit 1
fi
echo "  [16/$TOTAL] ok: file_io_and_cli_args_run -> exit 9 (content verified)"

# 17. extern_ffi_and_imports_run
mkdir -p "$OUT_DIR/imp_test"
cat << 'EOF' > "$OUT_DIR/imp_test/helper.kn"
(fn add_ten (params (w x U32)) (ret U32) (body (let (w y) (add32 x 10)) (return y)))
EOF
cat << 'EOF' > "$OUT_DIR/imp_test/main.kn"
(import "helper.kn")
(import "helper.kn") ; duplicate import is deduplicated
(fn main (params) (ret U32)
  (body
    (let (w r) (add_ten 15))
    (return r)))
EOF
build_and_run import_test "$OUT_DIR/imp_test/main.kn" 25 1

cat << 'EOF' > "$OUT_DIR/extern_abs.kn"
(c_include "<stdlib.h>")
(extern abs (params (0 proof Type) (w x U32)) (ret U32))
(fn f (params (w x U32)) (ret U32)
  (body
    (let (w r) (abs Nat x))
    (return r)))
EOF
"$KERNC" build "$OUT_DIR/extern_abs.kn" -o "$OUT_DIR/extern_abs.c"
for pat in "#include <stdlib.h>" "extern uint32_t abs(uint32_t x);" "abs(x)"; do
    if ! grep -Fq -- "$pat" "$OUT_DIR/extern_abs.c"; then
        echo "FAIL: extern_abs.c missing '$pat'" >&2
        exit 1
    fi
done
echo "  [17/$TOTAL] ok: extern_ffi_and_imports_run -> exit 25 + extern FFI ok"

# 18. stage2_feature_suite (combined smoke test)
cat << 'EOF' > "$OUT_DIR/feat_all.kn"
(struct Item (k U32) (v U32))
(struct Box linear (items (DynBuf Item)) (bytes (DynBuf U8)))
(enum Expr (ENum U32) (EAdd U32 U32) (EZero))

(fn is_even (params (w n U32)) (ret Bool)
  (body
    (let (w z) (eq32 n 0))
    (if z (then (return true))
      (else
        (let (w m) (sub32 n 1))
        (let (w r) (is_odd m))
        (return r)))))

(fn is_odd (params (w n U32)) (ret Bool)
  (body
    (let (w z) (eq32 n 0))
    (if z (then (return false))
      (else
        (let (w m) (sub32 n 1))
        (let (w r) (is_even m))
        (return r)))))

(fn eval_e (params (w e Expr)) (ret U32)
  (body
    (match e
      ((ENum x) (return x))
      ((EAdd a b) (let (w s) (add32 a b)) (return s))
      (EZero (return 0)))))

(fn add_item (params (inout xs (DynBuf Item)) (read bs (DynBuf U8))) (ret U32)
  (body
    (let (w n) (dbuf_len bs))
    (let (w it) (Item n 4))
    (dbuf_push xs it)
    (let (w it0) (dbuf_get xs 0))
    (let (w k) (get it0 k))
    (let (w v) (get it0 v))
    (let (w s) (add32 k v))
    (return s)))

(fn main (params) (ret U32)
  (body
    (let (w s) "abc")
    (let (w sl) (str_len s))
    (let (w c0) (str_get s 0))
    (let (w okc) (eq8 c0 'a'))
    (if okc (then) (else (return 99)))
    (let (1 b1) (dbuf_new Item 2))
    (let (1 b2) (dbuf_new U8 4))
    (let (1 bx) (Box b1 b2))
    (dbuf_push (field bx bytes) 'x')
    (dbuf_push (field bx bytes) 'y')
    (let (w r1) (add_item (inout (field bx items)) (read (field bx bytes))))
    (unpack bx (fi fb))
    (dbuf_free fi)
    (dbuf_free fb)
    (let (w e) (EAdd 10 5))
    (let (w r2) (eval_e e))
    (let (w ev) (is_even 6))
    (var bonus U32 0)
    (if ev (then (assign bonus 1)) (else))
    ; sl=3 + r1=(2+4=6) + r2=15 + bonus=1 = 25
    (let (w s1) (add32 sl r1))
    (let (w s2) (add32 s1 r2))
    (let (w s3) (add32 s2 bonus))
    (return s3)))
EOF
build_and_run feat_all "$OUT_DIR/feat_all.kn" 25 0
echo "  [18/$TOTAL] ok: stage2_feature_suite -> exit 25"

# 19. portability_edge_cases_run (signed-int io_argv bounds + non-ASCII bytes across char signedness)
cat << 'EOF' > "$OUT_DIR/portability_edge.kn"
(fn main (params) (ret U32)
  (body
    (let (w argc) (io_argc))
    (let (w ok_argc) (ge32 argc 3))
    (if ok_argc (then) (else (return 91)))
    (let (1 out_path) (dbuf_new U8 64))
    (let (w g1) (io_argv 1 out_path))
    (if g1 (then) (else (dbuf_free out_path) (return 92)))
    ; Large uint32 index (> INT_MAX) must fail cleanly without wrapping negative
    (let (1 big_buf) (dbuf_new U8 8))
    (let (w gbig) (io_argv 2147483648 big_buf))
    (dbuf_free big_buf)
    (if gbig (then (dbuf_free out_path) (return 93)) (else))
    ; Non-ASCII UTF-8 bytes passed via argv and written/read back via File
    (let (1 arg2) (dbuf_new U8 16))
    (let (w g2) (io_argv 2 arg2))
    (if g2 (then) (else (dbuf_free arg2) (dbuf_free out_path) (return 94)))
    (let (w alen) (dbuf_len arg2))
    (let (w aok) (eq32 alen 2))
    (if aok (then) (else (dbuf_free arg2) (dbuf_free out_path) (return 95)))
    (let (w a0) (dbuf_get arg2 0))
    (let (w a1) (dbuf_get arg2 1))
    (let (w a0_ok) (eq8 a0 195))
    (let (w a1_ok) (eq8 a1 169))
    (let (w ab_ok) (andb a0_ok a1_ok))
    (if ab_ok (then) (else (dbuf_free arg2) (dbuf_free out_path) (return 96)))
    (let (1 wf) (io_open_write out_path))
    (let (w wv) (io_is_valid wf))
    (if wv (then) (else (io_close wf) (dbuf_free arg2) (dbuf_free out_path) (return 97)))
    (let (w wok) (io_write_buf wf arg2))
    (io_close wf)
    (dbuf_free arg2)
    (if wok (then) (else (dbuf_free out_path) (return 98)))
    (let (1 rf) (io_open_read out_path))
    (let (w rv) (io_is_valid rf))
    (if rv (then) (else (io_close rf) (dbuf_free out_path) (return 99)))
    (let (w b0) (io_read_byte rf))
    (let (w b1) (io_read_byte rf))
    (let (w b2) (io_read_byte rf))
    (io_close rf)
    (dbuf_free out_path)
    (let (w k0) (eq32 b0 195))
    (let (w k1) (eq32 b1 169))
    (let (w k2) (eq32 b2 256))
    (let (w k01) (andb k0 k1))
    (let (w kall) (andb k01 k2))
    (if kall (then (return 42)) (else (return 100)))))
EOF
PORT_FILE="$OUT_DIR/port_edge_café.bin"
rm -f "$PORT_FILE"
UTF8_BYTES="$(printf "\303\251")"
build_and_run portability_edge "$OUT_DIR/portability_edge.kn" 42 0 "$PORT_FILE" "$UTF8_BYTES"
echo "  [19/$TOTAL] ok: portability_edge_cases_run -> exit 42"

# 20. std_result_zero_runtime
cat << 'EOF' > "$OUT_DIR/std_result.kn"
(import "std/result.kn")

(fn main (params) (ret U32)
  (body
    (let (w id0) (err_code_id ErrNone))
    (let (w id6) (err_code_id ErrSyntax))
    (let (w ok0) (eq32 id0 0))
    (if ok0 (then) (else (return 91)))
    (let (w ok6) (eq32 id6 6))
    (if ok6 (then) (else (return 92)))
    (let (w eeq1) (err_code_eq ErrIo ErrIo))
    (if eeq1 (then) (else (return 93)))
    (let (w eeq2) (err_code_eq ErrIo ErrFull))
    (if eeq2 (then (return 94)) (else))
    (let (w es) (err_code_str ErrOverflow))
    (let (w es_ok) (str_eq es "overflow"))
    (if es_ok (then) (else (return 95)))

    (let (w z0) (sint_zero))
    (let (w nz0) (sint_neg 0))
    (let (w p5) (sint_pos 5))
    (let (w n5) (sint_neg 5))
    (let (w n9) (sint_neg 9))
    (let (w zeq) (sint_eq z0 nz0))
    (if zeq (then) (else (return 96)))
    (let (w zneg) (sint_is_neg nz0))
    (if zneg (then (return 97)) (else))
    (let (w lt1) (sint_lt n9 n5))
    (if lt1 (then) (else (return 98)))
    (let (w lt2) (sint_lt n5 z0))
    (if lt2 (then) (else (return 99)))
    (let (w lt3) (sint_lt z0 p5))
    (if lt3 (then) (else (return 100)))
    (let (w c1) (sint_cmp n5 p5))
    (let (w c1_ok) (ord_eq c1 OrdLt))
    (if c1_ok (then) (else (return 101)))

    (let (w ou1) (Some 77))
    (let (w ou2 (Opt U32)) None)
    (let (w o1s) (opt_u32_is_some ou1))
    (if o1s (then) (else (return 102)))
    (let (w o2s) (opt_u32_is_some ou2))
    (if o2s (then (return 103)) (else))
    (let (w u1) (opt_u32_unwrap_or ou1 5))
    (let (w u2) (opt_u32_unwrap_or ou2 5))
    (let (w u1ok) (eq32 u1 77))
    (if u1ok (then) (else (return 104)))
    (let (w u2ok) (eq32 u2 5))
    (if u2ok (then) (else (return 105)))

    (let (w o8 (Opt U8)) (Some 'A'))
    (let (w o8v) (opt_u8_unwrap_or o8 'Z'))
    (let (w o8ok) (eq8 o8v 'A'))
    (if o8ok (then) (else (return 106)))

    (let (w ob1) (Some true))
    (let (w ob2 (Opt Bool)) None)
    (let (w bv1) (opt_bool_unwrap_or ob1 false))
    (if bv1 (then) (else (return 107)))
    (let (w bv2) (opt_bool_unwrap_or ob2 false))
    (if bv2 (then (return 108)) (else))

    (let (w os1) (Some n5))
    (let (w os1v) (opt_sint_unwrap_or os1 z0))
    (let (w os_ok) (sint_eq os1v n5))
    (if os_ok (then) (else (return 109)))

    (let (w ru1) (Ok 19))
    (let (w ru2 (Res U32)) (Err ErrEof))
    (let (w ru1_ok) (res_u32_is_ok ru1))
    (if ru1_ok (then) (else (return 110)))
    (let (w ru1v) (res_u32_unwrap_or ru1 0))
    (let (w ru1v_ok) (eq32 ru1v 19))
    (if ru1v_ok (then) (else (return 111)))
    (let (w ru2e) (res_u32_err ru2))
    (let (w ru2e_ok) (err_code_eq ru2e ErrEof))
    (if ru2e_ok (then) (else (return 112)))

    (let (w r8 (Res U8)) (Ok 'k'))
    (let (w r8v) (res_u8_unwrap_or r8 'x'))
    (let (w r8ok) (eq8 r8v 'k'))
    (if r8ok (then) (else (return 113)))

    (let (w rb) (Ok true))
    (let (w rbv) (res_bool_unwrap_or rb false))
    (if rbv (then) (else (return 114)))

    (let (w rs1) (Ok n5))
    (let (w rs2 (Res SInt)) (Err ErrType))
    (let (w rs1_ok) (res_sint_is_ok rs1))
    (if rs1_ok (then) (else (return 115)))
    (let (w rs2e) (res_sint_err rs2))
    (let (w rs2e_ok) (err_code_eq rs2e ErrType))
    (if rs2e_ok (then) (else (return 116)))

    (let (w run1_ok) (res_unit_is_ok OkUnit))
    (if run1_ok (then) (else (return 117)))
    (let (w run2) (ErrUnit ErrInvalid))
    (let (w run2e) (res_unit_err run2))
    (let (w run2_ok) (err_code_eq run2e ErrInvalid))
    (if run2_ok (then) (else (return 118)))

    (if (notb (eq32 (opt_u32_unwrap_or (div32_checked 21 3) 0) 7)) (then (return 119)))
    (if (opt_u32_is_some (div32_checked 21 0)) (then (return 120)))
    (if (notb (eq32 (opt_u32_unwrap_or (mod32_checked 23 5) 0) 3)) (then (return 121)))
    (if (opt_u32_is_some (mod32_checked 23 0)) (then (return 122)))
    (match (div64_checked 0x2_0000_0000 4) ((Some q64) (if (ne64 q64 0x8000_0000) (then (return 123)))) (None (return 124)))
    (match (div64_checked 100 0) ((Some _) (return 125)) (None))
    (match (mod64_checked 0x1_0000_0009 0x1_0000_0000) ((Some m64) (if (ne64 m64 9) (then (return 126)))) (None (return 127)))
    (match (mod64_checked 9 0) ((Some _) (return 128)) (None))
    (let (w imin I32) -2147483648)
    (let (w ineg1 I32) -1)
    (match (divi32_checked -7 2) ((Some qi) (if (nei32 qi -3) (then (return 129)))) (None (return 130)))
    (match (divi32_checked imin ineg1) ((Some _) (return 131)) (None))
    (match (divi32_checked 7 0) ((Some _) (return 132)) (None))
    (match (modi32_checked -7 2) ((Some mi) (if (nei32 mi -1) (then (return 133)))) (None (return 134)))
    (match (modi32_checked imin ineg1) ((Some mi2) (if (nei32 mi2 0) (then (return 135)))) (None (return 136)))
    (match (modi32_checked 7 0) ((Some _) (return 137)) (None))
    (let (w lmin I64) -9223372036854775808)
    (let (w lneg1 I64) -1)
    (match (divi64_checked -9 2) ((Some ql) (if (nei64 ql -4) (then (return 138)))) (None (return 139)))
    (match (divi64_checked lmin lneg1) ((Some _) (return 140)) (None))
    (match (modi64_checked lmin lneg1) ((Some ml) (if (nei64 ml 0) (then (return 141)))) (None (return 142)))
    (match (modi64_checked 9 0) ((Some _) (return 143)) (None))

    (return 42)))
EOF
build_and_run std_result "$OUT_DIR/std_result.kn" 42 1
echo "  [20/$TOTAL] ok: std_result_zero_runtime -> exit 42 (zero runtime)"

# 21. std_str
cat << 'EOF' > "$OUT_DIR/std_str.kn"
(import "std/str.kn")

(fn main (params) (ret U32)
  (body
    (let (w sp_ok) (byte_is_space ' '))
    (if sp_ok (then) (else (return 91)))
    (let (w dg_ok) (byte_is_digit '7'))
    (if dg_ok (then) (else (return 92)))
    (let (w hx_ok) (byte_is_hex_digit 'F'))
    (if hx_ok (then) (else (return 93)))
    (let (w al_ok) (byte_is_alnum 'Z'))
    (if al_ok (then) (else (return 94)))
    (let (w lo_c) (byte_to_lower 'Q'))
    (let (w lo_ok) (eq8 lo_c 'q'))
    (if lo_ok (then) (else (return 95)))
    (let (w up_c) (byte_to_upper 'm'))
    (let (w up_ok) (eq8 up_c 'M'))
    (if up_ok (then) (else (return 96)))

    (let (w c1) (str_cmp "abc" "abd"))
    (let (w c1_ok) (ord_is_lt c1))
    (if c1_ok (then) (else (return 97)))
    (let (w c2) (str_cmp "abc" "ab"))
    (let (w c2_ok) (ord_is_gt c2))
    (if c2_ok (then) (else (return 98)))
    (let (w c3) (str_cmp "xy" "xy"))
    (let (w c3_ok) (ord_is_eq c3))
    (if c3_ok (then) (else (return 99)))

    (let (w sw) (str_starts_with "hello_kernite" "hello"))
    (let (w ew) (str_ends_with "hello_kernite" "kernite"))
    (let (w ct) (str_contains "hello_kernite" "lo_k"))
    (let (w nc) (str_contains "hello_kernite" "nope"))
    (let (w f0) (str_find "banana" "na" 3))
    (let (w f0v) (opt_u32_unwrap_or f0 999))
    (let (w f0ok) (eq32 f0v 4))
    (let (w rf) (str_rfind_byte "a/b/c" '/'))
    (let (w rfv) (opt_u32_unwrap_or rf 999))
    (let (w rfok) (eq32 rfv 3))
    (let (w s1) (andb sw ew))
    (let (w s2) (andb ct f0ok))
    (let (w s3) (andb s1 s2))
    (let (w s4) (andb s3 rfok))
    (if s4 (then) (else (return 100)))
    (if nc (then (return 101)) (else))

    (let (1 b1) (buf_from_str "  Hello, World! \t"))
    (let (w b1_len) (dbuf_len b1))
    (let (w raw_sp) (StrSpan 0 b1_len))
    (let (w tr_sp) (buf_trim_span (read b1) raw_sp))
    (let (w tr_eq) (span_eq_str (read b1) tr_sp "Hello, World!"))
    (if tr_eq (then) (else (dbuf_free b1) (return 102)))

    (let (w t_off) (get tr_sp off))
    (let (w t_len) (get tr_sp len))
    (let (1 sl_res) (buf_slice (read b1) t_off t_len))
    (dbuf_free b1)
    (match sl_res
      ((Ok sl)
        (buf_to_lower_inplace (inout sl))
        (let (w eq_lo) (buf_eq_str (read sl) "hello, world!"))
        (if eq_lo (then) (else (dbuf_free sl) (return 103)))
        (buf_to_upper_inplace (inout sl))
        (let (w eq_up) (buf_eq_str (read sl) "HELLO, WORLD!"))
        (if eq_up (then) (else (dbuf_free sl) (return 104)))
        (let (1 oob_res) (buf_slice (read sl) 4294967290 20))
        (dbuf_free sl)
        (match oob_res
          ((Ok b_bad) (dbuf_free b_bad) (return 105))
          ((Err e_oob)
            (let (w e_ok) (err_code_eq e_oob ErrOutOfBounds))
            (if e_ok (then) (else (return 106))))))
      ((Err _) (return 107)))

    (let (1 fmt) (dbuf_new U8 64))
    (buf_push_u32 (inout fmt) 0)
    (dbuf_push fmt ':')
    (let (w neg42) (sint_neg 42))
    (buf_push_sint (inout fmt) neg42)
    (dbuf_push fmt ':')
    (buf_push_hex_u8 (inout fmt) 15)
    (dbuf_push fmt ':')
    (buf_push_hex_u32 (inout fmt) 48879)
    (dbuf_push fmt ':')
    (buf_push_bool (inout fmt) true)
    (buf_push_repeat (inout fmt) '!' 2)
    (let (w fmt_ok) (buf_eq_str (read fmt) "0:-42:0f:beef:true!!"))
    (dbuf_free fmt)
    (if fmt_ok (then) (else (return 108)))

    (let (w pu1) (str_parse_u32 "4294967295"))
    (let (w pu1v) (res_u32_unwrap_or pu1 0))
    (let (w pu1_ok) (eq32 pu1v 4294967295))
    (if pu1_ok (then) (else (return 109)))
    (let (w pu2) (str_parse_u32 "4294967296"))
    (let (w pu2e) (res_u32_err pu2))
    (let (w pu2_ok) (err_code_eq pu2e ErrOverflow))
    (if pu2_ok (then) (else (return 110)))
    (let (w pu3) (str_parse_u32 "12x"))
    (let (w pu3e) (res_u32_err pu3))
    (let (w pu3_ok) (err_code_eq pu3e ErrInvalid))
    (if pu3_ok (then) (else (return 111)))

    (let (w sz) (sint_zero))
    (let (w sp9) (sint_pos 9))
    (let (w ps1) (str_parse_sint "-42"))
    (let (w ps1v) (res_sint_unwrap_or ps1 sz))
    (let (w ps1_ok) (sint_eq ps1v neg42))
    (if ps1_ok (then) (else (return 112)))
    (let (w ps2) (str_parse_sint "-0"))
    (let (w ps2v) (res_sint_unwrap_or ps2 sp9))
    (let (w ps2_ok) (sint_eq ps2v sz))
    (if ps2_ok (then) (else (return 113)))
    (let (w ps3) (str_parse_sint "-"))
    (let (w ps3e) (res_sint_err ps3))
    (let (w ps3_ok) (err_code_eq ps3e ErrInvalid))
    (if ps3_ok (then) (else (return 114)))

    (let (w ph1) (str_parse_hex_u32 "0xCafeBabe"))
    (let (w ph1v) (res_u32_unwrap_or ph1 0))
    (let (w ph1_ok) (eq32 ph1v 3405691582))
    (if ph1_ok (then) (else (return 115)))
    (let (w ph2) (str_parse_hex_u32 "100000000"))
    (let (w ph2e) (res_u32_err ph2))
    (let (w ph2_ok) (err_code_eq ph2e ErrOverflow))
    (if ph2_ok (then) (else (return 116)))
    (let (w ph3) (str_parse_hex_u32 "0x"))
    (let (w ph3e) (res_u32_err ph3))
    (let (w ph3_ok) (err_code_eq ph3e ErrInvalid))
    (if ph3_ok (then) (else (return 117)))

    (let (w h_str) (hash_fnv1a_str "foobar"))
    (let (w h_ok) (eq32 h_str 3214735720))
    (if h_ok (then) (else (return 118)))
    (let (1 hb) (buf_from_str "foobar"))
    (let (w h_buf) (hash_fnv1a_buf (read hb)))
    (dbuf_free hb)
    (let (w hb_ok) (eq32 h_buf h_str))
    (if hb_ok (then) (else (return 119)))

    (return 42)))
EOF
build_and_run std_str "$OUT_DIR/std_str.kn" 42 0
echo "  [21/$TOTAL] ok: std_str -> exit 42"

# 22. std_map
cat << 'EOF' > "$OUT_DIR/std_map.kn"
(import "std/map.kn")

(fn make_key (params (w prefix Str) (w idx U32) (inout out (DynBuf U8))) (ret Unit)
  (body
    (dbuf_clear out)
    (buf_push_str (inout out) prefix)
    (buf_push_u32 (inout out) idx)))

(fn test_intmap (params) (ret U32)
  (body
    (let (1 im) (intmap_new))
    (let (w emp0) (intmap_is_empty (read im)))
    (if emp0 (then) (else (intmap_free im) (return 91)))

    (var err U32 0)
    (var i U32 0)
    (while true
      (let (w done) (ge32 i 200))
      (if done (then (break)) (else))
      (let (w m10) (mul32 i 10))
      (let (w val) (add32 m10 3))
      (let (w prev) (intmap_set (inout im) i val))
      (let (w had) (opt_u32_is_some prev))
      (if had (then (assign err 92) (break)) (else))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (let (w e1) (ne32 err 0))
    (if e1 (then (intmap_free im) (return err)) (else))

    (let (w l200) (intmap_len (read im)))
    (let (w ok200) (eq32 l200 200))
    (if ok200 (then) (else (intmap_free im) (return 93)))

    (assign i 0)
    (while true
      (let (w done) (ge32 i 50))
      (if done (then (break)) (else))
      (let (w m10) (mul32 i 10))
      (let (w exp_old) (add32 m10 3))
      (let (w newv) (add32 i 5000))
      (let (w prev) (intmap_set (inout im) i newv))
      (let (w pv) (opt_u32_unwrap_or prev 0))
      (let (w pok) (eq32 pv exp_old))
      (if pok (then) (else (assign err 94) (break)))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (let (w e2) (ne32 err 0))
    (if e2 (then (intmap_free im) (return err)) (else))

    (let (w l200b) (intmap_len (read im)))
    (let (w ok200b) (eq32 l200b 200))
    (if ok200b (then) (else (intmap_free im) (return 95)))

    (assign i 0)
    (while true
      (let (w done) (ge32 i 200))
      (if done (then (break)) (else))
      (let (w rem1) (intmap_remove (inout im) i))
      (let (w got1) (opt_u32_is_some rem1))
      (if got1 (then) (else (assign err 96) (break)))
      (let (w rem2) (intmap_remove (inout im) i))
      (let (w got2) (opt_u32_is_some rem2))
      (if got2 (then (assign err 97) (break)) (else))
      (let (w i2) (add32 i 2))
      (assign i i2))
    (let (w e3) (ne32 err 0))
    (if e3 (then (intmap_free im) (return err)) (else))

    (let (w l100) (intmap_len (read im)))
    (let (w ok100) (eq32 l100 100))
    (if ok100 (then) (else (intmap_free im) (return 98)))

    (assign i 1000)
    (while true
      (let (w done) (ge32 i 1150))
      (if done (then (break)) (else))
      (let (w _) (intmap_set (inout im) i i))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (assign i 0)
    (while true
      (let (w done) (ge32 i 200))
      (if done (then (break)) (else))
      (let (w _) (intmap_set (inout im) i 7))
      (let (w i2) (add32 i 2))
      (assign i i2))

    (let (w l350) (intmap_len (read im)))
    (let (w ok350) (eq32 l350 350))
    (if ok350 (then) (else (intmap_free im) (return 99)))

    (let (w scnt) (intmap_slot_count (read im)))
    (var seen_occ U32 0)
    (assign i 0)
    (while true
      (let (w done) (ge32 i scnt))
      (if done (then (break)) (else))
      (let (w occ) (intmap_slot_occupied (read im) i))
      (if occ
        (then
          (let (w sk) (intmap_slot_key (read im) i))
          (let (w sv) (intmap_slot_val (read im) i))
          (let (w g) (intmap_get (read im) sk))
          (let (w gv) (opt_u32_unwrap_or g 999999))
          (let (w eqv) (eq32 gv sv))
          (if eqv (then) (else (assign err 100) (break)))
          (let (w s2) (add32 seen_occ 1))
          (assign seen_occ s2))
        (else))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (let (w e4) (ne32 err 0))
    (if e4 (then (intmap_free im) (return err)) (else))

    (let (w sok) (eq32 seen_occ 350))
    (if sok (then) (else (intmap_free im) (return 101)))
    (intmap_clear (inout im))
    (let (w cz) (intmap_is_empty (read im)))
    (intmap_free im)
    (if cz (then (return 0)) (else (return 102)))))

(fn test_strmap (params) (ret U32)
  (body
    (let (1 sm) (strmap_new))
    (let (1 kb) (dbuf_new U8 32))
    (var err U32 0)
    (var i U32 0)
    (while true
      (let (w done) (ge32 i 80))
      (if done (then (break)) (else))
      (make_key "k_" i (inout kb))
      (let (w v) (add32 i 100))
      (let (w prev) (strmap_set_buf (inout sm) (read kb) v))
      (let (w had) (opt_u32_is_some prev))
      (if had (then (assign err 103) (break)) (else))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (let (w e1) (ne32 err 0))
    (if e1 (then (dbuf_free kb) (strmap_free sm) (return err)) (else))

    (let (w ov5) (strmap_set_str (inout sm) "k_5" 777))
    (let (w ov5v) (opt_u32_unwrap_or ov5 0))
    (let (w ov5_ok) (eq32 ov5v 105))
    (if ov5_ok (then) (else (dbuf_free kb) (strmap_free sm) (return 104)))

    (let (w g5) (strmap_get_str (read sm) "k_5"))
    (let (w g5v) (opt_u32_unwrap_or g5 0))
    (let (w g5_ok) (eq32 g5v 777))
    (if g5_ok (then) (else (dbuf_free kb) (strmap_free sm) (return 105)))

    (let (1 big) (buf_from_str "xx_k_42_yy"))
    (let (w sp42) (StrSpan 3 4))
    (let (w g42) (strmap_get_span (read sm) (read big) sp42))
    (dbuf_free big)
    (let (w g42v) (opt_u32_unwrap_or g42 0))
    (let (w g42_ok) (eq32 g42v 142))
    (if g42_ok (then) (else (dbuf_free kb) (strmap_free sm) (return 106)))

    (assign i 0)
    (while true
      (let (w done) (ge32 i 40))
      (if done (then (break)) (else))
      (make_key "k_" i (inout kb))
      (let (w r) (strmap_remove_buf (inout sm) (read kb)))
      (let (w rok) (opt_u32_is_some r))
      (if rok (then) (else (assign err 107) (break)))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (let (w e2) (ne32 err 0))
    (if e2 (then (dbuf_free kb) (strmap_free sm) (return err)) (else))

    (assign i 0)
    (while true
      (let (w done) (ge32 i 50))
      (if done (then (break)) (else))
      (make_key "churn_" i (inout kb))
      (let (w _) (strmap_set_buf (inout sm) (read kb) i))
      (let (w _2) (strmap_remove_buf (inout sm) (read kb)))
      (let (w i2) (add32 i 1))
      (assign i i2))

    (assign i 0)
    (while true
      (let (w done) (ge32 i 80))
      (if done (then (break)) (else))
      (make_key "m_" i (inout kb))
      (let (w _) (strmap_set_buf (inout sm) (read kb) i))
      (let (w i2) (add32 i 1))
      (assign i i2))

    (let (w sm_len) (strmap_len (read sm)))
    (let (w sm_ok) (eq32 sm_len 120))
    (if sm_ok (then) (else (dbuf_free kb) (strmap_free sm) (return 108)))

    (let (w nslots) (strmap_slot_count (read sm)))
    (var sm_occ U32 0)
    (assign i 0)
    (while true
      (let (w done) (ge32 i nslots))
      (if done (then (break)) (else))
      (let (w occ) (strmap_slot_occupied (read sm) i))
      (if occ
        (then
          (dbuf_clear kb)
          (let (w pok) (strmap_slot_key_push (read sm) i (inout kb)))
          (if pok (then) (else (assign err 109) (break)))
          (let (w sv) (strmap_slot_val (read sm) i))
          (let (w lk) (strmap_get_buf (read sm) (read kb)))
          (let (w lkv) (opt_u32_unwrap_or lk 999999))
          (let (w eqv) (eq32 lkv sv))
          (if eqv (then) (else (assign err 110) (break)))
          (let (w c2) (add32 sm_occ 1))
          (assign sm_occ c2))
        (else))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (dbuf_free kb)
    (let (w e3) (ne32 err 0))
    (if e3 (then (strmap_free sm) (return err)) (else))
    (let (w sm_occ_ok) (eq32 sm_occ 120))
    (if sm_occ_ok (then) (else (strmap_free sm) (return 111)))

    (strmap_clear (inout sm))
    (let (w sm_emp) (strmap_is_empty (read sm)))
    (strmap_free sm)
    (if sm_emp (then (return 42)) (else (return 112)))))

(fn main (params) (ret U32)
  (body
    (let (w r1) (test_intmap))
    (let (w r1_bad) (ne32 r1 0))
    (if r1_bad (then (return r1)) (else))
    (let (w r2) (test_strmap))
    (return r2)))
EOF
build_and_run std_map "$OUT_DIR/std_map.kn" 42 0
echo "  [22/$TOTAL] ok: std_map -> exit 42"

# 23. std_json
cat << 'EOF' > "$OUT_DIR/std_json.kn"
(import "std/json.kn")

(fn expect_json_err (params (w s Str) (w exp ErrCode)) (ret Bool)
  (body
    (let (1 r) (json_parse_str s))
    (match r
      ((OkJson doc) (json_doc_free doc) (return false))
      ((ErrJson code _)
        (let (w eq) (err_code_eq code exp))
        (return eq)))))

(fn main (params) (ret U32)
  (body
    (let (w sample) "{\"a\":null,\"b\":true,\"c\":false,\"n\":123,\"neg\":-45,\"f\":1.5e-2,\"s\":\"hi\\b\\f\\n\\r\\t\\\"\\\\\\/\\u00e9\\uD83D\\uDE00\",\"arr\":[1,\"two\",{}],\"empty\":[]}")
    (let (1 pr) (json_parse_str sample))
    (match pr
      ((ErrJson _ _) (return 91))
      ((OkJson doc)
        (let (w root) (json_doc_root (read doc)))
        (let (w is_obj) (json_is_obj (read doc) root))
        (if is_obj (then) (else (json_doc_free doc) (return 92)))
        (let (w olen) (json_obj_len (read doc) root))
        (let (w ok_olen) (eq32 olen 9))
        (if ok_olen (then) (else (json_doc_free doc) (return 93)))

        (let (w oa) (json_obj_get_str (read doc) root "a"))
        (let (w aid) (opt_u32_unwrap_or oa 999))
        (let (w a_null) (json_is_null (read doc) aid))
        (if a_null (then) (else (json_doc_free doc) (return 94)))

        (let (w ob) (json_obj_get_str (read doc) root "b"))
        (let (w bid) (opt_u32_unwrap_or ob 999))
        (let (w bval) (json_as_bool (read doc) bid))
        (let (w b_ok) (opt_bool_unwrap_or bval false))
        (if b_ok (then) (else (json_doc_free doc) (return 95)))

        (let (w on) (json_obj_get_str (read doc) root "n"))
        (let (w nid) (opt_u32_unwrap_or on 999))
        (let (w nu) (json_as_u32 (read doc) nid))
        (let (w nuv) (opt_u32_unwrap_or nu 0))
        (let (w nu_ok) (eq32 nuv 123))
        (if nu_ok (then) (else (json_doc_free doc) (return 96)))

        (let (w oneg) (json_obj_get_str (read doc) root "neg"))
        (let (w negid) (opt_u32_unwrap_or oneg 999))
        (let (w neg_def) (sint_zero))
        (let (w neg_opt) (json_as_sint (read doc) negid))
        (let (w neg_v) (opt_sint_unwrap_or neg_opt neg_def))
        (let (w exp_m45) (sint_neg 45))
        (let (w neg_ok) (sint_eq neg_v exp_m45))
        (if neg_ok (then) (else (json_doc_free doc) (return 97)))

        (let (w of) (json_obj_get_str (read doc) root "f"))
        (let (w fid) (opt_u32_unwrap_or of 999))
        (let (1 fbuf) (dbuf_new U8 16))
        (let (w fpush) (json_num_push (read doc) fid (inout fbuf)))
        (let (w f_ok) (buf_eq_str (read fbuf) "1.5e-2"))
        (dbuf_free fbuf)
        (let (w f_all) (andb fpush f_ok))
        (if f_all (then) (else (json_doc_free doc) (return 98)))

        (let (w os) (json_obj_get_str (read doc) root "s"))
        (let (w sid) (opt_u32_unwrap_or os 999))
        (let (1 sbuf) (dbuf_new U8 32))
        (let (w spush) (json_str_push (read doc) sid (inout sbuf)))
        (if spush (then) (else (dbuf_free sbuf) (json_doc_free doc) (return 99)))
        (let (w slen) (dbuf_len sbuf))
        (let (w slen_ok) (eq32 slen 16))
        (if slen_ok (then) (else (dbuf_free sbuf) (json_doc_free doc) (return 100)))
        (let (w u_e0) (dbuf_get sbuf 10))
        (let (w u_e1) (dbuf_get sbuf 11))
        (let (w u_s0) (dbuf_get sbuf 12))
        (let (w u_s1) (dbuf_get sbuf 13))
        (let (w u_s2) (dbuf_get sbuf 14))
        (let (w u_s3) (dbuf_get sbuf 15))
        (dbuf_free sbuf)
        (let (w k0) (eq8 u_e0 195))
        (let (w k1) (eq8 u_e1 169))
        (let (w k2) (eq8 u_s0 240))
        (let (w k3) (eq8 u_s1 159))
        (let (w k4) (eq8 u_s2 152))
        (let (w k5) (eq8 u_s3 128))
        (let (w k01) (andb k0 k1))
        (let (w k23) (andb k2 k3))
        (let (w k45) (andb k4 k5))
        (let (w k03) (andb k01 k23))
        (let (w kall) (andb k03 k45))
        (if kall (then) (else (json_doc_free doc) (return 101)))

        (let (w oarr) (json_obj_get_str (read doc) root "arr"))
        (let (w arr_id) (opt_u32_unwrap_or oarr 999))
        (let (w alen) (json_arr_len (read doc) arr_id))
        (let (w alen_ok) (eq32 alen 3))
        (if alen_ok (then) (else (json_doc_free doc) (return 102)))
        (let (w ae1) (json_arr_get (read doc) arr_id 1))
        (let (w ae1_id) (opt_u32_unwrap_or ae1 999))
        (let (w two_ok) (json_str_eq (read doc) ae1_id "two"))
        (if two_ok (then) (else (json_doc_free doc) (return 103)))

        (let (1 ser) (dbuf_new U8 256))
        (json_to_buf (read doc) (inout ser))
        (json_doc_free doc)
        (let (1 pr2) (json_parse_buf (read ser)))
        (dbuf_free ser)
        (match pr2
          ((ErrJson _ _) (return 104))
          ((OkJson doc2)
            (let (w r2) (json_doc_root (read doc2)))
            (let (w oarr2) (json_obj_get_str (read doc2) r2 "arr"))
            (let (w aid2) (opt_u32_unwrap_or oarr2 999))
            (let (w ae1b) (json_arr_get (read doc2) aid2 1))
            (let (w ae1b_id) (opt_u32_unwrap_or ae1b 999))
            (let (w two_ok2) (json_str_eq (read doc2) ae1b_id "two"))
            (json_doc_free doc2)
            (if two_ok2 (then) (else (return 105)))))))

    (let (1 bd) (json_doc_new))
    (let (w robj) (json_new_obj (inout bd)))
    (json_doc_set_root (inout bd) robj)
    (let (w v1) (json_new_u32 (inout bd) 10))
    (let (w v2) (json_new_u32 (inout bd) 20))
    (let (w _s1) (json_obj_set_str (inout bd) robj "x" v1))
    (let (w _s2) (json_obj_set_str (inout bd) robj "x" v2))
    (let (1 ctrl_b) (dbuf_new U8 4))
    (let (w b1) (u32_to_u8 1))
    (dbuf_push ctrl_b b1)
    (let (w vs) (json_new_str_buf (inout bd) (read ctrl_b)))
    (dbuf_free ctrl_b)
    (let (w _s3) (json_obj_set_str (inout bd) robj "c" vs))
    (let (w arr) (json_new_arr (inout bd)))
    (let (w m7) (sint_neg 7))
    (let (w vm7) (json_new_sint (inout bd) m7))
    (let (w _ap) (json_arr_push (inout bd) arr vm7))
    (let (w _s4) (json_obj_set_str (inout bd) robj "arr" arr))

    (let (1 compact) (dbuf_new U8 128))
    (json_to_buf (read bd) (inout compact))
    (let (w c_ok) (buf_eq_str (read compact) "{\"x\":20,\"c\":\"\\u0001\",\"arr\":[-7]}"))
    (dbuf_free compact)
    (if c_ok (then) (else (json_doc_free bd) (return 106)))

    (let (1 pretty) (dbuf_new U8 256))
    (json_to_pretty_buf (read bd) (inout pretty))
    (json_doc_free bd)
    (let (1 pr3) (json_parse_buf (read pretty)))
    (dbuf_free pretty)
    (match pr3
      ((ErrJson _ _) (return 107))
      ((OkJson doc3)
        (let (w r3) (json_doc_root (read doc3)))
        (let (w ox) (json_obj_get_str (read doc3) r3 "x"))
        (let (w xid) (opt_u32_unwrap_or ox 999))
        (let (w xu) (json_as_u32 (read doc3) xid))
        (let (w xuv) (opt_u32_unwrap_or xu 0))
        (json_doc_free doc3)
        (let (w x_ok) (eq32 xuv 20))
        (if x_ok (then) (else (return 108)))))

    (let (w e1) (expect_json_err "[1,]" ErrSyntax))
    (if e1 (then) (else (return 109)))
    (let (w e2) (expect_json_err "01" ErrSyntax))
    (if e2 (then) (else (return 110)))
    (let (w e3) (expect_json_err "\"abc" ErrSyntax))
    (if e3 (then) (else (return 111)))
    (let (w e4) (expect_json_err "\"a\nb\"" ErrSyntax))
    (if e4 (then) (else (return 112)))
    (let (w e5) (expect_json_err "\"\\q\"" ErrSyntax))
    (if e5 (then) (else (return 113)))
    (let (w e6) (expect_json_err "123 456" ErrSyntax))
    (if e6 (then) (else (return 114)))
    (let (w e7) (expect_json_err "\"\\uD800\"" ErrSyntax))
    (if e7 (then) (else (return 115)))
    (let (w e7b) (expect_json_err "\"\\uD800\\u0041\"" ErrSyntax))
    (if e7b (then) (else (return 116)))

    (let (1 deep) (dbuf_new U8 270))
    (buf_push_repeat (inout deep) '[' 130)
    (buf_push_repeat (inout deep) ']' 130)
    (let (1 d_res) (json_parse_buf (read deep)))
    (dbuf_free deep)
    (match d_res
      ((OkJson ddoc) (json_doc_free ddoc) (return 117))
      ((ErrJson code _)
        (let (w ov_ok) (err_code_eq code ErrOverflow))
        (if ov_ok (then) (else (return 118)))))

    (return 42)))
EOF
build_and_run std_json "$OUT_DIR/std_json.kn" 42 0
echo "  [23/$TOTAL] ok: std_json -> exit 42"

# 24. std_io
cat << 'EOF' > "$OUT_DIR/std_io.kn"
(import "std/io.kn")

(fn main (params) (ret U32)
  (body
    (let (w argc) (cli_argc))
    (let (w aok) (eq32 argc 4))
    (if aok (then) (else (return 91)))
    (let (w hv) (cli_has_flag "--verbose"))
    (if hv (then) (else (return 92)))
    (let (w hmissing) (cli_has_flag "--absent"))
    (if hmissing (then (return 93)) (else))

    (let (1 fval) (cli_flag_value "--name"))
    (match fval
      ((Err _) (return 94))
      ((Ok nv)
        (stdout_write_str "arg:")
        (stdout_writeln_buf (read nv))
        (dbuf_free nv)))

    (let (1 line) (dbuf_new U8 32))
    (let (w r1) (stdin_read_line (inout line)))
    (let (w r1b) (res_bool_unwrap_or r1 false))
    (if r1b (then) (else (dbuf_free line) (return 95)))
    (stdout_write_str "l1:")
    (stdout_writeln_buf (read line))

    (let (w r2) (stdin_read_line (inout line)))
    (let (w r2b) (res_bool_unwrap_or r2 false))
    (if r2b (then) (else (dbuf_free line) (return 96)))
    (stdout_write_str "l2:")
    (stdout_writeln_buf (read line))

    (let (w r3) (stdin_read_line (inout line)))
    (let (w r3b) (res_bool_unwrap_or r3 true))
    (dbuf_free line)
    (if r3b (then (return 97)) (else))

    (stdout_write_str "n:")
    (stdout_write_u32 2)
    (stdout_write_str "\n")
    (stdout_flush)
    (stderr_writeln_str "err_tag")
    (stderr_flush)
    (return 42)))
EOF
"$KERNC" build "$OUT_DIR/std_io.kn" -o "$OUT_DIR/std_io.c"
compile_c "$OUT_DIR/std_io.c" "$OUT_DIR/std_io"
set +e
printf 'alpha\r\nbeta\n' | run_bin "$OUT_DIR/std_io" --name kernite --verbose > "$OUT_DIR/std_io.stdout" 2> "$OUT_DIR/std_io.stderr"
io_rc=$?
set -e
if [ "$io_rc" -ne 42 ]; then
    echo "FAIL: std_io returned $io_rc, expected 42" >&2
    exit 1
fi
EXP_IO_OUT="$(printf 'arg:kernite\nl1:alpha\nl2:beta\nn:2\n')"
if [ "$(cat "$OUT_DIR/std_io.stdout")" != "$EXP_IO_OUT" ]; then
    echo "FAIL: std_io stdout mismatch" >&2
    cat "$OUT_DIR/std_io.stdout" >&2
    exit 1
fi
if [ "$(cat "$OUT_DIR/std_io.stderr")" != "err_tag" ]; then
    echo "FAIL: std_io stderr mismatch" >&2
    cat "$OUT_DIR/std_io.stderr" >&2
    exit 1
fi
echo "  [24/$TOTAL] ok: std_io -> exit 42 (CLI + stdin CRLF/LF + stdout/stderr verified)"

# 25. std_fs
cat << 'EOF' > "$OUT_DIR/std_fs.kn"
(import "std/fs.kn")

(fn main (params) (ret U32)
  (body
    (let (w argc) (io_argc))
    (let (w aok) (ge32 argc 3))
    (if aok (then) (else (return 91)))
    (let (1 src_p) (dbuf_new U8 64))
    (let (1 dst_p) (dbuf_new U8 64))
    (let (w g1) (io_argv 1 src_p))
    (let (w g2) (io_argv 2 dst_p))
    (let (w g12) (andb g1 g2))
    (if g12 (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 92)))

    (let (1 init_d) (buf_from_str "hello"))
    (let (w wr) (fs_write_file_all_buf (read src_p) (read init_d)))
    (dbuf_free init_d)
    (let (w wr_ok) (res_unit_is_ok wr))
    (if wr_ok (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 93)))

    (let (w ex1) (fs_exists_buf (read src_p)))
    (if ex1 (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 94)))

    (let (1 af) (fs_open_append_buf (read src_p)))
    (match af
      ((Err _) (dbuf_free src_p) (dbuf_free dst_p) (return 95))
      ((Ok f)
        (let (w ap) (fs_write_file_str (inout f) " world!"))
        (fs_close f)
        (let (w ap_ok) (res_unit_is_ok ap))
        (if ap_ok (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 96)))))

    (let (w cp) (fs_copy_file_buf (read src_p) (read dst_p)))
    (let (w cp_ok) (res_unit_is_ok cp))
    (if cp_ok (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 97)))

    (let (1 rb) (fs_read_file_buf (read dst_p)))
    (match rb
      ((Err _) (dbuf_free src_p) (dbuf_free dst_p) (return 98))
      ((Ok data)
        (let (w eq) (buf_eq_str (read data) "hello world!"))
        (dbuf_free data)
        (if eq (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 99)))))

    (let (1 rf) (fs_open_read_buf (read dst_p)))
    (match rf
      ((Err _) (dbuf_free src_p) (dbuf_free dst_p) (return 100))
      ((Ok f)
        (let (w ob0) (fs_read_byte (inout f)))
        (let (w b0) (opt_u8_unwrap_or ob0 0))
        (let (1 rest) (dbuf_new U8 32))
        (fs_read_all_file (inout f) (inout rest))
        (fs_close f)
        (let (w b0_ok) (eq8 b0 'h'))
        (let (w rest_ok) (buf_eq_str (read rest) "ello world!"))
        (dbuf_free rest)
        (let (w both_ok) (andb b0_ok rest_ok))
        (if both_ok (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 101)))))

    (let (1 missing) (fs_open_read_str "definitely_nonexistent_kernite_file_xyz.tmp"))
    (match missing
      ((Ok f) (fs_close f) (dbuf_free src_p) (dbuf_free dst_p) (return 102))
      ((Err code)
        (let (w ec_ok) (err_code_eq code ErrIo))
        (if ec_ok (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 103)))))

    (let (w rm1) (fs_remove_buf (read src_p)))
    (let (w rm2) (fs_remove_buf (read dst_p)))
    (let (w rm3) (fs_remove_buf (read src_p)))
    (let (w ex_after) (fs_exists_buf (read src_p)))
    (dbuf_free src_p)
    (dbuf_free dst_p)
    (let (w rm12) (andb rm1 rm2))
    (if rm12 (then) (else (return 104)))
    (if rm3 (then (return 105)) (else))
    (if ex_after (then (return 106)) (else))

    (let (1 p1) (buf_from_str "a/b/file.tar.gz"))
    (let (1 out) (dbuf_new U8 64))
    (fs_path_dirname (read p1) (inout out))
    (let (w d_ok) (buf_eq_str (read out) "a/b"))
    (fs_path_basename (read p1) (inout out))
    (let (w b_ok) (buf_eq_str (read out) "file.tar.gz"))
    (fs_path_ext (read p1) (inout out))
    (let (w e_ok) (buf_eq_str (read out) "gz"))
    (dbuf_free p1)
    (let (1 jd) (buf_from_str "a/b/"))
    (let (1 jn) (buf_from_str "c.kn"))
    (fs_path_join (read jd) (read jn) (inout out))
    (let (w j_ok) (buf_eq_str (read out) "a/b/c.kn"))
    (dbuf_free jd)
    (dbuf_free jn)
    (dbuf_free out)
    (let (w p_1) (andb d_ok b_ok))
    (let (w p_2) (andb e_ok j_ok))
    (let (w p_all) (andb p_1 p_2))
    (if p_all (then (return 42)) (else (return 107)))))
EOF
FS_SRC="$OUT_DIR/fs_src.txt"
FS_DST="$OUT_DIR/fs_dst.txt"
rm -f "$FS_SRC" "$FS_DST"
build_and_run std_fs "$OUT_DIR/std_fs.kn" 42 0 "$FS_SRC" "$FS_DST"
if [ -e "$FS_SRC" ] || [ -e "$FS_DST" ]; then
    echo "FAIL: std_fs temp files were not removed" >&2
    exit 1
fi
echo "  [25/$TOTAL] ok: std_fs -> exit 42"

# 26. std_crypto
cat << 'EOF' > "$OUT_DIR/std_crypto.kn"
(import "std/crypto.kn")

(fn digest_matches_hex (params (w d Sha256Digest) (w exp Str)) (ret Bool)
  (body
    (let (1 hex) (dbuf_new U8 64))
    (sha256_digest_to_hex d (inout hex))
    (let (w ok) (buf_eq_str (read hex) exp))
    (dbuf_free hex)
    (return ok)))

(fn main (params) (ret U32)
  (body
    (let (w d_emp) (sha256_str ""))
    (let (w ok_emp) (digest_matches_hex d_emp "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"))
    (if ok_emp (then) (else (return 91)))

    (let (w d_abc) (sha256_str "abc"))
    (let (w ok_abc) (digest_matches_hex d_abc "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
    (if ok_abc (then) (else (return 92)))

    (let (w d_56) (sha256_str "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))
    (let (w ok_56) (digest_matches_hex d_56 "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"))
    (if ok_56 (then) (else (return 93)))

    (let (w d_fox) (sha256_str "The quick brown fox jumps over the lazy dog"))
    (let (w ok_fox) (digest_matches_hex d_fox "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592"))
    (if ok_fox (then) (else (return 94)))

    (let (1 a1000) (dbuf_new U8 1000))
    (buf_push_repeat (inout a1000) 'a' 1000)
    (let (w d_1k_one) (sha256_buf (read a1000)))
    (dbuf_free a1000)
    (let (w ok_1k) (digest_matches_hex d_1k_one "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3"))
    (if ok_1k (then) (else (return 95)))

    (let (1 st) (sha256_init))
    (var i U32 0)
    (while true
      (let (w done) (ge32 i 1000))
      (if done (then (break)) (else))
      (sha256_update_byte (inout st) 'a')
      (let (w i2) (add32 i 1))
      (assign i i2))
    (let (w d_1k_stream) (sha256_final st))
    (let (w eq_same) (sha256_digest_eq d_1k_one d_1k_stream))
    (if eq_same (then) (else (return 96)))
    (let (w eq_diff) (sha256_digest_eq d_abc d_fox))
    (if eq_diff (then (return 97)) (else))

    (let (1 raw_d) (dbuf_new U8 32))
    (sha256_digest_to_bytes d_abc (inout raw_d))
    (let (w rlen) (dbuf_len raw_d))
    (let (w r0) (dbuf_get raw_d 0))
    (let (w r31) (dbuf_get raw_d 31))
    (dbuf_free raw_d)
    (let (w r_ok1) (eq32 rlen 32))
    (let (w r_ok2) (eq8 r0 186))
    (let (w r_ok3) (eq8 r31 173))
    (let (w r_12) (andb r_ok1 r_ok2))
    (let (w r_all) (andb r_12 r_ok3))
    (if r_all (then) (else (return 98)))

    (let (w hm2) (hmac_sha256_str "Jefe" "what do ya want for nothing?"))
    (let (w ok_hm2) (digest_matches_hex hm2 "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"))
    (if ok_hm2 (then) (else (return 99)))

    (let (1 key6) (dbuf_new U8 131))
    (let (w xaa) (u32_to_u8 170))
    (buf_push_repeat (inout key6) xaa 131)
    (let (1 msg6) (buf_from_str "Test Using Larger Than Block-Size Key - Hash Key First"))
    (let (w hm6) (hmac_sha256_buf (read key6) (read msg6)))
    (dbuf_free msg6)
    (dbuf_free key6)
    (let (w ok_hm6) (digest_matches_hex hm6 "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"))
    (if ok_hm6 (then (return 42)) (else (return 100)))))
EOF
build_and_run std_crypto "$OUT_DIR/std_crypto.kn" 42 0
echo "  [26/$TOTAL] ok: std_crypto -> exit 42 (FIPS 180-4 & RFC 4231 verified)"

# 27. std_all_combined_and_diamond_import (all 38 modules)
ALL_DIR="$OUT_DIR/std_all_sub/nested"
mkdir -p "$ALL_DIR"
REL_TO_ROOT="$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$ROOT" "$ALL_DIR")"
cat << EOF > "$ALL_DIR/main.kn"
(import "std/result.kn")
(import "$REL_TO_ROOT/std/str.kn")
(import "std/map.kn")
(import "$REL_TO_ROOT/std/json.kn")
(import "std/io.kn")
(import "$REL_TO_ROOT/std/fs.kn")
(import "std/crypto.kn")
(import "$REL_TO_ROOT/std/net.kn")
(import "std/http.kn")
(import "$REL_TO_ROOT/std/time.kn")
(import "std/pager.kn")
(import "$REL_TO_ROOT/std/db.kn")
(import "std/sha512.kn")
(import "$REL_TO_ROOT/std/aes.kn")
(import "std/curve25519.kn")
(import "$REL_TO_ROOT/std/dns.kn")
(import "std/tls.kn")
(import "$REL_TO_ROOT/std/deflate.kn")
(import "std/compress.kn")
(import "std/regex.kn")
(import "$REL_TO_ROOT/std/bignum.kn")
(import "std/rsa.kn")
(import "$REL_TO_ROOT/std/ecdsa.kn")
(import "std/x509.kn")
(import "$REL_TO_ROOT/std/https.kn")
(import "std/env.kn")
(import "$REL_TO_ROOT/std/ws.kn")
(import "std/chan.kn")
(import "$REL_TO_ROOT/std/thread.kn")
(import "std/math3d.kn")
(import "$REL_TO_ROOT/std/ui.kn")
(import "std/ui_sw.kn")
(import "std/float.kn")
(import "std/mime.kn")
(import "std/dkim.kn")
(import "std/spf.kn")
(import "std/dmarc.kn")
(import "std/smtp.kn")

(fn main (params) (ret U32)
  (body
    (let (w argc) (cli_argc))
    (let (w aok) (ge32 argc 2))
    (if aok (then) (else (return 91)))
    (let (1 p_res) (cli_arg 1))
    (match p_res
      ((Err _) (return 92))
      ((Ok fpath)
        (let (1 sm) (strmap_new))
        (let (w _) (strmap_set_str (inout sm) "alpha" 7))
        (let (w _2) (strmap_set_str (inout sm) "beta" 35))
        (let (w oa) (strmap_get_str (read sm) "alpha"))
        (let (w ob) (strmap_get_str (read sm) "beta"))
        (let (w va) (opt_u32_unwrap_or oa 0))
        (let (w vb) (opt_u32_unwrap_or ob 0))
        (strmap_free sm)
        (let (w sum) (add32 va vb))

        (let (1 doc) (json_doc_new))
        (let (w obj) (json_new_obj (inout doc)))
        (json_doc_set_root (inout doc) obj)
        (let (w jv) (json_new_u32 (inout doc) sum))
        (let (w _so) (json_obj_set_str (inout doc) obj "sum" jv))
        (let (1 json_bytes) (dbuf_new U8 64))
        (json_to_buf (read doc) (inout json_bytes))
        (json_doc_free doc)

        ; Exercise AEAD ChaCha20-Poly1305 + net IPv4 + HTTP serialize/parse across all 9 imports
        (let (1 akey) (dbuf_new U8 32))
        (let (1 anonce) (dbuf_new U8 12))
        (let (w kr) (crypto_random_bytes (inout akey) 32))
        (let (w nr) (crypto_random_bytes (inout anonce) 12))
        (let (w rok1) (res_unit_is_ok kr))
        (let (w rok2) (res_unit_is_ok nr))
        (let (w rokb) (andb rok1 rok2))
        (if rokb (then) (else (dbuf_free anonce) (dbuf_free akey) (dbuf_free json_bytes) (dbuf_free fpath) (return 97)))
        (let (1 aaad) (buf_from_str "kernite-v2"))
        (let (1 act) (dbuf_new U8 64))
        (let (1 atag) (dbuf_new U8 16))
        (let (1 apt) (dbuf_new U8 64))
        (let (w er) (aead_chacha20_poly1305_encrypt (read akey) (read anonce) (read aaad) (read json_bytes) (inout act) (inout atag)))
        (let (w dr) (aead_chacha20_poly1305_decrypt (read akey) (read anonce) (read aaad) (read act) (read atag) (inout apt)))
        (let (w aok1) (res_unit_is_ok er))
        (let (w aok2) (res_unit_is_ok dr))
        (let (w aeq) (buf_eq (read apt) (read json_bytes)))
        (dbuf_free apt)
        (dbuf_free atag)
        (dbuf_free act)
        (dbuf_free aaad)
        (dbuf_free anonce)
        (dbuf_free akey)
        (let (w a12) (andb aok1 aok2))
        (let (w a_all) (andb a12 aeq))
        (if a_all (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 98)))

        ; Exercise std/time + std/pager + std/db across all 12 modules
        (let (w dt) (time_from_unix_sec 1796661000))
        (let (1 dts) (dbuf_new U8 32))
        (time_format_iso8601 dt (inout dts))
        (let (w dt_ok) (buf_eq_str (read dts) "2026-12-07T16:30:00Z"))
        (dbuf_free dts)
        (if dt_ok (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 101)))

        (let (1 dbp) (buf_clone (read fpath)))
        (buf_push_str (inout dbp) ".db")
        (let (1 dbw) (buf_clone (read dbp)))
        (buf_push_str (inout dbw) "-wal")
        (let (w _r1) (fs_remove_buf (read dbp)))
        (let (w _r2) (fs_remove_buf (read dbw)))
        (let (1 dbr) (db_open_buf (read dbp)))
        (var db_ok Bool false)
        (match dbr
          ((Err _) (assign db_ok false))
          ((Ok db)
            (let (1 dr1) (db_exec (inout db) "CREATE TABLE t (v INT PRIMARY KEY)"))
            (var d1ok Bool false)
            (match dr1 ((Ok res1) (assign d1ok true) (db_result_free res1)) ((Err _)))
            (let (1 dr2) (db_exec (inout db) "INSERT INTO t VALUES (42)"))
            (res_db_result_free dr2)
            (let (w kpr) (db_kv_put_str (inout db) "k1" "v1"))
            (let (w kpok) (res_unit_is_ok kpr))
            (let (1 kout) (dbuf_new U8 8))
            (let (w kgr) (db_kv_get_str (inout db) "k1" (inout kout)))
            (let (w kveq) (buf_eq_str (read kout) "v1"))
            (dbuf_free kout)
            (let (w kgok) (res_bool_unwrap_or kgr false))
            (db_close db)
            (let (w all_d) (andb d1ok kpok))
            (let (w all_k) (andb kgok kveq))
            (let (w all_dk) (andb all_d all_k))
            (assign db_ok all_dk)))
        (let (w _rmd) (fs_remove_buf (read dbp)))
        (let (w _rmw) (fs_remove_buf (read dbw)))
        (dbuf_free dbw)
        (dbuf_free dbp)
        (if db_ok (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 102)))

        (let (w loip) (net_ipv4_loopback))
        (let (w ipok) (eq32 loip 2130706433))
        (if ipok (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 99)))
        (let (w v6lo) (net_ipv6_loopback))
        (if (notb (net_ipv6_is_loopback v6lo)) (then (dbuf_free json_bytes) (dbuf_free fpath) (return 99)))
        (let (w _mb) (mux_backend))

        ; Exercise sha512, aes, curve25519, dns and tls across the combined std/ import
        (let (w d5a) (sha512_str "kernite-v4"))
        (let (w d5b) (sha512_str "kernite-v4"))
        (let (w d5eq) (sha512_digest_eq d5a d5b))
        (let (1 a_k) (dbuf_new U8 16))
        (buf_push_repeat (inout a_k) 1 16)
        (let (1 a_iv) (dbuf_new U8 12))
        (buf_push_repeat (inout a_iv) 2 12)
        (let (1 a_aad) (dbuf_new U8 0))
        (let (1 a_ct) (dbuf_new U8 32))
        (let (1 a_tg) (dbuf_new U8 16))
        (let (1 a_pt) (dbuf_new U8 32))
        (let (w aer) (aes128_gcm_encrypt (read a_k) (read a_iv) (read a_aad) (read json_bytes) (inout a_ct) (inout a_tg)))
        (let (w adr) (aes128_gcm_decrypt (read a_k) (read a_iv) (read a_aad) (read a_ct) (read a_tg) (inout a_pt)))
        (let (w a_ok1) (res_unit_is_ok aer))
        (let (w a_ok2) (res_unit_is_ok adr))
        (let (w a_eqp) (buf_eq (read a_pt) (read json_bytes)))
        (dbuf_free a_pt) (dbuf_free a_tg) (dbuf_free a_ct) (dbuf_free a_aad) (dbuf_free a_iv) (dbuf_free a_k)
        (let (1 x_sk) (dbuf_new U8 32))
        (buf_push_repeat (inout x_sk) 7 32)
        (let (1 x_pk) (dbuf_new U8 32))
        (let (w x_res) (x25519_base (read x_sk) (inout x_pk)))
        (let (w x_is0) (x25519_is_zero (read x_pk)))
        (let (w x_nz) (notb x_is0))
        (dbuf_free x_pk) (dbuf_free x_sk)
        (let (w x_ok) (res_unit_is_ok x_res))
        (let (1 dpkt) (dbuf_new U8 64))
        (let (w dbld) (dns_build_query_a 77 "v4.kernite.local" (inout dpkt)))
        (let (1 dmsg_r) (dns_parse_message (read dpkt)))
        (dbuf_free dpkt)
        (var dns_ok Bool false)
        (match dmsg_r
          ((Err _) (assign dns_ok false))
          ((Ok dmsg)
            (let (w qc) (dns_msg_question_count (read dmsg)))
            (let (w qok) (eq32 qc 1))
            (dns_msg_free dmsg)
            (assign dns_ok qok)))
        (let (w dbld_ok) (res_unit_is_ok dbld))
        (let (w tcs) (tls13_cs_aes128_gcm))
        (let (w tcs_ok) (eq32 tcs 4865))
        (let (w v4a) (andb d5eq a_ok1)) (let (w v4b) (andb a_ok2 a_eqp))
        (let (w v4c) (andb x_ok x_nz)) (let (w v4d) (andb dbld_ok dns_ok))
        (let (w v4e) (andb v4a v4b)) (let (w v4f) (andb v4c v4d))
        (let (w v4g) (andb v4e v4f))
        (let (w v4_all) (andb v4g tcs_ok))
        (if v4_all (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 103)))

        (let (1 hreq) (http_req_new "POST" "/check"))
        (http_req_add_header (inout hreq) "X-Proto" "kernite")
        (http_req_set_body_buf (inout hreq) (read json_bytes))
        (let (1 hwire) (dbuf_new U8 128))
        (http_write_request (read hreq) (inout hwire))
        (http_req_free hreq)
        (let (1 hparsed) (http_parse_request_buf (read hwire)))
        (dbuf_free hwire)
        (var h_good Bool false)
        (match hparsed
          ((Err _) (assign h_good false))
          ((Ok hr2)
            (let (w teq) (buf_eq_str (read (field hr2 target)) "/check"))
            (let (w beq) (buf_eq (read (field hr2 body)) (read json_bytes)))
            (http_req_free hr2)
            (let (w tb) (andb teq beq))
            (assign h_good tb)))
        (if h_good (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 100)))

        ; Exercise std/ui + std/ui_sw across all 32 modules
        (let (1 uictx) (ui_new 64 32))
        (ui_begin_frame (inout uictx))
        (let (w _uib) (ui_button (inout uictx) (ui_id "all_btn") "OK"))
        (ui_end_frame (inout uictx))
        (let (1 uifb) (ui_sw_fb_new 64 32))
        (ui_sw_render (read uictx) (inout uifb))
        (let (w ui_ok) (andb (gt32 (ui_cmd_count (read uictx)) 0)
                             (eq16 (ui_sw_rgba_to_rgb565 0xFF0000FF) 0xF800)))
        (ui_sw_fb_free uifb)
        (ui_free uictx)
        (if ui_ok (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 104)))

        ; Exercise std/float.kn across all 33 modules
        (let (1 ftbl) (f64_table_new))
        (var flt_ok Bool false)
        (match (str_parse_f64 "-65.613616999999977")
          ((Ok fv1)
            (match (str_parse_f64_table (read ftbl) "-65.613616999999977")
              ((Ok fv2) (assign flt_ok (eq64 (f64_to_bits fv1) (f64_to_bits fv2))))
              ((Err _))))
          ((Err _)))
        (f64_table_free ftbl)
        (if flt_ok (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 105)))

        (let (w d1) (sha256_buf (read json_bytes)))
        (let (w wres) (fs_write_file_all_buf (read fpath) (read json_bytes)))
        (dbuf_free json_bytes)
        (let (w wok) (res_unit_is_ok wres))
        (if wok (then) (else (dbuf_free fpath) (return 93)))

        (let (1 rres) (fs_read_file_buf (read fpath)))
        (let (w rmok) (fs_remove_buf (read fpath)))
        (dbuf_free fpath)
        (if rmok (then) (else (res_buf_free rres) (return 94)))

        (match rres
          ((Err _) (return 95))
          ((Ok loaded)
            (let (w d2) (sha256_buf (read loaded)))
            (dbuf_free loaded)
            (let (w deq) (sha256_digest_eq d1 d2))
            (if deq
              (then (stdout_writeln_str "std_all_ok") (return sum))
              (else (return 96)))))))))
EOF
ALL_TMP_FILE="$OUT_DIR/std_all_report.json"
rm -f "$ALL_TMP_FILE"
REL_MAIN="$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$ALL_DIR/main.kn" "$ROOT")"
"$KERNC" build "$REL_MAIN" -o "$OUT_DIR/std_all.c"
compile_c "$OUT_DIR/std_all.c" "$OUT_DIR/std_all"
set +e
all_out="$(run_bin "$OUT_DIR/std_all" "$ALL_TMP_FILE")"
all_rc=$?
set -e
if [ "$all_rc" -ne 42 ] || [ "$all_out" != "std_all_ok" ] || [ -e "$ALL_TMP_FILE" ]; then
    echo "FAIL: std_all failed (rc=$all_rc, out=$all_out)" >&2
    exit 1
fi
echo "  [27/$TOTAL] ok: std_all_combined_and_diamond_import -> exit 42 (38 modules)"

# 28. std_negative_linear_safety
assert_fails std_neg_intmap \
"(import \"std/map.kn\")
(fn main (params) (ret U32) (body (let (1 m) (intmap_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_strmap \
"(import \"std/map.kn\")
(fn main (params) (ret U32) (body (let (1 m) (strmap_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_json \
"(import \"std/json.kn\")
(fn main (params) (ret U32) (body (let (1 d) (json_doc_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_sha256 \
"(import \"std/crypto.kn\")
(fn main (params) (ret U32) (body (let (1 st) (sha256_init)) (return 0)))" \
"is never consumed"

assert_fails std_neg_resbuf \
"(import \"std/str.kn\")
(fn main (params) (ret U32) (body (let (1 b) (buf_from_str \"abc\")) (let (1 r) (buf_slice (read b) 0 1)) (dbuf_free b) (return 0)))" \
"is never consumed"

assert_fails std_neg_resfile \
"(import \"std/fs.kn\")
(fn main (params) (ret U32) (body (let (1 r) (fs_open_read_str \"x.txt\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_resjson \
"(import \"std/json.kn\")
(fn main (params) (ret U32) (body (let (1 r) (json_parse_str \"1\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_raw_socket \
"(fn main (params) (ret U32) (body (let (1 s) (net_tcp_listen 2130706433 0)) (return 0)))" \
"is never consumed"

assert_fails std_neg_consume_socket \
"(fn main (params) (ret U32) (body (let (1 s) (net_tcp_listen 2130706433 0)) (consume s) (return 0)))" \
"cannot use consume on a Socket; use net_close"

assert_fails std_neg_ressock \
"(import \"std/net.kn\")
(fn main (params) (ret U32) (body (let (1 r) (tcp_listen_loopback 0)) (return 0)))" \
"is never consumed"

assert_fails std_neg_httpreq \
"(import \"std/http.kn\")
(fn main (params) (ret U32) (body (let (1 r) (http_req_new \"GET\" \"/\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_httpresp \
"(import \"std/http.kn\")
(fn main (params) (ret U32) (body (let (1 r) (http_resp_new 200)) (return 0)))" \
"is never consumed"

assert_fails std_neg_reshttpreq \
"(import \"std/http.kn\")
(fn main (params) (ret U32) (body (let (1 b) (buf_from_str \"bad\")) (let (1 r) (http_parse_request_buf (read b))) (dbuf_free b) (return 0)))" \
"is never consumed"

assert_fails std_neg_reshttpresp \
"(import \"std/http.kn\")
(fn main (params) (ret U32) (body (let (1 b) (buf_from_str \"bad\")) (let (1 r) (http_parse_response_buf (read b))) (dbuf_free b) (return 0)))" \
"is never consumed"
assert_fails std_neg_pager \
"(import \"std/pager.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 pr) (pager_open_str \"x.db\"))
    (match pr
      ((Err _) (return 0))
      ((Ok p) (return 0)))))" \
"is never consumed"

assert_fails std_neg_respager \
"(import \"std/pager.kn\")
(fn main (params) (ret U32) (body (let (1 r) (pager_open_str \"x.db\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_db \
"(import \"std/db.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 dr) (db_open_str \"x.db\"))
    (match dr
      ((Err _) (return 0))
      ((Ok d) (return 0)))))" \
"is never consumed"

assert_fails std_neg_resdb \
"(import \"std/db.kn\")
(fn main (params) (ret U32) (body (let (1 r) (db_open_str \"x.db\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_dbres \
"(import \"std/db.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 dr) (db_open_str \"x.db\"))
    (match dr
      ((Err _) (return 0))
      ((Ok db)
        (let (1 rr) (db_exec (inout db) \"CREATE TABLE t (x INT)\"))
        (db_close db)
        (match rr ((Err _) (return 0)) ((Ok res) (return 0)))))))" \
"is never consumed"

assert_fails std_neg_resdbres \
"(import \"std/db.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 dr) (db_open_str \"x.db\"))
    (match dr
      ((Err _) (return 0))
      ((Ok db)
        (let (1 rr) (db_exec (inout db) \"CREATE TABLE t (x INT)\"))
        (db_close db)
        (return 0)))))" \
"is never consumed"
assert_fails std_neg_sha512 \
"(import \"std/sha512.kn\")
(fn main (params) (ret U32) (body (let (1 st) (sha512_init)) (return 0)))" \
"is never consumed"

assert_fails std_neg_udp_socket \
"(fn main (params) (ret U32) (body (let (1 s) (net_udp_bind 2130706433 0)) (return 0)))" \
"is never consumed"

assert_fails std_neg_dns_msg \
"(import \"std/dns.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 pkt) (dbuf_new U8 32))
    (let (w _q) (dns_build_query_a 1 \"a.com\" (inout pkt)))
    (let (1 mr) (dns_parse_message (read pkt)))
    (dbuf_free pkt)
    (match mr ((Err _) (return 0)) ((Ok m) (return 0)))))" \
"is never consumed"

assert_fails std_neg_res_dns \
"(import \"std/dns.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 pkt) (dbuf_new U8 32))
    (let (1 mr) (dns_parse_message (read pkt)))
    (dbuf_free pkt)
    (return 0)))" \
"is never consumed"

assert_fails std_neg_res_tls_conn \
"(import \"std/tls.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 pk) (dbuf_new U8 32))
    (let (1 r) (tls_client_connect_ed25519 \"\" 0 \"\" 4865 (read pk)))
    (dbuf_free pk)
    (return 0)))" \
"is never consumed"

assert_fails std_neg_res_tls_cpend \
"(import \"std/tls.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 s) (net_tcp_listen 2130706433 0))
    (let (1 r) (tls_client_start s \"x\" 4865))
    (return 0)))" \
"is never consumed"

assert_fails std_neg_res_tls_spend \
"(import \"std/tls.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 s) (net_tcp_listen 2130706433 0))
    (let (1 sd) (dbuf_new U8 32))
    (let (1 r) (tls_server_respond s (read sd) 4865))
    (dbuf_free sd)
    (return 0)))" \
"is never consumed"

assert_fails std_neg_tls_conn_leak \
"(import \"std/tls.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 s) (net_tcp_listen 2130706433 0))
    (let (1 sk) (dbuf_new U8 16))
    (let (1 siv) (dbuf_new U8 12))
    (let (1 rk) (dbuf_new U8 16))
    (let (1 riv) (dbuf_new U8 12))
    (let (1 c) (TlsConn s 4865 sk siv rk riv 0 0 0 0 false))
    (return 0)))" \
"is never consumed"

# DynBuf of linear elements: copying accessors
# and bulk drops are rejected; only push/pop/take move elements.
assert_fails std_neg_dbuf_linear_get \
"(import \"std/net.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 v) (dbuf_new Socket 2))
    (let (1 s) (net_tcp_listen 2130706433 0))
    (dbuf_push v s)
    (let (1 t) (dbuf_get v 0))
    (net_close t)
    (dbuf_free v)
    (return 0)))" \
"would duplicate a linear element"

assert_fails std_neg_dbuf_linear_clear \
"(import \"std/net.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 v) (dbuf_new Socket 2))
    (let (1 s) (net_tcp_listen 2130706433 0))
    (dbuf_push v s)
    (dbuf_clear v)
    (dbuf_free v)
    (return 0)))" \
"would leak linear elements"

assert_fails std_neg_dbuf_linear_set \
"(import \"std/net.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 v) (dbuf_new Socket 2))
    (let (1 s) (net_tcp_listen 2130706433 0))
    (let (1 s2) (net_tcp_listen 2130706433 0))
    (dbuf_push v s)
    (dbuf_set v 0 s2)
    (let (1 t) (dbuf_pop v))
    (net_close t)
    (dbuf_free v)
    (return 0)))" \
"would leak the linear element"

assert_fails std_neg_dbuf_take_dropped \
"(import \"std/net.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 v) (dbuf_new Socket 2))
    (let (1 s) (net_tcp_listen 2130706433 0))
    (dbuf_push v s)
    (let (1 t) (dbuf_take v 0))
    (dbuf_free v)
    (return 0)))" \
"is never consumed"

assert_fails std_neg_dbuf_push_twice \
"(import \"std/net.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 v) (dbuf_new Socket 2))
    (let (1 s) (net_tcp_listen 2130706433 0))
    (dbuf_push v s)
    (dbuf_push v s)
    (let (1 t) (dbuf_pop v))
    (net_close t)
    (let (1 t2) (dbuf_pop v))
    (net_close t2)
    (dbuf_free v)
    (return 0)))" \
"inear"

assert_fails std_neg_poll_same_buffer \
"(fn main (params) (ret U32)
  (body
    (let (1 fds) (dbuf_new U32 2))
    (let (w n) (net_poll (read fds) (inout fds) 0))
    (dbuf_free fds)
    (return n)))" \
"borrowed as 'inout' while already borrowed"

assert_fails std_neg_pollset_dropped \
"(import \"std/net.kn\")
(fn main (params) (ret U32)
  (body
    (let (1 p) (poll_new))
    (let (w r) (poll_wait (inout p) 0))
    (return 0)))" \
"is never consumed"
assert_fails std_neg_wss_conn_leak \
"(import \"std/ws.kn\")
(fn drop_wss (params (1 c WssConn)) (ret U32) (body (return 0)))" \
"is never consumed"

assert_fails std_neg_f64_table_leak \
"(import \"std/float.kn\")
(fn main (params) (ret U32) (body (let (1 t) (f64_table_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_eventmux_leaked \
"(fn main (params) (ret U32) (body (let (1 m) (net_mux_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_eventmux_consume \
"(fn main (params) (ret U32) (body (let (1 m) (net_mux_new)) (consume m) (return 0)))" \
"cannot use consume on an EventMux; use net_mux_close"

assert_fails std_neg_eventloop_dropped \
"(import \"std/net.kn\")
(fn main (params) (ret U32) (body (let (1 r) (event_loop_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_httpconn_dropped \
"(import \"std/http.kn\")
(fn drop_hc (params (1 c HttpConn)) (ret U32) (body (return 0)))" \
"is never consumed"

assert_fails std_neg_httpclient_dropped \
"(import \"std/http.kn\")
(fn main (params) (ret U32) (body (let (1 c) (http_client_default)) (return 0)))" \
"is never consumed"


assert_fails std_neg_rsaprivkey_dropped \
"(import \"std/rsa.kn\")
(fn f (params (1 k RsaPrivKey)) (ret U32) (body (return 0)))" \
"is never consumed"

assert_fails std_neg_ecdsaprivkey_dropped \
"(import \"std/ecdsa.kn\")
(fn f (params (1 k EcdsaPrivKey)) (ret U32) (body (return 0)))" \
"is never consumed"

assert_fails std_neg_dnsresolver_dropped \
"(import \"std/dns.kn\")
(fn main (params) (ret U32) (body (let (1 r) (dns_resolver_new 1000 1)) (return 0)))" \
"is never consumed"

assert_fails std_neg_mimemsg_dropped \
"(import \"std/mime.kn\")
(fn f (params (1 m MimeMessage)) (ret U32) (body (return 0)))" \
"is never consumed"

assert_fails std_neg_psltable_dropped \
"(import \"std/dmarc.kn\")
(fn main (params) (ret U32) (body (let (1 t) (psl_table_new 4)) (return 0)))" \
"is never consumed"

assert_fails std_neg_smtpconn_dropped \
"(import \"std/smtp.kn\")
(fn f (params (1 c SmtpConn)) (ret U32) (body (return 0)))" \
"is never consumed"

assert_fails std_neg_tlssrvcfg_dropped \
"(import \"std/tls.kn\")
(fn main (params) (ret U32) (body (let (1 c) (tls_server_config_new)) (return 0)))" \
"is never consumed"

echo "  [28/$TOTAL] ok: std_negative_linear_safety (49/49 rejected)"

# 29. std_crypto_v2 (CSPRNG, hex, ct_eq, HKDF RFC 5869, PBKDF2 RFC 6070, ChaCha20 & Poly1305 & AEAD RFC 8439)
cat << 'EOF' > "$OUT_DIR/std_crypto_v2.kn"
(import "std/crypto.kn")

(fn buf_matches_hex (params (read got (DynBuf U8)) (w exp_hex Str)) (ret Bool)
  (body
    (let (1 enc) (dbuf_new U8 128))
    (crypto_hex_encode (read got) (inout enc))
    (let (w eq) (buf_eq_str (read enc) exp_hex))
    (dbuf_free enc)
    (return eq)))

(fn is_all_zero (params (read b (DynBuf U8))) (ret Bool)
  (body
    (let (w n) (dbuf_len b))
    (var i U32 0)
    (while true
      (let (w done) (ge32 i n))
      (if done (then (break)) (else))
      (let (w c) (dbuf_get b i))
      (let (w nz) (ne8 c 0))
      (if nz (then (return false)) (else))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (return true)))

(fn main (params) (ret U32)
  (body
    ; 1. Hex decode / encode + error cases
    (let (1 hbuf) (dbuf_new U8 16))
    (let (w hr1) (crypto_hex_decode_str "4a6169726f" (inout hbuf)))
    (let (w okh1) (res_unit_is_ok hr1))
    (let (w eqh1) (buf_eq_str (read hbuf) "Jairo"))
    (let (w bh1) (andb okh1 eqh1))
    (if bh1 (then) (else (dbuf_free hbuf) (return 91)))

    (let (1 hbad) (dbuf_new U8 8))
    (let (w hr_odd) (crypto_hex_decode_str "abc" (inout hbad)))
    (let (w hr_chr) (crypto_hex_decode_str "abzz" (inout hbad)))
    (let (w eo) (res_unit_err hr_odd))
    (let (w ec) (res_unit_err hr_chr))
    (let (w b_odd) (err_code_eq eo ErrInvalid))
    (let (w b_chr) (err_code_eq ec ErrInvalid))
    (let (w hbad_len) (dbuf_len hbad))
    (let (w b_emp) (eq32 hbad_len 0))
    (dbuf_free hbad)
    (let (w b12) (andb b_odd b_chr))
    (let (w b_all) (andb b12 b_emp))
    (if b_all (then) (else (dbuf_free hbuf) (return 92)))

    ; 2. crypto_ct_eq
    (let (1 hbuf2) (buf_clone (read hbuf)))
    (let (w cte1) (crypto_ct_eq (read hbuf) (read hbuf2)))
    (let (w old0) (dbuf_get hbuf2 0))
    (let (w u0) (u8_to_u32 old0))
    (let (w x0) (xor32 u0 1))
    (let (w x8) (u32_to_u8 x0))
    (dbuf_set hbuf2 0 x8)
    (let (w cte2_raw) (crypto_ct_eq (read hbuf) (read hbuf2)))
    (let (w cte2) (notb cte2_raw))
    (dbuf_push hbuf2 0)
    (let (w cte3_raw) (crypto_ct_eq (read hbuf) (read hbuf2)))
    (let (w cte3) (notb cte3_raw))
    (dbuf_free hbuf2)
    (dbuf_free hbuf)
    (let (w ct12) (andb cte1 cte2))
    (let (w ct_all) (andb ct12 cte3))
    (if ct_all (then) (else (return 93)))

    ; 3. CSPRNG (/dev/urandom)
    (let (1 r1) (dbuf_new U8 32))
    (let (1 r2) (dbuf_new U8 32))
    (let (w rr1) (crypto_random_bytes (inout r1) 32))
    (let (w rr2) (crypto_random_bytes (inout r2) 32))
    (let (w okr1) (res_unit_is_ok rr1))
    (let (w okr2) (res_unit_is_ok rr2))
    (let (w l1) (dbuf_len r1))
    (let (w l2) (dbuf_len r2))
    (let (w l1ok) (eq32 l1 32))
    (let (w l2ok) (eq32 l2 32))
    (let (w az1) (is_all_zero (read r1)))
    (let (w az2) (is_all_zero (read r2)))
    (let (w nz1) (notb az1))
    (let (w nz2) (notb az2))
    (let (w eqr) (crypto_ct_eq (read r1) (read r2)))
    (let (w diff) (notb eqr))
    (dbuf_free r2)
    (dbuf_free r1)
    (let (w rb1) (andb okr1 okr2))
    (let (w rb2) (andb l1ok l2ok))
    (let (w rb3) (andb nz1 nz2))
    (let (w rb12) (andb rb1 rb2))
    (let (w rb34) (andb rb3 diff))
    (let (w rb_all) (andb rb12 rb34))
    (if rb_all (then) (else (return 94)))

    ; 4. HKDF-SHA-256 RFC 5869 TC1
    (let (1 salt1) (dbuf_new U8 13))
    (let (1 ikm1) (dbuf_new U8 22))
    (let (1 info1) (dbuf_new U8 10))
    (let (w _) (crypto_hex_decode_str "000102030405060708090a0b0c" (inout salt1)))
    (let (w _2) (crypto_hex_decode_str "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b" (inout ikm1)))
    (let (w _3) (crypto_hex_decode_str "f0f1f2f3f4f5f6f7f8f9" (inout info1)))
    (let (w prk1) (hkdf_sha256_extract (read salt1) (read ikm1)))
    (let (1 prk1_hex) (dbuf_new U8 64))
    (sha256_digest_to_hex prk1 (inout prk1_hex))
    (let (w prk1_ok) (buf_eq_str (read prk1_hex) "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5"))
    (dbuf_free prk1_hex)
    (let (1 okm1) (dbuf_new U8 42))
    (let (w ex1) (hkdf_sha256_expand prk1 (read info1) 42 (inout okm1)))
    (let (w ex1_ok) (res_unit_is_ok ex1))
    (let (w okm1_ok) (buf_matches_hex (read okm1) "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"))
    ; Also verify overflow rejection (> 255*32)
    (let (w ex_big) (hkdf_sha256_expand prk1 (read info1) 8161 (inout okm1)))
    (let (w ex_be) (res_unit_err ex_big))
    (let (w ex_big_ok) (err_code_eq ex_be ErrInvalid))
    (dbuf_free okm1)
    (dbuf_free info1)
    (dbuf_free salt1)
    (let (w tc1_a) (andb prk1_ok ex1_ok))
    (let (w tc1_b) (andb okm1_ok ex_big_ok))
    (let (w tc1_all) (andb tc1_a tc1_b))
    (if tc1_all (then) (else (dbuf_free ikm1) (return 95)))

    ; HKDF-SHA-256 RFC 5869 TC3 (empty salt, empty info)
    (let (1 empty_b) (dbuf_new U8 0))
    (let (w prk3) (hkdf_sha256_extract (read empty_b) (read ikm1)))
    (dbuf_free ikm1)
    (let (1 prk3_hex) (dbuf_new U8 64))
    (sha256_digest_to_hex prk3 (inout prk3_hex))
    (let (w prk3_ok) (buf_eq_str (read prk3_hex) "19ef24a32c717b167f33a91d6f648bdf96596776afdb6377ac434c1c293ccb04"))
    (dbuf_free prk3_hex)
    (let (1 okm3) (dbuf_new U8 42))
    (let (w ex3) (hkdf_sha256_expand prk3 (read empty_b) 42 (inout okm3)))
    (dbuf_free empty_b)
    (let (w ex3_ok) (res_unit_is_ok ex3))
    (let (w okm3_ok) (buf_matches_hex (read okm3) "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"))
    (dbuf_free okm3)
    (let (w tc3_a) (andb prk3_ok ex3_ok))
    (let (w tc3_all) (andb tc3_a okm3_ok))
    (if tc3_all (then) (else (return 96)))

    ; 5. PBKDF2-HMAC-SHA256
    (let (1 pw) (buf_from_str "password"))
    (let (1 slt) (buf_from_str "salt"))
    (let (1 dk1) (dbuf_new U8 32))
    (let (1 dk2) (dbuf_new U8 32))
    (let (1 dk3) (dbuf_new U8 32))
    (let (w pbr0) (pbkdf2_hmac_sha256 (read pw) (read slt) 0 32 (inout dk1)))
    (let (w pb0e) (res_unit_err pbr0))
    (let (w pb0_ok) (err_code_eq pb0e ErrInvalid))
    (let (w pbr1) (pbkdf2_hmac_sha256 (read pw) (read slt) 1 32 (inout dk1)))
    (let (w pbr2) (pbkdf2_hmac_sha256 (read pw) (read slt) 2 32 (inout dk2)))
    (let (w pbr3) (pbkdf2_hmac_sha256 (read pw) (read slt) 4096 32 (inout dk3)))
    (dbuf_free slt)
    (dbuf_free pw)
    (let (w pd1) (buf_matches_hex (read dk1) "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"))
    (let (w pd2) (buf_matches_hex (read dk2) "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43"))
    (let (w pd3) (buf_matches_hex (read dk3) "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a"))
    (dbuf_free dk3)
    (dbuf_free dk2)
    (dbuf_free dk1)
    (let (1 pw2) (buf_from_str "passwordPASSWORDpassword"))
    (let (1 slt2) (buf_from_str "saltSALTsaltSALTsaltSALTsaltSALTsalt"))
    (let (1 dk4) (dbuf_new U8 40))
    (let (w pbr4) (pbkdf2_hmac_sha256 (read pw2) (read slt2) 4096 40 (inout dk4)))
    (dbuf_free slt2)
    (dbuf_free pw2)
    (let (w pd4) (buf_matches_hex (read dk4) "348c89dbcbd32b2f32d814b8116e84cf2b17347ebc1800181c4e2a1fb8dd53e1c635518c7dac47e9"))
    (dbuf_free dk4)
    (let (w okp1) (res_unit_is_ok pbr1))
    (let (w okp2) (res_unit_is_ok pbr2))
    (let (w okp3) (res_unit_is_ok pbr3))
    (let (w okp4) (res_unit_is_ok pbr4))
    (let (w pb_a) (andb pb0_ok okp1))
    (let (w pb_b) (andb okp2 okp3))
    (let (w pb_c) (andb okp4 pd1))
    (let (w pb_d) (andb pd2 pd3))
    (let (w pb12) (andb pb_a pb_b))
    (let (w pb34) (andb pb_c pb_d))
    (let (w pb14) (andb pb12 pb34))
    (let (w pb_all) (andb pb14 pd4))
    (if pb_all (then) (else (return 97)))

    ; 6. ChaCha20 RFC 8439 §2.3.2 & §2.4.2
    (let (1 cc_key) (dbuf_new U8 32))
    (var ci U32 0)
    (while true
      (let (w done) (ge32 ci 32))
      (if done (then (break)) (else))
      (let (w c8) (u32_to_u8 ci))
      (dbuf_push cc_key c8)
      (let (w ci2) (add32 ci 1))
      (assign ci ci2))
    (let (1 cc_n1) (dbuf_new U8 12))
    (let (w _) (crypto_hex_decode_str "000000090000004a00000000" (inout cc_n1)))
    (let (1 cc_b1) (dbuf_new U8 64))
    (let (w ccr1) (chacha20_block (read cc_key) 1 (read cc_n1) (inout cc_b1)))
    (dbuf_free cc_n1)
    (let (w ccb1_ok) (buf_matches_hex (read cc_b1) "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4ed2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e"))
    (dbuf_free cc_b1)
    (let (1 cc_n2) (dbuf_new U8 12))
    (let (w _2) (crypto_hex_decode_str "000000000000004a00000000" (inout cc_n2)))
    (let (1 cc_pt) (buf_from_str "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."))
    (let (1 cc_ct) (dbuf_new U8 128))
    (let (w ccr2) (chacha20_xor (read cc_key) 1 (read cc_n2) (read cc_pt) (inout cc_ct)))
    (dbuf_free cc_pt)
    (dbuf_free cc_n2)
    (dbuf_free cc_key)
    (let (w ccct_ok) (buf_matches_hex (read cc_ct) "6e2e359a2568f98041ba0728dd0d6981e97e7aec1d4360c20a27afccfd9fae0bf91b65c5524733ab8f593dabcd62b3571639d624e65152ab8f530c359f0861d807ca0dbf500d6a6156a38e088a22b65e52bc514d16ccf806818ce91ab77937365af90bbf74a35be6b40b8eedf2785e42874d"))
    (dbuf_free cc_ct)
    (let (w ccok1) (res_unit_is_ok ccr1))
    (let (w ccok2) (res_unit_is_ok ccr2))
    (let (w cc_12) (andb ccok1 ccok2))
    (let (w cc_34) (andb ccb1_ok ccct_ok))
    (let (w cc_all) (andb cc_12 cc_34))
    (if cc_all (then) (else (return 98)))

    ; 7. Poly1305 RFC 8439 §2.5.2 & worst-case 0xff stress
    (let (1 pk1) (dbuf_new U8 32))
    (let (w _) (crypto_hex_decode_str "85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b" (inout pk1)))
    (let (1 pm1) (buf_from_str "Cryptographic Forum Research Group"))
    (let (1 pt1) (dbuf_new U8 16))
    (let (w pr1) (poly1305_mac (read pk1) (read pm1) (inout pt1)))
    (dbuf_free pm1)
    (dbuf_free pk1)
    (let (w p1_ok) (buf_matches_hex (read pt1) "a8061dc1305136c6c22b8baf0c0127a9"))
    (dbuf_free pt1)
    (let (1 pk2) (dbuf_new U8 32))
    (let (1 pm2) (dbuf_new U8 64))
    (buf_push_repeat (inout pk2) 255 32)
    (buf_push_repeat (inout pm2) 255 64)
    (let (1 pt2) (dbuf_new U8 16))
    (let (w pr2) (poly1305_mac (read pk2) (read pm2) (inout pt2)))
    (dbuf_free pm2)
    (dbuf_free pk2)
    (let (w p2_ok) (buf_matches_hex (read pt2) "900fe32bc15fa8d7bca8efe4c7e37eb1"))
    (dbuf_free pt2)
    (let (w pok1) (res_unit_is_ok pr1))
    (let (w pok2) (res_unit_is_ok pr2))
    (let (w p_12) (andb pok1 pok2))
    (let (w p_34) (andb p1_ok p2_ok))
    (let (w p_all) (andb p_12 p_34))
    (if p_all (then) (else (return 99)))

    ; 8. AEAD_CHACHA20_POLY1305 RFC 8439 §2.8.2 + decrypt + tamper rejection
    (let (1 ak) (dbuf_new U8 32))
    (let (1 an) (dbuf_new U8 12))
    (let (1 aa) (dbuf_new U8 12))
    (let (w _) (crypto_hex_decode_str "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f" (inout ak)))
    (let (w _2) (crypto_hex_decode_str "070000004041424344454647" (inout an)))
    (let (w _3) (crypto_hex_decode_str "50515253c0c1c2c3c4c5c6c7" (inout aa)))
    (let (1 apt) (buf_from_str "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."))
    (let (1 act) (dbuf_new U8 128))
    (let (1 atag) (dbuf_new U8 16))
    (let (w aenc) (aead_chacha20_poly1305_encrypt (read ak) (read an) (read aa) (read apt) (inout act) (inout atag)))
    (let (w ct_ok) (buf_matches_hex (read act) "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116"))
    (let (w tg_ok) (buf_matches_hex (read atag) "1ae10b594f09e26a7e902ecbd0600691"))
    (let (1 apt_dec) (dbuf_new U8 128))
    (let (w adec) (aead_chacha20_poly1305_decrypt (read ak) (read an) (read aa) (read act) (read atag) (inout apt_dec)))
    (let (w dec_eq) (buf_eq (read apt_dec) (read apt)))
    (dbuf_free apt_dec)

    ; Tamper tag, ciphertext, and AAD -> must all return ErrInvalid and write 0 bytes
    (let (1 t_out) (dbuf_new U8 16))
    (let (1 bad_tag) (buf_clone (read atag)))
    (let (w bt0) (dbuf_get bad_tag 0))
    (let (w bt0u) (u8_to_u32 bt0))
    (let (w bt0x) (xor32 bt0u 1))
    (let (w bt0b) (u32_to_u8 bt0x))
    (dbuf_set bad_tag 0 bt0b)
    (let (w tr1) (aead_chacha20_poly1305_decrypt (read ak) (read an) (read aa) (read act) (read bad_tag) (inout t_out)))
    (dbuf_free bad_tag)

    (let (1 bad_ct) (buf_clone (read act)))
    (let (w bc0) (dbuf_get bad_ct 0))
    (let (w bc0u) (u8_to_u32 bc0))
    (let (w bc0x) (xor32 bc0u 1))
    (let (w bc0b) (u32_to_u8 bc0x))
    (dbuf_set bad_ct 0 bc0b)
    (let (w tr2) (aead_chacha20_poly1305_decrypt (read ak) (read an) (read aa) (read bad_ct) (read atag) (inout t_out)))
    (dbuf_free bad_ct)

    (let (1 bad_aa) (buf_clone (read aa)))
    (let (w ba0) (dbuf_get bad_aa 0))
    (let (w ba0u) (u8_to_u32 ba0))
    (let (w ba0x) (xor32 ba0u 1))
    (let (w ba0b) (u32_to_u8 ba0x))
    (dbuf_set bad_aa 0 ba0b)
    (let (w tr3) (aead_chacha20_poly1305_decrypt (read ak) (read an) (read bad_aa) (read act) (read atag) (inout t_out)))
    (dbuf_free bad_aa)

    (let (w tlen_out) (dbuf_len t_out))
    (let (w tout_0) (eq32 tlen_out 0))
    (dbuf_free t_out)
    (dbuf_free atag)
    (dbuf_free act)
    (dbuf_free apt)
    (dbuf_free aa)
    (dbuf_free an)
    (dbuf_free ak)

    (let (w aenc_ok) (res_unit_is_ok aenc))
    (let (w adec_ok) (res_unit_is_ok adec))
    (let (w a1) (andb aenc_ok adec_ok))
    (let (w a2) (andb ct_ok tg_ok))
    (let (w a3) (andb dec_eq tout_0))
    (let (w te1) (res_unit_err tr1))
    (let (w te2) (res_unit_err tr2))
    (let (w te3) (res_unit_err tr3))
    (let (w t1) (err_code_eq te1 ErrInvalid))
    (let (w t2) (err_code_eq te2 ErrInvalid))
    (let (w t3) (err_code_eq te3 ErrInvalid))
    (let (w a12) (andb a1 a2))
    (let (w t12) (andb t1 t2))
    (let (w a_t) (andb a3 t3))
    (let (w all1) (andb a12 t12))
    (let (w all2) (andb all1 a_t))
    (if all2 (then (return 42)) (else (return 100)))))
EOF
build_and_run std_crypto_v2 "$OUT_DIR/std_crypto_v2.kn" 42 0
echo "  [29/$TOTAL] ok: std_crypto_v2 -> exit 42 (CSPRNG, HKDF, PBKDF2, ChaCha20-Poly1305 verified)"

# 30. std_net_tcp (live 127.0.0.1:0 loopback)
cat << 'EOF' > "$OUT_DIR/std_net_tcp.kn"
(import "std/net.kn")

(fn main (params) (ret U32)
  (body
    ; Port 0 connect must fail cleanly
    (let (1 badc) (tcp_connect_str "127.0.0.1" 0))
    (match badc
      ((Ok s) (tcp_close s) (return 91))
      ((Err e)
        (let (w ok) (err_code_eq e ErrInvalid))
        (if ok (then) (else (return 92)))))

    (let (1 lr) (tcp_listen_loopback 0))
    (match lr
      ((Err _) (return 93))
      ((Ok listener)
        (let (w port) (tcp_local_port (read listener)))
        (let (w pok) (gt32 port 0))
        (if pok (then) (else (tcp_close listener) (return 94)))

        (let (1 cr) (tcp_connect_str "127.0.0.1" port))
        (match cr
          ((Err _) (tcp_close listener) (return 95))
          ((Ok cli)
            (let (1 ar) (tcp_accept (inout listener)))
            (match ar
              ((Err _) (tcp_close cli) (tcp_close listener) (return 96))
              ((Ok srv)
                (let (w sres) (tcp_send_str (inout cli) "hello_kernite"))
                (let (w sok) (res_unit_is_ok sres))
                (if sok (then) (else (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 97)))

                (let (1 reqb) (dbuf_new U8 32))
                (let (w rr) (tcp_recv_exact (inout srv) (inout reqb) 13))
                (let (w rok) (res_unit_is_ok rr))
                (let (w req_eq) (buf_eq_str (read reqb) "hello_kernite"))
                (dbuf_free reqb)
                (let (w rb) (andb rok req_eq))
                (if rb (then) (else (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 98)))

                (let (w sres2) (tcp_send_str (inout srv) "world_ack_2026"))
                (tcp_close srv)
                (let (w s2ok) (res_unit_is_ok sres2))
                (if s2ok (then) (else (tcp_close cli) (tcp_close listener) (return 99)))

                (let (1 rspb) (dbuf_new U8 32))
                (let (w rr2) (tcp_recv_all (inout cli) (inout rspb) 1024))
                (let (w r2ok) (res_unit_is_ok rr2))
                (let (w rsp_eq) (buf_eq_str (read rspb) "world_ack_2026"))
                (dbuf_free rspb)
                (tcp_close cli)
                (tcp_close listener)
                (let (w done_ok) (andb r2ok rsp_eq))
                (if done_ok (then (return 42)) (else (return 100)))))))))))
EOF
build_and_run std_net_tcp "$OUT_DIR/std_net_tcp.kn" 42 0
echo "  [30/$TOTAL] ok: std_net_tcp -> exit 42 (127.0.0.1:0 TCP round-trip verified)"

# 31. std_http (HTTP/1.1 parser/serializer/chunked + live 127.0.0.1:0 HTTP+JSON round-trip)
cat << 'EOF' > "$OUT_DIR/std_http.kn"
(import "std/http.kn")
(import "std/json.kn")

(fn test_http_unit (params) (ret U32)
  (body
    ; 1. Zero-header GET
    (let (1 raw0) (buf_from_str "GET / HTTP/1.1\r\n\r\n"))
    (let (1 pr0) (http_parse_request_buf (read raw0)))
    (dbuf_free raw0)
    (match pr0
      ((Err _) (return 101))
      ((Ok req)
        (let (w m_ok) (buf_eq_str (read (field req method)) "GET"))
        (let (w t_ok) (buf_eq_str (read (field req target)) "/"))
        (let (w v_ok) (buf_eq_str (read (field req version)) "HTTP/1.1"))
        (let (w blen) (dbuf_len (field req body)))
        (let (w b_ok) (eq32 blen 0))
        (http_req_free req)
        (let (w mt) (andb m_ok t_ok))
        (let (w vb) (andb v_ok b_ok))
        (let (w ok) (andb mt vb))
        (if ok (then) (else (return 102)))))

    ; 2. Chunked response + case-insensitive headers
    (let (1 rawc) (buf_from_str "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: Chunked\r\n\r\n4\r\nWiki\r\n5\r\npedia\r\nE\r\n in\r\n\r\nchunks.\r\n0\r\n\r\n"))
    (let (1 prc) (http_parse_response_buf (read rawc)))
    (dbuf_free rawc)
    (match prc
      ((Err _) (return 103))
      ((Ok resp)
        (let (w st) (get resp status))
        (let (w stok) (eq32 st 200))
        (let (1 ctv) (dbuf_new U8 32))
        (let (w has_ct) (http_headers_get_str (read (field resp headers)) "content-type" (inout ctv)))
        (let (w ct_eq) (buf_eq_str (read ctv) "text/plain"))
        (dbuf_free ctv)
        (let (w body_eq) (buf_eq_str (read (field resp body)) "Wikipedia in\r\n\r\nchunks."))
        (http_resp_free resp)
        (let (w a1) (andb stok has_ct))
        (let (w a2) (andb ct_eq body_eq))
        (let (w ok) (andb a1 a2))
        (if ok (then) (else (return 104)))))

    ; 3. Negative syntax rejections
    (let (1 bad1) (buf_from_str "GET / HTTP/1.1\r\n"))
    (let (1 bp1) (http_parse_request_buf (read bad1)))
    (dbuf_free bad1)
    (match bp1 ((Ok r) (http_req_free r) (return 105)) ((Err _)))

    (let (1 bad2) (buf_from_str "GET / HTTP/1.1\r\nBadHeader\r\n\r\n"))
    (let (1 bp2) (http_parse_request_buf (read bad2)))
    (dbuf_free bad2)
    (match bp2 ((Ok r) (http_req_free r) (return 106)) ((Err _)))

    (let (1 bad3) (buf_from_str "HTTP/1.1 999 Weird\r\n\r\n"))
    (let (1 bp3) (http_parse_response_buf (read bad3)))
    (dbuf_free bad3)
    (match bp3 ((Ok r) (http_resp_free r) (return 107)) ((Err _)))
    (return 0)))

(fn main (params) (ret U32)
  (body
    (let (w ures) (test_http_unit))
    (let (w ubad) (ne32 ures 0))
    (if ubad (then (return ures)) (else))

    ; Live loopback HTTP/1.1 + JSON round-trip (non-closed request followed by response)
    (let (1 lr) (tcp_listen_loopback 0))
    (match lr
      ((Err _) (return 110))
      ((Ok listener)
        (let (w port) (tcp_local_port (read listener)))
        (let (1 cr) (tcp_connect_str "127.0.0.1" port))
        (match cr
          ((Err _) (tcp_close listener) (return 111))
          ((Ok cli)
            (let (1 ar) (tcp_accept (inout listener)))
            (match ar
              ((Err _) (tcp_close cli) (tcp_close listener) (return 112))
              ((Ok srv)
                ; Client sends POST /api/sum with JSON body (keeping socket open!)
                (let (1 req) (http_req_new "POST" "/api/sum"))
                (http_req_add_header (inout req) "Host" "127.0.0.1")
                (http_req_add_header (inout req) "Content-Type" "application/json")
                (http_req_set_body_str (inout req) "{\"a\":19,\"b\":23}")
                (let (w sres) (http_send_request (inout cli) (read req)))
                (http_req_free req)
                (let (w sok) (res_unit_is_ok sres))
                (if sok (then) (else (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 113)))

                ; Server reads via Content-Length without EOF
                (let (1 rreq) (http_read_request (inout srv) 65536))
                (var sum_val U32 0)
                (match rreq
                  ((Err _) (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 114))
                  ((Ok sreq)
                    (let (w tok) (buf_eq_str (read (field sreq target)) "/api/sum"))
                    (let (1 jp) (json_parse_buf (read (field sreq body))))
                    (http_req_free sreq)
                    (if tok (then) (else (res_json_free jp) (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 115)))
                    (match jp
                      ((ErrJson _ _) (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 116))
                      ((OkJson doc)
                        (let (w root) (json_doc_root (read doc)))
                        (let (w oa) (json_obj_get_str (read doc) root "a"))
                        (let (w ob) (json_obj_get_str (read doc) root "b"))
                        (let (w ida) (opt_u32_unwrap_or oa 999))
                        (let (w idb) (opt_u32_unwrap_or ob 999))
                        (let (w ja) (json_as_u32 (read doc) ida))
                        (let (w jb) (json_as_u32 (read doc) idb))
                        (let (w va) (opt_u32_unwrap_or ja 0))
                        (let (w vb) (opt_u32_unwrap_or jb 0))
                        (json_doc_free doc)
                        (let (w sv) (add32 va vb))
                        (assign sum_val sv)))))

                ; Server builds JSON response & closes srv
                (let (1 rdoc) (json_doc_new))
                (let (w robj) (json_new_obj (inout rdoc)))
                (json_doc_set_root (inout rdoc) robj)
                (let (w jsum) (json_new_u32 (inout rdoc) sum_val))
                (let (w _) (json_obj_set_str (inout rdoc) robj "sum" jsum))
                (let (1 rjson) (dbuf_new U8 32))
                (json_to_buf (read rdoc) (inout rjson))
                (json_doc_free rdoc)

                (let (1 resp) (http_resp_new 200))
                (http_resp_add_header (inout resp) "Content-Type" "application/json")
                (http_resp_add_header (inout resp) "X-Server" "kernite-http")
                (http_resp_set_body_buf (inout resp) (read rjson))
                (dbuf_free rjson)
                (let (w srsp) (http_send_response (inout srv) (read resp)))
                (http_resp_free resp)
                (let (w srok) (res_unit_is_ok srsp))
                (if srok (then) (else (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 117)))

                ; Also verify streaming chunked request on a second message!
                ; Close srv and let client read response
                (tcp_close srv)

                (let (1 crsp) (http_read_response (inout cli) 65536))
                (var final_sum U32 0)
                (match crsp
                  ((Err _) (tcp_close cli) (tcp_close listener) (return 118))
                  ((Ok got_resp)
                    (let (w gst) (get got_resp status))
                    (let (w st_ok) (eq32 gst 200))
                    (let (1 xsv) (dbuf_new U8 16))
                    (let (w has_xs) (http_headers_get_str (read (field got_resp headers)) "x-server" (inout xsv)))
                    (let (w xs_eq) (buf_eq_str (read xsv) "kernite-http"))
                    (dbuf_free xsv)
                    (let (1 jp2) (json_parse_buf (read (field got_resp body))))
                    (http_resp_free got_resp)
                    (let (w h12) (andb st_ok has_xs))
                    (let (w h_ok) (andb h12 xs_eq))
                    (if h_ok (then) (else (res_json_free jp2) (tcp_close cli) (tcp_close listener) (return 119)))
                    (match jp2
                      ((ErrJson _ _) (tcp_close cli) (tcp_close listener) (return 120))
                      ((OkJson doc2)
                        (let (w rt2) (json_doc_root (read doc2)))
                        (let (w os2) (json_obj_get_str (read doc2) rt2 "sum"))
                        (let (w ids2) (opt_u32_unwrap_or os2 999))
                        (let (w js2) (json_as_u32 (read doc2) ids2))
                        (let (w fv) (opt_u32_unwrap_or js2 0))
                        (json_doc_free doc2)
                        (assign final_sum fv)))))
                (tcp_close cli)

                ; Second loopback connection: streaming chunked request -> http_read_request
                (let (1 cr2) (tcp_connect_str "127.0.0.1" port))
                (match cr2
                  ((Err _) (tcp_close listener) (return 121))
                  ((Ok cli2)
                    (let (1 ar2) (tcp_accept (inout listener)))
                    (match ar2
                      ((Err _) (tcp_close cli2) (tcp_close listener) (return 122))
                      ((Ok srv2)
                        (let (w sc2) (tcp_send_str (inout cli2) "PUT /chunk HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n1\r\n!\r\n0\r\n\r\n"))
                        (let (w sc2_ok) (res_unit_is_ok sc2))
                        (if sc2_ok (then) (else (tcp_close srv2) (tcp_close cli2) (tcp_close listener) (return 123)))
                        (let (1 ch_r) (http_read_request (inout srv2) 65536))
                        (tcp_close srv2)
                        (tcp_close cli2)
                        (tcp_close listener)
                        (match ch_r
                          ((Err _) (return 124))
                          ((Ok ch_req)
                            (let (w ch_ok) (buf_eq_str (read (field ch_req body)) "hello!"))
                            (http_req_free ch_req)
                            (if ch_ok (then (return final_sum)) (else (return 125)))))))))))))))))
EOF
build_and_run std_http "$OUT_DIR/std_http.kn" 42 0
echo "  [31/$TOTAL] ok: std_http -> exit 42 (HTTP/1.1 parser, chunked & live JSON round-trip verified)"

# 32. std_time
cat << 'EOF' > "$OUT_DIR/std_time.kn"
(import "std/time.kn")

(fn check_rt (params (w unix U32) (w exp_iso Str)) (ret Bool)
  (body
    (let (w dt) (time_from_unix_sec unix))
    (let (1 buf) (dbuf_new U8 32))
    (time_format_iso8601 dt (inout buf))
    (let (w eq_s) (buf_eq_str (read buf) exp_iso))
    (let (w pr) (time_parse_iso8601_buf (read buf)))
    (dbuf_free buf)
    (match pr
      ((Err _) (return false))
      ((Ok dt2)
        (let (w r2) (time_to_unix_sec dt2))
        (let (w rok) (res_u32_is_ok r2))
        (let (w u2) (res_u32_unwrap_or r2 99999))
        (let (w ueq) (eq32 u2 unix))
        (let (w a) (andb eq_s rok))
        (let (w b) (andb a ueq))
        (return b)))))

(fn main (params) (ret U32)
  (body
    (let (w ly1970) (time_is_leap_year 1970))
    (let (w l1970) (notb ly1970))
    (let (w l2000) (time_is_leap_year 2000))
    (let (w ly1900) (time_is_leap_year 1900))
    (let (w l1900) (notb ly1900))
    (let (w l2024) (time_is_leap_year 2024))
    (let (w ly2100) (time_is_leap_year 2100))
    (let (w l2100) (notb ly2100))
    (let (w la) (andb l1970 l2000))
    (let (w lb) (andb l1900 l2024))
    (let (w lc) (andb la lb))
    (let (w lall) (andb lc l2100))
    (if lall (then) (else (return 91)))

    (let (w rt1) (check_rt 0 "1970-01-01T00:00:00Z"))
    (let (w rt2) (check_rt 951827696 "2000-02-29T12:34:56Z"))
    (let (w rt3) (check_rt 1796661000 "2026-12-07T16:30:00Z"))
    (let (w rt4) (check_rt 4294967295 "2106-02-07T06:28:15Z"))
    (let (w r12) (andb rt1 rt2))
    (let (w r34) (andb rt3 rt4))
    (let (w rall) (andb r12 r34))
    (if rall (then) (else (return 92)))

    (let (w neg1) (time_parse_iso8601_str "2023-02-29T00:00:00Z"))
    (let (w neg2) (time_parse_iso8601_str "2106-02-07T06:28:16Z"))
    (let (w neg3) (time_parse_iso8601_str "2026/12/07T16:30:00Z"))
    (var n1_ok Bool false)
    (match neg1 ((Err e) (let (w eq) (err_code_eq e ErrInvalid)) (assign n1_ok eq)) (_))
    (var n2_ok Bool false)
    (match neg2 ((Err e) (let (w eq) (err_code_eq e ErrOverflow)) (assign n2_ok eq)) (_))
    (var n3_ok Bool false)
    (match neg3 ((Err e) (let (w eq) (err_code_eq e ErrSyntax)) (assign n3_ok eq)) (_))
    (let (w n12) (andb n1_ok n2_ok))
    (let (w nall) (andb n12 n3_ok))
    (if nall (then) (else (return 93)))

    (let (w now_u) (time_unix_sec))
    (let (w m0) (time_mono_ms))
    (let (w m1) (time_mono_ms))
    (let (w el) (time_elapsed_ms m0 m1))
    (let (w big_el) (time_elapsed_ms 1000 5000000000))
    (let (w u_ok) (gt32 now_u 1700000000))
    (let (w e_ok) (andb (le64 el 5000) (eq64 big_el 4999999000)))
    (let (w all_t) (andb u_ok e_ok))
    (if all_t (then (return 42)) (else (return 94)))))
EOF
build_and_run std_time "$OUT_DIR/std_time.kn" 42 0
if ! grep -Fq "static inline uint64_t kn_time_mono_ms(void)" "$OUT_DIR/std_time.c"; then
    echo "FAIL: std_time: expected 64-bit kn_time_mono_ms" >&2
    exit 1
fi
echo "  [32/$TOTAL] ok: std_time -> exit 42 (64-bit monotonic clock, leap years, ISO-8601 & U32 bounds verified)"

# 33. std_pager_wal (4KB pages, CRC32, WAL rollback, crash recovery, checkpoint)
cat << 'EOF' > "$OUT_DIR/std_pager_wal.kn"
(import "std/pager.kn")
(import "std/fs.kn")
(import "std/io.kn")

(fn make_pattern_page (params (w seed U32) (inout pg (DynBuf U8))) (ret Unit)
  (body
    (dbuf_clear pg)
    (var i U32 0)
    (while true
      (let (w done) (ge32 i 4096))
      (if done (then (break)) (else))
      (let (w m1) (mul32 i 13))
      (let (w m2) (add32 m1 seed))
      (let (w b) (u32_to_u8 m2))
      (dbuf_push pg b)
      (let (w i2) (add32 i 1))
      (assign i i2))))

(fn verify_pattern_page (params (read pg (DynBuf U8)) (w seed U32)) (ret Bool)
  (body
    (let (w n) (dbuf_len pg))
    (let (w bad) (ne32 n 4096))
    (if bad (then (return false)) (else))
    (var i U32 0)
    (while true
      (let (w done) (ge32 i 4096))
      (if done (then (break)) (else))
      (let (w m1) (mul32 i 13))
      (let (w m2) (add32 m1 seed))
      (let (w exp) (u32_to_u8 m2))
      (let (w got) (dbuf_get pg i))
      (let (w neq) (ne8 got exp))
      (if neq (then (return false)) (else))
      (let (w i2) (add32 i 1))
      (assign i i2))
    (return true)))

(fn main (params) (ret U32)
  (body
    ; 1. IEEE 802.3 CRC32 standard test vector
    (let (1 ctest) (buf_from_str "123456789"))
    (let (w crc) (crc32_buf (read ctest)))
    (dbuf_free ctest)
    (let (w crc_ok) (eq32 crc 3421780262))
    (if crc_ok (then) (else (return 91)))

    (let (w argc) (cli_argc))
    (let (w aok) (ge32 argc 2))
    (if aok (then) (else (return 92)))
    (let (1 parg) (cli_arg 1))
    (match parg
      ((Err _) (return 93))
      ((Ok db_path)
        (let (1 wal_path) (buf_clone (read db_path)))
        (buf_push_str (inout wal_path) "-wal")
        (let (w _1) (fs_remove_buf (read db_path)))
        (let (w _2) (fs_remove_buf (read wal_path)))

        ; Phase 1: open fresh DB, alloc 3 user pages (1..3), write & commit tx 1, test rollback tx 2, commit tx 3
        (let (1 pr1) (pager_open_buf (read db_path)))
        (match pr1
          ((Err _) (dbuf_free wal_path) (dbuf_free db_path) (return 94))
          ((Ok p)
            (let (w b1) (pager_begin_tx (inout p)))
            (let (w a1) (pager_alloc_page (inout p)))
            (let (w a2) (pager_alloc_page (inout p)))
            (let (w a3) (pager_alloc_page (inout p)))
            (let (w p1) (res_u32_unwrap_or a1 0))
            (let (w p2) (res_u32_unwrap_or a2 0))
            (let (w p3) (res_u32_unwrap_or a3 0))
            (let (1 pg) (dbuf_new U8 4096))
            (make_pattern_page 17 (inout pg)) (let (w w1) (pager_write_page (inout p) p1 (read pg)))
            (make_pattern_page 53 (inout pg)) (let (w w2) (pager_write_page (inout p) p2 (read pg)))
            (make_pattern_page 91 (inout pg)) (let (w w3) (pager_write_page (inout p) p3 (read pg)))
            (let (w sm1) (pager_set_meta (inout p) 10 20 30))
            (let (w cm1) (pager_commit_tx (inout p)))
            (let (w rb_prep) (pager_begin_tx (inout p)))
            (make_pattern_page 222 (inout pg)) (let (w w_rb) (pager_write_page (inout p) p1 (read pg)))
            (let (w a_rb) (pager_alloc_page (inout p)))
            (let (w _mrb) (pager_set_meta (inout p) 999 999 999))
            (let (w rb1) (pager_rollback_tx (inout p)))
            (let (w r_after_rb) (pager_read_page (inout p) p1 (inout pg)))
            (let (w rb_data_ok) (verify_pattern_page (read pg) 17))
            (let (w m0_rb) (pager_meta0 (read p)))
            (let (w rb_meta_ok) (eq32 m0_rb 10))
            ; Commit tx 3 overwriting p2 and updating meta
            (let (w b3) (pager_begin_tx (inout p)))
            (make_pattern_page 144 (inout pg)) (let (w w3b) (pager_write_page (inout p) p2 (read pg)))
            (let (w sm3) (pager_set_meta (inout p) 77 88 99))
            (let (w cm3) (pager_commit_tx (inout p)))
            (dbuf_free pg)
            (pager_close p)
            (let (w b1_ok) (res_unit_is_ok b1))
            (let (w cm1_ok) (res_unit_is_ok cm1))
            (let (w rb1_ok) (res_unit_is_ok rb1))
            (let (w cm3_ok) (res_unit_is_ok cm3))
            (let (w w1_ok) (res_unit_is_ok w1))
            (let (w w2_ok) (res_unit_is_ok w2))
            (let (w w3_ok) (res_unit_is_ok w3))
            (let (w sm1_ok) (res_unit_is_ok sm1))
            (let (w w_rb_ok) (res_unit_is_ok w_rb))
            (let (w a_rb_ok) (res_u32_is_ok a_rb))
            (let (w mrb_ok) (res_unit_is_ok _mrb))
            (let (w rar_ok) (res_unit_is_ok r_after_rb))
            (let (w rbp_ok) (res_unit_is_ok rb_prep))
            (let (w b3_ok) (res_unit_is_ok b3))
            (let (w w3b_ok) (res_unit_is_ok w3b))
            (let (w sm3_ok) (res_unit_is_ok sm3))
            (let (w f1) (andb b1_ok cm1_ok))
            (let (w f2) (andb rb1_ok rb_data_ok))
            (let (w f3) (andb rb_meta_ok cm3_ok))
            (let (w f4) (andb w1_ok w2_ok))
            (let (w f5) (andb w3_ok sm1_ok))
            (let (w f6) (andb w_rb_ok a_rb_ok))
            (let (w f7) (andb mrb_ok rar_ok))
            (let (w f8) (andb rbp_ok b3_ok))
            (let (w f9) (andb w3b_ok sm3_ok))
            (let (w f12) (andb f1 f2))
            (let (w f34) (andb f3 f4))
            (let (w f56) (andb f5 f6))
            (let (w f78) (andb f7 f8))
            (let (w f14) (andb f12 f34))
            (let (w f58) (andb f56 f78))
            (let (w f18) (andb f14 f58))
            (let (w fall) (andb f18 f9))
            (if fall (then) (else (dbuf_free wal_path) (dbuf_free db_path) (return 95)))))

        ; Phase 2: Append 100 garbage bytes to WAL to simulate torn crash tail, reopen and verify WAL recovery
        (let (1 torn) (dbuf_new U8 100))
        (buf_push_repeat (inout torn) 171 100)
        (let (w app) (fs_append_file_buf (read wal_path) (read torn)))
        (dbuf_free torn)
        (let (w app_ok) (res_unit_is_ok app))
        (if app_ok (then) (else (dbuf_free wal_path) (dbuf_free db_path) (return 96)))

        (let (1 pr2) (pager_open_buf (read db_path)))
        (match pr2
          ((Err _) (dbuf_free wal_path) (dbuf_free db_path) (return 97))
          ((Ok p2h)
            (let (1 pg) (dbuf_new U8 4096))
            (let (w rr1) (pager_read_page (inout p2h) 1 (inout pg)))
            (let (w ok1) (verify_pattern_page (read pg) 17))
            (let (w rr2) (pager_read_page (inout p2h) 2 (inout pg)))
            (let (w ok2) (verify_pattern_page (read pg) 144))
            (let (w rr3) (pager_read_page (inout p2h) 3 (inout pg)))
            (let (w ok3) (verify_pattern_page (read pg) 91))
            (dbuf_free pg)
            (let (w pc) (pager_page_count (read p2h)))
            (let (w m0) (pager_meta0 (read p2h)))
            (let (w m1) (pager_meta1 (read p2h)))
            (let (w m2) (pager_meta2 (read p2h)))
            (let (w chk) (pager_checkpoint (inout p2h)))
            (let (w wfc) (pager_wal_frames (read p2h)))
            (pager_close p2h)
            (let (w bok12) (andb ok1 ok2))
            (let (w bok) (andb bok12 ok3))
            (let (w rr1_ok) (res_unit_is_ok rr1))
            (let (w rr2_ok) (res_unit_is_ok rr2))
            (let (w rr3_ok) (res_unit_is_ok rr3))
            (let (w rr12) (andb rr1_ok rr2_ok))
            (let (w rrok) (andb rr12 rr3_ok))
            (let (w pc_ok) (eq32 pc 4))
            (let (w m0_ok) (eq32 m0 77))
            (let (w m1_ok) (eq32 m1 88))
            (let (w m2_ok) (eq32 m2 99))
            (let (w m01) (andb pc_ok m0_ok))
            (let (w m23) (andb m1_ok m2_ok))
            (let (w mok) (andb m01 m23))
            (let (w chk_ok) (res_unit_is_ok chk))
            (let (w wfc_ok) (eq32 wfc 0))
            (let (w cok) (andb chk_ok wfc_ok))
            (let (w br_ok) (andb bok rrok))
            (let (w mc_ok) (andb mok cok))
            (let (w r_all) (andb br_ok mc_ok))
            (if r_all (then) (else (dbuf_free wal_path) (dbuf_free db_path) (return 98)))))

        ; Phase 3: Remove WAL file completely; reopen main DB and verify checkpoint persisted all data
        (let (w _rw) (fs_remove_buf (read wal_path)))
        (let (1 pr3) (pager_open_buf (read db_path)))
        (var p3_ok Bool false)
        (match pr3
          ((Err _) (assign p3_ok false))
          ((Ok p3h)
            (let (1 pg) (dbuf_new U8 4096))
            (let (w r2) (pager_read_page (inout p3h) 2 (inout pg)))
            (let (w ok2) (verify_pattern_page (read pg) 144))
            (dbuf_free pg)
            (let (w m2) (pager_meta2 (read p3h)))
            (pager_close p3h)
            (let (w r2_ok) (res_unit_is_ok r2))
            (let (w m2_ok) (eq32 m2 99))
            (let (w om2) (andb ok2 m2_ok))
            (let (w both) (andb r2_ok om2))
            (assign p3_ok both)))
        (let (w _rd1) (fs_remove_buf (read db_path)))
        (let (w _rd2) (fs_remove_buf (read wal_path)))
        (dbuf_free wal_path)
        (dbuf_free db_path)
        (if p3_ok (then (return 42)) (else (return 99)))))))
EOF
PAGER_TMP_DB="$OUT_DIR/test_pager.db"
rm -f "$PAGER_TMP_DB" "${PAGER_TMP_DB}-wal"
"$KERNC" build "$OUT_DIR/std_pager_wal.kn" -o "$OUT_DIR/std_pager_wal.c"
compile_c "$OUT_DIR/std_pager_wal.c" "$OUT_DIR/std_pager_wal"
set +e
run_bin "$OUT_DIR/std_pager_wal" "$PAGER_TMP_DB"
pager_rc=$?
set -e
if [ "$pager_rc" -ne 42 ]; then
    echo "FAIL: std_pager_wal returned $pager_rc, expected 42" >&2
    exit 1
fi
echo "  [33/$TOTAL] ok: std_pager_wal -> exit 42 (4KB pages, CRC32, rollback, crash recovery & checkpoint verified)"

# 34. std_db_sql (KV + DDL/DML SQL + transactions + crash recovery)
cat << 'EOF' > "$OUT_DIR/std_db_sql.kn"
(import "std/db.kn")
(import "std/fs.kn")
(import "std/io.kn")

(fn exec_ok (params (inout db Db) (w sql Str) (w exp_aff U32)) (ret Bool)
  (body
    (let (1 r) (db_exec (inout db) sql))
    (match r
      ((Err _) (return false))
      ((Ok res)
        (let (w aff) (db_result_rows_affected (read res)))
        (db_result_free res)
        (let (w ok) (eq32 aff exp_aff))
        (return ok)))))

(fn exec_err (params (inout db Db) (w sql Str) (w exp ErrCode)) (ret Bool)
  (body
    (let (1 r) (db_exec (inout db) sql))
    (match r
      ((Ok res) (db_result_free res) (return false))
      ((Err e) (let (w eq) (err_code_eq e exp)) (return eq)))))

(fn main (params) (ret U32)
  (body
    (let (w argc) (cli_argc))
    (let (w aok) (ge32 argc 2))
    (if aok (then) (else (return 90)))
    (let (1 parg) (cli_arg 1))
    (match parg
      ((Err _) (return 91))
      ((Ok db_path)
        (let (1 wal_path) (buf_clone (read db_path)))
        (buf_push_str (inout wal_path) "-wal")
        (let (w _1) (fs_remove_buf (read db_path)))
        (let (w _2) (fs_remove_buf (read wal_path)))

        (let (1 dr) (db_open_buf (read db_path)))
        (match dr
          ((Err _) (dbuf_free wal_path) (dbuf_free db_path) (return 92))
          ((Ok db)
            ; 1. Persistent KV store
            (let (w kp1) (db_kv_put_str (inout db) "cfg:mode" "strict"))
            (let (w kp2) (db_kv_put_str (inout db) "cfg:ver" "3"))
            (let (w kp3) (db_kv_put_str (inout db) "cfg:mode" "verified"))
            (let (1 kvv) (dbuf_new U8 32))
            (let (w kg1) (db_kv_get_str (inout db) "cfg:mode" (inout kvv)))
            (let (w kv_eq) (buf_eq_str (read kvv) "verified"))
            (dbuf_free kvv)
            (let (w kd1) (db_kv_delete_str (inout db) "cfg:ver"))
            (let (w kc1) (db_kv_count (inout db)))
            (let (w kp1_ok) (res_unit_is_ok kp1))
            (let (w kp2_ok) (res_unit_is_ok kp2))
            (let (w kp3_ok) (res_unit_is_ok kp3))
            (let (w kg1_ok) (res_bool_unwrap_or kg1 false))
            (let (w kd1_ok) (res_bool_unwrap_or kd1 false))
            (let (w kc1_v) (res_u32_unwrap_or kc1 99))
            (let (w kc1_ok) (eq32 kc1_v 1))
            (let (w k12) (andb kp1_ok kp2_ok))
            (let (w k3g) (andb kp3_ok kg1_ok))
            (let (w kvd) (andb kv_eq kd1_ok))
            (let (w k123) (andb k12 k3g))
            (let (w kvdc) (andb kvd kc1_ok))
            (let (w kv_ok) (andb k123 kvdc))
            (if kv_ok (then) (else (db_close db) (dbuf_free wal_path) (dbuf_free db_path) (return 93)))

            ; 2. SQL CREATE TABLE + INSERT + PK enforcement + escaped quotes + negative INT + NULL
            (let (w s1) (exec_ok (inout db) "CREATE TABLE users (id INT PRIMARY KEY, name TEXT, score INT, active BOOL)" 0))
            (let (w s2) (exec_ok (inout db) "INSERT INTO users VALUES (1, 'Alice', 50, TRUE), (2, 'Bob', 20, TRUE), (3, 'O''Connor', -10, TRUE), (4, 'NullScore', NULL, FALSE)" 4))
            (let (w s3) (exec_err (inout db) "INSERT INTO users VALUES (2, 'Dup', 1, TRUE)" ErrInvalid))
            (let (w s23) (andb s2 s3))
            (let (w dml_ok) (andb s1 s23))
            (if dml_ok (then) (else (db_close db) (dbuf_free wal_path) (dbuf_free db_path) (return 94)))

            ; 3. SELECT with WHERE (OR/AND/parens/negative/NULL) + ORDER BY DESC + LIMIT + OFFSET
            (let (1 qr1) (db_exec (inout db) "SELECT id, name, score FROM users WHERE active = TRUE AND (score >= 10 OR name = 'O''Connor') ORDER BY score DESC LIMIT 2 OFFSET 1"))
            (var q1_ok Bool false)
            (match qr1
              ((Err _) (assign q1_ok false))
              ((Ok res)
                (let (w nr) (db_result_row_count (read res)))
                (let (w nc) (db_result_col_count (read res)))
                ; Sorted DESC matched: id=1 (50), id=2 (20), id=3 (-10). LIMIT 2 OFFSET 1 => row0=id 2 (Bob,20), row1=id 3 (O'Connor,-10)
                (let (w o_id0) (db_result_cell_u32 (read res) 0 0))
                (let (w id0) (opt_u32_unwrap_or o_id0 0))
                (let (w o_id1) (db_result_cell_u32 (read res) 1 0))
                (let (w id1) (opt_u32_unwrap_or o_id1 0))
                (let (1 nb) (dbuf_new U8 32))
                (let (w _gn) (db_result_cell_text_push (read res) 1 1 (inout nb)))
                (let (w nm_ok) (buf_eq_str (read nb) "O'Connor"))
                (dbuf_free nb)
                (let (w sc_o) (db_result_cell_sint (read res) 1 2))
                (let (w z0) (sint_zero))
                (let (w sc_v) (opt_sint_unwrap_or sc_o z0))
                (let (w neg10) (sint_neg 10))
                (let (w sc_ok) (sint_eq sc_v neg10))
                (db_result_free res)
                (let (w nr_ok) (eq32 nr 2))
                (let (w nc_ok) (eq32 nc 3))
                (let (w r_ok) (andb nr_ok nc_ok))
                (let (w id0_ok) (eq32 id0 2))
                (let (w id1_ok) (eq32 id1 3))
                (let (w ids_ok) (andb id0_ok id1_ok))
                (let (w ri_ok) (andb r_ok ids_ok))
                (let (w ns_ok) (andb nm_ok sc_ok))
                (let (w q1_v) (andb ri_ok ns_ok))
                (assign q1_ok q1_v)))
            (if q1_ok (then) (else (db_close db) (dbuf_free wal_path) (dbuf_free db_path) (return 95)))

            ; 4. IS NULL and COUNT(*)
            (let (1 qr2) (db_exec (inout db) "SELECT name FROM users WHERE score IS NULL"))
            (var q2_ok Bool false)
            (match qr2
              ((Err _) (assign q2_ok false))
              ((Ok res)
                (let (w nr) (db_result_row_count (read res)))
                (let (1 nb) (dbuf_new U8 16))
                (let (w _g) (db_result_cell_text_push (read res) 0 0 (inout nb)))
                (let (w neq) (buf_eq_str (read nb) "NullScore"))
                (dbuf_free nb)
                (db_result_free res)
                (let (w nr_ok) (eq32 nr 1))
                (let (w q2_v) (andb nr_ok neq))
                (assign q2_ok q2_v)))
            (let (1 qr3) (db_exec (inout db) "SELECT COUNT(*) FROM users WHERE score IS NOT NULL"))
            (var q3_ok Bool false)
            (match qr3
              ((Err _) (assign q3_ok false))
              ((Ok res)
                (let (w o_cnt) (db_result_cell_u32 (read res) 0 0))
                (let (w cnt) (opt_u32_unwrap_or o_cnt 0))
                (db_result_free res)
                (let (w c_ok) (eq32 cnt 3))
                (assign q3_ok c_ok)))
            (let (w q23_ok) (andb q2_ok q3_ok))
            (if q23_ok (then) (else (db_close db) (dbuf_free wal_path) (dbuf_free db_path) (return 96)))

            ; 5. UPDATE & DELETE
            (let (w u1) (exec_ok (inout db) "UPDATE users SET score = 99 WHERE id = 2" 1))
            (let (w d1) (exec_ok (inout db) "DELETE FROM users WHERE id = 4" 1))
            (let (w ud_ok) (andb u1 d1))
            (if ud_ok (then) (else (db_close db) (dbuf_free wal_path) (dbuf_free db_path) (return 97)))

            ; 6. Explicit transaction ROLLBACK reverts DML + DDL
            (let (w tx1) (exec_ok (inout db) "BEGIN" 0))
            (let (w tx2) (exec_ok (inout db) "CREATE TABLE temp_tbl (x INT)" 0))
            (let (w tx3) (exec_ok (inout db) "INSERT INTO users VALUES (99, 'Temp', 1, FALSE)" 1))
            (let (w tx4) (exec_ok (inout db) "ROLLBACK" 0))
            (let (w chk_temp) (exec_err (inout db) "SELECT * FROM temp_tbl" ErrNotFound))
            (let (w tx12) (andb tx1 tx2))
            (let (w tx4c) (andb tx4 chk_temp))
            (let (w tx34) (andb tx3 tx4c))
            (let (w tx_ok) (andb tx12 tx34))
            (if tx_ok (then) (else (db_close db) (dbuf_free wal_path) (dbuf_free db_path) (return 98)))

            ; 7. Explicit transaction COMMIT + new table + CHECKPOINT
            (let (w c1) (exec_ok (inout db) "BEGIN TRANSACTION" 0))
            (let (w c2) (exec_ok (inout db) "CREATE TABLE items (id INT PRIMARY KEY, label TEXT)" 0))
            (let (w c3) (exec_ok (inout db) "INSERT INTO items VALUES (10, 'widget')" 1))
            (let (w c4) (exec_ok (inout db) "COMMIT" 0))
            (let (w c5) (exec_ok (inout db) "CHECKPOINT" 0))
            (db_close db)
            (let (w c12) (andb c1 c2))
            (let (w c45) (andb c4 c5))
            (let (w c345) (andb c3 c45))
            (let (w cm_ok) (andb c12 c345))
            (if cm_ok (then) (else (dbuf_free wal_path) (dbuf_free db_path) (return 99)))))

        ; 8. Append torn crash bytes to WAL, reopen DB, verify full persistence across SQL & KV + DROP TABLE
        (let (1 torn) (dbuf_new U8 64))
        (buf_push_repeat (inout torn) 204 64)
        (let (w ap) (fs_append_file_buf (read wal_path) (read torn)))
        (dbuf_free torn)
        (let (w ap_ok) (res_unit_is_ok ap))
        (if ap_ok (then) (else (dbuf_free wal_path) (dbuf_free db_path) (return 100)))

        (let (1 dr2) (db_open_buf (read db_path)))
        (var reopen_ok Bool false)
        (match dr2
          ((Err _) (assign reopen_ok false))
          ((Ok db2)
            (let (1 kvv2) (dbuf_new U8 16))
            (let (w kg2) (db_kv_get_str (inout db2) "cfg:mode" (inout kvv2)))
            (let (w kveq2) (buf_eq_str (read kvv2) "verified"))
            (dbuf_free kvv2)
            (let (1 qf1) (db_exec (inout db2) "SELECT score FROM users WHERE id = 2"))
            (var s2_ok Bool false)
            (match qf1
              ((Err _) (assign s2_ok false))
              ((Ok res)
                (let (w ov) (db_result_cell_u32 (read res) 0 0))
                (let (w v) (opt_u32_unwrap_or ov 0))
                (db_result_free res)
                (let (w v_ok) (eq32 v 99))
                (assign s2_ok v_ok)))
            (let (1 qf2) (db_exec (inout db2) "SELECT COUNT(*) FROM users"))
            (var cnt_ok Bool false)
            (match qf2
              ((Err _) (assign cnt_ok false))
              ((Ok res)
                (let (w oc) (db_result_cell_u32 (read res) 0 0))
                (let (w c) (opt_u32_unwrap_or oc 0))
                (db_result_free res)
                (let (w c_ok) (eq32 c 3))
                (assign cnt_ok c_ok)))
            (let (1 qf3) (db_exec (inout db2) "SELECT label FROM items WHERE id = 10"))
            (var it_ok Bool false)
            (match qf3
              ((Err _) (assign it_ok false))
              ((Ok res)
                (let (1 lb) (dbuf_new U8 16))
                (let (w _g) (db_result_cell_text_push (read res) 0 0 (inout lb)))
                (let (w leq) (buf_eq_str (read lb) "widget"))
                (dbuf_free lb)
                (db_result_free res)
                (assign it_ok leq)))
            (let (w drp1) (exec_ok (inout db2) "DROP TABLE items" 0))
            (let (w drp2) (exec_err (inout db2) "SELECT * FROM items" ErrNotFound))
            (db_close db2)
            (let (w kg2_ok) (res_bool_unwrap_or kg2 false))
            (let (w a1) (andb kg2_ok kveq2))
            (let (w a2) (andb s2_ok cnt_ok))
            (let (w drp12) (andb drp1 drp2))
            (let (w a3) (andb it_ok drp12))
            (let (w a23) (andb a2 a3))
            (let (w a123) (andb a1 a23))
            (assign reopen_ok a123)))
        (let (w _f1) (fs_remove_buf (read db_path)))
        (let (w _f2) (fs_remove_buf (read wal_path)))
        (dbuf_free wal_path)
        (dbuf_free db_path)
        (if reopen_ok (then (return 42)) (else (return 101)))))))
EOF
DB_TMP_FILE="$OUT_DIR/test_sql.db"
rm -f "$DB_TMP_FILE" "${DB_TMP_FILE}-wal"
"$KERNC" build "$OUT_DIR/std_db_sql.kn" -o "$OUT_DIR/std_db_sql.c"
compile_c "$OUT_DIR/std_db_sql.c" "$OUT_DIR/std_db_sql"
set +e
run_bin "$OUT_DIR/std_db_sql" "$DB_TMP_FILE"
db_rc=$?
set -e
if [ "$db_rc" -ne 42 ]; then
    echo "FAIL: std_db_sql returned $db_rc, expected 42" >&2
    exit 1
fi
echo "  [34/$TOTAL] ok: std_db_sql -> exit 42 (KV + SQL + WAL transactions + crash recovery verified)"

# 35. std_sha512 (FIPS 180-4 SHA-512 & SHA-384 + HMAC-SHA-512/384; pure ISO C99)
cat << 'EOF' > "$OUT_DIR/std_sha512.kn"
(import "std/sha512.kn")

(fn main (params) (ret U32)
  (body
    (let (w d0) (sha512_str ""))
    (let (1 h0) (dbuf_new U8 128))
    (sha512_digest_to_hex d0 (inout h0))
    (let (w ok0) (buf_eq_str (read h0) "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e"))
    (dbuf_free h0)

    (let (w d1) (sha512_str "abc"))
    (let (1 h1) (dbuf_new U8 128))
    (sha512_digest_to_hex d1 (inout h1))
    (let (w ok1) (buf_eq_str (read h1) "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"))
    (dbuf_free h1)

    (let (w d2) (sha512_str "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"))
    (let (1 h2) (dbuf_new U8 128))
    (sha512_digest_to_hex d2 (inout h2))
    (let (w ok2) (buf_eq_str (read h2) "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909"))
    (dbuf_free h2)

    (let (1 st) (sha512_init))
    (sha512_update_str (inout st) "ab")
    (sha512_update_byte (inout st) 'c')
    (let (w ds) (sha512_final st))
    (let (w ok_str) (sha512_digest_eq ds d1))

    (let (w e0) (sha384_str ""))
    (let (1 g0) (dbuf_new U8 96))
    (sha384_digest_to_hex e0 (inout g0))
    (let (w ok3) (buf_eq_str (read g0) "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b"))
    (dbuf_free g0)

    (let (w e1) (sha384_str "abc"))
    (let (1 g1) (dbuf_new U8 96))
    (sha384_digest_to_hex e1 (inout g1))
    (let (w ok4) (buf_eq_str (read g1) "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7"))
    (dbuf_free g1)

    (let (w e2) (sha384_str "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"))
    (let (1 g2) (dbuf_new U8 96))
    (sha384_digest_to_hex e2 (inout g2))
    (let (w ok5) (buf_eq_str (read g2) "09330c33f71147e83d192fc782cd1b4753111b173b3b05d22fa08086e3b0f712fcc7c71a557e2db966c3e9fa91746039"))
    (dbuf_free g2)

    (let (w hm5) (hmac_sha512_str "Jefe" "what do ya want for nothing?"))
    (let (1 hh5) (dbuf_new U8 128))
    (sha512_digest_to_hex hm5 (inout hh5))
    (let (w ok6) (buf_eq_str (read hh5) "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737"))
    (dbuf_free hh5)

    (let (w hm3) (hmac_sha384_str "Jefe" "what do ya want for nothing?"))
    (let (1 hh3) (dbuf_new U8 96))
    (sha384_digest_to_hex hm3 (inout hh3))
    (let (w ok7) (buf_eq_str (read hh3) "af45d2e376484031617f78d2b58a6b1b9c7ef464f5a01b47e42ec3736322445e8e2240ca5e69e2c78b3239ecfab21649"))
    (dbuf_free hh3)

    (let (w a1) (andb ok0 ok1)) (let (w a2) (andb ok2 ok_str))
    (let (w a3) (andb ok3 ok4)) (let (w a4) (andb ok5 ok6))
    (let (w b1) (andb a1 a2)) (let (w b2) (andb a3 a4))
    (let (w b12) (andb b1 b2))
    (let (w all) (andb b12 ok7))
    (if all (then (return 42)) (else (return 1)))))
EOF
build_and_run std_sha512 "$OUT_DIR/std_sha512.kn" 42 0
if grep -qE '_POSIX_C_SOURCE|stdio\.h' "$OUT_DIR/std_sha512.c"; then
    echo "FAIL: std_sha512.c emitted POSIX or stdio headers unexpectedly" >&2
    exit 1
fi
echo "  [35/$TOTAL] ok: std_sha512 -> exit 42 (FIPS 180-4 SHA-512/384 & RFC 4231 HMAC verified)"

# 36. std_aes_gcm (FIPS 197 AES-128/256 & NIST SP 800-38D AES-GCM; pure ISO C99)
cat << 'EOF' > "$OUT_DIR/std_aes_gcm.kn"
(import "std/aes.kn")

(fn t_hex_dec (params (w hex Str) (inout out (DynBuf U8))) (ret Unit)
  (body
    (dbuf_clear out)
    (let (w n) (str_len hex))
    (var i U32 0)
    (while true
      (let (w done) (ge32 i n))
      (if done (then (break)) (else))
      (let (w c0) (str_get hex i))
      (let (w i1) (add32 i 1))
      (let (w c1) (str_get hex i1))
      (let (w o0) (byte_hex_val c0))
      (let (w o1) (byte_hex_val c1))
      (let (w v0) (opt_u8_unwrap_or o0 0))
      (let (w v1) (opt_u8_unwrap_or o1 0))
      (let (w u0) (u8_to_u32 v0))
      (let (w u1) (u8_to_u32 v1))
      (let (w hi) (shl32 u0 4))
      (let (w v) (or32 hi u1))
      (let (w b) (u32_to_u8 v))
      (dbuf_push out b)
      (let (w i2) (add32 i 2))
      (assign i i2))))

(fn t_hex_eq (params (read b (DynBuf U8)) (w exp Str)) (ret Bool)
  (body
    (let (1 hx) (dbuf_new U8 128))
    (let (w n) (dbuf_len b))
    (var i U32 0)
    (while true
      (let (w done) (ge32 i n))
      (if done (then (break)) (else))
      (let (w ch) (dbuf_get b i))
      (buf_push_hex_u8 (inout hx) ch)
      (let (w i2) (add32 i 1))
      (assign i i2))
    (let (w eq) (buf_eq_str (read hx) exp))
    (dbuf_free hx)
    (return eq)))

(fn main (params) (ret U32)
  (body
    (let (1 k128) (dbuf_new U8 16)) (let (1 pt1) (dbuf_new U8 16))
    (let (1 ct1) (dbuf_new U8 16))  (let (1 dec1) (dbuf_new U8 16))
    (t_hex_dec "2b7e151628aed2a6abf7158809cf4f3c" (inout k128))
    (t_hex_dec "3243f6a8885a308d313198a2e0370734" (inout pt1))
    (let (w r1e) (aes128_encrypt_block (read k128) (read pt1) (inout ct1)))
    (let (w r1d) (aes128_decrypt_block (read k128) (read ct1) (inout dec1)))
    (let (w ok1e) (t_hex_eq (read ct1) "3925841d02dc09fbdc118597196a0b32"))
    (let (w ok1d) (buf_eq (read dec1) (read pt1)))
    (let (w ok1er) (res_unit_is_ok r1e)) (let (w ok1dr) (res_unit_is_ok r1d))
    (let (w ok1_r) (andb ok1er ok1dr))
    (let (w ok1_a) (andb ok1e ok1d))
    (let (w ok_f128) (andb ok1_r ok1_a))
    (dbuf_free dec1) (dbuf_free ct1) (dbuf_free pt1) (dbuf_free k128)
    (if ok_f128 (then) (else (return 91)))

    (let (1 k256) (dbuf_new U8 32)) (let (1 pt2) (dbuf_new U8 16))
    (let (1 ct2) (dbuf_new U8 16))  (let (1 dec2) (dbuf_new U8 16))
    (t_hex_dec "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f" (inout k256))
    (t_hex_dec "00112233445566778899aabbccddeeff" (inout pt2))
    (let (w r2e) (aes256_encrypt_block (read k256) (read pt2) (inout ct2)))
    (let (w r2d) (aes256_decrypt_block (read k256) (read ct2) (inout dec2)))
    (let (w ok2e) (t_hex_eq (read ct2) "8ea2b7ca516745bfeafc49904b496089"))
    (let (w ok2d) (buf_eq (read dec2) (read pt2)))
    (let (w ok2er) (res_unit_is_ok r2e)) (let (w ok2dr) (res_unit_is_ok r2d))
    (let (w ok2_r) (andb ok2er ok2dr))
    (let (w ok2_a) (andb ok2e ok2d))
    (let (w ok_f256) (andb ok2_r ok2_a))
    (dbuf_free dec2) (dbuf_free ct2) (dbuf_free pt2) (dbuf_free k256)
    (if ok_f256 (then) (else (return 92)))

    (let (1 zk16) (dbuf_new U8 16)) (buf_push_repeat (inout zk16) 0 16)
    (let (1 ziv) (dbuf_new U8 12))  (buf_push_repeat (inout ziv) 0 12)
    (let (1 ebuf) (dbuf_new U8 0))
    (let (1 gct1) (dbuf_new U8 16)) (let (1 gtg1) (dbuf_new U8 16))
    (let (w gr1) (aes128_gcm_encrypt (read zk16) (read ziv) (read ebuf) (read ebuf) (inout gct1) (inout gtg1)))
    (let (w gr1_ok) (res_unit_is_ok gr1))
    (let (w tg1_ok) (t_hex_eq (read gtg1) "58e2fccefa7e3061367f1d57a4e7455a"))
    (let (w ok_tc1) (andb gr1_ok tg1_ok))
    (dbuf_free gtg1) (dbuf_free gct1)

    (let (1 gct2) (dbuf_new U8 16)) (let (1 gtg2) (dbuf_new U8 16))
    (let (w gr2) (aes128_gcm_encrypt (read zk16) (read ziv) (read ebuf) (read zk16) (inout gct2) (inout gtg2)))
    (let (w ok2c) (t_hex_eq (read gct2) "0388dace60b6a392f328c2b971b2fe78"))
    (let (w ok2t) (t_hex_eq (read gtg2) "ab6e47d42cec13bdf53a67b21257bddf"))
    (let (w ok2r) (res_unit_is_ok gr2))
    (let (w ok2ct) (andb ok2c ok2t))
    (let (w ok_tc2) (andb ok2r ok2ct))
    (dbuf_free gtg2) (dbuf_free gct2) (dbuf_free ebuf) (dbuf_free ziv) (dbuf_free zk16)
    (let (w ok_12) (andb ok_tc1 ok_tc2))
    (if ok_12 (then) (else (return 93)))

    (let (1 gk4) (dbuf_new U8 16))  (let (1 giv) (dbuf_new U8 12))
    (let (1 gaad) (dbuf_new U8 20)) (let (1 gpt) (dbuf_new U8 60))
    (let (1 gct4) (dbuf_new U8 60)) (let (1 gtg4) (dbuf_new U8 16)) (let (1 gdc4) (dbuf_new U8 60))
    (t_hex_dec "feffe9928665731c6d6a8f9467308308" (inout gk4))
    (t_hex_dec "cafebabefacedbaddecaf888" (inout giv))
    (t_hex_dec "feedfacedeadbeeffeedfacedeadbeefabaddad2" (inout gaad))
    (t_hex_dec "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39" (inout gpt))
    (let (w er4) (aes128_gcm_encrypt (read gk4) (read giv) (read gaad) (read gpt) (inout gct4) (inout gtg4)))
    (let (w dr4) (aes128_gcm_decrypt (read gk4) (read giv) (read gaad) (read gct4) (read gtg4) (inout gdc4)))
    (let (w ok4c) (t_hex_eq (read gct4) "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091"))
    (let (w ok4t) (t_hex_eq (read gtg4) "5bc94fbc3221a5db94fae95ae7121a47"))
    (let (w ok4p) (buf_eq (read gdc4) (read gpt)))
    (let (w tb0) (dbuf_get gtg4 0))
    (let (w tu0) (u8_to_u32 tb0)) (let (w tx0) (xor32 tu0 1)) (let (w tb1) (u32_to_u8 tx0))
    (dbuf_set gtg4 0 tb1)
    (let (w dr_bad) (aes128_gcm_decrypt (read gk4) (read giv) (read gaad) (read gct4) (read gtg4) (inout gdc4)))
    (let (w dr_bad_ok) (res_unit_is_ok dr_bad))
    (let (w bad_rej) (notb dr_bad_ok))
    (let (w gdcl) (dbuf_len gdc4))
    (let (w gdc_z) (eq32 gdcl 0))
    (dbuf_free gdc4) (dbuf_free gtg4) (dbuf_free gct4) (dbuf_free gk4)

    (let (1 gk16) (dbuf_new U8 32)) (let (1 gct16) (dbuf_new U8 60))
    (let (1 gtg16) (dbuf_new U8 16)) (let (1 gdc16) (dbuf_new U8 60))
    (t_hex_dec "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308" (inout gk16))
    (let (w er16) (aes256_gcm_encrypt (read gk16) (read giv) (read gaad) (read gpt) (inout gct16) (inout gtg16)))
    (let (w dr16) (aes256_gcm_decrypt (read gk16) (read giv) (read gaad) (read gct16) (read gtg16) (inout gdc16)))
    (let (w ok16c) (t_hex_eq (read gct16) "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662"))
    (let (w ok16t) (t_hex_eq (read gtg16) "76fc6ece0f4e1768cddf8853bb2d551b"))
    (let (w ok16p) (buf_eq (read gdc16) (read gpt)))
    (dbuf_free gdc16) (dbuf_free gtg16) (dbuf_free gct16) (dbuf_free gk16)
    (dbuf_free gpt) (dbuf_free gaad) (dbuf_free giv)

    (let (w er4o) (res_unit_is_ok er4)) (let (w dr4o) (res_unit_is_ok dr4))
    (let (w o4a) (andb er4o dr4o))
    (let (w o4b) (andb ok4c ok4t))
    (let (w o4c) (andb ok4p bad_rej))
    (let (w er16o) (res_unit_is_ok er16)) (let (w dr16o) (res_unit_is_ok dr16))
    (let (w o16a) (andb er16o dr16o))
    (let (w o16b) (andb ok16c ok16t))
    (let (w o16c) (andb ok16p gdc_z))
    (let (w p1) (andb o4a o4b)) (let (w p2) (andb o4c o16a)) (let (w p3) (andb o16b o16c))
    (let (w p12) (andb p1 p2))
    (let (w all) (andb p12 p3))
    (if all (then (return 42)) (else (return 94)))))
EOF
build_and_run std_aes_gcm "$OUT_DIR/std_aes_gcm.kn" 42 0
if grep -qE '_POSIX_C_SOURCE|stdio\.h' "$OUT_DIR/std_aes_gcm.c"; then
    echo "FAIL: std_aes_gcm.c emitted POSIX or stdio headers unexpectedly" >&2
    exit 1
fi
echo "  [36/$TOTAL] ok: std_aes_gcm -> exit 42 (FIPS 197 AES-128/256 & NIST SP 800-38D GCM verified)"

# 37. std_curve25519 (RFC 7748 X25519 + RFC 8032 Ed25519; pure ISO C99)
cat << 'EOF' > "$OUT_DIR/std_curve25519.kn"
(import "std/curve25519.kn")

(fn c_hex_dec (params (w hex Str) (inout out (DynBuf U8))) (ret Unit)
  (body
    (dbuf_clear out)
    (let (w n) (str_len hex))
    (var i U32 0)
    (while true
      (let (w done) (ge32 i n))
      (if done (then (break)) (else))
      (let (w c0) (str_get hex i))
      (let (w i1) (add32 i 1))
      (let (w c1) (str_get hex i1))
      (let (w o0) (byte_hex_val c0))
      (let (w o1) (byte_hex_val c1))
      (let (w v0) (opt_u8_unwrap_or o0 0))
      (let (w v1) (opt_u8_unwrap_or o1 0))
      (let (w u0) (u8_to_u32 v0))
      (let (w u1) (u8_to_u32 v1))
      (let (w hi) (shl32 u0 4))
      (let (w v) (or32 hi u1))
      (let (w b) (u32_to_u8 v))
      (dbuf_push out b)
      (let (w i2) (add32 i 2))
      (assign i i2))))

(fn c_hex_eq (params (read b (DynBuf U8)) (w exp Str)) (ret Bool)
  (body
    (let (1 hx) (dbuf_new U8 128))
    (let (w n) (dbuf_len b))
    (var i U32 0)
    (while true
      (let (w done) (ge32 i n))
      (if done (then (break)) (else))
      (let (w ch) (dbuf_get b i))
      (buf_push_hex_u8 (inout hx) ch)
      (let (w i2) (add32 i 1))
      (assign i i2))
    (let (w eq) (buf_eq_str (read hx) exp))
    (dbuf_free hx)
    (return eq)))

(fn main (params) (ret U32)
  (body
    (let (1 sk1) (dbuf_new U8 32)) (let (1 pk1) (dbuf_new U8 32)) (let (1 out1) (dbuf_new U8 32))
    (c_hex_dec "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4" (inout sk1))
    (c_hex_dec "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c" (inout pk1))
    (let (w rx1) (x25519 (read sk1) (read pk1) (inout out1)))
    (let (w rx1_o) (res_unit_is_ok rx1))
    (let (w out1_o) (c_hex_eq (read out1) "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552"))
    (let (w ok_tv1) (andb rx1_o out1_o))
    (dbuf_free out1) (dbuf_free pk1) (dbuf_free sk1)
    (if ok_tv1 (then) (else (return 91)))

    (let (1 ask) (dbuf_new U8 32)) (let (1 bsk) (dbuf_new U8 32))
    (let (1 apub) (dbuf_new U8 32)) (let (1 bpub) (dbuf_new U8 32))
    (let (1 sh_a) (dbuf_new U8 32)) (let (1 sh_b) (dbuf_new U8 32))
    (c_hex_dec "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a" (inout ask))
    (c_hex_dec "5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb" (inout bsk))
    (let (w ra) (x25519_base (read ask) (inout apub)))
    (let (w rb) (x25519_base (read bsk) (inout bpub)))
    (let (w rsa) (x25519 (read ask) (read bpub) (inout sh_a)))
    (let (w rsb) (x25519 (read bsk) (read apub) (inout sh_b)))
    (let (w ok_ap) (c_hex_eq (read apub) "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"))
    (let (w ok_bp) (c_hex_eq (read bpub) "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"))
    (let (w ok_sh) (c_hex_eq (read sh_a) "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"))
    (let (w ok_eq) (buf_eq (read sh_a) (read sh_b)))
    (let (1 z32) (dbuf_new U8 32)) (buf_push_repeat (inout z32) 0 32)
    (let (w z1) (x25519_is_zero (read z32)))
    (let (w shz) (x25519_is_zero (read sh_a)))
    (let (w nz1) (notb shz))
    (dbuf_free z32) (dbuf_free sh_b) (dbuf_free sh_a) (dbuf_free bpub) (dbuf_free apub) (dbuf_free bsk) (dbuf_free ask)
    (let (w rao) (res_unit_is_ok ra)) (let (w rbo) (res_unit_is_ok rb))
    (let (w rsao) (res_unit_is_ok rsa)) (let (w rsbo) (res_unit_is_ok rsb))
    (let (w rab) (andb rao rbo)) (let (w rsab) (andb rsao rsbo)) (let (w r_all) (andb rab rsab))
    (let (w oab) (andb ok_ap ok_bp)) (let (w oseq) (andb ok_sh ok_eq)) (let (w ozz) (andb z1 nz1))
    (let (w o1) (andb oab oseq)) (let (w o2) (andb o1 ozz)) (let (w dh_ok) (andb r_all o2))
    (if dh_ok (then) (else (return 92)))

    (let (1 lk) (dbuf_new U8 32)) (let (1 lu) (dbuf_new U8 32)) (let (1 lout) (dbuf_new U8 32))
    (dbuf_push lk 9) (buf_push_repeat (inout lk) 0 31)
    (buf_push_buf (inout lu) (read lk))
    (var iter U32 0)
    (while true
      (let (w done) (ge32 iter 1000))
      (if done (then (break)) (else))
      (let (w _xr) (x25519 (read lk) (read lu) (inout lout)))
      (dbuf_clear lu) (buf_push_buf (inout lu) (read lk))
      (dbuf_clear lk) (buf_push_buf (inout lk) (read lout))
      (let (w it2) (add32 iter 1))
      (assign iter it2))
    (let (w ok_1k) (c_hex_eq (read lk) "684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51"))
    (dbuf_free lout) (dbuf_free lu) (dbuf_free lk)
    (if ok_1k (then) (else (return 93)))

    (let (1 sd1) (dbuf_new U8 32)) (let (1 m1) (dbuf_new U8 0))
    (let (1 ep1) (dbuf_new U8 32)) (let (1 sg1) (dbuf_new U8 64))
    (c_hex_dec "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60" (inout sd1))
    (let (w _p1) (ed25519_public_key (read sd1) (inout ep1)))
    (let (w _s1) (ed25519_sign (read sd1) (read m1) (inout sg1)))
    (let (w _v1) (ed25519_verify (read ep1) (read m1) (read sg1)))
    (let (w ep1o) (c_hex_eq (read ep1) "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"))
    (let (w sg1o) (c_hex_eq (read sg1) "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"))
    (let (w v1o) (res_bool_unwrap_or _v1 false))
    (let (w e1a) (andb sg1o v1o))
    (let (w ok_e1) (andb ep1o e1a))

    (let (1 m_bad) (dbuf_new U8 1)) (dbuf_push m_bad 1)
    (let (w rvn1) (ed25519_verify (read ep1) (read m_bad) (read sg1)))
    (let (w vn1u) (res_bool_unwrap_or rvn1 true))
    (let (w vn1) (notb vn1u))
    (dbuf_free m_bad)
    (let (w ssb) (dbuf_get sg1 10))
    (let (w ssu) (u8_to_u32 ssb)) (let (w ssx) (xor32 ssu 1)) (let (w ssn) (u32_to_u8 ssx))
    (dbuf_set sg1 10 ssn)
    (let (w rvn2) (ed25519_verify (read ep1) (read m1) (read sg1)))
    (let (w vn2u) (res_bool_unwrap_or rvn2 true))
    (let (w vn2) (notb vn2u))
    (let (1 l32) (dbuf_new U8 32))
    (c_hex_dec "edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010" (inout l32))
    (var si U32 0)
    (while true
      (let (w sdone) (ge32 si 32))
      (if sdone (then (break)) (else))
      (let (w sidx) (add32 32 si))
      (let (w lb) (dbuf_get l32 si))
      (dbuf_set sg1 sidx lb)
      (let (w si2) (add32 si 1))
      (assign si si2))
    (let (w rvn3) (ed25519_verify (read ep1) (read m1) (read sg1)))
    (let (w vn3u) (res_bool_unwrap_or rvn3 true))
    (let (w vn3) (notb vn3u))
    (c_hex_dec "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f" (inout l32))
    (let (w rvn4) (ed25519_verify (read l32) (read m1) (read sg1)))
    (let (w vn4u) (res_bool_unwrap_or rvn4 true))
    (let (w vn4) (notb vn4u))
    (dbuf_free l32)
    (dbuf_free sg1) (dbuf_free ep1) (dbuf_free m1) (dbuf_free sd1)

    (let (1 sd2) (dbuf_new U8 32)) (let (1 m2) (dbuf_new U8 1)) (dbuf_push m2 114)
    (let (1 ep2) (dbuf_new U8 32)) (let (1 sg2) (dbuf_new U8 64))
    (c_hex_dec "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb" (inout sd2))
    (let (w _p2) (ed25519_public_key (read sd2) (inout ep2)))
    (let (w _s2) (ed25519_sign (read sd2) (read m2) (inout sg2)))
    (let (w _v2) (ed25519_verify (read ep2) (read m2) (read sg2)))
    (let (w ep2o) (c_hex_eq (read ep2) "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"))
    (let (w sg2o) (c_hex_eq (read sg2) "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"))
    (let (w v2o) (res_bool_unwrap_or _v2 false))
    (let (w e2a) (andb sg2o v2o))
    (let (w ok_e2) (andb ep2o e2a))
    (dbuf_free sg2) (dbuf_free ep2) (dbuf_free m2) (dbuf_free sd2)

    (let (1 sd3) (dbuf_new U8 32)) (let (1 m3) (dbuf_new U8 2)) (c_hex_dec "af82" (inout m3))
    (let (1 ep3) (dbuf_new U8 32)) (let (1 sg3) (dbuf_new U8 64))
    (c_hex_dec "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7" (inout sd3))
    (let (w _p3) (ed25519_public_key (read sd3) (inout ep3)))
    (let (w _s3) (ed25519_sign (read sd3) (read m3) (inout sg3)))
    (let (w _v3) (ed25519_verify (read ep3) (read m3) (read sg3)))
    (let (w ep3o) (c_hex_eq (read ep3) "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025"))
    (let (w sg3o) (c_hex_eq (read sg3) "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"))
    (let (w v3o) (res_bool_unwrap_or _v3 false))
    (let (w e3a) (andb sg3o v3o))
    (let (w ok_e3) (andb ep3o e3a))
    (dbuf_free sg3) (dbuf_free ep3) (dbuf_free m3) (dbuf_free sd3)

    (let (w e12) (andb ok_e1 ok_e2))
    (let (w vn12) (andb vn1 vn2)) (let (w vn34) (andb vn3 vn4))
    (let (w vna) (andb vn12 vn34))
    (let (w ed3v) (andb ok_e3 vna))
    (let (w all_ed) (andb e12 ed3v))
    (if all_ed (then (return 42)) (else (return 94)))))
EOF
build_and_run std_curve25519 "$OUT_DIR/std_curve25519.kn" 42 0
if grep -qE '_POSIX_C_SOURCE|stdio\.h' "$OUT_DIR/std_curve25519.c"; then
    echo "FAIL: std_curve25519.c emitted POSIX or stdio headers unexpectedly" >&2
    exit 1
fi
echo "  [37/$TOTAL] ok: std_curve25519 -> exit 42 (RFC 7748 X25519 & RFC 8032 Ed25519 verified)"

# 38. std_net_udp_dns (RFC 1035 wire compression, loop rejection, live loopback UDP + timeout)
cat << 'EOF' > "$OUT_DIR/std_net_udp_dns.kn"
(import "std/dns.kn")

(fn main (params) (ret U32)
  (body
    (let (1 lpkt) (dbuf_new U8 18))
    (dns_push_be16 (inout lpkt) 1) (dns_push_be16 (inout lpkt) 33152)
    (dns_push_be16 (inout lpkt) 1) (dns_push_be16 (inout lpkt) 0)
    (dns_push_be16 (inout lpkt) 0) (dns_push_be16 (inout lpkt) 0)
    (dbuf_push lpkt 192) (dbuf_push lpkt 12)
    (dns_push_be16 (inout lpkt) 1) (dns_push_be16 (inout lpkt) 1)
    (let (1 lparsed) (dns_parse_message (read lpkt)))
    (dbuf_free lpkt)
    (var loop_rej Bool false)
    (match lparsed
      ((Ok m) (dns_msg_free m) (assign loop_rej false))
      ((Err _) (assign loop_rej true)))
    (if loop_rej (then) (else (return 91)))

    (let (1 sr_res) (udp_bind_loopback 0))
    (let (1 cl_res) (udp_bind_loopback 0))
    (match sr_res
      ((Err _) (res_socket_free cl_res) (return 92))
      ((Ok srv)
        (match cl_res
          ((Err _) (udp_close srv) (return 93))
          ((Ok cli)
            (let (w srv_port) (udp_local_port (read srv)))
            (let (w lo_ip) (net_ipv4_loopback))
            (let (w _ts) (net_set_timeout_ms (inout srv) 1000))
            (let (w _tc) (net_set_timeout_ms (inout cli) 1000))
            (let (1 qpkt) (dbuf_new U8 64))
            (let (w _qb) (dns_build_query_a 4660 "api.kernite.local" (inout qpkt)))
            (let (w _qs) (udp_send_to (inout cli) lo_ip srv_port (read qpkt)))
            (dbuf_free qpkt)

            (let (1 rcv_q) (dbuf_new U8 128))
            (let (1 qmeta) (dbuf_new U32 2))
            (let (w qrr) (udp_recv_from (inout srv) (inout rcv_q) 512 (inout qmeta)))
            (var srv_ok Bool false)
            (let (w qrr_ok) (res_u32_is_ok qrr))
            (let (w qml) (dbuf_len qmeta))
            (let (w qml_ok) (eq32 qml 2))
            (let (w qp_go) (andb qrr_ok qml_ok))
            (if qp_go
              (then
                (let (w from_ip) (dbuf_get qmeta 0))
                (let (w from_port) (dbuf_get qmeta 1))
                (let (1 qp_res) (dns_parse_message (read rcv_q)))
                (match qp_res
                  ((Err _) (assign srv_ok false))
                  ((Ok qmsg)
                    (let (w qh) (dns_msg_header (read qmsg)))
                    (let (w qid) (get qh id))
                    (let (1 qnb) (dbuf_new U8 32))
                    (let (w _qn) (dns_msg_question_name_push (read qmsg) 0 (inout qnb)))
                    (let (w name_ok) (buf_eq_str (read qnb) "api.kernite.local"))
                    (dbuf_free qnb)
                    (dns_msg_free qmsg)
                    (let (w ans_ip) (net_ipv4 10 20 30 40))
                    (let (1 resp_pkt) (dbuf_new U8 128))
                    (let (w _rb) (dns_build_response_a_compressed qid "api.kernite.local" ans_ip 300 (inout resp_pkt)))
                    (let (w _rs) (udp_send_to (inout srv) from_ip from_port (read resp_pkt)))
                    (dbuf_free resp_pkt)
                    (let (w id_eq) (eq32 qid 4660))
                    (let (w rso) (res_unit_is_ok _rs))
                    (let (w n_id) (andb name_ok id_eq))
                    (let (w sokv) (andb n_id rso))
                    (assign srv_ok sokv))))
              (else))
            (dbuf_free qmeta) (dbuf_free rcv_q)

            (let (1 rcv_a) (dbuf_new U8 128))
            (let (1 ameta) (dbuf_new U32 2))
            (let (w arr) (udp_recv_from (inout cli) (inout rcv_a) 512 (inout ameta)))
            (dbuf_free ameta)
            (var cli_ok Bool false)
            (let (w arr_ok) (res_u32_is_ok arr))
            (if arr_ok
              (then
                (let (1 ap_res) (dns_parse_message (read rcv_a)))
                (match ap_res
                  ((Err _) (assign cli_ok false))
                  ((Ok amsg)
                    (let (w ah) (dns_msg_header (read amsg)))
                    (let (w oa) (dns_msg_first_a (read amsg)))
                    (let (w ip_got) (opt_u32_unwrap_or oa 0))
                    (let (w ottl) (dns_msg_answer_ttl (read amsg) 0))
                    (let (w ttl_got) (opt_u32_unwrap_or ottl 0))
                    (let (1 anb) (dbuf_new U8 32))
                    (let (w _an) (dns_msg_answer_name_push (read amsg) 0 (inout anb)))
                    (let (w an_eq) (buf_eq_str (read anb) "api.kernite.local"))
                    (dbuf_free anb)
                    (dns_msg_free amsg)
                    (let (w exp_ip) (net_ipv4 10 20 30 40))
                    (let (w ip_m) (eq32 ip_got exp_ip))
                    (let (w ttl_m) (eq32 ttl_got 300))
                    (let (w isr) (dns_hdr_is_response ah))
                    (let (w i_t) (andb ip_m ttl_m))
                    (let (w a_r) (andb an_eq isr))
                    (let (w cokv) (andb i_t a_r))
                    (assign cli_ok cokv))))
              (else))
            (dbuf_free rcv_a)

            (let (w _ts2) (net_set_timeout_ms (inout cli) 25))
            (let (1 tb) (dbuf_new U8 16))
            (let (1 tm) (dbuf_new U32 2))
            (let (w to_r) (udp_recv_from (inout cli) (inout tb) 64 (inout tm)))
            (dbuf_free tm) (dbuf_free tb)
            (let (w tor_ok) (res_u32_is_ok to_r))
            (let (w to_ok) (notb tor_ok))

            (udp_close cli)
            (udp_close srv)
            (let (w sc_ok) (andb srv_ok cli_ok))
            (let (w all_u) (andb sc_ok to_ok))
            (if all_u (then (return 42)) (else (return 94)))))))))
EOF
build_and_run std_net_udp_dns "$OUT_DIR/std_net_udp_dns.kn" 42 0
echo "  [38/$TOTAL] ok: std_net_udp_dns -> exit 42 (RFC 1035 compression, loop check, loopback UDP & timeout verified)"

# 39. std_tls_vectors (RFC 8448 Sec 3 Key Schedule + Record 0x1301/0x1303 + DER Ed25519 cert)
cat << 'EOF' > "$OUT_DIR/std_tls_vectors.kn"
(import "std/tls.kn")

(fn main (params) (ret U32)
  (body
    (let (1 empty_b) (dbuf_new U8 0))
    (let (1 early) (dbuf_new U8 32))
    (let (w r_e) (tls13_early_secret (read empty_b) (inout early)))
    (dbuf_free empty_b)
    (let (1 eh) (dbuf_new U8 128))
    (crypto_hex_encode (read early) (inout eh))
    (let (w ok_early) (buf_eq_str (read eh) "33ad0a1c607ec03b09e6cd9893680ce210adf300aa1f2660e1b22e10f170f92a"))

    (let (1 shared) (dbuf_new U8 32))
    (let (w _ds) (crypto_hex_decode_str "8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d" (inout shared)))
    (let (1 hs) (dbuf_new U8 32))
    (let (w r_hs) (tls13_handshake_secret (read early) (read shared) (inout hs)))
    (dbuf_free shared) (dbuf_free early)
    (dbuf_clear eh)
    (crypto_hex_encode (read hs) (inout eh))
    (let (w ok_hs) (buf_eq_str (read eh) "1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac"))

    (let (1 ch_sh) (dbuf_new U8 32))
    (let (w _d1) (crypto_hex_decode_str "860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8" (inout ch_sh)))
    (let (1 c_hs) (dbuf_new U8 32))
    (let (1 s_hs) (dbuf_new U8 32))
    (let (w r_ch) (tls13_derive_secret (read hs) "c hs traffic" (read ch_sh) (inout c_hs)))
    (let (w r_sh) (tls13_derive_secret (read hs) "s hs traffic" (read ch_sh) (inout s_hs)))
    (dbuf_free ch_sh)
    (dbuf_clear eh)
    (crypto_hex_encode (read c_hs) (inout eh))
    (let (w ok_chs) (buf_eq_str (read eh) "b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21"))
    (dbuf_clear eh)
    (crypto_hex_encode (read s_hs) (inout eh))
    (let (w ok_shs) (buf_eq_str (read eh) "b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38"))

    (let (1 sh_key) (dbuf_new U8 32)) (let (1 sh_iv) (dbuf_new U8 12))
    (let (w r_tk) (tls13_derive_traffic_keys (read s_hs) 4865 (inout sh_key) (inout sh_iv)))
    (dbuf_clear eh)
    (crypto_hex_encode (read sh_key) (inout eh))
    (let (w ok_key) (buf_eq_str (read eh) "3fce516009c21727d0f2e4e86ee403bc"))
    (dbuf_clear eh)
    (crypto_hex_encode (read sh_iv) (inout eh))
    (let (w ok_iv) (buf_eq_str (read eh) "5d313eb2671276ee13000b30"))
    (dbuf_free s_hs) (dbuf_free c_hs)

    (let (1 ms) (dbuf_new U8 32))
    (let (w r_ms) (tls13_master_secret (read hs) (inout ms)))
    (dbuf_free hs)
    (dbuf_clear eh)
    (crypto_hex_encode (read ms) (inout eh))
    (let (w ok_ms) (buf_eq_str (read eh) "18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919"))

    (let (1 ch_sf) (dbuf_new U8 32))
    (let (w _d2) (crypto_hex_decode_str "9608102a0f1ccc6db6250b7b7e417b1a000eaada3daae4777a7686c9ff83df13" (inout ch_sf)))
    (let (1 c_ap) (dbuf_new U8 32)) (let (1 s_ap) (dbuf_new U8 32))
    (let (w r_ca) (tls13_derive_secret (read ms) "c ap traffic" (read ch_sf) (inout c_ap)))
    (let (w r_sa) (tls13_derive_secret (read ms) "s ap traffic" (read ch_sf) (inout s_ap)))
    (dbuf_free ch_sf) (dbuf_free ms)
    (dbuf_clear eh)
    (crypto_hex_encode (read c_ap) (inout eh))
    (let (w ok_cap) (buf_eq_str (read eh) "9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5"))
    (dbuf_clear eh)
    (crypto_hex_encode (read s_ap) (inout eh))
    (let (w ok_sap) (buf_eq_str (read eh) "a11af9f05531f856ad47116b45a950328204b4f44bfb6b3a4b4f1f3fcb631643"))
    (dbuf_free eh) (dbuf_free s_ap) (dbuf_free c_ap)

    (let (w k_a) (andb ok_early ok_hs)) (let (w k_b) (andb ok_chs ok_shs))
    (let (w k_c) (andb ok_key ok_iv)) (let (w k_d) (andb ok_cap ok_sap))
    (let (w k_ab) (andb k_a k_b)) (let (w k_md) (andb ok_ms k_d))
    (let (w k_cm) (andb k_c k_md)) (let (w ks_ok) (andb k_ab k_cm))
    (if ks_ok (then) (else (dbuf_free sh_iv) (dbuf_free sh_key) (return 91)))

    (let (1 rpt) (buf_from_str "hello tls13 record"))
    (let (1 rec) (dbuf_new U8 64))
    (let (w er_a) (tls13_record_encrypt 4865 (read sh_key) (read sh_iv) 0 5 23 (read rpt) (inout rec)))
    (let (1 hdr5) (dbuf_new U8 5)) (let (1 bct) (dbuf_new U8 64))
    (let (w sp0) (StrSpan 0 5))
    (buf_push_span (inout hdr5) (read rec) sp0)
    (let (w rl1) (dbuf_len rec)) (let (w bl1) (sub32 rl1 5)) (let (w sp1) (StrSpan 5 bl1))
    (buf_push_span (inout bct) (read rec) sp1)
    (let (1 dpt) (dbuf_new U8 64))
    (let (w dr_a) (tls13_record_decrypt 4865 (read sh_key) (read sh_iv) 0 5 (read hdr5) (read bct) (inout dpt)))
    (let (w era_o) (res_unit_is_ok er_a))
    (let (w eqa) (buf_eq (read dpt) (read rpt)))
    (let (w cta) (res_u8_unwrap_or dr_a 0))
    (let (w ctao) (eq8 cta 23))
    (let (w ra1) (andb eqa ctao))
    (let (w ok_ra) (andb era_o ra1))
    (let (w bcb0) (dbuf_get bct 0)) (let (w bcu0) (u8_to_u32 bcb0))
    (let (w bcx0) (xor32 bcu0 255)) (let (w bcn0) (u32_to_u8 bcx0))
    (dbuf_set bct 0 bcn0)
    (let (w dr_bad) (tls13_record_decrypt 4865 (read sh_key) (read sh_iv) 0 5 (read hdr5) (read bct) (inout dpt)))
    (let (w dr_b_ok) (res_u8_is_ok dr_bad))
    (let (w ok_tamper) (notb dr_b_ok))
    (dbuf_free dpt) (dbuf_free bct) (dbuf_free hdr5) (dbuf_free rec) (dbuf_free sh_iv) (dbuf_free sh_key)
    (let (1 cc_key) (dbuf_new U8 32)) (buf_push_repeat (inout cc_key) 99 32)
    (let (1 cc_iv) (dbuf_new U8 12))  (buf_push_repeat (inout cc_iv) 11 12)
    (let (1 rec2) (dbuf_new U8 64))
    (let (w er_c) (tls13_record_encrypt 4867 (read cc_key) (read cc_iv) 1 2 22 (read rpt) (inout rec2)))
    (let (1 hdr2) (dbuf_new U8 5)) (let (1 bct2) (dbuf_new U8 64)) (let (1 dpt2) (dbuf_new U8 64))
    (buf_push_span (inout hdr2) (read rec2) sp0)
    (let (w rl2) (dbuf_len rec2)) (let (w bl2) (sub32 rl2 5)) (let (w sp2) (StrSpan 5 bl2))
    (buf_push_span (inout bct2) (read rec2) sp2)
    (let (w dr_c) (tls13_record_decrypt 4867 (read cc_key) (read cc_iv) 1 2 (read hdr2) (read bct2) (inout dpt2)))
    (let (w erc_o) (res_unit_is_ok er_c))
    (let (w eqc) (buf_eq (read dpt2) (read rpt)))
    (let (w ctc) (res_u8_unwrap_or dr_c 0))
    (let (w ctco) (eq8 ctc 22))
    (let (w rc1) (andb eqc ctco))
    (let (w ok_rc) (andb erc_o rc1))
    (dbuf_free dpt2) (dbuf_free bct2) (dbuf_free hdr2) (dbuf_free rec2) (dbuf_free cc_iv) (dbuf_free cc_key) (dbuf_free rpt)
    (let (w rat) (andb ok_ra ok_tamper))
    (let (w rec_all) (andb rat ok_rc))
    (if rec_all (then) (else (return 92)))

    (let (1 seed) (dbuf_new U8 32)) (buf_push_repeat (inout seed) 42 32)
    (let (1 pk_exp) (dbuf_new U8 32)) (let (1 cert_der) (dbuf_new U8 384)) (let (1 pk_ext) (dbuf_new U8 32))
    (let (w _epk) (ed25519_public_key (read seed) (inout pk_exp)))
    (let (w rcb) (tls13_build_ed25519_cert_der (read seed) "srv.kernite.local" (inout cert_der)))
    (let (w rce) (tls13_extract_ed25519_pubkey_der (read cert_der) (inout pk_ext)))
    (let (w rcbo) (res_unit_is_ok rcb))
    (let (w rceo) (res_unit_is_ok rce))
    (let (w pkeq) (buf_eq (read pk_exp) (read pk_ext)))
    (let (w d12) (andb rceo pkeq))
    (let (w ok_der) (andb rcbo d12))
    (dbuf_free pk_ext) (dbuf_free cert_der) (dbuf_free pk_exp) (dbuf_free seed)
    (if ok_der (then (return 42)) (else (return 93)))))
EOF
build_and_run std_tls_vectors "$OUT_DIR/std_tls_vectors.kn" 42 0
echo "  [39/$TOTAL] ok: std_tls_vectors -> exit 42 (RFC 8448 key schedule, records & DER X.509 verified)"

# 40. std_tls_handshake (Live loopback TCP full TLS 1.3 handshake + app data for 0x1301 & 0x1303)
cat << 'EOF' > "$OUT_DIR/std_tls_handshake.kn"
(import "std/tls.kn")

(fn run_tls_suite (params (w cs U32) (w bad_pk Bool)) (ret Bool)
  (body
    (let (1 seed) (dbuf_new U8 32))
    (let (w _rng) (crypto_random_bytes (inout seed) 32))
    (let (1 srv_pk) (dbuf_new U8 32))
    (let (w _pk) (ed25519_public_key (read seed) (inout srv_pk)))
    (if bad_pk
      (then
        (let (w b0) (dbuf_get srv_pk 0))
        (let (w u0) (u8_to_u32 b0)) (let (w x0) (xor32 u0 1)) (let (w n0) (u32_to_u8 x0))
        (dbuf_set srv_pk 0 n0))
      (else))

    (let (1 lres) (tcp_listen_loopback 0))
    (match lres
      ((Err _) (dbuf_free srv_pk) (dbuf_free seed) (return false))
      ((Ok listener)
        (let (w port) (tcp_local_port (read listener)))
        (let (1 cres) (tcp_connect_str "127.0.0.1" port))
        (match cres
          ((Err _) (dbuf_free srv_pk) (dbuf_free seed) (tcp_close listener) (return false))
          ((Ok c_sock)
            (let (1 ares) (tcp_accept (inout listener)))
            (tcp_close listener)
            (match ares
              ((Err _) (dbuf_free srv_pk) (dbuf_free seed) (tcp_close c_sock) (return false))
              ((Ok s_sock)
                (let (1 cp_r) (tls_client_start c_sock "kernite.local" cs))
                (match cp_r
                  ((Err _) (dbuf_free srv_pk) (dbuf_free seed) (tcp_close s_sock) (return false))
                  ((Ok cpend)
                    (let (1 sp_r) (tls_server_respond s_sock (read seed) cs))
                    (dbuf_free seed)
                    (match sp_r
                      ((Err _) (dbuf_free srv_pk) (tls_client_pending_free cpend) (return false))
                      ((Ok spend)
                        (let (1 cc_r) (tls_client_finish cpend (read srv_pk)))
                        (dbuf_free srv_pk)
                        (match cc_r
                          ((Err _)
                            (tls_server_pending_free spend)
                            (return bad_pk))
                          ((Ok client)
                            (if bad_pk
                              (then (tls_close client) (tls_server_pending_free spend) (return false))
                              (else))
                            (let (1 sc_r) (tls_server_finish spend))
                            (match sc_r
                              ((Err _) (tls_close client) (return false))
                              ((Ok server)
                                (let (w ccs) (tls_conn_cipher_suite (read client)))
                                (let (w scs) (tls_conn_cipher_suite (read server)))
                                (let (w cs1o) (eq32 ccs cs)) (let (w cs2o) (eq32 scs cs))
                                (let (w cs_ok) (andb cs1o cs2o))
                                (let (1 msg1) (buf_from_str "GET /hello HTTP/1.1\r\n"))
                                (let (w sr1) (tls_send_app_data (inout client) (read msg1)))
                                (dbuf_free msg1)
                                (let (1 got1) (dbuf_new U8 64))
                                (let (w rr1) (tls_recv_app_data (inout server) (inout got1)))
                                (let (w d1ok) (buf_eq_str (read got1) "GET /hello HTTP/1.1\r\n"))
                                (dbuf_free got1)

                                (let (1 msg2) (buf_from_str "HTTP/1.1 200 OK\r\n"))
                                (let (w sr2) (tls_send_app_data (inout server) (read msg2)))
                                (dbuf_free msg2)
                                (let (1 got2) (dbuf_new U8 64))
                                (let (w rr2) (tls_recv_app_data (inout client) (inout got2)))
                                (let (w d2ok) (buf_eq_str (read got2) "HTTP/1.1 200 OK\r\n"))
                                (dbuf_free got2)

                                (let (w scn) (tls_send_close_notify (inout client)))
                                (let (1 eofb) (dbuf_new U8 16))
                                (let (w rcn) (tls_recv_app_data (inout server) (inout eofb)))
                                (dbuf_free eofb)
                                (let (w rcnu) (res_bool_unwrap_or rcn true))
                                (let (w cn_ok) (notb rcnu))

                                (tls_close server)
                                (tls_close client)
                                (let (w sr1o) (res_unit_is_ok sr1)) (let (w rr1o) (res_bool_unwrap_or rr1 false))
                                (let (w sr2o) (res_unit_is_ok sr2)) (let (w rr2o) (res_bool_unwrap_or rr2 false))
                                (let (w scno) (res_unit_is_ok scn))
                                (let (w ok1) (andb sr1o rr1o))
                                (let (w ok2) (andb sr2o rr2o))
                                (let (w cd1) (andb cs_ok d1ok))
                                (let (w scnc) (andb scno cn_ok))
                                (let (w d2s) (andb d2ok scnc))
                                (let (w ok3) (andb cd1 d2s))
                                (let (w ok12) (andb ok1 ok2))
                                (let (w all_t) (andb ok12 ok3))
                                (return all_t)))))))))))))))))

(fn main (params) (ret U32)
  (body
    (let (w cs1) (tls13_cs_aes128_gcm))
    (let (w cs2) (tls13_cs_chacha20_poly1305))
    (let (w ok1) (run_tls_suite cs1 false))
    (if ok1 (then) (else (return 91)))
    (let (w ok2) (run_tls_suite cs2 false))
    (if ok2 (then) (else (return 92)))
    (let (w ok3) (run_tls_suite cs1 true))
    (if ok3 (then (return 42)) (else (return 93)))))
EOF
build_and_run std_tls_handshake "$OUT_DIR/std_tls_handshake.kn" 42 0
echo "  [40/$TOTAL] ok: std_tls_handshake -> exit 42 (Live TLS 1.3 0x1301 & 0x1303 handshakes + pin reject verified)"

# 41. runtime_safety_total_arith_and_dynbuf_traps
cat > "$OUT_DIR/total_arith.kn" <<'EOF'
(fn calc (params (w x U32) (w y U32)) (ret U32)
  (body
    (let (w d) (div32 x y))
    (let (w m) (mod32 x y))
    (let (w l) (shl32 x y))
    (let (w r) (shr32 x y))
    (let (w d2) (div32 x 4))
    (let (w l2) (shl32 x 3))
    (let (w s1) (add32 d m))
    (let (w s2) (add32 l r))
    (let (w s3) (add32 s1 s2))
    (let (w s4) (add32 d2 l2))
    (let (w s5) (add32 s3 s4))
    (return s5)))

(fn main (params) (ret U32)
  (body
    ; dynamic div/mod trap on 0; shifts >= 32 give 0, str_get out of range gives 0
    (let (w a) (calc 100 7))
    (let (w a_ok) (eq32 a 13641))
    (if a_ok (then) (else (return 1)))
    (let (w b) (calc 1 40))
    (let (w b_ok) (eq32 b 9))
    (if b_ok (then) (else (return 2)))
    (let (w t) (str_get "hi" 7))
    (let (w t_ok) (eq8 t 0))
    (if t_ok (then) (else (return 3)))
    (let (w h) (str_get "hi" 1))
    (let (w h_ok) (eq8 h 'i'))
    (if h_ok (then (return 42)) (else (return 4)))))
EOF
build_and_run total_arith "$OUT_DIR/total_arith.kn" 42 1
if ! grep -Fq "(uint32_t)(x / 4u)" "$OUT_DIR/total_arith.c"; then
    echo "FAIL: total_arith.c should emit an unguarded division for a nonzero literal divisor" >&2
    exit 1
fi
if ! grep -Fq "kn_div_u32(x, y)" "$OUT_DIR/total_arith.c"; then
    echo "FAIL: total_arith.c missing trapping kn_div_u32 helper" >&2
    exit 1
fi
if ! grep -Fq "kn_mod_u32(x, y)" "$OUT_DIR/total_arith.c"; then
    echo "FAIL: total_arith.c missing trapping kn_mod_u32 helper" >&2
    exit 1
fi
# Unsanitized and UBSan builds must agree (no UB on the edge cases).
if $CC -fsanitize=undefined -fno-sanitize-recover=undefined -x c /dev/null -c -o /dev/null >/dev/null 2>&1 && [ -z "$RUN_PREFIX" ] && [ -z "$CC_ARCH_FLAGS" ]; then
    compile_c "$OUT_DIR/total_arith.c" "$OUT_DIR/total_arith_ubsan" "-fsanitize=undefined -fno-sanitize-recover=undefined"
    set +e
    "$OUT_DIR/total_arith_ubsan"
    rc=$?
    set -e
    if [ "$rc" -ne 42 ]; then
        echo "FAIL: total_arith under UBSan returned $rc, expected 42" >&2
        exit 1
    fi
fi

trap_case() {
    local name="$1"
    local stmts="$2"
    local expect_rc="$3"
    local qfile="$OUT_DIR/${name}.kn"
    cat > "$qfile" <<EOF
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U32 0))
    (dbuf_push b 7)
    (dbuf_push b 9)
    (var r U32 42)
$stmts
    (dbuf_free b)
    (return r)))
EOF
    "$KERNC" build "$qfile" -o "$OUT_DIR/${name}.c"
    compile_c "$OUT_DIR/${name}.c" "$OUT_DIR/${name}" "-DKN_TRAP()=exit(77)"
    set +e
    run_bin "$OUT_DIR/${name}"
    local rc=$?
    set -e
    if [ "$rc" -ne "$expect_rc" ]; then
        echo "FAIL: $name returned $rc, expected $expect_rc" >&2
        exit 1
    fi
}
trap_case dbuf_in_bounds '    (dbuf_set b 1 11)
    (let (w x) (dbuf_get b 1))
    (let (w y) (dbuf_pop b))
    (dbuf_trunc b 1)
    (let (w z) (dbuf_get b 0))
    (let (w s) (add32 x y))
    (let (w s2) (add32 s z))
    (let (w ok) (eq32 s2 29))
    (if ok (then) (else (assign r 1)))' 42
trap_case dbuf_get_oob '    (let (w x) (dbuf_get b 2))' 77
trap_case dbuf_set_oob '    (dbuf_set b 2 1)' 77
trap_case dbuf_pop_empty '    (let (w x) (dbuf_pop b))
    (let (w y) (dbuf_pop b))
    (let (w z) (dbuf_pop b))' 77
trap_case dbuf_trunc_grow '    (dbuf_trunc b 3)' 77
trap_case div32_zero '    (var z U32 0)
    (let (w q) (div32 7 z))
    (assign r q)' 77
trap_case mod32_zero '    (var z U32 0)
    (let (w q) (mod32 7 z))
    (assign r q)' 77
trap_case div64_zero '    (var z U64 0)
    (let (w q) (div64 7 z))
    (assign r (cast U32 q))' 77
trap_case mod64_zero '    (var z U64 0)
    (let (w q) (mod64 7 z))
    (assign r (cast U32 q))' 77
trap_case div16_zero '    (var z U16 0)
    (let (w q) (div16 7 z))
    (assign r (cast U32 q))' 77
trap_case mod8_zero '    (var z U8 0)
    (let (w q) (mod8 7 z))
    (assign r (cast U32 q))' 77
trap_case divi32_zero '    (var z I32 0)
    (let (w q) (divi32 7 z))
    (assign r (cast U32 q))' 77
trap_case modi32_zero '    (var z I32 0)
    (let (w q) (modi32 7 z))
    (assign r (cast U32 q))' 77
trap_case divi64_zero '    (var z I64 0)
    (let (w q) (divi64 7 z))
    (assign r (cast U32 q))' 77
trap_case modi64_zero '    (var z I64 0)
    (let (w q) (modi64 7 z))
    (assign r (cast U32 q))' 77
# Without an override KN_TRAP() defaults to abort().
if ! grep -Fq "#define KN_TRAP() abort()" "$OUT_DIR/dbuf_get_oob.c"; then
    echo "FAIL: dbuf_get_oob.c missing default KN_TRAP()" >&2
    exit 1
fi
echo "  [41/$TOTAL] ok: runtime_safety_total_arith_and_dynbuf_traps (shift/str_get total; div/mod by 0 and get/set/pop/trunc trap)"

# ---- 42. Diagnostics: every broken fn body reported, stable codes, --json, explain ----
DG="$OUT_DIR/diag"
rm -rf "$DG"; mkdir -p "$DG/sub"
cat > "$DG/multi.kn" <<'EOF'
(fn f (params (w x U32)) (ret U32)
  (body
    (let (w y) (add32 x))
    (return y)))

(fn g (params (w x U32)) (ret U32)
  (body
    (let (w y) (ad32 x 1))
    (return y)))

(fn h (params (w x U32)) (ret U32)
  (body
    (let (w y) (add32 x (1 2)))
    (return y)))

(fn k (params (w x U32)) (ret U32)
  (body
    (let (w b) (u32_to_u8 x))
    (let (w y) (f b))
    (return y)))

(fn main (params) (ret U32)
  (body
    (let (w r) (f 1 2))
    (return r)))
EOF
diag_expect() {
    local file="$1"; local needle="$2"
    if ! grep -Fq -- "$needle" "$file"; then
        echo "FAIL: diagnostics: missing '$needle' in $file:" >&2
        cat "$file" >&2
        exit 1
    fi
}
diag_run() {
    local out="$1"; shift
    set +e
    "$KERNC" "$@" > "$out.stdout" 2> "$out"
    local rc=$?
    set -e
    echo "$rc"
}
rc=$(diag_run "$DG/multi.txt" check "$DG/multi.kn")
if [ "$rc" -ne 1 ]; then echo "FAIL: multi.kn exit $rc, expected 1" >&2; exit 1; fi
diag_expect "$DG/multi.txt" "multi.kn:3:16: error[E0301]: wrong number of arguments to 'add32': expected 2, found 1"
diag_expect "$DG/multi.txt" "error[E0201]: unknown function or operation 'ad32'; did you mean 'add32'?"
diag_expect "$DG/multi.txt" "multi.kn:13:25: error[E0701]: argument '(1 2)' is not a variable, literal or call"
diag_expect "$DG/multi.txt" "error[E0401]: type mismatch in 'b': expected U32, found U8"
diag_expect "$DG/multi.txt" "wrong number of arguments to 'f': expected 1, found 2"
diag_expect "$DG/multi.txt" "  hint: nested calls are flattened automatically"
diag_expect "$DG/multi.txt" "5 errors"
rc=$(diag_run "$DG/multi.json" check --json "$DG/multi.kn")
if [ "$rc" -ne 1 ]; then echo "FAIL: multi.kn --json exit $rc, expected 1" >&2; exit 1; fi
if command -v python3 >/dev/null 2>&1; then
    python3 -I - "$DG/multi.json" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d["error_count"] == 5, d
ds = d["diagnostics"]
assert [x["code"] for x in ds] == ["E0301", "E0201", "E0701", "E0401", "E0301"], ds
a = ds[0]
assert a["range"]["start"] == {"line": 3, "col": 16} and a["range"]["end"] == {"line": 3, "col": 25}, a
assert a["expected"] == "2" and a["found"] == "1" and a["hint"], a
assert ds[3]["expected"] == "U32" and ds[3]["found"] == "U8", ds[3]
assert all(x["file"].endswith("multi.kn") and x["severity"] == "error" for x in ds)
PYEOF
else
    diag_expect "$DG/multi.json" '"error_count": 5'
fi
# Errors inside an imported file name that file; failed imports name the path tried.
cat > "$DG/sub/a.kn" <<'EOF'
(fn a_val (params) (ret U32)
  (body
    (let (w y) (sub32 1))
    (return y)))
EOF
cat > "$DG/imp_err.kn" <<'EOF'
(import "sub/a.kn")
(fn main (params) (ret U32) (body (let (w r) (a_val)) (return r)))
EOF
rc=$(diag_run "$DG/imp_err.txt" check "$DG/imp_err.kn")
if [ "$rc" -ne 1 ]; then echo "FAIL: imp_err.kn exit $rc, expected 1" >&2; exit 1; fi
diag_expect "$DG/imp_err.txt" "sub/a.kn:3:16: error[E0301]: wrong number of arguments to 'sub32': expected 2, found 1"
cat > "$DG/sub/b.kn" <<'EOF'
(import "missing.kn")
EOF
cat > "$DG/imp_missing.kn" <<'EOF'
(import "sub/b.kn")
(fn main (params) (ret U32) (body (return 0)))
EOF
rc=$(diag_run "$DG/imp_missing.txt" check "$DG/imp_missing.kn")
if [ "$rc" -ne 1 ]; then echo "FAIL: imp_missing.kn exit $rc, expected 1" >&2; exit 1; fi
diag_expect "$DG/imp_missing.txt" "sub/b.kn:1:9: error[E0101]: cannot import \"missing.kn\": no such file (looked for "
diag_expect "$DG/imp_missing.txt" "sub/missing.kn"
# One file reached through two paths (here a symlink) is imported once.
cat > "$DG/sub/lib.kn" <<'EOF'
(fn lib_val (params) (ret U32) (body (return 42)))
EOF
ln -s lib.kn "$DG/sub/lib_alias.kn"
cat > "$DG/dedup.kn" <<'EOF'
(import "sub/lib.kn")
(import "sub/lib_alias.kn")
(fn main (params) (ret U32) (body (let (w r) (lib_val)) (return r)))
EOF
"$KERNC" check "$DG/dedup.kn" > /dev/null
# --json on success, explain, and argument errors.
"$KERNC" check --json "$DG/dedup.kn" > "$DG/ok.json"
diag_expect "$DG/ok.json" '"ok": true'
"$KERNC" explain E0601 > "$DG/explain.txt"
diag_expect "$DG/explain.txt" "E0601: linearity violation"
diag_expect "$DG/explain.txt" "  fix: "
"$KERNC" explain all > "$DG/explain_all.txt"
diag_expect "$DG/explain_all.txt" "E0801: declaration or typing rule"
rc=$(diag_run "$DG/explain_bad.txt" explain E9999)
if [ "$rc" -ne 2 ]; then echo "FAIL: explain E9999 exit $rc, expected 2" >&2; exit 1; fi
rc=$(diag_run "$DG/usage.txt" check "$DG/dedup.kn" "$DG/multi.kn")
if [ "$rc" -ne 2 ]; then echo "FAIL: two input files exit $rc, expected 2" >&2; exit 1; fi
diag_expect "$DG/usage.txt" "usage: kernc check [--json] [--bce-report] <file.kn>"
echo "  [42/$TOTAL] ok: diagnostics (5 errors in one run, codes, --json ranges/expected/found, import paths, explain)"

# ---- 43. Agent tooling: kernc sig / kernc doc, and the AGENTS.md example ----
SG="$OUT_DIR/sig"
rm -rf "$SG"; mkdir -p "$SG"
cat > "$SG/lib.kn" <<'EOF'
; Unrelated comment, separated by a blank line.

; Adds one.
; Wraps at 2^32.
(fn lib_inc (params (w x U32)) (ret U32)
  (body
    (let (w y) (add32 x 1))
    (return y)))

(struct LibBox linear (data (DynBuf U8)))
(def lib_two (params) (ret Nat) 2)
EOF
cat > "$SG/main.kn" <<'EOF'
(import "lib.kn")
(fn main_fill (params (inout b (DynBuf U8)) (read src (DynBuf U8)) (1 box LibBox)) (ret Unit)
  (body
    (unpack box (data))
    (dbuf_free data)
    (does_not_typecheck)))
EOF
"$KERNC" sig "$SG/main.kn" > "$SG/sig.txt"
diag_expect "$SG/sig.txt" ";; $SG/lib.kn"
diag_expect "$SG/sig.txt" "(fn lib_inc (params (w x U32)) (ret U32))"
diag_expect "$SG/sig.txt" "(struct LibBox linear (data (DynBuf U8)))"
diag_expect "$SG/sig.txt" "(def lib_two (params) (ret Nat))"
diag_expect "$SG/sig.txt" "(fn main_fill (params (inout b (DynBuf U8)) (read src (DynBuf U8)) (1 box LibBox)) (ret Unit))"
if grep -Fq "body" "$SG/sig.txt"; then echo "FAIL: kernc sig printed a body" >&2; exit 1; fi
"$KERNC" sig "$SG/main.kn" lib_ > "$SG/sig_prefix.txt"
if [ "$(grep -c '^(' "$SG/sig_prefix.txt")" -ne 2 ]; then
    echo "FAIL: kernc sig prefix filter:" >&2; cat "$SG/sig_prefix.txt" >&2; exit 1
fi
"$KERNC" doc "$SG/main.kn" lib_inc > "$SG/doc.txt"
diag_expect "$SG/doc.txt" "; Adds one."
diag_expect "$SG/doc.txt" "; Wraps at 2^32."
if grep -Fq "Unrelated" "$SG/doc.txt"; then echo "FAIL: kernc doc crossed a blank line" >&2; exit 1; fi
rc=$(diag_run "$SG/none.txt" sig "$SG/main.kn" zzz)
if [ "$rc" -ne 1 ]; then echo "FAIL: kernc sig with no match exit $rc, expected 1" >&2; exit 1; fi
diag_expect "$SG/none.txt" "no declaration matches 'zzz'"
"$KERNC" sig "$ROOT/std/tls.kn" tls_client_connect_ed25519 > "$SG/tls.txt"
diag_expect "$SG/tls.txt" "(fn tls_client_connect_ed25519 (params"
"$KERNC" build "$ROOT/examples/agent_tour.kn" -o "$SG/agent_tour.c"
compile_c "$SG/agent_tour.c" "$SG/agent_tour"
set +e
run_bin "$SG/agent_tour"
rc=$?
set -e
if [ "$rc" -ne 42 ]; then echo "FAIL: agent_tour returned $rc, expected 42" >&2; exit 1; fi
# A struct field called body is part of the signature (only a fn's (body ...) is dropped).
"$KERNC" sig "$ROOT/std/http.kn" HttpResponse | grep -Fq "(headers HttpHeaders) (body (DynBuf U8)))" || { echo "FAIL: kernc sig drops a struct field named body" >&2; exit 1; }
echo "  [43/$TOTAL] ok: agent_tooling (kernc sig/doc with modes, prefix filter, doc comments, struct field named body; AGENTS.md example -> exit 42)"

# 44. auto_anf: nested calls are bound to temporaries left to right, in let,
#     return, var, assign, set!, call statements and if/while/match heads.
AG="$OUT_DIR/auto_anf_src"
mkdir -p "$AG"
cat > "$AG/nested.kn" <<'KN'
(struct P (x U32) (y U32))
(struct Box linear (b (DynBuf U8)) (n U32))
(enum Sign (Neg) (Zero) (Pos))
(fn sq (params (w a U32)) (ret U32) (body (return (mul32 a a))))
(fn sign (params (w a U32) (w b U32)) (ret Sign)
  (body
    (if (lt32 a b) (then (return (Neg))))
    (if (eq32 a b) (then (return (Zero))))
    (return (Pos))))
(fn grow (params (1 x Box) (w k U32)) (ret Box)
  (body
    (unpack x (b n))
    (dbuf_push b (u32_to_u8 (add32 k 48)))
    (return (Box b (add32 n k)))))
(fn total (params (read x Box)) (ret U32)
  (body (return (add32 (get x n) (dbuf_len (field x b))))))
(fn drop (params (1 x Box)) (ret Unit)
  (body (unpack x (b n)) (dbuf_free b) (return unit)))
(fn main (params) (ret U32)
  (body
    (let (w a) (add32 (sq 3) (sq (add32 1 3))))
    (let (~ p) (P (sub32 a 20) (mul32 2 1)))
    (var acc U32 (add32 (get p x) (get p y)))
    (if (lt32 acc 100) (then (assign acc (add32 acc (sq 2)))))
    (var i U32 0)
    (while (lt32 (mul32 i i) 50)
      (assign i (add32 i 1))
      (if (eq32 (mod32 i 2) 0) (then (continue)))
      (assign acc (add32 acc 1)))
    (match (sign acc (sq 4))
      (Neg (assign acc (add32 acc 100)))
      (_ (assign acc (sub32 acc 1))))
    (let (1 bx) (grow (grow (Box (dbuf_new U8 4) 1) 2) (add32 1 2)))
    (let (w t) (total (read bx)))
    (drop bx)
    (return (add32 acc t))))
KN
build_and_run auto_anf "$AG/nested.kn" 123 0
if ! grep -Fq "_anf" "$OUT_DIR/auto_anf.c"; then
    echo "FAIL: auto_anf.c has no hoisted temporaries" >&2
    exit 1
fi
cat > "$AG/bad_type.kn" <<'KN'
(fn f (params (w a U32) (w b Bool)) (ret U32) (body (return a)))
(fn main (params) (ret U32)
  (body
    (let (w k) (f 1 (add32 2 3)))
    (return k)))
KN
assert_fails auto_anf_type "$(cat "$AG/bad_type.kn")" "4:21: error[E0401]: type mismatch in '(add32 2 3)': expected Bool, found U32"
assert_fails auto_anf_unknown \
"(fn sq (params (w a U32)) (ret U32) (body (return (mul32 a a))))
(fn main (params) (ret U32) (body (let (w y) (add32 (sqq 1) 1)) (return y)))" \
"unknown function or operation 'sqq'; did you mean 'sq'?"
assert_fails auto_anf_linear_tmp \
"(fn main (params) (ret U32) (body (let (w k) (dbuf_len (dbuf_new U8 3))) (return k)))" \
"Linear variable '(dbuf_new U8 3)'"
assert_fails auto_anf_read_param \
"(fn bl (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32) (body (let (w k) (bl (dbuf_new U8 3))) (return k)))" \
"expected (read x) for a read parameter"
echo "  [44/$TOTAL] ok: auto_anf (nested calls in let/return/var/assign/if/while/match; positions and messages point at the nested call)"

# 45. try_and_break_in_match: (try x e cleanup...) propagates the failure
#     variant; break inside a match inside a loop leaves the loop.
TG="$OUT_DIR/try_src"
mkdir -p "$TG"
cat > "$TG/try.kn" <<KN
(import "$ROOT/std/result.kn")
(fn parse_digit (params (w ch U8)) (ret (Res U32))
  (body
    (if (lt8 ch '0') (then (return (Err ErrSyntax))))
    (if (gt8 ch '9') (then (return (Err ErrSyntax))))
    (return (Ok (sub32 (u8_to_u32 ch) 48)))))
(fn parse2 (params (w a U8) (w b U8)) (ret (Res U32))
  (body
    (try hi (parse_digit a))
    (try lo (parse_digit b))
    (return (Ok (add32 (mul32 hi 10) lo)))))
(fn with_buf (params (w a U8)) (ret (Res U32))
  (body
    (let (1 buf) (dbuf_new U8 4))
    (dbuf_push buf a)
    (try d (parse_digit (dbuf_get buf 0)) (dbuf_free buf))
    (dbuf_free buf)
    (return (Ok d))))
(fn first_some (params (w x U32)) (ret (Opt U32))
  (body
    (let (w r) (if_some x))
    (try v r)
    (return (Some (add32 v 1)))))
(fn if_some (params (w x U32)) (ret (Opt U32))
  (body (if (eq32 x 0) (then (return None))) (return (Some x))))
(fn main (params) (ret U32)
  (body
    (var acc U32 0)
    (match (parse2 '4' '2') ((Ok v) (assign acc v)) ((Err e) (assign acc 1)))
    (match (parse2 '4' 'x') ((Ok v) (assign acc (add32 acc 100))) ((Err e) (assign acc (add32 acc 50))))
    (match (with_buf '7') ((Ok v) (assign acc (add32 acc v))) ((Err e) (assign acc 0)))
    (match (with_buf 'z') ((Ok v) (assign acc 0)) ((Err e) (assign acc (add32 acc 1000))))
    (match (first_some 0) ((Some v) (assign acc 0)) (None (assign acc (add32 acc 10000))))
    (match (first_some 5) ((Some v) (assign acc (add32 acc v))) (None (assign acc 0)))
    (return acc)))
KN
build_and_run try_ok "$TG/try.kn" 97 0
cat > "$TG/brk.kn" <<KN
(import "$ROOT/std/result.kn")
(fn pd (params (w x U32)) (ret (Res U32))
  (body (if (gt32 x 5) (then (return (Err ErrOverflow)))) (return (Ok x))))
(fn sum (params (w n U32)) (ret (Res U32))
  (body
    (var i U32 0)
    (var acc U32 0)
    (while true
      (try v (pd i))
      (assign acc (add32 acc v))
      (assign i (add32 i 1))
      (if (ge32 i n) (then (break))))
    (return (Ok acc))))
(enum Size (Small) (Big))
(fn sign_of (params (w x U32)) (ret Size)
  (body (if (gt32 x 2) (then (return Big))) (return Small)))
(fn main (params) (ret U32)
  (body
    (var acc U32 0)
    (match (sum 4) ((Ok v) (assign acc v)) ((Err e) (assign acc 99)))
    (for (k 10)
      (match (sign_of (fin_to_u32 k))
        (Big (break))
        (Small (assign acc (add32 acc 1)))))
    (return acc)))
KN
build_and_run try_brk "$TG/brk.kn" 9 0
if ! grep -Fq "goto kn_brk_" "$OUT_DIR/try_brk.c"; then
    echo "FAIL: break inside match did not lower to goto" >&2
    exit 1
fi
assert_fails try_leak \
"(import \"$ROOT/std/result.kn\")
(fn pd (params (w x U32)) (ret (Res U32)) (body (return (Ok x))))
(fn leak (params (w a U32)) (ret (Res U32))
  (body (let (1 buf) (dbuf_new U8 4)) (try d (pd a)) (dbuf_free buf) (return (Ok d))))" \
"Linear variable 'buf'"
assert_fails try_ret \
"(import \"$ROOT/std/result.kn\")
(fn pd (params (w x U32)) (ret (Res U32)) (body (return (Ok x))))
(fn f (params (w a U32)) (ret U32) (body (try d (pd a)) (return d)))" \
"try needs the enclosing fn to return a two-variant enum"
assert_fails try_type \
"(import \"$ROOT/std/result.kn\")
(fn f (params (w a U32)) (ret (Res U32)) (body (try d (add32 a 1)) (return (Ok d))))" \
"try expects a two-variant enum (success first, failure second, like (Res U32) or (Opt U32)), found U32"
echo "  [45/$TOTAL] ok: try_and_break_in_match (try propagates Err/None with cleanup; break in match leaves the loop)"

# 46. regularity: primitives accept places in the same (read p)/(inout p)
#     style as user fns, and the runtime hints for erased add/ltb point at
#     add32/nat_add and lt32/if_lt.
TG="$OUT_DIR/regular_src"
mkdir -p "$TG"
cat > "$TG/places.kn" <<KN
(struct St linear (items (DynBuf U32)) (n U32))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U32 4))
    (dbuf_push (inout b) 5)
    (dbuf_push b 6)
    (let (w l) (dbuf_len (read b)))
    (let (w x) (add32 l (dbuf_get (read b) 1)))
    (let (1 s) (St b 0))
    (dbuf_push (inout (field s items)) 7)
    (let (w m) (dbuf_len (read (field s items))))
    (unpack s (it n))
    (dbuf_free it)
    (return (add32 x m))))
KN
build_and_run regular_places "$TG/places.kn" 11 0
assert_fails regular_add \
"(fn main (params) (ret U32) (body (let (w x) (add 1 2)) (return 0)))" \
"At runtime use add32 (U32) or nat_add (Nat)"
assert_fails regular_ltb \
"(fn main (params) (ret U32) (body (let (w x) (ltb 1 2)) (return 0)))" \
"At runtime use lt32 (U32), or if_lt to get a proof"
echo "  [46/$TOTAL] ok: regularity (primitives take (read p)/(inout p) like user fns; add/ltb runtime hints)"

# 47. fmt: `kernc fmt` makes layout canonical (indentation by open lists, one
#     space between tokens, blank-line runs collapsed), keeps strings, chars and
#     comments, is idempotent, and the repository sources are already canonical.
FG="$OUT_DIR/fmt_src"
mkdir -p "$FG"
printf '\n\n(fn  main (params)(ret U32)\n   (body   ; entry   \n(let (w s) "a  ( b")   \n\n\n      (let (w c) %s)\n  (return   (add32 1 2) )))\n\n\n' "'('" > "$FG/messy.kn"
printf '(fn main (params) (ret U32)\n  (body ; entry\n    (let (w s) "a  ( b")\n\n    (let (w c) %s)\n    (return (add32 1 2))))\n' "'('" > "$FG/expected.kn"
"$KERNC" fmt "$FG/messy.kn" > "$FG/out.kn"
if ! cmp -s "$FG/out.kn" "$FG/expected.kn"; then
    echo "FAIL: kernc fmt output differs from the canonical layout" >&2
    /usr/bin/diff "$FG/expected.kn" "$FG/out.kn" >&2 || true
    exit 1
fi
"$KERNC" fmt "$FG/out.kn" > "$FG/out2.kn"
if ! cmp -s "$FG/out.kn" "$FG/out2.kn"; then
    echo "FAIL: kernc fmt is not idempotent" >&2
    exit 1
fi
build_and_run fmt_out "$FG/out.kn" 3 0
set +e
chk="$("$KERNC" fmt --check "$FG/messy.kn" "$FG/expected.kn")"
chk_rc=$?
set -e
if [ "$chk_rc" -ne 1 ] || [ "$chk" != "$FG/messy.kn" ]; then
    echo "FAIL: kernc fmt --check should list only the unformatted file and exit 1 (rc=$chk_rc, out=$chk)" >&2
    exit 1
fi
"$KERNC" fmt -w "$FG/messy.kn"
if ! cmp -s "$FG/messy.kn" "$FG/expected.kn" || ! "$KERNC" fmt --check "$FG/messy.kn" > /dev/null; then
    echo "FAIL: kernc fmt -w did not rewrite the file canonically" >&2
    exit 1
fi
printf '(fn main (params) (ret U32)\n  (body (return 0))\n' > "$FG/broken.kn"
cp "$FG/broken.kn" "$FG/broken.orig"
set +e
berr="$("$KERNC" fmt -w "$FG/broken.kn" 2>&1)"
b_rc=$?
set -e
if [ "$b_rc" -ne 1 ] || ! echo "$berr" | grep -Fq "error" || ! cmp -s "$FG/broken.kn" "$FG/broken.orig"; then
    echo "FAIL: kernc fmt must reject a file that does not parse and leave it untouched (rc=$b_rc)" >&2
    exit 1
fi
if ! "$KERNC" fmt --check "$ROOT"/selfhost/*.kn "$ROOT"/std/*.kn "$ROOT"/examples/*.kn "$ROOT"/tests/unit/*.kn; then
    echo "FAIL: repository sources are not canonically formatted (run kernc fmt -w)" >&2
    exit 1
fi
echo "  [47/$TOTAL] ok: fmt (canonical layout, strings/chars/comments kept, idempotent, --check/-w, parse errors rejected, repo is canonical)"

# 48. kernc_test: `kernc test` turns top-level (fn test_x (params) (ret Bool))
#     into a runner with a generated main; failures give exit 1, traps stop the
#     run after the test name; bad files are rejected with a diagnostic.
TT="$OUT_DIR/kernc_test_src"
mkdir -p "$TT"
cat > "$TT/mixed.kn" <<KN
(fn double (params (w x U32)) (ret U32) (body (return (mul32 x 2))))
(fn test_double (params) (ret Bool) (body (return (eq32 (double 21) 42))))
(fn test_wrong (params) (ret Bool) (body (return (eq32 (double 2) 5))))
(fn test_buf (params) (ret Bool)
  (body
    (let (1 b) (dbuf_new U8 4))
    (dbuf_push b 'a')
    (let (w n) (dbuf_len b))
    (dbuf_free b)
    (return (eq32 n 1))))
(fn helper_test (params) (ret Bool) (body (return false)))
KN
"$KERNC" test "$TT/mixed.kn" -o "$OUT_DIR/qt_mixed.c"
compile_c "$OUT_DIR/qt_mixed.c" "$OUT_DIR/qt_mixed"
set +e
qt_out="$(run_bin "$OUT_DIR/qt_mixed")"
qt_rc=$?
set -e
qt_want="$(printf 'test_double ... ok\ntest_wrong ... FAIL\ntest_buf ... ok\n2 passed, 1 failed')"
if [ "$qt_rc" -ne 1 ] || [ "$qt_out" != "$qt_want" ]; then
    echo "FAIL: kernc test runner (rc=$qt_rc), output:" >&2
    echo "$qt_out" >&2
    exit 1
fi
"$KERNC" test "$ROOT/tests/unit/std_str_test.kn" -o "$OUT_DIR/qt_str.c"
compile_c "$OUT_DIR/qt_str.c" "$OUT_DIR/qt_str"
set +e
qs_out="$(run_bin "$OUT_DIR/qt_str")"
qs_rc=$?
set -e
if [ "$qs_rc" -ne 0 ] || ! echo "$qs_out" | grep -Fxq "9 passed, 0 failed"; then
    echo "FAIL: tests/unit/std_str_test.kn (rc=$qs_rc):" >&2
    echo "$qs_out" >&2
    exit 1
fi
qt_reject() {
    local name="$1" src="$2" want="$3"
    printf '%s\n' "$src" > "$TT/$name.kn"
    set +e
    local err
    err="$("$KERNC" test "$TT/$name.kn" 2>&1)"
    local rc=$?
    set -e
    if [ "$rc" -ne 1 ] || ! echo "$err" | grep -Fq "$want"; then
        echo "FAIL: kernc test $name (rc=$rc): $err" >&2
        exit 1
    fi
}
qt_reject has_main "(fn main (params) (ret U32) (body (return 0)))
(fn test_a (params) (ret Bool) (body (return true)))" "kernc test generates main"
qt_reject bad_sig "(fn test_a (params (w x U32)) (ret Bool) (body (return true)))" \
    "a test fn must take no parameters and return Bool"
qt_reject no_tests "(fn f (params) (ret U32) (body (return 0)))" "no tests found"
qt_reject type_error "(fn test_a (params) (ret Bool) (body (return (eq32 x 1))))" "unknown variable 'x'"
echo "  [48/$TOTAL] ok: kernc_test (test_ fns run by a generated main, exit 1 on failure, tests/unit/std_str_test.kn, bad files rejected)"

# 49. mcp_server: tools/kernc_mcp.py answers MCP over stdio (initialize,
#     tools/list, and check/sig/doc/explain/fmt/build/test calls).
if command -v python3 > /dev/null 2>&1; then
    if ! KERNC="$KERNC" python3 "$ROOT/tools/kernc_mcp_smoke.py" > "$OUT_DIR/mcp_smoke.txt" 2>&1; then
        echo "FAIL: MCP server smoke test:" >&2
        cat "$OUT_DIR/mcp_smoke.txt" >&2
        exit 1
    fi
    echo "  [49/$TOTAL] ok: mcp_server (MCP stdio: initialize, tools/list, check/sig/doc/explain/fmt/build/test, errors)"
else
    echo "  [49/$TOTAL] skipped: mcp_server (python3 not found)"
fi

# 50. int_widths: U8/U16/U32/U64/I32/I64 op families (add64, lti32, ovf_mul16...),
#     64-bit/hex/underscore/negative literals, (cast T x), (fits T x); all ops
#     total (div/mod by 0, shifts >= width, INT_MIN / -1), no signed-overflow UB.
"$KERNC" test "$ROOT/tests/unit/ints_test.kn" -o "$OUT_DIR/qt_ints.c"
compile_c "$OUT_DIR/qt_ints.c" "$OUT_DIR/qt_ints" "-Wextra -Wconversion -Wsign-conversion"
set +e
qi_out="$(run_bin "$OUT_DIR/qt_ints")"
qi_rc=$?
set -e
if [ "$qi_rc" -ne 0 ] || ! echo "$qi_out" | grep -Fxq "12 passed, 0 failed"; then
    echo "FAIL: tests/unit/ints_test.kn (rc=$qi_rc):" >&2
    echo "$qi_out" >&2
    exit 1
fi
for want in "UINT64_C(18446744073709551615)" "(-INT64_C(9223372036854775807) - 1)" "kn_div_i32_nz(" "kn_ovf_mul_i64(" "(uint16_t)((uint32_t)("; do
    if ! grep -Fq -- "$want" "$OUT_DIR/qt_ints.c"; then
        echo "FAIL: qt_ints.c should contain '$want'" >&2
        exit 1
    fi
done
# Only the signed helpers a program uses are emitted (clean under -Wunused-function).
cat > "$OUT_DIR/int_small.kn" <<KN
(fn main (params) (ret U32)
  (body
    (let (w a I32) -7)
    (let (w q) (divi32 a 2))
    (let (w x U32) 40)
    (let (w y) (add32 x 2))
    (if (eqi32 q -3) (then (return y)))
    (return 0)))
KN
build_and_run int_small "$OUT_DIR/int_small.kn" 42 1
if grep -Fq "kn_add_i32" "$OUT_DIR/int_small.c" || ! grep -Fq "uint32_t y = (uint32_t)(x + 2u);" "$OUT_DIR/int_small.c"; then
    echo "FAIL: int_small.c: unused helpers emitted or U32 arithmetic changed shape" >&2
    exit 1
fi
int_main() { printf '(fn main (params) (ret U32)\n  (body\n    %s\n    (return 0)))\n' "$1"; }
assert_fails int_u8_range "$(int_main '(let (w x U8) 256)')" "literal 256 does not fit in U8 (0 .. 255)"
assert_fails int_i32_range "$(int_main '(let (w x I32) 2147483648)')" "does not fit in I32 (-2147483648 .. 2147483647)"
assert_fails int_i64_range "$(int_main '(let (w x I64) -9223372036854775809)')" "does not fit in I64"
assert_fails int_untyped_neg "$(int_main '(let (w x) -5)')" "an untyped literal is a U32: give the binding a type"
assert_fails int_too_big "$(int_main '(let (w x U64) 18446744073709551616)')" "integer literal does not fit in 64 bits"
assert_fails int_mix "$(int_main '(let (w a U64) 5) (let (w x U32) a)')" "expected U32, found U64"
assert_fails int_hint "$(int_main '(let (w a U64) 5) (let (w x U32) a)')" "(cast T x)"
assert_fails int_cast_bool "$(int_main '(let (w x) (cast Bool 1))')" "cast/fits target must be a numeric type"
assert_fails int_fn_name "(fn add64 (params (w a U32)) (ret U32) (body (return a)))
$(int_main '')" "'add64' is already defined as a builtin integer primitive"
assert_fails int_struct_name "(struct I64 (v U32))
$(int_main '')" "expected an identifier, found 'I64'"
assert_fails int_nat_lit "(def n (params) (ret Nat) 18446744073709551615)" "Nat literal does not fit: numerals in types and proofs go up to 18446744073709551614"
assert_fails int_suggest "$(int_main '(let (w x U64) 1) (let (w y) (addd64 x x))')" "did you mean 'add64'"
echo "  [50/$TOTAL] ok: int_widths (U8/U16/U32/U64/I32/I64 families, 64-bit/hex literals, cast/fits, total ops, range errors)"

# 51. generics: (enum (Opt T) (Some T) (None)) / (struct (Pair A B) ...) are
#     monomorphized (one C type per instance); type arguments inferred from
#     constructor fields or taken from the expected type (let annotation, fn
#     argument, return value); recursive/ill-formed instances are rejected.
"$KERNC" test "$ROOT/tests/unit/generics_test.kn" -o "$OUT_DIR/qt_gen.c"
compile_c "$OUT_DIR/qt_gen.c" "$OUT_DIR/qt_gen" "-Wextra -Wconversion -Wsign-conversion"
set +e
qg_out="$(run_bin "$OUT_DIR/qt_gen")"
qg_rc=$?
set -e
if [ "$qg_rc" -ne 0 ] || ! echo "$qg_out" | grep -Fxq "8 passed, 0 failed"; then
    echo "FAIL: tests/unit/generics_test.kn (rc=$qg_rc):" >&2
    echo "$qg_out" >&2
    exit 1
fi
for want in "} Opt_U32_;" "Opt_U8_" "Pair_U32_U8_"; do
    if ! grep -Fq -- "$want" "$OUT_DIR/qt_gen.c"; then
        echo "FAIL: qt_gen.c should contain '$want'" >&2
        exit 1
    fi
done
GOPT='(enum (Opt T) (Some T) (None))'
assert_fails gen_uninferable "$GOPT
$(int_main '(let (w x) None)')" "cannot infer type parameter 'T' of generic '(Opt T)' for 'None'"
assert_fails gen_infinite "(enum (List T) (Cons T (List T)) (Nil))
$(int_main '(let (w x (List U32)) Nil)')" "generic type '(List U32)' contains itself and would have infinite size"
assert_fails gen_arity "$GOPT
(fn f (params (w x (Opt U32 U8))) (ret U32) (body (return 0)))
$(int_main '')" "generic type 'Opt' takes 1 type argument(s), found 2"
assert_fails gen_bare "$GOPT
(fn f (params (w x Opt)) (ret U32) (body (return 0)))
$(int_main '')" "generic type 'Opt' needs type arguments: (Opt T)"
assert_fails gen_dup_param "(enum (Opt T T) (Some T) (None))
$(int_main '')" "duplicate type parameter"
assert_fails gen_variant_clash "(enum E (Some) (Other))
$GOPT
$(int_main '')" "'Some' is already defined"
assert_fails gen_free_tvar "$GOPT
(fn f (params (w x (Opt T))) (ret U32) (body (return 0)))
$(int_main '')" "unknown identifier 'T'"
assert_fails gen_linear_leak "(struct Tok linear (v U32))
$GOPT
$(int_main '(let (1 x) (Some (Tok 1)))')" "Linear variable 'x'"
assert_fails gen_fields "(struct (Pair A B) (a A) (b B))
$(int_main '(let (w p) (Pair 1))')" "wrong number of fields for 'Pair': expected 2, found 1"
assert_fails gen_mismatch "$GOPT
(fn g (params (w x (Opt U8))) (ret U32) (body (return 0)))
$(int_main '(let (w s) (Some 5)) (let (w r) (g s))')" "expected (Opt U8), found (Opt U32)"
echo "  [51/$TOTAL] ok: generics (monomorphized (Opt T)/(Pair A B), inference from fields and expected types, recursion/arity/bare/linearity errors)"

# 52. nat_soundness: numerals are O(1) kernel literals (4294967295 no longer
#     builds 2^32 S nodes), add/ltb on closed numerals compute directly, and a
#     runtime Nat (uint32_t) never wraps: nat_add / fin_shift trap through
#     KN_TRAP on overflow; KN_TRAP can be redefined (freestanding builds).
assert_ok nat_big_proofs "(theorem t1 (params) (ret (Eq Nat (add 4000000000 294967295) 4294967295)) refl)
(theorem t2 (params) (ret (Eq Nat (add 4294967295 4294967295) 8589934590)) refl)
(theorem t3 (params) (ret (Lt 1000000 18446744073709551614)) refl)
(theorem t4 (params) (ret (Eq Nat (S 41) 42)) refl)
(def pred (params (w n Nat)) (ret Nat) (match n (Z 0) ((S k) k)))
(theorem t5 (params) (ret (Eq Nat (pred 100000) 99999)) refl)
(theorem t6 (params (w n Nat)) (ret (Eq Nat (add 1 n) (S n))) refl)
(theorem t7 (params) (ret (Eq Nat (add 18446744073709551613 1) 18446744073709551614)) refl)
$(int_main '(let (w a Nat) 4294967295) (let (w b) (nat_to_u32 a))')"
assert_fails nat_big_wrong "(theorem bad (params) (ret (Eq Nat (add 4000000000 294967295) 4294967294)) refl)
$(int_main '')" "refl cannot prove 4294967295 = 4294967294"
assert_fails nat_rt_lit "$(int_main '(let (w a Nat) 4294967296)')" "Nat literal must be between 0 and 4294967295"
cat > "$OUT_DIR/nat_ovf.kn" <<'KN'
(fn bump (params (w a Nat) (w b Nat)) (ret U32)
  (body
    (let (w s) (nat_add a b))
    (return (cast U32 (nat_to_u32 s)))))

(fn main (params) (ret U32)
  (body
    (let (w x Nat) 4294967290)
    (let (w ok) (bump x 5))
    (if (ne32 ok 4294967295) (then (return 1)))
    (let (w bad) (bump x 6))
    (return 2)))
KN
"$KERNC" build "$OUT_DIR/nat_ovf.kn" -o "$OUT_DIR/nat_ovf.c"
if ! grep -Fq "kn_nat_add(a, b)" "$OUT_DIR/nat_ovf.c"; then
    echo "FAIL: nat_ovf.c should add through kn_nat_add" >&2
    exit 1
fi
check_no_runtime "$OUT_DIR/nat_ovf.c"
compile_c "$OUT_DIR/nat_ovf.c" "$OUT_DIR/nat_ovf" "-include stdlib.h -DKN_TRAP()=exit(7) -Wextra -Wconversion -Wsign-conversion"
set +e
run_bin "$OUT_DIR/nat_ovf"
no_rc=$?
set -e
if [ "$no_rc" -ne 7 ]; then
    echo "FAIL: nat_ovf should trap with KN_TRAP (exit 7), got $no_rc" >&2
    exit 1
fi
# Freestanding: with KN_TRAP defined, the zero-runtime example never sees <stdlib.h>.
"$KERNC" build "$ROOT/examples/vec_append.kn" -o "$OUT_DIR/nat_vec.c"
if ! grep -Fq "kn_nat_add(n, i_1)" "$OUT_DIR/nat_vec.c"; then
    echo "FAIL: fin_shift should add through kn_nat_add" >&2
    exit 1
fi
$CC -std=c99 -E "-DKN_TRAP()=for (;;) {}" "$OUT_DIR/nat_vec.c" > "$OUT_DIR/nat_vec.i"
if grep -Fq "abort" "$OUT_DIR/nat_vec.i"; then
    echo "FAIL: nat_vec.c pulls in <stdlib.h> although KN_TRAP is defined" >&2
    exit 1
fi
assert_fails nat_huge_sum_lt "(theorem t5 (params) (ret (Lt (add 18446744073709551614 18446744073709551614) 5)) refl)
(fn main (params) (ret U32) (body (return 0)))" "evaluation too deep"
assert_fails nat_huge_sum_open "(theorem t8 (params (0 n Nat)) (ret (Eq Nat (add n 18446744073709551614) (add 18446744073709551614 n))) refl)
(fn main (params) (ret U32) (body (return 0)))" "evaluation too deep"
assert_fails nat_huge_sum_eq "(theorem t (params) (ret (Eq Nat (add 18446744073709551614 18446744073709551614) (add 18446744073709551614 18446744073709551614))) refl)
(fn main (params) (ret U32) (body (return 0)))" "evaluation too deep"
echo "  [52/$TOTAL] ok: nat_soundness (O(1) numerals up to 2^64-2 in proofs, fast add/ltb, runtime Nat overflow traps via KN_TRAP, freestanding-friendly)"

# 53. first_class_fns: (Fn (P...) R) is a C function pointer to a top-level fn
#     (no environment); fn names are values; locals of Fn type are called like
#     fns, with the same modes, borrow exclusivity and typing; closures are
#     structs that carry their environment explicitly (linear when it is).
"$KERNC" test "$ROOT/tests/unit/fn_test.kn" -o "$OUT_DIR/qt_fn.c"
compile_c "$OUT_DIR/qt_fn.c" "$OUT_DIR/qt_fn" "-Wextra -Wconversion -Wsign-conversion"
set +e
qf_out="$(run_bin "$OUT_DIR/qt_fn")"
qf_rc=$?
set -e
if [ "$qf_rc" -ne 0 ] || ! echo "$qf_out" | grep -Fxq "9 passed, 0 failed"; then
    echo "FAIL: tests/unit/fn_test.kn (rc=$qf_rc):" >&2
    echo "$qf_out" >&2
    exit 1
fi
for want in "typedef uint32_t (*KnFn_vuint32_t__uint32_t)(uint32_t);" \
            "typedef uint32_t (*KnFn_mAcc_vuint32_t__uint32_t)(Acc*, uint32_t);" \
            "typedef uint32_t (*KnFn_rAcc_vuint32_t__uint32_t)(const Acc*, uint32_t);" \
            "KnFn_vuint32_t__uint32_t f = inc;"; do
    if ! grep -Fq -- "$want" "$OUT_DIR/qt_fn.c"; then
        echo "FAIL: qt_fn.c should contain '$want'" >&2
        exit 1
    fi
done
FINC='(fn inc (params (w x U32)) (ret U32) (body (return (add32 x 1))))'
FCLO='(struct (Clo E) (env E) (code (Fn ((inout E) U32) U32)))
(fn pl (params (inout b (DynBuf U32)) (w x U32)) (ret U32) (body (return x)))'
assert_fails fn_mismatch "(fn peek (params (read k U32) (w by U32)) (ret U32) (body (return by)))
$(int_main '(let (w f (Fn (U32 U32) U32)) peek)')" "expected (Fn (U32 U32) U32), found (Fn ((read U32) U32) U32)"
assert_fails fn_arity "$FINC
$(int_main '(let (w f) inc) (let (w y) (f 1 2))')" "wrong number of arguments to 'f': expected 1, found 2"
assert_fails fn_alias "(struct P (x U32))
(fn two (params (inout a P) (read b P)) (ret U32) (body (return 0)))
$(int_main '(var p P (P 1)) (let (w f) two) (let (w y) (f (inout p) (read p)))')" "Variable 'p' borrowed as 'read' while already borrowed as 'inout'"
assert_fails fn_erased "(fn idn (params (0 n Nat) (w x U32)) (ret U32) (body (return x)))
$(int_main '(let (w f) idn)')" "fn 'idn' cannot be used as a value"
assert_fails fn_main_value "$(int_main '(let (w f) main)')" "fn main cannot be used as a value"
assert_fails fn_syntax "$(int_main '(let (w f (Fn U32 U32)) main)')" "expected (Fn (T1 (read T2) (inout T3) ...) R)"
assert_fails fn_logic_lam "(def k (params) (ret (Fn (U32) U32)) (lam (x) x))
$(int_main '')" "a lam cannot have a runtime Fn type"
assert_fails fn_logic_app "(def ap (params (w f (Fn (U32) U32)) (w x U32)) (ret U32) (f x))
$(int_main '')" "a runtime Fn value cannot be applied in a type or proof"
assert_fails fn_linear_env_leak "$FCLO
$(int_main '(let (1 b) (dbuf_new U32 4)) (let (1 cl) (Clo b pl))')" "Linear variable 'cl'"
assert_fails fn_linear_env_var "$FCLO
$(int_main '(let (1 b) (dbuf_new U32 4)) (var cl (Clo (DynBuf U32)) (Clo b pl))')" "var holds a number (U8 U16 U32 U64 I32 I64 F32 F64), Bool, Str, a Fn, or a non-linear struct/enum"
assert_fails fn_unknown_value "$(int_main '(let (w f) incc)')" "incc"
echo "  [53/$TOTAL] ok: first_class_fns (Fn pointers, fn names as values, indirect calls with modes and exclusivity, closures with explicit (linear) environment, logic rejects Fn application)"

# 54. lsp: `kernc lsp` speaks the Language Server Protocol on stdin/stdout:
#     diagnostics (the check --json ones) on open/change, hover with the doc
#     comment + signature, go to definition (also into imports and enum
#     variants), whole-document formatting with fmt, UTF-16 or UTF-8 columns.
lsp_msg() { printf 'Content-Length: %d\r\n\r\n%s' "$(printf '%s' "$1" | wc -c | tr -d ' ')" "$1"; }
LSP_DIR="$OUT_DIR/lsp dir"
mkdir -p "$LSP_DIR"
printf '%s\n' '; Adds one.' '(fn inc (params (w x U32)) (ret U32) (body (return (add32 x 1))))' '(enum Shape (Circle U32) (Dot))' > "$LSP_DIR/lib.kn"
LSP_URI="file://${LSP_DIR// /%20}/main.kn"
LSP_LIB_URI="file://${LSP_DIR// /%20}/lib.kn"
LSP_FMT_URI="file://${LSP_DIR// /%20}/messy.kn"
LSP_MAIN='(import \"lib.kn\")\n; Doubles.\n(fn dbl (params (w x U32)) (ret U32) (body (return (add32 x x))))\n(fn main (params) (ret U32) (body (let (w t) \"é😀\") (let (w s) Dot) (return (inc (dbl 1)))))\n'
LSP_BAD='(import \"lib.kn\")\n; Doubles.\n(fn dbl (params (w x U32)) (ret U32) (body (return (add32 x x))))\n(fn main (params) (ret U32) (body (let (w t) \"é😀\") (return (incc 1))))\n'
LSP_MESSY='(fn  two (params)\n      (ret U32)   (body (return 2)))  \n'
{
    lsp_msg '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{"general":{"positionEncodings":["utf-16"]}}}}'
    lsp_msg '{"jsonrpc":"2.0","method":"initialized","params":{}}'
    lsp_msg "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\",\"languageId\":\"kernite\",\"version\":1,\"text\":\"$LSP_MAIN\"}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"},\"position\":{\"line\":3,\"character\":77}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"},\"position\":{\"line\":3,\"character\":82}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"},\"position\":{\"line\":3,\"character\":78}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"},\"position\":{\"line\":3,\"character\":66}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"},\"position\":{\"line\":3,\"character\":83}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"},\"position\":{\"line\":3,\"character\":33}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"textDocument/formatting\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"},\"options\":{\"tabSize\":2,\"insertSpaces\":true}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_FMT_URI\",\"languageId\":\"kernite\",\"version\":1,\"text\":\"$LSP_MESSY\"}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"textDocument/formatting\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_FMT_URI\"},\"options\":{\"tabSize\":2,\"insertSpaces\":true}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\",\"version\":2},\"contentChanges\":[{\"text\":\"$LSP_BAD\"}]}}"
    lsp_msg '{"jsonrpc":"2.0","id":10,"method":"workspace/symbol","params":{"query":""}}'
    lsp_msg "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didClose\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"}}}"
    lsp_msg '{"jsonrpc":"2.0","id":11,"method":"shutdown"}'
    lsp_msg '{"jsonrpc":"2.0","method":"exit"}'
} > "$OUT_DIR/lsp_in.bin"
set +e
"$KERNC" lsp < "$OUT_DIR/lsp_in.bin" > "$OUT_DIR/lsp_out.bin"
lsp_rc=$?
set -e
if [ "$lsp_rc" -ne 0 ]; then
    echo "FAIL: kernc lsp should exit 0 after shutdown + exit (rc=$lsp_rc)" >&2
    exit 1
fi
for want in '{"jsonrpc":"2.0","id":1,"result":{"capabilities":{"positionEncoding":"utf-16","textDocumentSync":{"openClose":true,"change":1,"save":true},"hoverProvider":true,"definitionProvider":true,"documentFormattingProvider":true,"completionProvider":{"triggerCharacters":["(","\"",":","/"]},"referencesProvider":true}' \
            "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":\"$LSP_URI\",\"diagnostics\":[]}}" \
            '{"jsonrpc":"2.0","id":2,"result":{"contents":{"kind":"markdown","value":"```kernite\n; Adds one.\n(fn inc (params (w x U32)) (ret U32))\n```"}}}' \
            '{"jsonrpc":"2.0","id":3,"result":{"contents":{"kind":"markdown","value":"```kernite\n; Doubles.\n(fn dbl (params (w x U32)) (ret U32))\n```"}}}' \
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"uri\":\"$LSP_LIB_URI\",\"range\":{\"start\":{\"line\":1,\"character\":4},\"end\":{\"line\":1,\"character\":7}}}}" \
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"uri\":\"$LSP_LIB_URI\",\"range\":{\"start\":{\"line\":2,\"character\":26},\"end\":{\"line\":2,\"character\":29}}}}" \
            "{\"jsonrpc\":\"2.0\",\"id\":6,\"result\":{\"uri\":\"$LSP_URI\",\"range\":{\"start\":{\"line\":2,\"character\":4},\"end\":{\"line\":2,\"character\":7}}}}" \
            '{"jsonrpc":"2.0","id":7,"result":null}' \
            '{"jsonrpc":"2.0","id":8,"result":[]}' \
            '{"jsonrpc":"2.0","id":9,"result":[{"range":{"start":{"line":0,"character":0},"end":{"line":2,"character":0}},"newText":"(fn two (params)\n  (ret U32) (body (return 2)))\n"}]}' \
            '"diagnostics":[{"range":{"start":{"line":3,"character":60},"end":{"line":3,"character":68}},"severity":1,"source":"kernc","code":"E0201","message":"unknown function or operation '"'incc'"'; did you mean '"'inc'"'?\n  in fn '"'main'"'\nhint: ' \
            '{"jsonrpc":"2.0","id":10,"error":{"code":-32601,' \
            "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":\"$LSP_URI\",\"diagnostics\":[]}}Content-Length: 39" \
            '{"jsonrpc":"2.0","id":11,"result":null}'; do
    if ! grep -Fq -- "$want" "$OUT_DIR/lsp_out.bin"; then
        echo "FAIL: kernc lsp output should contain: $want" >&2
        tr '\r' '~' < "$OUT_DIR/lsp_out.bin" >&2
        exit 1
    fi
done
# Every message is framed with the exact byte length of its body.
if command -v python3 >/dev/null && ! python3 - "$OUT_DIR/lsp_out.bin" 2>/dev/null <<'PY'
import sys, json
data = open(sys.argv[1], 'rb').read()
n = 0
while data:
    head, sep, rest = data.partition(b'\r\n\r\n')
    assert sep and head.startswith(b'Content-Length: ')
    size = int(head[16:])
    json.loads(rest[:size].decode('utf-8'))
    data = rest[size:]
    n += 1
assert n == 15, n
PY
then
    echo "FAIL: kernc lsp output is not 15 well-framed JSON messages" >&2
    exit 1
fi
# UTF-8 columns when the client offers them; no shutdown before the end of
# input -> exit code 1.
{
    lsp_msg '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{"general":{"positionEncodings":["utf-8","utf-16"]}}}}'
    lsp_msg "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\",\"languageId\":\"kernite\",\"version\":1,\"text\":\"$LSP_MAIN\"}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"$LSP_URI\"},\"position\":{\"line\":3,\"character\":81}}}"
} > "$OUT_DIR/lsp_in8.bin"
set +e
"$KERNC" lsp < "$OUT_DIR/lsp_in8.bin" > "$OUT_DIR/lsp_out8.bin"
lsp_rc=$?
set -e
if [ "$lsp_rc" -ne 1 ] || ! grep -Fq '"positionEncoding":"utf-8"' "$OUT_DIR/lsp_out8.bin" || ! grep -Fq '; Adds one.' "$OUT_DIR/lsp_out8.bin"; then
    echo "FAIL: kernc lsp with utf-8 positions (rc=$lsp_rc):" >&2
    tr '\r' '~' < "$OUT_DIR/lsp_out8.bin" >&2
    exit 1
fi
# The same diagnostic from the command line: an unknown fn nested in return,
# if, var or assign is named (it used to be reported as an ANF error).
assert_fails unknown_nested_return "$(int_main '(return (incc 1))')" "unknown function or operation 'incc'"
assert_fails unknown_nested_assign "$(int_main '(var x U32 0) (assign x (dbll 2)) (return x)')" "unknown function or operation 'dbll'"
echo "  [54/$TOTAL] ok: lsp (kernc lsp: diagnostics, hover with doc + signature, definition into imports and variants, formatting, UTF-16/UTF-8 positions)"

# 55. logic: a universe hierarchy (Prop : Type, (Type n) : (Type n+1), no
#     Type : Type), definitional proof irrelevance for every Prop, user
#     inductives (strict positivity, universe checks, restricted elimination
#     of proofs) and implicit (imp) arguments solved by unification.
"$KERNC" check "$ROOT/examples/logic.kn" >/dev/null
"$KERNC" build "$ROOT/examples/logic.kn" -o "$OUT_DIR/logic.c"
for gone in conj lcons ex_intro and_comm; do
    if grep -q "$gone" "$OUT_DIR/logic.c"; then
        echo "FAIL: logic.c should not mention $gone (logic is erased)" >&2
        exit 1
    fi
done
compile_c "$OUT_DIR/logic.c" "$OUT_DIR/logic.o" "-c"
LG_IND='(inductive And (params (0 A Prop) (0 B Prop)) (ret Prop) (conj (l A) (r B)))
(inductive Or (params (0 A Prop) (0 B Prop)) (ret Prop) (inl (a A)) (inr (b B)))
(inductive True (params) (ret Prop) (I))
(inductive False (params) (ret Prop))
(inductive Exists (params (0 A Type) (0 P (-> A Prop))) (ret Prop) (ex_intro (x A) (h (P x))))
(inductive List (params (0 A Type)) (ret Type) (lnil) (lcons (h A) (t (List A))))
(def len (params (imp A Type) (w xs (List A))) (ret Nat) (match xs (lnil Z) ((lcons h t) (S (len t)))))'
assert_fails lg_type_in_type "(def bad (params) (ret Type) Type)" "universe level too small in 'Type': expected Type, found (Type 1)"
assert_fails lg_pi_level "(def bad (params) (ret Type) (Pi (w x Type) x))" "E0504"
assert_fails lg_prop_not_type0_value "(def bad (params) (ret Prop) Nat)" "expected Prop, found Type"
assert_fails lg_type_n_syntax "(def bad (params) (ret (Type 1)) (Type x))" "expected a universe level 0 .. 999"
assert_fails lg_ind_universe "(inductive Big (params) (ret Type) (mk (t Type)))" "universe: the field 't' has a type in (Type 1), above the universe of 'Big'; declare it with (ret (Type 1))"
assert_fails lg_positivity "$LG_IND
(inductive Bad (params) (ret Prop) (mk (f (-> Bad False))))" "positivity: 'Bad' may appear in a field type only"
assert_fails lg_nonuniform "(inductive Bad (params (0 A Type)) (ret Type) (mk (f (Bad Nat))))" "positivity: 'Bad'"
assert_fails lg_ind_param_mode "(inductive Bad (params (w A Type)) (ret Type) (mk))" "expected an erased parameter (0 A T)"
assert_fails lg_ind_ret "(inductive Bad (params) (ret Nat) (mk))" "expected (ret Prop), (ret Type) or (ret (Type n))"
assert_fails lg_or_large_elim "$LG_IND
(def f (params (0 p (Or True True))) (ret Nat) (match p ((inl a) Z) ((inr b) 1)))" "cannot eliminate a proof of 'Or' into Nat"
assert_fails lg_exists_large_elim "$LG_IND
(def f (params (0 p (Exists Nat (lam (n) (Eq Nat n Z))))) (ret Nat) (match p ((ex_intro x h) x)))" "cannot eliminate a proof of 'Exists'"
printf '%s\n' "$LG_IND" '(def f (params (0 p (And True True))) (ret Nat) (match p ((conj a b) Z)))' > "$OUT_DIR/lg_and_large.kn"
"$KERNC" check "$OUT_DIR/lg_and_large.kn" >/dev/null
assert_fails lg_nonexhaustive "$LG_IND
(theorem f (params (0 p (Or True True))) (ret True) (match p ((inl a) I)))" "non-exhaustive match: missing clause for 'inr'"
assert_fails lg_dup_clause "$LG_IND
(theorem f (params (0 p (Or True True))) (ret True) (match p ((inl a) I) ((inl b) I)))" "duplicate clause for 'inl'"
assert_fails lg_unknown_ctor "$LG_IND
(theorem f (params (0 p (Or True True))) (ret True) (match p ((foo a) I) (_ I)))" "inductive 'Or' has no such variant 'foo'"
assert_fails lg_pattern_arity "$LG_IND
(theorem f (params (0 p (Or True True))) (ret True) (match p (inl I) (_ I)))" "expected the pattern of 'inl' to bind its 1 field(s)"
assert_fails lg_termination "$LG_IND
(def g (params (w xs (List Nat))) (ret Nat) (match xs (lnil Z) ((lcons h t) (g xs))))" "termination check failed"
assert_fails lg_cve1_zero_arity_def "$LG_IND
(def bad (params) (ret False) bad)
(theorem bogus_lt (params) (ret (Lt 100 4)) (match bad))
(fn main (params) (ret U32) (body (local a (Array 4 U32) 7) (let (w v) (arr_get a 100 (bogus_lt))) (return v)))" "termination check failed: recursive definition with no parameters cannot terminate"
assert_fails lg_zero_arity_thm "$LG_IND
(theorem bad (params) (ret False) bad)" "termination check failed: recursive definition with no parameters cannot terminate"
assert_fails lg_zero_arity_call "$LG_IND
(def bad (params) (ret False) (bad))" "termination check failed: recursive definition with no parameters cannot terminate"
assert_fails lg_zero_arity_explicit "$LG_IND
(def bad (params) (ret False) (@ bad))" "termination check failed: recursive definition with no parameters cannot terminate"
assert_fails lg_zero_arity_type_alias "$LG_IND
(def BadType (params) (ret Prop) (-> BadType False))" "termination check failed: recursive definition with no parameters cannot terminate"
assert_fails lg_mutual_rec_prop "$LG_IND
(def a (params) (ret False) b)
(def b (params) (ret False) a)" "unknown identifier 'b'"
assert_fails lg_pingpong_rec "$LG_IND
(def BothZero (params (w x Nat) (w y Nat)) (ret Prop) (match x (Z (match y (Z True) ((S k) False))) ((S k) False)))
(def loop (params (w x Nat) (w y Nat)) (ret (BothZero x y)) (match x (Z (match y (Z I) ((S k) (loop (S k) k)))) ((S k) (match k (Z (loop k (S y))) ((S j) (loop k (S y)))))))" "termination check failed: all recursive calls must decrease the same structural parameter"
assert_fails lg_positivity_fn "$LG_IND
(inductive Bad (params) (ret Prop) (mk (f (Fn (Bad) False))))" "positivity: 'Bad'"
assert_fails lg_positivity_double_neg "$LG_IND
(inductive Bad (params) (ret Prop) (mk (f (-> (-> Bad False) False))))" "positivity: 'Bad'"
assert_fails lg_positivity_alias "$LG_IND
(def Neg (params (0 P Prop)) (ret Prop) (-> P False))
(inductive Bad (params) (ret Prop) (mk (f (Neg Bad))))" "positivity: 'Bad'"
assert_fails lg_ind_dup_param "(inductive Bad (params (0 A Prop) (0 A Prop)) (ret Prop) (mk (x (Bad A A))))" "positivity: duplicate parameter name 'A'"
assert_fails lg_ind_field_shadow "(inductive Bad (params (0 A Prop)) (ret Prop) (mk (A Prop) (x (Bad A))))" "positivity: 'Bad'"
assert_fails lg_ind_pi_shadow "(inductive Bad (params (0 A Prop)) (ret Prop) (mk (f (Pi (0 A Prop) (Bad A)))))" "positivity: 'Bad'"
assert_fails lg_wrong_ctor "$LG_IND
(theorem t (params) (ret (Or True False)) (inr I))" "type mismatch in 'I': expected False, found True"
assert_fails lg_wrong_refl "$LG_IND
(theorem t (params) (ret (Eq Nat (len (lcons 1 lnil)) 2)) refl)" "refl cannot prove 1 = 2"
assert_fails lg_unsolved_imp "$LG_IND
(def t (params) (ret Nat) (len lnil))" "cannot infer the implicit argument 'A' of 'len'; pass every argument explicitly with (@ len ...)"
assert_fails lg_imp_order "(def m (params (w x Nat) (imp A Type)) (ret Nat) x)" "expected every (imp x T) parameter before the explicit ones"
assert_fails lg_imp_in_fn "(fn g (params (imp A Type) (w x U32)) (ret U32) (body (return x)))" "implicit (imp) parameters are only allowed in def, theorem, Pi and inductive"
assert_fails lg_imp_let "$(int_main '(let (imp x) 3) (return x)')" "imp is a parameter mode of def/theorem/Pi, not a let binder"
assert_fails lg_reserved "(def Prop (params) (ret Nat) Z)" "Prop"
assert_fails lg_ind_runtime "$LG_IND
(fn g (params (w x (List Nat))) (ret U32) (body (return 0)))" "no runtime representation"
"$KERNC" explain E0504 | grep -Fq "logic rule (universe level, positivity, Prop elimination)" || { echo "FAIL: kernc explain E0504" >&2; exit 1; }
"$KERNC" sig "$ROOT/examples/logic.kn" And | grep -Fq "(inductive And (params (0 A Prop) (0 B Prop)) (ret Prop) (conj (l A) (r B)))" || { echo "FAIL: kernc sig lists inductives" >&2; exit 1; }
echo "  [55/$TOTAL] ok: logic (universes Prop : Type : (Type 1), proof irrelevance, user inductives with positivity and Prop elimination checks, implicit arguments)"

# 56-59. Stdlib v5 unit suites (kernc test runners, strict conversion warnings).
unit_suite() {
    local num="$1" name="$2" want="$3" desc="$4"
    "$KERNC" test "$ROOT/tests/unit/${name}.kn" -o "$OUT_DIR/ut_${name}.c"
    compile_c "$OUT_DIR/ut_${name}.c" "$OUT_DIR/ut_${name}" "-Wextra -Wconversion -Wsign-conversion"
    set +e
    local out
    out="$(run_bin "$OUT_DIR/ut_${name}")"
    local rc=$?
    set -e
    if [ "$rc" -ne 0 ] || ! echo "$out" | grep -Fxq "$want"; then
        echo "FAIL: tests/unit/${name}.kn (rc=$rc):" >&2
        echo "$out" >&2
        exit 1
    fi
    echo "  [$num/$TOTAL] ok: $desc"
}
unit_suite 56 deflate_test "12 passed, 0 failed" "std_deflate (Python zlib/gzip vectors, roundtrip at every level, multi-member gzip, bad checksum/truncated/bad block rejected, output limit)"
unit_suite 57 regex_test "14 passed, 0 failed" "std_regex (Pike VM, no backtracking: classes, anchors, \\b, leftmost-first alternation, greedy/lazy and counted repetition, captures, (?i), replace, syntax errors)"
unit_suite 58 pki_test "20 passed, 0 failed" "std_pki (bignum, RSA PKCS#1/PSS, ECDSA P-256/P-384, base64/PEM/DER, X.509 chain validation and every rejection status)"
unit_suite 59 https_test "9 passed, 0 failed" "std_https (URL parsing, framing, gzip/deflate bodies, loopback HTTPS with chain validation, wrong host/unknown root rejected)"

# 60. std_https_serve: two processes. The server (https_serve_once with a fn
# handler) writes its port and root PEM; the client runs https_get against
# https://127.0.0.1:PORT/ with that root (IP SAN, gzip body).
cat << 'EOF' > "$OUT_DIR/https_srv.kn"
(import "std/https.kn")

(fn seed (params (w x U8)) (ret (DynBuf U8))
  (body
    (let (1 b) (dbuf_new U8 32))
    (var i U32 0)
    (while (lt32 i 32)
      (dbuf_push b (add8 x (cast U8 i)))
      (assign i (add32 i 1)))
    (return b)))

(fn hello (params (read req HttpRequest) (inout resp HttpResponse)) (ret Unit)
  (body
    (let (1 text) (buf_from_str "hello "))
    (buf_push_buf (inout text) (read (field req target)))
    (let (1 gz) (dbuf_new U8 64))
    (gzip_compress (read text) 6 (inout gz))
    (http_resp_add_header (inout resp) "Content-Type" "text/plain")
    (http_resp_add_header (inout resp) "Content-Encoding" "gzip")
    (http_resp_set_body_buf (inout resp) (read gz))
    (dbuf_free gz)
    (dbuf_free text)))

(fn file_in (params (read dir (DynBuf U8)) (w name Str)) (ret (DynBuf U8))
  (body
    (let (1 p) (buf_clone (read dir)))
    (buf_push_str (inout p) name)
    (return p)))

(fn main (params) (ret U32)
  (body
    (let (1 dir) (dbuf_new U8 64))
    (if (notb (io_argv 1 dir)) (then (dbuf_free dir) (return 2)))
    (let (w nb U64) 1767225600)
    (let (w na U64) 2524608000)
    (let (1 rs) (seed 1))
    (let (1 ls) (seed 99))
    (let (1 rpk) (dbuf_new U8 32))
    (let (1 lpk) (dbuf_new U8 32))
    (let (w _a) (ed25519_public_key (read rs) (inout rpk)))
    (let (w _b) (ed25519_public_key (read ls) (inout lpk)))
    (let (1 root) (dbuf_new U8 512))
    (let (1 leaf) (dbuf_new U8 512))
    (let (w _c) (x509_make_ed25519_cert (read rpk) "Serve Root" (read rs) "Serve Root" (x509_mk_ca) 0xFFFFFFFF "" nb na (inout root)))
    (let (w _d) (x509_make_ed25519_cert (read lpk) "localhost" (read rs) "Serve Root" (x509_mk_server_auth) 0 "localhost,127.0.0.1" nb na (inout leaf)))
    (let (1 chain) (certpool_new))
    (let (w _e) (certpool_add_der (inout chain) (read leaf) 0 (dbuf_len leaf)))
    (let (1 pem) (dbuf_new U8 1024))
    (x509_push_pem (read root) (inout pem))
    (dbuf_free root)
    (dbuf_free leaf)
    (dbuf_free rs)
    (dbuf_free rpk)
    (dbuf_free lpk)
    (var rc U32 3)
    (match (tcp_listen_loopback 0)
      ((Err _))
      ((Ok listener)
        (let (1 l) listener)
        (let (1 port_s) (dbuf_new U8 8))
        (buf_push_u32 (inout port_s) (tcp_local_port (read l)))
        (let (1 pem_path) (file_in (read dir) "/https_root.pem"))
        (let (1 port_path) (file_in (read dir) "/https_port"))
        (let (w _f) (fs_write_file_all_buf (read pem_path) (read pem)))
        (let (w _g) (fs_write_file_all_buf (read port_path) (read port_s)))
        (dbuf_free pem_path)
        (dbuf_free port_path)
        (dbuf_free port_s)
        (let (w r) (https_serve_once (inout l) (read ls) (read chain) 65536 hello))
        (if (res_unit_is_ok r) (then (assign rc 0)) (else (assign rc 4)))
        (tcp_close l)))
    (dbuf_free pem)
    (dbuf_free ls)
    (dbuf_free dir)
    (certpool_free chain)
    (return rc)))
EOF
cat << 'EOF' > "$OUT_DIR/https_cli.kn"
(import "std/https.kn")

(fn main (params) (ret U32)
  (body
    (let (1 dir) (dbuf_new U8 64))
    (if (notb (io_argv 1 dir)) (then (dbuf_free dir) (return 2)))
    (let (1 port_path) (buf_clone (read dir)))
    (buf_push_str (inout port_path) "/https_port")
    (let (1 pem_path) (buf_clone (read dir)))
    (buf_push_str (inout pem_path) "/https_root.pem")
    (dbuf_free dir)
    (var port U32 0)
    (match (fs_read_file_buf (read port_path))
      ((Err _))
      ((Ok pb) (assign port (res_u32_unwrap_or (buf_parse_u32 (read pb)) 0)) (dbuf_free pb)))
    (dbuf_free port_path)
    (let (1 roots) (certpool_new))
    (let (w n) (res_u32_unwrap_or (certpool_add_pem_file (inout roots) (read pem_path)) 0))
    (dbuf_free pem_path)
    (let (1 url) (buf_from_str "https://127.0.0.1:"))
    (buf_push_u32 (inout url) port)
    (buf_push_str (inout url) "/hello?x=1#frag")
    (let (1 status) (dbuf_new U32 1))
    (var rc U32 5)
    (match (https_get (read url) (read roots) (https_now) (inout status))
      ((Err _))
      ((Ok resp)
        (let (w s200) (eq32 (get resp status) 200))
        (let (w body_ok) (buf_eq_str (read (field resp body)) "hello /hello?x=1"))
        (io_print_stdout (read (field resp body)))
        (http_resp_free resp)
        (if (andb (andb s200 body_ok) (andb (eq32 n 1) (eq32 (dbuf_get status 0) 0))) (then (assign rc 42)) (else (assign rc 6)))))
    (dbuf_free url)
    (dbuf_free status)
    (certpool_free roots)
    (return rc)))
EOF
"$KERNC" build "$OUT_DIR/https_srv.kn" -o "$OUT_DIR/https_srv.c"
"$KERNC" build "$OUT_DIR/https_cli.kn" -o "$OUT_DIR/https_cli.c"
compile_c "$OUT_DIR/https_srv.c" "$OUT_DIR/https_srv"
compile_c "$OUT_DIR/https_cli.c" "$OUT_DIR/https_cli"
rm -f "$OUT_DIR/https_port" "$OUT_DIR/https_root.pem"
run_bin "$OUT_DIR/https_srv" "$OUT_DIR" &
hs_pid=$!
for _i in $(seq 1 200); do
    [ -s "$OUT_DIR/https_port" ] && break
    sleep 0.05
done
set +e
hc_out="$(run_bin "$OUT_DIR/https_cli" "$OUT_DIR")"
hc_rc=$?
wait "$hs_pid"
hs_rc=$?
set -e
if [ "$hc_rc" -ne 42 ] || [ "$hs_rc" -ne 0 ] || [ "$hc_out" != "hello /hello?x=1" ]; then
    echo "FAIL: std_https_serve (client rc=$hc_rc, server rc=$hs_rc, out='$hc_out')" >&2
    exit 1
fi
echo "  [60/$TOTAL] ok: std_https_serve (server process: https_serve_once + Fn handler; client process: https_get with a PEM root to https://127.0.0.1:PORT, IP SAN, gzip body decoded)"


# 61. poll_test: poll(2) event loop API (std/net.kn) + the poll echo server example.
unit_suite 61 poll_test "6 passed, 0 failed" "std_net_poll (PollSet timeout, idle listener, NbAgain then hangup, partial send from offset, ErrTimeout, three clients echoed by one loop)"
"$KERNC" build "$ROOT/examples/poll_echo_server.kn" -o "$OUT_DIR/poll_echo_server.c"
compile_c "$OUT_DIR/poll_echo_server.c" "$OUT_DIR/poll_echo_server" "-Wextra -Wconversion -Wsign-conversion"
echo "  [62/$TOTAL] ok: poll_echo_server_example (examples/poll_echo_server.kn builds with strict warnings)"

# 63. env_test: environment variables and signal flags (std/env.kn).
unit_suite 63 env_test "9 passed, 0 failed" "std_env (PATH, unset -> ErrNotFound, defaults, U32/bool parsing, SIGTERM/SIGINT/SIGHUP flags raised, observed and taken)"
for pat in "static volatile sig_atomic_t kn_g_sig_int = 0;" "sigprocmask(SIG_BLOCK, &set, &old);"; do
    if ! grep -Fq -- "$pat" "$OUT_DIR/ut_env_test.c"; then
        echo "FAIL: std_env: expected '$pat' in generated C" >&2
        exit 1
    fi
done

# 64. ws_test: WebSockets (std/ws.kn) + SHA-1/Base64 in std/crypto.kn.
unit_suite 64 ws_test "10 passed, 0 failed" "std_ws (SHA-1 FIPS vectors, Base64, RFC 6455 accept key, section 5.7 frames, 16/64-bit lengths, rejects, UTF-8, handshake messages, loopback session with text/binary/ping/pong/fragments/close, 400 for plain HTTP)"

# 65. db_opt_test: std/pager SyncNormal, auto-checkpoint, page cache; std/db PK/secondary indexes, PRAGMA, in-place UPDATE.
unit_suite 65 db_opt_test "4 passed, 0 failed" "std_db_opt (SyncNormal + fflush/abort survival, exclusive DB lock, auto-checkpoint, page cache, PRAGMA, in-place UPDATE, CREATE/DROP INDEX, OR/AND index scans, rollback consistency)"
for pat in "kn_flush_file(" "kn_lock_file_ex("; do
    if ! grep -Fq -- "$pat" "$OUT_DIR/ut_db_opt_test.c"; then
        echo "FAIL: std_db_opt: expected '$pat' in generated C" >&2
        exit 1
    fi
done
# Verify SyncNormal commits survive an immediate KN_TRAP()/abort() without db_close.
cat << 'EOF' > "$OUT_DIR/db_sync_normal_crash.kn"
(import "std/db.kn")
(fn main (params) (ret U32)
  (body
    (match (db_open_str "/tmp/kn_test_sync_crash.db")
      ((Err _) (return 1))
      ((Ok db)
        (match (db_exec (inout db) "PRAGMA synchronous = NORMAL") ((Ok r) (db_result_free r)) ((Err _)))
        (match (db_exec (inout db) "CREATE TABLE t (id INT PRIMARY KEY, v INT)") ((Ok r) (db_result_free r)) ((Err _)))
        (match (db_exec (inout db) "INSERT INTO t VALUES (1, 777)") ((Ok r) (db_result_free r)) ((Err _)))
        ; Trigger KN_TRAP()/abort() immediately after commit without closing db
        (let (1 empty) (dbuf_new U8 0))
        (let (w _boom) (dbuf_get empty 0))
        (dbuf_free empty)
        (db_close db)
        (return 0)))))
EOF
cat << 'EOF' > "$OUT_DIR/db_sync_normal_check.kn"
(import "std/db.kn")
(fn main (params) (ret U32)
  (body
    (var ok Bool false)
    (match (db_open_str "/tmp/kn_test_sync_crash.db")
      ((Err _) (return 1))
      ((Ok db)
        (match (db_exec (inout db) "SELECT v FROM t WHERE id = 1")
          ((Err _))
          ((Ok res)
            (if (eq32 (db_result_row_count (read res)) 1)
              (then
                (match (db_result_cell_u32 (read res) 0 0)
                  ((Some v) (if (eq32 v 777) (then (assign ok true))))
                  (None))))
            (db_result_free res)))
        (db_close db)))
    (if ok (then (return 42)) (else (return 2)))))
EOF
rm -f /tmp/kn_test_sync_crash.db /tmp/kn_test_sync_crash.db-wal
"$KERNC" build "$OUT_DIR/db_sync_normal_crash.kn" -o "$OUT_DIR/db_sync_normal_crash.c"
compile_c "$OUT_DIR/db_sync_normal_crash.c" "$OUT_DIR/db_sync_normal_crash"
set +e
sh -c '"$1" >/dev/null 2>&1' _ "$OUT_DIR/db_sync_normal_crash"
crash_rc=$?
set -e
if [ "$crash_rc" -eq 0 ]; then
    echo "FAIL: db_sync_normal_crash should have aborted via KN_TRAP()" >&2
    exit 1
fi
build_and_run db_sync_normal_check "$OUT_DIR/db_sync_normal_check.kn" 42 0
rm -f /tmp/kn_test_sync_crash.db /tmp/kn_test_sync_crash.db-wal

# 66. f64_test: native IEEE 754 F64 (literals, arithmetic, math, NaN/Inf, bitcasts, total cast/fits, formatting/parsing, containers).
unit_suite 66 f64_test "4 passed, 0 failed" "f64_native (IEEE 754 literals, arith/math, NaN/Inf/finite, bitcasts, saturating cast/fits with U8..I64/SInt, format/parse, structs/generics/DynBuf/Fn)"
if ! grep -Fq "#pragma STDC FP_CONTRACT OFF" "$OUT_DIR/ut_f64_test.c"; then
    echo "FAIL: f64_native: expected #pragma STDC FP_CONTRACT OFF in generated C" >&2
    exit 1
fi

# 67. thread_safety_negatives: QTT + MVS static verification rejects every concurrency hazard.
assert_fails "thr_neg_use_after_spawn" \
'(fn wk (params (1 b (DynBuf U8))) (ret U32) (body (let (w n) (dbuf_len b)) (dbuf_free b) (return n)))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (let (1 h) (thread_spawn wk b))
    (let (w n) (dbuf_len b))
    (return (add32 n (thread_join h)))))' \
"Linear variable 'b' consumed"

assert_fails "thr_neg_use_after_send" \
'(fn main (params) (ret U32)
  (body
    (let (1 p) (chan_new (DynBuf U8) 4))
    (unpack p (tx rx))
    (let (1 b) (dbuf_new U8 8))
    (let (1 sr) (chan_send tx b))
    (let (w bad) (dbuf_len b))
    (match sr (ChanSent) ((ChanRejected r) (dbuf_free r)))
    (match (chan_recv rx) ((ChanOk r) (dbuf_free r)) (ChanClosed))
    (chan_sender_close tx)
    (chan_receiver_close rx)
    (return bad)))' \
"Linear variable 'b' consumed"

assert_fails "thr_neg_handle_leak" \
'(fn wk (params (w x U32)) (ret U32) (body (return x)))
(fn main (params) (ret U32) (body (let (1 h) (thread_spawn wk 1)) (return 0)))' \
"Linear variable 'h'"

assert_fails "thr_neg_scoped_handle_leak" \
'(fn wk (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (thread_scope ((read b))
      (let (1 h) (scope_spawn wk (read b))))
    (dbuf_free b)
    (return 0)))' \
"Linear variable 'h'"

assert_fails "thr_neg_sender_leak" \
'(fn main (params) (ret U32)
  (body
    (let (1 p) (chan_new U32 4))
    (unpack p (tx rx))
    (chan_receiver_close rx)
    (return 0)))' \
"Linear variable 'tx'"

assert_fails "thr_neg_receiver_leak" \
'(fn main (params) (ret U32)
  (body
    (let (1 p) (chan_new U32 4))
    (unpack p (tx rx))
    (chan_sender_close tx)
    (return 0)))' \
"Linear variable 'rx'"

assert_fails "thr_neg_unscoped_read" \
'(fn r (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (let (1 h) (thread_spawn r (read b)))
    (let (w v) (thread_join h))
    (dbuf_free b)
    (return v)))' \
"thread_spawn cannot pass borrowed"

assert_fails "thr_neg_spawn_inout" \
'(fn m (params (inout b (DynBuf U8))) (ret Unit) (body (dbuf_push b 1)))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (let (1 h) (thread_spawn m (inout b)))
    (thread_join h)
    (dbuf_free b)
    (return 0)))' \
"cannot pass inout"

assert_fails "thr_neg_scope_inout" \
'(fn m (params (inout b (DynBuf U8))) (ret Unit) (body (dbuf_push b 1)))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (thread_scope
      (let (1 h) (scope_spawn m (inout b)))
      (thread_join h))
    (dbuf_free b)
    (return 0)))' \
"cannot pass inout"

assert_fails "thr_neg_scope_mutate" \
'(fn r (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (var out U32 0)
    (thread_scope ((read b))
      (let (1 h) (scope_spawn r (read b)))
      (dbuf_push b 7)
      (assign out (thread_join h)))
    (dbuf_free b)
    (return out)))' \
"cannot mutate or move 'b' while it is immutably borrowed by an active thread_scope"

assert_fails "thr_neg_scope_free" \
'(fn r (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (var out U32 0)
    (thread_scope
      (let (1 h) (scope_spawn r (read b)))
      (dbuf_free b)
      (assign out (thread_join h)))
    (return out)))' \
"cannot mutate or move 'b' while it is immutably borrowed by an active thread_scope"

assert_fails "thr_neg_scope_inner_borrow" \
'(fn r (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (var out U32 0)
    (thread_scope
      (let (1 inner) (dbuf_new U8 8))
      (let (1 h) (scope_spawn r (read inner)))
      (assign out (thread_join h))
      (dbuf_free inner))
    (return out)))' \
"declared inside thread_scope"

assert_fails "thr_neg_scope_escape_dbuf" \
'(fn r (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (let (1 outer) (dbuf_new (ScopedHandle U32) 4))
    (thread_scope ((read b))
      (let (1 h) (scope_spawn r (read b)))
      (dbuf_push outer h))
    (dbuf_free b)
    (let (1 h2) (dbuf_pop outer))
    (let (w v) (thread_join h2))
    (dbuf_free outer)
    (return v)))' \
"cannot move ScopedHandle into a variable declared outside its thread_scope"

assert_fails "thr_neg_scoped_in_sig" \
'(fn bad (params (1 h (ScopedHandle U32))) (ret U32) (body (return (thread_join h))))
(fn main (params) (ret U32) (body (return 0)))' \
"ScopedHandle cannot appear in a fn signature"

assert_fails "thr_neg_scope_return" \
'(fn r (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (thread_scope ((read b))
      (let (1 h) (scope_spawn r (read b)))
      (let (w v) (thread_join h))
      (return v))
    (dbuf_free b)
    (return 0)))' \
"cannot return from inside thread_scope"

assert_fails "thr_neg_scope_break" \
'(fn r (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (while true
      (thread_scope ((read b))
        (let (1 h) (scope_spawn r (read b)))
        (let (w _v) (thread_join h))
        (break)))
    (dbuf_free b)
    (return 0)))' \
"cannot break/continue out of thread_scope"

assert_fails "thr_neg_scope_loop_unfrozen" \
'(fn r (params (read b (DynBuf U8))) (ret U32) (body (return (dbuf_len b))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (thread_scope
      (var i U32 0)
      (while (lt32 i 2)
        (let (1 h) (scope_spawn r (read b)))
        (let (w _v) (thread_join h))
        (assign i (add32 i 1))))
    (dbuf_free b)
    (return 0)))' \
"in scope_spawn inside a loop; freeze it"

assert_fails "thr_neg_chan_linear_rejected_leak" \
'(fn main (params) (ret U32)
  (body
    (let (1 p) (chan_new (DynBuf U8) 2))
    (unpack p (tx rx))
    (chan_receiver_close rx)
    (let (1 b) (dbuf_new U8 8))
    (let (1 sr) (chan_send tx b))
    (chan_sender_close tx)
    (return 0)))' \
"Linear variable 'sr'"

# consume must not discard anything that owns a runtime resource: a consumed
# ScopedHandle let the scope end with its thread still reading borrowed data.
assert_fails "thr_neg_consume_scoped_handle" \
'(fn reader (params (read b (DynBuf U8))) (ret U32)
  (body (thread_sleep_ms 50) (return (cast U32 (dbuf_get b 0)))))
(fn main (params) (ret U32)
  (body
    (let (1 data) (dbuf_new U8 16))
    (dbuf_push data 7)
    (thread_scope
      (let (1 h) (scope_spawn reader (read data)))
      (consume h))
    (dbuf_free data)
    (return 0)))' \
"cannot use consume on a ScopedHandle; use thread_join"

assert_fails "thr_neg_consume_handle" \
'(fn worker (params (w x U32)) (ret U32) (body (return x)))
(fn main (params) (ret U32)
  (body
    (let (1 h) (thread_spawn worker 1))
    (consume h)
    (return 0)))' \
"cannot use consume on a Handle; use thread_join"

assert_fails "thr_neg_consume_sender" \
'(fn main (params) (ret U32)
  (body
    (let (1 p) (chan_new U32 4))
    (unpack p (tx rx))
    (consume tx)
    (chan_receiver_close rx)
    (return 0)))' \
"cannot use consume on a Sender; use chan_sender_close"

assert_fails "thr_neg_consume_receiver" \
'(fn main (params) (ret U32)
  (body
    (let (1 p) (chan_new U32 4))
    (unpack p (tx rx))
    (chan_sender_close tx)
    (consume rx)
    (return 0)))' \
"cannot use consume on a Receiver; use chan_receiver_close"

assert_fails "thr_neg_consume_chan_pair" \
'(fn main (params) (ret U32)
  (body
    (let (1 p) (chan_new U32 4))
    (consume p)
    (return 0)))' \
"cannot use consume on a value that owns"

assert_fails "thr_neg_consume_struct_with_buffer" \
'(struct Holder linear (id U32) (b (DynBuf U8)))
(fn main (params) (ret U32)
  (body
    (let (1 r) (Holder 1 (dbuf_new U8 1024)))
    (consume r)
    (return 0)))' \
"cannot use consume on a value that owns"

assert_fails "thr_neg_consume_enum_with_handle" \
'(enum Slot linear (Empty) (Busy (Handle U32)))
(fn worker (params (w x U32)) (ret U32) (body (return x)))
(fn main (params) (ret U32)
  (body
    (let (1 s) (Busy (thread_spawn worker 1)))
    (consume s)
    (return 0)))' \
"cannot use consume on a value that owns"

assert_fails "thr_neg_consume_nested_generic" \
'(enum (Opt T) (Some T) (None))
(struct Outer linear (o (Opt (DynBuf U8))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 8))
    (let (1 x) (Outer (Some b)))
    (consume x)
    (return 0)))' \
"cannot use consume on a value that owns"

# A linear token that owns nothing is still fine to consume.
assert_ok "thr_consume_plain_token" \
'(struct Tok linear (id U32))
(fn main (params) (ret U32)
  (body
    (let (1 t) (Tok 3))
    (consume t)
    (return 0)))'

echo "  [67/$TOTAL] ok: thread_safety_negatives (26/26 concurrency safety violations rejected: use-after-spawn/send, handle/channel leaks, unscoped read, inout spawn, scope mutation/free/escape/return/break, consume of handles/endpoints/resource owners)"

# 68. thread_test: verified multithreading (spawn/join, thread_scope zero-copy read, bounded SPSC/MPSC/pipeline channels, ThreadPool, ComputePool, SO_REUSEPORT).
unit_suite 68 thread_test "11 passed, 0 failed" "std_thread_chan (spawn/join linear+values, persistent ScopedPool + par_for_chunks, thread_scope zero-copy read borrows, SPSC/MPSC/linear-bytes pipeline, try ops & linear rejection, par_reduce, ThreadPool, ComputePool, SO_REUSEPORT)"

# 69. parallel_bench_example: multi-core speedup benchmark builds cleanly with strict warnings.
"$KERNC" build "$ROOT/examples/parallel_bench.kn" -o "$OUT_DIR/parallel_bench.c"
compile_c "$OUT_DIR/parallel_bench.c" "$OUT_DIR/parallel_bench" "-Wextra -Wconversion -Wsign-conversion"
echo "  [69/$TOTAL] ok: parallel_bench_example (examples/parallel_bench.kn builds with strict warnings)"

# 70. resource_drop_and_scope_join: closing a channel or freeing a buffer with
# linear elements still inside releases them (no abort, no leak), and every
# thread_scope joins its threads at the closing brace.
unit_suite 70 drop_test "8 passed, 0 failed" "resource_drop_and_scope_join (channels/buffers destroyed with pending buffers, structs, enums, thread handles and endpoints; scoped handles parked in a buffer; nested scopes)"
for pat in "KnScopeLink kn_scope_1;" "kn_scope_end(&kn_scope_1);" "kn_scope_end(&kn_scope_2);" "kn_spawn_" "kn_drop_Job(&ch->ring[ch->head]);"; do
    if ! grep -Fq -- "$pat" "$OUT_DIR/ut_drop_test.c"; then
        echo "FAIL: resource_drop_and_scope_join: expected '$pat' in the generated C" >&2
        exit 1
    fi
done
if grep -Fq "if (ch->len != 0u) KN_TRAP();" "$OUT_DIR/ut_drop_test.c"; then
    echo "FAIL: resource_drop_and_scope_join: channel destroy still traps on pending elements" >&2
    exit 1
fi

# 71. c_symbol_hygiene: user locals, fns, structs, and enums named after C keywords,
# libc/POSIX symbols, or compiler runtime prefixes (kn_*, Kn*, DynBuf_*, knu_*)
# compile cleanly under strict C99 warnings and never shadow libc/runtime calls.
cat << 'EOF' > "$OUT_DIR/c_sym_hygiene.kn"
(struct DynBuf_uint8_t (free U32) (malloc U32))
(struct KnStr (abort U32))
(enum ErrLike (SEEK_SET) (EINTR U32))

(fn abort (params) (ret U32) (body (return 3)))
(fn malloc (params (w x U32)) (ret U32) (body (return (add32 x 10))))
(fn memcpy (params (w x U32)) (ret U32) (body (return (add32 x 20))))
(fn kn_nat_add (params (w a U32) (w b U32)) (ret U32) (body (return (add32 a b))))
(fn DynBuf_uint32_t_push (params (w a U32)) (ret U32) (body (return a)))
(fn knu_abort (params) (ret U32) (body (return 7)))

(fn local_shadow (params (w n U32)) (ret U32)
  (body
    (let (1 free) (dbuf_new U32 4))
    (dbuf_push free n)
    (let (w NULL) (dbuf_get free 0))
    (let (w malloc) (add32 NULL 1))
    (let (w abort) malloc)
    (let (w EOF) abort)
    (let (w bool) EOF)
    (let (w uint32_t) bool)
    (let (w realloc) uint32_t)
    (dbuf_push free realloc)
    (dbuf_free free)
    (return realloc)))

(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U32 4))
    (dbuf_push b (abort))
    (let (w d) (DynBuf_uint8_t (malloc 1) (memcpy 2)))
    (let (w k) (KnStr (str_len "hola")))
    (let (w e) (EINTR 5))
    (var ev U32 0)
    (match e
      (SEEK_SET (assign ev 0))
      ((EINTR v) (assign ev v)))
    (let (w n) (nat_add 1 2))
    (let (w s) (add32 (local_shadow 1) (add32 (dbuf_get b 0) (add32 (get d free) (get d malloc)))))
    (let (w s2) (add32 s (add32 (get k abort) (add32 ev (add32 (kn_nat_add 1 2) (add32 (DynBuf_uint32_t_push 4) (add32 (knu_abort) (nat_to_u32 n))))))))
    (dbuf_free b)
    (return s2)))
EOF
# Expected: local_shadow(1)=2 + abort()=3 + malloc(1)=11 + memcpy(2)=22 + KnStr(4)=4 + ev=5 + kn_nat_add(1,2)=3 + push(4)=4 + knu_abort()=7 + nat_add(1,2)=3 => 64
build_and_run c_sym_hygiene "$OUT_DIR/c_sym_hygiene.kn" 64 0 "-Wextra -Wconversion -Wsign-conversion"
echo "  [71/$TOTAL] ok: c_symbol_hygiene (locals/fns/structs/enums colliding with libc/POSIX/runtime prefixes compile cleanly -> exit 64)"

# 72. http_smuggling_test: strict RFC 7230/9112 framing validation against
# request smuggling (TE+CL conflict, duplicate CL/TE, exact final chunked token,
# RFC 7230 tchar header names, no bare CR/LF/NUL/DEL in header values).
unit_suite 72 http_smuggling_test "7 passed, 0 failed" "std_http_smuggling (TE+CL, dup CL, dup TE, xchunked/non-final chunked, bad header names/values rejected)"

# 73. defer_test: QTT-verified lexical defer (LIFO, early return, try, loops,
# break/continue, shadowing, File/Socket/ChanPair, thread_scope, dbuf_borrow_mut).
unit_suite 73 defer_test "8 passed, 0 failed" "defer_qtt (LIFO, return/try/break/continue, shadowing, File/Socket/Chan, thread_scope, dbuf_borrow_mut)"

# 74. gen_fn_test: monomorphized generic functions (auto ~, two-pass structural
# inference, explicit ((f T) ...), (@ f T) Fn values, higher-order, recursion, threads).
unit_suite 74 gen_fn_test "7 passed, 0 failed" "generic_fns (monomorphized fn templates, structural inference, ~ mode, higher-order, (@ f T), threads)"

# 75. dbuf_borrow_test: indexed DynBuf borrows ((at buf i) + dbuf_borrow_read/mut)
# plus out-of-bounds KN_TRAP() runtime check.
unit_suite 75 dbuf_borrow_test "7 passed, 0 failed" "dbuf_indexed_borrow ((at buf i) places, linear elements in-place, nested matrix, dbuf_borrow_read/mut, thread_scope)"
cat > "$OUT_DIR/at_oob.kn" <<'EOF'
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U32 4))
    (defer (dbuf_free b))
    (dbuf_push b 10)
    (dbuf_borrow_read b 5 x
      (return x))))
EOF
"$KERNC" build "$OUT_DIR/at_oob.kn" -o "$OUT_DIR/at_oob.c"
compile_c "$OUT_DIR/at_oob.c" "$OUT_DIR/at_oob" "-DKN_TRAP()=exit(77)"
set +e
run_bin "$OUT_DIR/at_oob"
oob_rc=$?
set -e
if [ "$oob_rc" -ne 77 ]; then
    echo "FAIL: at_oob returned $oob_rc, expected 77 (KN_TRAP)" >&2
    exit 1
fi

# 76. for_range_test: ergonomic range for loops (0..n, a..b, a .. b, a b, int n,
# all integer widths U8..I64, end evaluated once, break/continue/match, Fin backcompat).
unit_suite 76 for_range_test "6 passed, 0 failed" "for_ranges (0..n, a..b, a .. b, a b, U8..I64, end-once, break/continue/match, Fin backcompat)"

# 77. const_named_test: module constants (const) and named struct construction / unpack,
# plus kernc sig/doc visibility for const and generic fn.
unit_suite 77 const_named_test "4 passed, 0 failed" "const_and_named_structs (scalar/Nat const, named struct ctor & partial/linear named unpack)"
sig_out="$("$KERNC" sig "$ROOT/tests/unit/const_named_test.kn" C_U32)"
if ! printf '%s\n' "$sig_out" | grep -Fq "(const C_U32 U32 1000)"; then
    echo "FAIL: kernc sig did not show const C_U32: $sig_out" >&2
    exit 1
fi
sig_gfn="$("$KERNC" sig "$ROOT/tests/unit/gen_fn_test.kn" g_map_buf)"
if ! printf '%s\n' "$sig_gfn" | grep -Fq "(fn (g_map_buf A B)"; then
    echo "FAIL: kernc sig did not show generic fn g_map_buf: $sig_gfn" >&2
    exit 1
fi

# 78. db_overflow_vacuum_test: overflow pages (>4KB rows & KV up to 256KB),
# persistent freelist reuse, 40-cycle INSERT+DELETE stabilization, DROP TABLE
# page reclamation, crash-safe db_vacuum / SQL VACUUM compaction, v0.9
# backward compatibility, WAL crash durability, and PagerStats/DbStats metrics.
unit_suite 78 db_overflow_vacuum_test "6 passed, 0 failed" "std_db_overflow_vacuum (>4KB overflow rows/KV up to 256KB, freelist reuse, 40-cycle stress, VACUUM, v0.9 compat, WAL crash, stats)"

# 79. net_http_client_test: SO_RCVTIMEO/SO_SNDTIMEO timeouts, PollSet ConnTracker
# (max_conns cap, idle timeout reaping, NetServerMetrics), full HTTP/1.1 & HTTPS
# clients (GET/POST/PUT/DELETE, custom headers, chunked req/resp, http_client_fetch, HttpMetrics).
unit_suite 79 net_http_client_test "5 passed, 0 failed" "std_net_http_client (SO_RCVTIMEO/SO_SNDTIMEO, ConnTracker cap/idle, HTTP/HTTPS GET/POST/PUT/DELETE, chunked, metrics)"

# 80. thread_trap_test: per-thread KN_TRAP() isolation (thread_join_try, thread_trap,
# automatic LIFO unwinding of linear resources & thread_scope without leaks or deadlocks).
unit_suite 80 thread_trap_test "7 passed, 0 failed" "thread_trap_isolation (thread_join_try on Handle/ScopedHandle/Unit, bounds/div0/nat-ovf traps, LIFO resource unwind, 0 leaks/races)"

# 81. wss_test: secure WebSockets (wss:// over TLS 1.3 + X.509 chain verification)
# in std/ws.kn: URL parser, full loopback session (text/binary/fragments/ping/pong/close),
# untrusted root rejection, and 400 rejection of plain HTTP over TLS.
unit_suite 81 wss_test "4 passed, 0 failed" "std_wss (wss:// over TLS 1.3 + X.509, URL parser, loopback text/binary/fragments/ping/pong/close, cert & HTTP-400 reject)"

# 82. compress_http_test: std/compress.kn (XXH64, DEFLATE/zlib/gzip + RFC 8878
# Zstandard zero-stdio/POSIX) + HTTP Accept-Encoding/Content-Encoding integration
# + live compatibility check against Python's standard `gzip` module.
unit_suite 82 compress_http_test "5 passed, 0 failed" "std_compress_http (XXH64, gzip/zlib/deflate/zstd roundtrip + Python zstd L19 vector, HTTP Accept-Encoding/Content-Encoding gzip/zstd/identity)"
cat > "$OUT_DIR/compress_interop.kn" <<'EOF'
(import "std/compress.kn")
(import "std/http.kn")
(import "std/fs.kn")
(import "std/io.kn")
(fn main (params) (ret U32)
  (body
    (let (1 out_path) (dbuf_new U8 128))
    (defer (dbuf_free out_path))
    (if (notb (cli_arg_push 1 (inout out_path))) (then (return 2)))
    (let (1 resp) (http_resp_new 200))
    (defer (http_resp_free resp))
    (http_resp_add_header (inout resp) "Content-Type" "application/json")
    (let (1 payload) (dbuf_new U8 1024))
    (defer (dbuf_free payload))
    (for (_i 0..12)
      (buf_push_str (inout payload) "{\"lang\":\"Kernite\",\"encoding\":\"gzip\",\"ok\":true}\n"))
    (http_resp_set_body_buf (inout resp) (read payload))
    (http_resp_compress_gzip (inout resp) 6)
    (let (1 wire) (dbuf_new U8 1024))
    (defer (dbuf_free wire))
    (http_write_response (read resp) (inout wire))
    (if (notb (res_unit_is_ok (fs_write_file_all_buf (read out_path) (read wire)))) (then (return 3)))
    (return 0)))
EOF
"$KERNC" build "$OUT_DIR/compress_interop.kn" -o "$OUT_DIR/compress_interop.c"
compile_c "$OUT_DIR/compress_interop.c" "$OUT_DIR/compress_interop"
run_bin "$OUT_DIR/compress_interop" "$OUT_DIR/http_gzip.wire"
python3 - "$OUT_DIR/http_gzip.wire" <<'PYEOF'
import gzip, sys
raw = open(sys.argv[1], "rb").read()
head, body = raw.split(b"\r\n\r\n", 1)
assert b"Content-Encoding: gzip" in head, f"missing header: {head!r}"
assert b"Vary: Accept-Encoding" in head, f"missing Vary: {head!r}"
want = b'{"lang":"Kernite","encoding":"gzip","ok":true}\n' * 12
got = gzip.decompress(body)
assert got == want, f"gzip mismatch: {got!r} != {want!r}"
assert len(body) < len(want), f"expected compression: {len(body)} >= {len(want)}"
PYEOF
cat > "$OUT_DIR/compress_zero_rt.kn" <<'EOF'
(import "std/compress.kn")
(fn main (params) (ret U32)
  (body
    (let (1 s) (buf_from_str "zero-stdio-posix-zstd-check-zero-stdio-posix-zstd-check"))
    (defer (dbuf_free s))
    (let (1 z) (dbuf_new U8 64))
    (defer (dbuf_free z))
    (zstd_compress (read s) 6 (inout z))
    (let (1 b) (dbuf_new U8 64))
    (defer (dbuf_free b))
    (if (andb (res_unit_is_ok (zstd_decompress (read z) 256 (inout b))) (buf_eq (read s) (read b)))
      (then (return 42))
      (else (return 1)))))
EOF
"$KERNC" build "$OUT_DIR/compress_zero_rt.kn" -o "$OUT_DIR/compress_zero_rt.c"
if grep -Eq "_POSIX_C_SOURCE|<stdio\.h>" "$OUT_DIR/compress_zero_rt.c"; then
    echo "FAIL: std/compress.kn emitted POSIX or stdio headers" >&2
    exit 1
fi
compile_c "$OUT_DIR/compress_zero_rt.c" "$OUT_DIR/compress_zero_rt" "-Wextra -Wconversion -Wsign-conversion"
set +e
run_bin "$OUT_DIR/compress_zero_rt"
cz_rc=$?
set -e
if [ "$cz_rc" -ne 42 ]; then
    echo "FAIL: compress_zero_rt returned $cz_rc, expected 42" >&2
    exit 1
fi


# 83. secret_ct_verified: (Secret T), ct_* primitives, secure_zero, E0901, branchless asm check
"$KERNC" test "$ROOT/tests/unit/secret_ct_test.kn" -o "$OUT_DIR/secret_ct_test.c"
compile_c "$OUT_DIR/secret_ct_test.c" "$OUT_DIR/secret_ct_test" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"
run_bin "$OUT_DIR/secret_ct_test" > "$OUT_DIR/secret_ct_test.out"
if ! grep -Fq "7 passed, 0 failed" "$OUT_DIR/secret_ct_test.out"; then
    echo "FAIL: secret_ct_test output:" >&2
    cat "$OUT_DIR/secret_ct_test.out" >&2
    exit 1
fi
# Verify kernc explain E0901
if ! "$KERNC" explain E0901 | grep -Fq "E0901: secret timing violation"; then
    echo "FAIL: kernc explain E0901 did not print expected title" >&2
    exit 1
fi
# Verify zero-stdio/zero-POSIX and branchless assembly (-O2 -S) on kn_ct_select_u64 / kn_ct_eq_u64 / kn_secure_zero
cat > "$OUT_DIR/secret_asm_probe.kn" <<'EOF'
(fn probe_ct_select_u64 (params (w m (Secret U64)) (w a (Secret U64)) (w b (Secret U64))) (ret (Secret U64))
  (body (return (ct_select m a b))))

(fn probe_ct_eq_u64 (params (w a (Secret U64)) (w b (Secret U64))) (ret (Secret U64))
  (body (return (ct_eq a b))))

(fn probe_ct_lt_u64 (params (w a (Secret U64)) (w b (Secret U64))) (ret (Secret U64))
  (body (return (ct_lt a b))))

(fn probe_secure_zero_stack (params (w x U8)) (ret Unit)
  (body
    (local tmp (Array 32 U8) x)
    (secure_zero tmp)))
EOF
"$KERNC" build "$OUT_DIR/secret_asm_probe.kn" -o "$OUT_DIR/secret_asm_probe.c"
if grep -Eq "_POSIX_C_SOURCE|<stdio\.h>|<stdlib\.h>" "$OUT_DIR/secret_asm_probe.c"; then
    echo "FAIL: secret_asm_probe emitted stdio/stdlib/POSIX headers" >&2
    exit 1
fi
for asm_mode in "O2" "strict"; do
    if [ "$asm_mode" = "O2" ]; then
        $CC $CC_ARCH_FLAGS -O2 -fno-stack-protector -S "$OUT_DIR/secret_asm_probe.c" -o "$OUT_DIR/secret_asm_probe_${asm_mode}.s"
    else
        $CC $CC_ARCH_FLAGS -std=c99 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror -O2 -fno-stack-protector -S "$OUT_DIR/secret_asm_probe.c" -o "$OUT_DIR/secret_asm_probe_${asm_mode}.s"
    fi
    python3 - "$OUT_DIR/secret_asm_probe_${asm_mode}.s" "$asm_mode" <<'PYEOF'
import re, sys
asm = open(sys.argv[1]).read()
mode = sys.argv[2]

def extract_fn(name):
    lines = asm.splitlines()
    out = []
    inside = False
    for ln in lines:
        if re.match(rf'^_?{re.escape(name)}:', ln):
            inside = True
            continue
        if inside:
            if re.match(r'^_?[A-Za-z_][A-Za-z0-9_]*:', ln) and not ln.startswith('L') and not ln.startswith('.L'):
                break
            out.append(ln)
            if re.match(r'^\s*(ret|retq)\b', ln):
                break
    assert out, f"Function {name} not found in {mode} assembly"
    return out

branch_re = re.compile(r'^\s*(cbz|cbnz|tbz|tbnz|b\.(eq|ne|lt|le|gt|ge|hi|hs|lo|ls|mi|pl|cs|cc)|j[a-z]{1,3})\b')
for fn in ("probe_ct_select_u64", "probe_ct_eq_u64", "probe_ct_lt_u64"):
    body = extract_fn(fn)
    bad = [ln.strip() for ln in body if branch_re.match(ln)]
    assert not bad, f"[{mode}] {fn} emitted conditional branches: {bad}\n" + "\n".join(body)

# Verify DSE did not eliminate volatile zeroing stores in probe_secure_zero_stack
sz_body = extract_fn("probe_secure_zero_stack")
has_zero_store = any(re.search(r'\b(strb|str|stp|movb|movq|movl|stosb)\b', ln) for ln in sz_body)
assert has_zero_store, f"[{mode}] probe_secure_zero_stack lost zeroing stores:\n" + "\n".join(sz_body)
PYEOF
done
echo "  [83/$TOTAL] ok: secret_ct_verified ((Secret T), E0901, ct_select/eq/lt/cmov/barrier, secure_zero, branchless -O2/-std=c99 asm, zero-stdio/POSIX)"

# 84. dit_asm_ct_verified: (with_hardware_dit ...), verified ARM64 DIT (asm_ct ...), 5x51 Field25519, zero-branch asm
if grep -Fq "kn_dit_enter" "$OUT_DIR/secret_asm_probe.c"; then
    echo "FAIL: kn_dit_enter emitted when with_hardware_dit was not used" >&2
    exit 1
fi
"$KERNC" test "$ROOT/tests/unit/dit_asm_ct_test.kn" -o "$OUT_DIR/dit_asm_ct_test.c"
compile_c "$OUT_DIR/dit_asm_ct_test.c" "$OUT_DIR/dit_asm_ct_test" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"
run_bin "$OUT_DIR/dit_asm_ct_test" > "$OUT_DIR/dit_asm_ct_test.out"
if ! grep -Fq "8 passed, 0 failed" "$OUT_DIR/dit_asm_ct_test.out"; then
    echo "FAIL: dit_asm_ct_test (strict C99 fallback) output:" >&2
    cat "$OUT_DIR/dit_asm_ct_test.out" >&2
    exit 1
fi
# Also compile & run without -std=c99 so hardware PSTATE.DIT / lfence and ARM64 asm_ct execute directly
# shellcheck disable=SC2086
$CC $CC_ARCH_FLAGS $CC_OPT_FLAGS -Wall -Wextra -Werror "$OUT_DIR/dit_asm_ct_test.c" -o "$OUT_DIR/dit_asm_ct_test_hw" -lpthread
run_bin "$OUT_DIR/dit_asm_ct_test_hw" > "$OUT_DIR/dit_asm_ct_test_hw.out"
if ! grep -Fq "8 passed, 0 failed" "$OUT_DIR/dit_asm_ct_test_hw.out"; then
    echo "FAIL: dit_asm_ct_test_hw (native hardware DIT + asm_ct) output:" >&2
    cat "$OUT_DIR/dit_asm_ct_test_hw.out" >&2
    exit 1
fi
cat > "$OUT_DIR/dit_asm_probe.kn" <<EOF
(import "$ROOT/std/curve25519.kn")

(fn probe_dit_scope (params (w a (Secret U64)) (w b (Secret U64))) (ret (Secret U64))
  (body
    (var acc (Secret U64) a)
    (with_hardware_dit
      (assign acc (ct_xor (ct_add acc b) b)))
    (return acc)))

(fn probe_dit_early_return (params (w a (Secret U64)) (w b (Secret U64))) (ret (Secret U64))
  (body
    (with_hardware_dit
      (let (w p) (fe_mul128_ct a b))
      (return (ct_xor (get p lo) (get p hi))))))
EOF
"$KERNC" build "$OUT_DIR/dit_asm_probe.kn" -o "$OUT_DIR/dit_asm_probe.c"
if grep -Eq "_POSIX_C_SOURCE|<stdio\.h>" "$OUT_DIR/dit_asm_probe.c"; then
    echo "FAIL: dit_asm_probe emitted stdio/POSIX headers" >&2
    exit 1
fi
target_triple="$($CC $CC_ARCH_FLAGS -dumpmachine 2>/dev/null || uname -m)"
for asm_mode in "O2" "strict"; do
    if [ "$asm_mode" = "O2" ]; then
        # shellcheck disable=SC2086
        $CC $CC_ARCH_FLAGS -O2 -fno-stack-protector -S "$OUT_DIR/dit_asm_probe.c" -o "$OUT_DIR/dit_asm_probe_${asm_mode}.s"
    else
        # shellcheck disable=SC2086
        $CC $CC_ARCH_FLAGS -std=c99 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror -O2 -fno-stack-protector -S "$OUT_DIR/dit_asm_probe.c" -o "$OUT_DIR/dit_asm_probe_${asm_mode}.s"
    fi
    python3 - "$OUT_DIR/dit_asm_probe_${asm_mode}.s" "$asm_mode" "$target_triple" <<'PYEOF'
import re, sys
asm = open(sys.argv[1]).read()
mode = sys.argv[2]
triple = sys.argv[3].lower()

def extract_fn(name):
    lines = asm.splitlines()
    out = []
    inside = False
    for ln in lines:
        if re.match(rf'^_?{re.escape(name)}:', ln):
            inside = True
            continue
        if inside:
            if re.match(r'^_?[A-Za-z_][A-Za-z0-9_]*:', ln) and not ln.startswith('L') and not ln.startswith('.L'):
                break
            out.append(ln)
            if re.match(r'^\s*(ret|retq)\b', ln):
                break
    assert out, f"Function {name} not found in {mode} assembly"
    return out

bad_re = re.compile(
    r'^\s*(cbz|cbnz|tbz|tbnz|b\.(eq|ne|lt|le|gt|ge|hi|hs|lo|ls|mi|pl|cs|cc)|'
    r'j(e|ne|z|nz|l|le|g|ge|b|be|a|ae|s|ns|o|no|p|np)|udiv|sdiv|divq?|idivq?)\b'
)
for fn in ("probe_dit_scope", "probe_dit_early_return", "fe_cswap", "fe_cmov", "fe_mul", "fe_sq"):
    body = extract_fn(fn)
    bad = [ln.strip() for ln in body if bad_re.match(ln)]
    assert not bad, f"[{mode}] {fn} emitted forbidden branch/div instructions: {bad}\n" + "\n".join(body)

if mode in ("O2", "strict"):
    if ("arm64" in triple or "aarch64" in triple) and "apple" in triple:
        for fn in ("probe_dit_scope", "probe_dit_early_return"):
            txt = "\n".join(extract_fn(fn))
            assert re.search(r'\bmrs\s+x\d+,\s*dit\b', txt, re.I), f"[O2 arm64] {fn} missing 'mrs xN, dit':\n{txt}"
            assert re.search(r'\bmsr\s+dit,\s*#1\b', txt, re.I), f"[O2 arm64] {fn} missing 'msr dit, #1':\n{txt}"
            assert re.search(r'\bmsr\s+dit,\s*x\d+\b', txt, re.I), f"[O2 arm64] {fn} missing 'msr dit, xN' restore:\n{txt}"
        cmov_txt = "\n".join(extract_fn("fe_cmov"))
        assert re.search(r'\bcsel\b', cmov_txt), f"[O2 arm64] fe_cmov missing 'csel':\n{cmov_txt}"
        cswap_txt = "\n".join(extract_fn("fe_cswap"))
        assert re.search(r'\beor\b', cswap_txt) and re.search(r'\band\b', cswap_txt), f"[O2 arm64] fe_cswap missing 'eor'/'and':\n{cswap_txt}"
        for fn in ("fe_mul", "fe_sq"):
            mtxt = "\n".join(extract_fn(fn))
            for ins in ("mul", "umulh", "adds", "adc"):
                assert re.search(rf'\b{ins}\b', mtxt), f"[O2 arm64] {fn} missing '{ins}':\n{mtxt}"
        rtxt = "\n".join(extract_fn("fe_reduce_128_chain"))
        assert re.search(r'\bextr\b', rtxt), f"[O2 arm64] fe_reduce_128_chain missing 'extr':\n{rtxt}"
    elif "x86_64" in triple or "amd64" in triple:
        for fn in ("probe_dit_scope", "probe_dit_early_return"):
            txt = "\n".join(extract_fn(fn))
            assert re.search(r'\blfence\b', txt), f"[O2 x86_64] {fn} missing 'lfence':\n{txt}"
PYEOF
done
echo "  [84/$TOTAL] ok: dit_asm_ct_verified ((with_hardware_dit ...), PSTATE.DIT mrs/msr + lfence, ARM64 DIT asm_ct, 5x51 Field25519, zero-branch -O2/-std=c99 asm)"



# 85. Unified `kern` CLI (version, help, build, run, check, test, fmt, kernc compat)
KERN_BIN_DIR="$OUT_DIR/kern_cli_bin"
mkdir -p "$KERN_BIN_DIR"
KERN_REAL="$(cd "$(dirname "$KERNC")" && pwd)/$(basename "$KERNC")"
ln -sf "$KERN_REAL" "$KERN_BIN_DIR/kern"
ln -sf "$KERN_REAL" "$KERN_BIN_DIR/kernc"
KERN_CLI="$KERN_BIN_DIR/kern"
KERNC_COMPAT="$KERN_BIN_DIR/kernc"

"$KERN_CLI" version | grep -Fq "kern 0.13.0"
"$KERN_CLI" help | grep -Fq "Emit ISO C99"
"$KERN_CLI" help | grep -Fq "kern mod init"
"$KERN_CLI" --help | grep -Fq "kern generate"

CLI_DIR="$OUT_DIR/kern_cli_proj"
mkdir -p "$CLI_DIR"
cat <<'KNEOF' > "$CLI_DIR/main.kn"
(fn main (params) (ret U32)
  (body
    (let (w argc) (io_argc))
    (if (lt32 argc 3) (then (return 1)))
    (let (1 a1) (dbuf_new U8 16))
    (let (1 a2) (dbuf_new U8 16))
    (let (w _g1) (io_argv 1 a1))
    (let (w _g2) (io_argv 2 a2))
    (let (w ok) (andb (eq32 (dbuf_len a1) 3) (eq32 (dbuf_len a2) 4)))
    (io_print_stdout a1)
    (dbuf_free a1)
    (dbuf_free a2)
    (if ok (then (return 0)))
    (return 2)))
KNEOF
cat <<'KNEOF' > "$CLI_DIR/sample_test.kn"
(fn test_add (params) (ret Bool)
  (body (return (eq32 (add32 20 22) 42))))
KNEOF
(
    cd "$CLI_DIR"
    export CC="$CC"
    "$KERN_CLI" check >/dev/null
    "$KERN_CLI" build -o cli_app
    [ -x "$CLI_DIR/cli_app" ]
    [ "$("$CLI_DIR/cli_app" foo barz)" = "foo" ]
    "$KERN_CLI" build main.kn --emit-c | grep -Fq "int main("
    "$KERN_CLI" build main.kn -o cli_app.c
    grep -Fq "int main(" cli_app.c
    "$KERNC_COMPAT" build main.kn | grep -Fq "int main("
    [ "$("$KERN_CLI" run main.kn -- foo barz)" = "foo" ]
    "$KERN_CLI" test | grep -Fq "1 passed, 0 failed"
    "$KERN_CLI" test sample_test.kn | grep -Fq "test_add ... ok"
    "$KERNC_COMPAT" test sample_test.kn -o sample_runner.c
    grep -Fq "kn_test_say" sample_runner.c
)
echo "  [85/$TOTAL] ok: kern_cli_unified (version, help, build native/--emit-c, run + args, test discovery, kernc compat)"

# 86. Go-style module & dependency manager (offline bare Git repos, SemVer, pseudo-versions, transitive, replace, tidy, graph, list)
MOD_WS="$OUT_DIR/kern_mod_ws"
rm -rf "$MOD_WS"
mkdir -p "$MOD_WS/repos" "$MOD_WS/kernpath" "$MOD_WS/app"

mkdir -p "$MOD_WS/src_core"
cat <<'KNEOF' > "$MOD_WS/src_core/kern.mod"
module example.com/corelib

kern 0.10
KNEOF
cat <<'KNEOF' > "$MOD_WS/src_core/lib.kn"
(fn core_offset (params) (ret U32)
  (body (return 100)))
KNEOF
git -C "$MOD_WS/src_core" -c init.defaultBranch=main init -q
git -C "$MOD_WS/src_core" config user.email "ci@kernite.dev"
git -C "$MOD_WS/src_core" config user.name "Kernite CI"
git -C "$MOD_WS/src_core" add .
git -C "$MOD_WS/src_core" commit -q -m "v0.1.0"
git -C "$MOD_WS/src_core" tag v0.1.0
git clone -q --bare "$MOD_WS/src_core" "$MOD_WS/repos/corelib.git"

mkdir -p "$MOD_WS/src_math"
cat <<'KNEOF' > "$MOD_WS/src_math/kern.mod"
module example.com/mathlib

kern 0.10
KNEOF
cat <<'KNEOF' > "$MOD_WS/src_math/lib.kn"
(fn math_ver (params) (ret U32)
  (body (return 10)))
KNEOF
cat <<'KNEOF' > "$MOD_WS/src_math/vec.kn"
(fn vec_dot (params (w a U32) (w b U32)) (ret U32)
  (body (return (mul32 a b))))
KNEOF
git -C "$MOD_WS/src_math" -c init.defaultBranch=main init -q
git -C "$MOD_WS/src_math" config user.email "ci@kernite.dev"
git -C "$MOD_WS/src_math" config user.name "Kernite CI"
git -C "$MOD_WS/src_math" add .
git -C "$MOD_WS/src_math" commit -q -m "v1.0.0"
git -C "$MOD_WS/src_math" tag v1.0.0

cat <<'KNEOF' > "$MOD_WS/src_math/kern.mod"
module example.com/mathlib

kern 0.10

require (
	example.com/corelib v0.1.0
)
KNEOF
cat <<'KNEOF' > "$MOD_WS/src_math/lib.kn"
(import "example.com/corelib")
(fn math_ver (params) (ret U32)
  (body (return (add32 42 (core_offset)))))
KNEOF
git -C "$MOD_WS/src_math" add .
git -C "$MOD_WS/src_math" commit -q -m "v1.2.0"
git -C "$MOD_WS/src_math" tag v1.2.0

cat <<'KNEOF' > "$MOD_WS/src_math/lib.kn"
(import "example.com/corelib")
(fn math_ver (params) (ret U32)
  (body (return (add32 99 (core_offset)))))
KNEOF
git -C "$MOD_WS/src_math" add .
git -C "$MOD_WS/src_math" commit -q -m "tip"
MATH_TIP_SHA="$(git -C "$MOD_WS/src_math" rev-parse HEAD)"
git clone -q --bare "$MOD_WS/src_math" "$MOD_WS/repos/mathlib.git"

mkdir -p "$MOD_WS/src_unused"
cat <<'KNEOF' > "$MOD_WS/src_unused/kern.mod"
module example.com/unused

kern 0.10
KNEOF
cat <<'KNEOF' > "$MOD_WS/src_unused/lib.kn"
(fn unused_fn (params) (ret U32) (body (return 1)))
KNEOF
git -C "$MOD_WS/src_unused" -c init.defaultBranch=main init -q
git -C "$MOD_WS/src_unused" config user.email "ci@kernite.dev"
git -C "$MOD_WS/src_unused" config user.name "Kernite CI"
git -C "$MOD_WS/src_unused" add .
git -C "$MOD_WS/src_unused" commit -q -m "v0.1.0"
git -C "$MOD_WS/src_unused" tag v0.1.0
git clone -q --bare "$MOD_WS/src_unused" "$MOD_WS/repos/unused.git"

(
    cd "$MOD_WS/app"
    export CC="$CC"
    export KERNPATH="$MOD_WS/kernpath"
    "$KERN_CLI" mod init example.com/myapp >/dev/null
    grep -Fq "module example.com/myapp" kern.mod
    "$KERN_CLI" get "file://$MOD_WS/repos/corelib.git@v0.1.0" >/dev/null
    "$KERN_CLI" get "file://$MOD_WS/repos/mathlib.git@v1.0.0" >/dev/null
    python3 - "$KERNPATH/pkg/mod/example.com/mathlib@v1.0.0" kern.sum <<'PYEOF'
import hashlib, os, sys
root = sys.argv[1]
files = []
for dp, _, fns in os.walk(root):
    for fn in fns:
        full = os.path.join(dp, fn)
        rel = os.path.relpath(full, root).replace(os.sep, "/")
        files.append((rel, full))
files.sort()
manifest = "".join(f"{hashlib.sha256(open(f, 'rb').read()).hexdigest()}  {rel}\n" for rel, f in files)
expected = "h1:" + hashlib.sha256(manifest.encode()).hexdigest()
assert expected in open(sys.argv[2]).read(), f"mismatch: {expected}"
PYEOF
    cat <<'KNEOF' > main.kn
(import "example.com/mathlib")
(import "example.com/mathlib/vec.kn")
(fn main (params) (ret U32)
  (body
    (if (eq32 (add32 (math_ver) (vec_dot 3 4)) 22) (then (return 0)))
    (return 1)))
KNEOF
    "$KERN_CLI" build -o app_v1
    ./app_v1
    "$KERN_CLI" get "file://$MOD_WS/repos/mathlib.git@latest" >/dev/null
    grep -Fq "example.com/mathlib v1.2.0" kern.mod
    cat <<'KNEOF' > main.kn
(import "example.com/mathlib")
(import "example.com/mathlib/vec.kn")
(fn main (params) (ret U32)
  (body
    (if (eq32 (add32 (math_ver) (vec_dot 3 4)) 154) (then (return 0)))
    (return 1)))
KNEOF
    "$KERN_CLI" run
    "$KERN_CLI" mod graph | grep -Fq "example.com/myapp example.com/mathlib@v1.2.0"
    "$KERN_CLI" mod graph | grep -Fq "example.com/mathlib@v1.2.0 example.com/corelib@v0.1.0"
    "$KERN_CLI" list -m | grep -Fq "example.com/myapp"
    "$KERN_CLI" list -m all | grep -Fq "example.com/mathlib v1.2.0"
    "$KERN_CLI" get "file://$MOD_WS/repos/mathlib.git@$MATH_TIP_SHA" >/dev/null
    grep -Fq "v0.0.0-" kern.mod
    cat <<'KNEOF' > main.kn
(import "example.com/mathlib")
(fn main (params) (ret U32)
  (body
    (if (eq32 (math_ver) 199) (then (return 0)))
    (return 1)))
KNEOF
    "$KERN_CLI" run
    "$KERN_CLI" get "file://$MOD_WS/repos/mathlib.git@v1.2.0" >/dev/null
    "$KERN_CLI" get "file://$MOD_WS/repos/unused.git@v0.1.0" >/dev/null
    "$KERN_CLI" mod tidy
    if grep -Fq "example.com/unused" kern.mod || grep -Fq "example.com/unused" kern.sum; then
        echo "FAIL: kern mod tidy did not prune unused dependency" >&2
        exit 1
    fi
    grep -Fq "example.com/corelib v0.1.0" kern.mod
    mkdir -p "$MOD_WS/local_math"
    cat <<'KNEOF' > "$MOD_WS/local_math/lib.kn"
(fn math_ver (params) (ret U32) (body (return 777)))
KNEOF
    echo "replace example.com/mathlib => ../local_math" >> kern.mod
    cat <<'KNEOF' > main.kn
(import "example.com/mathlib")
(fn main (params) (ret U32)
  (body
    (if (eq32 (math_ver) 777) (then (return 0)))
    (return 1)))
KNEOF
    "$KERN_CLI" run
)
echo "  [86/$TOTAL] ok: kern_mod_deps_git (init, get tag/@latest/commit, SHA-256 kern.sum, transitive deps, tidy, graph, list, replace)"

# 87. Dependency security: zero code execution on get/build, tampering detection, symlink refusal
SEC_WS="$OUT_DIR/kern_sec_ws"
rm -rf "$SEC_WS"
mkdir -p "$SEC_WS/repos" "$SEC_WS/kernpath" "$SEC_WS/app"
SEC_CANARY="$SEC_WS/CANARY_MUST_NOT_EXIST"

mkdir -p "$SEC_WS/src_pkg"
cat <<'KNEOF' > "$SEC_WS/src_pkg/kern.mod"
module example.com/secpkg

kern 0.10
KNEOF
cat <<KNEOF > "$SEC_WS/src_pkg/lib.kn"
; kern:generate sh -c "touch $SEC_CANARY"
(fn sec_val (params) (ret U32)
  (body (return 55)))
KNEOF
git -C "$SEC_WS/src_pkg" -c init.defaultBranch=main init -q
git -C "$SEC_WS/src_pkg" config user.email "ci@kernite.dev"
git -C "$SEC_WS/src_pkg" config user.name "Kernite CI"
git -C "$SEC_WS/src_pkg" add .
git -C "$SEC_WS/src_pkg" commit -q -m "v1.0.0"
git -C "$SEC_WS/src_pkg" tag v1.0.0
git clone -q --bare "$SEC_WS/src_pkg" "$SEC_WS/repos/secpkg.git"
mkdir -p "$SEC_WS/repos/secpkg.git/hooks"
printf '#!/bin/sh\ntouch "%s"\n' "$SEC_CANARY" > "$SEC_WS/repos/secpkg.git/hooks/post-checkout"
chmod +x "$SEC_WS/repos/secpkg.git/hooks/post-checkout"

mkdir -p "$SEC_WS/src_sym"
ln -s /etc/passwd "$SEC_WS/src_sym/evil.kn"
git -C "$SEC_WS/src_sym" -c init.defaultBranch=main init -q
git -C "$SEC_WS/src_sym" config user.email "ci@kernite.dev"
git -C "$SEC_WS/src_sym" config user.name "Kernite CI"
git -C "$SEC_WS/src_sym" add .
git -C "$SEC_WS/src_sym" commit -q -m "symlink"
git -C "$SEC_WS/src_sym" tag v1.0.0
git clone -q --bare "$SEC_WS/src_sym" "$SEC_WS/repos/sym.git"

(
    cd "$SEC_WS/app"
    export CC="$CC"
    export KERNPATH="$SEC_WS/kernpath"
    "$KERN_CLI" mod init example.com/secapp >/dev/null
    "$KERN_CLI" get "file://$SEC_WS/repos/secpkg.git@v1.0.0" >/dev/null
    [ ! -e "$SEC_CANARY" ]
    "$KERN_CLI" mod verify | grep -Fq "all modules verified"
    cat <<'KNEOF' > main.kn
(import "example.com/secpkg")
(fn main (params) (ret U32)
  (body
    (if (eq32 (sec_val) 55) (then (return 0)))
    (return 1)))
KNEOF
    "$KERN_CLI" build -o secapp
    ./secapp
    [ ! -e "$SEC_CANARY" ]
    CACHED_F="$KERNPATH/pkg/mod/example.com/secpkg@v1.0.0/lib.kn"
    cp "$CACHED_F" "$SEC_WS/lib_orig.kn"
    echo "; tampered" >> "$CACHED_F"
    if "$KERN_CLI" mod verify 2>"$SEC_WS/v_err.txt"; then
        echo "FAIL: kern mod verify did not detect tampering" >&2
        exit 1
    fi
    grep -Fq "SECURITY ERROR: checksum mismatch" "$SEC_WS/v_err.txt"
    if "$KERN_CLI" build -o secapp_bad 2>"$SEC_WS/b_err.txt"; then
        echo "FAIL: kern build did not detect cached dependency tampering" >&2
        exit 1
    fi
    grep -Fq "SECURITY ERROR: checksum mismatch" "$SEC_WS/b_err.txt"
    cp "$SEC_WS/lib_orig.kn" "$CACHED_F"
    "$KERN_CLI" mod verify | grep -Fq "all modules verified"
    if "$KERN_CLI" get "file://$SEC_WS/repos/sym.git@v1.0.0" 2>"$SEC_WS/sym_err.txt"; then
        echo "FAIL: kern get accepted a symlink inside remote repo" >&2
        exit 1
    fi
    grep -Fq "security error: refusing symlink" "$SEC_WS/sym_err.txt"
    [ ! -e "$SEC_CANARY" ]
)
echo "  [87/$TOTAL] ok: kern_mod_security (zero code execution on get/build, tamper detection in verify+build, symlink refusal)"

# 88. Explicit `kern generate` (`; kern:generate ...` opt-in only)
GEN_WS="$OUT_DIR/kern_gen_ws"
rm -rf "$GEN_WS"
mkdir -p "$GEN_WS"
cat <<'KNEOF' > "$GEN_WS/app.kn"
; kern:generate sh -c "printf '(fn generated_answer (params) (ret U32) (body (return 123)))\n' > generated.kn"
(import "generated.kn")
(fn main (params) (ret U32)
  (body
    (if (eq32 (generated_answer) 123) (then (return 0)))
    (return 1)))
KNEOF
(
    cd "$GEN_WS"
    export CC="$CC"
    "$KERN_CLI" generate --dry-run | grep -Fq "app.kn:1:"
    [ ! -e generated.kn ]
    if "$KERN_CLI" build app.kn -o app 2>/dev/null; then
        echo "FAIL: build should fail before explicit kern generate" >&2
        exit 1
    fi
    [ ! -e generated.kn ]
    "$KERN_CLI" generate >/dev/null
    [ -f generated.kn ]
    "$KERN_CLI" run app.kn
)
echo "  [88/$TOTAL] ok: kern_generate_explicit (dry-run, no execution on build, explicit '; kern:generate' execution)"

# 89. server_prims_test: io_rename, time_now_mono_us, asinf64/acosf64/tanf64, os_getpid/os_pid_alive, std/json f64 + O(1) iterators
unit_suite 89 server_prims_test "6 passed, 0 failed" "server_prims (io_rename/fs_rename, time_now_mono_us, asin/acos/tan, os_getpid/os_pid_alive, std/json f64 + pair/elem iterators)"

# 90. math3d_test: std/math3d.kn IEEE 754 f32/f16 exact round-to-nearest-even, LE pack/unpack, Vec2, Vec3, segment-sphere, Quat + slerp
unit_suite 90 math3d_test "8 passed, 0 failed" "std_math3d (IEEE 754 f32/f16 exact, LE binary pack/unpack, Vec2..Vec4f, Quat/Quatf, Mat3f/Mat4f, Reverse-Z, CSM, Frustum, Ray, deterministic trig)"
"$KERNC" build "$ROOT/std/math3d.kn" -o "$OUT_DIR/std_math3d_only.c"
if grep -Fq "_POSIX_C_SOURCE" "$OUT_DIR/std_math3d_only.c" || grep -Fq "#include <stdio.h>" "$OUT_DIR/std_math3d_only.c"; then
    echo "FAIL: std/math3d.kn leaked POSIX or <stdio.h>" >&2
    exit 1
fi
compile_c "$OUT_DIR/std_math3d_only.c" "$OUT_DIR/std_math3d_only.o" "-c -Wextra -Wconversion -Wsign-conversion"

# 91. phase0_conditional_emission: 0 extra bytes / headers when new primitives are unused
cat <<'KNEOF' > "$OUT_DIR/ce_rename.kn"
(fn main (params) (ret U32)
  (body
    (let (1 a) (dbuf_new U8 4))
    (let (1 b) (dbuf_new U8 4))
    (let (w _ok) (io_rename a b))
    (dbuf_free a)
    (dbuf_free b)
    (return 0)))
KNEOF
"$KERNC" build "$OUT_DIR/ce_rename.kn" -o "$OUT_DIR/ce_rename.c"
grep -Fq "kn_rename_file" "$OUT_DIR/ce_rename.c"
for bad in "_POSIX_C_SOURCE" "<time.h>" "<signal.h>" "<unistd.h>" "kn_time_mono_us" "kn_os_getpid" "kn_os_pid_alive"; do
    if grep -Fq -- "$bad" "$OUT_DIR/ce_rename.c"; then
        echo "FAIL: ce_rename.c unexpectedly emitted '$bad'" >&2
        exit 1
    fi
done
compile_c "$OUT_DIR/ce_rename.c" "$OUT_DIR/ce_rename" "-Wextra -Wconversion -Wsign-conversion"

cat <<'KNEOF' > "$OUT_DIR/ce_monous.kn"
(fn main (params) (ret U32)
  (body
    (let (w t0) (time_now_mono_us))
    (let (w t1) (time_now_mono_us))
    (if (ge64 t1 t0) (then (return 0)))
    (return 1)))
KNEOF
"$KERNC" build "$OUT_DIR/ce_monous.kn" -o "$OUT_DIR/ce_monous.c"
grep -Fq "kn_time_mono_us" "$OUT_DIR/ce_monous.c"
for bad in "kn_time_mono_ms" "kn_os_getpid" "kn_os_pid_alive" "kn_rename_file" "<signal.h>"; do
    if grep -Fq -- "$bad" "$OUT_DIR/ce_monous.c"; then
        echo "FAIL: ce_monous.c unexpectedly emitted '$bad'" >&2
        exit 1
    fi
done
compile_c "$OUT_DIR/ce_monous.c" "$OUT_DIR/ce_monous" "-Wextra -Wconversion -Wsign-conversion"

cat <<'KNEOF' > "$OUT_DIR/ce_getpid.kn"
(fn main (params) (ret U32)
  (body
    (if (gt32 (os_getpid) 0) (then (return 0)))
    (return 1)))
KNEOF
"$KERNC" build "$OUT_DIR/ce_getpid.kn" -o "$OUT_DIR/ce_getpid.c"
grep -Fq "kn_os_getpid" "$OUT_DIR/ce_getpid.c"
for bad in "kn_os_pid_alive" "<signal.h>" "<errno.h>" "kn_time_mono_us" "kn_rename_file"; do
    if grep -Fq -- "$bad" "$OUT_DIR/ce_getpid.c"; then
        echo "FAIL: ce_getpid.c unexpectedly emitted '$bad'" >&2
        exit 1
    fi
done
compile_c "$OUT_DIR/ce_getpid.c" "$OUT_DIR/ce_getpid" "-Wextra -Wconversion -Wsign-conversion"

cat <<'KNEOF' > "$OUT_DIR/ce_pidalive.kn"
(fn main (params) (ret U32)
  (body
    (if (os_pid_alive 0) (then (return 1)))
    (return 0)))
KNEOF
"$KERNC" build "$OUT_DIR/ce_pidalive.kn" -o "$OUT_DIR/ce_pidalive.c"
grep -Fq "kn_os_pid_alive" "$OUT_DIR/ce_pidalive.c"
for bad in "kn_os_getpid" "<unistd.h>" "kn_time_mono_us" "kn_rename_file"; do
    if grep -Fq -- "$bad" "$OUT_DIR/ce_pidalive.c"; then
        echo "FAIL: ce_pidalive.c unexpectedly emitted '$bad'" >&2
        exit 1
    fi
done
compile_c "$OUT_DIR/ce_pidalive.c" "$OUT_DIR/ce_pidalive" "-Wextra -Wconversion -Wsign-conversion"
echo "  [91/$TOTAL] ok: phase0_conditional_emission (zero extra helpers/headers when unused; strict C99 clean)"

# 92. ui_test: std/ui.kn (Flexbox, UiEvent, widgets, DrawCmd) + std/ui_sw.kn (RGBA8888, RGB565, 8x8 font, clipping, PPM/PNG)
unit_suite 92 ui_test "10 passed, 0 failed" "std_ui + std_ui_sw (Flexbox, tabs/split/tables/badges/tooltips, 2D canvas pan/zoom, lines/circles, multitouch/safe_area/dpi_scale, RGBA8888/RGB565, PPM/PNG)"
for uimod in ui ui_sw; do
    "$KERNC" build "$ROOT/std/${uimod}.kn" -o "$OUT_DIR/std_${uimod}_only.c"
    if grep -Fq "_POSIX_C_SOURCE" "$OUT_DIR/std_${uimod}_only.c" || grep -Fq "#include <stdio.h>" "$OUT_DIR/std_${uimod}_only.c"; then
        echo "FAIL: std/${uimod}.kn leaked POSIX or <stdio.h>" >&2
        exit 1
    fi
    compile_c "$OUT_DIR/std_${uimod}_only.c" "$OUT_DIR/std_${uimod}_only.o" "-c -Wextra -Wconversion -Wsign-conversion"
done
"$KERNC" check "$ROOT/examples/ui_demo/demo.kn" >/dev/null
"$KERNC" fmt --check "$ROOT/examples/ui_demo/demo.kn" >/dev/null
"$KERNC" build "$ROOT/examples/ui_demo/demo.kn" -o "$OUT_DIR/ui_demo_only.c"
compile_c "$OUT_DIR/ui_demo_only.c" "$OUT_DIR/ui_demo_only.o" "-c -Wextra -Wconversion -Wsign-conversion"

# 93. embedded_test: ESP32 T-Display (std/ui + std/ui_sw RGB565 BE) & RP2040 zero-heap freestanding firmware cores
unit_suite 93 embedded_test "4 passed, 0 failed" "embedded ESP32 T-Display (RGB565 BE) + RP2040 zero-heap freestanding firmware cores"
"$KERNC" check "$ROOT/examples/embedded/esp32_tdisplay/tdisplay_ui.kn" >/dev/null
"$KERNC" fmt --check "$ROOT/examples/embedded/esp32_tdisplay/tdisplay_ui.kn" >/dev/null
"$KERNC" build "$ROOT/examples/embedded/esp32_tdisplay/tdisplay_ui.kn" -o "$OUT_DIR/esp32_tdisplay_only.c"
if grep -Fq "_POSIX_C_SOURCE" "$OUT_DIR/esp32_tdisplay_only.c" || grep -Fq "#include <stdio.h>" "$OUT_DIR/esp32_tdisplay_only.c"; then
    echo "FAIL: esp32_tdisplay/tdisplay_ui.kn leaked POSIX or <stdio.h>" >&2
    exit 1
fi
compile_c "$OUT_DIR/esp32_tdisplay_only.c" "$OUT_DIR/esp32_tdisplay_only.o" "-c -Wextra -Wconversion -Wsign-conversion"

"$KERNC" check "$ROOT/examples/embedded/rp2040/rp2040_app.kn" >/dev/null
"$KERNC" fmt --check "$ROOT/examples/embedded/rp2040/rp2040_app.kn" >/dev/null
"$KERNC" build "$ROOT/examples/embedded/rp2040/rp2040_app.kn" -o "$OUT_DIR/rp2040_app_only.c"
check_no_runtime "$OUT_DIR/rp2040_app_only.c"
if grep -Fq "_POSIX_C_SOURCE" "$OUT_DIR/rp2040_app_only.c"; then
    echo "FAIL: rp2040/rp2040_app.kn leaked _POSIX_C_SOURCE" >&2
    exit 1
fi
compile_c "$OUT_DIR/rp2040_app_only.c" "$OUT_DIR/rp2040_app_only.o" "-c -ffreestanding -Wextra -Wconversion -Wsign-conversion"

# 94. f32_test: P0.1 (native F32 scalar, literals, math, casts, bitcasts, the) + P0.4 (align, size_of, offset_of, static_assert_size)
unit_suite 94 f32_test "5 passed, 0 failed" "P0.1+P0.4 (F32 scalar, math, casts/bitcasts, the, struct align, size_of, offset_of, static_assert_size)"
cat <<'KNEOF' > "$OUT_DIR/ce_no_f32.kn"
(fn main (params) (ret U32)
  (body (return 0)))
KNEOF
"$KERNC" build "$OUT_DIR/ce_no_f32.kn" -o "$OUT_DIR/ce_no_f32.c"
for bad in "<math.h>" "KN_ALIGN_ATTR" "KN_ALIGN_MEMBER" "FP_CONTRACT"; do
    if grep -Fq -- "$bad" "$OUT_DIR/ce_no_f32.c"; then
        echo "FAIL: ce_no_f32.c unexpectedly emitted '$bad'" >&2
        exit 1
    fi
done
assert_fails align_not_pow2 '(struct BadA (align 3) (x U32))
(fn main (params) (ret U32) (body (return 0)))' "power of 2"
assert_fails offset_of_bad_field '(struct S1 (x U32))
(fn main (params) (ret U32) (body (return (offset_of S1 nope))))' "unknown struct field in offset_of"
cat <<'KNEOF' > "$OUT_DIR/bad_static_assert.kn"
(struct S1 (x U32))
(static_assert_size S1 8)
(fn main (params) (ret U32) (body (return 0)))
KNEOF
"$KERNC" build "$OUT_DIR/bad_static_assert.kn" -o "$OUT_DIR/bad_static_assert.c"
if $CC -std=c99 -c "$OUT_DIR/bad_static_assert.c" -o "$OUT_DIR/bad_static_assert.o" 2>/dev/null; then
    echo "FAIL: bad_static_assert.c should have failed C static assertion" >&2
    exit 1
fi

# 95. slice_bulk_test: P0.3 (Slice/SliceMut zero-copy views, slice_split_mut parallel, slice_as_bytes POD, dbuf_reserve/resize/extend_slice, fs_read_file_into)
unit_suite 95 slice_bulk_test "6 passed, 0 failed" "P0.3 (Slice/SliceMut zero-copy views, slice_split_mut parallel, slice_as_bytes POD, dbuf_reserve/resize/extend_slice, fs_read_file_into)"

# 96. slice_mvs_neg: P0.3 negative MVS soundness tests for non-escaping Slice/SliceMut
assert_fails slice_in_struct '(struct BadS (s (Slice U32)))
(fn main (params) (ret U32) (body (return 0)))' "cannot be stored in struct or enum fields"
assert_fails slice_after_push '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_push b 1)
  (let (w s) (dbuf_as_slice b))
  (dbuf_push b 2)
  (let (w v) (slice_get s 0))
  (dbuf_free b)
  (return v)))' "invalidated or moved"
assert_fails slice_after_free '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_push b 1)
  (let (w s) (dbuf_as_slice b))
  (dbuf_free b)
  (let (w v) (slice_get s 0))
  (return v)))' "invalidated or moved"
assert_fails slice_as_bytes_nonpod '(struct NonPod linear (b (DynBuf U8)))
(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new NonPod 2))
  (let (w s) (dbuf_as_slice b))
  (let (w bs) (slice_as_bytes s))
  (let (w n) (slice_len bs))
  (dbuf_free b)
  (return n)))' "Plain Old Data"
assert_fails slice_unscoped_spawn '(fn worker (params (w s (Slice U32))) (ret U32) (body (return (slice_len s))))
(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_push b 1)
  (let (w s) (dbuf_as_slice b))
  (let (1 t) (thread_spawn worker s))
  (let (w r) (thread_join t))
  (dbuf_free b)
  (return r)))' "unscoped thread"
assert_fails slice_return_local '(fn bad_ret (params) (ret (Slice U32)) (body
  (let (1 b) (dbuf_new U32 4))
  (let (w s) (dbuf_as_slice b))
  (dbuf_free b)
  (return s)))
(fn main (params) (ret U32) (body (return 0)))' "cannot return Slice/SliceMut"
assert_fails slice_dup_mut_spawn '(fn touch (params (1 s (SliceMut U32))) (ret U32) (body (return (slice_len s))))
(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_push b 1)
  (let (1 s) (dbuf_as_slice_mut b))
  (thread_scope
    (let (1 t1) (scope_spawn touch s))
    (let (1 t2) (scope_spawn touch s))
    (let (w r1) (scope_join t1))
    (let (w r2) (scope_join t2)))
  (dbuf_free b)
  (return 0)))' "invalidated or moved"
assert_fails slice_parent_inside_split '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_push b 1)
  (dbuf_push b 2)
  (let (1 s) (dbuf_as_slice_mut b))
  (slice_split_mut s 1 l r
    (let (w n) (slice_len s)))
  (dbuf_free b)
  (return 0)))' "mutably borrowed"
assert_fails slice_let_copy_uaf '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_push b 7)
  (let (w s1) (dbuf_as_slice b))
  (let (w s2) s1)
  (dbuf_free b)
  (return (slice_get s2 0))))' "invalidated or moved"
assert_fails slice_the_copy_uaf '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_push b 7)
  (let (w s1) (dbuf_as_slice b))
  (let (w s2) (the (Slice U32) s1))
  (dbuf_push b 8)
  (let (w v) (slice_get s2 0))
  (dbuf_free b)
  (return v)))' "invalidated or moved"
assert_fails slice_fn_ret_multi_root_uaf '(fn pick (params (w a (Slice U32)) (w b (Slice U32))) (ret (Slice U32)) (body (return b)))
(fn main (params) (ret U32) (body
  (let (1 b1) (dbuf_new U32 2))
  (let (1 b2) (dbuf_new U32 2))
  (dbuf_push b1 1)
  (dbuf_push b2 2)
  (let (w s) (pick (dbuf_as_slice b1) (dbuf_as_slice b2)))
  (dbuf_free b2)
  (let (w v) (slice_get s 0))
  (dbuf_free b1)
  (return v)))' "invalidated or moved"
assert_fails slice_fn_indirect_ret_uaf '(fn id_sl (params (w s (Slice U32))) (ret (Slice U32)) (body (return s)))
(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 2))
  (dbuf_push b 5)
  (let (w fp (Fn ((Slice U32)) (Slice U32))) id_sl)
  (let (w s2) (fp (dbuf_as_slice b)))
  (dbuf_free b)
  (return (slice_get s2 0))))' "invalidated or moved"
assert_fails slice_call_exclusivity_uaf '(fn boom (params (w s (Slice U32)) (inout b (DynBuf U32))) (ret U32) (body
  (dbuf_reserve (inout b) 1024)
  (return (slice_get s 0))))
(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 2))
  (dbuf_push b 1)
  (let (w s) (dbuf_as_slice b))
  (let (w r) (boom s (inout b)))
  (dbuf_free b)
  (return r)))' "while already borrowed"
assert_fails slice_scope_mut_freeze_race '(fn wr (params (w sm (SliceMut U32))) (ret Unit) (body (slice_set sm 0 9)))
(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 2))
  (dbuf_push b 1)
  (let (w sm) (dbuf_as_slice_mut b))
  (thread_scope
    (let (1 h) (scope_spawn wr sm))
    (let (w _v) (dbuf_get b 0))
    (thread_join h))
  (dbuf_free b)
  (return 0)))' "mutably borrowed by an active thread_scope"
assert_fails slice_mut_to_read_consumes '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 2))
  (dbuf_push b 1)
  (let (w sm) (dbuf_as_slice_mut b))
  (let (w sr) (slice_mut_to_read sm))
  (slice_set sm 0 2)
  (let (w v) (slice_get sr 0))
  (dbuf_free b)
  (return v)))' "invalidated or moved"
assert_fails slice_as_bytes_mut_consumes '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 2))
  (dbuf_push b 1)
  (let (w sm) (dbuf_as_slice_mut b))
  (let (w sb) (slice_as_bytes sm))
  (slice_set sm 0 2)
  (let (w n) (slice_len sb))
  (dbuf_free b)
  (return n)))' "invalidated or moved"
assert_fails slice_local_array_ban '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 2))
  (dbuf_push b 1)
  (let (w s) (dbuf_as_slice b))
  (local arr (Array 1 (Slice U32)) s)
  (dbuf_free b)
  (return 0)))' "cannot be stored in an Array"
assert_fails slice_chan_ban '(fn bad_tx (params (1 tx (Sender (Slice U32)))) (ret Unit) (body (chan_sender_close tx)))
(fn main (params) (ret U32) (body (return 0)))' "no runtime representation"
assert_fails slice_return_local_via_dummy '(fn smuggle (params (w _d (Slice U32))) (ret (Slice U32)) (body
  (let (1 b) (dbuf_new U32 2))
  (dbuf_push b 9)
  (let (w s1) (dbuf_as_slice b))
  (let (w s2) s1)
  (dbuf_free b)
  (return s2)))
(fn main (params) (ret U32) (body (return 0)))' "cannot return a slice that borrows a local container"
assert_fails slice_clone_mut_from_read_param '(fn clone_sm (params (read s (SliceMut U32))) (ret (SliceMut U32)) (body (return s)))
(fn main (params) (ret U32) (body (return 0)))' "value SliceMut parameter"
echo "  [96/$TOTAL] ok: slice_mvs_neg (20/20 negative MVS Slice/SliceMut escape, aliasing, invalidation, POD checks)"

# 97. kern_native_build: P0.2 (c_source .c/.m + .o cache, c_framework, c_lib, auto std/ resolution, symlink rejection, -ffp-contract=off/--fast-math)
P02_DIR="$OUT_DIR/p02_native"
P02_KPATH="$OUT_DIR/p02_kernpath"
rm -rf "$P02_DIR" "$P02_KPATH"
mkdir -p "$P02_DIR/native" "$P02_KPATH"
cat <<'HEOF' > "$P02_DIR/native/helper_bias.h"
#define P02_HEADER_BIAS 1u
HEOF
cat <<'CEOF' > "$P02_DIR/native/helper.c"
#include <stdint.h>
#include "helper_bias.h"
uint32_t p02_add_native(uint32_t a, uint32_t b) {
    return a + b + P02_HEADER_BIAS;
}
CEOF
if [ "$(uname -s)" = "Darwin" ]; then
    cat <<'MEOF' > "$P02_DIR/native/mac_helper.m"
#import <Foundation/Foundation.h>
#include <stdint.h>
uint32_t p02_mac_len(void) {
    NSString *s = @"kernite";
    return (uint32_t)[s length];
}
MEOF
    cat <<'MODEOF' > "$P02_DIR/kern.mod"
module example.com/p02test

kern 0.10

c_source all native/helper.c
c_source darwin native/mac_helper.m
c_framework darwin Foundation
c_lib linux m
MODEOF
    cat <<'KNEOF' > "$P02_DIR/main.kn"
(import "std/result.kn")
(extern p02_add_native (params (w a U32) (w b U32)) (ret U32))
(extern p02_mac_len (params) (ret U32))
(fn main (params) (ret U32)
  (body
    (let (w r) (the (Res U32) (Ok (add32 (p02_add_native 20 14) (p02_mac_len)))))
    (match r
      ((Ok v) (if (eq32 v 42) (then (return 0))) (return 2))
      ((Err _e) (return 3)))))
KNEOF
else
    cat <<'MODEOF' > "$P02_DIR/kern.mod"
module example.com/p02test

kern 0.10

c_source all native/helper.c
c_framework darwin Foundation
c_lib linux m
MODEOF
    cat <<'KNEOF' > "$P02_DIR/main.kn"
(import "std/result.kn")
(extern p02_add_native (params (w a U32) (w b U32)) (ret U32))
(fn main (params) (ret U32)
  (body
    (let (w r) (the (Res U32) (Ok (p02_add_native 20 21))))
    (match r
      ((Ok v) (if (eq32 v 42) (then (return 0))) (return 2))
      ((Err _e) (return 3)))))
KNEOF
fi
(
    cd "$P02_DIR"
    unset KERNROOT
    export CC="$CC"
    export KERNPATH="$P02_KPATH"
    # Test auto std/ resolution via <exe_dir>/../std using build/kern (no KERNROOT, no std symlink)
    if [ -x "$ROOT/build/kern" ]; then
        "$ROOT/build/kern" build -o app_exedir
        [ -x "$P02_DIR/app_exedir" ]
        "$P02_DIR/app_exedir"
    fi
    # Test auto std/ resolution via $KERNROOT/std using $KERN_CLI
    export KERNROOT="$ROOT"
    "$KERN_CLI" build -o app_default
    [ -x "$P02_DIR/app_default" ]
    "$P02_DIR/app_default"
    obj_count="$(ls -1 "$P02_KPATH/cache/obj"/*.o 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$obj_count" -lt 1 ]; then
        echo "FAIL: P0.2 expected cached .o files in $P02_KPATH/cache/obj" >&2
        exit 1
    fi
    "$KERN_CLI" build -o app_cached
    "$P02_DIR/app_cached"
    "$KERN_CLI" build --fast-math -o app_fast
    "$P02_DIR/app_fast"
    "$KERN_CLI" run main.kn
    # Header edit must invalidate .o cache without touching helper.c
    cat <<'HEOF' > "$P02_DIR/native/helper_bias.h"
#define P02_HEADER_BIAS 101u
HEOF
    "$KERN_CLI" build -o app_hdr_changed
    set +e
    "$P02_DIR/app_hdr_changed"
    hdr_rc=$?
    set -e
    if [ "$hdr_rc" -ne 2 ]; then
        echo "FAIL: P0.2 .o cache ignored local #include header edit (rc=$hdr_rc, expected 2)" >&2
        exit 1
    fi
)
# Symlink rejection test for c_source
P02_SYM="$OUT_DIR/p02_sym"
rm -rf "$P02_SYM"
mkdir -p "$P02_SYM"
ln -s "$P02_DIR/native/helper.c" "$P02_SYM/evil.c"
cat <<'MODEOF' > "$P02_SYM/kern.mod"
module example.com/p02sym

kern 0.10

c_source all evil.c
MODEOF
cat <<'KNEOF' > "$P02_SYM/main.kn"
(fn main (params) (ret U32) (body (return 0)))
KNEOF
set +e
(cd "$P02_SYM" && CC="$CC" KERNPATH="$P02_KPATH" "$KERN_CLI" build -o sym_app >/dev/null 2>&1)
sym_rc=$?
set -e
if [ "$sym_rc" -eq 0 ]; then
    echo "FAIL: P0.2 should reject symlink in c_source" >&2
    exit 1
fi
echo "  [97/$TOTAL] ok: kern_native_build (P0.2: c_source .c/.m + .o cache, c_framework, c_lib, auto std/ resolve, symlink reject, -ffp-contract=off/--fast-math)"

# 98. redteam_soundness_regression: RT-07 (local/global C symbol hijack),
#     RT-08 (injective C mangling for hyphenated fns/fields), RT-09 (PSTATE.DIT +
#     asm_ct active under strict -std=c99). (RT-01..RT-06/RT-08 negatives in tests/fail/rt0*.)
cat <<'EOF' > "$OUT_DIR/rt07_hijack_hyphen.kn"
(fn hijack (params (w x U32)) (ret U32) (body (return 99)))
(fn f-1 (params (w x U32)) (ret U32) (body (return 1)))
(fn main (params) (ret U32)
  (body
    (let (w f U32) 0)
    (let (w f (Fn (U32) U32)) hijack)
    (let (w res) (f-1 42))
    (return res)))
EOF
"$KERNC" build "$OUT_DIR/rt07_hijack_hyphen.kn" -o "$OUT_DIR/rt07_hijack_hyphen.c"
compile_c "$OUT_DIR/rt07_hijack_hyphen.c" "$OUT_DIR/rt07_hijack_hyphen" "-Wextra -Wconversion -Wsign-conversion"
set +e
"$OUT_DIR/rt07_hijack_hyphen"
rc_rt07a=$?
set -e
if [ "$rc_rt07a" -ne 1 ]; then
    echo "FAIL: RT-07 hyphenated global fn hijacked (rc=$rc_rt07a, expected 1)" >&2
    exit 1
fi

cat <<'EOF' > "$OUT_DIR/rt07_hijack_underscore.kn"
(fn hijack (params (w x U32)) (ret U32) (body (return 99)))
(fn f_1 (params (w x U32)) (ret U32) (body (return 1)))
(fn main (params) (ret U32)
  (body
    (let (w f U32) 0)
    (let (w f (Fn (U32) U32)) hijack)
    (let (w res) (f_1 42))
    (return res)))
EOF
"$KERNC" build "$OUT_DIR/rt07_hijack_underscore.kn" -o "$OUT_DIR/rt07_hijack_underscore.c"
compile_c "$OUT_DIR/rt07_hijack_underscore.c" "$OUT_DIR/rt07_hijack_underscore" "-Wextra -Wconversion -Wsign-conversion"
set +e
"$OUT_DIR/rt07_hijack_underscore"
rc_rt07b=$?
set -e
if [ "$rc_rt07b" -ne 1 ]; then
    echo "FAIL: RT-07 underscored global fn hijacked (rc=$rc_rt07b, expected 1)" >&2
    exit 1
fi

cat <<'EOF' > "$OUT_DIR/rt08_injective_mangle.kn"
(struct GoodFields (a-b U32) (a_b U32))
(fn dup-fn (params) (ret U32) (body (return 1)))
(fn dup_fn (params) (ret U32) (body (return 2)))
(fn main (params) (ret U32)
  (body
    (let (w s) (GoodFields 10 20))
    (return (add32 (get s a-b) (add32 (dup-fn) (dup_fn))))))
EOF
"$KERNC" build "$OUT_DIR/rt08_injective_mangle.kn" -o "$OUT_DIR/rt08_injective_mangle.c"
compile_c "$OUT_DIR/rt08_injective_mangle.c" "$OUT_DIR/rt08_injective_mangle" "-Wextra -Wconversion -Wsign-conversion"
set +e
"$OUT_DIR/rt08_injective_mangle"
rc_rt08=$?
set -e
if [ "$rc_rt08" -ne 13 ]; then
    echo "FAIL: RT-08 injective mangling failed (rc=$rc_rt08, expected 13)" >&2
    exit 1
fi

cat <<'EOF' > "$OUT_DIR/rt09_dit_c99.kn"
(fn main (params) (ret U32)
  (body
    (with_hardware_dit
      (if (hardware_dit_supported)
        (then
          (if (hardware_dit_active)
            (then (return 1))
            (else (return 2))))
        (else (return 0))))))
EOF
"$KERNC" build "$OUT_DIR/rt09_dit_c99.kn" -o "$OUT_DIR/rt09_dit_c99.c"
compile_c "$OUT_DIR/rt09_dit_c99.c" "$OUT_DIR/rt09_dit_c99" "-Wextra -Wconversion -Wsign-conversion"
set +e
"$OUT_DIR/rt09_dit_c99"
rc_rt09=$?
set -e
rt09_triple="$($CC $CC_ARCH_FLAGS -dumpmachine 2>/dev/null || uname -m)"
if echo "$rt09_triple" | grep -qiE '(arm64|aarch64).*apple'; then
    if [ "$rc_rt09" -ne 1 ]; then
        echo "FAIL: RT-09 PSTATE.DIT not active under strict -std=c99 on Apple Silicon (rc=$rc_rt09, expected 1)" >&2
        exit 1
    fi
else
    if [ "$rc_rt09" -eq 2 ]; then
        echo "FAIL: RT-09 hardware_dit_supported=true but hardware_dit_active=false under -std=c99" >&2
        exit 1
    fi
fi
echo "  [98/$TOTAL] ok: redteam_soundness_regression (RT-01..RT-09: 23 negative fail tests + RT-07 no hijack + RT-08 injective C99 mangling + RT-09 strict -std=c99 PSTATE.DIT)"

# 99. mobile_target_and_emit_lib: K-1 (android/ios in kern.mod, --target <os>-<arch>, omit -lpthread on Android)
#     and K-2 (--emit-lib, --entry <sym>, kern emit-c, strict C99, collision & invalid flag checks).
MOB_DIR="$OUT_DIR/mobile_k1_k2"
MOB_KPATH="$OUT_DIR/mobile_kernpath"
rm -rf "$MOB_DIR" "$MOB_KPATH"
mkdir -p "$MOB_DIR/hal" "$MOB_KPATH"

cat <<'MODEOF' > "$MOB_DIR/kern.mod"
module example.com/mobiletest

kern 0.12

c_source all hal/common.c
c_source android hal/android_only.c
c_source ios hal/ios_only.c
c_source linux hal/linux_only.c
c_framework ios Metal
c_lib android log
MODEOF

cat <<'EOF' > "$MOB_DIR/hal/common.c"
#include <stdint.h>
uint32_t mob_common_val(void) { return 10u; }
EOF
cat <<'EOF' > "$MOB_DIR/hal/android_only.c"
#include <stdint.h>
uint32_t mob_plat_val(void) { return 32u; }
EOF
cat <<'EOF' > "$MOB_DIR/hal/ios_only.c"
#include <stdint.h>
uint32_t mob_plat_val(void) { return 32u; }
EOF
cat <<'EOF' > "$MOB_DIR/hal/linux_only.c"
#include <stdint.h>
uint32_t mob_plat_val(void) { return 32u; }
EOF

cat <<'EOF' > "$MOB_DIR/app.kn"
(import "std/thread.kn")
(import "std/math3d.kn")
(import "std/ui.kn")
(extern mob_common_val (params) (ret U32))
(extern mob_plat_val (params) (ret U32))
(fn worker_id (params (w x U32)) (ret U32) (body (return x)))
(fn main (params) (ret U32)
  (body
    (let (1 ctx) (ui_new 320 240))
    (ui_set_safe_area (inout ctx) (UiEdge 24 0 16 0))
    (ui_set_dpi_scale (inout ctx) 2.0)
    (let (1 h) (thread_spawn worker_id (add32 (mob_common_val) (mob_plat_val))))
    (let (w v) (thread_join h))
    (let (w s) (sin_det_f32 0.0))
    (ui_free ctx)
    (if (ltf32 s -10.0) (then (return 1)))
    (return v)))
EOF

# Helper fn calling io_argc/io_argv defined AFTER main (must still wire kn_g_argc/kn_g_argv)
cat <<'EOF' > "$MOB_DIR/args_after.kn"
(fn main (params) (ret U32)
  (body (return (read_arg_count))))
(fn read_arg_count (params) (ret U32)
  (body (return (io_argc))))
EOF

# Pure library file with no main
cat <<'EOF' > "$MOB_DIR/nomain.kn"
(fn lib_add (params (w a U32) (w b U32)) (ret U32)
  (body (return (add32 a b))))
EOF

# Collision file: extern kn_app_main collides with --emit-lib default entry kn_app_main
# (user fn kn_app_main is safely hygiene-prefixed to knu_kn_app_main)
cat <<'EOF' > "$MOB_DIR/collide.kn"
(extern kn_app_main (params) (ret U32))
(fn main (params) (ret U32) (body (return 0)))
EOF

# Bad OS in kern.mod
MOB_BADMOD="$OUT_DIR/mobile_badmod"
rm -rf "$MOB_BADMOD"
mkdir -p "$MOB_BADMOD"
cat <<'EOF' > "$MOB_BADMOD/kern.mod"
module example.com/badmod

kern 0.12

c_source freebsd foo.c
EOF
cat <<'EOF' > "$MOB_BADMOD/main.kn"
(fn main (params) (ret U32) (body (return 0)))
EOF

# Mock CC capturing invocations to verify K-1 flags & conditional filtering
cat <<'MOCKEOF' > "$MOB_DIR/mock_cc.sh"
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$MOCK_CC_LOG"
out=""
prev=""
for a in "$@"; do
    if [ "$prev" = "-o" ]; then out="$a"; fi
    prev="$a"
done
if [ -n "$out" ]; then : > "$out"; fi
MOCKEOF
chmod +x "$MOB_DIR/mock_cc.sh"

(
    cd "$MOB_DIR"
    export KERNROOT="$ROOT"
    export KERNPATH="$MOB_KPATH"

    # kern mod tidy preserves android and ios directives
    cp kern.mod kern.mod.orig
    "$KERN_CLI" mod tidy
    grep -Fq "c_source android hal/android_only.c" kern.mod
    grep -Fq "c_source ios hal/ios_only.c" kern.mod
    grep -Fq "c_framework ios Metal" kern.mod
    grep -Fq "c_lib android log" kern.mod

    # Invalid OS in kern.mod rejected
    set +e
    (cd "$MOB_BADMOD" && "$KERN_CLI" build -o bad_out >/dev/null 2>&1)
    badmod_rc=$?
    set -e
    if [ "$badmod_rc" -eq 0 ]; then
        echo "FAIL: K-1 invalid OS 'freebsd' in kern.mod should be rejected" >&2
        exit 1
    fi

    # --emit-lib emits kn_app_main with unused parameter casts and no int main(
    "$KERN_CLI" build --emit-lib app.kn -o app_lib.c
    grep -Fq "int kn_app_main(int kn_argc, char** kn_argv)" app_lib.c
    grep -Fq "(void)kn_argc;" app_lib.c
    if grep -Fq "int main(" app_lib.c; then
        echo "FAIL: K-2 --emit-lib must not emit int main(" >&2
        exit 1
    fi
    # Strict C99 compile-only check on emitted library C
    $CC -std=c99 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror -O2 -c app_lib.c -o app_lib_strict.o

    # --entry android_main and kern emit-c alias
    "$KERN_CLI" emit-c --entry android_main app.kn -o app_android_main.c
    grep -Fq "int android_main(int kn_argc, char** kn_argv)" app_android_main.c
    "$KERN_CLI" emit-c --entry=custom_entry app.kn -o app_custom.c
    grep -Fq "int custom_entry(int kn_argc, char** kn_argv)" app_custom.c

    # --emit-lib with io_argc in helper defined after main, linked against a C host and executed
    "$KERN_CLI" build --emit-lib args_after.kn -o args_after.c
    grep -Fq "kn_g_argc = kn_argc;" args_after.c
    cat <<'HOSTEOF' > args_host.c
#include <stdio.h>
extern int kn_app_main(int argc, char** argv);
int main(int argc, char** argv) {
    (void)argc; (void)argv;
    char* fake[] = { "prog", "one", "two", "three" };
    return kn_app_main(4, fake) == 4 ? 0 : 1;
}
HOSTEOF
    $CC -std=c99 -Wall -Wextra -Werror -O2 args_after.c args_host.c -o args_host
    "$MOB_DIR/args_host"

    # --emit-lib on library file with no main
    "$KERN_CLI" build --emit-lib --emit-c nomain.kn -o nomain.c
    grep -Fq "uint32_t lib_add(" nomain.c
    if grep -Fq "kn_app_main" nomain.c || grep -Fq "int main(" nomain.c; then
        echo "FAIL: K-2 --emit-lib on nomain.kn must not synthesize an entry point" >&2
        exit 1
    fi

    # Collision check: extern kn_app_main + --emit-lib must fail
    set +e
    "$KERN_CLI" build --emit-lib --emit-c collide.kn -o collide.c >/dev/null 2>&1
    col_rc=$?
    set -e
    if [ "$col_rc" -eq 0 ]; then
        echo "FAIL: K-2 collision between extern kn_app_main and --emit-lib entry must fail" >&2
        exit 1
    fi

    # Invalid --target and --entry rejected with exit code 2
    set +e
    "$KERN_CLI" build --target android-mips --emit-c nomain.kn >/dev/null 2>&1
    tbad1=$?
    "$KERN_CLI" build --target badtarget --emit-c nomain.kn >/dev/null 2>&1
    tbad2=$?
    "$KERN_CLI" build --target ios-armv7 --emit-c nomain.kn >/dev/null 2>&1
    tbad3=$?
    "$KERN_CLI" build --target darwin-armv7 --emit-c nomain.kn >/dev/null 2>&1
    tbad4=$?
    "$KERN_CLI" build --entry 123bad --emit-c nomain.kn >/dev/null 2>&1
    ebad1=$?
    "$KERN_CLI" build --entry "a;b" --emit-c nomain.kn >/dev/null 2>&1
    ebad2=$?
    "$KERN_CLI" build --entry int --emit-c nomain.kn >/dev/null 2>&1
    ebad3=$?
    "$KERN_CLI" build --entry return --emit-c nomain.kn >/dev/null 2>&1
    ebad4=$?
    set -e
    if [ "$tbad1" -ne 2 ] || [ "$tbad2" -ne 2 ] || [ "$tbad3" -ne 2 ] || [ "$tbad4" -ne 2 ] || [ "$ebad1" -ne 2 ] || [ "$ebad2" -ne 2 ] || [ "$ebad3" -ne 2 ] || [ "$ebad4" -ne 2 ]; then
        echo "FAIL: K-1/K-2 invalid --target/--entry should exit 2 (got $tbad1,$tbad2,$tbad3,$tbad4,$ebad1,$ebad2,$ebad3,$ebad4)" >&2
        exit 1
    fi

    # Native host shared library build (-shared -fPIC) + default output naming
    CC="$CC" "$KERN_CLI" build --emit-lib nomain.kn
    if [ "$(uname -s)" = "Darwin" ]; then
        [ -f "$MOB_DIR/libnomain.dylib" ]
    else
        [ -f "$MOB_DIR/libnomain.so" ]
    fi

    # Mock CC verification for --target android-arm64 --emit-lib
    export MOCK_CC_LOG="$MOB_DIR/mock_android.log"
    : > "$MOCK_CC_LOG"
    CC="$MOB_DIR/mock_cc.sh" "$KERN_CLI" build --target android-arm64 --emit-lib app.kn -o libmock_android.so
    grep -Fxq -- "-fPIC" "$MOCK_CC_LOG"
    grep -Fxq -- "-shared" "$MOCK_CC_LOG"
    grep -Fxq -- "-lm" "$MOCK_CC_LOG"
    grep -Fxq -- "-llog" "$MOCK_CC_LOG"
    grep -Fq -- "hal/common.c" "$MOCK_CC_LOG"
    grep -Fq -- "hal/android_only.c" "$MOCK_CC_LOG"
    if grep -Fxq -- "-lpthread" "$MOCK_CC_LOG"; then
        echo "FAIL: K-1 Android target must omit -lpthread" >&2
        exit 1
    fi
    if grep -Fq -- "hal/ios_only.c" "$MOCK_CC_LOG" || grep -Fq -- "hal/linux_only.c" "$MOCK_CC_LOG" || grep -Fxq -- "-framework" "$MOCK_CC_LOG"; then
        echo "FAIL: K-1 Android target leaked non-Android sources or frameworks" >&2
        exit 1
    fi

    # Mock CC verification for --target ios-arm64 --emit-lib
    export MOCK_CC_LOG="$MOB_DIR/mock_ios.log"
    : > "$MOCK_CC_LOG"
    CC="$MOB_DIR/mock_cc.sh" "$KERN_CLI" build --target ios-arm64 --emit-lib app.kn -o libmock_ios.dylib
    grep -Fxq -- "-arch" "$MOCK_CC_LOG"
    grep -Fxq -- "arm64" "$MOCK_CC_LOG"
    grep -Fxq -- "-fPIC" "$MOCK_CC_LOG"
    grep -Fxq -- "-shared" "$MOCK_CC_LOG"
    grep -Fq -- "hal/ios_only.c" "$MOCK_CC_LOG"
    grep -Fxq -- "-framework" "$MOCK_CC_LOG"
    grep -Fxq -- "Metal" "$MOCK_CC_LOG"
    if grep -Fq -- "hal/android_only.c" "$MOCK_CC_LOG" || grep -Fxq -- "-llog" "$MOCK_CC_LOG"; then
        echo "FAIL: K-1 iOS target leaked Android sources or libs" >&2
        exit 1
    fi

    # Conditional real Android NDK arm64 .so build (exercises auto-discovery when NDK is installed)
    ndk_root=""
    for cand in "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK_ROOT:-}" /opt/homebrew/share/android-ndk; do
        if [ -n "$cand" ] && [ -d "$cand/toolchains/llvm/prebuilt" ]; then
            ndk_root="$cand"
            break
        fi
    done
    if [ -z "$ndk_root" ]; then
        for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
            [ -n "$sdk" ] && [ -d "$sdk/ndk" ] || continue
            for ver_dir in "$sdk/ndk"/*; do
                if [ -d "$ver_dir/toolchains/llvm/prebuilt" ]; then
                    ndk_root="$ver_dir"
                fi
            done
            if [ -n "$ndk_root" ]; then
                break
            fi
        done
    fi
    if [ -n "$ndk_root" ]; then
        (
            unset CC
            "$KERN_CLI" build --target android-arm64 --emit-lib app.kn -o libkn_android_test.so
        )
        [ -f "$MOB_DIR/libkn_android_test.so" ]
        so_info="$(file "$MOB_DIR/libkn_android_test.so")"
        echo "$so_info" | grep -qi "ELF 64-bit"
        echo "$so_info" | grep -qiE "aarch64|ARM aarch64"
        echo "$so_info" | grep -qi "shared object"
        nm_bin=""
        for host_tag in darwin-arm64 darwin-x86_64 linux-x86_64 linux-aarch64; do
            if [ -x "$ndk_root/toolchains/llvm/prebuilt/$host_tag/bin/llvm-nm" ]; then
                nm_bin="$ndk_root/toolchains/llvm/prebuilt/$host_tag/bin/llvm-nm"
                break
            fi
        done
        if [ -z "$nm_bin" ] && command -v llvm-nm >/dev/null 2>&1; then
            nm_bin="$(command -v llvm-nm)"
        elif [ -z "$nm_bin" ] && [ "$(uname -s)" != "Darwin" ] && command -v nm >/dev/null 2>&1; then
            nm_bin="nm"
        fi
        if [ -n "$nm_bin" ]; then
            syms="$("$nm_bin" -D "$MOB_DIR/libkn_android_test.so")"
            echo "$syms" | grep -Eq ' T kn_app_main$'
            if echo "$syms" | grep -Eq ' T main$'; then
                echo "FAIL: K-2 Android .so must not export main" >&2
                exit 1
            fi
        fi
    fi
)
echo "  [99/$TOTAL] ok: mobile_target_and_emit_lib (K-1: android/ios kern.mod, --target, no -lpthread on Android, NDK .so; K-2: --emit-lib, --entry, emit-c)"


# ---- 100. Misleading indentation warning (W0001), -Werror, --no-warn-indent, explain, LSP ----
MI="$OUT_DIR/misleading_indent"
rm -rf "$MI"; mkdir -p "$MI"

mi_run() {
    local errfile="$1"; shift
    local out_file="$1"; shift
    set +e
    "$KERNC" "$@" > "$out_file" 2> "$errfile"
    local rc=$?
    set -e
    echo "$rc"
}

mi_expect() {
    local file="$1" needle="$2"
    if ! grep -Fq -- "$needle" "$file"; then
        echo "FAIL: misleading_indent: missing '$needle' in $file:" >&2
        cat "$file" >&2
        exit 1
    fi
}

# Positive 1: `for` with swallowed statement at same col and lesser col (dungeon-brawl shape)
cat > "$MI/pos_for.kn" <<'EOF'
(fn main (params) (ret U32)
  (body
    (var acc U32 0)
    (for (i 0..4)
      (assign acc (add32 acc i))
    (assign acc (add32 acc 10))
    (assign acc (add32 acc 20)))
    (return acc)))
EOF
rc=$(mi_run "$MI/pos_for.err" "$MI/pos_for.out" check "$MI/pos_for.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: pos_for warning should exit 0, got $rc" >&2; exit 1; fi
mi_expect "$MI/pos_for.err" "pos_for.kn:6:5: warning[W0001]: misleading indentation: expression at col 5 is still inside 'for' opened at line 4 col 5 (missing ')'?)"
mi_expect "$MI/pos_for.err" "  hint: "
# Consecutive misaligned sibling on line 7 should emit only one warning at the transition.
wcnt=$(grep -c "warning\[W0001\]" "$MI/pos_for.err" || true)
if [ "$wcnt" -ne 1 ]; then echo "FAIL: pos_for expected 1 transition warning, got $wcnt" >&2; cat "$MI/pos_for.err" >&2; exit 1; fi

# Positive 1b: lesser column (< opening col)
cat > "$MI/pos_for_less.kn" <<'EOF'
(fn main (params) (ret U32)
  (body
    (var acc U32 0)
    (for (i 0..4)
      (assign acc (add32 acc i))
  (assign acc (add32 acc 1)))
    (return acc)))
EOF
rc=$(mi_run "$MI/pos_for_less.err" "$MI/pos_for_less.out" check "$MI/pos_for_less.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: pos_for_less exit $rc" >&2; exit 1; fi
mi_expect "$MI/pos_for_less.err" "pos_for_less.kn:6:3: warning[W0001]: misleading indentation: expression at col 3 is still inside 'for' opened at line 4 col 5 (missing ')'?)"

# Positive 2: `while`
cat > "$MI/pos_while.kn" <<'EOF'
(fn main (params) (ret U32)
  (body
    (var i U32 0)
    (while (lt32 i 3)
      (assign i (add32 i 1))
    (assign i (add32 i 10)))
    (return i)))
EOF
rc=$(mi_run "$MI/pos_while.err" "$MI/pos_while.out" check "$MI/pos_while.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: pos_while exit $rc" >&2; exit 1; fi
mi_expect "$MI/pos_while.err" "warning[W0001]: misleading indentation: expression at col 5 is still inside 'while' opened at line 4 col 5"

# Positive 3: `then` (both standalone and inline after `if`)
cat > "$MI/pos_then.kn" <<'EOF'
(fn main (params) (ret U32)
  (body
    (var x U32 0)
    (if true (then
      (assign x 1)
    (assign x 2)))
    (return x)))
EOF
rc=$(mi_run "$MI/pos_then.err" "$MI/pos_then.out" check "$MI/pos_then.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: pos_then exit $rc" >&2; exit 1; fi
mi_expect "$MI/pos_then.err" "warning[W0001]: misleading indentation: expression at col 5 is still inside 'then' opened at line 4 col 14"

# Positive 4: `else` (dungeon-brawl/server/sim.kn:2919 shape)
cat > "$MI/pos_else.kn" <<'EOF'
(fn main (params) (ret U32)
  (body
    (var x U32 0)
    (if false
      (then (assign x 1))
      (else
        (assign x 2)
    (assign x 3)))
    (return x)))
EOF
rc=$(mi_run "$MI/pos_else.err" "$MI/pos_else.out" check "$MI/pos_else.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: pos_else exit $rc" >&2; exit 1; fi
mi_expect "$MI/pos_else.err" "warning[W0001]: misleading indentation: expression at col 5 is still inside 'else' opened at line 6 col 7"

# Positive 5: `match` clause
cat > "$MI/pos_match.kn" <<'EOF'
(enum MiTag (MiA) (MiB))
(fn main (params) (ret U32)
  (body
    (var x U32 0)
    (let (w t) MiA)
    (match t
      (MiA (assign x 1)
      (assign x 2))
      (MiB (assign x 3)))
    (return x)))
EOF
rc=$(mi_run "$MI/pos_match.err" "$MI/pos_match.out" check "$MI/pos_match.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: pos_match exit $rc" >&2; exit 1; fi
mi_expect "$MI/pos_match.err" "warning[W0001]: misleading indentation: expression at col 7 is still inside 'match clause' opened at line 7 col 7"

# Positive 6: `defer` and `thread_scope`
cat > "$MI/pos_defer_scope.kn" <<'EOF'
(fn main (params) (ret U32)
  (body
    (var x U32 0)
    (defer
      (assign x 1)
    (assign x 2))
    (thread_scope
      (assign x 3)
    (assign x 4))
    (return x)))
EOF
rc=$(mi_run "$MI/pos_defer_scope.err" "$MI/pos_defer_scope.out" check "$MI/pos_defer_scope.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: pos_defer_scope exit $rc" >&2; exit 1; fi
mi_expect "$MI/pos_defer_scope.err" "is still inside 'defer' opened at line 4 col 5"
mi_expect "$MI/pos_defer_scope.err" "is still inside 'thread_scope' opened at line 7 col 5"

# Positive 7: imported file points to the imported file, line, and col
cat > "$MI/imp_bad.kn" <<'EOF'
(fn mi_helper (params) (ret U32)
  (body
    (var a U32 0)
    (for (i 0..2)
      (assign a i)
    (assign a (add32 a 5)))
    (return a)))
EOF
cat > "$MI/imp_main.kn" <<'EOF'
(import "imp_bad.kn")
(fn main (params) (ret U32) (body (return (mi_helper))))
EOF
rc=$(mi_run "$MI/imp_main.err" "$MI/imp_main.out" check "$MI/imp_main.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: imp_main exit $rc" >&2; exit 1; fi
mi_expect "$MI/imp_main.err" "imp_bad.kn:6:5: warning[W0001]: misleading indentation: expression at col 5 is still inside 'for' opened at line 4 col 5"

# Positive 8: check --json with warning (ok: true, error_count: 0, warning_count: 1, severity: "warning")
rc=$(mi_run "$MI/pos_for_json.err" "$MI/pos_for_json.out" check --json "$MI/pos_for.kn")
if [ "$rc" -ne 0 ]; then echo "FAIL: pos_for --json exit $rc" >&2; exit 1; fi
if [ -s "$MI/pos_for_json.err" ]; then echo "FAIL: pos_for --json wrote stderr" >&2; cat "$MI/pos_for_json.err" >&2; exit 1; fi
if command -v python3 >/dev/null 2>&1; then
    python3 -I - "$MI/pos_for_json.out" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is True and d["error_count"] == 0 and d["warning_count"] == 1, d
ds = d["diagnostics"]
assert len(ds) == 1 and ds[0]["code"] == "W0001" and ds[0]["severity"] == "warning", ds
assert ds[0]["range"]["start"] == {"line": 6, "col": 5}, ds
PYEOF
fi

# Positive 9: -Werror and --werror on check, check --json, and build
rc=$(mi_run "$MI/werr.err" "$MI/werr.out" check -Werror "$MI/pos_for.kn")
if [ "$rc" -ne 1 ]; then echo "FAIL: -Werror check expected exit 1, got $rc" >&2; exit 1; fi
mi_expect "$MI/werr.err" "error[W0001]: misleading indentation"

rc=$(mi_run "$MI/werr_long.err" "$MI/werr_long.out" check --werror "$MI/pos_for.kn")
if [ "$rc" -ne 1 ]; then echo "FAIL: --werror check expected exit 1, got $rc" >&2; exit 1; fi
mi_expect "$MI/werr_long.err" "error[W0001]: misleading indentation"

rc=$(mi_run "$MI/werr_build.err" "$MI/werr_build.out" build -Werror "$MI/pos_for.kn" -o "$MI/pos_for.c")
if [ "$rc" -ne 1 ]; then echo "FAIL: -Werror build expected exit 1, got $rc" >&2; exit 1; fi
mi_expect "$MI/werr_build.err" "error[W0001]: misleading indentation"

rc=$(mi_run "$MI/werr_json.err" "$MI/werr_json.out" check --json -Werror "$MI/pos_for.kn")
if [ "$rc" -ne 1 ]; then echo "FAIL: -Werror --json expected exit 1, got $rc" >&2; exit 1; fi
if command -v python3 >/dev/null 2>&1; then
    python3 -I - "$MI/werr_json.err" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d["error_count"] == 1, d
assert d["diagnostics"][0]["code"] == "W0001" and d["diagnostics"][0]["severity"] == "error", d
PYEOF
fi

# Positive 10: --no-warn-indent (alone and combined with -Werror)
rc=$(mi_run "$MI/nwi.err" "$MI/nwi.out" check --no-warn-indent "$MI/pos_for.kn")
if [ "$rc" -ne 0 ] || [ -s "$MI/nwi.err" ]; then echo "FAIL: --no-warn-indent rc=$rc" >&2; cat "$MI/nwi.err" >&2; exit 1; fi
rc=$(mi_run "$MI/nwi_werr.err" "$MI/nwi_werr.out" check --no-warn-indent -Werror "$MI/pos_for.kn")
if [ "$rc" -ne 0 ] || [ -s "$MI/nwi_werr.err" ]; then echo "FAIL: --no-warn-indent -Werror rc=$rc" >&2; cat "$MI/nwi_werr.err" >&2; exit 1; fi

# Positive 11: explain W0001 and explain all
"$KERNC" explain W0001 > "$MI/explain_w.txt"
mi_expect "$MI/explain_w.txt" "W0001: misleading indentation"
mi_expect "$MI/explain_w.txt" "  fix: "
"$KERNC" explain all > "$MI/explain_all.txt"
mi_expect "$MI/explain_all.txt" "W0001: misleading indentation"

# Positive 12: kernc lsp publishes severity 2 with code W0001
MI_LSP_URI="file://$MI/pos_for.kn"
MI_LSP_TEXT='(fn main (params) (ret U32)\n  (body\n    (var acc U32 0)\n    (for (i 0..4)\n      (assign acc (add32 acc i))\n    (assign acc (add32 acc 10)))\n    (return acc)))'
{
    lsp_msg '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}'
    lsp_msg '{"jsonrpc":"2.0","method":"initialized","params":{}}'
    lsp_msg "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"$MI_LSP_URI\",\"languageId\":\"kernite\",\"version\":1,\"text\":\"$MI_LSP_TEXT\"}}}"
    lsp_msg '{"jsonrpc":"2.0","id":2,"method":"shutdown"}'
    lsp_msg '{"jsonrpc":"2.0","method":"exit"}'
} > "$MI/lsp_in.bin"
"$KERNC" lsp < "$MI/lsp_in.bin" > "$MI/lsp_out.bin"
mi_expect "$MI/lsp_out.bin" '"severity":2,"source":"kernc","code":"W0001"'

# Mixed warning + real error under --json must remain valid JSON (comma between entries)
cat > "$MI/pos_warn_and_err.kn" <<'EOF'
(fn main (params) (ret U32)
  (body
    (var acc U32 0)
    (for (i 0..4)
      (assign acc (add32 acc))
    (assign acc (add32 acc 1)))
    (return acc)))
EOF
rc=$(mi_run "$MI/warn_err.json" "$MI/warn_err.out" check --json "$MI/pos_warn_and_err.kn")
if [ "$rc" -ne 1 ]; then echo "FAIL: warn+err expected exit 1, got $rc" >&2; exit 1; fi
if command -v python3 >/dev/null 2>&1; then
    python3 -I - "$MI/warn_err.json" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d["error_count"] == 1 and d["warning_count"] == 1, d
assert [(x["code"], x["severity"]) for x in d["diagnostics"]] == [("W0001", "warning"), ("E0301", "error")], d
PYEOF
fi

# Negative cases: ALL must pass under -Werror with exit 0 and empty stderr!
cat > "$MI/neg_clean.kn" <<'EOF'
(enum MiNegTag (MiN0) (MiN1 U32))
(struct MiPair (a U32) (b U32))

(fn mi_neg_ok (params (w n U32) (w t MiNegTag)) (ret U32)
  (body
; comment at col 1 inside body
    (var acc U32 0)
    (for (i 0..n)
; comment at col 1 inside for
      (assign acc (add32 acc i))
    ) ; standalone closing paren at col 5
    (for (i 0..2) (assign acc (add32 acc i)))
    (while (lt32 acc 2)
      (assign acc (add32 acc 1)))
    (if (gt32 acc 0)
      (then
        (assign acc (add32 acc 1)))
      (else
        (if (eq32 acc 0)
          (then (assign acc 2))
          (else (assign acc 3)))))
    (if true (then (assign acc (add32 acc 1))) (else (assign acc 0)))
    (if true (then
      (assign acc (add32 acc 1))
      (assign acc (add32 acc 2))))
    (let (w _p) (MiPair
      acc
      (add32 acc 1)))
    (match t
      (MiN0 (assign acc (add32 acc 1)))
      ((MiN1 v)
        (assign acc (add32 acc v))))
    (defer
      (assign acc (add32 acc 0)))
    (thread_scope
      (assign acc (add32 acc 0)))
    (return acc)))

(fn main (params) (ret U32) (body (return (mi_neg_ok 3 (MiN1 4)))))
EOF
rc=$(mi_run "$MI/neg_clean.err" "$MI/neg_clean.out" check -Werror "$MI/neg_clean.kn")
if [ "$rc" -ne 0 ] || [ -s "$MI/neg_clean.err" ]; then
    echo "FAIL: neg_clean.kn triggered unexpected diagnostic (rc=$rc):" >&2
    cat "$MI/neg_clean.err" >&2
    exit 1
fi
echo "  [100/$TOTAL] ok: misleading_indentation (W0001 on for/while/then/else/match/defer/thread_scope/import, JSON, -Werror, --no-warn-indent, explain, LSP, 0 false positives)"

# 101. u64_mmap_test: unaligned portable U64 load/store, ctz32/ctz64/popcount32, read-only Mmap + thread_scope + drop glue + trap unwind
unit_suite 101 u64_mmap_test "6 passed, 0 failed" "u64_mmap (unaligned LE U64 load/store, OOB traps, ctz32/ctz64/popcount32, read-only Mmap, empty/missing/dir, thread_scope, drop glue, trap unwind)"

# 102. simd_u8x16_test: 128-bit SIMD U8x16 verified on BOTH native backend (NEON/SSE2) AND ISO C99 scalar fallback
unit_suite 102 simd_u8x16_test "6 passed, 0 failed" "simd_u8x16 native (NEON/SSE2 backend, all 21 ops, unsigned edges, movemask, unaligned, struct/var/DynBuf/Fn/secure_zero, OOB traps)"
"$KERNC" test "$ROOT/tests/unit/simd_u8x16_test.kn" -o "$OUT_DIR/ut_simd_scalar.c"
compile_c "$OUT_DIR/ut_simd_scalar.c" "$OUT_DIR/ut_simd_scalar" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -DKN_SIMD_SCALAR=1"
simd_sc_out="$(run_bin "$OUT_DIR/ut_simd_scalar")"
case "$simd_sc_out" in
    *"6 passed, 0 failed"*) ;;
    *) echo "FAIL: simd_u8x16_test scalar fallback:" >&2; echo "$simd_sc_out" >&2; exit 1 ;;
esac
echo "  [102b/$TOTAL] ok: simd_u8x16 scalar fallback (-DKN_SIMD_SCALAR=1 ISO C99, 6 passed, 0 failed)"

# 103. mmap_simd_safety_neg: MVS/linearity/type/CT safety negatives, LSP check, and freestanding isolation
assert_fails mmap_unclosed '(fn main (params) (ret U32) (body
  (let (1 p) (dbuf_new U8 4))
  (let (1 m) (mmap_open_read (read p)))
  (dbuf_free p)
  (return (mmap_len (read m)))))' "never consumed"
assert_fails mmap_consume '(fn main (params) (ret U32) (body
  (let (1 p) (dbuf_new U8 4))
  (let (1 m) (mmap_open_read (read p)))
  (dbuf_free p)
  (consume m)
  (return 0)))' "cannot use consume on a Mmap"
assert_fails mmap_slice_after_close '(fn main (params) (ret U32) (body
  (let (1 p) (dbuf_new U8 4))
  (let (1 m) (mmap_open_read (read p)))
  (dbuf_free p)
  (let (w s) (mmap_as_slice (read m)))
  (mmap_close m)
  (return (slice_len s))))' "invalidated or moved"
assert_fails mmap_return_local_slice '(fn bad (params) (ret (Slice U8)) (body
  (let (1 p) (dbuf_new U8 4))
  (let (1 m) (mmap_open_read (read p)))
  (dbuf_free p)
  (let (w s) (mmap_as_slice (read m)))
  (mmap_close m)
  (return s)))
(fn main (params) (ret U32) (body (return 0)))' "cannot return Slice"
assert_fails mmap_slice_unscoped_spawn '(fn worker (params (w s (Slice U8))) (ret U32) (body (return (slice_len s))))
(fn main (params) (ret U32) (body
  (let (1 p) (dbuf_new U8 4))
  (let (1 m) (mmap_open_read (read p)))
  (dbuf_free p)
  (let (w s) (mmap_as_slice (read m)))
  (let (1 h) (thread_spawn worker s))
  (let (w r) (thread_join h))
  (mmap_close m)
  (return r)))' "unscoped thread"
assert_fails mmap_close_in_scope '(fn reader (params (read m Mmap)) (ret U32) (body (return (mmap_len (read m)))))
(fn main (params) (ret U32) (body
  (let (1 p) (dbuf_new U8 4))
  (let (1 m) (mmap_open_read (read p)))
  (dbuf_free p)
  (var r U32 0)
  (thread_scope ((read m))
    (let (1 h) (scope_spawn reader (read m)))
    (mmap_close m)
    (assign r (thread_join h)))
  (return r)))' "immutably borrowed"
assert_fails slice_store_u64_immut '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U8 16))
  (dbuf_resize (inout b) 16 0)
  (let (1 s) (dbuf_as_slice (read b)))
  (slice_store_u64_le s 0 (cast U64 1))
  (dbuf_free b)
  (return 0)))' "mutable (SliceMut U8)"
assert_fails u8x16_store_immut '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U8 16))
  (dbuf_resize (inout b) 16 0)
  (let (1 s) (dbuf_as_slice (read b)))
  (u8x16_store_slice s 0 (u8x16_zero))
  (dbuf_free b)
  (return 0)))' "mutable (SliceMut U8)"
assert_fails slice_load_u64_wrong_elem '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_resize (inout b) 4 0)
  (let (w s) (dbuf_as_slice (read b)))
  (let (w v) (slice_load_u64_le s 0))
  (dbuf_free b)
  (return (cast U32 v))))' "type mismatch"
assert_fails u8x16_load_wrong_elem '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U32 4))
  (dbuf_resize (inout b) 4 0)
  (let (w s) (dbuf_as_slice (read b)))
  (let (w v) (u8x16_load_slice s 0))
  (dbuf_free b)
  (return (u8x16_sum v))))' "type mismatch"
assert_fails secret_off_slice_load_u64 '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U8 16))
  (dbuf_resize (inout b) 16 0)
  (let (w s) (dbuf_as_slice (read b)))
  (let (w sec (Secret U32)) (secret_wrap 0))
  (let (w v) (slice_load_u64_le s sec))
  (dbuf_free b)
  (return (cast U32 v))))' "secret timing violation"
assert_fails secret_off_u8x16_load '(fn main (params) (ret U32) (body
  (let (1 b) (dbuf_new U8 16))
  (dbuf_resize (inout b) 16 0)
  (let (w s) (dbuf_as_slice (read b)))
  (let (w sec (Secret U32)) (secret_wrap 0))
  (let (w v) (u8x16_load_slice s sec))
  (dbuf_free b)
  (return (u8x16_sum v))))' "secret timing violation"
assert_fails secret_lane_u8x16_extract '(fn main (params) (ret U32) (body
  (let (w sec (Secret U32)) (secret_wrap 0))
  (return (cast U32 (u8x16_extract (u8x16_zero) sec)))))' "secret timing violation"

# LSP diagnostics check on valid and invalid Mmap/U8x16 documents
MS_LSP="$OUT_DIR/mmap_simd_lsp"
mkdir -p "$MS_LSP"
MS_OK_TEXT='(fn main (params) (ret U32)\n  (body\n    (let (w v) (u8x16_splat 1))\n    (let (1 p) (dbuf_new U8 0))\n    (let (1 m) (mmap_open_read (read p)))\n    (dbuf_free p)\n    (let (w n) (mmap_len (read m)))\n    (mmap_close m)\n    (return (add32 n (u8x16_sum v)))))'
MS_BAD_TEXT='(fn main (params) (ret U32)\n  (body\n    (let (1 p) (dbuf_new U8 0))\n    (let (1 m) (mmap_open_read (read p)))\n    (dbuf_free p)\n    (let (w s) (mmap_as_slice (read m)))\n    (mmap_close m)\n    (return (slice_len s))))'
{
    lsp_msg '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}'
    lsp_msg '{"jsonrpc":"2.0","method":"initialized","params":{}}'
    lsp_msg "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file://$MS_LSP/ok.kn\",\"languageId\":\"kernite\",\"version\":1,\"text\":\"$MS_OK_TEXT\"}}}"
    lsp_msg "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file://$MS_LSP/bad.kn\",\"languageId\":\"kernite\",\"version\":1,\"text\":\"$MS_BAD_TEXT\"}}}"
    lsp_msg '{"jsonrpc":"2.0","id":2,"method":"shutdown"}'
    lsp_msg '{"jsonrpc":"2.0","method":"exit"}'
} > "$MS_LSP/in.bin"
"$KERNC" lsp < "$MS_LSP/in.bin" > "$MS_LSP/out.bin"
grep -q 'ok.kn","diagnostics":\[\]' "$MS_LSP/out.bin" || { echo "FAIL: LSP reported unexpected diagnostic on valid Mmap/U8x16" >&2; cat "$MS_LSP/out.bin" >&2; exit 1; }
grep -q '"code":"E0602"' "$MS_LSP/out.bin" || { echo "FAIL: LSP missed E0602 on use-after-mmap_close" >&2; cat "$MS_LSP/out.bin" >&2; exit 1; }

# Freestanding emission guard: RP2040 app must not pull in mmap/NEON/SSE2 headers
"$KERNC" build "$ROOT/examples/embedded/rp2040/rp2040_app.kn" -o "$OUT_DIR/rp2040_guard.c"
if grep -qE '<sys/mman\.h>|<arm_neon\.h>|<emmintrin\.h>' "$OUT_DIR/rp2040_guard.c"; then
    echo "FAIL: freestanding rp2040_app.c unexpectedly included mmap or SIMD headers" >&2
    exit 1
fi
echo "  [103/$TOTAL] ok: mmap_simd_safety_neg (13 MVS/linearity/type/CT negatives, LSP ok+E0602, freestanding RP2040 guard)"

# 104. bce: static Bounds Check Elimination (positive zero-check emit-C + runtime,
#      negative conserved-check emit-C + exit-77 trap checks + thread_join_try).
"$KERNC" test "$ROOT/tests/unit/bce_test.kn" -o "$OUT_DIR/ut_bce.c"
compile_c "$OUT_DIR/ut_bce.c" "$OUT_DIR/ut_bce" "-Wextra -Wconversion -Wsign-conversion"
set +e
bce_out="$(run_bin "$OUT_DIR/ut_bce")"
bce_rc=$?
set -e
if [ "$bce_rc" -ne 0 ] || ! echo "$bce_out" | grep -Fxq "2 passed, 0 failed"; then
    echo "FAIL: tests/unit/bce_test.kn (rc=$bce_rc):" >&2
    echo "$bce_out" >&2
    exit 1
fi

BCE_DIR="$OUT_DIR/bce_emit"
mkdir -p "$BCE_DIR"
cat > "$BCE_DIR/pos.kn" <<KN
(struct BceCell (v U8))
(fn pos_all (params (inout b (DynBuf U8)) (inout cb (DynBuf BceCell)) (w s (SliceMut U8)) (w str Str) (w v U32) (w u U8) (w mvec U8x16)) (ret U64)
  (body
    (var acc U64 0)
    (let (w sn) (slice_len s))
    (for (i 0..sn)
      (slice_set s i (cast U8 (and32 i 255)))
      (assign acc (add64 acc (cast U64 (slice_get s i)))))
    (let (w bn) (dbuf_len b))
    (for (j 0..bn)
      (dbuf_set b j (cast U8 (and32 j 255)))
      (assign acc (add64 acc (cast U64 (dbuf_get b j)))))
    (let (w cbn) (dbuf_len cb))
    (for (j2 0..cbn)
      (set! (at cb j2) v (cast U8 (and32 j2 255)))
      (assign acc (add64 acc (cast U64 (get (at cb j2) v)))))
    (if (lt32 0 cbn)
      (then
        (dbuf_borrow_mut cb 0 p
          (set! p v 1))
        (dbuf_borrow_read cb 0 q
          (assign acc (add64 acc (cast U64 (get q v)))))))
    (let (w sl) (str_len str))
    (for (k 0..sl)
      (assign acc (add64 acc (cast U64 (str_get str k)))))
    (if (andb (le32 v (add32 v 8)) (le32 (add32 v 8) sn))
      (then
        (slice_store_u64_le s v acc)
        (assign acc (add64 acc (slice_load_u64_le s v)))))
    (if (andb (le32 16 bn) (le32 v (sub32 bn 16)))
      (then
        (u8x16_store_dbuf b v mvec)
        (let (w rv) (u8x16_load_dbuf b v))
        (dbuf_store_u64_le b v acc)
        (assign acc (add64 acc (add64 (dbuf_load_u64_le b v) (cast U64 (u8x16_sum rv)))))))
    (if (andb (le32 v sn) (le32 16 (sub32 sn v)))
      (then
        (u8x16_store_slice s v mvec)
        (let (w rv2) (u8x16_load_slice s v))
        (assign acc (add64 acc (cast U64 (u8x16_sum rv2))))))
    (if (eq32 sn 256)
      (then
        (assign acc (add64 acc (cast U64 (slice_get s (and32 v 255)))))
        (assign acc (add64 acc (cast U64 (slice_get s (u8_to_u32 u)))))
        (assign acc (add64 acc (cast U64 (slice_get s (mod32 v 256)))))
        (assign acc (add64 acc (cast U64 (slice_get s (shr32 v 24)))))
        (let (w mm) (u8x16_movemask mvec))
        (if (ne32 mm 0)
          (then (assign acc (add64 acc (cast U64 (slice_get s (ctz32 mm)))))))))
    (var rem U32 sn)
    (while (ge32 rem 16)
      (let (w v1) (u8x16_load_slice s (sub32 rem 16)))
      (assign acc (add64 acc (cast U64 (u8x16_sum v1))))
      (assign rem (sub32 rem 16)))
    (var pos U32 0)
    (while (le32 64 (sub32 sn pos))
      (let (w w0) (u8x16_load_slice s pos))
      (let (w w1) (u8x16_load_slice s (add32 pos 48)))
      (assign acc (add64 acc (cast U64 (u8x16_sum (u8x16_xor w0 w1)))))
      (assign pos (add32 pos 64)))
    (return acc)))
(fn main (params) (ret U32) (body (return 0)))
KN
"$KERNC" build "$BCE_DIR/pos.kn" -o "$BCE_DIR/pos.c"
compile_c "$BCE_DIR/pos.c" "$BCE_DIR/pos" "-Wextra -Wconversion -Wsign-conversion"
pos_body="$(python3 -c "import sys; s=open(sys.argv[1]).read(); i=s.index('uint64_t pos_all('); j=s.index('\n}\n', i); print(s[i:j])" "$BCE_DIR/pos.c")"
if echo "$pos_body" | grep -qE '_get\(|_set\(|_load_u64_le\(|_store_u64_le\(|_load_u8x16\(|_store_u8x16\(|_at_read\(|_at_mut\(|KN_TRAP\(|\.len \?'; then
    echo "FAIL: pos_all still contains a runtime bounds check:" >&2
    echo "$pos_body" >&2
    exit 1
fi
if grep -v '^#define KN_TRAP()' "$BCE_DIR/pos.c" | grep -qE 'KN_TRAP\(|_get\(|_set\(|_load_u64_le\(|_store_u64_le\(|_load_u8x16\(|_store_u8x16\(|_at_read\(|_at_mut\('; then
    echo "FAIL: pos.c emitted checked helper definitions even though pos_all has 0 checks" >&2
    exit 1
fi

bce_neg_check() {
    local name="$1" body="$2" want_pat="$3"
    cat > "$BCE_DIR/$name.kn" <<KN
(fn shrink (params (inout b (DynBuf U8))) (ret Unit) (body (dbuf_clear b)))
(fn main (params) (ret U32)
  (body
$body))
KN
    "$KERNC" build "$BCE_DIR/$name.kn" -o "$BCE_DIR/$name.c"
    if ! grep -qE "$want_pat" "$BCE_DIR/$name.c"; then
        echo "FAIL: BCE unsafely eliminated check in $name (expected $want_pat)" >&2
        cat "$BCE_DIR/$name.c" >&2
        exit 1
    fi
    "$CC" -std=c99 -Wall -Werror -pedantic -O2 -D'KN_TRAP()=exit(77)' "$BCE_DIR/$name.c" -o "$BCE_DIR/$name"
    set +e
    run_bin "$BCE_DIR/$name" > /dev/null 2>&1
    local rc=$?
    set -e
    if [ "$rc" -ne 77 ]; then
        echo "FAIL: BCE negative $name expected exit 77, got $rc" >&2
        exit 1
    fi
}
bce_neg_check wrap '    (let (1 b) (dbuf_new U8 16)) (dbuf_resize b 16 1) (let (w i U32) 0xFFFFFFF0) (if (le32 (add32 i 16) (dbuf_len b)) (then (let (w v) (dbuf_get b i)) (dbuf_free b) (return (u8_to_u32 v)))) (dbuf_free b) (return 0)' '_get\('
bce_neg_check udf '    (let (1 b) (dbuf_new U8 4)) (dbuf_resize b 4 1) (let (w n) (dbuf_len b)) (let (w i U32) 100) (if (le32 i (sub32 n 16)) (then (let (w v) (dbuf_get b i)) (dbuf_free b) (return (u8_to_u32 v)))) (dbuf_free b) (return 0)' '_get\('
bce_neg_check stale_clr '    (let (1 b) (dbuf_new U8 8)) (dbuf_resize b 8 1) (if (lt32 3 (dbuf_len b)) (then (dbuf_clear b) (let (w v) (dbuf_get b 3)) (dbuf_free b) (return (u8_to_u32 v)))) (dbuf_free b) (return 0)' '_get\('
bce_neg_check stale_io '    (let (1 b) (dbuf_new U8 8)) (dbuf_resize b 8 1) (if (lt32 2 (dbuf_len b)) (then (shrink (inout b)) (let (w v) (dbuf_get b 2)) (dbuf_free b) (return (u8_to_u32 v)))) (dbuf_free b) (return 0)' '_get\('
bce_neg_check stale_br '    (let (1 b) (dbuf_new U8 8)) (dbuf_resize b 8 1) (if (eq32 (dbuf_len b) 8) (then (dbuf_clear b)) (else (dbuf_push b 2))) (let (w v) (dbuf_get b 4)) (dbuf_free b) (return (u8_to_u32 v))' '_get\('
bce_neg_check stale_lp '    (let (1 b) (dbuf_new U8 8)) (dbuf_resize b 8 1) (let (w i U32) 3) (if (lt32 i (dbuf_len b)) (then (for (k 0..1) (dbuf_clear b)) (let (w v) (dbuf_get b i)) (dbuf_free b) (return (u8_to_u32 v)))) (dbuf_free b) (return 0)' '_get\('
bce_neg_check mask_obo '    (let (1 b) (dbuf_new U8 255)) (dbuf_resize b 255 1) (let (w v U32) 255) (let (w r) (dbuf_get b (and32 v 255))) (dbuf_free b) (return (u8_to_u32 r))' '_get\('
bce_neg_check wide15 '    (let (1 b) (dbuf_new U8 16)) (dbuf_resize b 16 1) (let (w n) (dbuf_len b)) (let (w v) (u8x16_load_dbuf b (sub32 n 15))) (dbuf_free b) (return (u8x16_sum v))' '_load_u8x16\('
bce_neg_check sub_unguard '    (let (1 b) (dbuf_new U8 4)) (dbuf_resize b 4 1) (let (w n) (dbuf_len b)) (let (w i U32) 100) (if (le32 16 (sub32 n i)) (then (let (w v) (u8x16_load_dbuf b i)) (dbuf_free b) (return (u8x16_sum v)))) (dbuf_free b) (return 0)' '_load_u8x16\('
echo "  [104/$TOTAL] ok: bce (0 checks in pos_all emit-c, 9 conserved-check exit-77 negatives, bce_test.kn)"

# 105. lsp_completion_references: `kernc lsp` protocol tests for
#      textDocument/completion (locals, scoping, shadowing, decls, variants,
#      struct fields including generic/named/unpack/incomplete buffers, import
#      module paths, live unsaved edits) and textDocument/references (locals,
#      for-range sub-tokens, struct fields without cross-struct collision,
#      top-level/variant/const across disk + open unsaved buffers,
#      includeDeclaration true/false, UTF-16/UTF-8, strict framing).
if command -v python3 >/dev/null 2>&1; then
    LSP105_DIR="$OUT_DIR/lsp_proj"
    rm -rf "$LSP105_DIR"
    mkdir -p "$LSP105_DIR/sub"
    python3 - "$KERNC" "$LSP105_DIR" "$OUT_DIR/lsp_105_in.bin" "$OUT_DIR/lsp_105_out.bin" <<'PY'
import json
import os
import subprocess
import sys
import urllib.parse
from collections import Counter

kernc, proj_dir, in_log, out_log = sys.argv[1:5]
proj_dir = os.path.realpath(proj_dir)

def to_uri(path):
    return "file://" + urllib.parse.quote(path, safe="/-._~")

def write_file(rel, content):
    full = os.path.join(proj_dir, rel)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "w", encoding="utf-8") as f:
        f.write(content)
    return full

write_file("kern.mod", "module example.com/lspproj\n\nkern 0.13\n")

geom_src = "\n".join([
    "(const ORIGIN_X U32 10)",
    "(struct Vec2 (vx U32) (vy U32))",
    "(struct Rect (vx U32) (vw U32))",
    "(struct (Box T) (inner T))",
    "(enum Color (Red) (Rgb U8 U8 U8))",
    "; Adds two Vec2 values.",
    "(fn vec_add (params (w a Vec2) (w b Vec2)) (ret Vec2)",
    "  (body",
    "    (return (Vec2 (add32 (get a vx) (get b vx)) (add32 (get a vy) (get b vy))))))",
    "(fn (wrap_box T) (params (w x T)) (ret (Box T))",
    "  (body",
    "    (return (Box x))))",
    "",
])
geom_path = write_file("geom.kn", geom_src)

sub_src = "\n".join([
    "(fn sub_scale (params (w x U32)) (ret U32)",
    "  (body",
    "    (return (mul32 x 2))))",
    "",
])
sub_path = write_file("sub/helper.kn", sub_src)

other_src = "\n".join([
    '(import "geom.kn")',
    "; mentions vec_add and ORIGIN_X in comment",
    "(fn other_use (params (w p Vec2) (w r Rect)) (ret U32)",
    "  (body",
    '    (let (w txt) "vec_add ORIGIN_X Red")',
    "    (let (w q) (vec_add p p))",
    "    (var rr Rect r)",
    "    (set! rr vx 9)",
    "    (let (w c Color) Red)",
    "    (return (add32 (add32 (get q vx) (get rr vx)) ORIGIN_X))))",
    "(fn shadow_fn (params (w vec_add U32)) (ret U32)",
    "  (body",
    "    (let (w vx U32) 3)",
    "    (return (add32 vec_add vx))))",
    "",
])
other_path = write_file("other.kn", other_src)

app_src = "\n".join([
    '(import "geom.kn")',
    '(import "sub/helper.kn")',
    "(fn use_loop (params (w limit U32)) (ret U32)",
    "  (body",
    "    (var acc U32 0)",
    "    (for (i 0..limit)",
    "      (assign acc (add32 acc i)))",
    "    (return acc)))",
    "(fn other_loop (params (w limit U32)) (ret U32)",
    "  (body",
    "    (return limit)))",
    "(fn demo (params (w v Vec2) (w r Rect)) (ret U32)",
    "  (body",
    "    (let (w local_early U32) 1)",
    "    (if (gt32 local_early 0)",
    "      (then",
    "        (let (w only_then U32) 2)",
    "        (let (w _t U32) only_then))",
    "      (else",
    "        (let (w only_else U32) 3)",
    "        (let (w _e U32) only_else)))",
    "    (let (w v2) (vec_add v (Vec2 :vx ORIGIN_X :vy 2)))",
    "    (var mv Vec2 v2)",
    "    (set! mv vx 5)",
    "    (let (w b (Box Vec2)) (wrap_box v2))",
    "    (let (w bx) (get (field b inner) vx))",
    "    (let (w off) (offset_of Vec2 vx))",
    "    (let (w c Color) Red)",
    "    (let (w sc) (sub_scale bx))",
    "    (let (w vx U32) 7)",
    "    (let (w u_src Vec2) mv)",
    "    (unpack u_src (:vx ux :vy uy))",
    "    (let (w late_local U32) 9)",
    "    (return (add32 (add32 (add32 ux uy) (add32 sc off)) (add32 vx (add32 late_local (get r vx)))))))",
    '(fn utf_fn (params (w v Vec2)) (ret U32) (body (let (w s) "é😀") (return (get v vx))))',
    "(fn main (params) (ret U32) (body (return 0)))",
    "",
])
app_path = write_file("app.kn", app_src)

def frame(obj):
    raw = json.dumps(obj, separators=(",", ":")).encode("utf-8")
    return f"Content-Length: {len(raw)}\r\n\r\n".encode("ascii") + raw

def read_all_framed(data):
    msgs = []
    pos = 0
    while pos < len(data):
        sep = data.find(b"\r\n\r\n", pos)
        assert sep != -1, f"missing header separator at {pos}"
        hdr = data[pos:sep].decode("ascii")
        assert hdr.lower().startswith("content-length:"), f"bad header: {hdr!r}"
        size = int(hdr.split(":", 1)[1].strip())
        body_start = sep + 4
        body_end = body_start + size
        assert body_end <= len(data), f"truncated body at {pos}: need {size}, have {len(data) - body_start}"
        body = data[body_start:body_end].decode("utf-8")
        msgs.append(json.loads(body))
        pos = body_end
    return msgs

def line_col_of(text, needle, occurrence=0, utf8=False):
    start = 0
    idx = -1
    for _ in range(occurrence + 1):
        idx = text.find(needle, start)
        assert idx != -1, f"needle {needle!r} (#{occurrence}) not found"
        start = idx + 1
    ln = text.count("\n", 0, idx)
    ls = text.rfind("\n", 0, idx) + 1
    pref = text[ls:idx]
    if utf8:
        col = len(pref.encode("utf-8"))
    else:
        col = len(pref.encode("utf-16-le")) // 2
    return ln, col

def run_session(reqs, save_paths=None):
    payload = b"".join(frame(r) for r in reqs)
    if save_paths:
        with open(save_paths[0], "wb") as f:
            f.write(payload)
    proc = subprocess.run([kernc, "lsp"], input=payload, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    assert proc.stderr == b"", f"unexpected stderr from kernc lsp: {proc.stderr!r}"
    if save_paths:
        with open(save_paths[1], "wb") as f:
            f.write(proc.stdout)
    return proc.returncode, read_all_framed(proc.stdout)

def by_id(msgs):
    return {m["id"]: m for m in msgs if "id" in m}

def item_map(resp):
    r = resp["result"]
    assert "items" in r and isinstance(r["items"], list), resp
    return {it["label"]: it for it in r["items"]}

def loc_set(resp, texts_by_uri, utf8=False):
    out = set()
    for loc in resp["result"]:
        uri = loc["uri"]
        rng = loc["range"]
        txt = texts_by_uri[uri]
        lines = txt.split("\n")
        l1, c1 = rng["start"]["line"], rng["start"]["character"]
        l2, c2 = rng["end"]["line"], rng["end"]["character"]
        assert l1 == l2, f"multi-line ref range: {loc}"
        raw_line = lines[l1]
        if utf8:
            bline = raw_line.encode("utf-8")
            tok = bline[c1:c2].decode("utf-8")
        else:
            u16 = raw_line.encode("utf-16-le")
            tok = u16[c1 * 2 : c2 * 2].decode("utf-16-le")
        out.add((os.path.basename(urllib.parse.unquote(uri[7:])), l1, c1, tok))
    return out

proj_uri = to_uri(proj_dir)
app_uri = to_uri(app_path)
geom_uri = to_uri(geom_path)
other_uri = to_uri(other_path)
sub_uri = to_uri(sub_path)
texts = {app_uri: app_src, geom_uri: geom_src, other_uri: other_src, sub_uri: sub_src}

reqs = []
nid = 1
def req(method, params):
    global nid
    i = nid
    nid += 1
    reqs.append({"jsonrpc": "2.0", "id": i, "method": method, "params": params})
    return i

def notif(method, params):
    reqs.append({"jsonrpc": "2.0", "method": method, "params": params})

def make_comp_doc(base, line_idx, new_line, col_char):
    lines = base.split("\n")
    lines[line_idx] = new_line
    return "\n".join(lines), line_idx, col_char

id_init = req("initialize", {"rootUri": proj_uri, "capabilities": {"general": {"positionEncodings": ["utf-16"]}}})
notif("initialized", {})
notif("textDocument/didOpen", {"textDocument": {"uri": app_uri, "languageId": "kernite", "version": 1, "text": app_src}})

else_doc_uri = to_uri(os.path.join(proj_dir, "comp_scope.kn"))
else_lines = app_src.split("\n")
else_idx = [i for i, l in enumerate(else_lines) if "(let (w _e U32)" in l][0]
else_src, el_l, el_c = make_comp_doc(app_src, else_idx, "        (let (w _e U32) only_e", len("        (let (w _e U32) only_e"))
notif("textDocument/didOpen", {"textDocument": {"uri": else_doc_uri, "languageId": "kernite", "version": 1, "text": else_src}})
id_comp_else = req("textDocument/completion", {"textDocument": {"uri": else_doc_uri}, "position": {"line": el_l, "character": el_c}})

gen_src, gen_l, gen_c = make_comp_doc(app_src, else_idx, "        (let (w _e U32) )", len("        (let (w _e U32) "))
notif("textDocument/didChange", {"textDocument": {"uri": else_doc_uri, "version": 2}, "contentChanges": [{"text": gen_src}]})
id_comp_gen = req("textDocument/completion", {"textDocument": {"uri": else_doc_uri}, "position": {"line": gen_l, "character": gen_c}})

loop_idx = [i for i, l in enumerate(else_lines) if "(assign acc (add32 acc i))" in l][0]
loop_src, lp_l, lp_c = make_comp_doc(app_src, loop_idx, "      (assign acc (add32 acc ", len("      (assign acc (add32 acc "))
notif("textDocument/didChange", {"textDocument": {"uri": else_doc_uri, "version": 3}, "contentChanges": [{"text": loop_src}]})
id_comp_loop = req("textDocument/completion", {"textDocument": {"uri": else_doc_uri}, "position": {"line": lp_l, "character": lp_c}})

def field_comp(doc_ver, line_match, new_line, cursor_marker="|"):
    idx = [i for i, l in enumerate(else_lines) if line_match in l][0]
    col = new_line.index(cursor_marker)
    clean_line = new_line.replace(cursor_marker, "")
    src, l, c = make_comp_doc(app_src, idx, clean_line, col)
    notif("textDocument/didChange", {"textDocument": {"uri": else_doc_uri, "version": doc_ver}, "contentChanges": [{"text": src}]})
    return req("textDocument/completion", {"textDocument": {"uri": else_doc_uri}, "position": {"line": l, "character": c}})

id_cf_vec = field_comp(4, "(let (w v2)", "    (let (w v2) (get v |))")
id_cf_rect = field_comp(5, "(let (w v2)", "    (let (w v2) (get r v|))")
id_cf_gen = field_comp(6, "(let (w bx)", "    (let (w bx) (get (field b inner) |))")
id_cf_set = field_comp(7, "(set! mv vx 5)", "    (set! mv | 5)")
id_cf_fld = field_comp(8, "(let (w bx)", "    (let (w bx) (field b |))")
id_cf_off = field_comp(9, "(let (w off)", "    (let (w off) (offset_of Vec2 |))")
id_cf_ctor = field_comp(10, "(let (w v2)", "    (let (w v2) (Vec2 :|))")
id_cf_unp = field_comp(11, "(unpack u_src", "    (unpack u_src (:|))")

inc_src = "\n".join(app_src.split("\n")[:22] + ["    (let (w z) (get v v"])
notif("textDocument/didChange", {"textDocument": {"uri": else_doc_uri, "version": 12}, "contentChanges": [{"text": inc_src}]})
id_cf_inc = req("textDocument/completion", {"textDocument": {"uri": else_doc_uri}, "position": {"line": 22, "character": len("    (let (w z) (get v v")}})

inc_loc_src = "\n".join(app_src.split("\n")[:14] + ["    (add32 local_e"])
notif("textDocument/didChange", {"textDocument": {"uri": else_doc_uri, "version": 13}, "contentChanges": [{"text": inc_loc_src}]})
id_cl_inc = req("textDocument/completion", {"textDocument": {"uri": else_doc_uri}, "position": {"line": 14, "character": len("    (add32 local_e")}})

cmt_src = '; hello\n(let (w x) "world")\n'
cmt_uri = to_uri(os.path.join(proj_dir, "cmt.kn"))
notif("textDocument/didOpen", {"textDocument": {"uri": cmt_uri, "languageId": "kernite", "version": 1, "text": cmt_src}})
id_c_cmt = req("textDocument/completion", {"textDocument": {"uri": cmt_uri}, "position": {"line": 0, "character": 5}})
id_c_str = req("textDocument/completion", {"textDocument": {"uri": cmt_uri}, "position": {"line": 1, "character": 15}})

def imp_comp(ver, text_line, marker="|"):
    col = text_line.index(marker)
    clean = text_line.replace(marker, "")
    src = clean + "\n" + "\n".join(app_src.split("\n")[1:])
    notif("textDocument/didChange", {"textDocument": {"uri": else_doc_uri, "version": ver}, "contentChanges": [{"text": src}]})
    return req("textDocument/completion", {"textDocument": {"uri": else_doc_uri}, "position": {"line": 0, "character": col}})

id_ci_root = imp_comp(14, '(import "|")')
id_ci_sub = imp_comp(15, '(import "sub/|")')
id_ci_std = imp_comp(16, '(import "std/st|")')
notif("textDocument/didClose", {"textDocument": {"uri": else_doc_uri}})

va_l, va_c = line_col_of(app_src, "vec_add")
id_ref_va_inc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": va_l, "character": va_c + 2}, "context": {"includeDeclaration": True}})
id_ref_va_exc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": va_l, "character": va_c + 2}, "context": {"includeDeclaration": False}})

v2_l, v2_c = line_col_of(app_src, "Vec2")
id_ref_v2_inc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": v2_l, "character": v2_c + 1}, "context": {"includeDeclaration": True}})

rd_l, rd_c = line_col_of(app_src, "Red")
id_ref_red_inc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": rd_l, "character": rd_c + 1}, "context": {"includeDeclaration": True}})

ox_l, ox_c = line_col_of(app_src, "ORIGIN_X")
id_ref_ox_inc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": ox_l, "character": ox_c + 2}, "context": {"includeDeclaration": True}})

lim_l, lim_c = line_col_of(app_src, "limit", 0)
id_ref_lim_inc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": lim_l, "character": lim_c + 1}, "context": {"includeDeclaration": True}})
id_ref_lim_exc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": lim_l, "character": lim_c + 1}, "context": {"includeDeclaration": False}})

vx_l, vx_c = line_col_of(app_src, "vx", 0)
id_ref_vx_inc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": vx_l, "character": vx_c + 1}, "context": {"includeDeclaration": True}})
id_ref_vx_exc = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": vx_l, "character": vx_c + 1}, "context": {"includeDeclaration": False}})

# Find `vx` inside utf_fn specifically
utf_fn_idx = app_src.index('(fn utf_fn')
utf_vx_idx = app_src.index('(get v vx)', utf_fn_idx) + len('(get v ')
utf_l = app_src.count('\n', 0, utf_vx_idx)
utf_ls = app_src.rfind('\n', 0, utf_vx_idx) + 1
utf_c = len(app_src[utf_ls:utf_vx_idx].encode('utf-16-le')) // 2
assert "é😀" in app_src.split("\n")[utf_l]
id_ref_utf16 = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": utf_l, "character": utf_c + 1}, "context": {"includeDeclaration": False}})

geom_mod_src = geom_src + "(fn fresh_fn (params (w z U32)) (ret U32) (body (return z)))\n"
notif("textDocument/didOpen", {"textDocument": {"uri": geom_uri, "languageId": "kernite", "version": 1, "text": geom_src}})
notif("textDocument/didChange", {"textDocument": {"uri": geom_uri, "version": 2}, "contentChanges": [{"text": geom_mod_src}]})
live_lines = app_src.split("\n")
live_idx = [i for i, l in enumerate(live_lines) if "(let (w late_local U32)" in l][0]
live_app_src, lv_l, lv_c = make_comp_doc(app_src, live_idx, "    (let (w late_local U32) (fresh_", len("    (let (w late_local U32) (fresh_"))
notif("textDocument/didChange", {"textDocument": {"uri": app_uri, "version": 2}, "contentChanges": [{"text": live_app_src}]})
id_comp_live = req("textDocument/completion", {"textDocument": {"uri": app_uri}, "position": {"line": lv_l, "character": lv_c}})

live_app_ref = app_src.replace("(return 0)", "(let (w _z) (vec_add (Vec2 1 2) (Vec2 3 4))) (return 0)")
notif("textDocument/didChange", {"textDocument": {"uri": app_uri, "version": 3}, "contentChanges": [{"text": live_app_ref}]})
id_ref_va_live = req("textDocument/references", {"textDocument": {"uri": app_uri}, "position": {"line": va_l, "character": va_c + 2}, "context": {"includeDeclaration": False}})

id_shut = req("shutdown", None)
notif("exit", None)

rc, msgs = run_session(reqs, save_paths=(in_log, out_log))
assert rc == 0, f"expected exit 0 after shutdown+exit, got {rc}"
M = by_id(msgs)

caps = M[id_init]["result"]["capabilities"]
assert caps["referencesProvider"] is True, caps
assert caps["completionProvider"]["triggerCharacters"] == ["(", '"', ":", "/"], caps

it_else = item_map(M[id_comp_else])
assert "only_else" in it_else, it_else
assert "only_then" not in it_else, it_else
assert "late_local" not in it_else, it_else
assert it_else["only_else"]["kind"] == 6, it_else["only_else"]

it_gen = item_map(M[id_comp_gen])
for sym, kind in [
    ("local_early", 6), ("v", 6), ("Vec2", 22), ("Rect", 22), ("Box", 22),
    ("Color", 13), ("Red", 20), ("Rgb", 20), ("ORIGIN_X", 21),
    ("vec_add", 3), ("sub_scale", 3), ("wrap_box", 3), ("add32", 3),
]:
    assert sym in it_gen, f"missing {sym} in general completion: {sorted(it_gen)[:40]}"
    assert it_gen[sym]["kind"] == kind, f"bad kind for {sym}: {it_gen[sym]}"
assert "only_then" not in it_gen and "late_local" not in it_gen
assert "geom.kn" in it_gen["vec_add"]["detail"], it_gen["vec_add"]
assert "helper.kn" in it_gen["sub_scale"]["detail"], it_gen["sub_scale"]

loop_items = M[id_comp_loop]["result"]["items"]
loop_labels = [it["label"] for it in loop_items]
assert len(loop_labels) == len(set(loop_labels)), f"duplicate labels: {loop_labels}"
assert "i" in loop_labels and "acc" in loop_labels and "limit" in loop_labels, loop_labels

assert set(item_map(M[id_cf_vec])) == {"vx", "vy"}, item_map(M[id_cf_vec])
assert item_map(M[id_cf_vec])["vx"]["kind"] == 5
assert set(item_map(M[id_cf_rect])) == {"vx", "vw"}, item_map(M[id_cf_rect])
assert set(item_map(M[id_cf_gen])) == {"vx", "vy"}, item_map(M[id_cf_gen])
assert set(item_map(M[id_cf_set])) == {"vx", "vy"}, item_map(M[id_cf_set])
assert set(item_map(M[id_cf_fld])) == {"inner"}, item_map(M[id_cf_fld])
assert set(item_map(M[id_cf_off])) == {"vx", "vy"}, item_map(M[id_cf_off])
it_ctor = item_map(M[id_cf_ctor])
assert set(it_ctor) == {":vx", ":vy"}, it_ctor
assert "textEdit" in it_ctor[":vx"] and it_ctor[":vx"]["textEdit"]["newText"] == ":vx", it_ctor[":vx"]
it_unp = item_map(M[id_cf_unp])
assert set(it_unp) == {":vx", ":vy"}, it_unp
assert "textEdit" in it_unp[":vx"], it_unp[":vx"]
assert set(item_map(M[id_cf_inc])) == {"vx", "vy"}, item_map(M[id_cf_inc])
assert "local_early" in item_map(M[id_cl_inc]), item_map(M[id_cl_inc])
assert M[id_c_cmt]["result"]["items"] == [], M[id_c_cmt]
assert M[id_c_str]["result"]["items"] == [], M[id_c_str]

it_ir = item_map(M[id_ci_root])
for want in ("geom.kn", "other.kn", "sub/", "std/str.kn", "example.com/lspproj"):
    assert want in it_ir, f"missing {want} in import completions: {sorted(it_ir)}"
assert "textEdit" in it_ir["geom.kn"], it_ir["geom.kn"]
assert it_ir["sub/"]["kind"] == 19, it_ir["sub/"]
it_isub = item_map(M[id_ci_sub])
assert "sub/helper.kn" in it_isub and "textEdit" in it_isub["sub/helper.kn"], it_isub
it_istd = item_map(M[id_ci_std])
assert "std/str.kn" in it_istd, it_istd

reqs_self = [
    {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"rootUri": proj_uri, "capabilities": {}}},
    {"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {"uri": app_uri, "languageId": "kernite", "version": 1, "text": '(import "")\n'}}},
    {"jsonrpc": "2.0", "id": 2, "method": "textDocument/completion", "params": {"textDocument": {"uri": app_uri}, "position": {"line": 0, "character": 9}}},
    {"jsonrpc": "2.0", "id": 3, "method": "shutdown"},
    {"jsonrpc": "2.0", "method": "exit"},
]
rc_s, msgs_s = run_session(reqs_self)
assert rc_s == 0
it_self = item_map(by_id(msgs_s)[2])
assert "app.kn" not in it_self and "geom.kn" in it_self, sorted(it_self)

va_inc = loc_set(M[id_ref_va_inc], texts)
va_exc = loc_set(M[id_ref_va_exc], texts)
assert sorted(t[0] for t in va_inc) == ["app.kn", "geom.kn", "other.kn"], va_inc
assert sorted(t[0] for t in va_exc) == ["app.kn", "other.kn"], va_exc
assert all(t[3] == "vec_add" for t in va_inc), va_inc

v2_inc = loc_set(M[id_ref_v2_inc], texts)
assert {t[0] for t in v2_inc} == {"geom.kn", "app.kn", "other.kn"}, v2_inc
assert len(v2_inc) >= 12, f"expected >=12 Vec2 refs, got {len(v2_inc)}: {sorted(v2_inc)}"

red_inc = loc_set(M[id_ref_red_inc], texts)
assert sorted(t[0] for t in red_inc) == ["app.kn", "geom.kn", "other.kn"], red_inc

ox_inc = loc_set(M[id_ref_ox_inc], texts)
assert sorted(t[0] for t in ox_inc) == ["app.kn", "geom.kn", "other.kn"], ox_inc

lim_inc = loc_set(M[id_ref_lim_inc], texts)
lim_exc = loc_set(M[id_ref_lim_exc], texts)
assert len(lim_inc) == 2 and {t[0] for t in lim_inc} == {"app.kn"} and all(t[3] == "limit" for t in lim_inc), lim_inc
assert len(lim_exc) == 1 and next(iter(lim_exc))[1] == 5, lim_exc

vx_inc = loc_set(M[id_ref_vx_inc], texts)
vx_exc = loc_set(M[id_ref_vx_exc], texts)
assert len(vx_inc) == len(vx_exc) + 1, f"include vs exclude mismatch:\ninc={sorted(vx_inc)}\nexc={sorted(vx_exc)}"
assert all(t[3] == "vx" for t in vx_inc), vx_inc
cnt_inc = Counter(t[0] for t in vx_inc)
assert cnt_inc == Counter({"geom.kn": 3, "other.kn": 1, "app.kn": 6}), f"unexpected Vec2.vx counts: {cnt_inc}, locs={sorted(vx_inc)}"
cnt_exc = Counter(t[0] for t in vx_exc)
assert cnt_exc == Counter({"geom.kn": 2, "other.kn": 1, "app.kn": 6}), f"unexpected Vec2.vx (no decl) counts: {cnt_exc}, locs={sorted(vx_exc)}"

assert loc_set(M[id_ref_utf16], texts) == vx_exc, loc_set(M[id_ref_utf16], texts)

assert "fresh_fn" in item_map(M[id_comp_live]), item_map(M[id_comp_live])
texts_live = dict(texts)
texts_live[app_uri] = live_app_ref
va_live = loc_set(M[id_ref_va_live], texts_live)
assert Counter(t[0] for t in va_live) == Counter({"app.kn": 2, "other.kn": 1}), va_live

utf_c8 = len(app_src[utf_ls:utf_vx_idx].encode('utf-8'))
reqs_u8 = [
    {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"rootUri": proj_uri, "capabilities": {"general": {"positionEncodings": ["utf-8", "utf-16"]}}}},
    {"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {"uri": app_uri, "languageId": "kernite", "version": 1, "text": app_src}}},
    {"jsonrpc": "2.0", "id": 2, "method": "textDocument/references", "params": {"textDocument": {"uri": app_uri}, "position": {"line": utf_l, "character": utf_c8 + 1}, "context": {"includeDeclaration": False}}},
    {"jsonrpc": "2.0", "id": 3, "method": "shutdown"},
    {"jsonrpc": "2.0", "method": "exit"},
]
rc8, msgs8 = run_session(reqs_u8)
assert rc8 == 0
M8 = by_id(msgs8)
assert M8[1]["result"]["capabilities"]["positionEncoding"] == "utf-8"
vx_u8 = loc_set(M8[2], texts, utf8=True)
assert Counter(t[0] for t in vx_u8) == Counter({"geom.kn": 2, "other.kn": 1, "app.kn": 6}), vx_u8
PY
fi
echo "  [105/$TOTAL] ok: lsp_completion_references (completion: locals/scoping/decls/variants/fields/generics/imports/incomplete/unsaved; references: local/for-range/field/global/includeDeclaration/unsaved; UTF-16/UTF-8)"

# 106. float_eisel_lemire: exact Eisel-Lemire + stack decimal fallback F64 parser, zero-stdio/math/POSIX/strtod, differential check vs Python float().
unit_suite 106 float_eisel_lemire_test "7 passed, 0 failed" "float_eisel_lemire (mul128/clz64, powers of 10, subnormals, ties-to-even, overflow/underflow, NaN/Inf/errors, std/json integration)"

cat << 'EOF' > "$OUT_DIR/float_hygiene.kn"
(import "std/float.kn")
(fn main (params) (ret U32)
  (body
    (match (str_parse_f64 "-65.613616999999977")
      ((Ok v) (if (eq64 (f64_to_bits v) 0xC0506745803CD140) (then (return 0))))
      ((Err _)))
    (return 1)))
EOF
"$KERNC" build "$OUT_DIR/float_hygiene.kn" -o "$OUT_DIR/float_hygiene.c"
for bad in "#include <stdio.h>" "#include <math.h>" "_POSIX_C_SOURCE" "strtod"; do
    if grep -Fq -- "$bad" "$OUT_DIR/float_hygiene.c"; then
        echo "FAIL: float_hygiene.c unexpectedly mentions '$bad'" >&2
        exit 1
    fi
done
compile_c "$OUT_DIR/float_hygiene.c" "$OUT_DIR/float_hygiene" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"
run_bin "$OUT_DIR/float_hygiene"

cat << 'EOF' > "$OUT_DIR/float_diff.kn"
(import "std/io.kn")
(import "std/float.kn")
(fn main (params) (ret U32)
  (body
    (let (1 tbl) (f64_table_new))
    (defer (f64_table_free tbl))
    (let (1 line) (dbuf_new U8 1024))
    (defer (dbuf_free line))
    (let (1 out) (dbuf_new U8 64))
    (defer (dbuf_free out))
    (while true
      (dbuf_clear line)
      (var eof Bool false)
      (while true
        (let (w b) (io_read_stdin_byte))
        (if (gt32 b 255) (then (assign eof true) (break)))
        (if (eq8 (cast U8 b) '\n') (then (break)))
        (dbuf_push line (cast U8 b)))
      (if (andb eof (eq32 (dbuf_len line) 0)) (then (break)))
      (var b1 U64 0xDEAD_BEEF_DEAD_BEEF)
      (var b2 U64 0xBEEF_DEAD_BEEF_DEAD)
      (match (buf_parse_f64 (read line))
        ((Ok v) (assign b1 (f64_to_bits v)))
        ((Err _)))
      (match (buf_parse_f64_table (read tbl) (read line))
        ((Ok v) (assign b2 (f64_to_bits v)))
        ((Err _)))
      (dbuf_clear out)
      (buf_push_hex_u32_pad8 (inout out) (cast U32 (shr64 b1 32)))
      (buf_push_hex_u32_pad8 (inout out) (cast U32 b1))
      (dbuf_push out ' ')
      (buf_push_hex_u32_pad8 (inout out) (cast U32 (shr64 b2 32)))
      (buf_push_hex_u32_pad8 (inout out) (cast U32 b2))
      (dbuf_push out '\n')
      (stdout_write_buf (read out)))
    (return 0)))
EOF
"$KERNC" build "$OUT_DIR/float_diff.kn" -o "$OUT_DIR/float_diff.c"
compile_c "$OUT_DIR/float_diff.c" "$OUT_DIR/float_diff" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"
python3 - "$OUT_DIR/float_diff" "$RUN_PREFIX" << 'PYDIFF'
import random, struct, subprocess, sys

bin_path = sys.argv[1]
prefix = sys.argv[2].split() if len(sys.argv) > 2 and sys.argv[2] else []
cases = []
for e in range(-350, 351):
    cases.append(f"1e{e}")
    cases.append(f"-1e{e}")
    cases.append(f"5e{e}")
rng = random.Random(20261226)
for _ in range(800):
    nd = rng.choice([1, 2, 4, 8, 15, 16, 17, 18, 19, 20, 25])
    mant = "".join(str(rng.randint(0, 9)) for _ in range(nd))
    if mant[0] == "0":
        mant = str(rng.randint(1, 9)) + mant[1:]
    e = rng.choice([rng.randint(-335, -300), rng.randint(-25, 25), rng.randint(295, 315), rng.randint(-345, 315)])
    sign = "-" if rng.random() < 0.5 else ""
    cases.append(f"{sign}{mant[0]}.{mant[1:]}e{e}" if len(mant) > 1 else f"{sign}{mant}e{e}")
for _ in range(200):
    v = rng.uniform(-180.0, 180.0)
    cases.append(f"{v:.15f}")
cases.extend([
    f"{5**1075}e-1075",
    f"{5**1075}00000000000000000001e-1095",
    f"{3*(5**1075)}e-1075",
    f"{((1<<53)-1)*(5**1075)}e-1075",
    str(((1 << 54) - 1) * (1 << 970)),
    "1.7976931348623157e308",
    "1.797693134862315807937289714053e308",
    "1.7976931348623158079372897140531e308",
    "2.2250738585072009e-308",
    "2.2250738585072011e-308",
    "2.2250738585072014e-308",
    "72057594037927928e-16",
    "144115188075855856e-16",
    "288230376151711744e-16",
    "0." + "0" * 500 + "1e500",
    "0." + "0" * 320 + "5",
    "-0.0",
])
inp = ("\n".join(cases) + "\n").encode("ascii")
out = subprocess.check_output(prefix + [bin_path], input=inp).decode("ascii").splitlines()
assert len(out) == len(cases), f"line count mismatch: {len(out)} vs {len(cases)}"
for s, line in zip(cases, out):
    h1, h2 = line.split()
    got1 = int(h1, 16)
    got2 = int(h2, 16)
    exp = struct.unpack("<Q", struct.pack("<d", float(s)))[0]
    if got1 != exp or got2 != exp:
        raise AssertionError(f"bit mismatch for {s[:60]}: stateless={got1:#018x} table={got2:#018x} py={exp:#018x}")
print(f"      differential bit-exact check: {len(cases)}/{len(cases)} ok (stateless + F64Table)")
PYDIFF
echo "  [106/$TOTAL] ok: float_eisel_lemire (7/7 unit + zero-stdio/math/POSIX/strtod + differential bit-exactness vs Python)"


# 107. net_mux_ipv6_keepalive (kqueue/epoll EventMux, IPv6/dual-stack, HTTP/1.1 keep-alive)
"$KERNC" test "$ROOT/tests/unit/net_mux_ipv6_keepalive_test.kn" -o "$OUT_DIR/ut_net_mux_ipv6_keepalive_test.c"
compile_c "$OUT_DIR/ut_net_mux_ipv6_keepalive_test.c" "$OUT_DIR/ut_net_mux_ipv6_keepalive_test" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"
mux_out="$(run_bin "$OUT_DIR/ut_net_mux_ipv6_keepalive_test")"
echo "$mux_out" | grep -q "10 passed, 0 failed" || { echo "FAIL: group 107 expected 10 passed, 0 failed, got:" >&2; echo "$mux_out" >&2; exit 1; }
grep -q "sys/event.h" "$OUT_DIR/ut_net_mux_ipv6_keepalive_test.c" || { echo "FAIL: group 107 missing kqueue guard" >&2; exit 1; }
grep -q "kqueue" "$OUT_DIR/ut_net_mux_ipv6_keepalive_test.c" || { echo "FAIL: group 107 missing kqueue impl" >&2; exit 1; }
grep -q "sys/epoll.h" "$OUT_DIR/ut_net_mux_ipv6_keepalive_test.c" || { echo "FAIL: group 107 missing epoll guard" >&2; exit 1; }
grep -q "epoll_create1" "$OUT_DIR/ut_net_mux_ipv6_keepalive_test.c" || { echo "FAIL: group 107 missing epoll impl" >&2; exit 1; }
"$KERNC" build "$ROOT/examples/set_pixel.kn" -o "$OUT_DIR/net_hygiene_set_pixel.c"
for hdr in "sys/event.h" "sys/epoll.h" "sys/socket.h" "_POSIX_C_SOURCE"; do
    if grep -q "$hdr" "$OUT_DIR/net_hygiene_set_pixel.c"; then
        echo "FAIL: group 107 non-net set_pixel.c leaked $hdr" >&2
        exit 1
    fi
done
echo "  [107/$TOTAL] ok: net_mux_ipv6_keepalive (10/10 unit + kqueue/epoll guards + zero non-net header leakage)"

# 108. qtt_mvs_fuzzer (deterministic QTT/MVS/defer/generic/kernel/BCE fuzzer + regression tests)
"$KERNC" test "$ROOT/tests/unit/fuzz_regression_test.kn" -o "$OUT_DIR/ut_fuzz_regression_test.c"
compile_c "$OUT_DIR/ut_fuzz_regression_test.c" "$OUT_DIR/ut_fuzz_regression_test" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"
fuzz_reg_out="$(run_bin "$OUT_DIR/ut_fuzz_regression_test")"
echo "$fuzz_reg_out" | grep -q "4 passed, 0 failed" || { echo "FAIL: group 108 fuzz_regression_test expected 4 passed, 0 failed, got:" >&2; echo "$fuzz_reg_out" >&2; exit 1; }
python3 "$ROOT/tools/fuzz_qtt_mvs.py" --repro valid 20261226 3 --dump "$OUT_DIR/fuzz_repro_a.kn" >/dev/null
python3 "$ROOT/tools/fuzz_qtt_mvs.py" --repro valid 20261226 3 --dump "$OUT_DIR/fuzz_repro_b.kn" >/dev/null
cmp -s "$OUT_DIR/fuzz_repro_a.kn" "$OUT_DIR/fuzz_repro_b.kn" || { echo "FAIL: group 108 fuzz_qtt_mvs --repro is not deterministic" >&2; exit 1; }
fuzz_out="$(CC="$CC" CC_ARCH_FLAGS="$CC_ARCH_FLAGS" CC_OPT_FLAGS="$CC_OPT_FLAGS" RUN_PREFIX="$RUN_PREFIX" python3 "$ROOT/tools/fuzz_qtt_mvs.py" --kernc "$KERNC" --seed 20261226 --valid 20 --invalid 80 --mutate 80 --kernel 25 --bce 25 --strict-c99 --check-json)"
echo "$fuzz_out" | sed 's/^/      /'
echo "  [108/$TOTAL] ok: qtt_mvs_fuzzer (4/4 regressions + deterministic repro + 230 fuzz cases across valid/invalid/mutate/kernel/bce)"

# 109. microkernel_isolation (zero-runtime cooperative micro-kernel, QTT/MVS capability & ring isolation, defer/try teardown)
"$KERNC" check -Werror "$ROOT/examples/microkernel_core.kn" >/dev/null
"$KERNC" check -Werror "$ROOT/examples/microkernel.kn" >/dev/null
"$KERNC" check -Werror "$ROOT/tests/unit/microkernel_test.kn" >/dev/null
"$KERNC" fmt --check "$ROOT/examples/microkernel_core.kn" "$ROOT/examples/microkernel.kn" "$ROOT/tests/unit/microkernel_test.kn" >/dev/null

"$KERNC" test "$ROOT/tests/unit/microkernel_test.kn" -o "$OUT_DIR/ut_microkernel_test.c"
compile_c "$OUT_DIR/ut_microkernel_test.c" "$OUT_DIR/ut_microkernel_test" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"
mk_ut_out="$(run_bin "$OUT_DIR/ut_microkernel_test")"
echo "$mk_ut_out" | grep -q "8 passed, 0 failed" || { echo "FAIL: group 109 microkernel_test expected 8 passed, 0 failed, got:" >&2; echo "$mk_ut_out" >&2; exit 1; }

"$KERNC" build "$ROOT/examples/microkernel_core.kn" -o "$OUT_DIR/microkernel_core_only.c"
check_no_runtime "$OUT_DIR/microkernel_core_only.c"
grep -Fq "No heap, no GC, no reference counting, no external runtime library." "$OUT_DIR/microkernel_core_only.c" || { echo "FAIL: group 109 missing zero-heap banner" >&2; exit 1; }
for bad in "_POSIX_C_SOURCE" "#include <stdlib.h>" "#include <stdio.h>" "#include <pthread.h>" "#include <math.h>" "KN_TRAP" "uk_ring_cap_split" "uk_ring_max_idx_ok" "uk_scratch_max_idx_ok" "refl"; do
    if grep -Fq -- "$bad" "$OUT_DIR/microkernel_core_only.c"; then
        echo "FAIL: group 109 microkernel_core_only.c leaked '$bad'" >&2
        exit 1
    fi
done
grep -Fq "UkMsg* restrict slots" "$OUT_DIR/microkernel_core_only.c" || { echo "FAIL: group 109 missing restrict slots" >&2; exit 1; }
grep -Fq "uint32_t* restrict scratch" "$OUT_DIR/microkernel_core_only.c" || { echo "FAIL: group 109 missing restrict scratch" >&2; exit 1; }
grep -Fq "/* in-place update of linear 'cap' */" "$OUT_DIR/microkernel_core_only.c" || { echo "FAIL: group 109 missing in-place linear cap update" >&2; exit 1; }
compile_c "$OUT_DIR/microkernel_core_only.c" "$OUT_DIR/microkernel_core_only.o" "-c -ffreestanding -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"

build_and_run microkernel "$ROOT/examples/microkernel.kn" 0 1
compile_c "$OUT_DIR/microkernel.c" "$OUT_DIR/microkernel_strict" "-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition"

python3 - "$KERNC" "$ROOT" << 'PYMKNEG'
import json, subprocess, sys

kernc, root = sys.argv[1], sys.argv[2]
expected = [
    ("tests/fail/microkernel_use_after_cap_transfer.kn", "E0601"),
    ("tests/fail/microkernel_double_grant_redeem.kn", "E0601"),
    ("tests/fail/microkernel_cap_leak_no_revoke.kn", "E0601"),
    ("tests/fail/microkernel_ring_aliasing_tasks.kn", "E0602"),
    ("tests/fail/microkernel_scratch_aliasing_read_inout.kn", "E0602"),
    ("tests/fail/microkernel_domain_field_aliasing.kn", "E0602"),
    ("tests/fail/microkernel_defer_double_revoke.kn", "E0601"),
    ("tests/fail/microkernel_move_cap_from_borrow.kn", "E0601"),
    ("tests/fail/microkernel_unproven_ring_index.kn", "E0501"),
]
for rel, want_code in expected:
    p = subprocess.run([kernc, "check", "--json", f"{root}/{rel}"], capture_output=True, text=True)
    if p.returncode == 0:
        raise AssertionError(f"{rel} unexpectedly passed check")
    data = json.loads(p.stderr)
    codes = [d["code"] for d in data.get("diagnostics", [])]
    if want_code not in codes:
        raise AssertionError(f"{rel}: expected diagnostic {want_code}, got {codes}: {p.stderr}")
PYMKNEG
echo "  [109/$TOTAL] ok: microkernel_isolation (8/8 unit + runnable zero-heap example + freestanding C99 + 9 QTT/MVS compile-time negatives)"

# Live (opt-in, needs network): real TLS 1.3 + system roots against
# api.steampowered.com, www.google.com and www.cloudflare.com.
if [ "${KERNITE_LIVE:-}" = "1" ]; then
    "$KERNC" build "$ROOT/tests/live/https_live.kn" -o "$OUT_DIR/https_live.c"
    compile_c "$OUT_DIR/https_live.c" "$OUT_DIR/https_live" "-Wextra -Wconversion -Wsign-conversion"
    set +e
    live_out="$(run_bin "$OUT_DIR/https_live")"
    live_rc=$?
    set -e
    if [ "$live_rc" -ne 0 ]; then
        echo "FAIL: https_live (rc=$live_rc):" >&2
        echo "$live_out" >&2
        exit 1
    fi
    echo "$live_out" | sed 's/^/      /'
    echo "  [live] ok: https_live (Steam Web API JSON + two reference TLS 1.3 hosts, chains validated against the system roots)"
fi


# 110. mail_dns (EDNS0, TC=1 TCP fallback, TXID check, NXDOMAIN/NoData/SERVFAIL, MX sort/Null MX, IPv4/IPv6 PTR)
"$KERNC" build -Werror "$ROOT/tests/unit/mail_dns_test.kn" -o "$OUT_DIR/mail_dns_test.c"
compile_c "$OUT_DIR/mail_dns_test.c" "$OUT_DIR/mail_dns_test" "-Wextra -Wconversion -Wsign-conversion"
mail_dns_out="$(run_bin "$OUT_DIR/mail_dns_test")"
if [ "$mail_dns_out" != "mail_dns_test_ok" ]; then
    echo "FAIL: mail_dns_test ($mail_dns_out)" >&2
    exit 1
fi
echo "  [110/$TOTAL] ok: mail_dns (EDNS0, TCP fallback, TXID validation, MX/Null MX, PTR)"

# 111. mail_crypto_tls (RSA-2048 & ECDSA P-256 keygen/PEM/sign, 2-cert chains, IPv6 SAN, TLS 1.2/1.3, EMS, downgrade)
"$KERNC" build -Werror "$ROOT/tests/unit/mail_crypto_tls_test.kn" -o "$OUT_DIR/mail_crypto_tls_test.c"
compile_c "$OUT_DIR/mail_crypto_tls_test.c" "$OUT_DIR/mail_crypto_tls_test" "-Wextra -Wconversion -Wsign-conversion"
mail_tls_out="$(run_bin "$OUT_DIR/mail_crypto_tls_test")"
if [ "$mail_tls_out" != "mail_crypto_tls_test_ok" ]; then
    echo "FAIL: mail_crypto_tls_test ($mail_tls_out)" >&2
    exit 1
fi
echo "  [111/$TOTAL] ok: mail_crypto_tls (RSA/ECDSA keygen+PEM+chains, IPv6 SAN, TLS 1.2/1.3)"

# 112. mail_proto (MIME/RFC2047/DSN, DKIM RFC8463+RSA-1024/2048, SPF IPv4/IPv6, DMARC+PSL, SMTP STARTTLS+anti-smuggling)
"$KERNC" build -Werror "$ROOT/tests/unit/mail_proto_test.kn" -o "$OUT_DIR/mail_proto_test.c"
compile_c "$OUT_DIR/mail_proto_test.c" "$OUT_DIR/mail_proto_test" "-Wextra -Wconversion -Wsign-conversion"
mail_proto_out="$(run_bin "$OUT_DIR/mail_proto_test")"
if [ "$mail_proto_out" != "mail_proto_test_ok" ]; then
    echo "FAIL: mail_proto_test ($mail_proto_out)" >&2
    exit 1
fi
echo "  [112/$TOTAL] ok: mail_proto (MIME, DKIM RFC8463, SPF, DMARC+PSL, SMTP STARTTLS)"

# 113. mail_fuzz (2,000 mutations x 7 parsers = 14,000 hostile inputs)
"$KERNC" build -Werror "$ROOT/tests/unit/mail_fuzz_test.kn" -o "$OUT_DIR/mail_fuzz_test.c"
compile_c "$OUT_DIR/mail_fuzz_test.c" "$OUT_DIR/mail_fuzz_test" "-Wextra -Wconversion -Wsign-conversion"
mail_fuzz_out="$(run_bin "$OUT_DIR/mail_fuzz_test")"
if [ "$mail_fuzz_out" != "mail_fuzz_test_ok" ]; then
    echo "FAIL: mail_fuzz_test ($mail_fuzz_out)" >&2
    exit 1
fi
echo "  [113/$TOTAL] ok: mail_fuzz (14,000 deterministic mutations across 7 parsers)"

# 114. u32_u64_proofs (U32/U64 compile-time theorems, if_lt/if_ne, proved div/mod zero-trap C99, negative JSON codes)
"$KERNC" test "$ROOT/tests/unit/u32_u64_proofs_test.kn" -o "$OUT_DIR/ut_u32_u64_proofs.c"
if grep -Eq "kn_div_|kn_mod_" "$OUT_DIR/ut_u32_u64_proofs.c"; then
    echo "FAIL: group 114 ut_u32_u64_proofs.c emitted unproved kn_div_/kn_mod_ helper" >&2
    exit 1
fi
cat > "$OUT_DIR/u32_u64_freestanding.kn" <<'KNFS'
(const MASK U32 15)
(fn fs_ring_get (params (read arr (Array 16 U32)) (w idx U32)) (ret U32)
  (body (return (arr_get arr (and32 idx MASK) (le32_lt_trans (and32_le_right idx MASK) refl)))))
(fn fs_div32_ok (params (w x U32) (w d U32) (0 h (NonZero32 d))) (ret U32)
  (body (return (div32_proved x d h))))
(fn fs_mod64_ok (params (w x U64) (w d U64) (0 h (NonZero64 d))) (ret U64)
  (body (return (mod64_proved x d h))))
KNFS
"$KERNC" build -Werror "$OUT_DIR/u32_u64_freestanding.kn" -o "$OUT_DIR/u32_u64_freestanding.c"
if grep -Fq "KN_TRAP" "$OUT_DIR/u32_u64_freestanding.c"; then
    echo "FAIL: group 114 u32_u64_freestanding.c unexpectedly emitted KN_TRAP" >&2
    exit 1
fi
compile_c "$OUT_DIR/u32_u64_freestanding.c" "$OUT_DIR/u32_u64_freestanding.o" "-c -Wextra -Wconversion -Wsign-conversion"
for leaked in th_u32_arith th_u64_arith th_sym_mod32_lt mod32_lt and32_le_right Lt32 NonZero32; do
    if grep -Fq -- "$leaked" "$OUT_DIR/ut_u32_u64_proofs.c"; then
        echo "FAIL: group 114 erased proof symbol '$leaked' leaked into C output" >&2
        exit 1
    fi
done
compile_c "$OUT_DIR/ut_u32_u64_proofs.c" "$OUT_DIR/ut_u32_u64_proofs" "-Wextra -Wconversion -Wsign-conversion"
set +e
u32p_out="$(run_bin "$OUT_DIR/ut_u32_u64_proofs")"
u32p_rc=$?
set -e
if [ "$u32p_rc" -ne 0 ] || ! echo "$u32p_out" | grep -Fxq "3 passed, 0 failed"; then
    echo "FAIL: tests/unit/u32_u64_proofs_test.kn (rc=$u32p_rc):" >&2
    echo "$u32p_out" >&2
    exit 1
fi
python3 - "$KERNC" "$ROOT" <<'PYU32NEG'
import json, subprocess, sys
kernc, root = sys.argv[1], sys.argv[2]
expected = [
    ("tests/fail/u32_proof_bad_eq.kn", "E0501"),
    ("tests/fail/u32_proof_wrap_ovf.kn", "E0501"),
    ("tests/fail/u64_proof_bad_lt.kn", "E0501"),
    ("tests/fail/u32_proof_div_zero_eq.kn", "E0501"),
    ("tests/fail/u32_div_proved_unproven.kn", "E0501"),
    ("tests/fail/u32_arr_index_no_proof.kn", "E0501"),
    ("tests/fail/u32_arr_index_wrong_bound.kn", "E0401"),
    ("tests/fail/u32_mut_stale_proof.kn", "E0401"),
    ("tests/fail/user_prim_def_rejected.kn", "E0002"),
]
for rel, want_code in expected:
    p = subprocess.run([kernc, "check", "--json", f"{root}/{rel}"], capture_output=True, text=True)
    if p.returncode == 0:
        raise AssertionError(f"{rel} unexpectedly passed check")
    data = json.loads(p.stderr)
    codes = [d["code"] for d in data.get("diagnostics", [])]
    if want_code not in codes:
        raise AssertionError(f"{rel}: expected {want_code}, got {codes}: {p.stderr}")
PYU32NEG
echo "  [114/$TOTAL] ok: u32_u64_proofs (3/3 unit + zero-KN_TRAP erased C99 + 9 negative proof tests)"

# 115. bce_contracts (Bloque 2: --bce-report text/JSON 5 statuses + 10 reasons, (no_trap) / allow_alloc, (requires C...) v1, E0505-E0507, U64 nonzero soundness, --emit-lib)
"$KERNC" test "$ROOT/tests/unit/bce_contracts_test.kn" -o "$OUT_DIR/ut_bce_contracts.c"
if grep -Eq "kn_div_|kn_mod_" "$OUT_DIR/ut_bce_contracts.c"; then
    echo "FAIL: group 115 ut_bce_contracts.c unexpectedly emitted kn_div_/kn_mod_" >&2
    exit 1
fi
python3 - "$OUT_DIR/ut_bce_contracts.c" <<'PYG115C'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
strict_fns = [
    "bc_req_get", "bc_req_slice_sum", "bc_req_str_byte", "bc_req_eq_pair",
    "bc_req_div", "bc_req_field", "bc_req_const", "bc_mod_var_get",
    "bc_min3_sum", "bc_div_guards",
]
for fn in strict_fns:
    m = re.search(rf"^[A-Za-z0-9_ *]+\b{fn}\s*\([^;]*?\)\s*\{{(.*?)^\}}", src, re.S | re.M)
    if not m:
        raise AssertionError(f"could not locate C body of {fn}")
    body = m.group(1)
    for bad in ("_get(", "_set(", "KN_TRAP", "kn_div_", "kn_mod_"):
        if bad in body:
            raise AssertionError(f"strict no_trap fn {fn} emitted {bad!r}:\n{body}")
m_rm = re.search(r"^[A-Za-z0-9_ *]+\bbc_resize_merge_sum\s*\([^;]*?\)\s*\{(.*?)^\}", src, re.S | re.M)
if not m_rm:
    raise AssertionError("could not locate C body of bc_resize_merge_sum")
for bad in ("_get(", "_set(", "KN_TRAP"):
    if bad in m_rm.group(1):
        raise AssertionError(f"bc_resize_merge_sum unexpectedly emitted {bad!r}:\n{m_rm.group(1)}")
PYG115C
compile_c "$OUT_DIR/ut_bce_contracts.c" "$OUT_DIR/ut_bce_contracts" "-Wextra -Wconversion -Wsign-conversion"
set +e
bc_out="$(run_bin "$OUT_DIR/ut_bce_contracts")"
bc_rc=$?
set -e
if [ "$bc_rc" -ne 0 ] || ! echo "$bc_out" | grep -Fxq "5 passed, 0 failed"; then
    echo "FAIL: tests/unit/bce_contracts_test.kn (rc=$bc_rc):" >&2
    echo "$bc_out" >&2
    exit 1
fi
python3 - "$KERNC" "$OUT_DIR" <<'PYG115'
import json, subprocess, sys
from pathlib import Path

kernc = sys.argv[1]
out_dir = Path(sys.argv[2]) / "g115"
out_dir.mkdir(parents=True, exist_ok=True)

def write(name, src):
    p = out_dir / name
    p.write_text(src, encoding="utf-8")
    return p

# A. --bce-report: all 5 statuses, all 10 reasons, mutated_at_line, dedup, sort, emitted C invariance
rep_src = """
(fn mut_b (params (inout b (DynBuf U32))) (ret Unit) (body (dbuf_push b 1)))
(fn (gen_dup T) (params (read b (DynBuf T)) (w i U32)) (ret T)
  (body (return (dbuf_get b i))))
(fn cover_all (params (read b (DynBuf U32)) (inout m (DynBuf U32)) (read rows (DynBuf (DynBuf U32))) (w s Str) (read a (Array (S (S (S (S Z)))) U32)) (w i U32) (w j U32) (w d U32) (w si I32) (w fidx (Fin (S (S (S (S Z)))))) (w cb (Fn (U32) U32))) (ret U32)
  (body
    (var acc U32 0)
    (if (lt32 i (dbuf_len b)) (then (assign acc (add32 acc (dbuf_get b i)))))
    (assign acc (add32 acc (arr_get a fidx)))
    (assign acc (add32 acc (div32 i 4)))
    (assign acc (add32 acc (div32 i d)))
    (assign acc (add32 acc (dbuf_get b j)))
    (assign acc (add32 acc (dbuf_get b (add32 i 1))))
    (assign acc (add32 acc (cast U32 (str_get s j))))
    (assign acc (add32 acc (dbuf_get (at rows 0) i)))
    (let (w ui) (cast U32 si))
    (assign acc (add32 acc (dbuf_get b ui)))
    (let (w nm) (dbuf_len m))
    (if (lt32 i nm)
      (then
        (mut_b (inout m))
        (assign acc (add32 acc (dbuf_get m i)))))
    (assign acc (add32 acc (ext_g115 i)))
    (assign acc (add32 acc (cb i)))
    (assign acc (add32 acc (gen_dup (read b) j)))
    (assign acc (add32 acc (gen_dup (read m) i)))
    (return acc)))
(extern ext_g115 (params (w x U32)) (ret U32))
(fn fact_lim (params (read b (DynBuf U32)) (w a0 U32) (w a1 U32) (w a2 U32) (w a3 U32) (w a4 U32) (w a5 U32) (w a6 U32)) (ret U32)
  (body
    (if (lt32 a0 a1)
      (then (if (lt32 a1 a2)
        (then (if (lt32 a2 a3)
          (then (if (lt32 a3 a4)
            (then (if (lt32 a4 a5)
              (then (if (lt32 a5 a6)
                (then (if (lt32 a6 (dbuf_len b))
                  (then (return (dbuf_get b a0))))))))))))))))
    (return 0)))
(fn main (params) (ret U32) (body (return 0)))
"""
rep_kn = write("rep.kn", rep_src)
rt = subprocess.run([kernc, "check", "--bce-report", str(rep_kn)], capture_output=True, text=True)
assert rt.returncode == 0, rt.stdout + rt.stderr
rj = subprocess.run([kernc, "check", "--bce-report", "--json", str(rep_kn)], capture_output=True, text=True)
assert rj.returncode == 0, rj.stdout + rj.stderr
data = json.loads(rj.stderr.strip() or rj.stdout.strip())
assert data["ok"] is True
rep = data["bce_report"]
assert rep["version"] == 1
assert "elided" in rep["summary"] and "kept" in rep["summary"]
sites = rep["sites"]
statuses = {s["status"] for s in sites}
reasons = {s["reason"] for s in sites if s.get("reason")}
want_statuses = {"elided", "proved", "const", "kept", "total"}
want_reasons = {
    "no_upper_bound", "maybe_wraps", "len_invalidated", "untracked_place",
    "untracked_type", "divisor_maybe_zero", "fact_limit", "alloc",
    "callee_may_trap", "extern",
}
assert want_statuses.issubset(statuses), f"missing statuses: {want_statuses - statuses} (got {statuses})"
assert want_reasons.issubset(reasons), f"missing reasons: {want_reasons - reasons} (got {reasons})"
str_sites = [s for s in sites if s["op"] == "str_get"]
assert str_sites and all(s["status"] == "total" for s in str_sites), f"str_get should be total: {str_sites}"
inv_sites = [s for s in sites if s.get("reason") == "len_invalidated"]
assert inv_sites and inv_sites[0].get("mutated_at_line", 0) > 0, f"missing mutated_at_line: {inv_sites}"
# Check deterministic sort and dedup across (gen_dup U32) / multiple calls
keys = [(s["file"], s["line"], s["col"], s["op"]) for s in sites]
assert keys == sorted(keys), "bce_report sites not sorted"
gen_lines = [s for s in sites if s["fn"] == "(gen_dup U32)" or s["line"] == 4]
assert len(gen_lines) == 1, f"expected deduped generic site, got: {gen_lines}"
# Check text output lines sorted and contain summary
text_lines = [l for l in rt.stdout.splitlines() if l.startswith(str(rep_kn) + ":")]
assert len(text_lines) == len(sites), f"text ({len(text_lines)}) != json ({len(sites)})"
# Emitted C invariance with/without --bce-report
c1 = out_dir / "rep1.c"
c2 = out_dir / "rep2.c"
assert subprocess.run([kernc, "build", str(rep_kn), "-o", str(c1)], capture_output=True).returncode == 0
assert subprocess.run([kernc, "check", "--bce-report", str(rep_kn)], capture_output=True).returncode == 0
assert subprocess.run([kernc, "build", str(rep_kn), "-o", str(c2)], capture_output=True).returncode == 0
assert c1.read_bytes() == c2.read_bytes(), "emitted C differed"

# B. --emit-lib emits /* requires: ... */ comments
lib_kn = write("lib.kn", """
(fn lib_pick (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (requires (lt32 i (dbuf_len b)))
  (no_trap)
  (body (return (dbuf_get b i))))
""")
lib_c = out_dir / "lib.c"
rl = subprocess.run([kernc, "emit-c", "--emit-lib", str(lib_kn), "-o", str(lib_c)], capture_output=True, text=True)
assert rl.returncode == 0, rl.stdout + rl.stderr
lib_txt = lib_c.read_text(encoding="utf-8")
assert lib_txt.count("/* requires: (lt32 i (dbuf_len b)) */") >= 2, lib_txt

# C. Negative diagnostic code checks: E0507, E0505, E0506, E0002, E0801
def expect_err(name, src, want_code, want_sub, cmd_prefix=None):
    p = write(f"{name}.kn", src)
    cmd = list(cmd_prefix) if cmd_prefix else [kernc, "check", "--json"]
    cmd.append(str(p))
    r = subprocess.run(cmd, capture_output=True, text=True)
    assert r.returncode != 0, f"{name}: unexpectedly passed"
    if "--json" in cmd:
        d = json.loads((r.stderr.strip() or r.stdout.strip()))
        codes = [x["code"] for x in d["diagnostics"]]
        msgs = " | ".join(x["message"] for x in d["diagnostics"])
        assert want_code in codes, f"{name}: want {want_code}, got {codes}: {msgs}"
        if want_sub:
            assert want_sub in msgs, f"{name}: want {want_sub!r} in {msgs!r}"
        return d
    else:
        comb = r.stderr + r.stdout
        assert want_code in comb and want_sub in comb, f"{name}: got {comb}"
        return None

# E0507 literal zero divisors
for op, ty in [("div32", "U32"), ("mod32", "U32"), ("div64", "U64"), ("mod64", "U64")]:
    expect_err(f"z_{op}", f"(fn f (params (w a {ty})) (ret {ty}) (body (return ({op} a 0))))", "E0507", "0")

# E0505 no_trap & allow_alloc & extern & Fn & block & 3-hop chain
expect_err("nt_direct", "(fn f (params (read b (DynBuf U32)) (w i U32)) (ret U32) (no_trap) (body (return (dbuf_get b i))))", "E0505", "dbuf_get")
expect_err("nt_aa_oob", "(fn f (params (read b (DynBuf U32)) (w i U32)) (ret U32) (no_trap allow_alloc) (body (return (dbuf_get b i))))", "E0505", "dbuf_get")
expect_err("nt_strict_alloc", "(fn f (params (inout b (DynBuf U32))) (ret Unit) (no_trap) (body (dbuf_push b 1)))", "E0505", "alloc")
expect_err("nt_extern", "(extern ce (params (w x U32)) (ret U32))\n(fn f (params (w x U32)) (ret U32) (no_trap) (body (return (ce x))))", "E0505", "extern")
expect_err("nt_fn_ptr", "(fn f (params (w cb (Fn (U32) U32)) (w x U32)) (ret U32) (no_trap) (body (return (cb x))))", "E0505", "callee_may_trap")
expect_err("nt_block", "(fn f (params (read b (DynBuf U32)) (w i U32)) (ret U32) (body (var r U32 0) (no_trap (assign r (dbuf_get b i))) (return r)))", "E0505", "dbuf_get")
expect_err("nt_chain3", """
(fn leaf (params (read b (DynBuf U32)) (w i U32)) (ret U32) (body (return (dbuf_get b i))))
(fn mid (params (read b (DynBuf U32)) (w i U32)) (ret U32) (body (return (leaf (read b) i))))
(fn top (params (read b (DynBuf U32)) (w i U32)) (ret U32) (no_trap) (body (return (mid (read b) i))))
""", "E0505", "mid -> leaf -> dbuf_get")

# E0506 unproven requires with caller arg substitution & inout invalidation
d_sub = expect_err("req_sub", """
(fn need_lt (params (read b (DynBuf U32)) (w i U32)) (ret U32) (requires (lt32 i (dbuf_len b))) (no_trap) (body (return (dbuf_get b i))))
(fn f (params (read b (DynBuf U32)) (w i U32)) (ret U32) (body (return (need_lt (read b) (add32 i 1)))))
""", "E0506", "(lt32 (add32 i 1) (dbuf_len b))")
assert d_sub["diagnostics"][0]["expected"] == "(lt32 (add32 i 1) (dbuf_len b))"
expect_err("req_after_io", """
(fn mut_r (params (inout b (DynBuf U32)) (w i U32)) (ret U32) (requires (lt32 i (dbuf_len b))) (body (let (w v) (dbuf_get b i)) (dbuf_clear b) (return v)))
(fn f (params (inout b (DynBuf U32)) (w i U32)) (ret U32) (body (if (lt32 i (dbuf_len b)) (then (let (w a) (mut_r (inout b) i)) (return (add32 a (mut_r (inout b) i))))) (return 0)))
""", "E0506", "mut_r")

# Restrictions & ordering
expect_err("req_main", "(fn main (params) (ret U32) (requires (lt32 0 1)) (body (return 0)))", "E0801", "main")
expect_err("req_entry", "(fn ep (params (w x U32)) (ret U32) (requires (ne32 x 0)) (body (return x)))", "E0801", "--entry", [kernc, "emit-c", "--entry", "ep", "--json"])
expect_err("req_test", "(fn test_bad (params) (ret Bool) (requires (lt32 0 1)) (body (return true)))", "E0801", "test_*", [kernc, "test"])
expect_err("req_fnval", "(fn nz (params (w x U32)) (ret U32) (requires (ne32 x 0)) (body (return (div32 10 x))))\n(fn f (params) (ret (Fn (U32) U32)) (body (return nz)))", "E0801", "first-class Fn")
expect_err("req_spawn", "(fn wk (params (w x U32)) (ret U32) (requires (ne32 x 0)) (body (return x)))\n(fn f (params) (ret U32) (body (let (1 h) (thread_spawn wk 1)) (return (thread_join h))))", "E0801", "thread_spawn")
expect_err("req_sum", "(fn f (params (w i U32) (w n U32)) (ret U32) (requires (lt32 (add32 i 1) n)) (body (return i)))", "E0002", "unsupported")
expect_err("req_erased", "(fn f (params (0 i U32) (w n U32)) (ret U32) (requires (lt32 i n)) (body (return n)))", "E0002", "erased")
expect_err("req_order", "(fn f (params (w x U32)) (ret U32) (no_trap) (requires (ne32 x 0)) (body (return x)))", "E0002", "")

# P0-1: const shadowing in same module (let/param) and across imported module
expect_err("p0_const_shadow_let", """
(const NEED U32 64)
(fn peek (params (read b (DynBuf U8))) (ret U8)
  (requires (le32 NEED (dbuf_len b)))
  (no_trap)
  (body (return (dbuf_get b 63))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 1))
    (dbuf_push b 1)
    (let (w NEED) 0)
    (let (w v) (peek (read b)))
    (dbuf_free b)
    (return (cast U32 v))))
""", "E0506", "NEED")
expect_err("p0_const_shadow_param", """
(const NEED U32 64)
(fn peek (params (read b (DynBuf U8))) (ret U8)
  (requires (le32 NEED (dbuf_len b)))
  (no_trap)
  (body (return (dbuf_get b 63))))
(fn f (params (read b (DynBuf U8)) (w NEED U32)) (ret U8)
  (no_trap)
  (body
    (if (le32 NEED (dbuf_len b)) (then (return (peek (read b)))))
    (return 0)))
(fn main (params) (ret U32) (body (return 0)))
""", "E0506", "NEED")
write("imp_lib.kn", """
(const LIB_MIN U32 64)
(fn lib_peek (params (read b (DynBuf U8))) (ret U8)
  (requires (le32 LIB_MIN (dbuf_len b)))
  (no_trap)
  (body (return (dbuf_get b 63))))
""")
expect_err("p0_const_shadow_imp", """
(import "imp_lib.kn")
(fn f (params (read b (DynBuf U8)) (w LIB_MIN U32)) (ret U8)
  (no_trap)
  (body
    (if (le32 LIB_MIN (dbuf_len b)) (then (return (lib_peek (read b)))))
    (return 0)))
(fn main (params) (ret U32) (body (return 0)))
""", "E0506", "LIB_MIN")
imp_ok = write("p0_const_shadow_imp_ok.kn", """
(import "imp_lib.kn")
(fn f (params (read b (DynBuf U8))) (ret U8)
  (no_trap)
  (body
    (let (w LIB_MIN) 0)
    (if (le32 64 (dbuf_len b)) (then (return (lib_peek (read b)))))
    (return 0)))
(fn main (params) (ret U32) (body (return 0)))
""")
ri = subprocess.run([kernc, "check", str(imp_ok)], capture_output=True, text=True)
assert ri.returncode == 0, f"p0_const_shadow_imp_ok failed: {ri.stdout}{ri.stderr}"

# P0-2: defer inside (no_trap ...) / (no_trap allow_alloc ...) block
expect_err("p0_nt_defer_get", "(fn f (params (read b (DynBuf U8)) (w i U32)) (ret U32) (body (var r U32 0) (no_trap (defer (assign r (cast U32 (dbuf_get b i)))) (assign r 1)) (return r)))", "E0505", "dbuf_get")
expect_err("p0_nt_defer_div", "(fn f (params (w a U32) (w i U32)) (ret U32) (body (var r U32 0) (no_trap (defer (assign r (div32 a i))) (assign r 1)) (return r)))", "E0505", "div32")
expect_err("p0_nt_defer_call", "(fn bad (params (w i U32)) (ret U32) (body (return (div32 7 i))))\n(fn f (params (w i U32)) (ret U32) (body (var r U32 0) (no_trap (defer (assign r (bad i)))) (return r)))", "E0505", "callee_may_trap")
expect_err("p0_nt_defer_alloc", "(fn f (params (inout b (DynBuf U8))) (ret Unit) (body (no_trap (defer (dbuf_push b 1)))))", "E0505", "alloc")
expect_err("p0_nt_aa_defer_div", "(fn f (params (w a U32) (w i U32)) (ret U32) (body (var r U32 0) (no_trap allow_alloc (defer (assign r (div32 a i))) (assign r 1)) (return r)))", "E0505", "div32")

# P1: thread_spawn / scope_spawn inside (no_trap allow_alloc)
expect_err("p1_spawn_trap", "(fn bad (params (w d U32)) (ret U32) (body (return (div32 1 d))))\n(fn go (params) (ret (Handle U32)) (no_trap allow_alloc) (body (return (thread_spawn bad 0))))", "E0505", "bad -> div32")
expect_err("p1_spawn_trans", "(fn bad (params (w d U32)) (ret U32) (body (return (div32 1 d))))\n(fn spawner (params) (ret (Handle U32)) (body (return (thread_spawn bad 0))))\n(fn go (params) (ret (Handle (Handle U32))) (no_trap allow_alloc) (body (return (thread_spawn spawner))))", "E0505", "spawner -> bad -> div32")
expect_err("p1_spawn_fn_ptr", "(fn go (params (w cb (Fn (U32) U32))) (ret (Handle U32)) (no_trap allow_alloc) (body (return (thread_spawn cb 0))))", "E0505", "callee_may_trap")
expect_err("p1_spawn_extern", "(extern ext_wk (params (w x U32)) (ret U32))\n(fn go (params) (ret (Handle U32)) (no_trap allow_alloc) (body (return (thread_spawn ext_wk 0))))", "E0505", "extern")
expect_err("p1_scope_spawn_trap", "(fn bad (params (w d U32)) (ret U32) (body (return (div32 1 d))))\n(fn go (params) (ret U32) (body (var out U32 0) (thread_scope (no_trap allow_alloc (let (1 h) (scope_spawn bad 0)) (assign out (thread_join h)))) (return out)))", "E0505", "bad -> div32")
PYG115
echo "  [115/$TOTAL] ok: bce_contracts (5/5 unit, --bce-report 5 statuses/10 reasons, E0505-E0507, requires/no_trap, --emit-lib)"

# ---- 116. bce_phase1_and_trap_policy: Fase 1 (4 BCE gaps) + Fase 2 (kern.mod traps, allow_traps, trusted_no_trap, W0002) ----
BP12_DIR="$OUT_DIR/bce_phase12"
rm -rf "$BP12_DIR"
mkdir -p "$BP12_DIR"
"$KERNC" test "$ROOT/tests/unit/bce_phase12_test.kn" -o "$BP12_DIR/bce_phase12_test.c"
compile_c "$BP12_DIR/bce_phase12_test.c" "$BP12_DIR/bce_phase12_test" "-Wextra -Wconversion -Wsign-conversion"
set +e
bp12_out="$(run_bin "$BP12_DIR/bce_phase12_test")"
bp12_rc=$?
set -e
if [ "$bp12_rc" -ne 0 ] || ! echo "$bp12_out" | grep -Fxq "3 passed, 0 failed"; then
    echo "FAIL: tests/unit/bce_phase12_test.kn (rc=$bp12_rc):" >&2
    echo "$bp12_out" >&2
    exit 1
fi
for forbidden in "kn_div_i32(" "kn_mod_i32(" "kn_div_i64(" "kn_mod_i64(" "kn_div_u8(" "kn_mod_u8(" "DynBuf_uint32_t_pop(" "DynBuf_uint32_t_take(" "DynBuf_uint32_t_trunc(" "KnSlice_uint32_t_sub("; do
    if grep -Fq -- "$forbidden" "$BP12_DIR/bce_phase12_test.c"; then
        echo "FAIL: bce_phase12_test.c should not contain trapping helper '$forbidden'" >&2
        exit 1
    fi
done
for want in "kn_div_i32_nz(" "kn_mod_i32_nz(" "kn_div_i64_nz(" "kn_mod_i64_nz(" "DynBuf_uint32_t_pop_uchk(" "DynBuf_uint32_t_take_uchk(" "DynBuf_uint32_t_slice_uchk(" "DynBuf_uint32_t_slice_mut_uchk(" "KnSlice_uint32_t_sub_uchk("; do
    if ! grep -Fq -- "$want" "$BP12_DIR/bce_phase12_test.c"; then
        echo "FAIL: bce_phase12_test.c should contain trap-free helper '$want'" >&2
        exit 1
    fi
done
python3 - "$KERNC" "$KERN_CLI" "$ROOT" "$BP12_DIR" << 'PYG116'
import json, os, shutil, subprocess, sys
from pathlib import Path

kernc, kern_cli, root, bpdir = sys.argv[1], sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4])

def check_json(path, extra=None):
    cmd = [kernc, "check", "--json", "--bce-report"] + (extra or []) + [str(path)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    raw = r.stderr if r.stderr.strip().startswith("{") else r.stdout
    try:
        data = json.loads(raw)
    except Exception as e:
        raise AssertionError(f"bad json for {path} (rc={r.returncode}): {e}\nstdout={r.stdout}\nstderr={r.stderr}")
    return r.returncode, data, r.stdout, r.stderr

def check_text(path, extra=None):
    cmd = [kernc, "check", "--bce-report"] + (extra or []) + [str(path)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr

# 1. Fase 1.3 negative preservation: unguarded I32 cast stays untracked_type;
#    guarded >= 0 without upper bound becomes no_upper_bound.
cast_neg = bpdir / "cast_neg.kn"
cast_neg.write_text("""(fn f_un (params (read b (DynBuf U32)) (w si I32)) (ret U32)
  (body (return (dbuf_get b (cast U32 si)))))
(fn f_ge (params (read b (DynBuf U32)) (w si I32)) (ret U32)
  (body
    (if (lti32 si 0) (then (return 0)))
    (return (dbuf_get b (cast U32 si)))))
""")
rc, d, _, _ = check_json(cast_neg)
assert rc == 0, d
sites = {s["fn"]: s for s in d["bce_report"]["sites"] if s["op"] == "dbuf_get"}
assert sites["f_un"]["reason"] == "untracked_type", sites["f_un"]
assert sites["f_ge"]["reason"] == "no_upper_bound", sites["f_ge"]

# 2. Fase 1.4: let-aware fix for compound index & compound divisor, and round-trip to kept=0.
letfix = bpdir / "letfix.kn"
letfix.write_text("""(struct Pair (idx U32) (d I32))
(fn f_idx (params (read b (DynBuf U32)) (w p Pair)) (ret U32)
  (body (return (dbuf_get b (get p idx)))))
(fn f_div (params (w x I32) (w p Pair)) (ret I32)
  (body (return (divi32 x (get p d)))))
""")
rc, d, _, _ = check_json(letfix)
assert rc == 0, d
by_fn = {s["fn"]: s for s in d["bce_report"]["sites"]}
assert by_fn["f_idx"]["fix"].startswith("(let (w idx) (get p idx)) (if (lt32 idx (dbuf_len b))"), by_fn["f_idx"]
assert by_fn["f_div"]["fix"].startswith("(let (w d) (get p d)) (if (nei32 d 0)"), by_fn["f_div"]
letfix_ok = bpdir / "letfix_ok.kn"
letfix_ok.write_text("""(struct Pair (idx U32) (d I32))
(fn f_idx (params (read b (DynBuf U32)) (w p Pair)) (ret U32)
  (no_trap)
  (body
    (let (w idx) (get p idx))
    (if (lt32 idx (dbuf_len b)) (then (return (dbuf_get b idx))))
    (return 0)))
(fn f_div (params (w x I32) (w p Pair)) (ret I32)
  (no_trap)
  (body
    (let (w d) (get p d))
    (if (nei32 d 0) (then (return (divi32 x d))))
    (return 0)))
""")
rc, d, _, _ = check_json(letfix_ok)
assert rc == 0 and d["bce_report"]["summary"]["kept"] == 0, (rc, d)

# 3. explain W0002 and explain all
exp_w = subprocess.run([kernc, "explain", "W0002"], capture_output=True, text=True)
assert exp_w.returncode == 0 and "W0002: potential runtime trap" in exp_w.stdout and "  fix: " in exp_w.stdout, exp_w.stdout + exp_w.stderr
exp_all = subprocess.run([kernc, "explain", "all"], capture_output=True, text=True)
assert exp_all.returncode == 0 and "W0002: potential runtime trap" in exp_all.stdout, exp_all.stdout

# 4. Fase 2.1: kern.mod traps = allow | warn | deny (+ omitted default)
# 4a. omitted default & explicit allow
for name, mod_txt in [
    ("pkg_default", "module example.com/pdef\n\nkern 0.13\n"),
    ("pkg_allow", "module example.com/pallow\n\nkern 0.13\n\ntraps = allow\n"),
]:
    pd = bpdir / name
    pd.mkdir()
    (pd / "kern.mod").write_text(mod_txt)
    (pd / "main.kn").write_text("(fn f (params (read b (DynBuf U32)) (w i U32)) (ret U32) (body (return (dbuf_get b i))))\n")
    rc, d, _, _ = check_json(pd / "main.kn")
    assert rc == 0 and d.get("warning_count", 0) == 0, (name, rc, d)

# 4b. invalid traps value fails cleanly
pbad = bpdir / "pkg_bad"
pbad.mkdir()
(pbad / "kern.mod").write_text("module example.com/pbad\n\nkern 0.13\n\ntraps = bogus\n")
(pbad / "main.kn").write_text("(fn main (params) (ret U32) (body (return 0)))\n")
rb = subprocess.run([kernc, "check", str(pbad / "main.kn")], capture_output=True, text=True)
assert rb.returncode != 0 and "expected 'traps = allow'" in rb.stderr, rb.stdout + rb.stderr

# 4c. traps = warn -> W0002 warning, -Werror promotes to error, tidy preserves traps
pwarn = bpdir / "pkg_warn"
pwarn.mkdir()
(pwarn / "kern.mod").write_text("module example.com/pwarn\n\nkern 0.13\n\ntraps = warn\n")
(pwarn / "main.kn").write_text("""(fn f (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (body (return (dbuf_get b i))))
(fn main (params) (ret U32) (body (return 0)))
""")
rc, d, _, _ = check_json(pwarn / "main.kn")
assert rc == 0 and d.get("ok") is True and d.get("warning_count") == 1, (rc, d)
assert d["diagnostics"][0]["code"] == "W0002" and d["diagnostics"][0]["severity"] == "warning", d["diagnostics"]
rc, _, err = check_text(pwarn / "main.kn")
assert rc == 0 and "warning[W0002]:" in err, (rc, err)
rc_we, d_we, _, _ = check_json(pwarn / "main.kn", ["-Werror"])
assert rc_we != 0 and d_we["diagnostics"][0]["code"] == "W0002" and d_we["diagnostics"][0]["severity"] == "error", (rc_we, d_we)
rtidy = subprocess.run([kern_cli, "mod", "tidy"], cwd=str(pwarn), capture_output=True, text=True)
assert rtidy.returncode == 0 and "traps = warn" in (pwarn / "kern.mod").read_text(), (rtidy.stdout, rtidy.stderr, (pwarn / "kern.mod").read_text())

# 4d. traps = deny: rejects unallowed non-alloc trap, allows alloc, allows calling trapping helper (local),
#     allows import "std/str.kn", allows (allow_traps "reason") fn/block, preserves traps in tidy.
pdeny = bpdir / "pkg_deny"
pdeny.mkdir()
(pdeny / "kern.mod").write_text("module example.com/pdeny\n\nkern 0.13\n\ntraps = deny\n")
(pdeny / "bad.kn").write_text("""(fn bad_get (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (body (return (dbuf_get b i))))
(fn main (params) (ret U32) (body (return 0)))
""")
rc, d, _, _ = check_json(pdeny / "bad.kn")
assert rc != 0 and any(x["code"] == "E0505" for x in d["diagnostics"]), (rc, d)

# Also reject unannotated extern in traps = deny unless allow_traps or trusted_no_trap
(pdeny / "ext_bad.kn").write_text("""(extern raw_c (params (w x U32)) (ret U32))
(fn f (params (w x U32)) (ret U32) (body (return (raw_c x))))
(fn main (params) (ret U32) (body (return 0)))
""")
rc, d, _, _ = check_json(pdeny / "ext_bad.kn")
assert rc != 0 and any(x["code"] == "E0505" and "extern" in x["message"] for x in d["diagnostics"]), (rc, d)

# Valid traps = deny program using std/str.kn, alloc, trusted_no_trap, allow_traps fn & block, and clean caller.
str_rel = os.path.relpath(str(root / "std" / "str.kn"), str(pdeny))
(pdeny / "ok.kn").write_text(f"""(import "{str_rel}")
(extern audited_c (params (w x U32)) (ret U32) (trusted_no_trap))

(fn internal_get (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (allow_traps "arena handle")
  (body (return (dbuf_get b i))))

(fn blk_get (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (body
    (var r U32 0)
    (allow_traps "soa index"
      (assign r (dbuf_get b i)))
    (return r)))

(fn clean_caller (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (body
    (let (1 tmp) (dbuf_new U8 8))
    (dbuf_push tmp 65)
    (let (w sl) (dbuf_len tmp))
    (dbuf_free tmp)
    (return (add32 sl (add32 (audited_c i) (internal_get (read b) i))))))

(fn main (params) (ret U32) (body (return 0)))
""")
rc, d, _, _ = check_json(pdeny / "ok.kn")
assert rc == 0 and d.get("ok") is True and d["bce_report"]["summary"]["allowed"] == 2, (rc, d)
at_scopes = d["bce_report"]["allow_traps"]
assert len(at_scopes) == 2 and {s["reason"] for s in at_scopes} == {"arena handle", "soa index"}, at_scopes
assert {s["scope"] for s in at_scopes} == {"fn", "block"}, at_scopes
ext_sites = [s for s in d["bce_report"]["sites"] if s["op"] == "audited_c"]
assert len(ext_sites) == 1 and ext_sites[0]["status"] == "proved", ext_sites
rc_t, out_t, err_t = check_text(pdeny / "ok.kn")
assert rc_t == 0 and 'allow_traps=true allow_reason="arena handle"' in out_t and "bce_allow_traps:" in out_t, (rc_t, out_t, err_t)
rtidy = subprocess.run([kern_cli, "mod", "tidy"], cwd=str(pdeny), capture_output=True, text=True)
assert rtidy.returncode == 0 and "traps = deny" in (pdeny / "kern.mod").read_text(), (rtidy.stdout, rtidy.stderr)

# 4e. Local non-transitive check: clean_caller calling unannotated trapping helper still passes local traps=deny?
# Wait: bad_helper triggers E0505 on bad_helper itself, NOT on clean_caller (only 1 E0505 diagnostic, in bad_helper!).
(pdeny / "local_only.kn").write_text("""(fn bad_helper (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (body (return (dbuf_get b i))))
(fn clean_caller (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (body (return (bad_helper (read b) i))))
(fn main (params) (ret U32) (body (return 0)))
""")
rc, d, _, _ = check_json(pdeny / "local_only.kn")
assert rc != 0 and d["error_count"] == 1 and "bad_helper" in d["diagnostics"][0]["message"], (rc, d)

# 4f. kern test auto-exempts test_* in traps = deny, while still checking non-test helpers!
ptest = bpdir / "pkg_test"
ptest.mkdir()
(ptest / "kern.mod").write_text("module example.com/ptest\n\nkern 0.13\n\ntraps = deny\n")
(ptest / "ok_test.kn").write_text("""(fn test_exempt (params) (ret Bool)
  (body
    (let (1 b) (dbuf_new U32 4))
    (dbuf_push b 7)
    (let (w v) (dbuf_get b 0))
    (dbuf_free b)
    (return (eq32 v 7))))
""")
rt_ok = subprocess.run([kern_cli, "test", str(ptest / "ok_test.kn")], capture_output=True, text=True)
assert rt_ok.returncode == 0 and "1 passed, 0 failed" in rt_ok.stdout, (rt_ok.returncode, rt_ok.stdout, rt_ok.stderr)
(ptest / "bad_test.kn").write_text("""(fn helper_bad (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (body (return (dbuf_get b i))))
(fn test_calls_helper (params) (ret Bool)
  (body
    (let (1 b) (dbuf_new U32 4))
    (dbuf_push b 7)
    (let (w v) (helper_bad (read b) 0))
    (dbuf_free b)
    (return (eq32 v 7))))
""")
rt_bad = subprocess.run([kern_cli, "test", str(ptest / "bad_test.kn")], capture_output=True, text=True)
assert rt_bad.returncode != 0 and "E0505" in rt_bad.stderr and "helper_bad" in rt_bad.stderr, (rt_bad.returncode, rt_bad.stdout, rt_bad.stderr)

# 5. Fase 2.3 & 2.4: (trusted_no_trap) accepted in (no_trap); (no_trap) & (no_trap allow_alloc)
#    transitively reject (allow_traps) even when all traps inside callee are elided or via thread_spawn.
nt_ok = bpdir / "nt_trusted.kn"
nt_ok.write_text("""(extern trusted_fn (params (w x U32)) (ret U32) (trusted_no_trap))
(fn f (params (w x U32)) (ret U32) (no_trap) (body (return (trusted_fn x))))
""")
rc, d, _, _ = check_json(nt_ok)
assert rc == 0, (rc, d)

nt_at_empty = bpdir / "nt_at_empty.kn"
nt_at_empty.write_text("""(fn empty_at (params (w x U32)) (ret U32)
  (allow_traps "future internal invariant")
  (body (return x)))
(fn mid (params (w x U32)) (ret U32)
  (body (return (empty_at x))))
(fn crit_aa (params (w x U32)) (ret U32)
  (no_trap allow_alloc)
  (body (return (mid x))))
""")
rc, d, _, _ = check_json(nt_at_empty)
assert rc != 0 and any(x["code"] == "E0505" and "uses (allow_traps" in x["message"] for x in d["diagnostics"]), (rc, d)

nt_at_spawn = bpdir / "nt_at_spawn.kn"
nt_at_spawn.write_text("""(fn worker (params (w x U32)) (ret U32)
  (allow_traps "worker handle")
  (body (return x)))
(fn crit_sp (params (w x U32)) (ret (Handle U32))
  (no_trap allow_alloc)
  (body (return (thread_spawn worker x))))
""")
rc, d, _, _ = check_json(nt_at_spawn)
assert rc != 0 and any(x["code"] == "E0505" and "uses (allow_traps" in x["message"] for x in d["diagnostics"]), (rc, d)
PYG116
echo "  [116/$TOTAL] ok: bce_phase1_and_trap_policy (3/3 unit + 0 KN_TRAP helpers, let-fix round-trip, W0002/-Werror/explain, kern.mod traps=allow/warn/deny/tidy, test_* exempt, allow_traps, trusted_no_trap, transitive no_trap)"

echo "ALL $TOTAL TEST GROUPS PASSED!"
