# Kernite Unified CLI (`kern`) & Go-Style Dependency Manager

Kernite ships as a single self-hosted binary (`build/stage2`) exposed through two symlinks:

- **`build/kern`** — unified developer CLI (compiler, runner, test runner, formatter, LSP, code generator, and module/dependency manager).
- **`build/kernc`** — backward-compatible compiler interface (`build` and `test` default to emitting C99 source, while all new `kern` subcommands also work).

---

## Subcommands

### Build, Run, Check, Test & Format

| Command | Description |
|---|---|
| `kern build [--json] [--emit-c] [--emit-lib] [--entry <sym>] [--target <os>-<arch>] [--fast-math] [--no-warn-indent] [-Werror] [file.kn] [-o out]` | Compiles `file.kn` (defaults to `main.kn`) to a native binary or shared library (`--emit-lib`, default entry `kn_app_main`, `-fPIC -shared`) via `${CC:-cc}` or auto-discovered Android NDK / Xcode iOS SDK clang, linking `-lm` and (except on Android, where Bionic provides pthreads in `libc`) `-lpthread`. Use `--emit-c` or `-o file.c` to emit C99 directly. |
| `kern emit-c [--json] [--emit-lib] [--entry <sym>] [--no-warn-indent] [-Werror] [file.kn] [-o out.c]` | Alias for `kern build --emit-c` (always emits ISO C99 source; `--target` applies only to native compilation/linking). |
| `kern run [--fast-math] [--no-warn-indent] [-Werror] [file.kn] [-- args...]` | Compiles `file.kn` (defaults to `main.kn` when omitted or `.`) into a temporary binary, executes it with forwarded `args...`, and cleans up temporary files. |
| `kern check [--json] [--no-warn-indent] [-Werror] [file.kn]` | Type, linearity, borrow, constant-time, proof, and misleading-indentation (`W0001`) checks `file.kn` (defaults to `main.kn`). `--no-warn-indent` suppresses `W0001`; `-Werror` / `--werror` turns warnings into errors. |
| `kern test [--emit-c] [--fast-math] [--no-warn-indent] [-Werror] [file.kn...] [-o runner.c]` | Compiles and runs top-level `(fn test_* (params) (ret Bool))` functions. Without file arguments (or with `./...`), recursively discovers all `*_test.kn` files. Use `--emit-c` or `-o runner.c` to emit the C99 test runner. |
| `kern fmt [--check \| -w] <file.kn>...` | Formats Kernite files into canonical layout (`--check` exits 1 if unformatted, `-w` rewrites in place). |
| `kern version` | Prints the toolchain version (`kern 0.13.0`). |
| `kern help` | Prints command reference. |

### Inspection & IDE

| Command | Description |
|---|---|
| `kern sig <file.kn> [name-prefix]` | Prints declarations with parameter modes (bodies omitted). |
| `kern doc <file.kn> [name-prefix]` | Prints doc comments and signatures. |
| `kern explain <CODE\|all>` | Explains a diagnostic error/warning code (`E0001`..`E0901`, `W0001`, `W0002`). |
| `kern lsp` | Starts the Language Server Protocol server over `stdin`/`stdout`. |

### Modules & Dependencies (Go-style)

| Command | Description |
|---|---|
| `kern mod init <module>` | Creates `kern.mod` in the current directory for `<module>`. |
| `kern get <repo>[@<version>]` | Fetches a dependency from any Git repository (GitHub, GitLab, Gitea, arbitrary HTTPS/SSH/Git/`file://` URLs or local Git paths), resolves SemVer tags (`v1.2.3`), `@latest`, or commit SHAs into deterministic pseudo-versions (`v0.0.0-YYYYMMDDHHMMSS-12hex`), verifies/records its SHA-256 tree hash in `kern.sum`, and updates `kern.mod`. |
| `kern mod tidy` | Scans project `.kn` files for imports, removes unused `require` entries, resolves transitive dependencies (Minimal Version Selection), and synchronizes `kern.sum`. |
| `kern mod verify` | Recomputes the deterministic SHA-256 tree hash of every cached dependency and verifies it against `kern.sum`. Fails immediately on tampering or missing entries. |
| `kern mod graph` | Prints the module requirement graph (`<parent> <dep>@<ver>` edges, including transitive dependencies). |
| `kern list [-m [all]]` | Lists the current module and required/replaced dependencies (`-m` prints only the current module; `-m all` or no flags prints all). |

### Explicit Code Generation (`kern generate`)

| Command | Description |
|---|---|
| `kern generate [-n\|--dry-run] [path...]` | Scans specified files/directories (or `.` by default) for top-level `; kern:generate <cmd> <args...>` comments and runs each generator directly via `execvp` (no implicit shell) in the `.kn` file's directory. Supports `$KERNFILE` and `$KERN` variable tokens. |

> **Security invariant:** `kern generate` **only** executes when explicitly invoked by the developer. `kern get`, `kern mod tidy`, `kern mod verify`, `kern check`, and `kern build` **never** run `; kern:generate` directives or any other code from dependencies.

---

## Manifest & Lockfile Formats

### `kern.mod`

```text
module example.com/myapp

kern 0.13

traps = allow

require (
	example.com/corelib v0.1.0
	github.com/user/mathlib v1.2.0
)

replace github.com/user/mathlib => ../local-mathlib
```

- `module <path>`: canonical module import path.
- `kern <major.minor>`: Kernite toolchain version.
- `traps = allow | warn | deny` (optional, default `allow`; preserved by `kern mod tidy`): local package trap policy with `allow_alloc` semantics (non-transitive to avoid function coloring; applies only to files belonging to the root `kern.mod`, excluding `std/` and external dependencies; `test_*` functions are auto-exempt in `kern test`). `warn` emits `W0002` (promoted under `-Werror`); `deny` emits `E0505`. Escape audited internal invariants with `(allow_traps "reason")` (clause or lexical block, visible in `--bce-report`), validate external inputs with `if lt32` + `Opt`/`Res` / `dbuf_pop_opt`, and mark audited C FFI calls with `(trusted_no_trap)`. Explicit `(no_trap)` and `(no_trap allow_alloc)` remain 100% transitive and reject any callee using `(allow_traps)`.
- `require` (single-line or `require ( ... )` block): direct and transitive module requirements with SemVer tags (`vX.Y.Z`) or commit pseudo-versions (`v0.0.0-YYYYMMDDHHMMSS-<12hex>`).
- `replace` (single-line or `replace ( ... )` block): optional local filesystem override (`=> ../path`) for local development without modifying `kern.sum`.
- `c_source <os> <rel-path...>`, `c_framework <os> <name...>`, `c_lib <os> <name...>`: declarative native build directives. Valid `<os>` selectors are `darwin`, `linux`, `windows`, `android`, `ios`, and `all`.
- Comments starting with `//`, `;`, or `#` are ignored.

---

## Cross-Compilation & Shared Libraries

### `--target <os>-<arch>` (also `--target=<os>-<arch>`)

- Valid `<os>` values: `android`, `ios`, `darwin`, `linux`, `windows`.
- Valid `<arch>` values: `arm64` (alias `aarch64`), `x86_64` (alias `amd64`), and `armv7` (`ios-armv7` and `darwin-armv7` are rejected).
- `--target` applies only to native compilation and linking (it is a no-op for `kern emit-c`, `kern build --emit-c`, `-o *.c`, and `kernc build`).
- **Android** (when `CC` is unset): auto-discovers `<triple><api>-clang` from `$ANDROID_NDK_HOME`, `$ANDROID_NDK_ROOT`, `$ANDROID_HOME`, `$ANDROID_SDK_ROOT`, or platform defaults (`~/Library/Android/sdk`, `/opt/homebrew/share/android-ndk`, `~/Android/Sdk`) using `ANDROID_API` (default `26`), enables `-fPIC`, keeps `-lm` when `<math.h>` is included, and omits `-lpthread` (Bionic integrates pthreads in `libc`).
- **iOS** (when `CC` is unset): resolves `clang` and sysroot via `xcrun -sdk iphoneos` (`ios-arm64`) or `xcrun -sdk iphonesimulator` (`ios-x86_64`), forwards `-arch`, `-isysroot`, and `-miphoneos-version-min` / `-mios-simulator-version-min` using `IPHONEOS_DEPLOYMENT_TARGET` (default `15.0`), and links `c_framework ios ...` entries. When `CC` is set explicitly, `SDKROOT` is forwarded if present.
- **Linux / Windows**: cross-compiling requires setting `CC` explicitly.
- Content-addressed `.o` cache keys for `c_source` include `target_os`, `target_arch`, `use_pic`, `arch_flag`, `sdk_path`, and `min_ver_flag`.

### `--emit-lib` & `--entry <sym>` (also `--entry=<sym>`)

- `--emit-lib` compiles with `-fPIC -shared`. Default output names are `lib<name>.dylib` on `darwin`/`ios` and `lib<name>.so` elsewhere.
- Default exported entry symbol under `--emit-lib` is `kn_app_main`; override with `--entry <sym>` (or `--entry main` to emit standard `main`). Pure library files without `(fn main ...)` emit no synthetic entry point.
- `--entry` validates `[A-Za-z_][A-Za-z0-9_]*`, rejects C99/C11 keywords (e.g., `int`, `return`, `void`), and rejects collisions (`E0202`) against `extern` declarations.

```sh
# Android arm64 shared library using auto-discovered NDK
kern build --target android-arm64 --emit-lib app.kn -o libapp.so

# iOS arm64 shared library with custom entry symbol
kern build --target ios-arm64 --emit-lib --entry=ios_app_main app.kn

# Emit ISO C99 with custom entry symbol (for external build systems)
kern emit-c --emit-lib --entry android_main app.kn -o app.c
```

### `kern.sum`

```text
example.com/corelib v0.1.0 h1:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
github.com/user/mathlib v1.2.0 h1:18f4ecf3cfe87cda973cc19f724527e9bf9bdb6c565bd937b551508d6ef3d25c
```

Each line records `<module> <version> h1:<64-lowercase-hex-sha256>`, sorted lexicographically.

The `h1:` tree hash is computed deterministically over all regular files in the module directory (excluding `.git`):

1. Reject any symlink or special file inside the module tree.
2. Sort all relative POSIX paths lexicographically.
3. For each file, compute `<sha256-hex(bytes)>  <relative-path>\n`.
4. Hash the concatenated manifest with SHA-256 and prefix with `h1:`.

---

## Module Cache & Compiler Import Resolution

Cached modules live in:

1. `$KERNPATH/pkg/mod/<module>@<version>` (if `KERNPATH` is set), or
2. `$HOME/.kern/pkg/mod/<module>@<version>` (default).

When compiling any `.kn` file (`kern build`, `kern run`, `kern check`, `kern test`, `kernc build`, `kern lsp`):

1. Relative imports (`(import "helper.kn")`) and CWD-relative imports (`(import "std/str.kn")`) resolve first as before.
2. Otherwise, the compiler locates the enclosing `kern.mod` (walking parent directories) and resolves `(import "<module>")` or `(import "<module>/sub/file.kn")` using longest-prefix matching across the current module, `replace` entries, and `require` entries in the module cache.
3. For module root or extensionless imports (e.g. `(import "example.com/mathlib")`), the compiler checks `lib.kn`, `<last-segment>.kn`, and `mod.kn` in order.
4. **Build-time integrity verification:** before reading any file from a cached `require` entry, if `kern.sum` contains a checksum for that `<module>@<version>`, the compiler recomputes the tree hash and aborts compilation with `SECURITY ERROR: checksum mismatch` if the cache was modified.

---

## Security Model (Zero Code Execution by Design)

- **No install/build hooks or scripts:** `kern get` clones into a temporary bare repository with `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `core.symlinks=false`, and `core.autocrlf=false`, never runs `git checkout` or submodules, validates every path in `git ls-tree -r` (refusing symlinks `120000`, `..` traversal, and `.git` paths), extracts blobs directly with `git cat-file blob`, verifies SHA-256 against `kern.sum`, and copies verified sources into the module cache.
- **No implicit shell:** all subprocesses (`git`, `$CC`, generators) are launched via POSIX `fork()` + `execvp()` with explicit `argv` vectors — never via `/bin/sh -c`.
- **Tamper-evident cache:** both `kern mod verify` and `kern build` / `kern check` / `kern run` verify cached dependencies against `kern.sum`.
