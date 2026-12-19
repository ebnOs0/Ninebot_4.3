/* Ring HUD uses a separate, clipped parent. The classic HUD stays intact. */
#include "tiles.h"
typedef struct { lv_obj_t *img; int16_t id,x,y,opa; } HudSlot;
static HudSlot hs[55];
static lv_obj_t *hud, *charge[2], *warning_lamps[6];
static int hud_live, hud_level=-1, hud_regen=-1, hud_lamps=-1;
static int prepare_hud(void) {
    if(!hud) return 0;
    for(int i=0;i<55;i++) if(!hs[i].img){
        hs[i].img=make_img(hud,500,0,NULL);
        if(!hs[i].img) return 0;
        hs[i].id=-1; hs[i].x=500; hs[i].opa=255;
    }
    for(int i=0;i<2;i++) if(!charge[i]){
        charge[i]=make_box(hud,500,0,1,7,0xf5f8fc,255,1,0,0,0);
        if(!charge[i]) return 0;
    }
    for(int i=0;i<6;i++) if(!warning_lamps[i]){
        static const char *const small[6]={PFX "small0.png",PFX "small1.png",
            PFX "small2.png",PFX "small3.png",PFX "small4.png",PFX "small5.png"};
        warning_lamps[i]=make_img(hud,500,0,small[i]);
        if(!warning_lamps[i])return 0;
    }
    return 1;
}
static void hide_hud(void){
    if(!hud_live)return;
    place(hud,500,0);
    hud_live=0;
    for(int i=0;i<55;i++)if(hs[i].id>=0){
        lv_image_set_src(hs[i].img,NULL);
        hs[i].id=-1;
    }
    for(int i=0;i<6;i++)place(warning_lamps[i],500,0);
    hud_lamps=-1;
}
static void tile(int n,int id,int x,int y,int opa){
    HudSlot *s=&hs[n];
    if(id<0 || !opa){
        if(s->x!=500){place(s->img,500,0);s->x=500;s->y=0;}
        return;
    }
    if(id!=s->id){
        const void *old=lv_image_get_src(s->img);
        if(old)lv_image_cache_drop(old);
        lv_image_set_src(s->img,tile_path(id));
        s->id=id;
    }
    if(x!=s->x || y!=s->y){ place(s->img,x,y);s->x=x;s->y=y; }
    if(opa!=s->opa){
        lv_obj_set_local_style_prop(s->img,AOS_STYLE_IMAGE_OPA,opa,LV_PART_MAIN);
        s->opa=opa;
    }
}
static void fixed_tile(int n,int id,int opa){tile(n,id,tile_xy[id][0],tile_xy[id][1],opa);}
static void small_value(int n,int v,int x,int suffix){
    int count=v>=100?3:(v<0||v>=10?2:1);
    int div=count==3?100:count==2?10:1;
    for(int i=0;i<3;i++){
        int d=v<0?10:v/div%10;
        tile(n+i,R_num0+d,x-1,246,i<count?255:0);
        if(i<count)x+=d==10?5:8;
        if(div>1) div/=10;
    }
    tile(n+3,R_suffix0+suffix,x+(suffix?2:0),246,255);
}
static void ring_speed(int spd){
    int count=spd<0?0:spd>=100?3:spd>=10?2:1;
    int idx=count==3?10:0, w=0, d[3]={0};
    for(int i=count-1;i>=0;i--){d[i]=idx+spd%10;spd/=10;w+=advances[d[i]];}
    int left=240-w/2;
    for(int i=0;i<3;i++){
        int a=advances[d[i]];
        tile(23+i,R_speed780+d[i],left+a/2-39,85,i<count?255:0);
        left+=a;
    }
}
static int draw_hud(uint32_t now,int gear,int speed,int soc,int range,uint32_t timestamp,
                     int regen,int left,int right,int tcs,int shifted){
    static const int mode[]={0,0,3,3,1,2,0};
    int color=mode[gear];
    /* The dial saturates at 70. Keep the live speed for digits and badge. */
    enum { dial_max=70, silver_end=dial_max*54, color_span=dial_max*46 };
    int v=speed<0?0:speed>dial_max?dial_max:speed;
    static int last_speed=-1,last_color=-1,last_regen=-1;
    int immediate=!hud_live || last_color!=color || last_regen!=regen ||
        ((speed<=0)!=(last_speed<=0)) || (v==dial_max && last_speed<dial_max);
    int refresh=ring_due(now,immediate) && (v>0 || immediate);
    if(refresh){
        /* Only the leading arc tile breathes at steady speed. No wallpaper
           decode, background movement or whole-ring invalidation. */
        int silver=(v*100*8+silver_end/2)/silver_end;
        if(v && !silver)silver=1;
        int colored=v*100<=silver_end?0:((v*100-silver_end)*14+color_span/2)/color_span;
        if(v<dial_max && colored==14) colored=13;
        int pulse=190+(int)wave_smooth_255((now%1000u)*256u/1000u)*65/255;
        for(int i=0;i<8;i++)
            fixed_tile(i,R_silver0+i,i>=silver?0:(!colored && i==silver-1?pulse:255));
        for(int i=0;i<14;i++)
            fixed_tile(8+i,R_rimE0+color*14+i,i>=colored?0:(i==colored-1?pulse:255));
        last_color=color;last_speed=speed;last_regen=regen;
    }
    fixed_tile(22,R_regen,regen?255:0);
    ring_speed(speed);
    fixed_tile(26,R_unit0+regen,255);
    uint32_t age=now-g_gear_anim_ms;
    int badge=shifted && age>=40 && age<140?R_bounce0:
              (speed>=78 && (color==2 || color==3))?R_glow0:R_mode0;
    fixed_tile(27,badge+gear,255);
    fixed_tile(28,R_battery,255);
    small_value(29,soc,242,0); small_value(33,range,286,1);
    char clock[8];fmt_clock(clock,timestamp);
    for(int i=0;i<5;i++){
        int d=clock[i]==':'?11:clock[i]=='-'?10:clock[i]-'0';
        tile(37+i,R_time0+d,13+i*6-(i>2?3:0),6,255);
    }
    int wifi=n3_get_exchanged_data(N3_PROP_WIFI_CONN_STATUS)==2;
    int bt=n3_get_exchanged_data(N3_PROP_BT_BLE_CONN)==1;
    tile(42,R_wifi,190,7,wifi?255:78);
    tile(43,R_bt,210,7,bt?255:78);

    /* No verified READY or RSSI property. Show the actual gear and dim bars. */
    tile(45,R_status0+gear,238,6,255);
    fixed_tile(46,R_cell,255);fixed_tile(47,R_bars,86);
    if(soc!=hud_level || regen!=hud_regen){
        for(int i=0;i<2;i++){
            int width=soc>0?((i?12:54)*soc+50)/100:0;
            n3_lv_set_size(charge[i],width?width:1,i?5:7);
            n3_lv_set_bg_color(charge[i],regen?0x22d3ee:0xf5f8fc,255);
            place(charge[i],width?(i?431:176):500,i?13:252);
        }
        hud_level=soc;hud_regen=regen;
    }
    int pulse=100+(int)wave_smooth_255((now%350)*256/350)*155/255;
    fixed_tile(48,R_side11,left?pulse:0);fixed_tile(49,R_side01,right?pulse:0);
    int slash=shifted && age<200 && speed==0;
    tile(52,R_slashE+color,slash?(int)(age*620/200)-114:500,0,slash?125:0);
    /* Bottom right lights, then two arrows flanking the top status group. Only move changed 18 px icons. */
    static int previous_turns;
    static uint32_t blink_start;
    int turns=(n3_get_exchanged_data(N3_PROP_TURN_LEFT)>0) |
              ((n3_get_exchanged_data(N3_PROP_TURN_RIGHT)>0)<<1);
    if(turns!=previous_turns || !hud_live) blink_start=now;
    previous_turns=turns;
    int bits=lamp_mask | ((now-blink_start)%700u<350u ? turns<<4 : 0);
    if(hud_lamps!=bits){
        static const int x[6]={388,409,430,451,166,296};
        for(int i=0;i<6;i++)if(hud_lamps<0 || ((hud_lamps^bits)&(1<<i)))
            place(warning_lamps[i],(bits&(1<<i))?x[i]:500,i<4?246:6);
        hud_lamps=bits;
    }
    if(tcs>=0){
        int id=53+tcs;
        if(hs[id].id==-1){
            lv_image_set_src(hs[id].img,tcs?PATH_TCS_ON:PATH_TCS_OFF);
            hs[id].id=999;
        }
        if(hs[id].x!=32){place(hs[id].img,32,40);hs[id].x=32;}
    }
    for(int i=0;i<2;i++)if(i!=tcs)tile(53+i,-1,0,0,0);
    if(!hud_live){place(hud,0,0);hud_live=1;}
    return refresh && v>0;
}

