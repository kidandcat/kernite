#!/usr/bin/env bash
# Reproducible self-hosting bootstrap for qttc from committed C99 seed:
#   bootstrap/qttc.c         -> build/stage0
#   stage0 + selfhost/*.qtt  -> build/stage1.c -> build/stage1
#   stage1 + selfhost/*.qtt  -> build/stage2.c -> build/stage2
# Verifies byte-identical fixed point (stage1.c == stage2.c == bootstrap/qttc.c)
# and runs the full test suite (tests/run_tests.sh) on stage2.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

CC="${CC:-cc}"
CFLAGS="-std=c99 -Wall -Werror -pedantic -O2"
SEED="$ROOT/bootstrap/qttc.c"
BUILD="$ROOT/build"

if [ ! -f "$SEED" ]; then
    echo "FAIL: missing bootstrap seed $SEED" >&2
    exit 1
fi

sha256_files() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$@"
    else
        shasum -a 256 "$@"
    fi
}

rm -rf "$BUILD"
mkdir -p "$BUILD"

echo "==> [1/4] Building stage0 from C99 seed (bootstrap/qttc.c)"
$CC $CFLAGS "$SEED" -o "$BUILD/stage0"

echo "==> [2/4] stage0 compiles selfhost/qttc.qtt -> stage1"
"$BUILD/stage0" build selfhost/qttc.qtt -o "$BUILD/stage1.c"
$CC $CFLAGS "$BUILD/stage1.c" -o "$BUILD/stage1"

echo "==> [3/4] stage1 compiles selfhost/qttc.qtt -> stage2 & fixed-point check"
"$BUILD/stage1" build selfhost/qttc.qtt -o "$BUILD/stage2.c"
$CC $CFLAGS "$BUILD/stage2.c" -o "$BUILD/stage2"

echo "SHA-256:"
sha256_files "$SEED" "$BUILD/stage1.c" "$BUILD/stage2.c"

if ! cmp -s "$BUILD/stage1.c" "$BUILD/stage2.c"; then
    echo "FAIL: stage1.c != stage2.c (stage0 and stage1 did not reach a fixed point!)" >&2
    diff -u "$BUILD/stage1.c" "$BUILD/stage2.c" | head -n 40 >&2
    exit 1
fi
if ! cmp -s "$BUILD/stage2.c" "$SEED"; then
    echo "FAIL: stage2.c != bootstrap/qttc.c (selfhost/ differs from committed seed!)" >&2
    diff -u "$SEED" "$BUILD/stage2.c" | head -n 40 >&2
    exit 1
fi
echo "FIXED POINT VERIFIED: stage1.c == stage2.c == bootstrap/qttc.c ($(wc -c < "$BUILD/stage2.c" | tr -d ' ') bytes)"

echo "==> [4/4] Running full test suite with stage2"
"$ROOT/tests/run_tests.sh" "$BUILD/stage2"

echo ""
echo "ALL BOOTSTRAP STAGES AND TESTS PASSED!"
