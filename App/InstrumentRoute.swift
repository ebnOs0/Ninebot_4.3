/// Projection only. Never change the OTA host or persist an inferred address.
enum InstrumentRoute {
    static let softAP = "192.168.100.1"
    static let direct = "192.168.169.1"

    static func target(configured: String, local: String) -> String {
        guard configured == softAP || configured == direct else { return configured }
        let parts = local.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "192", parts[1] == "168",
              let host = UInt8(parts[3]), (2...254).contains(host) else { return configured }
        switch parts[2] {
        case "169": return direct
        case "100": return softAP
        default: return configured
        }
    }
}
