import Foundation

/// Candidate read-only Ninebot N3 (14111) status registers for monitoring handlebar switches,
/// passing light (high-beam flash), turn signals, cruise key, and mode states over BLE.
struct NinebotProbeRegister: Equatable, Hashable {
    let board: UInt8
    let index: UInt8
    let name: String
    let hint: String

    var boardName: String {
        switch board {
        case 0x01: return "dis"
        case 0x09: return "ecu"
        case 0x23: return "tft"
        default: return String(format: "0x%02X", board)
        }
    }

    var shortID: String {
        String(format: "%@ 0x%02X", boardName, index)
    }

    static let allCandidates: [NinebotProbeRegister] = [
        NinebotProbeRegister(board: 0x01, index: 0xB2, name: "rBool",            hint: "仪表主状态位(灯光/开机/刹把)"),
        NinebotProbeRegister(board: 0x01, index: 0xAA, name: "rBool2",           hint: "仪表扩展状态位 2"),
        NinebotProbeRegister(board: 0x01, index: 0x37, name: "rInfoBool2",       hint: "仪表信息状态位 2"),
        NinebotProbeRegister(board: 0x01, index: 0x84, name: "rCTLBool",         hint: "仪表控制状态位"),
        NinebotProbeRegister(board: 0x01, index: 0x7C, name: "rCTLBool2",        hint: "仪表控制状态位 2"),
        NinebotProbeRegister(board: 0x01, index: 0x7D, name: "rFunBool",         hint: "仪表功能状态位"),
        NinebotProbeRegister(board: 0x01, index: 0xA9, name: "rDisBoolA9",       hint: "仪表状态位 A9"),
        NinebotProbeRegister(board: 0x09, index: 0x52, name: "rStateBool",       hint: "ECU 实时状态位"),
        NinebotProbeRegister(board: 0x09, index: 0x54, name: "rInfRtstateBool2", hint: "ECU 实时状态位 2"),
        NinebotProbeRegister(board: 0x23, index: 0x0A, name: "rTftStatusBool",   hint: "TFT 仪表状态位"),
    ]
}

/// Persisted BLE hardware trigger binding (single-press toggle: Wallpaper <-> CarPlay).
struct NinebotBLETriggerBinding: Equatable {
    var enabled: Bool = false
    var board: UInt8 = 0x01
    var index: UInt8 = 0x7D
    var bit: Int = 9
    /// true = trigger on ANY edge (0->1 or 1->0, ideal for toggle switches like rFunBool bit9);
    /// false = trigger only on rising edge (0->1, ideal for momentary pushbuttons).
    var triggerOnBothEdges: Bool = true
    /// Cooldown in seconds between consecutive triggers to prevent contact bounce.
    var cooldownSeconds: Double = 0.5
    /// Optional: after triggering on `dis 0x7D` (rFunBool), immediately write back the
    /// previous bit state (`setFunBool`, cmd=0x03 writeNR) so the vehicle's setting stays unchanged.
    var autoRevertFunBool: Bool = false

    var summary: String {
        let boardStr = board == 0x01 ? "dis" : (board == 0x09 ? "ecu" : (board == 0x23 ? "tft" : String(format: "0x%02X", board)))
        let edgeStr = triggerOnBothEdges ? "单击翻转(0↔1)" : "单击按下(0→1)"
        let revStr = (autoRevertFunBool && board == 0x01 && index == 0x7D) ? " · 自动写回" : ""
        return String(format: "%@ 0x%02X bit%d · %@%@", boardStr, index, bit, edgeStr, revStr)
    }

    private enum Keys {
        static let enabled = "nb.bleTrigger.enabled"
        static let board = "nb.bleTrigger.board"
        static let index = "nb.bleTrigger.index"
        static let bit = "nb.bleTrigger.bit"
        static let bothEdges = "nb.bleTrigger.bothEdges"
        static let autoRevert = "nb.bleTrigger.autoRevertFunBool"
    }

    static func load(defaults: UserDefaults = .standard) -> NinebotBLETriggerBinding {
        var b = NinebotBLETriggerBinding()
        if defaults.object(forKey: Keys.enabled) != nil { b.enabled = defaults.bool(forKey: Keys.enabled) }
        if defaults.object(forKey: Keys.board) != nil { b.board = UInt8(clamping: defaults.integer(forKey: Keys.board)) }
        if defaults.object(forKey: Keys.index) != nil { b.index = UInt8(clamping: defaults.integer(forKey: Keys.index)) }
        if defaults.object(forKey: Keys.bit) != nil { b.bit = min(15, max(0, defaults.integer(forKey: Keys.bit))) }
        if defaults.object(forKey: Keys.bothEdges) != nil { b.triggerOnBothEdges = defaults.bool(forKey: Keys.bothEdges) }
        if defaults.object(forKey: Keys.autoRevert) != nil { b.autoRevertFunBool = defaults.bool(forKey: Keys.autoRevert) }
        return b
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Keys.enabled)
        defaults.set(Int(board), forKey: Keys.board)
        defaults.set(Int(index), forKey: Keys.index)
        defaults.set(bit, forKey: Keys.bit)
        defaults.set(triggerOnBothEdges, forKey: Keys.bothEdges)
        defaults.set(autoRevertFunBool, forKey: Keys.autoRevert)
    }
}

/// Real-time BLE switch/light state monitor + double-flash rising-edge trigger detector.
/// Completely independent of iOS audio focus — works seamlessly while playing any music app.
final class NinebotBLEKeyMonitor {
    static let shared = NinebotBLEKeyMonitor()

    struct RegisterState: Equatable {
        let register: NinebotProbeRegister
        var value: UInt16? = nil
        var lastChangedMask: UInt16 = 0
        var lastReplyAt: TimeInterval = 0
        var lastChangeAt: TimeInterval = 0
        var replyCount: Int = 0
    }

    struct BitChangeEvent: Equatable {
        let timestamp: Date
        let board: UInt8
        let index: UInt8
        let registerName: String
        let bit: Int
        let oldBit: Bool
        let newBit: Bool
        let newValue: UInt16

        var formattedLine: String {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss.SSS"
            let t = f.string(from: timestamp)
            let bName = board == 0x01 ? "dis" : (board == 0x09 ? "ecu" : (board == 0x23 ? "tft" : String(format: "0x%02X", board)))
            return String(format: "[%@] %@ 0x%02X(%@) bit%d: %d→%d (0x%04X)",
                          t, bName, index, registerName, bit, oldBit ? 1 : 0, newBit ? 1 : 0, newValue)
        }
    }

    struct Snapshot: Equatable {
        var states: [RegisterState]
        var events: [BitChangeEvent]
        var binding: NinebotBLETriggerBinding
        var isMonitoringPageOpen: Bool
        var lastTriggeredAt: TimeInterval
        var triggerCount: Int
    }

    private let lock = NSLock()
    private var states: [RegisterState]
    private var events: [BitChangeEvent] = []
    private var binding: NinebotBLETriggerBinding
    private var isMonitoringPageOpen = false
    private var pollCursor = 0
    private var lastTriggeredAt: TimeInterval = 0
    private var triggerCount: Int = 0
    private var suppressRevertUntil: TimeInterval = 0
    private var expectedRevertBit: (board: UInt8, index: UInt8, bit: Int, targetBit: Bool)?
    private var listeners: [UUID: (Snapshot) -> Void] = [:]

    /// Optional hook wired by `NinebotVehicleConnection` to write back `dis 0x7D` (`setFunBool`, cmd=0x03 writeNR)
    /// when `autoRevertFunBool` is enabled.
    var onWriteBackRequest: ((UInt8, UInt8, UInt16) -> Void)?

    init() {
        self.states = NinebotProbeRegister.allCandidates.map { RegisterState(register: $0) }
        self.binding = NinebotBLETriggerBinding.load()
    }

    private func makeSnapshotLocked() -> Snapshot {
        Snapshot(states: states, events: events, binding: binding,
                 isMonitoringPageOpen: isMonitoringPageOpen,
                 lastTriggeredAt: lastTriggeredAt, triggerCount: triggerCount)
    }

    var currentSnapshot: Snapshot {
        lock.withLock { makeSnapshotLocked() }
    }

    func setMonitoringPageOpen(_ open: Bool) {
        let snap: Snapshot = lock.withLock {
            isMonitoringPageOpen = open
            return makeSnapshotLocked()
        }
        notify(snap)
    }

    func updateBinding(_ mutate: (inout NinebotBLETriggerBinding) -> Void) {
        let snap: Snapshot = lock.withLock {
            mutate(&binding)
            binding.save()
            return makeSnapshotLocked()
        }
        notify(snap)
    }

    func clearEvents() {
        let snap: Snapshot = lock.withLock {
            events.removeAll()
            return makeSnapshotLocked()
        }
        notify(snap)
    }

    @discardableResult
    func addListener(_ handler: @escaping (Snapshot) -> Void) -> UUID {
        let id = UUID()
        let snap: Snapshot = lock.withLock {
            listeners[id] = handler
            return makeSnapshotLocked()
        }
        handler(snap)
        return id
    }

    func removeListener(_ id: UUID) {
        lock.withLock { _ = listeners.removeValue(forKey: id) }
    }

    /// Returns the next `(board, index, length)` register to poll.
    /// When the monitor page is open AND a trigger is bound, interleaves the bound register
    /// every other poll for instant response while still scanning all 10 candidates.
    func nextPollRequest() -> (board: UInt8, index: UInt8, length: UInt8)? {
        lock.withLock {
            if isMonitoringPageOpen {
                let tick = pollCursor
                pollCursor &+= 1
                if binding.enabled && (tick % 2 == 0) {
                    return (binding.board, binding.index, 2)
                }
                let idx = (binding.enabled ? (tick / 2) : tick) % NinebotProbeRegister.allCandidates.count
                let reg = NinebotProbeRegister.allCandidates[idx]
                return (reg.board, reg.index, 2)
            }
            if binding.enabled {
                return (binding.board, binding.index, 2)
            }
            return nil
        }
    }

    /// Ingests any decrypted BLE readACK (`cmd == 0x04`) or TLV initiative report (`cmd == 0x21`).
    func ingestFrame(board: UInt8, command: UInt8, index: UInt8, payload: Data,
                     now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if command == NinebotTelemetryRegister.cmdInitiativeReport {
            let bytes = [UInt8](payload)
            var offset = 0
            while offset + 2 <= bytes.count {
                let len = Int(bytes[offset])
                let idx = bytes[offset + 1]
                let end = offset + 2 + len
                guard end <= bytes.count else { break }
                if len >= 2 {
                    let val = UInt16(bytes[offset + 2]) | (UInt16(bytes[offset + 3]) << 8)
                    applyValue(board: board, index: idx, value: val, now: now)
                }
                offset = end
            }
            return
        }
        guard command == NinebotTelemetryRegister.cmdReadACK, payload.count >= 2 else { return }
        let val = UInt16(payload[payload.startIndex]) | (UInt16(payload[payload.startIndex + 1]) << 8)
        applyValue(board: board, index: index, value: val, now: now)
    }

    private func applyValue(board: UInt8, index: UInt8, value: UInt16, now: TimeInterval) {
        var shouldTriggerCycle = false
        var writeBackRequest: (board: UInt8, index: UInt8, value: UInt16)? = nil
        let snap: Snapshot? = lock.withLock {
            guard let pos = states.firstIndex(where: { $0.register.board == board && $0.register.index == index }) else {
                return nil
            }
            let prev = states[pos].value
            states[pos].value = value
            states[pos].lastReplyAt = now
            states[pos].replyCount += 1

            if let prev, prev != value {
                let diff = prev ^ value
                states[pos].lastChangedMask = diff
                states[pos].lastChangeAt = now
                let regName = states[pos].register.name
                let ts = Date()
                for bit in 0..<16 where (diff & (1 << bit)) != 0 {
                    let oldB = (prev & (1 << bit)) != 0
                    let newB = (value & (1 << bit)) != 0
                    events.insert(BitChangeEvent(
                        timestamp: ts, board: board, index: index, registerName: regName,
                        bit: bit, oldBit: oldB, newBit: newB, newValue: value
                    ), at: 0)
                    if events.count > 50 { events.removeLast() }

                    // Ignore our own auto-revert echo so it never causes a double switch!
                    if let exp = expectedRevertBit, now < suppressRevertUntil,
                       exp.board == board, exp.index == index, exp.bit == bit, exp.targetBit == newB {
                        expectedRevertBit = nil
                        continue
                    }

                    // Single-press trigger check: fires immediately on bound bit edge with cooldown!
                    let edgeMatched = binding.triggerOnBothEdges ? (oldB != newB) : (!oldB && newB)
                    if binding.enabled, binding.board == board, binding.index == index, binding.bit == bit,
                       edgeMatched, (now - lastTriggeredAt >= binding.cooldownSeconds) {
                        lastTriggeredAt = now
                        triggerCount += 1
                        shouldTriggerCycle = true

                        if binding.autoRevertFunBool, board == 0x01, index == 0x7D {
                            let revertedValue = value ^ UInt16(1 << bit)
                            suppressRevertUntil = now + 0.9
                            expectedRevertBit = (board: board, index: index, bit: bit, targetBit: oldB)
                            writeBackRequest = (board: board, index: index, value: revertedValue)
                        }
                    }
                }
            }
            return makeSnapshotLocked()
        }
        if shouldTriggerCycle {
            ProjectionControlBus.shared.emit(.cycleMode, source: "ninebot-ble-key", now: now)
        }
        if let wb = writeBackRequest {
            onWriteBackRequest?(wb.board, wb.index, wb.value)
        }
        if let snap { notify(snap) }
    }

    private func notify(_ snapshot: Snapshot) {
        let handlers: [(Snapshot) -> Void] = lock.withLock { Array(listeners.values) }
        for h in handlers { h(snapshot) }
    }
}
