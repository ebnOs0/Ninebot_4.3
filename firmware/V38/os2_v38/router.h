/*
 * Asuka OS 2.1 (V37) UI event reducer, shared between RV32 and native host unit tests.
 *
 * Key indices (k):
 *   Customizable gestures (0..8, stored in profile.map[page][0..8]):
 *     0 = UP short       (code=1, st=1)
 *     1 = DOWN short     (code=2, st=1)
 *     2 = MID short      (code=5, st=1)
 *     3 = UP long        (code=1, st=4)
 *     4 = DOWN long      (code=2, st=4)
 *     5 = UP double      (code=1, st=2)
 *     6 = DOWN double    (code=2, st=2)
 *     7 = CUSTOM short   (code=9, st=1, right-handlebar rear custom key)
 *     8 = CUSTOM long    (code=9, st=4, right-handlebar rear custom key)
 *   Fixed global escape gestures (NEVER overwritable):
 *     9  = MID long      (code=5, st=4) -> Back / Home
 *     10 = MID double    (code=5, st=2) -> Quick Launcher Menu
 */
#define OS2_PAGES       5
#define OS2_KEYS        9
#define OS2_ACTIONS     11
#define OS2_CATS        8
#define OS2_ITEMS       23
#define OS2_VCU_ITEMS   9
#define OS2_KEY_BACK    9
#define OS2_KEY_MENU    10
#define OS2_LOCAL_CNT   9

/* CarPlay handlebar reverse-control actions (sent over RTCP APP PT=204 subtype=7 "N3KY") */
#define CP_CTRL_NONE       0
#define CP_CTRL_PREV       1  /* UP short    -> knobPrevious */
#define CP_CTRL_NEXT       2  /* DOWN short  -> knobNext */
#define CP_CTRL_SELECT     3  /* MID short   -> select */
#define CP_CTRL_BACK       4  /* UP long     -> back */
#define CP_CTRL_HOME       5  /* DOWN long   -> home */
#define CP_CTRL_PLAY_PAUSE 6  /* UP double   -> playPause */
#define CP_CTRL_SIRI       7  /* DOWN double / CUSTOM long -> siri */

typedef struct {
    uint8_t map[OS2_PAGES][OS2_KEYS]; /* 45 bytes */
    uint8_t opt[OS2_LOCAL_CNT];       /* 9 bytes -> total 54 bytes (fits io[8..61]) */
} Profile;

_Static_assert(sizeof(Profile) <= 56, "Profile must fit in IPC tail io[8..63]");

static Profile profile;

/* Persisted local option indices (0..8) */
#define OPT_SPEED_ALERT  0  /* item 10 */
#define OPT_LOW_SOC      1  /* item 11 */
#define OPT_WALLPAPER    2  /* item 12: 0=Dynamic 1=Static 2=Black 3=Ring 4=Custom Theme */
#define OPT_ANIM_FAST    3  /* item 13 */
#define OPT_CP_AUTO_IN   4  /* item 14 */
#define OPT_CP_AUTO_OUT  5  /* item 15 */
#define OPT_RADAR_RANGE  6  /* item 16 */
#define OPT_RADAR_SWEEP  7  /* item 17 */
#define OPT_START_PAGE   8  /* item 21 */

#define WALLPAPER_CUSTOM 4u

/* Map item index (0..22) -> local opt index (0..8), or -1 if VCU/read-only/reset */
static const int8_t item_to_opt[OS2_ITEMS] = {
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, /* 0..8 VCU, 9 gear */
     0,  1,  2,  3,  4,  5,  6,  7,         /* 10..17 local prefs */
    -1, -1, -1,                             /* 18..20 diagnostics */
     8, -1                                  /* 21 startup page, 22 reset */
};

/* Picker option count per item (0 = VCU direct command, 1 = read-only/confirm, >1 = local picker) */
static const uint8_t item_limits[OS2_ITEMS] = {
    0, 0, 0, 0, 0, 0, 0, 0, 0, /* 0..8: VCU configs (TCS, ABS, Regen, Seat, Side, Slope, AutoOff, SoundSw, SoundLvl) */
    1,                         /* 9: gear (read-only) */
    4, 4,                      /* 10..11: speed alert, low soc alert */
    5, 2,                      /* 12..13: wallpaper (0..3 built-in + 4 custom theme), anim speed */
    2, 2,                      /* 14..15: carplay auto enter, auto exit */
    2, 2,                      /* 16..17: radar range, sweep */
    1, 1, 1,                   /* 18..20: ble, video, radar status */
    4, 1                       /* 21: startup page, 22: reset all */
};

static const uint8_t opt_limits[OS2_LOCAL_CNT] = { 4, 4, 5, 2, 2, 2, 2, 2, 4 };

/*
 * Display order (never changes VCU command IDs or stored option indices):
 *   Page 1 (Daily Core):   2=Theme/Wallpaper, 0=Vehicle, 3=CarPlay, 4=Radar
 *   Page 2 (Advanced/Sys): 1=Alerts,          5=Keymap,  6=Diag,    7=Reset
 */
static const uint8_t cat_order[OS2_CATS] = { 2, 0, 3, 4, 1, 5, 6, 7 };
static int category_row(int id) {
    for (int i = 0; i < OS2_CATS; i++) if (cat_order[i] == id) return i;
    return 0;
}
static const uint8_t cat_start[OS2_CATS] = { 0, 10, 12, 14, 16, 0, 18, 21 };
static const uint8_t cat_count[OS2_CATS] = { 10, 2,  2,  2,  2, 5,  3,  2 };

enum { OPTION_PICKER = 5 };
static int option_id;
static int page, depth, cursor, cat, edit, keypos, prev_page, manual_exit, was_live, auto_live;
static int pending_vcu_cmd = -1;
static int pending_cp_ctrl = 0;
static int pending_cp_key = 0;
static uint8_t cp_ctrl_seq = 0;

static int carplay_key_action(int k) {
    switch (k) {
        case 0: return CP_CTRL_PREV;
        case 1: return CP_CTRL_NEXT;
        case 7: /* Live projection only. Offline mapping stays customizable. */
        case 2: return CP_CTRL_SELECT;
        case 3: return CP_CTRL_BACK;
        case 4: return CP_CTRL_HOME;
        case 5: return CP_CTRL_PLAY_PAUSE;
        case 6: return CP_CTRL_SIRI;
        case 8: return (profile.map[1][8] == 5) ? CP_CTRL_SIRI : CP_CTRL_NONE;
        default: return CP_CTRL_NONE;
    }
}

static void defaults(int p) {
    static const uint8_t base[OS2_KEYS] = { 0, 1, 2, 5, 7, 4, 6, 4, 5 };
    for (int i = 0; i < OS2_KEYS; i++) profile.map[p][i] = base[i];
    if (p == 1) profile.map[p][7] = 3; /* CarPlay page: right-rear Custom short -> Home */
    if (p == 2) profile.map[p][2] = 9; /* Radar page: MID short -> toggle range */
}

static void reset_all(void) {
    for (int i = 0; i < OS2_PAGES; i++) defaults(i);
    for (int i = 0; i < OS2_LOCAL_CNT; i++) profile.opt[i] = 0;
    profile.opt[OPT_WALLPAPER] = 3; /* Center ring on cold boot and reset */
    profile.opt[OPT_CP_AUTO_IN] = 1;
    profile.opt[OPT_CP_AUTO_OUT] = 1;
    profile.opt[OPT_RADAR_SWEEP] = 1;
    pending_vcu_cmd = -1;
    pending_cp_ctrl = 0;
    pending_cp_key = 0;
    cp_ctrl_seq = 0;
}

/* Suppression belongs to the phone association, never a JPEG freshness window. */
static int wifi_seen, loss_pending, loss_confirmed;
static uint32_t loss_start;
static void clear_phone_state(void) {
    manual_exit = wifi_seen = loss_pending = loss_confirmed = 0;
}
static int phone_link(int connected, uint32_t now) {
    if (connected) {
        int rejoined = loss_confirmed;
        wifi_seen = 1;
        loss_pending = loss_confirmed = 0;
        if (rejoined) { manual_exit = 0; was_live = 0; }
        return rejoined;
    }
    if (wifi_seen && !loss_confirmed) {
        if (!loss_pending) { loss_pending = 1; loss_start = now; }
        else if ((now - loss_start) >= 1500u) loss_confirmed = 1;
    }
    return 0;
}
static void open_page(int p) {
    if (p < 0 || p > 5) p = 0;
    if (page == 1 && p != 1) manual_exit = 1;
    if (p == 1) manual_exit = 0;
    page = p;
    depth = cursor = 0;
    auto_live = 0;
}

static void link_change(int live) {
    if (!live) {
        if (was_live && page == 1 && auto_live && profile.opt[OPT_CP_AUTO_OUT]) {
            open_page(0);
            manual_exit = 0; /* automatic timeout, not a rider decision */
        }
    } else if (!was_live && !manual_exit && !page && profile.opt[OPT_CP_AUTO_IN]) {
        open_page(1);
        auto_live = 1;
    }
    was_live = live;
}

static int rows(void) {
    if (page == 5) return 5;
    if (!depth) return OS2_CATS;
    if (depth == OPTION_PICKER) return item_limits[option_id];
    if (depth == 1) return cat_count[cat];
    if (depth == 2) return edit == 4 ? (OS2_KEYS - 3 + 1) : (OS2_KEYS + 1);
    if (depth == 3) return OS2_ACTIONS;
    return 1;
}

static void back(void) {
    if (page == 5) { open_page(prev_page); return; }
    if (page != 4 || !depth) { open_page(0); return; }
    if (depth == OPTION_PICKER) { depth = 1; cursor = option_id - cat_start[cat]; return; }
    if (depth == 4) { depth = 1; cursor = 1; return; }
    cursor = (depth == 3) ? (keypos - (edit == 4 ? 3 : 0)) : (depth == 2 ? edit : category_row(cat));
    depth--;
}

static void input(int k, int moving) {
    if (k == OS2_KEY_BACK) { back(); return; }
    if (k == OS2_KEY_MENU) {
        if (page == 5) back();
        else { prev_page = page; open_page(5); cursor = prev_page; }
        return;
    }
    if (k < 0 || k >= OS2_KEYS) return;
    if (page == 5 || (page == 4 && (depth || k < 3))) {
        if (k == 0 || k == 1) {
            int r = rows();
            if (r > 0) cursor = (cursor + r + (k ? 1 : -1)) % r;
            return;
        }
        if (k != 2) return;
        if (page == 5) { open_page(cursor); return; }
        if (moving) return;
        if (!depth) { cat = cat_order[cursor]; cursor = 0; depth = 1; return; }
        if (depth == OPTION_PICKER) {
            int oi = item_to_opt[option_id];
            if (oi >= 0) profile.opt[oi] = (uint8_t)cursor;
            back();
            return;
        }
        if (depth == 4) { reset_all(); open_page(0); return; }
        if (depth == 3) { profile.map[edit][keypos] = (uint8_t)cursor; back(); return; }
        if (depth == 2) {
            keypos = cursor + (edit == 4 ? 3 : 0);
            if (keypos == OS2_KEYS) { defaults(edit); back(); return; }
            cursor = profile.map[edit][keypos];
            depth = 3;
            return;
        }
        if (cat == 5) { edit = cursor; cursor = 0; depth = 2; return; }
        int n = cat_start[cat] + cursor;
        if (n < OS2_VCU_ITEMS) {
            pending_vcu_cmd = n;
            return;
        }
        if (item_limits[n] > 1) {
            int oi = item_to_opt[n];
            option_id = n;
            depth = OPTION_PICKER;
            cursor = (oi >= 0) ? profile.opt[oi] : 0;
            return;
        }
        if (n == 22) { depth = 4; cursor = 0; return; }
        return;
    }
    if (page == 1 && was_live) {
        int ctrl = carplay_key_action(k);
        if (ctrl > 0) {
            pending_cp_ctrl = ctrl;
            pending_cp_key = k;
            cp_ctrl_seq++;
            return;
        }
    }
    int a = profile.map[page][k];
    if (a < 2) open_page((page + (a ? 1 : 3)) % 4);
    else if (a == 2) { prev_page = page; open_page(5); cursor = prev_page; }
    else if (a <= 7) open_page(a - 3);
    else if (a == 8 && !moving) {
        uint8_t lim = theme_is_active() ? opt_limits[OPT_WALLPAPER] : 4u;
        profile.opt[OPT_WALLPAPER] = (uint8_t)((profile.opt[OPT_WALLPAPER] + 1u) % lim);
    }
    else if (a == 9) profile.opt[OPT_RADAR_RANGE] ^= 1u;
}
