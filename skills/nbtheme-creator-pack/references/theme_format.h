/*
 * Ninebot N3 4.3" (480x272) Hot-Loadable Custom Theme Binary Format & Transfer Protocol
 * Shared specification between Firmware (RV32 / LVGL v9.1) and Ninebot_4.3 App (iOS / Android).
 *
 * File layout of /data/themes/active.rfs (Single User Theme Slot, never touches recovery/BL/BLE):
 *   Offset 0 .. 4095    : theme.bin (ThemeHeader + ThemeWidgetDesc[] + ThemeRuleDesc[], zero-padded)
 *   Offset 4096 .. EOF  : Stock-compatible ROMFS image mounted to sub-volume "utheme"
 *                         containing bg/base.jpg, bg/000.jpg.., a/000.png..
 */
#ifndef N3_THEME_FORMAT_H
#define N3_THEME_FORMAT_H

#include <stdint.h>

#define N3_THEME_MAGIC          0x4854334Eu /* "N3TH" little-endian */
#define N3_THEME_VERSION        1u
#define N3_THEME_ROMFS_OFFSET   4096u
#define N3_THEME_MAX_BIN_BYTES  4096u
#define N3_THEME_MAX_WIDGETS    48u
#define N3_THEME_MAX_RULES      96u
#define N3_THEME_MAX_BG_FRAMES  120u
#define N3_THEME_MAX_ASSETS     255u
#define N3_THEME_MAX_DIGITS_POOL 32u

#define N3_THEME_FILE           "/data/themes/active.rfs"
#define N3_THEME_STAGING_FILE   "/data/themes/staging.tmp"
#define N3_THEME_VOL            "utheme"
#define N3_THEME_PFX            "U:"

/* ---------- Vehicle Telemetry Property IDs (Data Binding) ---------- */
typedef enum {
    TPROP_NONE          = 0,  /* Constant / always active */
    TPROP_SPEED_KMH     = 1,  /* 0..199 km/h (smoothed), -1=invalid */
    TPROP_GEAR          = 2,  /* 0=ECO, 1=AST, 2=X1, 3=X2, 4=DRV, 5=SPT, 6=NIL/P */
    TPROP_SOC           = 3,  /* 0..100 %, -1=invalid */
    TPROP_RANGE_KM      = 4,  /* 0..999 km, -1=invalid */
    TPROP_POWER_W       = 5,  /* signed watts (-2000..+6000) */
    TPROP_REGEN         = 6,  /* 0/1 (power < -30 W) */
    TPROP_HOUR          = 7,  /* 0..23, -1=invalid */
    TPROP_MINUTE        = 8,  /* 0..59, -1=invalid */
    TPROP_TURN_L        = 9,  /* 0/1 */
    TPROP_TURN_R        = 10, /* 0/1 */
    TPROP_LAMP_POS      = 11, /* 0/1 position lamp */
    TPROP_LAMP_LOW      = 12, /* 0/1 low beam */
    TPROP_LAMP_HIGH     = 13, /* 0/1 high beam */
    TPROP_LAMP_FOG      = 14, /* 0/1 fog lamp */
    TPROP_CRUISE        = 15, /* 0/1 cruise control */
    TPROP_PARK          = 16, /* 0/1 confirmed parking only */
    TPROP_CHARGING      = 17, /* 0/1 charging */
    TPROP_TCS           = 18, /* -2=unsup, -1=unk, 0=OFF, 1=ON */
    TPROP_FAULT_MASK    = 19, /* bit0=ECU, bit1=ABS, bit2=CHG_ERR, bit3=HIGH_TEMP, bit4=LOW_TEMP */
    TPROP_WIFI_CONN     = 20, /* 0/1 */
    TPROP_BT_CONN       = 21, /* 0/1 */
    TPROP_CP_STATE      = 22, /* 0=standby, 1=linked, 2=live */
    TPROP_RADAR_L_LVL   = 23, /* 0=none, 1=caution, 2=warn */
    TPROP_RADAR_R_LVL   = 24, /* 0=none, 1=caution, 2=warn */
    TPROP_SHIFT_HOLD    = 25, /* 0/1 within 200 ms of gear change */
    TPROP_VOLTAGE_DV    = 26, /* V20-02: battery voltage in 0.1 V (e.g. 793 = 79.3V), -1=invalid */
    TPROP_TRIP_KM10     = 27, /* V20-01: trip distance in 0.1 km (estimated), -1=invalid */
    TPROP_TRIP_MIN      = 28, /* V20-01: trip active riding minutes */
    TPROP_NAV_DIR       = 29, /* OS3.1: compact nav turn dir (0=none,1=straight,2=left,3=right,4=uturn,5=arrive) */
    TPROP_MUSIC_ON      = 30, /* OS3.1: authorized music capsule playing (0/1) */
    TPROP_COUNT
} ThemePropId;

/* ---------- Background Wallpaper Mode ---------- */
typedef enum {
    TBG_SOLID           = 0,  /* Solid RGB fill (bg_color) */
    TBG_STATIC_FULL     = 1,  /* Single static 480x272 bg/000.jpg */
    TBG_ANIM_FULL       = 2,  /* Animated 480x272 bg/000.jpg .. bg/NNN.jpg */
    TBG_ANIM_ROI        = 3,  /* Static base bg/base.jpg + animated ROI rect (x,y,w,h) */
} ThemeBgMode;

/* ---------- Widget Types ---------- */
typedef enum {
    TWIDGET_ICON        = 0,  /* Image / multi-state icon (a/NNN.png) */
    TWIDGET_DIGITS      = 1,  /* Bitmap digits using 11-tile run [asset_base..+10] (0-9, '-') */
    TWIDGET_BAR         = 2,  /* Horizontal/vertical progress bar (value mapped [min..max]) */
    TWIDGET_FRAME_GAUGE = 3,  /* Pre-baked multi-frame arc/needle [asset_base..+count-1] */
    TWIDGET_BOX         = 4,  /* Rounded rectangle card / divider / edge glow */
} ThemeWidgetType;

/* Widget flags */
#define TWFLAG_VISIBLE_INIT   0x01u /* Visible by default */
#define TWFLAG_ALIGN_CENTER   0x02u /* Digits: center-aligned around x */
#define TWFLAG_ALIGN_RIGHT    0x04u /* Digits: right-aligned to x */
#define TWFLAG_BAR_VERTICAL   0x08u /* Bar grows bottom-to-top instead of left-to-right */
#define TWFLAG_SHOW_SIGN      0x10u /* Digits: show '-' when negative */
#define TWFLAG_ZERO_PAD_2     0x20u /* Digits: 2-digit zero pad (e.g. clock HH / MM) */
#define TWFLAG_SUFFIX_ASSET   0x40u /* Digits: append asset_base+11 as unit suffix (%, km) */

/* Header flags */
#define THFLAG_SAFETY_BAR     0x01u /* Keep stock top safety/turn-lamp bar visible */
#define THFLAG_SHIFT_PAUSE    0x02u /* Pause wallpaper animation 200ms on gear shift */
#define THFLAG_CUSTOM_BOOT    0x04u /* V20: Optional custom boot animation in boot/000.jpg.. */
#define THFLAG_FREE_SPEED     0x08u /* OS3.1: Full center layout freedom (skip stock shift badge cover) */
#define N3_THEME_MAX_BOOT_FRAMES 60u

static inline uint8_t theme_boot_frame_count(uint16_t flags, uint8_t reserved0) {
    if (!(flags & THFLAG_CUSTOM_BOOT)) return 0u;
    uint8_t n = (uint8_t)(reserved0 & 0x3Fu);
    return (n <= N3_THEME_MAX_BOOT_FRAMES) ? n : 0u;
}
static inline uint8_t theme_boot_fps_val(uint8_t reserved0) {
    static const uint8_t tbl[4] = { 15u, 20u, 24u, 30u };
    return tbl[(reserved0 >> 6) & 3u];
}

/* ---------- Rule Operators & Actions ---------- */
typedef enum {
    TOP_ALWAYS = 0,
    TOP_EQ     = 1, /* val == threshold */
    TOP_NE     = 2, /* val != threshold */
    TOP_LT     = 3, /* val <  threshold */
    TOP_LE     = 4, /* val <= threshold */
    TOP_GT     = 5, /* val >  threshold */
    TOP_GE     = 6, /* val >= threshold */
    TOP_BIT    = 7, /* (val & threshold) != 0 */
} ThemeRuleOp;

typedef enum {
    TACT_SHOW       = 0, /* Show/hide widget (param: 1=show, 0=hide) */
    TACT_SET_ASSET  = 1, /* Switch ICON asset_id to (uint16_t)param */
    TACT_SET_OPA    = 2, /* Set opacity 0..255 */
    TACT_SET_X      = 3, /* Override X position */
    TACT_SET_Y      = 4, /* Override Y position */
    TACT_SET_COLOR  = 5, /* Switch BOX/BAR color from header palette[param] */
    TACT_BLINK      = 6, /* Blink visibility with period = param ms (50% duty) */
    TACT_PULSE_OPA  = 7, /* Smooth sine pulse opacity [100..255], period = param ms */
} ThemeRuleAction;

/* ---------- Binary File Structures (Packed, Little-Endian) ---------- */

/* 64 bytes */
typedef struct __attribute__((packed)) {
    uint32_t magic;             /* N3_THEME_MAGIC ("N3TH") */
    uint16_t version;           /* N3_THEME_VERSION (1) */
    uint16_t flags;             /* THFLAG_* */
    uint32_t theme_id;          /* Unique hash/ID generated by App */
    uint32_t payload_crc32;     /* IEEE 802.3 CRC32 of widget+rule bytes after header */
    uint8_t  bg_mode;           /* ThemeBgMode */
    uint8_t  bg_fps;            /* Target animation FPS (1..60) */
    uint16_t bg_frame_count;    /* Number of frames in bg/000.jpg.. */
    int16_t  bg_roi_x;          /* ROI X (for TBG_ANIM_ROI) */
    int16_t  bg_roi_y;          /* ROI Y */
    uint16_t bg_roi_w;          /* ROI Width (480 for full) */
    uint16_t bg_roi_h;          /* ROI Height (272 for full) */
    uint32_t bg_color;          /* Solid fallback RGB888 */
    uint8_t  widget_count;      /* 0..N3_THEME_MAX_WIDGETS */
    uint8_t  rule_count;        /* 0..N3_THEME_MAX_RULES */
    uint8_t  palette_count;     /* 0..7 */
    uint8_t  reserved0;         /* Future schema extension */
    uint32_t palette[7];        /* 7 reusable RGB888 accent colors (28 bytes) */
} ThemeHeader;

/* 24 bytes per widget (48 widgets = 1,152 bytes) */
typedef struct __attribute__((packed)) {
    uint8_t  type;              /* ThemeWidgetType */
    uint8_t  prop_id;           /* ThemePropId */
    uint8_t  flags;             /* TWFLAG_* */
    uint8_t  opa;               /* Initial opacity 0..255 */
    int16_t  x;                 /* Position X */
    int16_t  y;                 /* Position Y */
    uint16_t w;                 /* Width (BOX/BAR) or digit advance px (DIGITS) */
    uint16_t h;                 /* Height (BOX/BAR) or radius in high byte for BOX */
    uint16_t asset_base;        /* Starting asset index a/NNN.png */
    uint8_t  asset_count;       /* Frame count for FRAME_GAUGE, or max digits (1..4) for DIGITS */
    uint8_t  color_idx;         /* Palette index (0..6) for BOX/BAR, 0xFF=use color_rgb */
    int16_t  min_val;           /* Minimum telemetry value for BAR / FRAME_GAUGE */
    int16_t  max_val;           /* Maximum telemetry value for BAR / FRAME_GAUGE */
    uint32_t color_rgb;         /* Direct RGB888 color (used if color_idx == 0xFF) */
} ThemeWidgetDesc;

/* 8 bytes per rule (96 rules = 768 bytes) */
typedef struct __attribute__((packed)) {
    uint8_t  widget_idx;        /* Target widget index 0..widget_count-1 */
    uint8_t  prop_id;           /* ThemePropId to evaluate */
    uint8_t  op;                /* ThemeRuleOp */
    uint8_t  action;            /* ThemeRuleAction */
    int16_t  threshold;         /* Comparison threshold */
    int16_t  param;             /* Action parameter */
} ThemeRuleDesc;

_Static_assert(sizeof(ThemeHeader)     == 64u, "ThemeHeader must be 64 bytes");
_Static_assert(sizeof(ThemeWidgetDesc) == 24u, "ThemeWidgetDesc must be 24 bytes");
_Static_assert(sizeof(ThemeRuleDesc)   ==  8u, "ThemeRuleDesc must be 8 bytes");
_Static_assert(sizeof(ThemeHeader) + N3_THEME_MAX_WIDGETS * sizeof(ThemeWidgetDesc) +
               N3_THEME_MAX_RULES * sizeof(ThemeRuleDesc) <= N3_THEME_MAX_BIN_BYTES,
               "theme.bin must fit in 4 KiB header block");

/* ---------- Wireless Hot-Load Transfer Protocol (TCP Port 16870) ---------- */
#define N3_THEME_TCP_PORT           16870u
#define N3_THEME_PKT_MAGIC          0x5054334Eu /* "N3TP" */
#define N3_THEME_MAX_PKG_BYTES      (2u * 1024u * 1024u) /* 2.0 MiB hard cap for active.rfs on vehicle */
#define N3_THEME_MAX_NBTHEME_BYTES  (4u * 1024u * 1024u) /* 4.0 MiB hard cap for cross-platform .nbtheme ZIP */
#define N3_THEME_MAX_STATIC_BG_B    (64u * 1024u)        /* 64 KiB max single 480x272 static JPEG */
#define N3_THEME_MAX_ANIM_FRAME_B   (28u * 1024u)        /* 28 KiB max per dynamic frame JPEG */
#define N3_THEME_MAX_ICON_B         (16u * 1024u)        /* 16 KiB max per widget PNG */

typedef enum {
    TCMD_HELLO       = 0x01, /* Query device status & active theme_id */
    TCMD_BEGIN_PKG   = 0x02, /* Start full .rfs upload: total_size, crc32, theme_id */
    TCMD_DATA_CHUNK  = 0x03, /* Stream chunk at offset (up to 4096 B) */
    TCMD_COMMIT_PKG  = 0x04, /* Verify staging.tmp CRC32 -> rename active.rfs -> hot reload */
    TCMD_RESET_DEF   = 0x05, /* Disable custom theme & restore built-in default immediately */
    TCMD_LIVE_LAYOUT = 0x06, /* Hot-update theme.bin in RAM only (instant drag preview) */
    TCMD_ACK         = 0x80, /* Success reply */
    TCMD_ERR         = 0x81, /* Error reply (status code in param0) */
} ThemeTransferCmd;

/* 16-byte framed packet header over TCP 16870 */
typedef struct __attribute__((packed)) {
    uint32_t magic;             /* N3_THEME_PKT_MAGIC */
    uint8_t  cmd;               /* ThemeTransferCmd */
    uint8_t  flags;             /* Reserved */
    uint16_t payload_len;       /* Length of payload following this header (0..4096) */
    uint32_t param0;            /* Chunk offset / total_size / error_code */
    uint32_t param1;            /* CRC32 / theme_id */
} ThemeTransferHdr;

_Static_assert(sizeof(ThemeTransferHdr) == 16u, "ThemeTransferHdr must be 16 bytes");

#endif /* N3_THEME_FORMAT_H */
