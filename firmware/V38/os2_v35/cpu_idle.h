/* RT-Thread, factory 1945 only. No MMIO, scheduler changes, hook or re-init.
 * 4016cd0e initializes tidle0 at 40426e18. Scheduler callback 400b20f4
 * adds the elapsed timer ticks to outgoing TCB+88, then stores the current
 * switch timestamp at 403cae98. Both values use the same clock domain.
 * Read on the GUI thread, which cannot be the outgoing idle thread. */
#ifdef ASUKA_CPU_TEST
static uint64_t test_idle, test_switch;
static int test_valid=1;
static int cpu_read(uint64_t *idle,uint64_t *total) {
    *idle=test_idle; *total=test_switch; return test_valid;
}
#else
static uint64_t cpu_pair(uintptr_t addr) {
    volatile const uint32_t *p=(volatile const uint32_t *)addr;
    uint32_t lo=p[0],hi=p[1];
    return ((uint64_t)hi<<32)|lo;
}
static int cpu_read(uint64_t *idle,uint64_t *total) {
    const volatile uint8_t *name=(const volatile uint8_t *)0x40426e18u;
    if (*(volatile const uint32_t *)0x4042802cu!=0x400b20f4u ||
        name[0]!='t'||name[1]!='i'||name[2]!='d'||name[3]!='l'||
        name[4]!='e'||name[5]!='0'||name[6]) return 0;
    for (unsigned i=0;i<2;i++) {
        uint64_t first=cpu_pair(0x403cae98u);
        uint64_t sample=cpu_pair(0x40426e70u);
        uint64_t last=cpu_pair(0x403cae98u);
        if (first==last && sample==cpu_pair(0x40426e70u) && last) {
            *idle=sample; *total=last;
            return 1;
        }
    }
    return 0;
}
#endif
/* 0 unavailable, 1..101 encodes 0..100% non-idle scheduler time.
 * Zero baseline forces a full fresh window after invalid samples. */
static uint8_t cpu_window(uint32_t dt) {
    uint64_t idle,total,old_idle=perf.idle,old_total=perf.total;
    if (!cpu_read(&idle,&total)) { perf.total=0; return 0; }
    perf.idle=idle; perf.total=total;
    if (!dt || dt>2500u || !old_total || total<=old_total ||
        idle<old_idle || !idle || total-old_total>0xffffffffu) return 0;
    uint32_t span=(uint32_t)(total-old_total);
    if (span<dt*100u || span>dt*200000u || idle-old_idle>span) return 0;
    uint32_t rest=(uint32_t)(idle-old_idle);
    while (span>40000000u) { span>>=1; rest>>=1; }
    return (uint8_t)(101u-(rest*100u+span/2u)/span);
}
