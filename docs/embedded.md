# Kernite on Microcontrollers (Embedded & Freestanding)

Kernite compiles directly to strict, warning-free **C99** with **zero runtime library, zero GC, and zero reference counting**, making it a natural fit for bare-metal and RTOS microcontrollers (ESP32, RP2040, STM32, RISC-V).

## 1. Freestanding C99 Contract

`kern build --emit-c <file.kn> -o <out.c>` emits headers strictly on demand:

| Kernite features used | C99 headers emitted | Heap / POSIX |
|---|---|---|
| Pure scalars, `struct`/`enum`, `linear` handles, `(Array N T)` | `<stdint.h>`, `<stdbool.h>` only | **0 heap, 0 `<stdlib.h>`, 0 `<stdio.h>`, 0 POSIX** |
| + `DynBuf`, `std/ui`, `std/ui_sw`, `std/str`, `std/sha512`, `std/aes`, `std/curve25519` | `<stdint.h>`, `<stdbool.h>`, `<stdlib.h>` (+ `<stddef.h>` for `Secret`/CT) | Standard `malloc`/`realloc`/`free` (newlib / ESP-IDF / Pico SDK), **0 `<stdio.h>`, 0 POSIX** |
| + `File` / `Socket` / `thread_spawn` / OS primitives | Host `<stdio.h>` / POSIX headers | Hosted OS targets only |

### Customizing `KN_TRAP()`

Bounds/allocation/overflow traps call `KN_TRAP()`, which defaults to `abort()`. Any firmware host can override it before including or compiling the generated C99 file (**note: any custom `KN_TRAP()` override must be `noreturn`** — halt, reset, or `abort()` — because generated checks assume execution never falls through past `KN_TRAP()`):

```c
/* ESP-IDF example */
#define KN_TRAP() do { ESP_LOGE("kernite", "KN_TRAP triggered"); abort(); } while (0)
#include "tdisplay_ui_kn.c"
```

```sh
# Freestanding command-line override (zero <stdlib.h>)
arm-none-eabi-gcc -mcpu=cortex-m0plus -mthumb -std=c99 -ffreestanding -nostdlib \
  -D'KN_TRAP()=for(;;){}' -O2 -Wall -Wextra -Wconversion -Wsign-conversion -Werror \
  -c rp2040_app_kn.c -o rp2040_app_kn.o
```

### Integrating with Firmware Entry Points

Omit `(fn main ...)` from your embedded `.kn` module so `kern build --emit-c` emits a pure C99 library file without a colliding `main()`. Then either:

1. `#include "app_kn.c"` directly inside your thin C host (`app_main.c` in ESP-IDF, `main.c` in Pico SDK), or
2. Compile `app_kn.c` as its own pure C99 translation unit and call its functions through an `extern "C"` header from C++ hosts (Arduino / PlatformIO).

---

## 2. Example 1: ESP32 LilyGO T-Display (`examples/embedded/esp32_tdisplay/`)

A live graphical UI rendered in **100% pure Kernite** via [`std/ui.kn`](../std/ui.kn) and [`std/ui_sw.kn`](../std/ui_sw.kn) (`ui_sw_fb_to_rgb565_be`), streamed over 40 MHz SPI DMA to the onboard **ST7789V 240×135 IPS TFT**.

- **Pure Kernite core (`tdisplay_ui.kn`):**
  - Owns `UiContext`, `UiFramebuffer` (240×135 RGBA8888), and `rgb565` (`(DynBuf U8)`, 64,800 B) inside a single linear `TDisplayApp` struct reused across frames (**0 leaked bytes per frame**).
  - Renders a live Flexbox dashboard (`Kernite 0.10` header, `LIVE`/`HOLD` & `ESP32` badges, animated progress bar, live FPS/frame/RAM/button telemetry, and a 2D vector radar canvas) and converts each frame to big-endian RGB565.
- **Thin ESP-IDF v5 host (`main/app_main.c`):**
  - Initializes `esp_lcd_panel_st7789` (MOSI=19, SCLK=18, CS=5, DC=16, RST=23, BL=4), polls `GPIO 0` (cycle Cyan/Amber/Mint palette) and `GPIO 35` (pause/resume), flushes `app.rgb565.data` via SPI DMA, and prints live UART telemetry.

### Build & Flash (ESP-IDF v5.x)

```sh
source ~/esp/esp-idf/export.sh
cd examples/embedded/esp32_tdisplay
idf.py set-target esp32
idf.py build
idf.py -p /dev/cu.usbserial-* flash monitor
```

### Verified Hardware Results (LilyGO TTGO T-Display ESP32-D0WDQ6 rev v1.1, 240 MHz)

- Binary size: **243,552 bytes** (`0x3b760`, 77% of 1 MB app partition free), **0 compiler warnings** under `-Wall -Wextra -Werror`.
- Frame time: **~86 ms** pure Kernite Flexbox + software rasterization + RGB565 BE conversion + **13–22 ms** SPI DMA flush (**8–9 FPS**, `64,800 B` per frame).
- Heap stability: **`heap_free = 71,792 B`** constant across every rendered frame (`heap_min = 71,272 B`, 0 leaks, 0 watchdog resets).

---

## 3. Example 2: RP2040 Zero-Heap Freestanding (`examples/embedded/rp2040/`)

A **100% zero-heap, freestanding** Kernite firmware core for RP2040 (ARM Cortex-M0+, e.g. Raspberry Pi Pico / Surike Lite / RP2040-Zero).

- **Pure Kernite core (`rp2040_app.kn`):**
  - Emits **only** `#include <stdint.h>` and `#include <stdbool.h>` (no `<stdlib.h>`, no `<stdio.h>`, no `malloc`).
  - Compiles cleanly with `arm-none-eabi-gcc -mcpu=cortex-m0plus -mthumb -std=c99 -ffreestanding -nostdlib -O2 -Wall -Wextra -Wconversion -Wsign-conversion -pedantic -Werror` to **1,228 bytes `.text`, 0 `.data`, 0 `.bss`**.
  - Demonstrates a linear peripheral handle (`Rp2040Node`), a static compile-time bounds-verified ring buffer `(Array 16 U32)`, CRC-16/CCITT-FALSE telemetry checksums, 4 deterministic LED blink patterns (`HEARTBEAT`, `FAST`, `SLOW`, `SOS`), and single-byte USB-CDC command decoding (`m`/`p`/`r`/`s`).
- **Host & UF2 packaging (`platformio.ini` + `src/main.cpp`):**
  - Pre-build hook `scripts/gen_kernite.py` invokes `kern build --emit-c`, compiles `rp2040_app_kn.c` as pure C99 via `src/rp2040_kernite_unit.c`, and links with Arduino-Pico USB-CDC + onboard LED (`LED_BUILTIN`) + die temperature ADC (`analogReadTemp()`).

### Build & Flash (PlatformIO / UF2)

```sh
cd examples/embedded/rp2040
make uf2
# -> examples/embedded/rp2040/build/kernite_rp2040.uf2 (verified with `picotool info -a`)
```

To flash:
- Hold `BOOTSEL` while connecting the RP2040 so `RPI-RP2` mounts, then copy `build/kernite_rp2040.uf2` onto `/Volumes/RPI-RP2/` (or run `picotool load -x build/kernite_rp2040.uf2`).
- Open USB-CDC serial at 115200 baud and send `m`, `p`, `r`, or `s`.

---

## 4. Verified Cross-Compilation Matrix

Both `xtensa-esp32-elf-gcc` (GCC 14.2, ESP32) and `arm-none-eabi-gcc -mcpu=cortex-m0plus -mthumb` (GCC 16.1, RP2040) compile Kernite's generated C99 with **0 warnings** under `-std=c99 -O2 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror` (and `-std=gnu99` with inline-asm constant-time barriers) for:

- Freestanding zero-heap modules (`examples/uart_driver.kn`, `examples/embedded/rp2040/rp2040_app.kn`)
- Embedded UI (`std/ui.kn`, `std/ui_sw.kn`, `examples/embedded/esp32_tdisplay/tdisplay_ui.kn`)
- Constant-time cryptography (`std/crypto.kn`, `std/sha512.kn`, `std/aes.kn`, `std/curve25519.kn`)
