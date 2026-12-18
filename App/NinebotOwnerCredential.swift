import Foundation
#if canImport(Security)
import Security
#endif

struct NinebotOwnerCredential {
    static let maximumFileSize = 8 * 1024

    private let sn: String
    private let address: String
    private let base: String?
    private let next: String?
    private let nextRefreshAt: Int64?
    private let nextExpiresAt: Int64?

    /// Route A session accessors (owner side).
    var routeASerial: String { sn }
    var routeAAddress: String { address }
    var routeANext: String? { next }

    struct Status: Equatable {
        let hasBase: Bool
        let hasNext: Bool
        let nextNeedsRefresh: Bool
        let nextExpired: Bool
    }

    func status(at time: Date = Date()) -> Status {
        let now = time.timeIntervalSince1970
        return Status(hasBase: Self.present(base), hasNext: Self.present(next),
                      nextNeedsRefresh: nextRefreshAt.map { now >= Double($0) } ?? false,
                      nextExpired: nextExpiresAt.map { now >= Double($0) } ?? false)
    }

    static func decode(_ data: Data) throws -> NinebotOwnerCredential {
        guard !data.isEmpty, data.count <= maximumFileSize,
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.invalidJSON }
        guard let sn = fields["sn"] as? String, let address = fields["address"] as? String,
              isValidSerial(sn), isValidAddress(address) else { throw Failure.invalidVehicle }
        func slot(_ key: String) throws -> String? {
            guard let field = fields[key], !(field is NSNull) else { return nil }
            guard let value = field as? String else { throw Failure.invalidSlot }
            return value
        }
        func timestamp(_ key: String) throws -> Int64? {
            guard let field = fields[key], !(field is NSNull) else { return nil }
            guard let number = field as? NSNumber, let value = Int64(number.stringValue),
                  (1_704_067_200..<4_102_444_800).contains(value) else { throw Failure.invalidDates }
            return value
        }
        let record = try Self(sn: sn, address: address, base: slot("base"), next: slot("next"),
                              nextRefreshAt: timestamp("next_refresh_at"), nextExpiresAt: timestamp("next_expires_at"))
        guard present(record.base) || present(record.next) else { throw Failure.noSlots }
        for slot in [record.base, record.next].compactMap({ $0 }) where !slot.isEmpty {
            guard slot.utf8.count == 32, slot.utf8.allSatisfy(isHex),
                  slot.utf8.contains(where: { $0 != 48 }) else { throw Failure.invalidSlot }
        }
        if present(record.next) {
            guard let refresh = record.nextRefreshAt, let expiry = record.nextExpiresAt,
                  refresh < expiry else { throw Failure.invalidDates }
        } else if record.nextRefreshAt != nil || record.nextExpiresAt != nil {
            throw Failure.invalidDates
        }
        return record
    }

    func encoded() throws -> Data {
        var fields: [String: Any] = ["sn": sn, "address": address]
        fields["base"] = base
        fields["next"] = next
        fields["next_refresh_at"] = nextRefreshAt
        fields["next_expires_at"] = nextExpiresAt
        return try JSONSerialization.data(withJSONObject: fields)
    }

    static func importable(_ data: Data, now: Date = Date()) throws -> NinebotOwnerCredential {
        let credential = try decode(data)
        guard !credential.status(at: now).nextExpired else { throw Failure.expired }
        return credential
    }

    private static func present(_ value: String?) -> Bool { !(value?.isEmpty ?? true) }

    private static func isValidSerial(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func isValidAddress(_ value: String) -> Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count == 6 && parts.allSatisfy { $0.utf8.count == 2 && $0.utf8.allSatisfy(isHex) }
    }

    private static func isHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    enum Failure: LocalizedError {
        case invalidJSON, invalidVehicle, noSlots, invalidSlot, invalidDates, expired, unreadableFile
        case keychain(Int32)

        var errorDescription: String? {
            switch self {
            case .invalidJSON: "请选择不超过 8 KB、字段类型正确的车辆凭据 JSON。"
            case .invalidVehicle: "缺少有效的车辆序列号或蓝牙地址。"
            case .noSlots: "文件中没有 base 或 next 凭据。"
            case .invalidSlot: "每个非空凭据必须是 16 字节的十六进制值。"
            case .invalidDates: "next 的刷新和到期时间必须是按先后排序的 Unix 秒数。"
            case .expired: "文件中的 next 凭据已过期。"
            case .unreadableFile: "无法读取所选 JSON。请确认文件已下载。"
            case .keychain(let code): "本机钥匙串操作失败（系统状态 \(code)）。"
            }
        }
    }
}

#if canImport(Security)
/// Storage for an owner-selected file. Import checks the file shape and dates only.
enum NinebotOwnerCredentialStore {
    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.tds.carkit.ninebot-owner-credential",
        kSecAttrAccount as String: "n3-projection",
        kSecAttrSynchronizable as String: false,
    ]

    static func importFile(_ url: URL) throws -> NinebotOwnerCredential.Status {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var bytesRead: Data?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { localURL in
            guard let file = try? FileHandle(forReadingFrom: localURL) else { return }
            defer { try? file.close() }
            bytesRead = try? file.read(upToCount: NinebotOwnerCredential.maximumFileSize + 1)
        }
        guard coordinationError == nil, let data = bytesRead else { throw NinebotOwnerCredential.Failure.unreadableFile }
        let credential = try NinebotOwnerCredential.importable(data)
        let bytes = try credential.encoded()
        let values: [String: Any] = [kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(values) { _, updated in updated } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NinebotOwnerCredential.Failure.keychain(status) }
        return credential.status()
    }

    static func status() throws -> NinebotOwnerCredential.Status? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NinebotOwnerCredential.Failure.keychain(status == errSecSuccess ? errSecDecode : status)
        }
        return try NinebotOwnerCredential.decode(data).status()
    }

    /// Route A: decode the stored credential (owner side).
    static func current() throws -> NinebotOwnerCredential? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw NinebotOwnerCredential.Failure.keychain(status) }
        return try NinebotOwnerCredential.decode(data)
    }

    /// Import validated JSON bytes directly into the keychain (never prints credential bytes).
    static func importData(_ data: Data) throws -> NinebotOwnerCredential {
        let credential = try NinebotOwnerCredential.importable(data)
        let bytes = try credential.encoded()
        let values: [String: Any] = [kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(values) { _, updated in updated } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NinebotOwnerCredential.Failure.keychain(status) }
        return credential
    }

    static func deriveKey1(serial: String) -> [UInt8]? {
        let utf8 = Array(serial.utf8)
        guard utf8.count >= 14 else { return nil }
        return Array(utf8.prefix(14)) + [0, 0]
    }

    static func decodeHex16(_ hex: String?) -> [UInt8]? {
        guard let hex, hex.utf8.count == 32 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(16)
        var i = hex.startIndex
        while i < hex.endIndex {
            let next = hex.index(i, offsetBy: 2)
            guard let byte = UInt8(hex[i..<next], radix: 16) else { return nil }
            out.append(byte)
            i = next
        }
        return out
    }

    static func forget() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NinebotOwnerCredential.Failure.keychain(status)
        }
    }
}
#endif
