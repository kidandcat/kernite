#!/usr/bin/env bash
# Full qttc test suite (ported from the former Cargo integration tests + stage2 feature tests).
# Usage: tests/run_tests.sh [qttc-bin]
# Respects env: CC, CC_ARCH_FLAGS, CC_OPT_FLAGS, RUN_PREFIX, TEST_OUT_DIR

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
CC_OPT_FLAGS="${CC_OPT_FLAGS:--O2}"
RUN_PREFIX="${RUN_PREFIX:-}"
OUT_DIR="${TEST_OUT_DIR:-$ROOT/build/tests}"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

TOTAL=28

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
    $CC $CC_ARCH_FLAGS $CC_OPT_FLAGS -std=c99 -Wall -Werror -pedantic $extra "$cfile" -o "$out"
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

# 20. std_result_zero_runtime
cat << 'EOF' > "$OUT_DIR/std_result.qtt"
(import "std/result.qtt")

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

    (let (w ou1) (SomeU32 77))
    (let (w ou2) NoneU32)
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

    (let (w o8) (SomeU8 'A'))
    (let (w o8v) (opt_u8_unwrap_or o8 'Z'))
    (let (w o8ok) (eq8 o8v 'A'))
    (if o8ok (then) (else (return 106)))

    (let (w ob1) (SomeBool true))
    (let (w ob2) NoneBool)
    (let (w bv1) (opt_bool_unwrap_or ob1 false))
    (if bv1 (then) (else (return 107)))
    (let (w bv2) (opt_bool_unwrap_or ob2 false))
    (if bv2 (then (return 108)) (else))

    (let (w os1) (SomeSInt n5))
    (let (w os1v) (opt_sint_unwrap_or os1 z0))
    (let (w os_ok) (sint_eq os1v n5))
    (if os_ok (then) (else (return 109)))

    (let (w ru1) (OkU32 19))
    (let (w ru2) (ErrU32 ErrEof))
    (let (w ru1_ok) (res_u32_is_ok ru1))
    (if ru1_ok (then) (else (return 110)))
    (let (w ru1v) (res_u32_unwrap_or ru1 0))
    (let (w ru1v_ok) (eq32 ru1v 19))
    (if ru1v_ok (then) (else (return 111)))
    (let (w ru2e) (res_u32_err ru2))
    (let (w ru2e_ok) (err_code_eq ru2e ErrEof))
    (if ru2e_ok (then) (else (return 112)))

    (let (w r8) (OkU8 'k'))
    (let (w r8v) (res_u8_unwrap_or r8 'x'))
    (let (w r8ok) (eq8 r8v 'k'))
    (if r8ok (then) (else (return 113)))

    (let (w rb) (OkBool true))
    (let (w rbv) (res_bool_unwrap_or rb false))
    (if rbv (then) (else (return 114)))

    (let (w rs1) (OkSInt n5))
    (let (w rs2) (ErrSInt ErrType))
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

    (return 42)))
EOF
build_and_run std_result "$OUT_DIR/std_result.qtt" 42 1
echo "  [20/$TOTAL] ok: std_result_zero_runtime -> exit 42 (zero runtime)"

# 21. std_str
cat << 'EOF' > "$OUT_DIR/std_str.qtt"
(import "std/str.qtt")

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

    (let (w sw) (str_starts_with "hello_qtt" "hello"))
    (let (w ew) (str_ends_with "hello_qtt" "qtt"))
    (let (w ct) (str_contains "hello_qtt" "lo_q"))
    (let (w nc) (str_contains "hello_qtt" "nope"))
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
      ((OkBuf sl)
        (buf_to_lower_inplace (inout sl))
        (let (w eq_lo) (buf_eq_str (read sl) "hello, world!"))
        (if eq_lo (then) (else (dbuf_free sl) (return 103)))
        (buf_to_upper_inplace (inout sl))
        (let (w eq_up) (buf_eq_str (read sl) "HELLO, WORLD!"))
        (if eq_up (then) (else (dbuf_free sl) (return 104)))
        (let (1 oob_res) (buf_slice (read sl) 4294967290 20))
        (dbuf_free sl)
        (match oob_res
          ((OkBuf b_bad) (dbuf_free b_bad) (return 105))
          ((ErrBuf e_oob)
            (let (w e_ok) (err_code_eq e_oob ErrOutOfBounds))
            (if e_ok (then) (else (return 106))))))
      ((ErrBuf _) (return 107)))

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
build_and_run std_str "$OUT_DIR/std_str.qtt" 42 0
echo "  [21/$TOTAL] ok: std_str -> exit 42"

# 22. std_map
cat << 'EOF' > "$OUT_DIR/std_map.qtt"
(import "std/map.qtt")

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
build_and_run std_map "$OUT_DIR/std_map.qtt" 42 0
echo "  [22/$TOTAL] ok: std_map -> exit 42"

# 23. std_json
cat << 'EOF' > "$OUT_DIR/std_json.qtt"
(import "std/json.qtt")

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
build_and_run std_json "$OUT_DIR/std_json.qtt" 42 0
echo "  [23/$TOTAL] ok: std_json -> exit 42"

# 24. std_io
cat << 'EOF' > "$OUT_DIR/std_io.qtt"
(import "std/io.qtt")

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
      ((ErrBuf _) (return 94))
      ((OkBuf nv)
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
"$QTTC" build "$OUT_DIR/std_io.qtt" -o "$OUT_DIR/std_io.c"
compile_c "$OUT_DIR/std_io.c" "$OUT_DIR/std_io"
set +e
printf 'alpha\r\nbeta\n' | run_bin "$OUT_DIR/std_io" --name qtt --verbose > "$OUT_DIR/std_io.stdout" 2> "$OUT_DIR/std_io.stderr"
io_rc=$?
set -e
if [ "$io_rc" -ne 42 ]; then
    echo "FAIL: std_io returned $io_rc, expected 42" >&2
    exit 1
fi
EXP_IO_OUT="$(printf 'arg:qtt\nl1:alpha\nl2:beta\nn:2\n')"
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
cat << 'EOF' > "$OUT_DIR/std_fs.qtt"
(import "std/fs.qtt")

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
      ((ErrFile _) (dbuf_free src_p) (dbuf_free dst_p) (return 95))
      ((OkFile f)
        (let (w ap) (fs_write_file_str (inout f) " world!"))
        (fs_close f)
        (let (w ap_ok) (res_unit_is_ok ap))
        (if ap_ok (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 96)))))

    (let (w cp) (fs_copy_file_buf (read src_p) (read dst_p)))
    (let (w cp_ok) (res_unit_is_ok cp))
    (if cp_ok (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 97)))

    (let (1 rb) (fs_read_file_buf (read dst_p)))
    (match rb
      ((ErrBuf _) (dbuf_free src_p) (dbuf_free dst_p) (return 98))
      ((OkBuf data)
        (let (w eq) (buf_eq_str (read data) "hello world!"))
        (dbuf_free data)
        (if eq (then) (else (dbuf_free src_p) (dbuf_free dst_p) (return 99)))))

    (let (1 rf) (fs_open_read_buf (read dst_p)))
    (match rf
      ((ErrFile _) (dbuf_free src_p) (dbuf_free dst_p) (return 100))
      ((OkFile f)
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

    (let (1 missing) (fs_open_read_str "definitely_nonexistent_qtt_file_xyz.tmp"))
    (match missing
      ((OkFile f) (fs_close f) (dbuf_free src_p) (dbuf_free dst_p) (return 102))
      ((ErrFile code)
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
    (let (1 jn) (buf_from_str "c.qtt"))
    (fs_path_join (read jd) (read jn) (inout out))
    (let (w j_ok) (buf_eq_str (read out) "a/b/c.qtt"))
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
build_and_run std_fs "$OUT_DIR/std_fs.qtt" 42 0 "$FS_SRC" "$FS_DST"
if [ -e "$FS_SRC" ] || [ -e "$FS_DST" ]; then
    echo "FAIL: std_fs temp files were not removed" >&2
    exit 1
fi
echo "  [25/$TOTAL] ok: std_fs -> exit 42"

# 26. std_crypto
cat << 'EOF' > "$OUT_DIR/std_crypto.qtt"
(import "std/crypto.qtt")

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
build_and_run std_crypto "$OUT_DIR/std_crypto.qtt" 42 0
echo "  [26/$TOTAL] ok: std_crypto -> exit 42 (FIPS 180-4 & RFC 4231 verified)"

# 27. std_all_combined_and_diamond_import
ALL_DIR="$OUT_DIR/std_all_sub/nested"
mkdir -p "$ALL_DIR"
REL_TO_ROOT="$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$ROOT" "$ALL_DIR")"
cat << EOF > "$ALL_DIR/main.qtt"
(import "std/result.qtt")
(import "$REL_TO_ROOT/std/str.qtt")
(import "std/map.qtt")
(import "$REL_TO_ROOT/std/json.qtt")
(import "std/io.qtt")
(import "$REL_TO_ROOT/std/fs.qtt")
(import "std/crypto.qtt")

(fn main (params) (ret U32)
  (body
    (let (w argc) (cli_argc))
    (let (w aok) (ge32 argc 2))
    (if aok (then) (else (return 91)))
    (let (1 p_res) (cli_arg 1))
    (match p_res
      ((ErrBuf _) (return 92))
      ((OkBuf fpath)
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
          ((ErrBuf _) (return 95))
          ((OkBuf loaded)
            (let (w d2) (sha256_buf (read loaded)))
            (dbuf_free loaded)
            (let (w deq) (sha256_digest_eq d1 d2))
            (if deq
              (then (stdout_writeln_str "std_all_ok") (return sum))
              (else (return 96)))))))))
EOF
ALL_TMP_FILE="$OUT_DIR/std_all_report.json"
rm -f "$ALL_TMP_FILE"
REL_MAIN="$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$ALL_DIR/main.qtt" "$ROOT")"
"$QTTC" build "$REL_MAIN" -o "$OUT_DIR/std_all.c"
compile_c "$OUT_DIR/std_all.c" "$OUT_DIR/std_all"
set +e
all_out="$(run_bin "$OUT_DIR/std_all" "$ALL_TMP_FILE")"
all_rc=$?
set -e
if [ "$all_rc" -ne 42 ] || [ "$all_out" != "std_all_ok" ] || [ -e "$ALL_TMP_FILE" ]; then
    echo "FAIL: std_all failed (rc=$all_rc, out=$all_out)" >&2
    exit 1
fi
echo "  [27/$TOTAL] ok: std_all_combined_and_diamond_import -> exit 42"

# 28. std_negative_linear_safety
assert_fails std_neg_intmap \
"(import \"std/map.qtt\")
(fn main (params) (ret U32) (body (let (1 m) (intmap_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_strmap \
"(import \"std/map.qtt\")
(fn main (params) (ret U32) (body (let (1 m) (strmap_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_json \
"(import \"std/json.qtt\")
(fn main (params) (ret U32) (body (let (1 d) (json_doc_new)) (return 0)))" \
"is never consumed"

assert_fails std_neg_sha256 \
"(import \"std/crypto.qtt\")
(fn main (params) (ret U32) (body (let (1 st) (sha256_init)) (return 0)))" \
"is never consumed"

assert_fails std_neg_resbuf \
"(import \"std/str.qtt\")
(fn main (params) (ret U32) (body (let (1 b) (buf_from_str \"abc\")) (let (1 r) (buf_slice (read b) 0 1)) (dbuf_free b) (return 0)))" \
"is never consumed"

assert_fails std_neg_resfile \
"(import \"std/fs.qtt\")
(fn main (params) (ret U32) (body (let (1 r) (fs_open_read_str \"x.txt\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_resjson \
"(import \"std/json.qtt\")
(fn main (params) (ret U32) (body (let (1 r) (json_parse_str \"1\")) (return 0)))" \
"is never consumed"
echo "  [28/$TOTAL] ok: std_negative_linear_safety (7/7 rejected)"

echo "ALL $TOTAL TEST GROUPS PASSED!"
