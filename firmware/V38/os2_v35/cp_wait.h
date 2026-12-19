/* Native 6px status light. No animation timer or full-page redraw. */
static lv_obj_t *cp_status;
static int cp_light=-1;
static void wait_page(int show,uint32_t elapsed) {
    if (!show) {
        if (cp_light>=0) place(cp_status,500,0);
        cp_light=-1;
        return;
    }
    if (!cp_status && slots[0]) cp_status=make_box(panel,500,0,6,6,0x36dc73u,255,3,0,0,0);
    if (!cp_status) return;
    if (cp_light<0) place(cp_status,167,202);
    unsigned t=elapsed%2000u;
    if(t>1000u) t=2000u-t;
    t=t*256u/1000u;
    int alpha=71+(int)((t*t*(768u-2u*t)*184u)>>24);
    if (alpha!=cp_light) {
        n3_lv_set_bg_color(cp_status,0x36dc73u,(uint8_t)alpha);
        cp_light=alpha;
    }
}

/* Children travel off-screen with the video on exit, standby or recovery.
   The stock video buffer remains live throughout. Never delay key handling. */
static lv_obj_t *cp_leaf[2];
static int cp_offset=240,cp_active;
static uint8_t cp_key;
static uint32_t cp_step;
static void cp_reveal(uint32_t now,uint32_t entered,int safe,uint8_t key,int first) {
    if (!first && !cp_active) return;
    uint32_t elapsed=first?0:now-entered;
    uint32_t duration=profile.opt[OPT_ANIM_FAST]?210u:330u;
    if (first) {
        cp_active=safe && N3_NAVI_FRAME_DIRTY!=0;
        cp_key=key;
        cp_step=now-25u;
        if (cp_active) for (int i=0;i<2;i++) {
            if (cp_leaf[i]) continue;
            uint32_t c=0x52e694u;
            lv_obj_t *o=make_box(g_ui.carwithin_img,500,0,240,272,
                                 0x000000u,246,0,0,0,0);
            if (!o) { cp_active=0; break; }
            cp_leaf[i]=o;
            make_box(o,i?0:230,0,10,272,c,16,0,0,0,0);
            make_box(o,i?0:237,0,3,272,c,48,0,0,0,0);
            make_box(o,i?0:239,0,1,272,0xb0ffcfu,218,0,0,0,0);
        }
    }
    if (elapsed>=duration || !safe || cp_key!=key) cp_active=0;
    int x=240;
    if (cp_active) {
        if (now-cp_step<24u) return;
        cp_step=now;
        unsigned t=elapsed*256u/duration;
        x=3+(int)(237u*t*t*(768u-2u*t)>>24);
    }
    if (x==cp_offset) return;
    cp_offset=x;
    place(cp_leaf[0],-x,0);
    place(cp_leaf[1],240+x,0);
}
