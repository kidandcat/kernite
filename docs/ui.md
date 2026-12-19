# Kernite UI Architecture (`std/ui` & `std/ui_sw`)

Kernite's UI stack follows a strict **1 Pure Kernite Core + Thin Swappable Backends** architecture:

```text
  +-------------------------------------------------------------+
  |                Application (.kn, e.g. demo.kn)              |
  |        Imports ONLY std/ui.kn (0 backend dependencies)      |
  +------------------------------+------------------------------+
                                 |
                                 v
  +-------------------------------------------------------------+
  |                std/ui.kn (Pure Kernite Core)                |
  |  - Deterministic 2-pass Flexbox (Row, Column, Stack)        |
  |  - Hit-testing & interaction state (hover, active, focus)   |
  |  - Widgets: box/panel, card, text, button, checkbox,        |
  |             progress, input, scroll, image, spacer, tabs,   |
  |             split/pane, toolbar, statusbar, list/table,     |
  |             badge, tooltip, interactive 2D CAD canvas       |
  |  - 0 external deps, 0 <stdio.h>, 0 POSIX, 0 GC/RC, 0 leaks  |
  +---------------+---------------------------------------------+
                  |                             ^
          DrawCmd | (flat DynBuf + text_pool)   | UiEvent (normalized)
                  v                             |
  +-------------------------------------------------------------+
  |                  Thin Swappable Backends                    |
  |  1. std/ui_sw.kn          Pure Kernite software rasterizer  |
  |                           (RGBA8888, RGB565 SPI, PPM/PNG)   |
  |  2. examples/ui_demo/     Isolated ~320-line C99 Sokol      |
  |                           Metal adapter (macOS interactive) |
  |  3. Future native .kn     Metal / Win32 / Vulkan / WASM     |
  |                           backends (drop-in replacement)    |
  +-------------------------------------------------------------+
```

Applications import **`std/ui.kn`** exclusively. Replacing Sokol with a future native Kernite backend (Metal, Win32, Vulkan, or WebAssembly/WebGPU) requires swapping **only** the thin backend adapter—zero changes to `std/ui.kn` and zero changes to any application.

---

## 1. Frame Lifecycle

Every backend drives the UI core through the same deterministic loop:

1. **Initialize once:** `(let (1 ctx) (ui_new width height))` (logical pixels).
2. **Forward OS/hardware input:** convert platform events into `UiEvent` values and call `(ui_push_event (inout ctx) evt)`.
3. **Build & solve a frame:**
   - Call `(ui_begin_frame (inout ctx))`.
   - Emit containers (`ui_begin_row`, `ui_begin_column`, `ui_begin_stack`, `ui_begin_box`, `ui_begin_panel`, `ui_begin_card`, `ui_begin_scroll` ... `ui_end`) and widgets (`ui_text`, `ui_button`, `ui_checkbox`, `ui_progress`, `ui_input`, `ui_image`, `ui_spacer`).
   - Call `(ui_end_frame (inout ctx))`.
     - **Pass 1 (Measure, bottom-up):** computes intrinsic `meas_w` / `meas_h` in reverse arena order (non-recursive).
     - **Pass 2 (Arrange, top-down):** resolves `UiSizeFixed`, `UiSizeFit`, `UiSizeGrow` (with exact integer remainder assignment), `padding`, `gap`, `align`, `justify`, `Stack` overlays, and `Scroll` clamping.
     - **Pass 3 (Paint & Hit-test, non-recursive DFS):** populates clipped `hit_entries` in z-order and appends flat `DrawCmd` commands + `text_pool` bytes.
4. **Render:** iterate `0 .. ui_cmd_count(ctx)` (or pass `(read ctx)` to `ui_sw_render`).
5. **Cleanup:** `(ui_free ctx)` deterministically frees every buffer (verified 0 leaks).

---

## 2. The `DrawCmd` Output Contract

`UiContext` exposes a flat, POD command buffer `(read (field ctx cmds))` (`(DynBuf DrawCmd)`) and a contiguous byte buffer `(read (field ctx text_pool))` (`(DynBuf U8)`), or via the accessor functions `ui_cmd_count`, `ui_cmd_get`, `ui_text_pool_len`, `ui_text_pool_get`.

### Coordinate System & Color Format

- **Coordinates:** Top-left origin `(0, 0)`, right-handed `+X` right, `+Y` down, in **logical pixels** (`I32`). High-DPI backends (e.g., Retina Metal) scale scissor rectangles and vertex transforms by the display scale factor.
- **Colors:** Packed `U32` in **`0xRRGGBBAA`** format:
  - `R = (color >> 24) & 0xFF`
  - `G = (color >> 16) & 0xFF`
  - `B = (color >>  8) & 0xFF`
  - `A =  color        & 0xFF`
  - Alpha `0` is fully transparent (may be skipped); `255` is fully opaque. Standard source-over blending: `out = src * a + dst * (1 - a)`.

### `DrawCmdKind` Tag Values (Stable C99 ABI)

| Tag (`U32`) | Kernite Variant | C99 Enum Constant | Semantics |
|---:|---|---|---|
| `0` | `DrawCmdRect` | `DrawCmdKind_DrawCmdRect` | Filled rectangle `(x, y, width, height)`, fill `color`, corner `radius` (px). |
| `1` | `DrawCmdBorder` | `DrawCmdKind_DrawCmdBorder` | Stroked inset rectangle outline `(x, y, width, height)`, stroke `color`, corner `radius` (px), stroke width `thickness` (px). |
| `2` | `DrawCmdText` | `DrawCmdKind_DrawCmdText` | Text span `text_pool[data_off .. data_off + data_len]` drawn at top-left `(x, y)` in `color` with `thickness = font_size` (px). |
| `3` | `DrawCmdClipPush` | `DrawCmdKind_DrawCmdClipPush` | Intersect `(x, y, width, height)` with the top of the backend clip stack and push the intersection as the active scissor rect. |
| `4` | `DrawCmdClipPop` | `DrawCmdKind_DrawCmdClipPop` | Pop the top scissor rect from the backend clip stack (always paired 1:1 with `DrawCmdClipPush`). |
| `5` | `DrawCmdImage` | `DrawCmdKind_DrawCmdImage` | Textured quad `(x, y, width, height)` tinted by `color`, with backend texture handle `image_id = data_off` and `flags = data_len`. |
| `6` | `DrawCmdLine` | `DrawCmdKind_DrawCmdLine` | Thick 2D line segment from `(x, y)` to `(width, height)` with stroke `color` and `thickness` (px, >= 1, round caps). |
| `7` | `DrawCmdFillCircle` | `DrawCmdKind_DrawCmdFillCircle` | Filled circle centered at `(x, y)` with `radius` (px) and fill `color`. |
| `8` | `DrawCmdCircle` | `DrawCmdKind_DrawCmdCircle` | Stroked circle outline centered at `(x, y)` with outer `radius` (px), stroke `thickness` (px), and `color`. |

### `DrawCmd` Struct Layout

```lisp
(struct DrawCmd
  (kind DrawCmdKind) ; 0..8 (C99: cmd.kind.tag)
  (x I32)            ; left coordinate in logical px
  (y I32)            ; top coordinate in logical px
  (width I32)        ; width in logical px (>= 0)
  (height I32)       ; height in logical px (>= 0)
  (color U32)        ; 0xRRGGBBAA
  (radius U32)       ; corner radius in logical px (Rect / Border)
  (thickness U32)    ; stroke width in px (Border) or font_size in px (Text)
  (data_off U32)     ; byte offset in text_pool (Text) or image_id (Image)
  (data_len U32))    ; byte length in text_pool (Text) or image flags (Image)
```

### Text Metrics Agreement

Layout (`std/ui.kn`), software rasterization (`std/ui_sw.kn`), and GPU adapters agree on monospace cell sizing via `ui_font_scale(font_size)`:

- `scale = (font_size <= 8) ? 1 : (font_size + 7) / 8`
- `cell_width = cell_height = scale * 8` logical pixels.
- Backends using a proportional/TTF font in the future can either map `DrawCmdText` into `(x, y, width, height)` or supply a custom text-measurement hook while keeping the exact same `DrawCmd` stream.

### Clipping Rules

Backends **must** maintain a clip rectangle stack initialized to `(0, 0, viewport_w, viewport_h)`:

1. On `DrawCmdClipPush(x, y, w, h)`: push `intersect(stack.top, rect(x, y, w, h))`.
2. On `DrawCmdClipPop`: pop the top entry (never popping the root viewport rect).
3. If the active clip rect has `width <= 0` or `height <= 0`, subsequent draw commands must emit no pixels until a wider clip is restored.

---

## 3. The `UiEvent` Input Contract

Backends translate native OS/touch/hardware inputs into flat `UiEvent` structs and pass them to `ui_push_event`.

### `UiEventKind` Tag Values (Stable C99 ABI)

| Tag (`U32`) | Kernite Variant | Constructor | Payload Fields |
|---:|---|---|---|
| `0` | `UiEvtNone` | `ui_event_none` | *(ignored)* |
| `1` | `UiEvtPointerMove` | `ui_event_pointer_move(x, y)` | `x, y`: logical pointer/touch coords |
| `2` | `UiEvtPointerDown` | `ui_event_pointer_down(x, y, button)` | `x, y`, `button` (`0`=left/touch, `1`=right, `2`=middle) |
| `3` | `UiEvtPointerUp` | `ui_event_pointer_up(x, y, button)` | `x, y`, `button` |
| `4` | `UiEvtScroll` | `ui_event_scroll(x, y, dx, dy)` | `x, y`: pointer pos; `dx, dy`: scroll delta in **logical pixels** (**positive `dy` scrolls content down**) |
| `5` | `UiEvtKeyDown` | `ui_event_key_down(key, mods)` | `key` (`UI_KEY_*`), `mods` bitmask |
| `6` | `UiEvtKeyUp` | `ui_event_key_up(key, mods)` | `key` (`UI_KEY_*`), `mods` bitmask |
| `7` | `UiEvtText` | `ui_event_text(codepoint)` | `codepoint`: Unicode scalar value (`U32`) |
| `8` | `UiEvtResize` | `ui_event_resize(width, height)` | `x = width`, `y = height` in logical px |
| `9` | `UiEvtTouchDown` | `ui_event_touch_down(pointer_id, x, y, pressure)` | `pointer_id`, `x, y`, `pressure` (`F32`); tracked in `UiContext.touches` (`UiTouchPoint`) |
| `10` | `UiEvtTouchMove` | `ui_event_touch_move(pointer_id, x, y, pressure)` | `pointer_id`, `x, y`, `pressure` (`F32`) |
| `11` | `UiEvtTouchUp` | `ui_event_touch_up(pointer_id, x, y)` | `pointer_id`, `x, y`; primary touch (index 0) triggers click/release |
| `12` | `UiEvtTouchCancel` | `ui_event_touch_cancel(pointer_id, x, y)` | `pointer_id`, `x, y`; removes touch and cancels active state without clicking |

### Mobile Multitouch, Safe Area & DPI Scale

- `UiEvent` appends `pointer_id: U32` and `pressure: F32` (default `0` and `0.0` for mouse/key/text/resize events).
- `UiTouchPoint` stores `(pointer_id, x, y, start_x, start_y, pressure, hit_id)` for every active finger; query with `ui_touch_count`, `ui_touch_get`, and `ui_touch_find`.
- `UiContext` exposes `safe_area: UiEdge` (`ui_set_safe_area`, `ui_safe_area`) and `dpi_scale: F32` (`ui_set_dpi_scale`, `ui_dpi_scale`, defaulting non-positive/NaN values to `1.0`).
- Removing the primary touch (index `0`) promotes any remaining touch (`1 -> 0`) without triggering a spurious click because `pointer_down` resets to `false`.

### Normalized Key Codes & Modifiers

- **Keys (`UI_KEY_*`):** `NONE = 0`, `BACKSPACE = 8`, `TAB = 9`, `ENTER = 13`, `ESCAPE = 27`, `SPACE = 32`, `DELETE = 127`, `LEFT = 256`, `RIGHT = 257`, `UP = 258`, `DOWN = 259`, `HOME = 260`, `END = 261`.
- **Modifiers (`UI_MOD_*`):** `SHIFT = 1`, `CTRL = 2`, `ALT = 4`, `SUPER = 8`.

---

## 4. Built-in Backends & Migration Path

### A. Pure Kernite Software Rasterizer (`std/ui_sw.kn`)

Designed for **embedded displays (ESP32, STM32, RP2040)** and **headless pixel-level testing**:

- Consumes `DrawCmd` directly with real clip-stack intersection, rounded-rectangle fill & border rasterization, alpha blending, and a built-in 8×8 ASCII 32..126 bitmap font.
- Outputs `RGBA8888` (`UiFramebuffer`) and converts directly to **`RGB565`** (`ui_sw_fb_to_rgb565_be` for SPI ST7789/ILI9341 displays, `ui_sw_fb_to_rgb565_le` for DMA/memory-mapped LCDs, and `ui_sw_fb_to_rgb565_u16`).
- Exports test/debug images in pure Kernite with 0 external deps: `ui_sw_encode_ppm` (binary `P6`) and `ui_sw_encode_png` (RFC 2083 8-bit RGBA PNG using `std/deflate.kn`).

### B. Isolated Sokol Metal Adapter (`examples/ui_demo/`)

A ~320-line C99 adapter (`examples/ui_demo/sokol_ui_adapter.c`) over vendored zlib-licensed `sokol_app` + `sokol_gfx` headers:

- Compiles `examples/ui_demo/demo.kn` with `kernc build` and links a native macOS Metal arm64/x86_64 interactive app via `make -C examples/ui_demo`.
- Batches all `DrawCmd`s into a single transient vertex buffer per frame with hardware `sg_apply_scissor_rect` clipping and Retina DPI scaling.

### C. Replacing Sokol with Future Native Kernite Backends

To add a native backend (e.g., `std/ui_metal.kn`, `std/ui_win32.kn`, `std/ui_vulkan.kn`, or `std/ui_wasm.kn`):

1. Create a window / surface and convert its OS input events into `UiEvent` calls to `ui_push_event`.
2. Call the application's frame function (which calls `ui_begin_frame` ... `ui_end_frame`).
3. Loop over `0 .. ui_cmd_count(ctx)` and handle the 6 `DrawCmdKind` variants using your graphics API's quad batcher and scissor stack.
4. No application code or `std/ui.kn` code needs to change.
