#include "router.h"
#include "../os2_v35/sprites.h"

/* ---------- Verified Stock VCU Configuration TX Functions ---------- */
typedef void (*n3_set_ctl_fun_bool_fn)(uint16_t val, uint8_t cmd, uint8_t idx);
typedef void (*n3_set_ctl_fun_bool_exp_fn)(uint16_t val, uint8_t cmd, uint16_t idx);
typedef void (*n3_set_shutdown_time_fn)(uint16_t val);
typedef void (*n3_set_sound_wave_fn)(uint32_t type, uint32_t val, uint32_t extra);

#define n3_set_ctl_fun_bool     ((n3_set_ctl_fun_bool_fn)0x400315C4u)
#define n3_set_ctl_fun_bool_exp ((n3_set_ctl_fun_bool_exp_fn)0x4003164Cu)
#define n3_set_shutdown_time    ((n3_set_shutdown_time_fn)0x40031558u)
#define n3_set_sound_wave       ((n3_set_sound_wave_fn)0x40179D40u)

#define V_CUSTOM_THEME (-2)

static lv_obj_t *panel, *panel_rail, *panel_card, *panel_div;
static lv_obj_t *panel_val_box, *panel_act_box, *panel_bar;
static lv_obj_t *panel_crumb_box, *panel_crumb_img;
static lv_obj_t *panel_crow_img, *panel_cval_img;
static lv_obj_t *slots[36];
static int last_id[36], sx[36], sy[36], used, old_used, oldpage = -1, oldrow = -1, olddepth = -1;
static uint32_t enter_ms, focus_ms, next_draw;
static int focus_y, focus_from, online, prev_online = -1;

/* Lean ARGB text overlays for hierarchy breadcrumb & Custom Theme entry (~18 KiB BSS total) */
ARGB_FIELD(menu_crumb, 88, 16);
ARGB_FIELD(menu_crow,  96, 16);
ARGB_FIELD(menu_cval, 104, 16);

#include "../os2_v35/settings_props.h"
#include "../os2_v35/cp_wait.h"
#define read_setting_word ((void (*)(uint16_t))0x40042EC0u)

/* P1 CMA Fix: Always drop previous cached image once before replacing sprite or hiding panel */
static void drop_slot_cache(int n) {
    if (!slots[n]) return;
    const void *prev = lv_image_get_src(slots[n]);
    if (prev) lv_image_cache_drop(prev);
}

static void release_panel_cache(void) {
    wait_page(0, 0);
    for (int i = 0; i < 36; i++) {
        if (slots[i]) {
            lv_image_set_src(slots[i], NULL);
            place(slots[i], 500, 0);
            sx[i] = 500;
            last_id[i] = -1;
        }
    }
    if (panel_crow_img) place(panel_crow_img, 500, 0);
    if (panel_cval_img) place(panel_cval_img, 500, 0);
    old_used = 0;
    /* Flush all unlocked decoded images from LVGL CMA cache on page transition */
    lv_image_cache_drop(NULL);
}

static void sprite(int id, int x, int y) {
    if (used >= 36) return;
    int n = used++;
    if (!slots[n]) {
        slots[n] = make_img(panel, x, y, v_path(id));
        if (!slots[n]) return;
        sx[n] = x;
        sy[n] = y;
        last_id[n] = id;
    } else {
        if (last_id[n] != id) {
            /* Drop previous full-screen background or changed sprite from LVGL CMA cache */
            drop_slot_cache(n);
            lv_image_set_src(slots[n], v_path(id));
            last_id[n] = id;
        }
        if (sx[n] != x || sy[n] != y) {
            place(slots[n], x, y);
            sx[n] = x;
            sy[n] = y;
        }
    }
}

static void number(int v, int x, int y) {
    if (v == -99999) { sprite(V_num10, x, y); sprite(V_num10, x + 17, y); return; }
    if (v < 0) { sprite(V_num10, x, y); v = -v; x += 17; }
    int div = 1;
    while (v / div > 9 && div < 10000) div *= 10;
    while (div) { sprite(V_num0 + v / div % 10, x, y); x += 17; div /= 10; }
}

/* Safe validated vehicle telemetry helpers (filter -1 and unsigned sentinel 0xFF / 0xFFFF) */
static int read_valid_speed01(int *valid_out) {
    int32_t raw = n3_get_exchanged_data(N3_PROP_DISPLAY_SPEED);
    if (raw < 0 || raw > 2500) { if (valid_out) *valid_out = 0; return 0; }
    if (valid_out) *valid_out = 1;
    return (int)raw;
}

static int read_valid_soc(int *valid_out) {
    int32_t raw = n3_get_exchanged_data(N3_PROP_BATTERY_SOC);
    if (raw < 0 || raw > 100) { if (valid_out) *valid_out = 0; return 0; }
    if (valid_out) *valid_out = 1;
    return (int)raw;
}

/* Returns: -2=unsupported, -1=unknown/error, 0=OFF, 1=ON */
static int read_tcs_state(void) {
    int32_t sup = n3_get_exchanged_data(N3_PROP_TCS_SUPPORT);
    if (sup == 0) return -2;
    if (sup != 1) return -1;
    int32_t on = n3_get_exchanged_data(N3_PROP_TCS_ONOFF);
    if (on < 0 || on > 1) return -1;
    return (int)on;
}

#include "../os2_v35/settings_tx.h"

/* Val sprite indices matching assets.py groups['val']:
 * 0=关闭 1=开启 2=动态 3=静态 4=纯黑 5=舒缓 6=快速 7=已连接 8=未连接
 * 9=在线 10=离线 11=确认恢复 12=已恢复 13=只读 14=30km/h 15=45km/h 16=60km/h
 * 17=10% 18=20% 19=30% 20=25m 21=40m 22=弱 23=强 24=暂不支持 25=未知 26=低 27=中 28=高 */
static int vcu_bool_val(int32_t sup, int32_t raw, int invert) {
    if (sup == 0) return V_val24;      /* 暂不支持 */
    if (sup < 0 || raw < 0 || raw > 1) return V_val25; /* 未知 */
    int on = invert ? !raw : !!raw;
    return on ? V_val1 : V_val0;
}

static int option_value(int n, int cp, int v) {
    /* In Settings Menu (page==4, depth==1, cat==0), never show stale unpolled cache as confirmed state! */
    if (page == 4 && depth == 1 && cat == 0 && n == setting_focus && n < OS2_VCU_ITEMS) {
        int reg = setting_index(n);
        if (reg != 0 && !setting_is_fresh(n, last_tick_ms)) {
            if (n == 0 && n3_get_exchanged_data(N3_PROP_TCS_SUPPORT) == 0) return V_val24;
            if (n == 1 && n3_get_exchanged_data(N3_PROP_ABS_SUPPORT) == 0) return V_val24;
            if (n == 3 && n3_get_exchanged_data(N3_PROP_SEAT_SUPPORT) == 0) return V_val24;
            if (n == 5 && n3_get_exchanged_data(N3_PROP_SLOPE_SUPPORT) == 0) return V_val24;
            return V_val25; /* 未知：等待实车新鲜回复 */
        }
    }
    switch (n) {
        case 0: { /* TCS: Settings menu follows stock 0x400433D0 (SCREEN_CTL_BOOL2 bit 13 inverted: 0=ON, 1=OFF) */
            if (page == 4) {
                int32_t sup = n3_get_exchanged_data(N3_PROP_TCS_SUPPORT);
                if (sup == 0) return V_val24;
                if (sup != 1) return V_val25;
                int32_t cur = n3_get_exchanged_data(N3_PROP_SCREEN_CTL_BOOL2);
                if (cur < 0 || cur >= 65535) return V_val25;
                return ((cur >> 13) & 1) ? V_val0 : V_val1;
            }
            int st = read_tcs_state();
            if (st == -2) return V_val24;
            if (st < 0) return V_val25;
            return st ? V_val1 : V_val0;
        }
        case 1: /* ABS: stock 0x40043424 (ABS_ONOFF = nb_ctl_bool4 bit 14 inverted: 0=ON, 1=OFF) */
            return vcu_bool_val(n3_get_exchanged_data(N3_PROP_ABS_SUPPORT),
                                n3_get_exchanged_data(N3_PROP_ABS_ONOFF), 1);
        case 2: { /* Energy recovery */
            int32_t part = n3_get_exchanged_data(N3_PROP_IS_PART_ENERGY);
            int32_t er = n3_get_exchanged_data(part > 0 ? N3_PROP_S_ENERGY_RECOVER : N3_PROP_ENERGY_RECOVER);
            if (er < 0 || er > 2) return V_val25;
            return (er == 0) ? V_val0 : ((er == 1) ? V_val22 : V_val23);
        }
        case 3: /* Seat sensor (app_set_disable_seat: 0=ON, 1=OFF) */
            return vcu_bool_val(n3_get_exchanged_data(N3_PROP_SEAT_SUPPORT),
                                n3_get_exchanged_data(N3_PROP_DISABLE_SEAT), 1);
        case 4: /* Side stand (app_set_disable_side: 0=ON, 1=OFF) */
            return vcu_bool_val(1, n3_get_exchanged_data(N3_PROP_DISABLE_SIDE), 1);
        case 5: /* Slope / HAC */
            return vcu_bool_val(n3_get_exchanged_data(N3_PROP_SLOPE_SUPPORT),
                                n3_get_exchanged_data(N3_PROP_SLOPE_ONOFF), 0);
        case 6: /* Auto shutdown */
            return vcu_bool_val(1, n3_get_exchanged_data(N3_PROP_AUTO_SHUTDOWN), 0);
        case 7: /* Sound wave switch */
            return vcu_bool_val(n3_get_exchanged_data(N3_PROP_BT_SPK_INSTALL),
                                n3_get_exchanged_data(N3_PROP_SOUND_SW), 0);
        case 8: { /* Sound wave level */
            if (n3_get_exchanged_data(N3_PROP_BT_SPK_INSTALL) <= 0) return V_val24;
            int32_t lvl = n3_get_exchanged_data(N3_PROP_SOUND_LVL);
            if (lvl < 0) return V_val25;
            return (lvl <= 0x21) ? V_val26 : ((lvl <= 0x43) ? V_val27 : V_val28);
        }
        case 9: return V_gear0 + map_gear_index(n3_get_exchanged_data(N3_PROP_GEAR_STATE));
        case 10: return v ? V_val14 + v - 1 : V_val0;
        case 11: return v ? V_val17 + v - 1 : V_val0;
        case 12: return (v == (int)WALLPAPER_CUSTOM) ? V_CUSTOM_THEME : ((v == 3) ? V_ring : (V_val2 + v));
        case 13: return V_val5 + v;
        case 14: case 15: case 17: return V_val0 + v;
        case 16: return V_val20 + v;
        case 18: return cp ? V_val7 : V_val8;
        case 19: return (cp == 2) ? V_val9 : V_val10;
        case 20: return online ? V_val9 : V_val10;
        case 21: return V_page0 + v;
        case 22: return V_val11;
        default: return V_val25;
    }
}

static int value(int n, int cp) {
    int oi = (n >= 0 && n < OS2_ITEMS) ? item_to_opt[n] : -1;
    return option_value(n, cp, oi >= 0 ? profile.opt[oi] : 0);
}

static int big(int id) {
    if (id == V_CUSTOM_THEME) return V_CUSTOM_THEME;
    return id == V_ring ? V_ring_big : V_bigpage0 + (id - V_page0);
}

static int ease_elapsed(uint32_t t, int duration) {
    return t >= (uint32_t)duration ? 256 : ease_out_cubic(t * 256u / (uint32_t)duration);
}

static void update_menu_crumb(int view, int first, int total) {
    static int last_key = -1;
    int pg = (first / 4) + 1;
    int pgs = (total + 3) / 4;
    if (pgs < 1) pgs = 1;
    int key = (view << 12) | (depth << 8) | (pg << 4) | pgs;
    if (key == last_key) return;
    last_key = key;

    char buf[16];
    uint32_t col = 0x8CD8FFu;
    if (view == 5) {
        buf[0]='Q'; buf[1]='U'; buf[2]='I'; buf[3]='C'; buf[4]='K';
        buf[5]=' '; buf[6]='N'; buf[7]='A'; buf[8]='V'; buf[9]=0;
        col = 0x66D9FFu;
    } else if (depth == 4) {
        buf[0]='C'; buf[1]='O'; buf[2]='N'; buf[3]='F'; buf[4]='I';
        buf[5]='R'; buf[6]='M'; buf[7]=0;
        col = 0xFF645Cu;
    } else {
        int lvl = (depth == 0) ? 1 : ((depth == 1 || depth == 2) ? 2 : 3);
        col = (lvl == 1) ? 0x8CD8FFu : ((lvl == 2) ? 0x5CEEA8u : 0xFFA454u);
        buf[0] = 'L';
        buf[1] = (char)('0' + lvl);
        buf[2] = ' ';
        if (pgs > 1) {
            buf[3] = 'P';
            buf[4] = (char)('0' + (pg % 10));
            buf[5] = '/';
            buf[6] = (char)('0' + (pgs % 10));
            buf[7] = 0;
        } else if (depth == OPTION_PICKER) {
            buf[3]='P'; buf[4]='I'; buf[5]='C'; buf[6]='K'; buf[7]=0;
        } else if (depth == 2) {
            buf[3]='K'; buf[4]='E'; buf[5]='Y'; buf[6]='S'; buf[7]=0;
        } else if (depth == 3) {
            buf[3]='A'; buf[4]='C'; buf[5]='T'; buf[6]=0;
        } else {
            buf[3]='I'; buf[4]='T'; buf[5]='E'; buf[6]='M'; buf[7]=0;
        }
    }
    argb_draw_text(&menu_crumb_fld, buf, col, 1);
    if (panel_crumb_img) lv_obj_invalidate(panel_crumb_img);
}

static void draw_panel(uint32_t now, int live, int cp, int l, int r, int lm, int rm, int moving) {
    int view = (page == 1 && live) ? 0 : page;
    if (!view && oldpage <= 0) return;
    if (!panel) {
        panel = make_box(g_ui.root, 500, 0, 480, 272, 0x090e16, 255, 0, 0, 0, 0);
        if (panel) {
            slots[0]        = make_img(panel, 0, 0, NULL);
            panel_rail      = make_box(panel, 500, 0, 152, 182, 0x101724u, 255u, 10u, 1u, 0x2A3F5Fu, 200u);
            panel_card      = make_box(panel, 500, 0, 290, 182, 0x101826u, 255u, 10u, 1u, 0x2A3F5Fu, 200u);
            panel_div       = make_box(panel, 500, 0, 270,   1, 0x344E73u, 200u,  0u, 0u, 0u, 0u);
            panel_val_box   = make_box(panel, 500, 0, 270,  44, 0x172438u, 255u,  8u, 1u, 0x3C608Cu, 220u);
            panel_act_box   = make_box(panel, 500, 0, 136,  26, 0x16312Du, 255u,  6u, 1u, 0x3CA48Bu, 210u);
            panel_bar       = make_box(panel, 500, 0,   3,  28, 0x4CC9FFu, 255u,  2u, 0u, 0u, 0u);
            panel_crumb_box = make_box(panel, 500, 0,  94,  22, 0x18263Au, 255u,  6u, 1u, 0x35547Au, 220u);
            if (panel_crumb_box) panel_crumb_img = make_img(panel_crumb_box, 3, 3, &menu_crumb_fld);
        }
        for (int i = 0; i < 36; i++) last_id[i] = -1;
    }
    if (!panel) return;
    int changed = (view != oldpage || depth != olddepth || cursor != oldrow);
    if (!changed && (int32_t)(now - next_draw) < 0) return;
    if (changed || (now - next_draw) > 66u) next_draw = now;
    next_draw += (view == 1 && now - enter_ms >= 250u) ? 50u : 33u;
    static int last_slide = 500;
    if (view != oldpage) {
        enter_ms = now;
        /* P1 CMA Fix: Drop previous page's full-screen background & sprites BEFORE loading new page */
        if (old_used) release_panel_cache();
        if (!view) {
            if (last_slide != 500) { place(panel, 500, 0); last_slide = 500; }
            oldpage = 0;
            return;
        }
        place(panel, 56, 0);
        last_slide = 56;
    }
    if (!view) { oldpage = 0; return; }

    static int chrome_vis = 0;
    int want_chrome = (view >= 4);
    if (want_chrome != chrome_vis) {
        if (panel_rail)      place(panel_rail,      want_chrome ?  14 : 500, want_chrome ? 52 : 0);
        if (panel_card)      place(panel_card,      want_chrome ? 176 : 500, want_chrome ? 52 : 0);
        if (panel_div)       place(panel_div,       want_chrome ? 186 : 500, want_chrome ? 86 : 0);
        if (panel_crumb_box) place(panel_crumb_box, want_chrome ? 364 : 500, want_chrome ? 57 : 0);
        if (!want_chrome) {
            if (panel_val_box)  place(panel_val_box,  500, 0);
            if (panel_act_box)  place(panel_act_box,  500, 0);
            if (panel_bar)      place(panel_bar,      500, 0);
            if (panel_crow_img) place(panel_crow_img, 500, 0);
            if (panel_cval_img) place(panel_cval_img, 500, 0);
        }
        chrome_vis = want_chrome;
    }

    int duration = profile.opt[OPT_ANIM_FAST] ? 140 : 250;
    int slide = 56 * (256 - ease_elapsed(now - enter_ms, duration)) / 256;
    if (slide != last_slide) {
        place(panel, slide, 0);
        last_slide = slide;
    }

    if (view == 1) {
        wait_page(1, now - enter_ms);
        if (!changed && old_used == 1 && last_id[0] == V_cp) return;
    }
    used = 0;
    sprite(V_cp + view - 1, 0, 0);
    if (view == 2) {
        if (!g_toast_active) sprite(V_state0 + (!online ? 0 : (l == 2 || r == 2) ? 3 : (l || r) ? 2 : 1), 173, 12);
        if (online && profile.opt[OPT_RADAR_SWEEP]) sprite(V_sweep, 178, 92 + (int)((now % 1500u) * 135u / 1500u));
        for (int i = 0; i < 2; i++) {
            int x = i ? 367 : 22, level = i ? r : l, m = i ? rm : lm;
            number(level ? m : -99999, x, 105);
            sprite(V_unit0, x + (m < 10 && level ? 23 : 41), 113);
            number(level ? (int)(i ? AOS_IPC->right_speed_kmh : AOS_IPC->left_speed_kmh) : -99999, x, 181);
            sprite(V_unit1, x + 55, 189);
            if (level) {
                int y = 92 + (m > 25 ? 25 : m) * 105 / (profile.opt[OPT_RADAR_RANGE] ? 40 : 25);
                sprite(level == 2 ? V_target : V_caution, i ? 268 + y / 18 : 188 - y / 18, y);
            }
        }
        sprite(V_val20 + profile.opt[OPT_RADAR_RANGE], 310, 243);
    }
    if (view == 3) {
        int spd_ok = 0, soc_ok = 0;
        int spd01 = read_valid_speed01(&spd_ok);
        int soc_v = read_valid_soc(&soc_ok);
        int32_t raw_pwr = n3_get_exchanged_data(N3_PROP_POWER_WATTS);
        number(spd_ok ? ((spd01 + 5) / 10) : -99999, 30, 93);
        number(soc_ok ? soc_v : -99999, 181, 93);
        int rkm = read_range_km();
        number(rkm >= 0 ? rkm : -99999, 332, 93);
        number((raw_pwr == -1) ? -99999 : (int)(int16_t)(raw_pwr & 0xFFFF), 30, 183);
        sprite(value(9, cp), 180, 186);  /* Gear */
        sprite(value(0, cp), 331, 186);  /* TCS (support + error aware!) */
    }
    if (view >= 4) {
        int total_rows = rows();
        int first = (cursor / 4) * 4, goal = 65 + (cursor - first) * 41;
        if (changed) { focus_from = (view != oldpage || depth != olddepth) ? goal : focus_y; focus_ms = now; }
        focus_y = focus_from + (goal - focus_from) * ease_elapsed(now - focus_ms, duration * 2 / 3) / 256;
        sprite(V_focus, 22, focus_y);

        /* Left active accent bar color-coded by menu depth */
        static uint32_t last_bar_col = 0;
        static int last_bar_y = -1;
        uint32_t bar_col = (view == 5 || depth == 0) ? 0x4CC9FFu
                         : (depth == 4)              ? 0xFF4C4Cu
                         : (depth == OPTION_PICKER || depth == 3) ? 0xFF8C42u
                         : 0x46EE96u;
        if (panel_bar) {
            if (bar_col != last_bar_col) { n3_lv_set_bg_color(panel_bar, bar_col, 255u); last_bar_col = bar_col; }
            if (focus_y + 4 != last_bar_y) { place(panel_bar, 18, focus_y + 4); last_bar_y = focus_y + 4; }
        }
        update_menu_crumb(view, first, total_rows);

        int title = (depth == OPTION_PICKER) ? (V_item0 + option_id)
                  : (view == 5) ? V_sub6
                  : (!depth) ? V_page4
                  : (depth == 1) ? (V_cat0 + cat)
                  : (depth == 2) ? (V_page0 + edit)
                  : (depth == 3) ? (V_key0 + keypos)
                  : V_sub7;
        sprite(title, 188, 57);

        int crow_vis = 0;
        static int last_crow_sel = -1;
        for (int j = first; j < first + 4 && j < total_rows; j++) {
            int id = (depth == OPTION_PICKER) ? option_value(option_id, cp, j)
                   : (view == 5) ? (V_page0 + j)
                   : (!depth) ? (V_cat0 + cat_order[j])
                   : (depth == 1) ? ((cat == 5) ? (V_page0 + j) : (V_item0 + cat_start[cat] + j))
                   : (depth == 2) ? (V_key0 + j + (edit == 4 ? 3 : 0))
                   : (depth == 3) ? (V_act0 + j)
                   : V_val11;
            int ry = 68 + (j - first) * 41;
            if (id == V_CUSTOM_THEME) {
                if (!panel_crow_img) panel_crow_img = make_img(panel, 33, ry + 6, &menu_crow_fld);
                if (panel_crow_img) {
                    int is_sel = (j == cursor) ? 1 : 0;
                    if (is_sel != last_crow_sel) {
                        argb_draw_text(&menu_crow_fld, "CUSTOM THEME", is_sel ? 0xFFFFFFu : 0xA8BAD0u, 0);
                        lv_obj_invalidate(panel_crow_img);
                        last_crow_sel = is_sel;
                    }
                    place(panel_crow_img, 33, ry + 6);
                    crow_vis = 1;
                }
            } else {
                int style = (j == cursor) ? V_selpage0 : V_rowpage0;
                sprite(id == V_ring ? (j == cursor ? V_ring_sel : V_ring_row) : style + (id - V_page0), 31, ry);
            }
            if (depth == OPTION_PICKER) {
                int oi = item_to_opt[option_id];
                if (oi >= 0 && j == profile.opt[oi]) sprite(V_dot, 145, 78 + (j - first) * 41);
            }
        }
        if (!crow_vis && panel_crow_img) place(panel_crow_img, 500, 0);

        int show_val_box = 0, show_act_box = 0, show_cval = 0;
        int val_box_y = 114;

        if (depth == OPTION_PICKER) {
            int cur_val = value(option_id, cp);
            sprite(V_saved, 188, 93);
            show_val_box = 1;
            if (cur_val == V_CUSTOM_THEME) {
                show_cval = 1;
            } else {
                sprite(big(cur_val), 196, 122);
            }
            sprite(V_hint0 + option_id, 188, 168);
            sprite(V_editbar, 0, 242);
        } else if (view == 5) {
            show_val_box = 1;
            val_box_y = 98;
            sprite(big(V_page0 + cursor), 196, 106);
            sprite(V_desc0 + cursor, 188, 156);
        } else if (!depth) {
            show_val_box = 1;
            val_box_y = 94;
            sprite(big(V_cat0 + cat_order[cursor]), 196, 102);
            sprite(V_desc5 + cat_order[cursor], 188, 148);
            if (moving) sprite(V_sub3, 188, 192);
        } else if (depth == 1 && cat != 5) {
            int item = cat_start[cat] + cursor;
            int val_spr = value(item, cp);
            int editable = (item < OS2_VCU_ITEMS) ? (val_spr != V_val24 && val_spr != V_val25 && !moving)
                                                  : (item_limits[item] > 1 || item == 22);
            if (item != 22) sprite(editable ? V_now : V_locked, 188, 93);
            show_val_box = 1;
            if (val_spr == V_CUSTOM_THEME) {
                show_cval = 1;
            } else {
                sprite(big(val_spr), 196, 122);
            }
            sprite(V_hint0 + item, 188, 166);
            if (editable) {
                show_act_box = 1;
                sprite(V_choose, 194, 199);
            }
        } else if (depth == 1) {
            sprite(V_sub0, 188, 104);
        } else if (depth == 2) {
            sprite(V_sub1, 188, 100);
            int pos = cursor + (edit == 4 ? 3 : 0);
            show_val_box = 1;
            val_box_y = 136;
            if (edit == 1 && pos == 7) sprite(V_cp_select, 196, 144);
            else if (pos < OS2_KEYS) sprite(big(V_act0 + profile.map[edit][pos]), 196, 144);
        } else if (depth == 3) {
            sprite(V_sub2, 188, 100);
            show_val_box = 1;
            val_box_y = 136;
            sprite(big(V_act0 + cursor), 196, 144);
        }

        if (panel_val_box) place(panel_val_box, show_val_box ? 186 : 500, show_val_box ? val_box_y : 0);
        if (panel_act_box) place(panel_act_box, show_act_box ? 186 : 500, show_act_box ? 195 : 0);

        if (show_cval) {
            static int last_cval_ready = -1;
            int ready = theme_is_active() ? 1 : 0;
            if (!panel_cval_img) panel_cval_img = make_img(panel, 198, val_box_y + 14, &menu_cval_fld);
            if (panel_cval_img) {
                if (ready != last_cval_ready) {
                    argb_draw_text(&menu_cval_fld,
                                   ready ? "CUSTOM: READY" : "CUSTOM: EMPTY",
                                   ready ? 0x46EE96u : 0xFFA424u, 0);
                    lv_obj_invalidate(panel_cval_img);
                    last_cval_ready = ready;
                }
                place(panel_cval_img, 198, val_box_y + 14);
            }
        } else if (panel_cval_img) {
            place(panel_cval_img, 500, 0);
        }
    }
    for (int i = used; i < old_used; i++) {
        if (slots[i]) {
            drop_slot_cache(i);
            lv_image_set_src(slots[i], NULL);
            place(slots[i], 500, 0);
            sx[i] = 500;
            last_id[i] = -1;
        }
    }
    old_used = used;
    oldrow = cursor;
    olddepth = depth;
    oldpage = view;
}

/* Reserved tail of IPC block (0x4067FFC0..0x4067FFFF).
 * P0-B Key Fix: Consumes AND clears hardkey_code & hardkey_status (stock 0x40048C00/0x40048C12),
 * supports right-handlebar rear custom key (code=9: click=1 -> k=7, long=4 -> k=8),
 * and preserves multimedia key IMU parking/status sync (code=6 -> stock 0x40048B3A..0x40048BC0). */
static void read_keys(int moving) {
#ifdef ASUKA_QEMU
    volatile uint8_t *io = (volatile uint8_t *)0x4067ffc0u;
    uint8_t *data = (uint8_t *)&profile;
    if (io[0] == 0xa5u) {
        int valid = 1;
        for (unsigned i = 0; i < sizeof(profile); i++) {
            uint8_t lim = (i < OS2_PAGES * OS2_KEYS) ? OS2_ACTIONS : opt_limits[i - OS2_PAGES * OS2_KEYS];
            if (io[8 + i] >= lim) valid = 0;
        }
        if (valid) {
            for (unsigned i = 0; i < sizeof(profile); i++) data[i] = io[8 + i];
        }
        open_page(profile.opt[OPT_START_PAGE]);
        io[0] = 0u;
    }
#endif
    int32_t st = n3_get_exchanged_data(N3_PROP_KEY_STATUS);
    int32_t code = n3_get_exchanged_data(N3_PROP_KEY_CODE);
    if ((code > 0 && code < 32) || (st > 0 && st < 16)) {
        /* Stock 0x40048B3A..0x40048BC0: multimedia key (code==6) IMU parking/status side effect */
        if (code == 6) {
            if (st == 3) n3_set_exchanged_data(N3_PROP_IMU_PARKING, 1);
            else if (st == 1) n3_set_exchanged_data(N3_PROP_IMU_PARKING, 0);
            else if (st == 2) n3_set_exchanged_data(N3_PROP_IMU_STATUS, 4);
        }
        int k = -1;
        if (code == 1 || code == 2 || code == 5) {
            if (st == 1) k = (code == 5) ? 2 : (code - 1);
            else if (st == 4) k = (code == 5) ? OS2_KEY_BACK : (code + 2);
            else if (st == 2) k = (code == 5) ? OS2_KEY_MENU : (code + 4);
        } else if (code == 9) {
            /* Right-handlebar rear custom key (stock process_custom_key 0x4002FEB0/0x400300C8) */
            if (st == 1) k = 7;      /* CUSTOM short */
            else if (st == 4) k = 8; /* CUSTOM long */
        }
        /* ALWAYS clear hardkey_code & hardkey_status after consumption (stock 0x40048C00/0x40048C12) */
        n3_set_exchanged_data(N3_PROP_KEY_CODE, 0);
        n3_set_exchanged_data(N3_PROP_KEY_STATUS, 0);
        if (k >= 0) input(k, moving);
    }
#ifdef ASUKA_QEMU
    /* Simulator key injection: 1..11 -> k = 0..10 (includes right-rear custom key 8=short, 9=long) */
    if (io[1] && io[1] <= 11u) {
        input((int)io[1] - 1, moving);
        io[1] = 0u;
    }
    io[2] = (uint8_t)page;
    io[3] = (uint8_t)depth;
    io[4] = (uint8_t)cursor;
    io[5] = (uint8_t)cat;
    for (unsigned i = 0; i < sizeof(profile); i++) io[8 + i] = data[i];
    io[6] = 0x53u; /* 'S' = OS 2.1 (54-byte Profile with right-rear custom key) */
#endif
}
