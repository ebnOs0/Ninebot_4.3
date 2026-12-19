import Foundation
import Darwin
import Security

/// Streamlined CarPlay + Ninebot 4.3" (480×272) session configuration.
struct ReceiverConfiguration {
    var name = "Ninebot_4.3"
    static let discoveryType = "_tds-carkit._tcp."
    var address: String
    var ssid: String = ""
    var password: String = ""
    var port: UInt16 = 7000
    var width = 692
    var height = 474
    var maxFPS = 30
    var videoCodec: VideoCodec = .h264
    var wifiChannel: UInt8 = 36
    var audioEnabled = false
    var rightHandDrive = false
    let deviceID: String
    /// Ninebot 4.3" instrument IPv4 address (nil = local simulator-only CarPlay).
    var ninebotAddress: String?
    /// Physical width declared to the iPhone; larger values fit more (smaller) icons per page.
    var widthPhysicalMM = CarPlayInfo.defaultWidthPhysicalMM
    /// Where CarPlay draws inside the width×height frame; the rest stays black.
    var viewArea = DisplayViewArea.full
    /// Square PNG (≤ 192 px) for the car button on the CarPlay home screen; nil hides it.
    var oemIconPNG: Data?
    var oemIconLabel = "Ninebot_4.3"

    static let iconSizes: [(title: String, widthMM: Int)] = [
        (CWL("大"), 125), (CWL("默认"), 200), (CWL("较小"), 250), (CWL("最小"), 300)
    ]

    enum Appearance: Int, CaseIterable {
        case system = 0, light = 1, dark = 2
        var title: String { [CWL("跟随系统"), CWL("白天"), CWL("夜间")][rawValue] }
    }

    static func wifiIPv4Address() -> String? {
        localIPv4Addresses(interface: "en0").first
    }

    static func wifiIPv4Address(onSameNetworkAs peer: String) -> String? {
        var address = in_addr()
        guard inet_pton(AF_INET, peer, &address) == 1 else { return nil }
        return localIPv4Addresses(interface: "en0", onSameNetworkAs: address).first
    }

    static func localIPv4Addresses(interface: String? = nil, onSameNetworkAs peer: in_addr? = nil) -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            guard interface == nil || interface == name,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            if let peer {
                guard let mask = entry.pointee.ifa_netmask, mask.pointee.sa_family == UInt8(AF_INET) else { continue }
                let bits = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
                let local = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
                guard bits != 0, local != peer.s_addr, (local & bits) == (peer.s_addr & bits) else { continue }
            }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(cString: host)
                if interface != nil && (value.hasPrefix("169.254.") || value.hasPrefix("0.")) { continue }
                if name == "en0" { result.insert(value, at: 0) }
                else { result.append(value) }
            }
        }
        return result
    }

    static func persistentDeviceID() -> String {
        if let existing = UserDefaults.standard.string(forKey: "receiverDeviceID") { return existing }
        var random = [UInt8](repeating: 0, count: 6)
        _ = SecRandomCopyBytes(kSecRandomDefault, random.count, &random)
        random[0] = (random[0] | 2) & 0xfe
        let value = random.map { String(format: "%02X", $0) }.joined(separator: ":")
        UserDefaults.standard.set(value, forKey: "receiverDeviceID")
        return value
    }

    func validate(requiresLocalAddress: Bool = true, requiresWiFiCredentials: Bool = true) throws {
        var parsed = in_addr()
        guard inet_pton(AF_INET, address, &parsed) == 1 else {
            throw ConfigurationError(CWL("请选择有效的 IPv4 地址。"))
        }
        if requiresLocalAddress && !Self.localIPv4Addresses().contains(address) {
            throw ConfigurationError(CWL("请选择属于本机当前网络连接的 IP 地址。"))
        }
        if requiresWiFiCredentials {
            guard (1...32).contains(ssid.utf8.count), !ssid.contains("\0") else {
                throw ConfigurationError("请先在「CarPlay Wi-Fi 配置」中填写当前连接的 Wi-Fi 名称（SSID）。")
            }
            guard password.isEmpty || ((8...63).contains(password.utf8.count) && !password.contains("\0")) else {
                throw ConfigurationError("Wi-Fi 密码必须为 8～63 位（无密码开放网络请勾选「开放网络」）。")
            }
            guard (1...196).contains(wifiChannel) else {
                throw ConfigurationError("Wi-Fi 信道范围需为 1～196（默认 36）。")
            }
        }
        guard (320...3840).contains(width), (320...3840).contains(height), width % 2 == 0, height % 2 == 0,
              (30...60).contains(maxFPS), maxFPS % 5 == 0, (100...400).contains(widthPhysicalMM) else {
            throw ConfigurationError(CWL("请选择受支持的分辨率和帧率。"))
        }
        if let ninebotAddress {
            var target = in_addr()
            guard inet_pton(AF_INET, ninebotAddress, &target) == 1, ninebotAddress != address,
                  !ninebotAddress.hasPrefix("127."), !ninebotAddress.hasPrefix("0."),
                  !ninebotAddress.hasPrefix("169.254."), UInt32(bigEndian: target.s_addr) < 0xe0000000 else {
                throw ConfigurationError(CWL("请输入有效的九号仪表 IPv4 地址（默认 192.168.100.1）。"))
            }
        }
    }
}

struct ConfigurationError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
