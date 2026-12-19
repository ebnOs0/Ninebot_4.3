/* One writer, GUI task. RTCP APP N3PF v2, 16-byte header and 16 slots.
 * Each slot: BE uptime ms, span ms, GUI calls, wallpaper changes, video
 * updates, longest interval ms, elapsed GUI %, end page, target FPS, encoded system CPU.
 * Elapsed time includes preemption and waits. It is not whole-system CPU. */
typedef struct {
    uint8_t packet[272];
    uint32_t start, previous, busy, gap, calls, wall, video;
    int active;
    uint64_t idle,total;
} PerfWindow;
_Static_assert(sizeof(PerfWindow)<=320, "performance log budget");
static PerfWindow perf;
#include "cpu_idle.h"

static void perf_reset(void) {
    if (perf.active) {
        for (unsigned i=0;i<sizeof perf.packet;i++) perf.packet[i]=0;
        perf.active=0;
        perf.idle=perf.total=0;
    }
    perf.wall=perf.video=0;
}
static void perf16(uint8_t *p,uint32_t x) {
    if (x>65535u) x=65535u;
    p[0]=(uint8_t)(x>>8);
    p[1]=(uint8_t)x;
}
static int perf_tick(uint32_t now,uint32_t end,unsigned view,unsigned rate) {
    uint8_t *b=perf.packet;
    if (!perf.active) {
        b[0]=0x89; b[1]=204; b[3]=67; b[7]=1;
        b[8]='N'; b[9]='3'; b[10]='P'; b[11]='F'; b[12]=2;
        (void)cpu_window(0);
        perf.active=1;
        perf.start=perf.previous=now;
        perf.busy=perf.gap=perf.calls=0;
    }
    uint32_t gap=now-perf.previous;
    perf.previous=now;
    if (gap>perf.gap) perf.gap=gap;
    perf.calls++;
    perf.busy+=end-now;
    uint32_t dt=end-perf.start;
    if (dt<1000u) return 0;
    if (dt>65535u) { perf_reset(); return 0; }
    uint8_t *s=b+16+16*b[13];
    perf16(s,end>>16); perf16(s+2,end&65535u);
    perf16(s+4,dt); perf16(s+6,perf.calls);
    s[8]=perf.wall>255?255:perf.wall;
    s[9]=perf.video>255?255:perf.video;
    perf16(s+10,perf.gap);
    s[12]=perf.busy>=dt?100:(perf.busy*100u+dt/2)/dt;
    s[13]=view; s[14]=rate; s[15]=cpu_window(dt);
    b[13]=(b[13]+1)&15;
    if (b[14]<16) b[14]++;
    perf.start=end;
    perf.busy=perf.gap=perf.calls=perf.wall=perf.video=0;
    return 1;
}
