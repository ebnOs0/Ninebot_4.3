/* Re-armable boot intro. No files, timers, busy waits, flash writes or heap per frame.
 * Shares BSS scratch pool with mutually exclusive OTA text overlays to save 28 KiB. */
ARGB_FIELD_BUF(mark, g_px_pool.hud.top.mark, 144, 24);
static lv_obj_t *curtain, *wordmark, *rail_l, *rail_r;
static uint32_t intro_t0;
static int intro_started, intro_visible, intro_ready;

static void intro_rasterize(void) {
    /* Clear and rasterize the five slanted ASUKA glyphs into the shared BSS buffer. */
    argb_clear(&mark_fld);
    for (int y=0; y<24; ++y) {
        for (int x=0; x<144; ++x) {
            int u=x-(23-y)/6;
            if (u<0) continue;
            int glyph=u/29, a=u%29;
            if (a>=23) continue;
            int edge=(a<11 ? 11-a : a-11);
            int ink=0;
            if (glyph==0 || glyph==4) {
                int d=2*edge-y*3/4;
                ink=(d>=-4 && d<=4) || (y>=15 && y<=18 && edge<6);
            } else if (glyph==1) {
                ink=(y<4 || y>=20 || (y>=10 && y<14) ||
                     (a<5 && y<12) || (a>=18 && y>=12));
                if ((a<2 && (y<2 || (y>=12 && y<14))) ||
                    (a>=21 && (y>=22 || (y>=10 && y<12)))) ink=0;
            } else if (glyph==2) {
                ink=(a<5 || a>=18 || y>=20) && (edge+y<32);
            } else if (glyph==3) {
                int v=y<12 ? 11-y : y-12;
                int d=a-6-v;
                ink=a<5 || (d>=-3 && d<=3);
            }
            if (ink) mark_px[y*144+x]=(glyph==4 ? 0xffff5434u : 0xfff4f6f8u);
        }
    }
    if (wordmark) lv_obj_invalidate(wordmark);
}

static void intro_init(lv_obj_t *parent) {
    curtain=make_box(parent,500,0,480,272,0x07090Du,255,0,0,0,0);
    if (!curtain) return;
    wordmark=make_img(curtain,168,124,&mark_fld);
    rail_l=make_box(curtain,0,135,48,2,0xff5434u,255,0,0,0,0);
    rail_r=make_box(curtain,432,135,48,2,0xff5434u,255,0,0,0,0);
    intro_ready=wordmark && rail_l && rail_r;
}

static void intro_stop(void) {
    intro_started=1;
    if (intro_visible) place(curtain,500,0);
    intro_visible=0;
}

static void intro_reset(void) {
    intro_started=0;
    if (intro_visible) place(curtain,500,0);
    intro_visible=0;
}

static void intro_tick(uint32_t now, int unsafe) {
    if (intro_started && !intro_visible) return;
    if (!intro_ready || unsafe) { intro_stop(); return; }
    if (!intro_started) {
        intro_rasterize();
        intro_started=intro_visible=1;
        intro_t0=now;
        place(curtain,0,0);
    }
    uint32_t ms=now-intro_t0;
    if (ms>=920u) { intro_stop(); return; }
    static int settled;
    if (ms<320u) settled=0;
    else if (ms<=720u) {
        if (settled) return;
        settled=1;
    }
    int t=ms<320u ? (int)ms : 320;
    int gap=101*(320-t)*(320-t)/102400;
    int leave=ms>720u ? (int)ms-720 : 0;
    gap+=leave*leave/256;
    place(rail_l,104-gap,135);
    place(rail_r,328+gap,135);
    place(wordmark,168,124+(320-t)*(320-t)/8192-leave/20);
    uint32_t opacity=(uint32_t)t*255u/320u;
    if (leave) opacity=(uint32_t)(200-leave)*255u/200u;
    lv_obj_set_local_style_prop(wordmark,AOS_STYLE_IMAGE_OPA,opacity,LV_PART_MAIN);
    if (!ms || leave) n3_lv_set_bg_color(curtain,0x07090Du,(uint8_t)(255-leave*255/200));
}
