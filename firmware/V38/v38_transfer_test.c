/* Host harness. Mock only external LVGL, DFS and lwIP entry points. */
#include <assert.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <io.h>
#include <fcntl.h>
#include "theme_format.h"
static ThemeTransferHdr reply;
static int fail_sync, fail_write, fail_rename, fail_close;
static const char *local(const char *p) {
    assert(strncmp(p,"/data/themes/",13)==0);
    return p+13;
}
static int file_open(const char *p,int flags,int mode) {
    return _open(local(p),_O_BINARY|(flags?(_O_CREAT|_O_TRUNC|_O_WRONLY):_O_RDONLY),0600);
}
static int file_rename(const char *a,const char *b) {
    if(fail_rename && !strcmp(a,N3_THEME_STAGING_FILE)) return -1;
    return rename(local(a),local(b));
}
static int file_close(int fd) {
    int r=_close(fd);
    if(fail_close){fail_close=0;return -1;}
    return r;
}
static unsigned char wire[4112];
static int avail,offset;
static int recv_part(void *p,int n) {
    if(n>73)n=73;
    if(n>avail)n=avail;
    memcpy(p,wire+offset,n); offset+=n; avail-=n;
    return n;
}
static int send_reply(const void *p,int n) {memcpy(&reply,p,n);return n;}
#include "theme_loader.h"
#define N3_THEME_ENGINE_H
#define theme_hide() ((void)0)
#define lv_image_cache_drop(p) ((void)0)
#include "theme_net.h"
static unsigned char data[2097152];
static unsigned len;
static void packet(int cmd,unsigned a,unsigned b,unsigned n) {
    ThemeTransferHdr h={N3_THEME_PKT_MAGIC,cmd,0,n,a,b};
    memcpy(wire,&h,16);
    if(n)memcpy(wire+16,data+a,n);
    reply.cmd=0; offset=0;avail=16+n;
    g_tnet.client_fd=3;g_tnet.listen_fd=2;
    for(int i=0;i<100 && avail;i++) theme_net_poll(1234,1,0);
    assert(!avail && reply.magic==N3_THEME_PKT_MAGIC);
}
static void start(void) {
    packet(TCMD_BEGIN_PKG,len,theme_crc32(data,len),0);
    assert(reply.cmd==TCMD_ACK);
}
static void upload(int ok) {
    start();
    for(unsigned i=0;i<len;i+=4096){
        unsigned n=len-i>4096?4096:len-i;
        packet(TCMD_DATA_CHUNK,i,theme_crc32(data+i,n),n);
        assert(reply.cmd==TCMD_ACK && reply.param0==i+n && reply.param1==len);
    }
    packet(TCMD_COMMIT_PKG,len,((ThemeHeader*)data)->theme_id,0);
    assert(reply.cmd==(ok?TCMD_ACK:TCMD_ERR));
    if(ok)assert(reply.param1==((ThemeHeader*)data)->theme_id);
}
static void load(const char *name) {
    FILE *f=fopen(name,"rb");assert(f);
    len=fread(data,1,sizeof(data),f);fclose(f);assert(len>4096);
}
static void check_old(void){
    theme_romfs_close();theme_restore_on_boot();
    assert(g_theme.valid && theme_hdr()->theme_id==0x78c42aad);
    assert(_access(local(N3_THEME_STAGING_FILE),0)!=0);
}
int main(void) {
    load("cyber.rfs");upload(1);check_old();
    unsigned i;
    for(i=4096;i+8<len;i++) if(!memcmp(data+i,"061.png",7))break;
    assert(i+8<len);data[i]='9';upload(0);check_old();
    load("solid.rfs");
    start();packet(TCMD_DATA_CHUNK,0,0,10);assert(reply.cmd==TCMD_ERR);check_old();
    start();packet(TCMD_DATA_CHUNK,1,0,10);assert(reply.cmd==TCMD_ERR);check_old();
    start();packet(TCMD_DATA_CHUNK,0,theme_crc32(data,64),64);
    theme_net_poll(1300,1,1);
    assert(g_tnet.client_fd<0 && g_tnet.listen_fd<0 && g_tnet.stage_fd<0);check_old();
    start();theme_net_poll(13300,1,0);check_old();
    fail_write=1;start();packet(TCMD_DATA_CHUNK,0,theme_crc32(data,64),64);
    assert(reply.cmd==TCMD_ERR);fail_write=0;check_old();
    fail_sync=1;upload(0);fail_sync=0;check_old();
    fail_close=1;upload(0);check_old();
    fail_rename=1;upload(0);fail_rename=0;check_old();
    data[4107]++;upload(0);data[4107]--;check_old();
    upload(1);theme_romfs_close();theme_restore_on_boot();
    assert(g_theme.valid && theme_hdr()->bg_mode==0);
    packet(TCMD_RESET_DEF,0,0,0);assert(reply.cmd==TCMD_ACK && !g_theme.valid);
    puts("PASS Cyber Horizon, fragmented packets, CRC/offset, OTA, timeout, I/O faults, backup, solid, reset");
}

