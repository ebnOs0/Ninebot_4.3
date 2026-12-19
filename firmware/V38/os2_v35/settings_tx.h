/* Stock 1945 VCU setting read/write with genuine RX-driven freshness proof.
 *
 * Verified against stock 1945 RV32 disassembly:
 *   - 0x4002EFBA..0x4002F24C: RX handlers for regs 125, 170, 124, 253, 335
 *   - 0x40042EC0: 5A A5 2-byte register read; 0x40043374: AA 55 reg 335 read
 *   - 0x40043758..0x400439BA: write handlers for all 9 VCU settings
 *   - 0x4017302E: set_exchanged_data invokes desc[(id>>8)&0x7ff].cb_at_8(id, &val)
 *     if non-NULL, and continues normally when cb returns 0.
 *
 * Never mutates display cache to fake vehicle effect; never auto-resends. */

#define N3_SETTING_RX_SLOTS 7
/* Slot mapping:
 *   0: SCREEN_CTL_BOOL2 (0x0800D102, reg 124 - TCS)
 *   1: NB_CTL_BOOL4     (0x0730C402, reg 253 - ABS)
 *   2: APP_SET_DATA     (0x08A0DA04, reg 125 - EnergyRec / Seat / Side / AutoOff)
 *   3: NB_CTL_BOOL7     (0x0740C502, reg 335 - Part EnergyRec)
 *   4: NB_CTL_BOOL2     (0x0720C302, reg 170 - Slope / HAC)
 *   5: SOUND_SW         (0x02484901, BT speaker)
 *   6: SOUND_LVL        (0x04C89901, BT speaker) */
static const uint32_t setting_rx_props[N3_SETTING_RX_SLOTS] = {
    N3_PROP_SCREEN_CTL_BOOL2,
    N3_PROP_NB_CTL_BOOL4,
    N3_PROP_APP_SET_DATA,
    N3_PROP_NB_CTL_BOOL7,
    N3_PROP_NB_CTL_BOOL2,
    N3_PROP_SOUND_SW,
    N3_PROP_SOUND_LVL,
};
static volatile uint32_t setting_rx_seq[N3_SETTING_RX_SLOTS];

typedef int (*n3_prop_filter_fn)(uint32_t prop_id, uint32_t *val_ptr);
#ifndef N3_SETTINGS_HOST_TEST
typedef void (*n3_pack_frame_fn)(const void *hdr, const void *payload, uint32_t plen,
                                 void *out_buf, uint16_t *out_len,
                                 uint32_t proto, uint32_t head1, uint32_t head2);
typedef void (*n3_uart_tx_fn)(uint32_t port, const void *buf, uint32_t len);

#define n3_pack_frame ((n3_pack_frame_fn)0x40179032u)
#define n3_uart_tx    ((n3_uart_tx_fn)0x4019C6D8u)

#endif
static n3_prop_filter_fn setting_orig_cb[N3_SETTING_RX_SLOTS];


static int setting_rx_observer(uint32_t prop_id, uint32_t *val_ptr) {
    for (int s = 0; s < N3_SETTING_RX_SLOTS; s++) {
        if (setting_rx_props[s] == prop_id) {
            int rc=setting_orig_cb[s] ? setting_orig_cb[s](prop_id,val_ptr) : 0;
            if (!rc && val_ptr) setting_rx_seq[s]++;
            return rc;
        }
    }
    return 0;
}

#ifndef N3_SETTINGS_HOST_TEST
static int setting_hooks_installed;
static void install_setting_rx_hooks(void) {
    if (setting_hooks_installed) return;
    volatile uint32_t *mgr = (volatile uint32_t *)0x40435340u;
    uint32_t tbl_addr = mgr[156u / 4u];
    uint16_t count = *(volatile uint16_t *)(0x40435340u + 164u);
    if (tbl_addr < 0x40000000u || tbl_addr >= 0x42000000u || count < 220u || count > 1024u) return;
    for (int s = 0; s < N3_SETTING_RX_SLOTS; s++) {
        uint32_t idx = (setting_rx_props[s] >> 8) & 0x7FFu;
        if (idx >= count) continue;
        volatile uint32_t *entry = (volatile uint32_t *)(tbl_addr + idx * 24u);
        if (entry[1] != setting_rx_props[s]) continue;
        uint32_t cur_cb = entry[2];
        if (cur_cb != (uint32_t)(uintptr_t)setting_rx_observer) {
            setting_orig_cb[s] = (n3_prop_filter_fn)(uintptr_t)cur_cb;
            entry[2] = (uint32_t)(uintptr_t)setting_rx_observer;
        }
    }
    setting_hooks_installed = 1;
}

/* Exact stock 0x40043374: AA 55 extended 2-byte read for part-energy reg 335 (0x014F). */
static void read_setting_word_exp(uint16_t reg) {
    uint32_t hdr[2] = { 0x00910123u, (uint32_t)reg };
    uint8_t payload = 2u;
    uint8_t out_buf[24];
    uint16_t out_len = 0u;
    for (unsigned i = 0; i < sizeof(out_buf); i++) out_buf[i] = 0u;
    n3_pack_frame(hdr, &payload, 1u, out_buf, &out_len, 5u, 0xAAu, 0x55u);
    if (out_len > 0u && out_len <= sizeof(out_buf)) n3_uart_tx(0u, out_buf, out_len);
}
#else
static void install_setting_rx_hooks(void) {}
#endif

static int setting_rx_slot(int item) {
    switch (item) {
        case 0: return 0; /* TCS -> SCREEN_CTL_BOOL2 */
        case 1: return 1; /* ABS -> NB_CTL_BOOL4 */
        case 2: return (n3_get_exchanged_data(N3_PROP_IS_PART_ENERGY) == 1) ? 3 : 2;
        case 3: case 4: case 6: return 2; /* APP_SET_DATA */
        case 5: return 4; /* Slope -> NB_CTL_BOOL2 */
        case 7: return 5; /* Sound switch */
        case 8: return 6; /* Sound level */
        default: return -1;
    }
}

/* Returns register index for 5A A5 read (1..255), 335 for AA 55 extended read, 0 if unpolled (sound wave). */
static int setting_index(int item) {
    static const uint16_t ids[9] = { 124u, 253u, 125u, 125u, 125u, 170u, 125u, 0u, 0u };
    if ((unsigned)item >= 9u) return 0;
    if (item == 2) {
        int32_t part = n3_get_exchanged_data(N3_PROP_IS_PART_ENERGY);
        if (part == 1) return 335;
        if (part == 0) return 125;
        return -1; /* unknown part-energy mode: block poll & write */
    }
    return (int)ids[item];
}

static void poll_setting_reg(int reg) {
    if (reg == 335) read_setting_word_exp(335u);
    else if (reg > 0 && reg <= 255) read_setting_word((uint16_t)reg);
}

/* Canonical raw setting state (used for pre-write consistency & post-write readback comparison).
 *   item 0 (TCS):   bit 13 of SCREEN_CTL_BOOL2 (0=ON, 1=OFF; stock 0x400433D0/0x400438AA)
 *   item 1 (ABS):   ABS_ONOFF (0=ON, 1=OFF; stock 0x40043424/0x400438D6)
 *   item 2 (Regen): 0=OFF, 1=Weak, 2=Strong
 *   item 3 (Seat):  DISABLE_SEAT (0=ON, 1=OFF)
 *   item 4 (Side):  DISABLE_SIDE (0=ON, 1=OFF)
 *   item 5 (Slope): SLOPE_ONOFF (0=OFF, 1=ON)
 *   item 6 (Auto):  AUTO_SHUTDOWN (0=OFF, 1=ON)
 *   item 7 (SndSw): SOUND_SW (0=OFF, 1=ON)
 *   item 8 (SndLv): 0=Low(<=0x21), 1=Mid(<=0x43), 2=High(>0x43) */
static int setting_state(int item) {
    switch (item) {
        case 0: {
            if (n3_get_exchanged_data(N3_PROP_TCS_SUPPORT) != 1) return -1;
            int32_t v = n3_get_exchanged_data(N3_PROP_SCREEN_CTL_BOOL2);
            return (v < 0 || v >= 65535) ? -1 : ((v >> 13) & 1);
        }
        case 1: {
            if (n3_get_exchanged_data(N3_PROP_ABS_SUPPORT) != 1) return -1;
            int32_t w = n3_get_exchanged_data(N3_PROP_NB_CTL_BOOL4);
            int32_t v = n3_get_exchanged_data(N3_PROP_ABS_ONOFF);
            if (w < 0 || w >= 65535 || (unsigned)v > 1u || ((w >> 14) & 1) != v) return -1;
            return (int)v;
        }
        case 2: {
            int32_t part = n3_get_exchanged_data(N3_PROP_IS_PART_ENERGY);
            if (part == 1) {
                int32_t w = n3_get_exchanged_data(N3_PROP_NB_CTL_BOOL7);
                int32_t v = n3_get_exchanged_data(N3_PROP_S_ENERGY_RECOVER);
                if (w < 0 || w >= 65535 || (unsigned)v > 2u || ((w >> 8) & 3) != v) return -1;
                return (int)v;
            }
            if (part == 0) {
                int32_t w = n3_get_exchanged_data(N3_PROP_APP_SET_DATA);
                int32_t v = n3_get_exchanged_data(N3_PROP_ENERGY_RECOVER);
                if (w < 0 || (w & 65535) == 65535 || (unsigned)v > 2u || ((w >> 3) & 3) != v) return -1;
                return (int)v;
            }
            return -1;
        }
        case 3: {
            if (n3_get_exchanged_data(N3_PROP_SEAT_SUPPORT) != 1) return -1;
            int32_t w = n3_get_exchanged_data(N3_PROP_APP_SET_DATA);
            int32_t v = n3_get_exchanged_data(N3_PROP_DISABLE_SEAT);
            if (w < 0 || (w & 65535) == 65535 || (unsigned)v > 1u || ((w >> 9) & 1) != v) return -1;
            return (int)v;
        }
        case 4: {
            int32_t w = n3_get_exchanged_data(N3_PROP_APP_SET_DATA);
            int32_t v = n3_get_exchanged_data(N3_PROP_DISABLE_SIDE);
            if (w < 0 || (w & 65535) == 65535 || (unsigned)v > 1u || ((w >> 8) & 1) != v) return -1;
            return (int)v;
        }
        case 5: {
            if (n3_get_exchanged_data(N3_PROP_SLOPE_SUPPORT) != 1) return -1;
            int32_t w = n3_get_exchanged_data(N3_PROP_NB_CTL_BOOL2);
            int32_t v = n3_get_exchanged_data(N3_PROP_SLOPE_ONOFF);
            if (w < 0 || w >= 65535 || (unsigned)v > 1u || ((w >> 9) & 1) != v) return -1;
            return (int)v;
        }
        case 6: {
            int32_t w = n3_get_exchanged_data(N3_PROP_APP_SET_DATA);
            int32_t v = n3_get_exchanged_data(N3_PROP_AUTO_SHUTDOWN);
            if (w < 0 || (w & 65535) == 65535 || (unsigned)v > 1u || ((w >> 2) & 1) != v) return -1;
            return (int)v;
        }
        case 7: {
            if (n3_get_exchanged_data(N3_PROP_BT_SPK_INSTALL) != 1) return -1;
            int32_t v = n3_get_exchanged_data(N3_PROP_SOUND_SW);
            return ((unsigned)v <= 1u) ? (int)v : -1;
        }
        case 8: {
            if (n3_get_exchanged_data(N3_PROP_BT_SPK_INSTALL) != 1) return -1;
            int32_t v = n3_get_exchanged_data(N3_PROP_SOUND_LVL);
            if (v < 0 || v >= 255) return -1;
            return (v <= 0x21) ? 0 : ((v <= 0x43) ? 1 : 2);
        }
        default: return -1;
    }
}

/* Execute verified stock VCU configuration command (stationary + fresh + consistent ONLY). */
static int send_setting(int item, int before) {
    if (setting_state(item) != before || before < 0) return 0;
    switch (item) {
        case 0: { /* TCS (stock 0x400438AA: screen_ctl_fun_bool2 bit 13 -> 0x92, 0x7C) */
            uint16_t w = (uint16_t)(n3_get_exchanged_data(N3_PROP_SCREEN_CTL_BOOL2) & 0xFFFF);
            uint16_t nxt = before ? (uint16_t)(w & ~0x2000u) : (uint16_t)(w | 0x2000u);
            n3_set_ctl_fun_bool(nxt, 0x92u, 0x7Cu);
            break;
        }
        case 1: { /* ABS (stock 0x400438D6: nb_ctl_bool4 bit 14 -> 0x92, 0xFD) */
            uint16_t w = (uint16_t)(n3_get_exchanged_data(N3_PROP_NB_CTL_BOOL4) & 0xFFFF);
            uint16_t nxt = before ? (uint16_t)(w & ~0x4000u) : (uint16_t)(w | 0x4000u);
            n3_set_ctl_fun_bool(nxt, 0x92u, 0xFDu);
            break;
        }
        case 2: { /* Energy recovery (stock 0x400437E4 / 0x40043838) */
            if (n3_get_exchanged_data(N3_PROP_IS_PART_ENERGY) == 1) {
                uint16_t w = (uint16_t)(n3_get_exchanged_data(N3_PROP_NB_CTL_BOOL7) & 0xFFFF);
                uint16_t nxt = (before == 0) ? (uint16_t)((w & ~0x0200u) | 0x0100u)
                             : (before == 1) ? (uint16_t)((w & ~0x0100u) | 0x0200u)
                                             : (uint16_t)(w & ~0x0300u);
                n3_set_ctl_fun_bool_exp(nxt, 0x92u, 0x014Fu);
            } else {
                uint16_t w = (uint16_t)(n3_get_exchanged_data(N3_PROP_APP_SET_DATA) & 0xFFFF);
                uint16_t nxt = (before == 0) ? (uint16_t)((w & ~0x0010u) | 0x0008u)
                             : (before == 1) ? (uint16_t)((w & ~0x0008u) | 0x0010u)
                                             : (uint16_t)(w & ~0x0018u);
                n3_set_ctl_fun_bool(nxt, 0x92u, 0x7Du);
            }
            break;
        }
        case 3: { /* Seat sensor (stock 0x40043758: app_set_data bit 0x0200 -> 0x92, 0x7D) */
            uint16_t w = (uint16_t)(n3_get_exchanged_data(N3_PROP_APP_SET_DATA) & 0xFFFF);
            uint16_t nxt = before ? (uint16_t)(w & ~0x0200u) : (uint16_t)(w | 0x0200u);
            n3_set_ctl_fun_bool(nxt, 0x92u, 0x7Du);
            break;
        }
        case 4: { /* Side stand sensor (stock 0x4004379E: app_set_data bit 0x0100 -> 0x92, 0x7D) */
            uint16_t w = (uint16_t)(n3_get_exchanged_data(N3_PROP_APP_SET_DATA) & 0xFFFF);
            uint16_t nxt = before ? (uint16_t)(w & ~0x0100u) : (uint16_t)(w | 0x0100u);
            n3_set_ctl_fun_bool(nxt, 0x92u, 0x7Du);
            break;
        }
        case 5: { /* Slope / HAC (stock 0x40043912: nb_ctl_bool2 bit 0x0200 -> 0x92, 0xAA) */
            uint16_t w = (uint16_t)(n3_get_exchanged_data(N3_PROP_NB_CTL_BOOL2) & 0xFFFF);
            uint16_t nxt = before ? (uint16_t)(w & ~0x0200u) : (uint16_t)(w | 0x0200u);
            n3_set_ctl_fun_bool(nxt, 0x92u, 0xAAu);
            break;
        }
        case 6: { /* Auto shutdown (stock 0x400427A4: app_set_data bit 0x04 -> 0x92, 0x7D + 0x40031558) */
            uint16_t w = (uint16_t)(n3_get_exchanged_data(N3_PROP_APP_SET_DATA) & 0xFFFF);
            if (!before) {
                n3_set_ctl_fun_bool((uint16_t)(w | 0x0004u), 0x92u, 0x7Du);
                n3_set_shutdown_time(1000u);
            } else {
                n3_set_ctl_fun_bool((uint16_t)(w & ~0x0004u), 0x92u, 0x7Du);
            }
            break;
        }
        case 7: { /* Sound wave switch (stock 0x40043992) */
            n3_set_sound_wave(0u, before ? 0u : 1u, 0u);
            break;
        }
        case 8: { /* Sound wave level (stock 0x40043950: 0x10 / 0x31 / 0x53) */
            uint32_t nxt = (before == 0) ? 0x31u : ((before == 1) ? 0x53u : 0x10u);
            n3_set_sound_wave(1u, nxt, 0u);
            break;
        }
        default: return 0;
    }
    return 1;
}

static int setting_focus = -1, waiting = -1, requested;
static int write_slot = -1, focus_slot = -1, fresh_seen, write_has_cooldown;
static uint32_t last_query, last_write, last_rx_ms, last_tick_ms;
static uint32_t focus_base_seq, last_seen_seq, write_base_seq;
static int issued;

static int setting_is_fresh(int item, uint32_t now) {
    int reg = setting_index(item);
    if (reg < 0) return 0;
    if (reg == 0) return setting_state(item) >= 0; /* Sound wave: no stock reg poll */
    if (item != setting_focus || !fresh_seen) return 0;
    return (now - last_rx_ms) <= 1500u;
}

static void stop_settings(void) {
    /* Preserve last_write & write_has_cooldown across page exit to block quick re-entry duplicate writes! */
    setting_focus = waiting = pending_vcu_cmd = focus_slot = -1;
    fresh_seen = 0;
    issued = 0;
}

static void tick_settings(int item, int allowed, uint32_t now) {
    install_setting_rx_hooks();
    last_tick_ms = now;
    int cmd = pending_vcu_cmd;
    pending_vcu_cmd = -1;
    if (!allowed || (unsigned)item >= 9u) {
        if (cmd >= 0) trigger_toast("VCU LOCKED", 0xff9824, now);
        stop_settings();
        return;
    }

    int slot = setting_rx_slot(item);
    if (setting_focus != item || focus_slot != slot) {
        setting_focus = item;
        focus_slot = slot;
        fresh_seen = 0;
        issued = 0;
        if (slot >= 0) {
            focus_base_seq = setting_rx_seq[slot];
            last_seen_seq = focus_base_seq;
        }
    }

    /* Observe genuine VCU RX updates (even when value unchanged!) */
    if (slot >= 0) {
        uint32_t cur_seq = setting_rx_seq[slot];
        if (cur_seq != last_seen_seq) {
            last_seen_seq = cur_seq;
            last_rx_ms = now;
            if (cur_seq != focus_base_seq) fresh_seen = 1;
        }
    }

    /* No cross-register confirmation if the energy mode changes mid-write. */
    if (waiting >= 0 && (setting_rx_slot(waiting)!=write_slot || setting_index(waiting)<0)) {
        trigger_toast("CHECK VCU DATA", 0xff9824, now);
        stop_settings();
        return;
    }
    int poll_item = (waiting >= 0) ? waiting : item;
    if (!issued || (now - last_query) >= 310u) {
        int reg = setting_index(poll_item);
        if (reg > 0) poll_setting_reg(reg);
        last_query = now;
        issued = 1;
    }

    if (waiting >= 0) {
        int wslot = write_slot;
        uint32_t wseq = (wslot >= 0) ? setting_rx_seq[wslot] : 0u;
        int got_post_write_rx = (wslot >= 0) && (wseq != write_base_seq);
        if ((now - last_write) >= 2400u) {
            trigger_toast("NO VCU REPLY", 0xff9824, now);
            waiting = -1;
            /* Require a brand-new fresh readback before any retry click */
            if (slot >= 0) {
                focus_base_seq = setting_rx_seq[slot];
                last_seen_seq = focus_base_seq;
                fresh_seen = 0;
            }
        } else if (got_post_write_rx && setting_state(waiting) == requested) {
            trigger_toast(waiting == 0 ? "TCS UPDATED" : waiting == 5 ? "SLOPE UPDATED" : "SETTING UPDATED",
                          0x57e6c1, now);
            waiting = -1;
            /* Only mark current focus fresh if the confirmed write belongs to the focused RX slot. */
            if (slot >= 0 && slot == wslot) {
                last_seen_seq = setting_rx_seq[slot];
                last_rx_ms = now;
                fresh_seen = 1;
            }
        }
        return;
    }

    if (cmd != item) return;

    /* Block rapid duplicate writes across page exit / re-entry */
    if (write_has_cooldown && (now - last_write) < 1200u) {
        trigger_toast("WAIT COOLDOWN", 0xff9824, now);
        return;
    }

    /* Require proven fresh RX reply (NOT just elapsed time!) */
    if (!setting_is_fresh(item, now)) {
        trigger_toast("WAIT VCU REPLY", 0xff9824, now);
        return;
    }

    int before = setting_state(item);
    if (before < 0) {
        trigger_toast("CHECK VCU DATA", 0xff9824, now);
        return;
    }

    /* Capture write_base_seq BEFORE TX so post-write confirmation requires a genuinely new RX packet */
    write_slot = slot;
    write_base_seq = (slot >= 0) ? setting_rx_seq[slot] : 0u;
    if (!send_setting(item, before)) {
        trigger_toast("CHECK VCU DATA", 0xff9824, now);
        return;
    }
    requested = (before + 1) % ((item == 2 || item == 8) ? 3 : 2);
    waiting = item;
    last_write = last_query = now;
    write_has_cooldown = 1;
    trigger_toast("WAIT FOR VCU", 0xffbd48, now);
}
