import Foundation

/// Verified Ninebot N3 (14111) BLE telemetry register definitions from `device_commands.json`
/// and `device_ui_dashboard.json`. All registers live on board `dis` (0x01) with 2-byte LE payloads.
enum NinebotTelemetryRegister: UInt8, CaseIterable {
    /// Instantaneous vehicle speed: int16 LE × 0.1 = km/h
    case speed = 0x26
    /// Instantaneous motor power: signed int16 LE = Watts (negative = regen braking)
    case power = 0xBD
    case packVoltage = 0xB1 // DIS rVrlaVoltage, centivolts
    /// Battery State of Charge (SOC): int16 LE = 0..100 %
    case battery = 0xB5
    /// Estimated remaining range: int16 LE × 0.1 = km
    case leftMileage = 0x25
    /// Current trip distance: int16 LE × 0.1 = km
    case singleMileage = 0xB9

    static let boardDIS: UInt8 = 0x01
    static let cmdRead: UInt8 = 0x01
    static let cmdReadACK: UInt8 = 0x04
    static let cmdInitiativeReport: UInt8 = 0x21

    var board: UInt8 { Self.boardDIS }
    var index: UInt8 { rawValue }
    var readLength: UInt8 { 2 }

    /// Fast-changing riding metrics polled at ~4 Hz.
    static let fastGroup: [NinebotTelemetryRegister] = [.speed, .power]
    /// Slow-changing battery/range metrics polled at ~0.5 Hz.
    static let slowGroup: [NinebotTelemetryRegister] = [.battery, .leftMileage, .singleMileage]
}

/// Uses the existing voltage time slot only, never sends a vehicle control command.
/// DIS B1 is preferred. Qualify a single occupied BMS bay by observed variation
/// before using it: some firmware returns a constant nominal voltage on 1A.
struct N3VoltageSource {
    typealias Query = (board: UInt8, index: UInt8)
    private var pending: Query?
    private var issued: TimeInterval = 0
    private var misses = 0
    private var bay: UInt8?
    private var baysAt: TimeInterval = -100
    private var previous: UInt16?
    private var variedAt: TimeInterval = -100
    private var lastDIS: TimeInterval = -100
    private var retryAt: TimeInterval = 0

    mutating func next(_ now: TimeInterval) -> Query {
        let query: Query
        if misses < 3 || now < retryAt || now - lastDIS >= 8 {
            query = (1, 0xb1)
            lastDIS = now
            misses = min(3, misses + 1)
        } else if now - baysAt >= 12 {
            query = (1, 0xb2)
            bay = nil
            previous = nil
            variedAt = -100
            retryAt = now + 30
        } else if let bay {
            query = (bay, 0x1a)
        } else {
            query = (1, 0xb1)
            lastDIS = now
        }
        pending = query
        issued = now
        return query
    }

    mutating func accept(board: UInt8, index: UInt8, payload: Data, now: TimeInterval) -> UInt16? {
        guard let q = pending, q.board == board, q.index == index,
              now >= issued, now - issued <= 2.5, payload.count == 2 else { return nil }
        pending = nil
        let raw = UInt16(payload[payload.startIndex]) | UInt16(payload[payload.startIndex + 1]) << 8
        if index == 0xb2 {
            switch (raw >> 8) & 7 {
            case 1: bay = 7
            case 2: bay = 6
            case 4: bay = 5
            default: return nil
            }
            baysAt = now
            retryAt = 0
            return nil
        }
        guard (1000...15000).contains(raw) else { return nil }
        if board == 1 {
            misses = 0
            bay = nil
            baysAt = -100
            return raw
        }
        guard board == bay, now - baysAt < 12 else { return nil }
        defer { previous = raw }
        guard let old = previous, abs(Int(raw)-Int(old)) <= 500 else {
            variedAt = -100
            return nil
        }
        if old != raw { variedAt = now }
        return now - variedAt < 10 ? raw : nil
    }
}

/// Real-time vehicle telemetry snapshot consumed by the dynamic wallpaper and CarPlay mini-widget.
struct NinebotTelemetrySnapshot: Equatable {
    var speedKmh: Double = 0
    var powerWatts: Int = 0
    var packCentivolts: UInt16?
    var voltageAt: TimeInterval = 0
    func freshVoltage(at t: TimeInterval) -> UInt16? {
        guard !isSimulated, t >= voltageAt, t - voltageAt <= 2.5 else { return nil }
        return packCentivolts
    }
    var batteryPercent: Int = 0
    var remainingRangeKm: Double = 0
    var tripDistanceKm: Double = 0
    var hasSpeed: Bool = false
    var hasPower: Bool = false
    var hasBattery: Bool = false
    var hasRange: Bool = false
    var isSimulated: Bool = false
    var updatedAt: TimeInterval = 0

    func isFresh(at now: TimeInterval = ProcessInfo.processInfo.systemUptime, maxAge: TimeInterval = 5.0) -> Bool {
        updatedAt > 0 && (now - updatedAt) <= maxAge
    }

    var isRegenerating: Bool {
        powerWatts < -30
    }
}

/// Decodes Ninebot `dis` (0x01) read replies and `cmd=0x21` TLV initiative reports into a live snapshot.
final class NinebotTelemetryStore {
    static let shared = NinebotTelemetryStore()
    private let lock = NSLock()
    private var snapshot = NinebotTelemetrySnapshot()
    private var listeners: [UUID: (NinebotTelemetrySnapshot) -> Void] = [:]

    var current: NinebotTelemetrySnapshot {
        lock.withLock { snapshot }
    }

    @discardableResult
    func addListener(_ handler: @escaping (NinebotTelemetrySnapshot) -> Void) -> UUID {
        let id = UUID()
        let currentSnapshot: NinebotTelemetrySnapshot = lock.withLock {
            listeners[id] = handler
            return snapshot
        }
        handler(currentSnapshot)
        return id
    }

    func removeListener(_ id: UUID) {
        lock.withLock { _ = listeners.removeValue(forKey: id) }
    }

    /// Parses a decrypted Ninebot protocol frame reply.
    /// Supports standard read replies (`cmd == 0x04`) and TLV initiative reports (`cmd == 0x21`).
    @discardableResult
    func ingestFrame(board: UInt8, command: UInt8, index: UInt8, payload: Data,
                     now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard board == NinebotTelemetryRegister.boardDIS else { return false }
        if command == NinebotTelemetryRegister.cmdInitiativeReport {
            return ingestTLVReport(payload, now: now)
        }
        guard command == NinebotTelemetryRegister.cmdReadACK else { return false }
        return applyRegister(index: index, payload: payload, now: now)
    }

    /// Parses `cmd=0x21` TLV list: repeated `[len: 1B][index: 1B][data: len B]`.
    private func ingestTLVReport(_ payload: Data, now: TimeInterval) -> Bool {
        let bytes = [UInt8](payload)
        var offset = 0
        var anyUpdated = false
        while offset + 2 <= bytes.count {
            let len = Int(bytes[offset])
            let idx = bytes[offset + 1]
            let end = offset + 2 + len
            guard end <= bytes.count else { break }
            let slice = Data(bytes[(offset + 2)..<end])
            if applyRegister(index: idx, payload: slice, now: now) {
                anyUpdated = true
            }
            offset = end
        }
        return anyUpdated
    }

    private func applyRegister(index: UInt8, payload: Data, now: TimeInterval) -> Bool {
        guard let reg = NinebotTelemetryRegister(rawValue: index), payload.count >= 2 else {
            return false
        }
        let rawU16 = UInt16(payload[payload.startIndex]) | (UInt16(payload[payload.startIndex + 1]) << 8)
        if reg == .packVoltage {
            guard payload.count == 2 else { return false }
            lock.withLock {
                snapshot.packCentivolts = (1000...15000).contains(rawU16) ? rawU16 : nil
                snapshot.voltageAt = now
            }
            return true // Never refresh speed, battery, or auto-switch timestamps here.
        }
        let rawI16 = Int16(bitPattern: rawU16)

        let (updated, handlers): (NinebotTelemetrySnapshot, [(NinebotTelemetrySnapshot) -> Void]) = lock.withLock {
            switch reg {
            case .speed:
                // Official transform: toInt(0, 2) * 0.1 km/h
                snapshot.speedKmh = max(0, Double(rawI16) * 0.1)
                snapshot.hasSpeed = true
            case .power:
                // Official transform: signed int16 Watts (negative = regen)
                snapshot.powerWatts = Int(rawI16)
                snapshot.hasPower = true
            case .packVoltage: break
            case .battery:
                snapshot.batteryPercent = min(100, max(0, Int(rawI16)))
                snapshot.hasBattery = true
            case .leftMileage:
                snapshot.remainingRangeKm = max(0, Double(rawI16) * 0.1)
                snapshot.hasRange = true
            case .singleMileage:
                snapshot.tripDistanceKm = max(0, Double(rawI16) * 0.1)
            }
            snapshot.isSimulated = false
            snapshot.updatedAt = now
            return (snapshot, Array(listeners.values))
        }
        for handler in handlers {
            handler(updated)
        }
        return true
    }

    func updateSimulated(_ transform: (inout NinebotTelemetrySnapshot) -> Void,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let (updated, handlers): (NinebotTelemetrySnapshot, [(NinebotTelemetrySnapshot) -> Void]) = lock.withLock {
            transform(&snapshot)
            snapshot.isSimulated = true
            snapshot.updatedAt = now
            return (snapshot, Array(listeners.values))
        }
        for handler in handlers {
            handler(updated)
        }
    }

    func acceptBMSVoltage(_ cv: UInt16, now: TimeInterval) {
        guard (1000...15000).contains(cv) else { return }
        lock.withLock {
            guard !snapshot.isSimulated else { return }
            snapshot.packCentivolts = cv
            snapshot.voltageAt = now
        }
    }

    func clearVoltage() {
        lock.withLock { snapshot.packCentivolts = nil }
    }
    func reset() {
        let (updated, handlers): (NinebotTelemetrySnapshot, [(NinebotTelemetrySnapshot) -> Void]) = lock.withLock {
            snapshot = NinebotTelemetrySnapshot()
            return (snapshot, Array(listeners.values))
        }
        for handler in handlers {
            handler(updated)
        }
    }
}

/// Schedules lightweight BLE telemetry reads over any authenticated Ninebot link (V2 or V3).
final class NinebotTelemetryPoller {
    typealias ReadSender = (_ board: UInt8, _ index: UInt8, _ length: UInt8) -> Void

    private let queue = DispatchQueue(label: "Ninebot_4.3.ninebot.telemetry", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var tickCount: UInt64 = 0
    private var sendRead: ReadSender?

    func start(sendRead: @escaping ReadSender) {
        stop()
        self.sendRead = sendRead
        tickCount = 0
        let t = DispatchSource.makeTimerSource(queue: queue)
        // High-frequency 90 ms tick: prioritizes motor power (2:1 vs speed -> ~7.5 Hz power sampling)
        // so the Proposal A dynamic power arc gauge responds ultra-smoothly in real time.
        t.schedule(deadline: .now() + .milliseconds(180), repeating: .milliseconds(90), leeway: .milliseconds(15))
        t.setEventHandler { [weak self] in self?.step() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        sendRead = nil
    }

    private func step() {
        guard let sendRead else { return }
        // Weighted fast schedule: power, power, speed (power polled ~7.5 Hz, speed ~3.7 Hz)
        let fastReg: NinebotTelemetryRegister = (tickCount % 3 == 2) ? .speed : .power
        sendRead(fastReg.board, fastReg.index, fastReg.readLength)

        if tickCount % 20 == 0 {
            let slowIdx = Int((tickCount / 20) % UInt64(NinebotTelemetryRegister.slowGroup.count))
            let slow = NinebotTelemetryRegister.slowGroup[slowIdx]
            queue.asyncAfter(deadline: .now() + .milliseconds(45)) { [weak self] in
                self?.sendRead?(slow.board, slow.index, slow.readLength)
            }
        }
        // Separate slot from existing polls. No retries or extra control writes.
        if tickCount % 12 == 1 {
            let reg = NinebotTelemetryRegister.packVoltage
            queue.asyncAfter(deadline: .now() + .milliseconds(45)) { [weak self] in
                self?.sendRead?(reg.board, reg.index, reg.readLength)
            }
        }
        tickCount &+= 1
    }
}
