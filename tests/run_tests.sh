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

TOTAL=34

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

# 27. std_all_combined_and_diamond_import (all 12 modules)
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
(import "$REL_TO_ROOT/std/net.qtt")
(import "std/http.qtt")
(import "$REL_TO_ROOT/std/time.qtt")
(import "std/pager.qtt")
(import "$REL_TO_ROOT/std/db.qtt")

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

        ; Exercise AEAD ChaCha20-Poly1305 + net IPv4 + HTTP serialize/parse across all 9 imports
        (let (1 akey) (dbuf_new U8 32))
        (let (1 anonce) (dbuf_new U8 12))
        (let (w kr) (crypto_random_bytes (inout akey) 32))
        (let (w nr) (crypto_random_bytes (inout anonce) 12))
        (let (w rok1) (res_unit_is_ok kr))
        (let (w rok2) (res_unit_is_ok nr))
        (let (w rokb) (andb rok1 rok2))
        (if rokb (then) (else (dbuf_free anonce) (dbuf_free akey) (dbuf_free json_bytes) (dbuf_free fpath) (return 97)))
        (let (1 aaad) (buf_from_str "qtt-v2"))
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
          ((ErrDb _) (assign db_ok false))
          ((OkDb db)
            (let (1 dr1) (db_exec (inout db) "CREATE TABLE t (v INT PRIMARY KEY)"))
            (var d1ok Bool false)
            (match dr1 ((OkDbResult res1) (assign d1ok true) (db_result_free res1)) ((ErrDbResult _)))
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

        (let (1 hreq) (http_req_new "POST" "/check"))
        (http_req_add_header (inout hreq) "X-Proto" "qtt")
        (http_req_set_body_buf (inout hreq) (read json_bytes))
        (let (1 hwire) (dbuf_new U8 128))
        (http_write_request (read hreq) (inout hwire))
        (http_req_free hreq)
        (let (1 hparsed) (http_parse_request_buf (read hwire)))
        (dbuf_free hwire)
        (var h_good Bool false)
        (match hparsed
          ((ErrHttpReq _) (assign h_good false))
          ((OkHttpReq hr2)
            (let (w teq) (buf_eq_str (read (field hr2 target)) "/check"))
            (let (w beq) (buf_eq (read (field hr2 body)) (read json_bytes)))
            (http_req_free hr2)
            (let (w tb) (andb teq beq))
            (assign h_good tb)))
        (if h_good (then) (else (dbuf_free json_bytes) (dbuf_free fpath) (return 100)))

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
echo "  [27/$TOTAL] ok: std_all_combined_and_diamond_import -> exit 42 (12 modules)"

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

assert_fails std_neg_raw_socket \
"(fn main (params) (ret U32) (body (let (1 s) (net_tcp_listen 2130706433 0)) (return 0)))" \
"is never consumed"

assert_fails std_neg_consume_socket \
"(fn main (params) (ret U32) (body (let (1 s) (net_tcp_listen 2130706433 0)) (consume s) (return 0)))" \
"cannot use consume on DynBuf, File or Socket"

assert_fails std_neg_ressock \
"(import \"std/net.qtt\")
(fn main (params) (ret U32) (body (let (1 r) (tcp_listen_loopback 0)) (return 0)))" \
"is never consumed"

assert_fails std_neg_httpreq \
"(import \"std/http.qtt\")
(fn main (params) (ret U32) (body (let (1 r) (http_req_new \"GET\" \"/\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_httpresp \
"(import \"std/http.qtt\")
(fn main (params) (ret U32) (body (let (1 r) (http_resp_new 200)) (return 0)))" \
"is never consumed"

assert_fails std_neg_reshttpreq \
"(import \"std/http.qtt\")
(fn main (params) (ret U32) (body (let (1 b) (buf_from_str \"bad\")) (let (1 r) (http_parse_request_buf (read b))) (dbuf_free b) (return 0)))" \
"is never consumed"

assert_fails std_neg_reshttpresp \
"(import \"std/http.qtt\")
(fn main (params) (ret U32) (body (let (1 b) (buf_from_str \"bad\")) (let (1 r) (http_parse_response_buf (read b))) (dbuf_free b) (return 0)))" \
"is never consumed"
assert_fails std_neg_pager \
"(import \"std/pager.qtt\")
(fn main (params) (ret U32)
  (body
    (let (1 pr) (pager_open_str \"x.db\"))
    (match pr
      ((ErrPager _) (return 0))
      ((OkPager p) (return 0)))))" \
"is never consumed"

assert_fails std_neg_respager \
"(import \"std/pager.qtt\")
(fn main (params) (ret U32) (body (let (1 r) (pager_open_str \"x.db\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_db \
"(import \"std/db.qtt\")
(fn main (params) (ret U32)
  (body
    (let (1 dr) (db_open_str \"x.db\"))
    (match dr
      ((ErrDb _) (return 0))
      ((OkDb d) (return 0)))))" \
"is never consumed"

assert_fails std_neg_resdb \
"(import \"std/db.qtt\")
(fn main (params) (ret U32) (body (let (1 r) (db_open_str \"x.db\")) (return 0)))" \
"is never consumed"

assert_fails std_neg_dbres \
"(import \"std/db.qtt\")
(fn main (params) (ret U32)
  (body
    (let (1 dr) (db_open_str \"x.db\"))
    (match dr
      ((ErrDb _) (return 0))
      ((OkDb db)
        (let (1 rr) (db_exec (inout db) \"CREATE TABLE t (x INT)\"))
        (db_close db)
        (match rr ((ErrDbResult _) (return 0)) ((OkDbResult res) (return 0)))))))" \
"is never consumed"

assert_fails std_neg_resdbres \
"(import \"std/db.qtt\")
(fn main (params) (ret U32)
  (body
    (let (1 dr) (db_open_str \"x.db\"))
    (match dr
      ((ErrDb _) (return 0))
      ((OkDb db)
        (let (1 rr) (db_exec (inout db) \"CREATE TABLE t (x INT)\"))
        (db_close db)
        (return 0)))))" \
"is never consumed"
echo "  [28/$TOTAL] ok: std_negative_linear_safety (20/20 rejected)"

# 29. std_crypto_v2 (CSPRNG, hex, ct_eq, HKDF RFC 5869, PBKDF2 RFC 6070, ChaCha20 & Poly1305 & AEAD RFC 8439)
cat << 'EOF' > "$OUT_DIR/std_crypto_v2.qtt"
(import "std/crypto.qtt")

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
build_and_run std_crypto_v2 "$OUT_DIR/std_crypto_v2.qtt" 42 0
echo "  [29/$TOTAL] ok: std_crypto_v2 -> exit 42 (CSPRNG, HKDF, PBKDF2, ChaCha20-Poly1305 verified)"

# 30. std_net_tcp (live 127.0.0.1:0 loopback)
cat << 'EOF' > "$OUT_DIR/std_net_tcp.qtt"
(import "std/net.qtt")

(fn main (params) (ret U32)
  (body
    ; Port 0 connect must fail cleanly
    (let (1 badc) (tcp_connect_str "127.0.0.1" 0))
    (match badc
      ((OkSocket s) (tcp_close s) (return 91))
      ((ErrSocket e)
        (let (w ok) (err_code_eq e ErrInvalid))
        (if ok (then) (else (return 92)))))

    (let (1 lr) (tcp_listen_loopback 0))
    (match lr
      ((ErrSocket _) (return 93))
      ((OkSocket listener)
        (let (w port) (tcp_local_port (read listener)))
        (let (w pok) (gt32 port 0))
        (if pok (then) (else (tcp_close listener) (return 94)))

        (let (1 cr) (tcp_connect_str "127.0.0.1" port))
        (match cr
          ((ErrSocket _) (tcp_close listener) (return 95))
          ((OkSocket cli)
            (let (1 ar) (tcp_accept (inout listener)))
            (match ar
              ((ErrSocket _) (tcp_close cli) (tcp_close listener) (return 96))
              ((OkSocket srv)
                (let (w sres) (tcp_send_str (inout cli) "hello_qtt_tcp"))
                (let (w sok) (res_unit_is_ok sres))
                (if sok (then) (else (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 97)))

                (let (1 reqb) (dbuf_new U8 32))
                (let (w rr) (tcp_recv_exact (inout srv) (inout reqb) 13))
                (let (w rok) (res_unit_is_ok rr))
                (let (w req_eq) (buf_eq_str (read reqb) "hello_qtt_tcp"))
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
build_and_run std_net_tcp "$OUT_DIR/std_net_tcp.qtt" 42 0
echo "  [30/$TOTAL] ok: std_net_tcp -> exit 42 (127.0.0.1:0 TCP round-trip verified)"

# 31. std_http (HTTP/1.1 parser/serializer/chunked + live 127.0.0.1:0 HTTP+JSON round-trip)
cat << 'EOF' > "$OUT_DIR/std_http.qtt"
(import "std/http.qtt")
(import "std/json.qtt")

(fn test_http_unit (params) (ret U32)
  (body
    ; 1. Zero-header GET
    (let (1 raw0) (buf_from_str "GET / HTTP/1.1\r\n\r\n"))
    (let (1 pr0) (http_parse_request_buf (read raw0)))
    (dbuf_free raw0)
    (match pr0
      ((ErrHttpReq _) (return 101))
      ((OkHttpReq req)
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
      ((ErrHttpResp _) (return 103))
      ((OkHttpResp resp)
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
    (match bp1 ((OkHttpReq r) (http_req_free r) (return 105)) ((ErrHttpReq _)))

    (let (1 bad2) (buf_from_str "GET / HTTP/1.1\r\nBadHeader\r\n\r\n"))
    (let (1 bp2) (http_parse_request_buf (read bad2)))
    (dbuf_free bad2)
    (match bp2 ((OkHttpReq r) (http_req_free r) (return 106)) ((ErrHttpReq _)))

    (let (1 bad3) (buf_from_str "HTTP/1.1 999 Weird\r\n\r\n"))
    (let (1 bp3) (http_parse_response_buf (read bad3)))
    (dbuf_free bad3)
    (match bp3 ((OkHttpResp r) (http_resp_free r) (return 107)) ((ErrHttpResp _)))
    (return 0)))

(fn main (params) (ret U32)
  (body
    (let (w ures) (test_http_unit))
    (let (w ubad) (ne32 ures 0))
    (if ubad (then (return ures)) (else))

    ; Live loopback HTTP/1.1 + JSON round-trip (non-closed request followed by response)
    (let (1 lr) (tcp_listen_loopback 0))
    (match lr
      ((ErrSocket _) (return 110))
      ((OkSocket listener)
        (let (w port) (tcp_local_port (read listener)))
        (let (1 cr) (tcp_connect_str "127.0.0.1" port))
        (match cr
          ((ErrSocket _) (tcp_close listener) (return 111))
          ((OkSocket cli)
            (let (1 ar) (tcp_accept (inout listener)))
            (match ar
              ((ErrSocket _) (tcp_close cli) (tcp_close listener) (return 112))
              ((OkSocket srv)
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
                  ((ErrHttpReq _) (tcp_close srv) (tcp_close cli) (tcp_close listener) (return 114))
                  ((OkHttpReq sreq)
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
                (http_resp_add_header (inout resp) "X-Server" "qtt-http")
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
                  ((ErrHttpResp _) (tcp_close cli) (tcp_close listener) (return 118))
                  ((OkHttpResp got_resp)
                    (let (w gst) (get got_resp status))
                    (let (w st_ok) (eq32 gst 200))
                    (let (1 xsv) (dbuf_new U8 16))
                    (let (w has_xs) (http_headers_get_str (read (field got_resp headers)) "x-server" (inout xsv)))
                    (let (w xs_eq) (buf_eq_str (read xsv) "qtt-http"))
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
                  ((ErrSocket _) (tcp_close listener) (return 121))
                  ((OkSocket cli2)
                    (let (1 ar2) (tcp_accept (inout listener)))
                    (match ar2
                      ((ErrSocket _) (tcp_close cli2) (tcp_close listener) (return 122))
                      ((OkSocket srv2)
                        (let (w sc2) (tcp_send_str (inout cli2) "PUT /chunk HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n1\r\n!\r\n0\r\n\r\n"))
                        (let (w sc2_ok) (res_unit_is_ok sc2))
                        (if sc2_ok (then) (else (tcp_close srv2) (tcp_close cli2) (tcp_close listener) (return 123)))
                        (let (1 ch_r) (http_read_request (inout srv2) 65536))
                        (tcp_close srv2)
                        (tcp_close cli2)
                        (tcp_close listener)
                        (match ch_r
                          ((ErrHttpReq _) (return 124))
                          ((OkHttpReq ch_req)
                            (let (w ch_ok) (buf_eq_str (read (field ch_req body)) "hello!"))
                            (http_req_free ch_req)
                            (if ch_ok (then (return final_sum)) (else (return 125)))))))))))))))))
EOF
build_and_run std_http "$OUT_DIR/std_http.qtt" 42 0
echo "  [31/$TOTAL] ok: std_http -> exit 42 (HTTP/1.1 parser, chunked & live JSON round-trip verified)"

# 32. std_time
cat << 'EOF' > "$OUT_DIR/std_time.qtt"
(import "std/time.qtt")

(fn check_rt (params (w unix U32) (w exp_iso Str)) (ret Bool)
  (body
    (let (w dt) (time_from_unix_sec unix))
    (let (1 buf) (dbuf_new U8 32))
    (time_format_iso8601 dt (inout buf))
    (let (w eq_s) (buf_eq_str (read buf) exp_iso))
    (let (w pr) (time_parse_iso8601_buf (read buf)))
    (dbuf_free buf)
    (match pr
      ((ErrDateTime _) (return false))
      ((OkDateTime dt2)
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
    (match neg1 ((ErrDateTime e) (let (w eq) (err_code_eq e ErrInvalid)) (assign n1_ok eq)) (_))
    (var n2_ok Bool false)
    (match neg2 ((ErrDateTime e) (let (w eq) (err_code_eq e ErrOverflow)) (assign n2_ok eq)) (_))
    (var n3_ok Bool false)
    (match neg3 ((ErrDateTime e) (let (w eq) (err_code_eq e ErrSyntax)) (assign n3_ok eq)) (_))
    (let (w n12) (andb n1_ok n2_ok))
    (let (w nall) (andb n12 n3_ok))
    (if nall (then) (else (return 93)))

    (let (w now_u) (time_unix_sec))
    (let (w m0) (time_mono_ms))
    (let (w m1) (time_mono_ms))
    (let (w el) (time_elapsed_ms m0 m1))
    (let (w u_ok) (gt32 now_u 1700000000))
    (let (w e_ok) (le32 el 5000))
    (let (w all_t) (andb u_ok e_ok))
    (if all_t (then (return 42)) (else (return 94)))))
EOF
build_and_run std_time "$OUT_DIR/std_time.qtt" 42 0
echo "  [32/$TOTAL] ok: std_time -> exit 42 (clocks, leap years, ISO-8601 & U32 bounds verified)"

# 33. std_pager_wal (4KB pages, CRC32, WAL rollback, crash recovery, checkpoint)
cat << 'EOF' > "$OUT_DIR/std_pager_wal.qtt"
(import "std/pager.qtt")
(import "std/fs.qtt")
(import "std/io.qtt")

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
      ((ErrBuf _) (return 93))
      ((OkBuf db_path)
        (let (1 wal_path) (buf_clone (read db_path)))
        (buf_push_str (inout wal_path) "-wal")
        (let (w _1) (fs_remove_buf (read db_path)))
        (let (w _2) (fs_remove_buf (read wal_path)))

        ; Phase 1: open fresh DB, alloc 3 user pages (1..3), write & commit tx 1, test rollback tx 2, commit tx 3
        (let (1 pr1) (pager_open_buf (read db_path)))
        (match pr1
          ((ErrPager _) (dbuf_free wal_path) (dbuf_free db_path) (return 94))
          ((OkPager p)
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
          ((ErrPager _) (dbuf_free wal_path) (dbuf_free db_path) (return 97))
          ((OkPager p2h)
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
          ((ErrPager _) (assign p3_ok false))
          ((OkPager p3h)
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
"$QTTC" build "$OUT_DIR/std_pager_wal.qtt" -o "$OUT_DIR/std_pager_wal.c"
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
cat << 'EOF' > "$OUT_DIR/std_db_sql.qtt"
(import "std/db.qtt")
(import "std/fs.qtt")
(import "std/io.qtt")

(fn exec_ok (params (inout db Db) (w sql Str) (w exp_aff U32)) (ret Bool)
  (body
    (let (1 r) (db_exec (inout db) sql))
    (match r
      ((ErrDbResult _) (return false))
      ((OkDbResult res)
        (let (w aff) (db_result_rows_affected (read res)))
        (db_result_free res)
        (let (w ok) (eq32 aff exp_aff))
        (return ok)))))

(fn exec_err (params (inout db Db) (w sql Str) (w exp ErrCode)) (ret Bool)
  (body
    (let (1 r) (db_exec (inout db) sql))
    (match r
      ((OkDbResult res) (db_result_free res) (return false))
      ((ErrDbResult e) (let (w eq) (err_code_eq e exp)) (return eq)))))

(fn main (params) (ret U32)
  (body
    (let (w argc) (cli_argc))
    (let (w aok) (ge32 argc 2))
    (if aok (then) (else (return 90)))
    (let (1 parg) (cli_arg 1))
    (match parg
      ((ErrBuf _) (return 91))
      ((OkBuf db_path)
        (let (1 wal_path) (buf_clone (read db_path)))
        (buf_push_str (inout wal_path) "-wal")
        (let (w _1) (fs_remove_buf (read db_path)))
        (let (w _2) (fs_remove_buf (read wal_path)))

        (let (1 dr) (db_open_buf (read db_path)))
        (match dr
          ((ErrDb _) (dbuf_free wal_path) (dbuf_free db_path) (return 92))
          ((OkDb db)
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
              ((ErrDbResult _) (assign q1_ok false))
              ((OkDbResult res)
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
              ((ErrDbResult _) (assign q2_ok false))
              ((OkDbResult res)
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
              ((ErrDbResult _) (assign q3_ok false))
              ((OkDbResult res)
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
          ((ErrDb _) (assign reopen_ok false))
          ((OkDb db2)
            (let (1 kvv2) (dbuf_new U8 16))
            (let (w kg2) (db_kv_get_str (inout db2) "cfg:mode" (inout kvv2)))
            (let (w kveq2) (buf_eq_str (read kvv2) "verified"))
            (dbuf_free kvv2)
            (let (1 qf1) (db_exec (inout db2) "SELECT score FROM users WHERE id = 2"))
            (var s2_ok Bool false)
            (match qf1
              ((ErrDbResult _) (assign s2_ok false))
              ((OkDbResult res)
                (let (w ov) (db_result_cell_u32 (read res) 0 0))
                (let (w v) (opt_u32_unwrap_or ov 0))
                (db_result_free res)
                (let (w v_ok) (eq32 v 99))
                (assign s2_ok v_ok)))
            (let (1 qf2) (db_exec (inout db2) "SELECT COUNT(*) FROM users"))
            (var cnt_ok Bool false)
            (match qf2
              ((ErrDbResult _) (assign cnt_ok false))
              ((OkDbResult res)
                (let (w oc) (db_result_cell_u32 (read res) 0 0))
                (let (w c) (opt_u32_unwrap_or oc 0))
                (db_result_free res)
                (let (w c_ok) (eq32 c 3))
                (assign cnt_ok c_ok)))
            (let (1 qf3) (db_exec (inout db2) "SELECT label FROM items WHERE id = 10"))
            (var it_ok Bool false)
            (match qf3
              ((ErrDbResult _) (assign it_ok false))
              ((OkDbResult res)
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
"$QTTC" build "$OUT_DIR/std_db_sql.qtt" -o "$OUT_DIR/std_db_sql.c"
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

echo "ALL $TOTAL TEST GROUPS PASSED!"
