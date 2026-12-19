/*
 * Dedicated LVGL v9.1 Read-Only ROMFS Driver on Drive Letter 'U' (Milestone 3)
 *
 * Why a dedicated 'U:' driver instead of stock n3_lv_fs_romfs_mount (0x401C4310)?
 *   1. Stock 1945 ROMFS table (0x404A3D4C) has ONLY 2 slots:
 *        slot 0 = /data/romfs/default.rfs (stock)
 *        slot 1 = /data/asuka/asuka_os26.rfs ("asuka")
 *      Mounting a 3rd volume on 'R:' returns -19 (-ENODEV)!
 *   2. Registering drive 'U:' via verified lv_fs_drv_init (0x401C987A) and
 *      lv_fs_drv_register (0x401C9884) lets "R:asuka/..." and "U:..." coexist 100%
 *      simultaneously with zero slot contention.
 *   3. Atomic wireless hot-reload simply closes our single fd, renames staging.tmp ->
 *      active.rfs, and reopens active.rfs — zero risk to stock ROMFS or recovery.
 *   4. Uses ONLY verified POSIX symbols (open/read/lseek/close) intercepted by both
 *      real 1945 DFS and QEMU emulator/guest_assets.py.
 */
#ifndef N3_THEME_ROMFS_DRV_H
#define N3_THEME_ROMFS_DRV_H

#include <stdint.h>
#include "theme_format.h"

#ifndef N3_THEME_HOST_TEST

/* Verified stock TFT 1945 POSIX file symbols (1945_symbols_dump.txt) */
typedef int32_t (*n3_posix_open_fn)(const char *path, int32_t flags, int32_t mode);
typedef int32_t (*n3_posix_read_fn)(int32_t fd, void *buf, uint32_t len);
typedef int32_t (*n3_posix_write_fn)(int32_t fd, const void *buf, uint32_t len);
typedef int32_t (*n3_posix_lseek_fn)(int32_t fd, int32_t offset, int32_t whence);
typedef int32_t (*n3_posix_close_fn)(int32_t fd);
typedef int32_t (*n3_posix_fsync_fn)(int32_t fd);
typedef int32_t (*n3_posix_rename_fn)(const char *oldpath, const char *newpath);
typedef int32_t (*n3_posix_unlink_fn)(const char *path);
typedef int32_t (*n3_posix_mkdir_fn)(const char *path, uint32_t mode);

#define n3_posix_open   ((n3_posix_open_fn)0x40146ADAu)
#define n3_posix_close  ((n3_posix_close_fn)0x40146B42u)
#define n3_posix_read   ((n3_posix_read_fn)0x40146B82u)
#define n3_posix_write  ((n3_posix_write_fn)0x40146BC8u)
#define n3_posix_lseek  ((n3_posix_lseek_fn)0x40146C0Eu)
#define n3_posix_rename ((n3_posix_rename_fn)0x40146C80u)
#define n3_posix_unlink ((n3_posix_unlink_fn)0x40146C9Cu)
#define n3_posix_fsync  ((n3_posix_fsync_fn)0x40146D20u)
#define n3_posix_mkdir  ((n3_posix_mkdir_fn)0x40146E24u)

/* Verified stock TFT 1945 DFS open flags (from mkdir 0x40146E24 -> 0x200200) */
#define N3_O_RDONLY     0x0000
#define N3_O_WRONLY     0x0001
#define N3_O_RDWR       0x0002
#define N3_O_CREAT      0x0200
#define N3_O_TRUNC      0x0400

/* Verified stock TFT 1945 LVGL v9.1 lv_fs_drv_t layout (0x401C425A..0x401C42CA) */
typedef struct n3_lv_fs_drv {
    char     letter;
    uint8_t  _pad[3];
    uint32_t cache_size;
    uint8_t  (*ready_cb)(struct n3_lv_fs_drv *drv);
    void    *(*open_cb)(struct n3_lv_fs_drv *drv, const char *path, uint32_t mode);
    uint8_t  (*close_cb)(struct n3_lv_fs_drv *drv, void *file_p);
    uint8_t  (*read_cb)(struct n3_lv_fs_drv *drv, void *file_p, void *buf, uint32_t btr, uint32_t *br);
    uint8_t  (*write_cb)(struct n3_lv_fs_drv *drv, void *file_p, const void *buf, uint32_t btw, uint32_t *bw);
    uint8_t  (*seek_cb)(struct n3_lv_fs_drv *drv, void *file_p, uint32_t pos, uint32_t whence);
    uint8_t  (*tell_cb)(struct n3_lv_fs_drv *drv, void *file_p, uint32_t *pos_p);
    void    *(*dir_open_cb)(struct n3_lv_fs_drv *drv, const char *path);
    uint8_t  (*dir_read_cb)(struct n3_lv_fs_drv *drv, void *rddir_p, char *fn, uint32_t fn_len);
    uint8_t  (*dir_close_cb)(struct n3_lv_fs_drv *drv, void *rddir_p);
    void    *user_data;
} n3_lv_fs_drv_t;

typedef void (*n3_lv_fs_drv_init_fn)(n3_lv_fs_drv_t *drv);
typedef void (*n3_lv_fs_drv_register_fn)(n3_lv_fs_drv_t *drv);
#define n3_lv_fs_drv_init     ((n3_lv_fs_drv_init_fn)0x401C987Au)
#define n3_lv_fs_drv_register ((n3_lv_fs_drv_register_fn)0x401C9884u)

#define N3_LV_FS_RES_OK        0u
#define N3_LV_FS_RES_FS_ERR    2u
#define N3_LV_FS_RES_NOT_EX    3u
#define N3_LV_FS_RES_INV_PARAM 11u

typedef struct {
    uint8_t  in_use;
    uint32_t data_off; /* absolute byte offset in active.rfs */
    uint32_t size;
    uint32_t pos;
} ThemeRfsHandle;

typedef struct {
    int32_t        fd;
    uint32_t       base_off;     /* N3_THEME_ROMFS_OFFSET (4096) */
    uint32_t       romfs_size;   /* size field from -rom1fs- header */
    uint32_t       root_off;     /* relative offset of first root entry */
    uint8_t        registered;
    n3_lv_fs_drv_t drv;
    ThemeRfsHandle handles[4];
} ThemeRfsState;

static ThemeRfsState g_trfs = { .fd = -1, .base_off = N3_THEME_ROMFS_OFFSET };

static inline uint32_t trfs_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  | (uint32_t)p[3];
}

static int trfs_pread(uint32_t abs_off, void *buf, uint32_t len) {
    if (g_trfs.fd < 0) return -1;
    if (n3_posix_lseek(g_trfs.fd, (int32_t)abs_off, 0) < 0) return -1;
    uint8_t *dst = (uint8_t *)buf;
    uint32_t got = 0u;
    while (got < len) {
        int32_t n = n3_posix_read(g_trfs.fd, dst + got, len - got);
        if (n <= 0) break;
        got += (uint32_t)n;
    }
    return (int)got;
}

static int trfs_name_eq(const char *a, uint32_t a_len, const char *b) {
    for (uint32_t i = 0; i < a_len; i++) {
        if (b[i] == '\0' || a[i] != b[i]) return 0;
    }
    return b[a_len] == '\0';
}

/* Walk Linux -rom1fs- tree to locate a file path like "bg/000.jpg" or "a/001.png". */
/* One directory walk per icon set or animation, not one per rendered digit. */
static uint32_t icon_node[N3_THEME_MAX_ASSETS+1], frame_node[N3_THEME_MAX_BG_FRAMES];
static uint32_t *trfs_node(const char *name,int icons) {
    unsigned id=0;
    for(int i=0;i<3;i++){
        if(name[i]<'0'||name[i]>'9') return NULL;
        id=id*10u+(unsigned)(name[i]-'0');
    }
    if (icons && id<=N3_THEME_MAX_ASSETS && trfs_name_eq(".png",4,name+3)) return &icon_node[id];
    if (!icons && id<N3_THEME_MAX_BG_FRAMES && trfs_name_eq(".jpg",4,name+3)) return &frame_node[id];
    return NULL;
}
static int trfs_lookup(const char *path, uint32_t *out_abs_off, uint32_t *out_size) {
    if (g_trfs.fd < 0 || !g_trfs.romfs_size || !path) return 0;
    while (*path == '/') path++;
    if (*path == '\0') return 0;

    int icons=path[0]=='a' && path[1]=='/';
    int frames=path[0]=='b' && path[1]=='g' && path[2]=='/';
    uint32_t *slot=(icons||frames)?trfs_node(path+(icons?2:3),icons):NULL;
    uint32_t dir_off = g_trfs.root_off;
    if (slot && *slot) {
        dir_off=*slot;
        path+=icons?2:3;
    }
    uint8_t hdr[48]; /* 16-byte romfs entry header + up to 32-byte name */

    while (*path != '\0') {
        const char *seg = path;
        uint32_t seg_len = 0u;
        while (seg[seg_len] != '\0' && seg[seg_len] != '/') seg_len++;
        const char *next_path = seg + seg_len;
        while (*next_path == '/') next_path++;
        int is_last = (*next_path == '\0');

        uint32_t cur = dir_off;
        int found = 0;
        int scan = slot && is_last && !*slot;
        uint32_t guard = 0u;

        while (cur != 0u && cur < g_trfs.romfs_size && guard++ < 512u) {
            int nr = trfs_pread(g_trfs.base_off + cur, hdr, sizeof(hdr));
            if (nr < 32 || (cur & 15u)) return 0;
            hdr[nr-1] = 0;
            uint32_t next_word = trfs_be32(hdr + 0);
            uint32_t spec      = trfs_be32(hdr + 4);
            uint32_t size      = trfs_be32(hdr + 8);
            uint32_t ftype     = next_word & 0x7u;
            uint32_t next_off  = next_word & ~0xFu;

            /* Name starts at +16, NUL-terminated and 16-byte aligned */
            hdr[sizeof(hdr) - 1u] = '\0';
            const char *ename = (const char *)(hdr + 16);
            uint32_t nlen = 0u;
            while (nlen < 31u && ename[nlen] != '\0') nlen++;
            uint32_t name_padded = (nlen + 1u + 15u) & ~15u;

            if (slot && is_last && ftype==2u) {
                uint32_t *cached=trfs_node(ename,icons);
                if (cached) *cached=cur;
            }
            if (scan) {
                cur=next_off;
                continue;
            }
            if (trfs_name_eq(seg, seg_len, ename)) {
                if (is_last) {
                    if (ftype != 2u) return 0; /* must be regular file (type=2) */
                    if (cur + 16u + name_padded > g_trfs.romfs_size ||
                        size > g_trfs.romfs_size - cur - 16u - name_padded) return 0;
                    *out_abs_off = g_trfs.base_off + cur + 16u + name_padded;
                    *out_size = size;
                    return 1;
                } else {
                    if (ftype != 1u) return 0; /* must be directory (type=1) */
                    dir_off = spec;
                    if (slot && *slot) dir_off=*slot;
                    found = 1;
                    break;
                }
            }
            cur = next_off;
        }
        if (scan && *slot) {
            dir_off=*slot;
            continue;
        }
        if (!found) return 0;
        path = next_path;
    }
    return 0;
}

static uint8_t trfs_ready_cb(n3_lv_fs_drv_t *drv) {
    (void)drv;
    return (g_trfs.fd >= 0 && g_trfs.romfs_size > 0u) ? 1u : 0u;
}

static void *trfs_open_cb(n3_lv_fs_drv_t *drv, const char *path, uint32_t mode) {
    (void)drv; (void)mode;
    uint32_t abs_off = 0u, sz = 0u;
    if (!trfs_lookup(path, &abs_off, &sz)) return (void *)0;
    for (int i = 0; i < 4; i++) {
        if (!g_trfs.handles[i].in_use) {
            g_trfs.handles[i].in_use   = 1u;
            g_trfs.handles[i].data_off = abs_off;
            g_trfs.handles[i].size     = sz;
            g_trfs.handles[i].pos      = 0u;
            return &g_trfs.handles[i];
        }
    }
    return (void *)0;
}

static uint8_t trfs_close_cb(n3_lv_fs_drv_t *drv, void *file_p) {
    (void)drv;
    ThemeRfsHandle *h = (ThemeRfsHandle *)file_p;
    if (h) h->in_use = 0u;
    return N3_LV_FS_RES_OK;
}

static uint8_t trfs_read_cb(n3_lv_fs_drv_t *drv, void *file_p, void *buf, uint32_t btr, uint32_t *br) {
    (void)drv;
    ThemeRfsHandle *h = (ThemeRfsHandle *)file_p;
    if (!h || !h->in_use) { if (br) *br = 0u; return N3_LV_FS_RES_FS_ERR; }
    if (h->pos >= h->size) { if (br) *br = 0u; return N3_LV_FS_RES_OK; }
    uint32_t rem = h->size - h->pos;
    uint32_t want = (btr < rem) ? btr : rem;
    int got = trfs_pread(h->data_off + h->pos, buf, want);
    if (got < 0) { if (br) *br = 0u; return N3_LV_FS_RES_FS_ERR; }
    h->pos += (uint32_t)got;
    if (br) *br = (uint32_t)got;
    return N3_LV_FS_RES_OK;
}

static uint8_t trfs_seek_cb(n3_lv_fs_drv_t *drv, void *file_p, uint32_t pos, uint32_t whence) {
    (void)drv;
    ThemeRfsHandle *h = (ThemeRfsHandle *)file_p;
    if (!h || !h->in_use) return N3_LV_FS_RES_FS_ERR;
    int32_t target = 0;
    if (whence == 0u)      target = (int32_t)pos;
    else if (whence == 1u) target = (int32_t)h->pos + (int32_t)pos;
    else if (whence == 2u) target = (int32_t)h->size + (int32_t)pos;
    else return N3_LV_FS_RES_INV_PARAM;
    if (target < 0) target = 0;
    if ((uint32_t)target > h->size) target = (int32_t)h->size;
    h->pos = (uint32_t)target;
    return N3_LV_FS_RES_OK;
}

static uint8_t trfs_tell_cb(n3_lv_fs_drv_t *drv, void *file_p, uint32_t *pos_p) {
    (void)drv;
    ThemeRfsHandle *h = (ThemeRfsHandle *)file_p;
    if (!h || !h->in_use) return N3_LV_FS_RES_FS_ERR;
    if (pos_p) *pos_p = h->pos;
    return N3_LV_FS_RES_OK;
}

static void theme_romfs_register_once(void) {
    if (g_trfs.registered) return;
    n3_lv_fs_drv_init(&g_trfs.drv);
    g_trfs.drv.letter   = 'U';
    g_trfs.drv.ready_cb = trfs_ready_cb;
    g_trfs.drv.open_cb  = trfs_open_cb;
    g_trfs.drv.close_cb = trfs_close_cb;
    g_trfs.drv.read_cb  = trfs_read_cb;
    g_trfs.drv.seek_cb  = trfs_seek_cb;
    g_trfs.drv.tell_cb  = trfs_tell_cb;
    n3_lv_fs_drv_register(&g_trfs.drv);
    g_trfs.registered = 1u;
}

static void theme_romfs_close(void) {
    for(unsigned i=0;i<=N3_THEME_MAX_ASSETS;i++) icon_node[i]=0;
    for(unsigned i=0;i<N3_THEME_MAX_BG_FRAMES;i++) frame_node[i]=0;
    for (int i = 0; i < 4; i++) g_trfs.handles[i].in_use = 0u;
    if (g_trfs.fd >= 0) {
        (void)n3_posix_close(g_trfs.fd);
        g_trfs.fd = -1;
    }
    g_trfs.romfs_size = 0u;
    g_trfs.root_off   = 0u;
}

/* Open & validate -rom1fs- superblock at offset 4096 of `path`. Returns 1 on success. */
static int theme_romfs_open(const char *path) {
    theme_romfs_register_once();
    theme_romfs_close();
    int32_t fd = n3_posix_open(path, N3_O_RDONLY, 0);
    if (fd < 0) return 0;
    g_trfs.fd = fd;
    g_trfs.base_off = N3_THEME_ROMFS_OFFSET;

    uint8_t sb[48];
    if (trfs_pread(g_trfs.base_off, sb, sizeof(sb)) < 32) {
        theme_romfs_close();
        return 0;
    }
    /* Check "-rom1fs-" magic */
    if (sb[0] != '-' || sb[1] != 'r' || sb[2] != 'o' || sb[3] != 'm' ||
        sb[4] != '1' || sb[5] != 'f' || sb[6] != 's' || sb[7] != '-') {
        theme_romfs_close();
        return 0;
    }
    uint32_t sz = trfs_be32(sb + 8);
    if (sz < 32u || sz > N3_THEME_MAX_PKG_BYTES - N3_THEME_ROMFS_OFFSET ||
        n3_posix_lseek(fd, 0, 2) != (int32_t)(sz + N3_THEME_ROMFS_OFFSET)) {
        theme_romfs_close();
        return 0;
    }
    /* Volume name starts at +16, NUL-terminated & 16-byte aligned */
    uint32_t vlen = 0u;
    while (vlen < 31u && sb[16u + vlen] != 0u) vlen++;
    uint32_t root_off = 16u + ((vlen + 1u + 15u) & ~15u);
    if (root_off > sz) {
        theme_romfs_close();
        return 0;
    }
    g_trfs.romfs_size = sz;
    g_trfs.root_off   = root_off;
    return 1;
}

#endif /* N3_THEME_HOST_TEST */
#endif /* N3_THEME_ROMFS_DRV_H */
