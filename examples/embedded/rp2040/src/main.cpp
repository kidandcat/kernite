/* Thin RP2040 host (USB-CDC Serial + onboard LED + die temp sensor).
 * All state transitions, LED patterns, ring-buffer averaging, and CRC-16
 * checksums run in pure freestanding Kernite (rp2040_app.kn, 0 heap).
 */

#include <Arduino.h>
#include "rp2040_kernite.h"

static uint32_t s_samples[16];
static Rp2040Node s_node;
static uint32_t s_last_tick_ms = 0u;
static uint32_t s_last_log_ms = 0u;

static const char *mode_name(uint32_t mode) {
    switch (mode) {
        case 0u: return "HEARTBEAT";
        case 1u: return "FAST";
        case 2u: return "SLOW";
        case 3u: return "SOS";
        default: return "UNKNOWN";
    }
}

static void print_telemetry(const char *tag) {
    uint32_t avg_c10 = rp2040_ring_avg(&s_node, s_samples);
    Serial.printf(
        "[kernite-rp2040] %s ticks=%lu uptime=%lums mode=%s paused=%u led=%u "
        "toggles=%lu temp_avg=%lu.%luC crc16=0x%04X\r\n",
        tag,
        (unsigned long)s_node.ticks,
        (unsigned long)s_node.uptime_ms,
        mode_name(s_node.mode),
        s_node.paused ? 1u : 0u,
        s_node.led_on ? 1u : 0u,
        (unsigned long)s_node.toggles,
        (unsigned long)(avg_c10 / 10u),
        (unsigned long)(avg_c10 % 10u),
        (unsigned)s_node.last_crc16
    );
}

void setup() {
    pinMode(LED_BUILTIN, OUTPUT);
    digitalWrite(LED_BUILTIN, LOW);

    Serial.begin(115200);
    s_node = rp2040_init(s_samples);
    s_last_tick_ms = millis();
    s_last_log_ms = s_last_tick_ms;

    /* Brief wait for optional USB-CDC host without blocking standalone boot */
    uint32_t wait_start = millis();
    while (!Serial && (millis() - wait_start) < 1500u) {
        delay(10);
    }
    Serial.println("[kernite-rp2040] Kernite 0.10 freestanding firmware booted (0 heap, 0 stdio)");
    Serial.println("[kernite-rp2040] Commands: 'm'=mode 'p'=pause 'r'=reset 's'=status");
    print_telemetry("BOOT");
}

void loop() {
    while (Serial.available() > 0) {
        int ch = Serial.read();
        if (ch >= 0) {
            uint32_t action = rp2040_on_cmd(&s_node, s_samples, (uint8_t)ch);
            if (action != KN_RP_CMD_NONE) {
                print_telemetry("CMD");
            }
        }
    }

    uint32_t now = millis();
    uint32_t dt = now - s_last_tick_ms;
    if (dt >= 25u) {
        s_last_tick_ms = now;
        /* Read internal RP2040 die temperature in tenths of degC */
        float temp_c = analogReadTemp();
        uint32_t temp_c10 = (temp_c > 0.0f) ? (uint32_t)(temp_c * 10.0f) : 0u;
        bool led = rp2040_step(&s_node, s_samples, dt, temp_c10);
        digitalWrite(LED_BUILTIN, led ? HIGH : LOW);
    }

    if ((now - s_last_log_ms) >= 1000u) {
        s_last_log_ms = now;
        print_telemetry("STAT");
    }

    delay(5);
}
