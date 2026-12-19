/*
 * Custom Theme Loader & Validator (Milestone 3)
 *
 * Uses dedicated LVGL 'U:' ROMFS driver (theme_romfs_drv.h) backed by verified
 * stock TFT 1945 POSIX file symbols. Never touches stock /data/romfs/default.rfs,
 * /data/asuka/asuka_os26.rfs, recovery, BL, or BLE.
 */
#ifndef N3_THEME_LOADER_H
#define N3_THEME_LOADER_H

#include "theme_format.h"
#include "theme_crc.h"
#include "theme_romfs_drv.h"

typedef enum {
    TLOAD_OK            = 0,
    TLOAD_ERR_NO_FILE   = 1,
    TLOAD_ERR_SHORT     = 2,
    TLOAD_ERR_MAGIC     = 3,
    TLOAD_ERR_VERSION   = 4,
    TLOAD_ERR_BOUNDS    = 5,
    TLOAD_ERR_CRC       = 6,
    TLOAD_ERR_MOUNT     = 7,
} ThemeLoadError;

typedef struct {
    uint8_t  raw[N3_THEME_MAX_BIN_BYTES]; /* 4 KiB static staging/active descriptor */
    uint8_t  valid;                       /* 1 when raw[] passed full validation */
    uint8_t  mounted;                     /* 1 when /data/themes/active.rfs is mounted on 'U:' */
    uint8_t  enabled;                     /* 1 when custom theme should render on Home */
    uint8_t  last_err;                    /* ThemeLoadError */
    uint32_t generation;                  /* Incremented on every load/live-layout swap */
} ThemeStore;

static ThemeStore g_theme;

static inline const ThemeHeader *theme_hdr(void) {
    return (const ThemeHeader *)(const void *)g_theme.raw;
}

static inline const ThemeWidgetDesc *theme_widgets(void) {
    return (const ThemeWidgetDesc *)(const void *)(g_theme.raw + sizeof(ThemeHeader));
}

static inline const ThemeRuleDesc *theme_rules(void) {
    const ThemeHeader *h = theme_hdr();
    return (const ThemeRuleDesc *)(const void *)(
        g_theme.raw + sizeof(ThemeHeader) + (uint32_t)h->widget_count * sizeof(ThemeWidgetDesc));
}

/* Strict validation of a theme.bin buffer before activation. Returns TLOAD_OK on pass. */
static int theme_validate_bin(const uint8_t *buf, uint32_t len) {
    if (!buf || len < sizeof(ThemeHeader)) return TLOAD_ERR_SHORT;
    const ThemeHeader *h = (const ThemeHeader *)(const void *)buf;
    if (h->magic != N3_THEME_MAGIC) return TLOAD_ERR_MAGIC;
    if (h->version != N3_THEME_VERSION) return TLOAD_ERR_VERSION;
    if (h->widget_count > N3_THEME_MAX_WIDGETS) return TLOAD_ERR_BOUNDS;
    if (h->rule_count > N3_THEME_MAX_RULES) return TLOAD_ERR_BOUNDS;
    if (h->palette_count > 7u) return TLOAD_ERR_BOUNDS;
    if (h->bg_mode > TBG_ANIM_ROI) return TLOAD_ERR_BOUNDS;
    if (h->bg_fps == 0u || h->bg_fps > 24u) return TLOAD_ERR_BOUNDS;
    if (h->bg_frame_count > N3_THEME_MAX_BG_FRAMES) return TLOAD_ERR_BOUNDS;
    if ((h->bg_mode == TBG_ANIM_FULL || h->bg_mode == TBG_ANIM_ROI) && h->bg_frame_count == 0u) {
        return TLOAD_ERR_BOUNDS;
    }

    uint32_t payload_len = (uint32_t)h->widget_count * sizeof(ThemeWidgetDesc) +
                           (uint32_t)h->rule_count * sizeof(ThemeRuleDesc);
    if (sizeof(ThemeHeader) + payload_len > len ||
        sizeof(ThemeHeader) + payload_len > N3_THEME_MAX_BIN_BYTES) {
        return TLOAD_ERR_SHORT;
    }

    uint32_t calc = theme_crc32(buf + sizeof(ThemeHeader), payload_len);
    if (calc != h->payload_crc32) return TLOAD_ERR_CRC;

    const ThemeWidgetDesc *ws = (const ThemeWidgetDesc *)(const void *)(buf + sizeof(ThemeHeader));
    for (uint32_t i = 0; i < h->widget_count; i++) {
        if (ws[i].type > TWIDGET_BOX) return TLOAD_ERR_BOUNDS;
        if (ws[i].prop_id >= TPROP_COUNT) return TLOAD_ERR_BOUNDS;
        if (ws[i].color_idx != 0xFFu && ws[i].color_idx >= 7u) return TLOAD_ERR_BOUNDS;
        if (ws[i].type == TWIDGET_DIGITS && (ws[i].asset_count == 0u || ws[i].asset_count > 4u)) {
            return TLOAD_ERR_BOUNDS;
        }
        if (ws[i].type == TWIDGET_FRAME_GAUGE && ws[i].asset_count == 0u) {
            return TLOAD_ERR_BOUNDS;
        }
    }
    const ThemeRuleDesc *rs = (const ThemeRuleDesc *)(const void *)(
        buf + sizeof(ThemeHeader) + (uint32_t)h->widget_count * sizeof(ThemeWidgetDesc));
    for (uint32_t i = 0; i < h->rule_count; i++) {
        if (rs[i].widget_idx >= h->widget_count) return TLOAD_ERR_BOUNDS;
        if (rs[i].prop_id >= TPROP_COUNT) return TLOAD_ERR_BOUNDS;
        if (rs[i].op > TOP_BIT) return TLOAD_ERR_BOUNDS;
        if (rs[i].action > TACT_PULSE_OPA) return TLOAD_ERR_BOUNDS;
        if (rs[i].action == TACT_SET_COLOR && ((uint16_t)rs[i].param >= 7u)) {
            return TLOAD_ERR_BOUNDS;
        }
    }
    return TLOAD_OK;
}

/* Hot-apply a validated theme.bin directly in RAM (used by LIVE_LAYOUT drag preview). */
static int __attribute__((unused)) theme_apply_ram(const uint8_t *buf, uint32_t len) {
    int err = theme_validate_bin(buf, len);
    if (err != TLOAD_OK) {
        g_theme.last_err = (uint8_t)err;
        return err;
    }
    for (uint32_t i = 0; i < len && i < N3_THEME_MAX_BIN_BYTES; i++) {
        g_theme.raw[i] = buf[i];
    }
    g_theme.valid = 1u;
    g_theme.enabled = 1u;
    g_theme.last_err = TLOAD_OK;
    g_theme.generation++;
    return TLOAD_OK;
}

static void __attribute__((unused)) theme_disable_to_default(void) {
    g_theme.enabled = 0u;
    g_theme.valid = 0u;
    g_theme.mounted = 0u;
    g_theme.generation++;
}

#ifndef N3_THEME_HOST_TEST
/* Load & mount /data/themes/active.rfs on boot or after wireless hot-upload commit. */
static int theme_icon_ok(unsigned id) {
    if (id>N3_THEME_MAX_ASSETS) return 0;
    static char icon[]="a/000.png";
    icon[2]='0'+id/100; icon[3]='0'+id/10%10; icon[4]='0'+id%10;
    uint32_t off,size;
    uint8_t hdr[24];
    if (!trfs_lookup(icon,&off,&size) || size<24 || size>N3_THEME_MAX_ICON_B ||
        trfs_pread(off,hdr,sizeof(hdr))!=24 || trfs_be32(hdr)!=0x89504e47u ||
        trfs_be32(hdr+4)!=0x0d0a1a0au || trfs_be32(hdr+12)!=0x49484452u) return 0;
    uint32_t w=trfs_be32(hdr+16), h=trfs_be32(hdr+20);
    return w && h && w<=480 && h<=272;
}

static int theme_load_path(const char *path) {
    int32_t fd = n3_posix_open(path, N3_O_RDONLY, 0);
    if (fd < 0) {
        theme_romfs_close();
        g_theme.valid = 0u;
        g_theme.enabled = 0u;
        g_theme.mounted = 0u;
        g_theme.last_err = TLOAD_ERR_NO_FILE;
        return TLOAD_ERR_NO_FILE;
    }

    uint32_t got = 0u;
    while (got < N3_THEME_MAX_BIN_BYTES) {
        int32_t n = n3_posix_read(fd, g_theme.raw + got, N3_THEME_MAX_BIN_BYTES - got);
        if (n <= 0) break;
        got += (uint32_t)n;
    }
    (void)n3_posix_close(fd);

    int err = got == N3_THEME_MAX_BIN_BYTES ? theme_validate_bin(g_theme.raw, got) : TLOAD_ERR_SHORT;
    if (err != TLOAD_OK) {
        theme_romfs_close();
        g_theme.valid = 0u;
        g_theme.enabled = 0u;
        g_theme.mounted = 0u;
        g_theme.last_err = (uint8_t)err;
        return err;
    }

    if (!theme_romfs_open(path)) {
        g_theme.valid = 0u;
        g_theme.enabled = 0u;
        g_theme.mounted = 0u;
        g_theme.last_err = TLOAD_ERR_MOUNT;
        return TLOAD_ERR_MOUNT;
    }

    const ThemeHeader *h = theme_hdr();
    uint32_t off, size;
    static char bg[] = "bg/000.jpg";
    if (h->bg_mode == TBG_ANIM_ROI &&
        (!trfs_lookup("bg/base.jpg", &off, &size) || !size || size > N3_THEME_MAX_STATIC_BG_B)) goto invalid;
    uint32_t frames = h->bg_mode == TBG_SOLID ? 0u : h->bg_mode == TBG_STATIC_FULL ? 1u : h->bg_frame_count;
    for (uint32_t i = 0; i < frames; ++i) {
        bg[3]='0'+i/100; bg[4]='0'+i/10%10; bg[5]='0'+i%10;
        uint8_t sig[2];
        if (!trfs_lookup(bg,&off,&size) || size < 4 ||
            size > (h->bg_mode == TBG_STATIC_FULL ? N3_THEME_MAX_STATIC_BG_B : N3_THEME_MAX_ANIM_FRAME_B) ||
            trfs_pread(off,sig,2)!=2 || sig[0]!=255 || sig[1]!=216 ||
            trfs_pread(off+size-2,sig,2)!=2 || sig[0]!=255 || sig[1]!=217) goto invalid;
    }
    const ThemeWidgetDesc *w=theme_widgets();
    unsigned digits=0;
    for (unsigned i=0;i<h->widget_count;i++,w++) {
        unsigned count=0;
        if (w->type==TWIDGET_ICON) count=1;
        if (w->type==TWIDGET_FRAME_GAUGE) count=w->asset_count;
        if (w->type==TWIDGET_DIGITS) {
            count=(w->flags & TWFLAG_SUFFIX_ASSET)?12:11;
            digits+=w->asset_count+!!(w->flags & TWFLAG_SUFFIX_ASSET)+!!(w->flags & TWFLAG_SHOW_SIGN);
            if (digits>N3_THEME_MAX_DIGITS_POOL) goto invalid;
        }
        for (unsigned j=0;j<count;j++) if (!theme_icon_ok(w->asset_base+j)) goto invalid;
    }
    const ThemeRuleDesc *rule=theme_rules();
    for (unsigned i=0;i<h->rule_count;i++,rule++)
        if (rule->action==TACT_SET_ASSET && !theme_icon_ok((uint32_t)rule->param)) goto invalid;
    g_theme.mounted = 1u;
    g_theme.valid = 1u;
    g_theme.enabled = 1u;
    g_theme.last_err = TLOAD_OK;
    g_theme.generation++;
    return TLOAD_OK;
invalid:
    theme_romfs_close();
    theme_disable_to_default();
    return TLOAD_ERR_MOUNT;
}
#define THEME_BACKUP "/data/themes/previous.rfs"
static int using_backup;
static void theme_restore_on_boot(void) {
    using_backup = 0;
    if (theme_load_path(N3_THEME_FILE) != TLOAD_OK &&
        theme_load_path(THEME_BACKUP) == TLOAD_OK) using_backup = 1;
}
#endif

#endif /* N3_THEME_LOADER_H */

