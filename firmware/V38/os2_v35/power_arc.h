/* CarWithin drawBottomRightPowerArcGauge. Unit vectors scaled by 100,
 * from 0.78 pi to 2.22 pi. No frame allocation or runtime trig. */
static const int8_t arc_xy[97][2]={
    {-77,64},{-80,60},{-83,56},{-85,52},{-88,48},{-90,44},{-92,40},{-94,35},
    {-95,31},{-96,26},{-98,22},{-99,17},{-99,13},{-100,8},{-100,3},{-100,-2},
    {-100,-6},{-99,-11},{-99,-16},{-98,-20},{-97,-25},{-96,-29},{-94,-34},{-92,-38},
    {-90,-43},{-88,-47},{-86,-51},{-84,-55},{-81,-59},{-78,-63},{-75,-66},{-72,-70},
    {-68,-73},{-65,-76},{-61,-79},{-58,-82},{-54,-84},{-50,-87},{-45,-89},{-41,-91},
    {-37,-93},{-32,-95},{-28,-96},{-23,-97},{-19,-98},{-14,-99},{-9,-100},{-5,-100},
    {0,-100},{5,-100},{9,-100},{14,-99},{19,-98},{23,-97},{28,-96},{32,-95},
    {37,-93},{41,-91},{45,-89},{50,-87},{54,-84},{58,-82},{61,-79},{65,-76},
    {68,-73},{72,-70},{75,-66},{78,-63},{81,-59},{84,-55},{86,-51},{88,-47},
    {90,-43},{92,-38},{94,-34},{96,-29},{97,-25},{98,-20},{99,-16},{99,-11},
    {100,-6},{100,-2},{100,3},{100,8},{99,13},{99,17},{98,22},{96,26},
    {95,31},{94,35},{92,40},{90,44},{88,48},{85,52},{83,56},{80,60},
    {77,64},
};

static void arc_dot(int i,int radius,int size,uint32_t rgb) {
    /* Exact fast division by 100 for [0..5100]: (v * 1311) >> 17 == v / 100. */
    int cx=((arc_xy[i][0]*radius+2600)*1311)>>17;
    int cy=((arc_xy[i][1]*radius+2600)*1311)>>17;
    uint32_t px=0xff000000u|rgb;
    if(size==0) {
        if((unsigned)cx<52u && (unsigned)cy<46u) dial_px[cy*52+cx]=px;
        return;
    }
    /* The R19 dial centers stay within [7,45] x [7,38].
       A radius-two brush is exactly 13 stores and needs no clipping. */
    if (radius==19 && size==2) {
        uint32_t *p=dial_px+cy*52+cx;
        p[-104]=p[104]=px;
        p[-53]=p[-52]=p[-51]=p[51]=p[52]=p[53]=px;
        p[-2]=p[-1]=p[0]=p[1]=p[2]=px;
        return;
    }
    int r2=size*size;
    for(int y=-size;y<=size;y++) {
        int py=cy+y;
        if((unsigned)py>=46u) continue;
        uint32_t *row=dial_px+py*52;
        int y2=y*y;
        for(int x=-size;x<=size;x++) {
            int px_i=cx+x;
            if(x*x+y2>r2 || (unsigned)px_i>=52u) continue;
            row[px_i]=px;
        }
    }
}

static void update_power(int w,int sweep,int force,uint32_t now) {
    static int last_w, last_arc=-200;
    static uint32_t last_draw;
    if(!force && sweep<0 && now-last_draw<65u) return;
    last_draw=now;
    int regen=w < -30, mag=w<0?-w:w;
    int level=sweep>=0?sweep*8:regen?mag*96/1000:w>0?w*96/4000:0;
    if(level>96) level=96;
    int arc=regen && sweep<0?-level:level;
    if(force || last_arc!=arc) {
        /* Growing in one direction: repaint the old white endpoint in
           its gradient color, then append the new arc in the same order. */
        int from=0;
        if (!force && last_arc!=-200 &&
            ((last_arc>0 && arc>last_arc) || (last_arc<0 && arc<last_arc))) {
            from=last_arc<0?-last_arc:last_arc;
        } else {
        argb_clear(&dial_fld);
        for(int i=0;i<=96;i++) {
            arc_dot(i,19,2,0x705653u);
            if(i%8==0) for(int r=i%24?24:23;r<=25;r++) arc_dot(i,r,0,0xead9c9u);
        }
        }
        for(int i=from;i<=level && level;i++) {
            uint32_t col=arc<0?lerp_rgb(0x48f598,0x29dfff,i*256/96)
                              :lerp_rgb(0xffc53a,0xff3622,i*256/96);
            arc_dot(arc<0?96-i:i,19,2,col);
        }
        if(level) arc_dot(arc<0?96-level:level,19,2,0xfffdf7);
        lv_obj_invalidate(g_ui.dial);
        last_arc=arc;
    }
    /* Compare the rendered value, including sign and unit. */
    int label=mag<1000?w:(w<0?-1:1)*(1000+(mag+50)/100);
    if(force || last_w!=label) {
        char buf[16],*p=buf;
        if(mag>=1000) fmt_kw_signed(buf,(w<0?-1:1)*((mag+50)/100));
        else {
            if(w<0) *p++='-';
            p=put_uint(p,mag);
            *put_str(p," W")=0;
        }
        argb_draw_text(&kw_fld,buf,regen?0x40f1cf:0xffbd48,1);
        lv_obj_invalidate(g_ui.kw_img);
        last_w=label;
    }
}
