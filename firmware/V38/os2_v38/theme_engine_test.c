/*
 * Host-side C unit tests for V36 Custom Theme Engine (CRC32, validator, rule evaluator).
 * Compile & run on host: gcc -Wall -Wextra -Werror os2_v36/theme_engine_test.c -o theme_engine_test && ./theme_engine_test
 */
#define N3_THEME_HOST_TEST 1
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "theme_engine.h"

static void build_sample_bin(uint8_t out[512], uint32_t *out_len) {
    memset(out, 0, 512);
    ThemeHeader h;
    memset(&h, 0, sizeof(h));
    h.magic = N3_THEME_MAGIC;
    h.version = N3_THEME_VERSION;
    h.flags = THFLAG_SAFETY_BAR | THFLAG_SHIFT_PAUSE;
    h.theme_id = 0x12345678u;
    h.bg_mode = TBG_ANIM_ROI;
    h.bg_fps = 12u;
    h.bg_frame_count = 24u;
    h.bg_roi_x = 144;
    h.bg_roi_y = 0;
    h.bg_roi_w = 192;
    h.bg_roi_h = 272;
    h.bg_color = 0x0A0B0Eu;
    h.widget_count = 2u;
    h.rule_count = 3u;
    h.palette_count = 3u;
    h.palette[0] = 0x46EE96u;
    h.palette[1] = 0xFFB030u;
    h.palette[2] = 0xFF3E2Cu;

    ThemeWidgetDesc ws[2];
    memset(ws, 0, sizeof(ws));
    ws[0].type = TWIDGET_BAR;
    ws[0].prop_id = TPROP_SOC;
    ws[0].flags = TWFLAG_VISIBLE_INIT;
    ws[0].opa = 240u;
    ws[0].x = 20; ws[0].y = 200; ws[0].w = 120; ws[0].h = 10;
    ws[0].color_idx = 0u;
    ws[0].min_val = 0; ws[0].max_val = 100;

    ws[1].type = TWIDGET_ICON;
    ws[1].prop_id = TPROP_TURN_L;
    ws[1].flags = 0u; /* hidden by default */
    ws[1].opa = 255u;
    ws[1].x = 100; ws[1].y = 20;
    ws[1].asset_base = 10u;
    ws[1].color_idx = 0xFFu;

    ThemeRuleDesc rs[3];
    memset(rs, 0, sizeof(rs));
    /* Rule 0: SOC <= 20 -> palette[2] (red) */
    rs[0].widget_idx = 0u; rs[0].prop_id = TPROP_SOC; rs[0].op = TOP_LE;
    rs[0].action = TACT_SET_COLOR; rs[0].threshold = 20; rs[0].param = 2;
    /* Rule 1: TURN_L == 1 -> blink 600ms */
    rs[1].widget_idx = 1u; rs[1].prop_id = TPROP_TURN_L; rs[1].op = TOP_EQ;
    rs[1].action = TACT_BLINK; rs[1].threshold = 1; rs[1].param = 600;
    /* Rule 2: FAULT_MASK bit0 -> show widget 1 with asset 99 */
    rs[2].widget_idx = 1u; rs[2].prop_id = TPROP_FAULT_MASK; rs[2].op = TOP_BIT;
    rs[2].action = TACT_SET_ASSET; rs[2].threshold = 1; rs[2].param = 99;

    uint32_t payload_len = sizeof(ws) + sizeof(rs);
    memcpy(out + sizeof(ThemeHeader), ws, sizeof(ws));
    memcpy(out + sizeof(ThemeHeader) + sizeof(ws), rs, sizeof(rs));
    h.payload_crc32 = theme_crc32(out + sizeof(ThemeHeader), payload_len);
    memcpy(out, &h, sizeof(h));
    *out_len = sizeof(ThemeHeader) + payload_len;
}

int main(void) {
    /* 1. Standard IEEE 802.3 CRC32 check vector "123456789" -> 0xCBF43926 */
    const uint8_t vec[9] = {'1','2','3','4','5','6','7','8','9'};
    assert(theme_crc32(vec, 9u) == 0xCBF43926u);

    /* 2. Valid binary validation & RAM apply */
    uint8_t buf[512];
    uint32_t len = 0u;
    build_sample_bin(buf, &len);
    assert(theme_validate_bin(buf, len) == TLOAD_OK);
    assert(theme_apply_ram(buf, len) == TLOAD_OK);
    assert(g_theme.valid == 1u && g_theme.enabled == 1u && g_theme.generation == 1u);

    /* 3. Corrupt CRC rejection */
    buf[sizeof(ThemeHeader) + 3u] ^= 0xFFu;
    assert(theme_validate_bin(buf, len) == TLOAD_ERR_CRC);
    buf[sizeof(ThemeHeader) + 3u] ^= 0xFFu;

    /* 4. Bad magic & out-of-bounds rejection */
    buf[0] = 'X';
    assert(theme_validate_bin(buf, len) == TLOAD_ERR_MAGIC);
    build_sample_bin(buf, &len);
    ((ThemeHeader *)buf)->widget_count = N3_THEME_MAX_WIDGETS + 1u;
    assert(theme_validate_bin(buf, len) == TLOAD_ERR_BOUNDS);

    /* 5. Rule evaluation */
    int32_t props[TPROP_COUNT];
    memset(props, 0, sizeof(props));
    props[TPROP_SOC] = 18;
    props[TPROP_TURN_L] = 1;
    props[TPROP_FAULT_MASK] = 0x01;

    ThemeResolvedState st0, st1;
    theme_resolve_widget(theme_hdr(), &theme_widgets()[0], 0u, theme_rules(), props, 100u, &st0);
    assert(st0.vis == 1u && st0.color == 0xFF3E2Cu);

    theme_resolve_widget(theme_hdr(), &theme_widgets()[1], 1u, theme_rules(), props, 100u, &st1);
    assert(st1.vis == 1u && st1.asset == 99u);
    theme_resolve_widget(theme_hdr(), &theme_widgets()[1], 1u, theme_rules(), props, 400u, &st1);
    assert(st1.vis == 0u);

    /* 6. Disable restores default cleanly */
    theme_disable_to_default();
    assert(g_theme.enabled == 0u && g_theme.generation == 2u);

    printf("PASS: theme_engine_test (CRC32, validation, bounds, rules, fallback)\n");
    return 0;
}
