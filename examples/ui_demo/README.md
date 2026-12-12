# Kernite `std/ui` Interactive Demo (macOS Metal via Sokol)

Demonstrates Kernite's **1 Pure Kernite Core + Thin Swappable Backend** UI architecture:

- **`demo.kn`**: 100% pure Kernite UI application importing **only** `std/ui.kn` and `std/str.kn` (zero backend knowledge, zero `extern`). Showcases `Row`/`Column`/`Stack` Flexbox layout, dark/light theming, buttons, click counter, progress bar, checkboxes, interactive text input, overlay badge, and a clipped mouse-wheel scrollable list.
- **`sokol_ui_adapter.c`** (~320 lines strict C99): isolated adapter translating `sapp_event` → `UiEvent` and `DrawCmd` → batched `sokol_gfx` Metal quads + hardware scissor clipping.
- **`sokol_impl.m`**: 8-line Objective-C compilation unit for `SOKOL_IMPL` + `SOKOL_METAL`.
- **`vendor/`**: minimal vendored `sokol_app.h`, `sokol_gfx.h`, `sokol_glue.h`, `sokol_log.h`, and `LICENSE` (zlib/libpng license).

## Build & Run (macOS)

From the repository root (after `./bootstrap.sh`):

```sh
make -C examples/ui_demo          # builds ../../build/ui_demo
make -C examples/ui_demo run      # launches the Metal window
make -C examples/ui_demo check    # runs kernc check + fmt --check on demo.kn
make -C examples/ui_demo clean
```

See [`docs/ui.md`](../../docs/ui.md) for the full `DrawCmd` + `UiEvent` contract and how to swap Sokol for native Kernite backends (Metal, Win32, Vulkan, WASM) or `std/ui_sw.kn` (Embedded SPI RGB565).
