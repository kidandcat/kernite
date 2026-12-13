# Kernite on RP2040 (ARM Cortex-M0+, Zero-Heap Freestanding)

Pure freestanding Kernite firmware core for RP2040 boards (Raspberry Pi Pico, Surike Lite, RP2040-Zero, etc.), compiled to a ready-to-flash `.uf2` image with USB-CDC serial telemetry and onboard LED control.

## Architecture

- **`rp2040_app.kn`** (pure freestanding Kernite — **0 heap, 0 `<stdlib.h>`, 0 `<stdio.h>`, 0 POSIX**):
  - Emitted C99 includes **only** `<stdint.h>` and `<stdbool.h>` (~1.2 KB `.text`, 0 `.data`, 0 `.bss` on Cortex-M0+).
  - Owns the linear `Rp2040Node` state handle, updates a static bounds-verified `(Array 16 U32)` temperature ring buffer, computes CRC-16/CCITT-FALSE integrity checksums, drives 4 LED blink patterns (`HEARTBEAT`, `FAST`, `SLOW`, `SOS`), and decodes USB-CDC serial commands (`m` cycle mode, `p` pause, `r` reset, `s` status).
- **`src/rp2040_kernite_unit.c`** + **`src/main.cpp`**:
  - Compiles `rp2040_app_kn.c` as pure C99 and drives USB-CDC `Serial` (115200 baud), `LED_BUILTIN` (GPIO 25), and `analogReadTemp()`.

## Build & Flash (PlatformIO + Arduino-Pico)

```bash
# 1. Ensure the Kernite compiler is built at repo root
cd ../../.. && ./bootstrap.sh

# 2. Build the RP2040 ELF + UF2 image
cd examples/embedded/rp2040
pio run

# Output UF2: .pio/build/pico/firmware.uf2
```

### Flashing

- **BOOTSEL drag-and-drop:** Hold `BOOTSEL` while plugging in the RP2040 so `/Volumes/RPI-RP2` mounts, then copy `.pio/build/pico/firmware.uf2` onto `/Volumes/RPI-RP2/`.
- **`picotool`:** `picotool load -x .pio/build/pico/firmware.uf2` (or `picotool load -f -x ...` if USB-CDC is already active).
- **PlatformIO:** `pio run -t upload`.

### Serial Monitor (USB-CDC)

Connect at 115200 baud (`pio device monitor` or `screen /dev/cu.usbmodem* 115200`). Send `m` (mode), `p` (pause), `r` (reset), or `s` (status).
