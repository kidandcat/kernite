#ifndef KERNITE_RP2040_BRIDGE_H
#define KERNITE_RP2040_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* C99 ABI exported by rp2040_app.kn (zero heap, zero stdio, freestanding). */
typedef struct {
    uint32_t ticks;
    uint32_t uptime_ms;
    uint32_t mode;
    bool paused;
    bool led_on;
    uint32_t toggles;
    uint32_t ring_pos;
    uint32_t ring_count;
    uint16_t last_crc16;
} Rp2040Node;

enum {
    KN_RP_CMD_NONE = 0u,
    KN_RP_CMD_MODE = 1u,
    KN_RP_CMD_PAUSE = 2u,
    KN_RP_CMD_RESET = 3u,
    KN_RP_CMD_STATUS = 4u,
};

Rp2040Node rp2040_init(uint32_t *samples);
uint32_t rp2040_shutdown(Rp2040Node node);
uint32_t rp2040_ring_avg(const Rp2040Node *node, const uint32_t *samples);
bool rp2040_step(Rp2040Node *node, uint32_t *samples, uint32_t dt_ms, uint32_t sample);
uint32_t rp2040_on_cmd(Rp2040Node *node, uint32_t *samples, uint8_t ch);

#ifdef __cplusplus
}
#endif

#endif
