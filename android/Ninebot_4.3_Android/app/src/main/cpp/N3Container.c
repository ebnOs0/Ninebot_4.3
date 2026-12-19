#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include "N3ContainerBase.h"
static uint32_t n3word(const uint8_t *p) {
    return (uint32_t)p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16)|((uint32_t)p[3]<<24);
}
static int zeros(const uint8_t *p, size_t n) {
    for(size_t i=0;i<n;i++) if(p[i]) return 0;
    return 1;
}
static int resource(const uint8_t *p) {
    if(memcmp(p,"/data/",6)) return 0;
    size_t i=6, start=6;
    for(;i<80 && p[i];i++) {
        unsigned c=p[i];
        if(c=='/') {
            if(i==start || p[i-1]=='.') return 0;
            start=i+1;
        } else if(c=='.') {
            if(i==start || p[i-1]=='.') return 0;
        } else if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')||c=='_'||c=='-')) return 0;
    }
    if(i==80 || i-start<5 || !zeros(p+i,80-i)) return 0;
    return !memcmp(p+i-4,".rfs",4) || !memcmp(p+i-4,".ttf",4);
}
// Decode in a private scratch copy. Reject unknown headers, hidden entries and unaccounted bytes.
int n3InspectOTA(uint8_t *p, size_t n) {
    if(n<136 || n>28u*1024*1024 || n%8) return -1;
    uint32_t a=0,b=0,sum=0,k[4];
    for(size_t pos=0;pos<n;pos+=8) {
        if(!(pos%1024)) {
            uint8_t page[16];
            for(unsigned j=0;j<16;j++) page[j]=(uint8_t)(n3base[j]+j*(pos/1024));
            for(unsigned j=0;j<4;j++) k[j]=n3word(page+4*j);
        }
        uint32_t x=n3word(p+pos),y=n3word(p+pos+4),l=x,r=y;
        for(uint32_t t=0xc6ef3720u;t;t-=0x9e3779b9u) {
            r-=((l<<4)+k[2])^(l+t)^((l>>5)+k[3]);
            l-=((r<<4)+k[0])^(r+t)^((r>>5)+k[1]);
        }
        l^=a; r^=b; a=x; b=y;
        memcpy(p+pos,&l,4); memcpy(p+pos+4,&r,4);
        sum+=l;
        if(pos+8<n) sum+=r;
        else if(r!=~((sum<<16)|(sum>>16))) return -2;
    }
    n-=4;
    uint32_t table[256];
    for(unsigned i=0;i<256;i++) {
        uint32_t v=i;
        for(int j=0;j<8;j++) v=(v>>1)^((v&1)?0xedb88320u:0u);
        table[i]=v;
    }
    size_t off=0;
    for(int count=1;count<=128;count++) {
        if(off>n || n-off<128) return -3;
        uint8_t *h=p+off;
        size_t len=n3word(h+12),next=n3word(h+20);
        if(!memcmp(h,"RAW4BLE",7) || !memcmp(h,"RAW BL",6)) return -4;
        if(n3word(h+24)!=128 || !zeros(h+44,4) || !len || len>n-off-128) return -3;
        if(count==1 && !memcmp(h,"RAW TFT\0\0\0\0",12)) {
            if(!zeros(h+48,80) || len<512 || len>6*1024*1024 || n3word(h+128)!=0xedfe0dd0u) return -3;
        } else if(count>1 && !memcmp(h,"RAW TFATFS\0",12)) {
            if(!resource(h+48)) return -4;
            for(size_t prior=0; prior<off; prior=n3word(p+prior+20))
                if(!memcmp(h+48,p+prior+48,80)) return -3;
        } else return -4;
        uint32_t crc=~0u;
        for(size_t i=0;i<len;i++) crc=(crc>>8)^table[(crc^h[128+i])&255];
        if(~crc!=n3word(h+16)) return -2;
        size_t end=off+128+len;
        if(!next) return n-end<8 && zeros(p+end,n-end) ? count : -3;
        if(next!=((end+127)&~(size_t)127) || next>=n || !zeros(p+end,next-end)) return -3;
        off=next;
    }
    return -3;
}
