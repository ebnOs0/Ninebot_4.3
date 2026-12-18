import Foundation

/// Read-only Ninebot N3 (14111) TFT board (`0x23`) identity protocol constants and builders.
/// Matches `device_commands.json` (`rTftPN`, `rTftV`) and `device_firmware_update_v2.json` (`toPn, 0, 14` / `toInt, 0, 2`).
public enum NinebotTftIdentityProtocol {
    public static let boardTFT: UInt8 = 0x23
    public static let appSource: UInt8 = 0x3e
    public static let cmdRead: UInt8 = 0x01
    public static let cmdReadACK: UInt8 = 0x04

    /// `rTftV`: read 2 bytes (uint16 LE, e.g. 1945 = 0x0799 = v7.9.9).
    public static let indexVersion: UInt8 = 0x01
    public static let versionRequestLength: UInt8 = 0x02

    /// `rTftPN`: read 16 bytes; first 14 bytes parsed via official `toPn, 0, 14`.
    public static let indexPartNumber: UInt8 = 0x02
    public static let partNumberRequestLength: UInt8 = 0x10
    public static let partNumberPrefixLength: Int = 14

    public static func makePartNumberReadFrame() -> VehicleBLEFrame {
        VehicleBLEFrame(
            src: appSource,
            dst: boardTFT,
            command: cmdRead,
            index: indexPartNumber,
            payload: Data([partNumberRequestLength])
        )
    }

    public static func makeVersionReadFrame() -> VehicleBLEFrame {
        VehicleBLEFrame(
            src: appSource,
            dst: boardTFT,
            command: cmdRead,
            index: indexVersion,
            payload: Data([versionRequestLength])
        )
    }
}

public enum NinebotTftPartNumberFormat: String, Equatable, Sendable {
    /// Raw 14-byte printable ASCII (`payload[0..<14]` when `(payload[0] & 0x80) == 0`).
    case ascii14
    /// Packed 16-char 7-bit ASCII (`payload[0..<14]` when `(payload[0] & 0x80) == 0x80`, official `Pn16ParseImpl`).
    case pn16
}

public struct NinebotTftPartNumber: Equatable, Sendable {
    public let value: String
    public let format: NinebotTftPartNumberFormat
    public let rawHex: String
    public let payloadLength: Int
    /// Optional 16-byte raw ASCII view when `format == .ascii14` and bytes `14..<16` are also printable non-space ASCII.
    public let fullAscii16: String?
}

public struct NinebotTftVersion: Equatable, Sendable {
    public let value: UInt16
    public let hex: String
    public let rawHex: String

    /// Ninebot dotted representation (e.g. `1945` / `0x0799` -> `"7.9.9"`).
    public var dottedString: String {
        let major = (value >> 8) & 0xFF
        let minor = (value >> 4) & 0x0F
        let patch = value & 0x0F
        return "\(major).\(minor).\(patch)"
    }
}

public enum NinebotTftIdentityParseError: Error, Equatable, LocalizedError, Sendable {
    case unexpectedFrame(src: UInt8, dst: UInt8, command: UInt8, index: UInt8)
    case payloadTooShort(expectedAtLeast: Int, actual: Int, rawHex: String)
    case nonPrintableASCII(format: NinebotTftPartNumberFormat, rawHex: String)

    public var errorDescription: String? {
        switch self {
        case let .unexpectedFrame(src, dst, command, index):
            return String(format: "非预期 TFT 应答帧 (src=0x%02X dst=0x%02X cmd=0x%02X idx=0x%02X)",
                          src, dst, command, index)
        case let .payloadTooShort(expectedAtLeast, actual, _):
            return "载荷长度不足（实际 \(actual)B，至少需要 \(expectedAtLeast)B）"
        case let .nonPrintableASCII(format, _):
            return "载荷不是有效可打印 ASCII（模式 \(format.rawValue)）"
        }
    }
}

/// Pure, side-effect-free parser for Ninebot TFT `rTftPN` (`0x23/0x04/0x02`) and `rTftV` (`0x23/0x04/0x01`) replies.
public enum NinebotTftIdentityParser {
    public static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    public static func parsePartNumber(frame: VehicleBLEFrame) -> Result<NinebotTftPartNumber, NinebotTftIdentityParseError> {
        guard frame.src == NinebotTftIdentityProtocol.boardTFT,
              frame.dst == NinebotTftIdentityProtocol.appSource,
              frame.command == NinebotTftIdentityProtocol.cmdReadACK,
              frame.index == NinebotTftIdentityProtocol.indexPartNumber else {
            return .failure(.unexpectedFrame(src: frame.src, dst: frame.dst, command: frame.command, index: frame.index))
        }
        return parsePartNumberPayload(frame.payload)
    }

    public static func parsePartNumberPayload(_ payload: Data) -> Result<NinebotTftPartNumber, NinebotTftIdentityParseError> {
        let rawHex = hexString(payload)
        let minLen = NinebotTftIdentityProtocol.partNumberPrefixLength
        guard payload.count >= minLen else {
            return .failure(.payloadTooShort(expectedAtLeast: minLen, actual: payload.count, rawHex: rawHex))
        }

        let prefix14 = Array(payload.prefix(minLen))

        // Mirrors official `CommandParser.ParseStrategy.toPn` (`toPn, 0, 14`):
        // If bit 7 of byte 0 is set, decode 14 bytes (112 bits) as 16 packed 7-bit ASCII chars (`Pn16ParseImpl`).
        if (prefix14[0] & 0x80) == 0x80 {
            let unpacked = unpackPn16(prefix14)
            guard unpacked.count == 16, unpacked.allSatisfy(isStrictPn16Character),
                  let text = String(bytes: unpacked, encoding: .ascii) else {
                return .failure(.nonPrintableASCII(format: .pn16, rawHex: rawHex))
            }
            return .success(NinebotTftPartNumber(
                value: text,
                format: .pn16,
                rawHex: rawHex,
                payloadLength: payload.count,
                fullAscii16: nil
            ))
        }

        // Standard 14-byte printable ASCII (0x20...0x7E) in `payload[0..<14]`.
        guard prefix14.allSatisfy(isPrintableASCII),
              let text = String(bytes: prefix14, encoding: .ascii),
              !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .failure(.nonPrintableASCII(format: .ascii14, rawHex: rawHex))
        }

        var full16: String?
        if payload.count >= 16 {
            let tail2 = Array(payload.dropFirst(14).prefix(2))
            if tail2.allSatisfy(isNonSpacePrintableASCII) {
                full16 = String(bytes: prefix14 + tail2, encoding: .ascii)
            }
        }

        return .success(NinebotTftPartNumber(
            value: text,
            format: .ascii14,
            rawHex: rawHex,
            payloadLength: payload.count,
            fullAscii16: full16
        ))
    }

    public static func parseVersion(frame: VehicleBLEFrame) -> Result<NinebotTftVersion, NinebotTftIdentityParseError> {
        guard frame.src == NinebotTftIdentityProtocol.boardTFT,
              frame.dst == NinebotTftIdentityProtocol.appSource,
              frame.command == NinebotTftIdentityProtocol.cmdReadACK,
              frame.index == NinebotTftIdentityProtocol.indexVersion else {
            return .failure(.unexpectedFrame(src: frame.src, dst: frame.dst, command: frame.command, index: frame.index))
        }
        return parseVersionPayload(frame.payload)
    }

    public static func parseVersionPayload(_ payload: Data) -> Result<NinebotTftVersion, NinebotTftIdentityParseError> {
        let rawHex = hexString(payload)
        guard payload.count >= 2 else {
            return .failure(.payloadTooShort(expectedAtLeast: 2, actual: payload.count, rawHex: rawHex))
        }
        let lo = UInt16(payload[payload.startIndex])
        let hi = UInt16(payload[payload.startIndex + 1])
        let value = lo | (hi << 8)
        let hex = String(format: "%04X", value)
        return .success(NinebotTftVersion(value: value, hex: hex, rawHex: rawHex))
    }

    /// Official Ninebot `Pn16ParseImpl.parse(byteArray, 0, 14)`: unpacks 14 bytes (112 bits, MSB-first)
    /// into 16 7-bit ASCII characters.
    private static func unpackPn16(_ bytes14: [UInt8]) -> [UInt8] {
        guard bytes14.count == 14 else { return [] }
        var out: [UInt8] = []
        out.reserveCapacity(16)
        var bitCount = 0
        var acc: UInt32 = 0
        var byteIndex = 0
        for _ in 0..<16 {
            if bitCount < 7 {
                acc = (acc << 8) | UInt32(bytes14[byteIndex])
                bitCount += 8
                byteIndex += 1
            }
            let ch = UInt8((acc >> (bitCount - 7)) & 0x7F)
            bitCount -= 7
            out.append(ch)
        }
        return out
    }

    /// Packs 16 7-bit ASCII characters into 14 bytes (MSB-first), inverse of `Pn16ParseImpl` (used by unit tests).
    public static func packPn16(_ ascii16: String) -> Data? {
        let bytes = Array(ascii16.utf8)
        guard bytes.count == 16, bytes.allSatisfy({ $0 <= 0x7F }) else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(14)
        var bitCount = 0
        var acc: UInt32 = 0
        for b in bytes {
            acc = (acc << 7) | UInt32(b & 0x7F)
            bitCount += 7
            while bitCount >= 8 {
                let shift = bitCount - 8
                out.append(UInt8((acc >> shift) & 0xFF))
                bitCount -= 8
                acc &= (bitCount == 0 ? 0 : ((1 << bitCount) - 1))
            }
        }
        guard out.count == 14 else { return nil }
        return Data(out)
    }

    private static func isPrintableASCII(_ byte: UInt8) -> Bool {
        (0x20...0x7E).contains(byte)
    }

    private static func isNonSpacePrintableASCII(_ byte: UInt8) -> Bool {
        (0x21...0x7E).contains(byte)
    }

    private static func isStrictPn16Character(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte)      // 0-9
            || (0x41...0x5A).contains(byte) // A-Z
            || (0x61...0x7A).contains(byte) // a-z
            || byte == 0x2D                 // -
            || byte == 0x5F                 // _
            || byte == 0x2E                 // .
    }
}
