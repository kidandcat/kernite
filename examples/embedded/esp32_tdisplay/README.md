# Kernite on ESP32 LilyGO T-Display (ST7789 240×135 RGB565)

Live embedded UI written in pure Kernite using [`std/ui.kn`](../../../std/ui.kn) and [`std/ui_sw.kn`](../../../std/ui_sw.kn) (`ui_sw_fb_to_rgb565_be`), hosted on ESP-IDF v5 with SPI DMA to the ST7789V TFT display.

## Architecture

- **`tdisplay_ui.kn`** (pure Kernite, 0 `<stdio.h>`, 0 POSIX, 0 GC/RC):
  - Owns `UiContext`, `UiFramebuffer` (240×135 RGBA8888), and a preallocated `rgb565` `(DynBuf U8)` (64,800 B) inside a linear `TDisplayApp` struct reused across frames with zero heap leaks.
  - Builds a responsive Flexbox dashboard (`Kernite 0.10` header, `LIVE`/`HOLD` + `ESP32` badges, animated progress bar, live FPS/frame/RAM/button telemetry, and a 2D vector radar canvas) and converts each frame to big-endian RGB565 via `ui_sw_fb_to_rgb565_be`.
- **`main/app_main.c`** (~190 lines of thin ESP-IDF C99):
  - Initializes the ST7789V SPI panel at 40 MHz with DMA, polls hardware buttons (`GPIO 0` = cycle color theme, `GPIO 35` = pause/resume), calls `tdisplay_step_and_render(&app)`, flushes `app.rgb565.data` directly to the panel, and logs serial telemetry.

## Hardware Pinout (LilyGO TTGO T-Display V1.1)

| Signal | GPIO | Notes |
|---|---|---|
| SPI MOSI | 19 | `SPI2_HOST` @ 40 MHz |
| SPI SCLK | 18 | |
| LCD CS | 5 | Active low |
| LCD DC | 16 | Data / Command |
| LCD RST | 23 | Reset |
| LCD BL | 4 | Backlight (active high) |
| BTN1 | 0 | Active low (internal pull-up) — cycles Cyan / Amber / Mint theme |
| BTN2 | 35 | Active low (external pull-up) — toggles pause |

## Build & Flash (ESP-IDF v5.x)

```bash
# 1. Ensure the Kernite compiler is built at repo root
cd ../../.. && ./bootstrap.sh

# 2. Activate ESP-IDF and build + flash
source ~/esp/esp-idf/export.sh
cd examples/embedded/esp32_tdisplay
idf.py set-target esp32
idf.py build
idf.py -p /dev/cu.usbserial-58AF0013131 flash monitor
```
