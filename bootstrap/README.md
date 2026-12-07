# C99 bootstrap seed (`bootstrap/qttc.c`)

`bootstrap/qttc.c` is the fixed-point C99 output of the self-hosted compiler itself (`selfhost/qttc.qtt`).
It lets you build `stage0` directly with any ISO C99 compiler (`cc`, `gcc`, `clang`, `zig cc`), without depending on Rust or any other prior compiler.

## Bootstrap verification

The [`../bootstrap.sh`](../bootstrap.sh) script runs the full cycle:

1. Compiles `bootstrap/qttc.c` with `$CC -std=c99 -Wall -Werror -pedantic -O2` → `build/stage0`.
2. `build/stage0` compiles `selfhost/qttc.qtt` → `build/stage1.c` → `build/stage1`.
3. `build/stage1` compiles `selfhost/qttc.qtt` → `build/stage2.c` → `build/stage2`.
4. Checks bit-for-bit equality: `stage1.c == stage2.c == bootstrap/qttc.c`.
5. Runs the whole test suite in [`../tests/run_tests.sh`](../tests/run_tests.sh) using `build/stage2`.

## Regenerating `bootstrap/qttc.c` after changing `selfhost/*.qtt`

When you change the compiler in `selfhost/*.qtt`, the new output will differ from the previous seed until a 2-stage transition completes and the new fixed point is reached:

```sh
mkdir -p build/regen

# 1. Build stage0 from the current seed
cc -std=c99 -Wall -Werror -pedantic -O2 bootstrap/qttc.c -o build/regen/stage0

# 2. First generation with the previous compiler
./build/regen/stage0 build selfhost/qttc.qtt -o build/regen/new1.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new1.c -o build/regen/new1

# 3. Second and third generation (fixed point of the new compiler)
./build/regen/new1 build selfhost/qttc.qtt -o build/regen/new2.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new2.c -o build/regen/new2
./build/regen/new2 build selfhost/qttc.qtt -o build/regen/new3.c

# 4. Check that the new compiler reaches a bit-for-bit fixed point
cmp build/regen/new2.c build/regen/new3.c

# 5. Update the seed and validate the full bootstrap + tests
cp build/regen/new2.c bootstrap/qttc.c
rm -rf build/regen
./bootstrap.sh
```
