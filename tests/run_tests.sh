#!/usr/bin/env bash
# Full qttc test suite (ported from the former Cargo integration tests + stage2 feature tests).
# Usage: tests/run_tests.sh [qttc-bin]
# Respects env: CC, CC_ARCH_FLAGS, RUN_PREFIX, TEST_OUT_DIR

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

QTTC="${1:-$ROOT/build/stage2}"
if [ ! -x "$QTTC" ]; then
    echo "FAIL: qttc binary not found or not executable: $QTTC" >&2
    exit 1
fi

CC="${CC:-cc}"
CC_ARCH_FLAGS="${CC_ARCH_FLAGS:-}"
RUN_PREFIX="${RUN_PREFIX:-}"
OUT_DIR="${TEST_OUT_DIR:-$ROOT/build/tests}"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

TOTAL=19

check_no_runtime() {
    local cfile="$1"
    for bad in "malloc" "calloc" "realloc" "free(" "refcount" "gc_" "#include <stdlib.h>" "#include <stdio.h>"; do
        if grep -Fq -- "$bad" "$cfile"; then
            echo "FAIL: $cfile mentions forbidden runtime symbol '$bad'" >&2
            exit 1
        fi
    done
}

compile_c() {
    local cfile="$1"
    local out="$2"
    local extra="${3:-}"
    # shellcheck disable=SC2086
    $CC $CC_ARCH_FLAGS -std=c99 -Wall -Werror -pedantic $extra "$cfile" -o "$out"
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
    local qfile="$OUT_DIR/${name}.qtt"
    printf '%s\n' "$src" > "$qfile"
    if ! err="$("$QTTC" check "$qfile" 2>&1)"; then
        echo "FAIL: $name expected success, got:" >&2
        printf '%s\n' "$err" >&2
        exit 1
    fi
}

assert_fails() {
    local name="$1"
    local src="$2"
    local expect="$3"
    local qfile="$OUT_DIR/${name}.qtt"
    printf '%s\n' "$src" > "$qfile"
    set +e
    err="$("$QTTC" check "$qfile" 2>&1)"
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
        echo "FAIL: $name expected failure containing '$expect', but succeeded" >&2
        exit 1
    fi
    if ! printf '%s' "$err" | grep -Fq -- "$expect"; then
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
    "$QTTC" build "$qfile" -o "$cfile"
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
build_and_run vec_append "$ROOT/examples/vec_append.qtt" 27 1
if ! grep -Fq "uint32_t* restrict out" "$OUT_DIR/vec_append.c"; then
    echo "FAIL: vec_append.c missing 'uint32_t* restrict out'" >&2
    exit 1
fi
echo "  [1/$TOTAL] ok: example_vec_append_runs -> exit 27 (zero runtime)"

# 2. example_uart_driver_runs_in_place
build_and_run uart_driver "$ROOT/examples/uart_driver.qtt" 8 1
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
build_and_run set_pixel "$ROOT/examples/set_pixel.qtt" 7 1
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
echo "  [3/$TOTAL] ok: example_set_pixel_erases_proofs -> exit 7 (zero runtime)"

# 4. example_proofs_check_and_vanish
"$QTTC" check "$ROOT/examples/proofs.qtt" >/dev/null
"$QTTC" build "$ROOT/examples/proofs.qtt" -o "$OUT_DIR/proofs.c"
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
for f in "$ROOT"/tests/fail/*.qtt; do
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
    err="$("$QTTC" check "$f" 2>&1)"
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
        echo "FAIL: $f should have failed (expected '$expect')" >&2
        exit 1
    fi
    if ! printf '%s' "$err" | grep -Fq -- "$expect"; then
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
printf '%s\n' "(fn id (params (0 T Type) (0 n Nat) (w x U32) (0 p (Eq Nat n n))) (ret U32) (body (return x)))" > "$OUT_DIR/erased_params.qtt"
"$QTTC" build "$OUT_DIR/erased_params.qtt" -o "$OUT_DIR/erased_params.c"
if ! grep -Fq "uint32_t id(uint32_t x)" "$OUT_DIR/erased_params.c"; then
    echo "FAIL: erased_params_cost_nothing missing 'uint32_t id(uint32_t x)'" >&2
    exit 1
fi
compile_c "$OUT_DIR/erased_params.c" "$OUT_DIR/erased_params.o" "-c"
echo "  [8/$TOTAL] ok: erased_params_cost_nothing"

# 9. erased_let_proofs_and_theorem_calls_in_fn
cat << 'EOF' > "$OUT_DIR/erased_let.qtt"
(theorem pz (params (0 n Nat)) (ret (Eq Nat (add n Z) n)) (match n (Z refl) ((S k) (cong S (pz k)))))
(fn f (params (w n Nat)) (ret Nat) (body (let (0 h) (pz n)) (return n)))
EOF
"$QTTC" build "$OUT_DIR/erased_let.qtt" -o "$OUT_DIR/erased_let.c"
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

# 11. anf_is_required
assert_fails anf_1 \
"(fn f (params (w a U32)) (ret U32) (body (let (w b) (add32 a (add32 a a))) (return b)))" \
"A-Normal Form"
echo "  [11/$TOTAL] ok: anf_is_required"

# 12. strings_and_chars_run
cat << 'EOF' > "$OUT_DIR/strings_chars.qtt"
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
build_and_run strings_chars "$OUT_DIR/strings_chars.qtt" 6 1
echo "  [12/$TOTAL] ok: strings_and_chars_run -> exit 6 (zero runtime)"

# 13. enums_and_match_run
cat << 'EOF' > "$OUT_DIR/enums_match.qtt"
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
build_and_run enums_match "$OUT_DIR/enums_match.qtt" 22 1
echo "  [13/$TOTAL] ok: enums_and_match_run -> exit 22 (zero runtime)"

# 14. linear_enum_and_dynbuf_and_field_borrows_run
cat << 'EOF' > "$OUT_DIR/dynbuf_fields.qtt"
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
build_and_run dynbuf_fields "$OUT_DIR/dynbuf_fields.qtt" 22 0
echo "  [14/$TOTAL] ok: linear_enum_and_dynbuf_and_field_borrows_run -> exit 22"

# 15. mutual_recursion_while_break_continue_run
cat << 'EOF' > "$OUT_DIR/mutual_while.qtt"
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
build_and_run mutual_while "$OUT_DIR/mutual_while.qtt" 20 1
echo "  [15/$TOTAL] ok: mutual_recursion_while_break_continue_run -> exit 20 (zero runtime)"

# 16. file_io_and_cli_args_run
cat << 'EOF' > "$OUT_DIR/file_io.qtt"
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
    (push_str (inout msg) "hello qtt")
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
    ; "hello qtt" has 9 bytes
    (return cnt)))
EOF
IO_TEST_FILE="$OUT_DIR/io_test.txt"
rm -f "$IO_TEST_FILE"
build_and_run file_io "$OUT_DIR/file_io.qtt" 9 0 "$IO_TEST_FILE"
if [ "$(cat "$IO_TEST_FILE")" != "hello qtt" ] || [ "$(wc -c < "$IO_TEST_FILE" | tr -d ' ')" -ne 9 ]; then
    echo "FAIL: file_io.txt content mismatch" >&2
    exit 1
fi
echo "  [16/$TOTAL] ok: file_io_and_cli_args_run -> exit 9 (content verified)"

# 17. extern_ffi_and_imports_run
mkdir -p "$OUT_DIR/imp_test"
cat << 'EOF' > "$OUT_DIR/imp_test/helper.qtt"
(fn add_ten (params (w x U32)) (ret U32) (body (let (w y) (add32 x 10)) (return y)))
EOF
cat << 'EOF' > "$OUT_DIR/imp_test/main.qtt"
(import "helper.qtt")
(import "helper.qtt") ; duplicate import is deduplicated
(fn main (params) (ret U32)
  (body
    (let (w r) (add_ten 15))
    (return r)))
EOF
build_and_run import_test "$OUT_DIR/imp_test/main.qtt" 25 1

cat << 'EOF' > "$OUT_DIR/extern_abs.qtt"
(c_include "<stdlib.h>")
(extern abs (params (0 proof Type) (w x U32)) (ret U32))
(fn f (params (w x U32)) (ret U32)
  (body
    (let (w r) (abs Nat x))
    (return r)))
EOF
"$QTTC" build "$OUT_DIR/extern_abs.qtt" -o "$OUT_DIR/extern_abs.c"
for pat in "#include <stdlib.h>" "extern uint32_t abs(uint32_t x);" "abs(x)"; do
    if ! grep -Fq -- "$pat" "$OUT_DIR/extern_abs.c"; then
        echo "FAIL: extern_abs.c missing '$pat'" >&2
        exit 1
    fi
done
echo "  [17/$TOTAL] ok: extern_ffi_and_imports_run -> exit 25 + extern FFI ok"

# 18. stage2_feature_suite (combined smoke test)
cat << 'EOF' > "$OUT_DIR/feat_all.qtt"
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
build_and_run feat_all "$OUT_DIR/feat_all.qtt" 25 0
echo "  [18/$TOTAL] ok: stage2_feature_suite -> exit 25"

# 19. portability_edge_cases_run (signed-int io_argv bounds + non-ASCII bytes across char signedness)
cat << 'EOF' > "$OUT_DIR/portability_edge.qtt"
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
build_and_run portability_edge "$OUT_DIR/portability_edge.qtt" 42 0 "$PORT_FILE" "$UTF8_BYTES"
echo "  [19/$TOTAL] ok: portability_edge_cases_run -> exit 42"

echo "ALL $TOTAL TEST GROUPS PASSED!"
