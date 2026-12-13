/* Thin ESP-IDF v5 host for Kernite std/ui + std/ui_sw on LilyGO T-Display ESP32.
 *
 * Drives the ST7789V 240x135 SPI TFT with DMA using big-endian RGB565 frames
 * produced directly by Kernite's ui_sw_fb_to_rgb565_be, reads the two onboard
 * hardware buttons (GPIO 0 / GPIO 35), and prints live UART telemetry.
 */

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#include "driver/gpio.h"
#include "driver/spi_master.h"
#include "esp_chip_info.h"
#include "esp_err.h"
#include "esp_heap_caps.h"
#include "esp_lcd_panel_io.h"
#include "esp_lcd_panel_ops.h"
#include "esp_lcd_panel_vendor.h"
#include "esp_log.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"

/* Route Kernite runtime traps cleanly through ESP-IDF abort(). */
#define KN_TRAP() do { ESP_LOGE("kernite", "KN_TRAP triggered"); abort(); } while (0)

/* Pure C99 emitted by `kern build --emit-c tdisplay_ui.kn` (0 stdio, 0 POSIX). */
#include "tdisplay_ui_kn.c"

static const char *TAG = "kernite_tdisplay";

/* LilyGO TTGO T-Display ESP32 V1.1 pinout */
#define LCD_HOST        SPI2_HOST
#define PIN_LCD_MOSI    19
#define PIN_LCD_SCLK    18
#define PIN_LCD_CS      5
#define PIN_LCD_DC      16
#define PIN_LCD_RST     23
#define PIN_LCD_BL      4
#define PIN_BTN1        0   /* Active LOW, internal pull-up */
#define PIN_BTN2        35  /* Active LOW, input-only with board pull-up */

#define LCD_H_RES       240
#define LCD_V_RES       135
#define LCD_SPI_HZ      (40 * 1000 * 1000)

static SemaphoreHandle_t s_dma_done = NULL;

static bool IRAM_ATTR lcd_on_color_trans_done(
    esp_lcd_panel_io_handle_t panel_io,
    esp_lcd_panel_io_event_data_t *edata,
    void *user_ctx)
{
    (void)panel_io;
    (void)edata;
    (void)user_ctx;
    BaseType_t woken = pdFALSE;
    xSemaphoreGiveFromISR(s_dma_done, &woken);
    return woken == pdTRUE;
}

static esp_lcd_panel_handle_t init_st7789_panel(void)
{
    s_dma_done = xSemaphoreCreateBinary();
    configASSERT(s_dma_done != NULL);

    /* Backlight off during init to avoid flicker */
    gpio_config_t bl_cfg = {
        .pin_bit_mask = 1ULL << PIN_LCD_BL,
        .mode = GPIO_MODE_OUTPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&bl_cfg));
    ESP_ERROR_CHECK(gpio_set_level(PIN_LCD_BL, 0));

    spi_bus_config_t buscfg = {
        .sclk_io_num = PIN_LCD_SCLK,
        .mosi_io_num = PIN_LCD_MOSI,
        .miso_io_num = -1,
        .quadwp_io_num = -1,
        .quadhd_io_num = -1,
        .max_transfer_sz = LCD_H_RES * LCD_V_RES * 2 + 16,
    };
    ESP_ERROR_CHECK(spi_bus_initialize(LCD_HOST, &buscfg, SPI_DMA_CH_AUTO));

    esp_lcd_panel_io_handle_t io_handle = NULL;
    esp_lcd_panel_io_spi_config_t io_config = {
        .dc_gpio_num = PIN_LCD_DC,
        .cs_gpio_num = PIN_LCD_CS,
        .pclk_hz = LCD_SPI_HZ,
        .lcd_cmd_bits = 8,
        .lcd_param_bits = 8,
        .spi_mode = 0,
        .trans_queue_depth = 4,
        .on_color_trans_done = lcd_on_color_trans_done,
        .user_ctx = NULL,
    };
    ESP_ERROR_CHECK(esp_lcd_new_panel_io_spi((esp_lcd_spi_bus_handle_t)LCD_HOST, &io_config, &io_handle));

    esp_lcd_panel_handle_t panel = NULL;
    esp_lcd_panel_dev_config_t panel_config = {
        .reset_gpio_num = PIN_LCD_RST,
        .rgb_ele_order = LCD_RGB_ELEMENT_ORDER_RGB,
        .data_endian = LCD_RGB_DATA_ENDIAN_BIG,
        .bits_per_pixel = 16,
    };
    ESP_ERROR_CHECK(esp_lcd_new_panel_st7789(io_handle, &panel_config, &panel));
    ESP_ERROR_CHECK(esp_lcd_panel_reset(panel));
    ESP_ERROR_CHECK(esp_lcd_panel_init(panel));
    ESP_ERROR_CHECK(esp_lcd_panel_invert_color(panel, true));
    /* Landscape 240x135 orientation on LilyGO TTGO T-Display */
    ESP_ERROR_CHECK(esp_lcd_panel_swap_xy(panel, true));
    ESP_ERROR_CHECK(esp_lcd_panel_mirror(panel, true, false));
    ESP_ERROR_CHECK(esp_lcd_panel_set_gap(panel, 40, 53));
    ESP_ERROR_CHECK(esp_lcd_panel_disp_on_off(panel, true));

    /* Turn backlight on */
    ESP_ERROR_CHECK(gpio_set_level(PIN_LCD_BL, 1));
    return panel;
}

static void init_buttons(void)
{
    gpio_config_t btn1_cfg = {
        .pin_bit_mask = 1ULL << PIN_BTN1,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&btn1_cfg));

    gpio_config_t btn2_cfg = {
        .pin_bit_mask = 1ULL << PIN_BTN2,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE, /* GPIO35 is input-only; board has external pull-up */
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&btn2_cfg));
}

void app_main(void)
{
    esp_chip_info_t chip_info;
    esp_chip_info(&chip_info);
    ESP_LOGI(TAG, "Kernite 0.10 embedded UI starting on ESP32 (cores=%d rev=%d)",
             chip_info.cores, chip_info.revision);
    ESP_LOGI(TAG, "Heap before UI init: free=%" PRIu32 " B, min=%" PRIu32 " B",
             esp_get_free_heap_size(), esp_get_minimum_free_heap_size());

    esp_lcd_panel_handle_t panel = init_st7789_panel();
    init_buttons();

    TDisplayApp app = tdisplay_init();
    ESP_LOGI(TAG, "TDisplayApp initialized (240x135 RGBA8888 + RGB565 BE): free=%" PRIu32 " B, min=%" PRIu32 " B",
             esp_get_free_heap_size(), esp_get_minimum_free_heap_size());

    int prev_b1 = gpio_get_level(PIN_BTN1);
    int prev_b2 = gpio_get_level(PIN_BTN2);
    int64_t last_log_us = esp_timer_get_time();
    uint32_t window_frames = 0u;
    uint32_t fps = 0u;

    for (;;) {
        /* Poll buttons with falling-edge detection */
        int b1 = gpio_get_level(PIN_BTN1);
        int b2 = gpio_get_level(PIN_BTN2);
        if (prev_b1 == 1 && b1 == 0) {
            tdisplay_on_btn1(&app);
            ESP_LOGI(TAG, "BTN1 (GPIO0) pressed -> theme=%" PRIu32 " count=%" PRIu32,
                     app.theme_idx, app.btn1_presses);
        }
        if (prev_b2 == 1 && b2 == 0) {
            tdisplay_on_btn2(&app);
            ESP_LOGI(TAG, "BTN2 (GPIO35) pressed -> paused=%d count=%" PRIu32,
                     (int)app.paused, app.btn2_presses);
        }
        prev_b1 = b1;
        prev_b2 = b2;

        int64_t t0 = esp_timer_get_time();
        uint32_t rgb_bytes = tdisplay_step_and_render(&app);
        int64_t t1 = esp_timer_get_time();

        /* Flush big-endian RGB565 frame via SPI DMA */
        if (rgb_bytes == (uint32_t)(LCD_H_RES * LCD_V_RES * 2)) {
            ESP_ERROR_CHECK(esp_lcd_panel_draw_bitmap(panel, 0, 0, LCD_H_RES, LCD_V_RES, app.rgb565.data));
            xSemaphoreTake(s_dma_done, portMAX_DELAY);
        }
        int64_t t2 = esp_timer_get_time();

        uint32_t render_ms = (uint32_t)((t1 - t0) / 1000);
        uint32_t spi_ms = (uint32_t)((t2 - t1) / 1000);
        uint32_t free_heap = esp_get_free_heap_size();
        uint32_t min_heap = esp_get_minimum_free_heap_size();
        window_frames++;

        int64_t now = t2;
        if (now - last_log_us >= 1000000LL) {
            fps = (uint32_t)((window_frames * 1000000ULL) / (uint64_t)(now - last_log_us));
            uint32_t csum = tdisplay_rgb565_checksum(&app);
            ESP_LOGI(TAG,
                     "frame=%" PRIu32 " fps=%" PRIu32 " render=%" PRIu32 "ms spi=%" PRIu32
                     "ms rgb565=%" PRIu32 "B crc=0x%08" PRIx32 " heap_free=%" PRIu32
                     "B heap_min=%" PRIu32 "B btns=%" PRIu32 "/%" PRIu32,
                     app.frame, fps, render_ms, spi_ms, rgb_bytes, csum,
                     free_heap, min_heap, app.btn1_presses, app.btn2_presses);
            window_frames = 0u;
            last_log_us = now;
        }

        tdisplay_set_metrics(&app, fps, render_ms, free_heap / 1024u);
        /* Yield to FreeRTOS idle task so watchdog stays completely happy */
        vTaskDelay(pdMS_TO_TICKS(10));
    }
}
