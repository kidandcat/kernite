# Contributing to Kernite

Contributions, bug reports, and ideas are welcome! Kernite is an experimental, self-hosted language that compiles to strict ISO C99 with zero external runtime or third-party dependencies.

## Prerequisites

- An ISO C99 compiler (`cc`, `gcc`, `clang`, or `zig cc`)
- `bash` and standard POSIX tools (`cmp`, `diff`, `sha256sum` or `shasum`)
- `python3` (optional; used by the LSP and MCP test groups)

## Building and Running Tests

From the repository root, run the full three-stage self-hosting bootstrap and test suite:

```sh
./bootstrap.sh
```

This compiles `bootstrap/kernc.c` into `build/stage0`, compiles `selfhost/kernc.kn` twice (`stage1` and `stage2`), checks that `stage1.c == stage2.c == bootstrap/kernc.c` byte for byte, and runs all 104 test groups in `tests/run_tests.sh`.

To run only the test suite against an existing compiler binary:

```sh
./tests/run_tests.sh ./build/stage2
```

To run the test suite under AddressSanitizer and UndefinedBehaviorSanitizer:

```sh
CC_OPT_FLAGS="-O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer" ./tests/run_tests.sh ./build/stage2
```

To also run the opt-in live HTTPS test (requires network access):

```sh
KERNITE_LIVE=1 ./tests/run_tests.sh ./build/stage2
```

## Code Formatting

All `.kn` files under `selfhost/`, `std/`, `examples/`, and `tests/unit/` must follow the canonical formatter (`kernc fmt`):

```sh
# Check formatting
./build/stage2 fmt --check selfhost/*.kn std/*.kn examples/*.kn examples/embedded/*/*.kn examples/kgrep/*.kn tests/unit/*.kn benchmarks/*/*.kn

# Rewrite in place
./build/stage2 fmt -w path/to/file.kn
```

The test suite verifies canonical formatting automatically.

## Modifying the Compiler (`selfhost/*.kn`)

Whenever you change compiler code under `selfhost/`, the generated C99 output changes relative to the committed seed (`bootstrap/kernc.c`). Regenerate and verify the new fixed point before opening a pull request (see also [`bootstrap/README.md`](bootstrap/README.md)):

```sh
mkdir -p build/regen
cc -std=c99 -Wall -Werror -pedantic -O2 bootstrap/kernc.c -o build/regen/stage0
./build/regen/stage0 build selfhost/kernc.kn -o build/regen/new1.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new1.c -o build/regen/new1
./build/regen/new1 build selfhost/kernc.kn -o build/regen/new2.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new2.c -o build/regen/new2
./build/regen/new2 build selfhost/kernc.kn -o build/regen/new3.c
cmp build/regen/new2.c build/regen/new3.c   # must be bit-for-bit identical
cp build/regen/new2.c bootstrap/kernc.c
rm -rf build/regen
./bootstrap.sh
```

## Design Constraints

Please keep these invariants in mind when submitting changes:

1. **Zero external dependencies**: the compiler (`selfhost/`) and standard library (`std/`) are pure Kernite with no `extern` calls to third-party C libraries.
2. **Strict ISO C99**: emitted C must compile cleanly with `-std=c99 -Wall -Werror -pedantic` (and `-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -Werror`).
3. **Zero runtime for embedded programs**: programs that do not use `DynBuf`, `File`, `Socket`, or POSIX primitives must not pull in `malloc`, `free`, `<stdlib.h>`, `<stdio.h>`, or `_POSIX_C_SOURCE`.
4. **Memory safety**: all new runtime/stdlib features should pass under ASan+UBSan and leak checks with zero leaks.
5. **Documentation**: update `README.md`, `std/README.md`, or `AGENTS.md` when adding language features, primitives, or standard library modules.

## Pull Requests

1. Fork the repository and create a branch for your change.
2. Add unit tests (`tests/unit/*.kn`) or negative tests (`tests/fail/*.kn`) covering new behavior.
3. Run `./bootstrap.sh` and confirm all tests and formatting checks pass.
4. Keep commits focused and descriptive.

## License

By contributing to Kernite, you agree that your contributions will be licensed under the [MIT License](LICENSE).
