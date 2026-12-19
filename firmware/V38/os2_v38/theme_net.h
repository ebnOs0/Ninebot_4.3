/*
 * Non-Blocking TCP 16870 Custom Theme Wireless Hot-Loader (Milestone 3)
 *
 * Uses ONLY verified stock TFT 1945 LwIP + DFS symbols (1945_symbols_dump.txt):
 *   - lwip_socket(0x4015BD74), lwip_setsockopt(0x4015C0B4), lwip_bind(0x4015B6D2),
 *     lwip_listen(0x4015B8A8), lwip_select(0x4015BE14), lwip_accept(0x4015B54C),
 *     lwip_recv(0x4015B9D6), lwip_send(0x4015BCFC), lwip_close(0x4015B754).
 *   - POSIX DFS open/read/write/lseek/close/fsync/rename/unlink/mkdir.
 *
 * Hard Safety Guarantees:
 *   1. Strictly non-blocking: lwip_select() with {0,0} timeout + MSG_DONTWAIT(0x08).
 *   2. Automatically suspended while OTA overlay is active (ota_busy != 0) or Wi-Fi down.
 *   3. Enforces N3_THEME_MAX_PKG_BYTES (2.0 MiB) hard cap.
 *   4. Streams to /data/themes/staging.tmp -> verifies per-chunk + full CRC32 + theme.bin
 *      header & -rom1fs- magic BEFORE unlinking/renaming /data/themes/active.rfs.
 *   5. Never touches BL, BLE, recovery slot, /data/romfs/default.rfs, or asuka_os26.rfs.
 */
#ifndef N3_THEME_NET_H
#define N3_THEME_NET_H

#include <stdint.h>
#include "theme_engine.h"

#ifndef N3_THEME_HOST_TEST

/* Verified stock TFT 1945 LwIP socket symbols */
typedef int32_t (*n3_lwip_socket_fn)(int32_t domain, int32_t type, int32_t proto);
typedef int32_t (*n3_lwip_setsockopt_fn)(int32_t s, int32_t level, int32_t optname, const void *optval, uint32_t optlen);
typedef int32_t (*n3_lwip_bind_fn)(int32_t s, const void *name, uint32_t namelen);
typedef int32_t (*n3_lwip_listen_fn)(int32_t s, int32_t backlog);
typedef int32_t (*n3_lwip_select_fn)(int32_t maxfdp1, void *readset, void *writeset, void *exceptset, void *timeout);
typedef int32_t (*n3_lwip_accept_fn)(int32_t s, void *addr, uint32_t *addrlen);
typedef int32_t (*n3_lwip_recv_fn)(int32_t s, void *mem, uint32_t len, int32_t flags);
typedef int32_t (*n3_lwip_send_fn)(int32_t s, const void *data, uint32_t size, int32_t flags);
typedef int32_t (*n3_lwip_close_fn)(int32_t s);

#define n3_lwip_accept     ((n3_lwip_accept_fn)0x4015B54Cu)
#define n3_lwip_bind       ((n3_lwip_bind_fn)0x4015B6D2u)
#define n3_lwip_close      ((n3_lwip_close_fn)0x4015B754u)
#define n3_lwip_listen     ((n3_lwip_listen_fn)0x4015B8A8u)
#define n3_lwip_recv       ((n3_lwip_recv_fn)0x4015B9D6u)
#define n3_lwip_send       ((n3_lwip_send_fn)0x4015BCFCu)
#define n3_lwip_socket     ((n3_lwip_socket_fn)0x4015BD74u)
#define n3_lwip_select     ((n3_lwip_select_fn)0x4015BE14u)
#define n3_lwip_setsockopt ((n3_lwip_setsockopt_fn)0x4015C0B4u)

#define N3_AF_INET          2
#define N3_SOCK_STREAM      1
#define N3_SOL_SOCKET       0x0FFF
#define N3_SO_REUSEADDR     0x0004
#define N3_MSG_DONTWAIT     0x08

#define N3_THEME_DIR        "/data/themes"
#define N3_THEME_NET_IDLE_MS 12000u

typedef struct {
    uint8_t  sin_len;
    uint8_t  sin_family;
    uint16_t sin_port;
    uint32_t sin_addr;
    uint8_t  sin_zero[8];
} n3_sockaddr_in_t;

/* Verified 1945 LwIP timeval layout (1945_symbols_dump.txt lines 1966-1971: lw 0, 4, 8) */
typedef struct {
    int64_t tv_sec;
    int32_t tv_usec;
    int32_t _pad;
} n3_timeval_t;

typedef enum {
    TNERR_BAD_MAGIC   = 1,
    TNERR_BAD_CMD     = 2,
    TNERR_BAD_SIZE    = 3,
    TNERR_BAD_OFFSET  = 4,
    TNERR_BAD_CRC     = 5,
    TNERR_FS_IO       = 6,
    TNERR_BAD_THEME   = 7,
    TNERR_BUSY        = 8,
} ThemeNetErr;

typedef struct {
    int32_t  listen_fd;
    int32_t  client_fd;
    uint32_t last_rx_ms;
    uint32_t last_retry_ms;

    /* Packet reassembly buffer (16-byte header + up to 4096-byte payload) */
    uint8_t  pkt_buf[16u + 4096u];
    uint32_t pkt_have;
    uint32_t pkt_need;

    /* Active staging upload state */
    int32_t  stage_fd;
    uint32_t stage_total;
    uint32_t stage_written;
    uint32_t stage_expect_crc;
    uint32_t stage_run_crc;
} ThemeNetState;

static ThemeNetState g_tnet = { .listen_fd = -1, .client_fd = -1, .pkt_need = 16u, .stage_fd = -1, .stage_run_crc = 0xFFFFFFFFu };

static inline uint16_t tnet_htons(uint16_t v) {
    return (uint16_t)((v >> 8) | (v << 8));
}

static int tnet_fd_readable(int32_t fd) {
    if (fd < 0 || fd >= 64) return 0;
    uint64_t rset = (1ull << (uint32_t)fd);
    n3_timeval_t tv = { 0, 0, 0 };
    int32_t r = n3_lwip_select(fd + 1, &rset, (void *)0, (void *)0, &tv);
    return (r > 0 && (rset & (1ull << (uint32_t)fd)) != 0ull) ? 1 : 0;
}

static void tnet_abort_staging(void) {
    if (g_tnet.stage_fd >= 0) {
        (void)n3_posix_close(g_tnet.stage_fd);
        g_tnet.stage_fd = -1;
        (void)n3_posix_unlink(N3_THEME_STAGING_FILE);
    }
    g_tnet.stage_total = 0u;
    g_tnet.stage_written = 0u;
    g_tnet.stage_expect_crc = 0u;
    g_tnet.stage_run_crc = 0xFFFFFFFFu;
}

static void tnet_close_client(void) {
    if (g_tnet.client_fd >= 0) {
        (void)n3_lwip_close(g_tnet.client_fd);
        g_tnet.client_fd = -1;
    }
    g_tnet.pkt_have = 0u;
    g_tnet.pkt_need = 16u;
    tnet_abort_staging();
}

static void tnet_suspend(void) {
    tnet_close_client();
    if (g_tnet.listen_fd >= 0) {
        (void)n3_lwip_close(g_tnet.listen_fd);
        g_tnet.listen_fd = -1;
        g_tnet.last_retry_ms = 0;
    }
}

static void tnet_send_reply(uint8_t cmd, uint32_t p0, uint32_t p1) {
    if (g_tnet.client_fd < 0) return;
    ThemeTransferHdr rsp;
    rsp.magic       = N3_THEME_PKT_MAGIC;
    rsp.cmd         = cmd;
    rsp.flags       = 0u;
    rsp.payload_len = 0u;
    rsp.param0      = p0;
    rsp.param1      = p1;
    if (n3_lwip_send(g_tnet.client_fd, &rsp, sizeof(rsp), N3_MSG_DONTWAIT) != (int32_t)sizeof(rsp)) tnet_close_client();
}

/* Pre-validate staged file (theme.bin + -rom1fs- magic) before atomic swap. */
static int tnet_verify_staged_file(void) {
    int32_t fd = n3_posix_open(N3_THEME_STAGING_FILE, N3_O_RDONLY, 0);
    if (fd < 0) return TLOAD_ERR_NO_FILE;

    /* Reuse pkt_buf[16..4111] temporarily? No, we are already done with pkt_buf! */
    uint8_t *tmp = g_tnet.pkt_buf;
    uint32_t got = 0u;
    while (got < N3_THEME_MAX_BIN_BYTES) {
        int32_t n = n3_posix_read(fd, tmp + got, N3_THEME_MAX_BIN_BYTES - got);
        if (n <= 0) break;
        got += (uint32_t)n;
    }
    int err = theme_validate_bin(tmp, got);
    if (err == TLOAD_OK) {
        uint8_t magic[8];
        if (n3_posix_lseek(fd, (int32_t)N3_THEME_ROMFS_OFFSET, 0) < 0 ||
            n3_posix_read(fd, magic, 8u) != 8 ||
            magic[0] != '-' || magic[1] != 'r' || magic[2] != 'o' || magic[3] != 'm' ||
            magic[4] != '1' || magic[5] != 'f' || magic[6] != 's' || magic[7] != '-') {
            err = TLOAD_ERR_MOUNT;
        }
    }
    if (err == TLOAD_OK) {
        uint32_t crc = 0xffffffffu, left = g_tnet.stage_total;
        if (n3_posix_lseek(fd, 0, 0) != 0) err = TLOAD_ERR_SHORT;
        while (left && err == TLOAD_OK) {
            int32_t n = n3_posix_read(fd, tmp, left > 4096 ? 4096 : left);
            if (n <= 0) { err = TLOAD_ERR_SHORT; break; }
            crc = theme_crc32_update(crc, tmp, (uint32_t)n);
            left -= (uint32_t)n;
        }
        if (~crc != g_tnet.stage_expect_crc) err = TLOAD_ERR_CRC;
    }
    if (n3_posix_close(fd) < 0) err = TLOAD_ERR_SHORT;
    return err;
}

static int tnet_handle_packet(void) {
    ThemeTransferHdr hdr;
    const uint8_t *src = g_tnet.pkt_buf;
    uint8_t *dst = (uint8_t *)&hdr;
    for (uint32_t i = 0; i < sizeof(hdr); i++) dst[i] = src[i];

    const uint8_t *payload = g_tnet.pkt_buf + sizeof(hdr);
    uint32_t plen = (uint32_t)hdr.payload_len;
    int changed = 0;
    if (hdr.flags || (plen && hdr.cmd!=TCMD_DATA_CHUNK && hdr.cmd!=TCMD_LIVE_LAYOUT)) {
        tnet_send_reply(TCMD_ERR,TNERR_BAD_SIZE,plen);
        tnet_abort_staging();
        return 0;
    }

    switch (hdr.cmd) {
        case TCMD_HELLO: {
            uint32_t status = (g_theme.enabled ? 1u : 0u) | ((g_theme.generation & 0xFFFFu) << 16);
            tnet_send_reply(TCMD_ACK, status, N3_THEME_MAX_PKG_BYTES);
            break;
        }
        case TCMD_BEGIN_PKG: {
            tnet_abort_staging();
            if (hdr.param0 < N3_THEME_ROMFS_OFFSET + 32u || hdr.param0 > N3_THEME_MAX_PKG_BYTES) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_SIZE, N3_THEME_MAX_PKG_BYTES);
                break;
            }
            (void)n3_posix_mkdir(N3_THEME_DIR, 0755u);
            int32_t fd = n3_posix_open(N3_THEME_STAGING_FILE, N3_O_WRONLY | N3_O_CREAT | N3_O_TRUNC, 0644);
            if (fd < 0) {
                tnet_send_reply(TCMD_ERR, TNERR_FS_IO, 1u);
                break;
            }
            g_tnet.stage_fd = fd;
            g_tnet.stage_total = hdr.param0;
            g_tnet.stage_written = 0u;
            g_tnet.stage_expect_crc = hdr.param1;
            g_tnet.stage_run_crc = 0xFFFFFFFFu;
            tnet_send_reply(TCMD_ACK, 0u, hdr.param0);
            break;
        }
        case TCMD_DATA_CHUNK: {
            if (g_tnet.stage_fd < 0) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_CMD, 0u);
                break;
            }
            if (hdr.param0 != g_tnet.stage_written ||
                plen == 0u || g_tnet.stage_written + plen > g_tnet.stage_total) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_OFFSET, g_tnet.stage_written);
                tnet_abort_staging();
                break;
            }
            uint32_t ccrc = theme_crc32(payload, plen);
            if (ccrc != hdr.param1) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_CRC, ccrc);
                tnet_abort_staging();
                break;
            }
            uint32_t wrote = 0u;
            while (wrote < plen) {
                int32_t n = n3_posix_write(g_tnet.stage_fd, payload + wrote, plen - wrote);
                if (n <= 0) {
                    tnet_send_reply(TCMD_ERR, TNERR_FS_IO, 2u);
                    tnet_abort_staging();
                    return 0;
                }
                wrote += (uint32_t)n;
            }
            g_tnet.stage_run_crc = theme_crc32_update(g_tnet.stage_run_crc, payload, plen);
            g_tnet.stage_written += plen;
            tnet_send_reply(TCMD_ACK, g_tnet.stage_written, g_tnet.stage_total);
            break;
        }
        case TCMD_COMMIT_PKG: {
            if (g_tnet.stage_fd < 0 || g_tnet.stage_written != g_tnet.stage_total ||
                hdr.param0 != g_tnet.stage_total) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_SIZE, g_tnet.stage_written);
                tnet_abort_staging();
                break;
            }
            uint32_t final_crc = ~g_tnet.stage_run_crc;
            if (final_crc != g_tnet.stage_expect_crc) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_CRC, final_crc);
                tnet_abort_staging();
                break;
            }
            int sync_err = n3_posix_fsync(g_tnet.stage_fd);
            int close_err = n3_posix_close(g_tnet.stage_fd);
            g_tnet.stage_fd = -1;
            if (sync_err || close_err) {
                (void)n3_posix_unlink(N3_THEME_STAGING_FILE);
                tnet_send_reply(TCMD_ERR, TNERR_FS_IO, 4u);
                break;
            }

            int verr = tnet_verify_staged_file();
            if (verr != TLOAD_OK) {
                (void)n3_posix_unlink(N3_THEME_STAGING_FILE);
                tnet_send_reply(TCMD_ERR, TNERR_BAD_THEME, (uint32_t)verr);
                break;
            }

            /* Keep the last working file until the replacement can be mounted.
             * A reset between renames is handled by theme_restore_on_boot. */
            theme_hide();
            int old_active = g_trfs.fd >= 0 && !using_backup;
            theme_romfs_close();
            int staged = theme_load_path(N3_THEME_STAGING_FILE);
            if (staged != TLOAD_OK || theme_hdr()->theme_id != hdr.param1) {
                theme_romfs_close();
                (void)n3_posix_unlink(N3_THEME_STAGING_FILE);
                theme_restore_on_boot();
                tnet_send_reply(TCMD_ERR, TNERR_BAD_THEME, (uint32_t)staged);
                return 1;
            }
            theme_romfs_close();
            int failed = 0;
            if (old_active) {
                (void)n3_posix_unlink(THEME_BACKUP);
                if (n3_posix_rename(N3_THEME_FILE, THEME_BACKUP) != 0) failed = 1;
            } else {
                (void)n3_posix_unlink(N3_THEME_FILE);
            }
            if (!failed && n3_posix_rename(N3_THEME_STAGING_FILE, N3_THEME_FILE) != 0)
                failed = 1;
            int lerr = failed ? TLOAD_ERR_NO_FILE : theme_load_path(N3_THEME_FILE);
            if (lerr != TLOAD_OK) {
                if (!failed) (void)n3_posix_unlink(N3_THEME_FILE);
                (void)n3_posix_unlink(N3_THEME_STAGING_FILE);
                theme_restore_on_boot();
                tnet_send_reply(TCMD_ERR, failed ? TNERR_FS_IO : TNERR_BAD_THEME, (uint32_t)lerr);
            } else {
                using_backup = 0;
                (void)n3_posix_unlink(THEME_BACKUP);
                tnet_send_reply(TCMD_ACK, g_theme.generation, theme_hdr()->theme_id);
            }
            lv_image_cache_drop((const void *)0);
            changed = 1;
            break;
        }
        case TCMD_RESET_DEF: {
            tnet_abort_staging();
            theme_hide();
            theme_romfs_close();
            (void)n3_posix_unlink(THEME_BACKUP);
            (void)n3_posix_unlink(N3_THEME_FILE);
            theme_restore_on_boot();
            if (g_theme.valid) {
                tnet_send_reply(TCMD_ERR, TNERR_FS_IO, 5u);
                return 1;
            }
            theme_disable_to_default();
            lv_image_cache_drop((const void *)0);
            tnet_send_reply(TCMD_ACK, g_theme.generation, 0u);
            changed = 1;
            break;
        }
        case TCMD_LIVE_LAYOUT: {
            if (plen == 0u || plen > N3_THEME_MAX_BIN_BYTES || plen != hdr.param0) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_SIZE, plen);
                break;
            }
            uint32_t lcrc = theme_crc32(payload, plen);
            if (lcrc != hdr.param1) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_CRC, lcrc);
                break;
            }
            int err = theme_apply_ram(payload, plen);
            if (err != TLOAD_OK) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_THEME, (uint32_t)err);
            } else {
                tnet_send_reply(TCMD_ACK, g_theme.generation, theme_hdr()->theme_id);
                changed = 1;
            }
            break;
        }
        default:
            tnet_send_reply(TCMD_ERR, TNERR_BAD_CMD, hdr.cmd);
            break;
    }
    return changed;
}

static void tnet_ensure_listener(uint32_t now_ms) {
    if (g_tnet.listen_fd >= 0) return;
    if (g_tnet.last_retry_ms != 0u && (now_ms - g_tnet.last_retry_ms) < 3000u) return;
    g_tnet.last_retry_ms = now_ms;

    int32_t s = n3_lwip_socket(N3_AF_INET, N3_SOCK_STREAM, 0);
    if (s < 0) return;

    int32_t reuse = 1;
    (void)n3_lwip_setsockopt(s, N3_SOL_SOCKET, N3_SO_REUSEADDR, &reuse, sizeof(reuse));

    n3_sockaddr_in_t addr;
    for (uint32_t i = 0; i < sizeof(addr); i++) ((uint8_t *)&addr)[i] = 0u;
    addr.sin_len    = (uint8_t)sizeof(addr);
    addr.sin_family = N3_AF_INET;
    addr.sin_port   = tnet_htons(N3_THEME_TCP_PORT);
    addr.sin_addr   = 0u; /* INADDR_ANY */

    if (n3_lwip_bind(s, &addr, sizeof(addr)) < 0 || n3_lwip_listen(s, 1) < 0) {
        (void)n3_lwip_close(s);
        return;
    }
    g_tnet.listen_fd = s;
}

/*
 * Non-blocking per-tick poll called from main loop.
 * Returns 1 if active theme changed (caller should trigger immediate UI refresh).
 */
static int theme_net_poll(uint32_t now_ms, int wifi_up, int ota_busy) {
    if (ota_busy || !wifi_up) {
        tnet_suspend();
        return 0;
    }
    tnet_ensure_listener(now_ms);
    if (g_tnet.listen_fd < 0) return 0;

    /* Accept new client if idle */
    if (g_tnet.client_fd < 0) {
        if (tnet_fd_readable(g_tnet.listen_fd)) {
            uint32_t alen = 16u;
            n3_sockaddr_in_t peer;
            int32_t cfd = n3_lwip_accept(g_tnet.listen_fd, &peer, &alen);
            if (cfd >= 0) {
                g_tnet.client_fd = cfd;
                g_tnet.last_rx_ms = now_ms;
                g_tnet.pkt_have = 0u;
                g_tnet.pkt_need = 16u;
            }
        }
        return 0;
    }

    /* Idle watchdog: clean up stalled client */
    if ((now_ms - g_tnet.last_rx_ms) > N3_THEME_NET_IDLE_MS) {
        tnet_close_client();
        return 0;
    }

    /* Process up to 2 packets per tick to preserve smooth dashboard FPS */
    int changed = 0;
    for (int iter = 0; iter < 2 && g_tnet.client_fd >= 0; iter++) {
        if (!tnet_fd_readable(g_tnet.client_fd)) break;
        uint32_t want = g_tnet.pkt_need - g_tnet.pkt_have;
        int32_t n = n3_lwip_recv(g_tnet.client_fd, g_tnet.pkt_buf + g_tnet.pkt_have, want, N3_MSG_DONTWAIT);
        if (n <= 0) {
            tnet_close_client();
            break;
        }
        g_tnet.last_rx_ms = now_ms;
        g_tnet.pkt_have += (uint32_t)n;

        if (g_tnet.pkt_have == 16u && g_tnet.pkt_need == 16u) {
            uint32_t magic = (uint32_t)g_tnet.pkt_buf[0] |
                             ((uint32_t)g_tnet.pkt_buf[1] << 8) |
                             ((uint32_t)g_tnet.pkt_buf[2] << 16) |
                             ((uint32_t)g_tnet.pkt_buf[3] << 24);
            uint16_t plen = (uint16_t)g_tnet.pkt_buf[6] | ((uint16_t)g_tnet.pkt_buf[7] << 8);
            if (magic != N3_THEME_PKT_MAGIC || plen > 4096u) {
                tnet_send_reply(TCMD_ERR, TNERR_BAD_MAGIC, magic);
                tnet_close_client();
                break;
            }
            g_tnet.pkt_need = 16u + (uint32_t)plen;
        }

        if (g_tnet.pkt_have == g_tnet.pkt_need) {
            if (tnet_handle_packet()) changed = 1;
            g_tnet.pkt_have = 0u;
            g_tnet.pkt_need = 16u;
        }
    }
    return changed;
}

#endif /* N3_THEME_HOST_TEST */
#endif /* N3_THEME_NET_H */
