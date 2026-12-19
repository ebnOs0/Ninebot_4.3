/*
 * Custom Theme Modular LVGL v9.1 Rendering Engine (Milestone 2)
 *
 * - Completely isolated clipped container `theme_root` (zero interference with Classic/Ring/OTA/CarPlay).
 * - Lazy LVGL allocation: creates zero widgets until a valid custom theme is actually loaded.
 * - Full per-widget diff caching: zero redundant LVGL invalidations or PNG decodes.
 * - Strict CMA cleanup: releases all image sources & drops cache on hide / page switch / CarPlay / OTA.
 */
#ifndef N3_THEME_ENGINE_H
#define N3_THEME_ENGINE_H

#include "theme_loader.h"

/* ---------- Compact Path Formatters (Zero .rodata Bloat) ---------- */
static const char *theme_asset_path(uint16_t id) {
    static char buf[16] = N3_THEME_PFX "a/000.png";
    _Static_assert(sizeof(N3_THEME_PFX "a/") - 1u == 4u, "theme asset prefix");
    buf[4] = (char)('0' + (id / 100u) % 10u);
    buf[5] = (char)('0' + (id / 10u) % 10u);
    buf[6] = (char)('0' + id % 10u);
    return buf;
}

static const char *theme_bg_path(uint16_t idx) {
    static char buf[16] = N3_THEME_PFX "bg/000.jpg";
    _Static_assert(sizeof(N3_THEME_PFX "bg/") - 1u == 5u, "theme bg prefix");
    buf[5] = (char)('0' + (idx / 100u) % 10u);
    buf[6] = (char)('0' + (idx / 10u) % 10u);
    buf[7] = (char)('0' + idx % 10u);
    return buf;
}

/* ---------- Pure Rule Evaluator (Shared with Host Unit Tests) ---------- */
typedef struct {
    uint8_t  vis;
    uint8_t  opa;
    int16_t  x, y;
    uint16_t asset;
    uint32_t color;
} ThemeResolvedState;

static int theme_eval_cond(int32_t val, uint8_t op, int16_t thr) {
    switch (op) {
        case TOP_ALWAYS: return 1;
        case TOP_EQ:     return val == (int32_t)thr;
        case TOP_NE:     return val != (int32_t)thr;
        case TOP_LT:     return val <  (int32_t)thr;
        case TOP_LE:     return val <= (int32_t)thr;
        case TOP_GT:     return val >  (int32_t)thr;
        case TOP_GE:     return val >= (int32_t)thr;
        case TOP_BIT:    return (val & (int32_t)(uint16_t)thr) != 0;
        default:         return 0;
    }
}

static uint32_t theme_widget_base_color(const ThemeHeader *h, const ThemeWidgetDesc *w) {
    if (w->color_idx < 7u) return h->palette[w->color_idx];
    return w->color_rgb & 0x00FFFFFFu;
}

static void theme_resolve_widget(const ThemeHeader *h, const ThemeWidgetDesc *w,
                                 uint8_t widx, const ThemeRuleDesc *rules,
                                 const int32_t props[TPROP_COUNT], uint32_t now_ms,
                                 ThemeResolvedState *out) {
    out->vis   = (w->flags & TWFLAG_VISIBLE_INIT) ? 1u : 0u;
    out->opa   = w->opa;
    out->x     = w->x;
    out->y     = w->y;
    out->asset = w->asset_base;
    out->color = theme_widget_base_color(h, w);

    for (uint32_t r = 0; r < h->rule_count; r++) {
        const ThemeRuleDesc *rd = &rules[r];
        if (rd->widget_idx != widx) continue;
        int32_t pv = (rd->prop_id < TPROP_COUNT) ? props[rd->prop_id] : 0;
        if (!theme_eval_cond(pv, rd->op, rd->threshold)) continue;

        switch (rd->action) {
            case TACT_SHOW:
                out->vis = rd->param ? 1u : 0u;
                break;
            case TACT_SET_ASSET:
                out->asset = (uint16_t)rd->param;
                break;
            case TACT_SET_OPA:
                out->opa = (uint8_t)(rd->param < 0 ? 0 : (rd->param > 255 ? 255 : rd->param));
                break;
            case TACT_SET_X:
                out->x = rd->param;
                break;
            case TACT_SET_Y:
                out->y = rd->param;
                break;
            case TACT_SET_COLOR:
                if ((uint16_t)rd->param < 7u) out->color = h->palette[rd->param];
                break;
            case TACT_BLINK: {
                uint32_t period = (rd->param >= 100) ? (uint32_t)rd->param : 700u;
                out->vis = ((now_ms % period) < (period >> 1)) ? 1u : 0u;
                break;
            }
            case TACT_PULSE_OPA: {
                uint32_t period = (rd->param >= 100) ? (uint32_t)rd->param : 1000u;
                uint32_t phase = (now_ms % period) * 256u / period;
                /* Quantize to 8-step opacity to minimize LVGL alpha-blend churn */
#ifndef N3_THEME_HOST_TEST
                uint32_t wv = wave_smooth_255(phase);
#else
                uint32_t wv = (phase < 128u) ? (phase * 2u) : ((255u - phase) * 2u);
#endif
                uint32_t opa = 100u + (wv * 155u) / 255u;
                out->opa = (uint8_t)(opa & ~7u);
                break;
            }
            default:
                break;
        }
    }
}

#ifndef N3_THEME_HOST_TEST

/* ---------- Runtime LVGL Object Pool & Diff Caches ---------- */
typedef struct {
    lv_obj_t *obj;
    int16_t   last_x, last_y, last_w, last_h;
    int16_t   last_asset;
    int16_t   last_opa;
    uint32_t  last_col;
    uint8_t   kind;        /* 0=none, 1=img, 2=box */
    uint8_t   digit_off;   /* Start index in d_slots[] for TWIDGET_DIGITS */
    uint8_t   digit_cap;   /* Allocated slots in d_slots[] */
} ThemeSlot;

typedef struct {
    lv_obj_t *img;
    int16_t   last_id, last_x, last_y, last_opa;
} ThemeDigitSlot;

typedef struct {
    lv_obj_t       *root;
    lv_obj_t       *bg_base;
    lv_obj_t       *bg_anim;
    ThemeSlot       w[N3_THEME_MAX_WIDGETS];
    ThemeDigitSlot  d[N3_THEME_MAX_DIGITS_POOL];
    uint32_t        applied_gen;
    uint32_t        last_bg_ms;
    uint16_t        bg_idx;
    uint8_t         live;
    uint8_t         built;
} ThemeEngine;

static ThemeEngine g_te;
static lv_obj_t *theme_other[N3_THEME_MAX_WIDGETS];

static inline int theme_is_active(void) {
    return g_theme.valid && g_theme.enabled;
}

static void theme_init(lv_obj_t *parent) {
    if (g_te.root || !parent) return;
    g_te.root = make_box(parent, 500, 0, 480, 272, 0x000000u, 255u, 0, 0, 0, 0);
    if (!g_te.root) return;
    lv_obj_set_local_style_prop(g_te.root, AOS_STYLE_CLIP_CORNER, 1u, LV_PART_MAIN);
}

static void theme_reset_slot_cache(ThemeSlot *s) {
    s->last_x = 0x7FFF;
    s->last_y = 0x7FFF;
    s->last_w = -1;
    s->last_h = -1;
    s->last_asset = -1;
    s->last_opa = -1;
    s->last_col = 0xFFFFFFFFu;
}

static void theme_hide(void) {
    if (!g_te.live) return;
    g_te.live = 0u;
    if (g_te.root) place(g_te.root, 500, 0);
    if (g_te.bg_base) { lv_image_set_src(g_te.bg_base, NULL); place(g_te.bg_base, 500, 0); }
    if (g_te.bg_anim) { lv_image_set_src(g_te.bg_anim, NULL); place(g_te.bg_anim, 500, 0); }
    for (uint32_t i = 0; i < N3_THEME_MAX_WIDGETS; i++) {
        if (g_te.w[i].obj) {
            if (g_te.w[i].kind == 1u) lv_image_set_src(g_te.w[i].obj, NULL);
            place(g_te.w[i].obj, 500, 0);
            theme_reset_slot_cache(&g_te.w[i]);
        }
    }
    for (uint32_t i = 0; i < N3_THEME_MAX_DIGITS_POOL; i++) {
        if (g_te.d[i].img) {
            lv_image_set_src(g_te.d[i].img, NULL);
            place(g_te.d[i].img, 500, 0);
            g_te.d[i].last_id = -1;
            g_te.d[i].last_x = 500;
            g_te.d[i].last_opa = -1;
        }
    }
    lv_image_cache_drop(NULL);
}

static int theme_prepare_layout(void) {
    if (!g_te.root || !theme_is_active()) return 0;
    if (!g_te.bg_base) g_te.bg_base = make_img(g_te.root, 500, 0, NULL);
    if (!g_te.bg_anim) g_te.bg_anim = make_img(g_te.root, 500, 0, NULL);
    if (!g_te.bg_base || !g_te.bg_anim) return 0;

    const ThemeHeader *h = theme_hdr();
    const ThemeWidgetDesc *ws = theme_widgets();

    n3_lv_set_bg_color(g_te.root, h->bg_color, 255u);
    uint8_t d_cursor = 0u;

    for (uint32_t i = 0; i < N3_THEME_MAX_WIDGETS; i++) {
        ThemeSlot *s = &g_te.w[i];
        theme_reset_slot_cache(s);
        s->digit_off = 0u;
        s->digit_cap = 0u;
        if (i >= h->widget_count) {
            if (s->obj) {
                if (s->kind == 1u) lv_image_set_src(s->obj, NULL);
                place(s->obj, 500, 0);
            }
            continue;
        }
        uint8_t need_kind = (ws[i].type == TWIDGET_BOX || ws[i].type == TWIDGET_BAR) ? 2u :
                            (ws[i].type == TWIDGET_DIGITS ? 0u : 1u);
        if (need_kind == 0u) {
            /* TWIDGET_DIGITS uses shared digit tile pool */
            if (s->obj) place(s->obj, 500, 0);
            uint8_t need_d = ws[i].asset_count;
            if (ws[i].flags & TWFLAG_SHOW_SIGN) need_d++;
            if (ws[i].flags & TWFLAG_SUFFIX_ASSET) need_d++;
            if (d_cursor + need_d <= N3_THEME_MAX_DIGITS_POOL) {
                s->digit_off = d_cursor;
                s->digit_cap = need_d;
                for (uint8_t k = 0; k < need_d; k++) {
                    if (!g_te.d[d_cursor + k].img) {
                        g_te.d[d_cursor + k].img = make_img(g_te.root, 500, 0, NULL);
                        if (!g_te.d[d_cursor + k].img) return 0;
                    }
                    g_te.d[d_cursor + k].last_id = -1;
                    g_te.d[d_cursor + k].last_x = 500;
                    g_te.d[d_cursor + k].last_opa = -1;
                }
                d_cursor += need_d;
            }
        } else {
            /* Reuse existing LVGL object if kind matches, else create once */
            if (!s->obj || s->kind != need_kind) {
                if (s->obj) place(s->obj, 500, 0);
                lv_obj_t *reuse = theme_other[i];
                theme_other[i] = s->obj;
                s->obj = reuse ? reuse : (need_kind == 2u)
                    ? make_box(g_te.root, 500, 0, 1, 1, 0x000000u, 255u, 0, 0, 0, 0)
                    : make_img(g_te.root, 500, 0, NULL);
                if (!s->obj) return 0;
                s->kind = need_kind;
            }
        }
    }
    /* Hide any remaining unused digit slots */
    for (uint32_t k = d_cursor; k < N3_THEME_MAX_DIGITS_POOL; k++) {
        if (g_te.d[k].img) {
            lv_image_set_src(g_te.d[k].img, NULL);
            place(g_te.d[k].img, 500, 0);
            g_te.d[k].last_id = -1;
            g_te.d[k].last_x = 500;
        }
    }
    g_te.applied_gen = g_theme.generation;
    g_te.bg_idx = 0u;
    g_te.last_bg_ms = 0u;
    g_te.built = 1u;
    return 1;
}

static void theme_set_digit_tile(ThemeDigitSlot *ds, int16_t asset_id, int16_t x, int16_t y, uint8_t opa) {
    if (!ds->img) return;
    if (asset_id < 0 || opa == 0u) {
        if (ds->last_x != 500) { place(ds->img, 500, 0); ds->last_x = 500; }
        return;
    }
    if (ds->last_id != asset_id) {
        const void *old = lv_image_get_src(ds->img);
        if (old) lv_image_cache_drop(old);
        lv_image_set_src(ds->img, theme_asset_path((uint16_t)asset_id));
        ds->last_id = asset_id;
    }
    if (ds->last_x != x || ds->last_y != y) {
        place(ds->img, x, y);
        ds->last_x = x;
        ds->last_y = y;
    }
    if (ds->last_opa != (int16_t)opa) {
        lv_obj_set_local_style_prop(ds->img, AOS_STYLE_IMAGE_OPA, opa, LV_PART_MAIN);
        ds->last_opa = (int16_t)opa;
    }
}

static void theme_render_digits(ThemeSlot *s, const ThemeWidgetDesc *w,
                                const ThemeResolvedState *st, int32_t val) {
    if (s->digit_cap == 0u) return;
    if (!st->vis || st->opa == 0u) {
        for (uint8_t k = 0; k < s->digit_cap; k++) {
            theme_set_digit_tile(&g_te.d[s->digit_off + k], -1, 500, 0, 0u);
        }
        return;
    }
    int16_t toks[6];
    uint8_t cnt = 0u;
    int max_d = (w->asset_count > 4u) ? 4 : (int)w->asset_count;

    if (val < 0 && !(w->flags & TWFLAG_SHOW_SIGN)) {
        /* Invalid sentinel (e.g. -1 SOC/speed): render "--" */
        toks[cnt++] = (int16_t)(w->asset_base + 10u);
        toks[cnt++] = (int16_t)(w->asset_base + 10u);
    } else {
        int neg = (val < 0);
        uint32_t mag = neg ? (uint32_t)(-val) : (uint32_t)val;
        if (neg && (w->flags & TWFLAG_SHOW_SIGN)) {
            toks[cnt++] = (int16_t)(w->asset_base + 10u);
        }
        uint8_t tmp[5];
        int nd = 0;
        do { tmp[nd++] = (uint8_t)(mag % 10u); mag /= 10u; } while (mag && nd < max_d);
        if ((w->flags & TWFLAG_ZERO_PAD_2) && nd < 2 && max_d >= 2) tmp[nd++] = 0u;
        for (int j = nd - 1; j >= 0 && cnt < s->digit_cap; j--) {
            toks[cnt++] = (int16_t)(w->asset_base + tmp[j]);
        }
    }
    if ((w->flags & TWFLAG_SUFFIX_ASSET) && cnt < s->digit_cap) {
        toks[cnt++] = (int16_t)(w->asset_base + 11u);
    }

    int adv = (w->w > 0u) ? (int)w->w : 12;
    int total_w = (int)cnt * adv;
    int start_x = (int)st->x;
    if (w->flags & TWFLAG_ALIGN_CENTER) start_x -= total_w / 2;
    else if (w->flags & TWFLAG_ALIGN_RIGHT) start_x -= total_w;

    for (uint8_t k = 0; k < s->digit_cap; k++) {
        if (k < cnt) {
            theme_set_digit_tile(&g_te.d[s->digit_off + k], toks[k],
                                 (int16_t)(start_x + (int)k * adv), st->y, st->opa);
        } else {
            theme_set_digit_tile(&g_te.d[s->digit_off + k], -1, 500, 0, 0u);
        }
    }
}

/* Main per-frame renderer for active custom theme. Returns 1 if wallpaper frame advanced. */
static int theme_render(uint32_t now_ms, const int32_t props[TPROP_COUNT], int force) {
    if (!theme_is_active()) { theme_hide(); return 0; }
    if (!g_te.built || g_te.applied_gen != g_theme.generation) {
        if (!theme_prepare_layout()) { theme_hide(); return 0; }
        force = 1;
    }

    const ThemeHeader *h = theme_hdr();
    const ThemeWidgetDesc *ws = theme_widgets();
    const ThemeRuleDesc *rs = theme_rules();
    int wall_step = 0;

    if (!g_te.live || force) {
        place(g_te.root, 0, 0);
        n3_lv_set_bg_color(g_te.root, h->bg_color, 255u);
        if (h->bg_mode == TBG_SOLID) {
            place(g_te.bg_base, 500, 0);
            place(g_te.bg_anim, 500, 0);
        } else if (h->bg_mode == TBG_STATIC_FULL) {
            n3_lv_set_size(g_te.bg_base, 480, 272);
            lv_image_set_src(g_te.bg_base, theme_bg_path(0u));
            place(g_te.bg_base, 0, 0);
            place(g_te.bg_anim, 500, 0);
        } else if (h->bg_mode == TBG_ANIM_FULL) {
            place(g_te.bg_base, 500, 0);
            n3_lv_set_size(g_te.bg_anim, 480, 272);
            lv_image_set_src(g_te.bg_anim, theme_bg_path(g_te.bg_idx));
            place(g_te.bg_anim, 0, 0);
            g_te.last_bg_ms = now_ms;
        } else if (h->bg_mode == TBG_ANIM_ROI) {
            n3_lv_set_size(g_te.bg_base, 480, 272);
            lv_image_set_src(g_te.bg_base, N3_THEME_PFX "bg/base.jpg");
            place(g_te.bg_base, 0, 0);
            n3_lv_set_size(g_te.bg_anim, h->bg_roi_w, h->bg_roi_h);
            lv_image_set_src(g_te.bg_anim, theme_bg_path(g_te.bg_idx));
            place(g_te.bg_anim, h->bg_roi_x, h->bg_roi_y);
            g_te.last_bg_ms = now_ms;
        }
        g_te.live = 1u;
    }

    /* Dynamic wallpaper cadence + optional 200ms gear-shift anti-flicker hold */
    if ((h->bg_mode == TBG_ANIM_FULL || h->bg_mode == TBG_ANIM_ROI) && h->bg_frame_count > 1u) {
        int paused = (h->flags & THFLAG_SHIFT_PAUSE) && (props[TPROP_SHIFT_HOLD] != 0);
        uint32_t period_ms = 1000u / (uint32_t)h->bg_fps;
        if (!paused && (now_ms - g_te.last_bg_ms) >= period_ms) {
            uint32_t steps = (now_ms - g_te.last_bg_ms) / period_ms;
            g_te.bg_idx = (uint16_t)((g_te.bg_idx + steps) % h->bg_frame_count);
            g_te.last_bg_ms += steps * period_ms;
            const void *prev = lv_image_get_src(g_te.bg_anim);
            if (prev) lv_image_cache_drop(prev);
            lv_image_set_src(g_te.bg_anim, theme_bg_path(g_te.bg_idx));
            wall_step = 1;
        }
    }

    /* Render all widgets with full diff caching */
    for (uint32_t i = 0; i < h->widget_count; i++) {
        const ThemeWidgetDesc *w = &ws[i];
        ThemeSlot *s = &g_te.w[i];
        ThemeResolvedState st;
        theme_resolve_widget(h, w, (uint8_t)i, rs, props, now_ms, &st);
        int32_t val = (w->prop_id < TPROP_COUNT) ? props[w->prop_id] : 0;

        if (w->type == TWIDGET_DIGITS) {
            theme_render_digits(s, w, &st, val);
            continue;
        }
        if (!s->obj) continue;
        if (!st.vis || st.opa == 0u) {
            if (s->last_x != 500) { place(s->obj, 500, 0); s->last_x = 500; }
            continue;
        }

        if (w->type == TWIDGET_ICON || w->type == TWIDGET_FRAME_GAUGE) {
            uint16_t aid = st.asset;
            if (w->type == TWIDGET_FRAME_GAUGE && w->asset_count > 1u) {
                int32_t span = (int32_t)w->max_val - (int32_t)w->min_val;
                int32_t cl = val;
                if (span > 0) {
                    if (cl < w->min_val) cl = w->min_val;
                    if (cl > w->max_val) cl = w->max_val;
                    uint32_t idx = (uint32_t)(cl - w->min_val) * (uint32_t)(w->asset_count - 1u) / (uint32_t)span;
                    aid = (uint16_t)(w->asset_base + idx);
                }
            }
            if (s->last_asset != (int16_t)aid) {
                const void *old = lv_image_get_src(s->obj);
                if (old) lv_image_cache_drop(old);
                lv_image_set_src(s->obj, theme_asset_path(aid));
                s->last_asset = (int16_t)aid;
            }
            if (s->last_x != st.x || s->last_y != st.y) {
                place(s->obj, st.x, st.y);
                s->last_x = st.x; s->last_y = st.y;
            }
            if (s->last_opa != (int16_t)st.opa) {
                lv_obj_set_local_style_prop(s->obj, AOS_STYLE_IMAGE_OPA, st.opa, LV_PART_MAIN);
                s->last_opa = (int16_t)st.opa;
            }
        } else if (w->type == TWIDGET_BOX || w->type == TWIDGET_BAR) {
            int16_t rw = (int16_t)w->w;
            int16_t rh = (w->type == TWIDGET_BOX) ? (int16_t)(w->h & 0xFFu) : (int16_t)w->h;
            int16_t rx = st.x, ry = st.y;
            if (w->type == TWIDGET_BAR) {
                int32_t span = (int32_t)w->max_val - (int32_t)w->min_val;
                int32_t cl = val;
                if (span > 0) {
                    if (cl < w->min_val) cl = w->min_val;
                    if (cl > w->max_val) cl = w->max_val;
                    int32_t num = cl - w->min_val;
                    if (w->flags & TWFLAG_BAR_VERTICAL) {
                        int16_t fh = (int16_t)((num * (int32_t)rh + span / 2) / span);
                        ry = (int16_t)(st.y + (rh - fh));
                        rh = fh;
                    } else {
                        rw = (int16_t)((num * (int32_t)rw + span / 2) / span);
                    }
                }
            }
            if (rw <= 0 || rh <= 0) {
                if (s->last_x != 500) { place(s->obj, 500, 0); s->last_x = 500; }
                continue;
            }
            if (s->last_w != rw || s->last_h != rh) {
                n3_lv_set_size(s->obj, rw, rh);
                if (w->type == TWIDGET_BOX && (w->h >> 8)) {
                    lv_obj_set_local_style_prop(s->obj, AOS_STYLE_RADIUS, (uint32_t)(w->h >> 8), LV_PART_MAIN);
                }
                s->last_w = rw; s->last_h = rh;
            }
            if (s->last_x != rx || s->last_y != ry) {
                place(s->obj, rx, ry);
                s->last_x = rx; s->last_y = ry;
            }
            if (s->last_col != st.color || s->last_opa != (int16_t)st.opa) {
                n3_lv_set_bg_color(s->obj, st.color, st.opa);
                s->last_col = st.color; s->last_opa = (int16_t)st.opa;
            }
        }
    }
    return wall_step;
}

#endif /* !N3_THEME_HOST_TEST */
#endif /* N3_THEME_ENGINE_H */
