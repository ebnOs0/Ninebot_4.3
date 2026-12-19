#ifndef N3_TFT_1945_API_H
#define N3_TFT_1945_API_H

#include <stdint.h>
#include <stddef.h>

/*
 * Verified Ninebot N3 85 4.3" TFT v7.9.9 (OTA 1945) symbol addresses.
 * Target: ArtInChip D13x (RV32IMAFC, 8 MiB PSRAM 0x40000000..0x40800000)
 *
 * Memory Map (Original -> Custom Extension):
 *   0x40000000..0x4036CCDC : Original .text / .rodata / .data (3,591,388 B)
 *   0x4036CD00..0x404AC52C : Original .bss (zeroed at boot after reloc)
 *   0x404AC52C..0x40660000 : RT-Thread system heap (1.70 MiB, carved -128 KiB)
 *   0x40660000..0x40680000 : Custom C Firmware Region (128 KiB, real PSRAM!)
 *   0x40680000..0x40800000 : heap_cma (1.50 MiB, DE framebuffers & VE decode)
 */

#define N3_CUSTOM_BASE        0x40660000u
#define N3_CUSTOM_SIZE        0x00020000u
#define N3_CUSTOM_STATUS_ADDR 0x4067FF00u

/* ---------- Ninebot Firmware Core APIs ---------- */
typedef int32_t (*n3_get_exchanged_data_fn)(uint32_t prop_id);
typedef void    (*n3_set_exchanged_data_fn)(uint32_t prop_id, int32_t value);
typedef void    (*n3_process_power_on_fn)(uint32_t mode);
typedef int32_t (*n3_log_print_fn)(const char *fmt, ...);

#define n3_get_exchanged_data ((n3_get_exchanged_data_fn)0x40172FC0u)
#define n3_set_exchanged_data ((n3_set_exchanged_data_fn)0x4017302Eu)
#define n3_process_power_on   ((n3_process_power_on_fn)0x400408BAu)
#define n3_log_print          ((n3_log_print_fn)0x400A01F8u)

/* Verified Ninebot TFT 1945 exchanged_data property IDs */
#define N3_PROP_POWER_ON_MODE   0x07A0CB02u
#define N3_PROP_MAX_SPEED       0x04508A01u
#define N3_PROP_SPEED_BAR       0x07B0CC02u
#define N3_PROP_DISPLAY_SPEED   0x0620B302u  /* unit: 0.1 km/h */
#define N3_PROP_BATTERY_SOC     0x03286501u  /* 0..100 % */
#define N3_PROP_CHARGE_TIME     0x05E0AF02u
#define N3_PROP_POWER_WATTS     0x0610B202u
#define N3_PROP_MAX_POWER       0x0B20EE04u
#define N3_PROP_NITROGEN_PCT    0x04408801u
/* Legacy Asuka mock aliases only. Never use as vehicle data. */
#define N3_PROP_REMAINING_RANGE N3_PROP_CHARGE_TIME
#define N3_PROP_POWER_PCT N3_PROP_NITROGEN_PCT
#define N3_PROP_POWER_VALUE_TYPE 0x01C03801u
#define N3_PROP_GEAR_STATE      0x02F85F01u
#define N3_PROP_GEAR_MODE       0x03B07601u
#define N3_PROP_KEY_CODE        0x06A0BB02u  /* 1=UP, 2=DOWN, 5=MIDDLE */
#define N3_PROP_KEY_STATUS      0x06B0BC02u  /* 1=CLICK, 2=DOUBLE, 4=LONG */

/* ---------- LVGL v9.1 Verified Firmware APIs ---------- */
typedef void lv_obj_t;
typedef void lv_display_t;
typedef uint32_t lv_style_selector_t;

typedef uint32_t (*lv_timer_handler_fn)(void);
typedef lv_obj_t *(*lv_display_get_obj_fn)(lv_display_t *disp);
typedef lv_obj_t *(*lv_widget_create_fn)(lv_obj_t *parent);
typedef void (*lv_image_set_src_fn)(lv_obj_t *img, const void *src);
typedef void (*lv_label_set_text_fn)(lv_obj_t *label, const char *text);
typedef void (*lv_label_set_text_fmt_fn)(lv_obj_t *label, const char *fmt, ...);
typedef void (*lv_obj_set_local_style_prop_fn)(lv_obj_t *obj, uint32_t prop, uint32_t value, lv_style_selector_t sel);

#define lv_timer_handler              ((lv_timer_handler_fn)0x401CB714u)
#define lv_display_get_screen_active  ((lv_display_get_obj_fn)0x401B47E4u)
#define lv_display_get_layer_top      ((lv_display_get_obj_fn)0x401B4870u)
#define lv_display_get_layer_sys      ((lv_display_get_obj_fn)0x401B48B6u)

#define lv_obj_create                 ((lv_widget_create_fn)0x401AD7D0u)
#define lv_bar_create                 ((lv_widget_create_fn)0x401CD5B8u)
#define lv_canvas_create              ((lv_widget_create_fn)0x401CDCFCu)
#define lv_image_create               ((lv_widget_create_fn)0x401CE0A2u)
#define lv_label_create               ((lv_widget_create_fn)0x401CED78u)

#define lv_image_set_src              ((lv_image_set_src_fn)0x401CE50Eu)
#define lv_label_set_text             ((lv_label_set_text_fn)0x401CF42Cu)
#define lv_label_set_text_fmt         ((lv_label_set_text_fmt_fn)0x401CF518u)
#define lv_obj_set_local_style_prop   ((lv_obj_set_local_style_prop_fn)0x401B285Cu)

/* Verified LVGL v9.1 style property IDs (from 0x401B2BEE..0x401B2DF2) */
#define LV_PART_MAIN            0x00000000u
#define LV_OPA_TRANSP           0u
#define LV_OPA_COVER            255u

#define LV_STYLE_WIDTH          1u
#define LV_STYLE_HEIGHT         2u
#define LV_STYLE_X              8u
#define LV_STYLE_Y              9u
#define LV_STYLE_ALIGN          10u
#define LV_STYLE_PAD_TOP        16u
#define LV_STYLE_PAD_BOTTOM     17u
#define LV_STYLE_PAD_LEFT       18u
#define LV_STYLE_PAD_RIGHT      19u
#define LV_STYLE_BG_COLOR       28u
#define LV_STYLE_BG_OPA         29u
#define LV_STYLE_OPA            39u
#define LV_STYLE_RADIUS         45u
#define LV_STYLE_BORDER_WIDTH   48u
#define LV_STYLE_BORDER_COLOR   49u
#define LV_STYLE_BORDER_OPA     50u
#define LV_STYLE_TEXT_COLOR     88u
#define LV_STYLE_TEXT_FONT      90u

/* Inline convenience helpers matching firmware ABI */
static inline void n3_lv_set_pos(lv_obj_t *obj, int32_t x, int32_t y) {
    lv_obj_set_local_style_prop(obj, LV_STYLE_X, (uint32_t)x, LV_PART_MAIN);
    lv_obj_set_local_style_prop(obj, LV_STYLE_Y, (uint32_t)y, LV_PART_MAIN);
}

static inline void n3_lv_set_size(lv_obj_t *obj, int32_t w, int32_t h) {
    lv_obj_set_local_style_prop(obj, LV_STYLE_WIDTH, (uint32_t)w, LV_PART_MAIN);
    lv_obj_set_local_style_prop(obj, LV_STYLE_HEIGHT, (uint32_t)h, LV_PART_MAIN);
}

static inline void n3_lv_set_bg_color(lv_obj_t *obj, uint32_t rgb_hex, uint8_t opa) {
    lv_obj_set_local_style_prop(obj, LV_STYLE_BG_COLOR, rgb_hex & 0x00FFFFFFu, LV_PART_MAIN);
    lv_obj_set_local_style_prop(obj, LV_STYLE_BG_OPA, opa, LV_PART_MAIN);
}

static inline void n3_lv_set_border(lv_obj_t *obj, int32_t width, uint32_t rgb_hex, uint8_t opa) {
    lv_obj_set_local_style_prop(obj, LV_STYLE_BORDER_WIDTH, (uint32_t)width, LV_PART_MAIN);
    lv_obj_set_local_style_prop(obj, LV_STYLE_BORDER_COLOR, rgb_hex & 0x00FFFFFFu, LV_PART_MAIN);
    lv_obj_set_local_style_prop(obj, LV_STYLE_BORDER_OPA, opa, LV_PART_MAIN);
}

static inline void n3_lv_set_text_color(lv_obj_t *obj, uint32_t rgb_hex) {
    lv_obj_set_local_style_prop(obj, LV_STYLE_TEXT_COLOR, rgb_hex & 0x00FFFFFFu, LV_PART_MAIN);
}

static inline void n3_lv_set_pad_all(lv_obj_t *obj, int32_t pad) {
    lv_obj_set_local_style_prop(obj, LV_STYLE_PAD_TOP, (uint32_t)pad, LV_PART_MAIN);
    lv_obj_set_local_style_prop(obj, LV_STYLE_PAD_BOTTOM, (uint32_t)pad, LV_PART_MAIN);
    lv_obj_set_local_style_prop(obj, LV_STYLE_PAD_LEFT, (uint32_t)pad, LV_PART_MAIN);
    lv_obj_set_local_style_prop(obj, LV_STYLE_PAD_RIGHT, (uint32_t)pad, LV_PART_MAIN);
}

/* Telemetry/diagnostics status block written by custom C code in reserved RAM */
typedef struct {
    uint32_t magic;        /* 0x4E334346 ("N3CF") */
    uint32_t version;      /* 0x00010000 */
    uint32_t tick_count;   /* incremented every LVGL loop tick */
    uint32_t overlay_ok;   /* 1 once native LVGL overlay is created */
    int32_t  last_speed01; /* last speed (0.1 km/h) read via n3_get_exchanged_data */
    int32_t  last_soc;     /* last battery SOC read via n3_get_exchanged_data */
    uint32_t badge_ptr;    /* LVGL badge lv_obj_t* */
    uint32_t label_ptr;    /* LVGL label lv_obj_t* */
} n3_custom_status_t;

#define N3_CUSTOM_STATUS ((volatile n3_custom_status_t *)N3_CUSTOM_STATUS_ADDR)

#endif /* N3_TFT_1945_API_H */
