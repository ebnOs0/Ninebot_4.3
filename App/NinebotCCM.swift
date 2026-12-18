import Foundation

/// AES-128 block cipher, AES-128-CCM and SHA-1 in pure Swift.
///
/// Why not CommonCrypto/CryptoKit: the app must build with the Windows iOS SDK
/// toolchain without extra module maps, and CCM is not offered by CryptoKit at
/// all. The algorithm below is a line-by-line transliteration of
/// `scripts/check-ninebot-v3-ccm.py`, which is verified against all 48 retained
/// native vectors (`synthetic-ccm-vectors.json`). Keep the two files in sync.
enum NinebotCCM {

    // MARK: AES tables

    private static let sbox: [UInt8] = [
        0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
        0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
        0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
        0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
        0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
        0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
        0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
        0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
        0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
        0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
        0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
        0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
        0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
        0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
        0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
        0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
    ]

    private static let rcon: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36]

    private static func xtime(_ value: UInt8) -> UInt8 {
        let shifted = UInt16(value) << 1
        return shifted & 0x100 != 0 ? UInt8(truncatingIfNeeded: shifted ^ 0x1b) : UInt8(truncatingIfNeeded: shifted)
    }

    static func expandKey(_ key: [UInt8]) -> [[UInt8]] {
        var words = (0..<4).map { Array(key[$0 * 4..<$0 * 4 + 4]) }
        for index in 4..<44 {
            var temp = words[index - 1]
            if index % 4 == 0 {
                temp = Array(temp[1...]) + [temp[0]]
                temp = temp.map { sbox[Int($0)] }
                temp[0] ^= rcon[index / 4 - 1]
            }
            words.append((0..<4).map { words[index - 4][$0] ^ temp[$0] })
        }
        return (0..<11).map { round in Array(words[round * 4..<round * 4 + 4].joined()) }
    }

    static func encryptBlock(_ roundKeys: [[UInt8]], _ block: [UInt8]) -> [UInt8] {
        var state = (0..<16).map { block[$0] ^ roundKeys[0][$0] }
        for round in 1...10 {
            state = state.map { sbox[Int($0)] }
            var shifted = [UInt8](repeating: 0, count: 16)
            for column in 0..<4 {
                for row in 0..<4 {
                    shifted[column * 4 + row] = state[((column + row) % 4) * 4 + row]
                }
            }
            state = shifted
            if round != 10 {
                var mixed = [UInt8](repeating: 0, count: 16)
                for column in 0..<4 {
                    let a = Array(state[column * 4..<column * 4 + 4])
                    mixed[column * 4 + 0] = xtime(a[0]) ^ (xtime(a[1]) ^ a[1]) ^ a[2] ^ a[3]
                    mixed[column * 4 + 1] = a[0] ^ xtime(a[1]) ^ (xtime(a[2]) ^ a[2]) ^ a[3]
                    mixed[column * 4 + 2] = a[0] ^ a[1] ^ xtime(a[2]) ^ (xtime(a[3]) ^ a[3])
                    mixed[column * 4 + 3] = (xtime(a[0]) ^ a[0]) ^ a[1] ^ a[2] ^ xtime(a[3])
                }
                state = mixed
            }
            state = (0..<16).map { state[$0] ^ roundKeys[round][$0] }
        }
        return state
    }

    // MARK: CCM

    private static func cbcMac(_ roundKeys: [[UInt8]], b0: [UInt8], aad: [UInt8], plain: [UInt8]) -> [UInt8] {
        var block = encryptBlock(roundKeys, b0)
        if !aad.isEmpty {
            var body: [UInt8]
            let length = aad.count
            if length < 0xFF00 {
                body = [UInt8(length >> 8), UInt8(length & 0xFF)]
            } else {
                body = [0xFF, 0xFE, UInt8((length >> 24) & 0xFF), UInt8((length >> 16) & 0xFF),
                        UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)]
            }
            body += aad
            body += [UInt8](repeating: 0, count: (16 - body.count % 16) % 16)
            var index = 0
            while index < body.count {
                block = encryptBlock(roundKeys, zip(block, body[index..<index + 16]).map { $0 ^ $1 })
                index += 16
            }
        }
        var data = plain
        data += [UInt8](repeating: 0, count: (16 - data.count % 16) % 16)
        var index = 0
        while index < data.count {
            block = encryptBlock(roundKeys, zip(block, data[index..<index + 16]).map { $0 ^ $1 })
            index += 16
        }
        return block
    }

    /// AES-128-CCM with an 8-byte nonce and a 16-byte tag.
    static func seal(key: [UInt8], nonce: [UInt8], plain: [UInt8], aad: [UInt8] = []) -> (cipher: [UInt8], tag: [UInt8]) {
        precondition(key.count == 16 && nonce.count == 8, "AES-128-CCM expects a 16-byte key and an 8-byte nonce")
        let roundKeys = expandKey(key)
        let lengthField = 15 - nonce.count
        let flags = UInt8(((16 - 2) / 2) << 3 | (lengthField - 1) | (aad.isEmpty ? 0 : 0x40))
        var lengthBytes = [UInt8](repeating: 0, count: lengthField)
        var value = plain.count
        for offset in stride(from: lengthField - 1, through: 0, by: -1) {
            lengthBytes[offset] = UInt8(value & 0xFF)
            value >>= 8
        }
        let b0 = [flags] + nonce + lengthBytes
        let mac = cbcMac(roundKeys, b0: b0, aad: aad, plain: plain)
        let counterFlags = UInt8(lengthField - 1)

        func counterBlock(_ counter: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: lengthField)
            var remaining = counter
            for offset in stride(from: lengthField - 1, through: 0, by: -1) {
                bytes[offset] = UInt8(remaining & 0xFF)
                remaining >>= 8
            }
            return [counterFlags] + nonce + bytes
        }

        let mask = encryptBlock(roundKeys, counterBlock(0))
        let tag = zip(mac, mask).map { $0 ^ $1 }
        var cipher = [UInt8](repeating: 0, count: plain.count)
        let blocks = max(1, (plain.count + 15) / 16)
        for index in 0..<blocks {
            let stream = encryptBlock(roundKeys, counterBlock(index + 1))
            let start = index * 16
            let end = min(start + 16, plain.count)
            if start >= end { break }
            for offset in start..<end {
                cipher[offset] = plain[offset] ^ stream[offset - start]
            }
        }
        return (cipher, tag)
    }

    static func open(key: [UInt8], nonce: [UInt8], cipher: [UInt8], tag: [UInt8], aad: [UInt8] = []) -> [UInt8]? {
        precondition(key.count == 16 && nonce.count == 8 && tag.count == 16)
        let roundKeys = expandKey(key)
        let lengthField = 15 - nonce.count
        let counterFlags = UInt8(lengthField - 1)

        func counterBlock(_ counter: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: lengthField)
            var remaining = counter
            for offset in stride(from: lengthField - 1, through: 0, by: -1) {
                bytes[offset] = UInt8(remaining & 0xFF)
                remaining >>= 8
            }
            return [counterFlags] + nonce + bytes
        }

        var plain = [UInt8](repeating: 0, count: cipher.count)
        let blocks = max(1, (cipher.count + 15) / 16)
        for index in 0..<blocks {
            let stream = encryptBlock(roundKeys, counterBlock(index + 1))
            let start = index * 16
            let end = min(start + 16, cipher.count)
            if start >= end { break }
            for offset in start..<end {
                plain[offset] = cipher[offset] ^ stream[offset - start]
            }
        }
        let recomputed = seal(key: key, nonce: nonce, plain: plain, aad: aad)
        return recomputed.tag == tag ? plain : nil
    }

    // MARK: SHA-1

    /// K = SHA1(key1 || key2)[0:16]
    static func ccmKey(key1: [UInt8], key2: [UInt8]) -> [UInt8] {
        Array(sha1(key1 + key2).prefix(16))
    }

    static func sha1(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }
        var w = [UInt32](repeating: 0, count: 80)
        var chunk = 0
        while chunk < data.count {
            for index in 0..<16 {
                let base = chunk + index * 4
                w[index] = (UInt32(data[base]) << 24) | (UInt32(data[base + 1]) << 16)
                    | (UInt32(data[base + 2]) << 8) | UInt32(data[base + 3])
            }
            for index in 16..<80 {
                w[index] = rotl(w[index - 3] ^ w[index - 8] ^ w[index - 14] ^ w[index - 16], 1)
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4]
            for index in 0..<80 {
                let f: UInt32
                let k: UInt32
                switch index {
                case 0..<20: f = (b & c) | (~b & d); k = 0x5A827999
                case 20..<40: f = b ^ c ^ d; k = 0x6ED9EBA1
                case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC
                default: f = b ^ c ^ d; k = 0xCA62C1D6
                }
                let temp = rotl(a, 5) &+ f &+ e &+ k &+ w[index]
                e = d; d = c; c = rotl(b, 30); b = a; a = temp
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d; h[4] = h[4] &+ e
            chunk += 64
        }
        var digest = [UInt8]()
        for word in h {
            digest += [UInt8((word >> 24) & 0xFF), UInt8((word >> 16) & 0xFF),
                       UInt8((word >> 8) & 0xFF), UInt8(word & 0xFF)]
        }
        return digest
    }

    private static func rotl(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value << count) | (value >> (32 - count))
    }

    // MARK: Credential helpers

    /// key1 = serial number bytes padded with zeros to 16 bytes.
    /// Confirmed by test_v3_replay.cpp:196 and check-ninebot-v3-completion.py:99.
    static func key1(serial: String) -> [UInt8]? {
        let bytes = Array(serial.utf8)
        guard !bytes.isEmpty, bytes.count <= 16 else { return nil }
        return bytes + [UInt8](repeating: 0, count: 16 - bytes.count)
    }

    /// key2 = the credential's `next` slot, 32 hex characters.
    static func key2(hex: String) -> [UInt8]? {
        let bytes = Array(hex.utf8)
        guard bytes.count == 32 else { return nil }
        var out = [UInt8](repeating: 0, count: 16)
        for index in 0..<16 {
            guard let high = nibble(bytes[index * 2]), let low = nibble(bytes[index * 2 + 1]) else { return nil }
            out[index] = high << 4 | low
        }
        return out
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x61...0x66: return byte - 0x61 + 10
        case 0x41...0x46: return byte - 0x41 + 10
        default: return nil
        }
    }
}
