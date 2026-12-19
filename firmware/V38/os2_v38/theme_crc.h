/*
 * Compact Standard IEEE 802.3 CRC32 (Poly 0xEDB88320)
 * Matches Python `zlib.crc32(...) & 0xFFFFFFFF` bit-for-bit.
 * Zero 1 KiB lookup table -> saves RAM/flash in tight RV32 safe-slot budget.
 */
#ifndef N3_THEME_CRC_H
#define N3_THEME_CRC_H

#include <stdint.h>

static uint32_t theme_crc32_update(uint32_t crc, const uint8_t *data, uint32_t len) {
    for (uint32_t i = 0; i < len; i++) {
        crc ^= (uint32_t)data[i];
        for (int b = 0; b < 8; b++) {
            uint32_t mask = (uint32_t)-(int32_t)(crc & 1u);
            crc = (crc >> 1) ^ (0xEDB88320u & mask);
        }
    }
    return crc;
}

static uint32_t theme_crc32(const uint8_t *data, uint32_t len) {
    return ~theme_crc32_update(0xFFFFFFFFu, data, len);
}

#endif /* N3_THEME_CRC_H */
