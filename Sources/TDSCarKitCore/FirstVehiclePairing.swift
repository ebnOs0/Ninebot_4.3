import Foundation

/// A fresh pairing needs explicit consent for the chosen vehicle, an empty
/// Keychain record, and a complete handshake from that same peripheral.
struct FirstVehiclePairing {
    private var requested: UUID?
    private var eligible = false

    mutating func authorize(_ id: UUID) {
        requested = id
        eligible = false
    }

    mutating func inspect(_ id: UUID, known: Bool, hasStoredKey: Bool) {
        guard requested == id, !known, !hasStoredKey else {
            self = Self()
            return
        }
        eligible = true
    }

    mutating func consume(_ id: UUID?, validIndex: Bool) -> Bool {
        defer { self = Self() }
        return validIndex && eligible && id != nil && id == requested
    }
}
