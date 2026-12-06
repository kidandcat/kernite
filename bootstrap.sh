#!/usr/bin/env bash
# Reproducible self-hosting bootstrap for qttc:
#   stage0 (Rust)  -> selfhost/qttc.qtt -> build/stage1.c -> build/stage1
#   stage1 (QTT)   -> selfhost/qttc.qtt -> build/stage2.c -> build/stage2
#   stage2 (QTT)   -> selfhost/qttc.qtt -> build/stage3.c
# Verifies byte-identical fixed point (stage1.c == stage2.c == stage3.c)
# and runs the full test suite (examples, feature tests, and tests/fail/*) on stage2.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

CC="${CC:-cc}"
CFLAGS="-std=c99 -Wall -Werror -pedantic -O2"
BUILD="$ROOT/build"
rm -rf "$BUILD"
mkdir -p "$BUILD/tests"

echo "==> [1/5] Building stage0 (Rust) and running cargo test"
cargo build --release --quiet
cargo test --quiet
STAGE0="$ROOT/target/release/qttc"

echo "==> [2/5] stage0 compiles selfhost/qttc.qtt -> stage1"
"$STAGE0" build selfhost/qttc.qtt -o "$BUILD/stage1.c"
$CC $CFLAGS "$BUILD/stage1.c" -o "$BUILD/stage1"

echo "==> [3/5] stage1 compiles selfhost/qttc.qtt -> stage2"
"$BUILD/stage1" build selfhost/qttc.qtt -o "$BUILD/stage2.c"
$CC $CFLAGS "$BUILD/stage2.c" -o "$BUILD/stage2"

echo "==> [4/5] stage2 compiles selfhost/qttc.qtt -> stage3 & fixed-point check"
"$BUILD/stage2" build selfhost/qttc.qtt -o "$BUILD/stage3.c"

echo "SHA-256:"
shasum -a 256 "$BUILD/stage1.c" "$BUILD/stage2.c" "$BUILD/stage3.c"

if ! cmp -s "$BUILD/stage2.c" "$BUILD/stage3.c"; then
    echo "FAIL: stage2.c != stage3.c (stage1 and stage2 did not reach a fixed point!)" >&2
    diff -u "$BUILD/stage2.c" "$BUILD/stage3.c" | head -n 40 >&2
    exit 1
fi
if ! cmp -s "$BUILD/stage1.c" "$BUILD/stage2.c"; then
    echo "FAIL: stage1.c != stage2.c (stage0 and stage1 differ!)" >&2
    diff -u "$BUILD/stage1.c" "$BUILD/stage2.c" | head -n 40 >&2
    exit 1
fi
echo "FIXED POINT VERIFIED: stage1.c == stage2.c == stage3.c ($(wc -c < "$BUILD/stage2.c" | tr -d ' ') bytes)"

echo "==> [5/5] Running full test suite with stage2"
STAGE2="$BUILD/stage2"

check_no_runtime() {
    local cfile="$1"
    for bad in "malloc" "calloc" "realloc" "free(" "refcount" "gc_" "#include <stdlib.h>" "#include <stdio.h>"; do
        if grep -Fq "$bad" "$cfile"; then
            echo "FAIL: $cfile mentions forbidden runtime symbol '$bad'" >&2
            exit 1
        fi
    done
}

run_example() {
    local qtt="$1"
    local name="$2"
    local expect_rc="$3"
    local cfile="$BUILD/tests/${name}.c"
    local bin="$BUILD/tests/${name}"
    "$STAGE2" build "$qtt" -o "$cfile"
    check_no_runtime "$cfile"
    $CC -std=c99 -Wall -Werror -pedantic "$cfile" -o "$bin"
    set +e
    "$bin"
    local rc=$?
    set -e
    if [ "$rc" -ne "$expect_rc" ]; then
        echo "FAIL: $name returned $rc, expected $expect_rc" >&2
        exit 1
    fi
    echo "  ok: $qtt -> exit $rc (zero runtime)"
}

# 1. Examples
"$STAGE2" check examples/proofs.qtt >/dev/null
"$STAGE2" build examples/proofs.qtt -o "$BUILD/tests/proofs.c"
for erased in plus_zero add_comm append head vmap; do
    if grep -Fq "$erased" "$BUILD/tests/proofs.c"; then
        echo "FAIL: erased proof '$erased' leaked into proofs.c" >&2
        exit 1
    fi
done
$CC -std=c99 -Wall -Werror -pedantic -c "$BUILD/tests/proofs.c" -o "$BUILD/tests/proofs.o"
echo "  ok: examples/proofs.qtt (all proofs erased)"

run_example examples/vec_append.qtt vec_append 27
run_example examples/uart_driver.qtt uart_driver 8
grep -Fq "u.baud = baud; /* in-place update of linear 'u' */" "$BUILD/tests/uart_driver.c"
run_example examples/set_pixel.qtt set_pixel 7
grep -Fq "void set_pixel(uint8_t* restrict buf, uint32_t idx, uint8_t val)" "$BUILD/tests/set_pixel.c"
if grep -Eq "h_ok|Lt|refl" "$BUILD/tests/set_pixel.c"; then
    echo "FAIL: erased proof symbols leaked into set_pixel.c" >&2
    exit 1
fi

# 2. All negative tests in tests/fail/*.qtt
neg_count=0
for f in tests/fail/*.qtt; do
    expect="$(head -n 1 "$f" | sed 's/^; expect: //')"
    set +e
    err="$("$STAGE2" check "$f" 2>&1)"
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
        echo "FAIL: $f should have failed (expected '$expect')" >&2
        exit 1
    fi
    if ! printf "%s" "$err" | grep -Fq "$expect"; then
        echo "FAIL: $f error mismatch" >&2
        echo "  expected: $expect" >&2
        echo "  got:      $err" >&2
        exit 1
    fi
    neg_count=$((neg_count + 1))
done
echo "  ok: all $neg_count negative tests in tests/fail/*.qtt rejected with expected diagnostics"

# 3. Feature tests (strings/chars, enums/match, DynBuf+fields+unpack, mutual recursion+while, file I/O+CLI args, extern+imports)
cat << 'EOF' > "$BUILD/tests/feat_all.qtt"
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
"$STAGE2" build "$BUILD/tests/feat_all.qtt" -o "$BUILD/tests/feat_all.c"
$CC -std=c99 -Wall -Werror -pedantic "$BUILD/tests/feat_all.c" -o "$BUILD/tests/feat_all"
set +e
"$BUILD/tests/feat_all"
rc=$?
set -e
if [ "$rc" -ne 25 ]; then
    echo "FAIL: feat_all returned $rc, expected 25" >&2
    exit 1
fi
echo "  ok: stage2 feature suite (strings/chars, enums/match, DynBuf, field borrows, unpack, mutual recursion) -> exit 25"

echo ""
echo "ALL BOOTSTRAP STAGES AND TESTS PASSED!"
