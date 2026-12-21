import Foundation
import Combine
import CoreBluetooth
#if canImport(UIKit)
import UIKit
#endif

/// Manages owner-confirmed Ninebot pairing and the projection navigation session.
@MainActor
final class NinebotVehicleConnection: NSObject, ObservableObject {
    enum Phase: String {
        case idle, scanning, connecting, discovering, preparing, needsPairing
        case pairing, authenticating, starting, active, reconnecting, stopping
        case unavailable, failed
    }

    struct Device: Identifiable, Equatable {
        let id: UUID
        var name: String
        var isConnectable: Bool
        var detail: String
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = CWL("请扫描并选择车辆。")
    @Published private(set) var devices: [Device] = []
    @Published private(set) var isScanning = false
    @Published private(set) var garage: NinebotVehicleSelection
    @Published private(set) var readyForButtonPress = false
    @Published private(set) var debugLogs: [String] = []
    @Published private(set) var staleKeyVehicleID: UUID?
    @Published private(set) var staleKeyVehicleName: String?
    @Published private(set) var tftPartNumber: String?
    @Published private(set) var tftPartNumberFormat: NinebotTftPartNumberFormat?
    @Published private(set) var tftPartNumberHex: String?
    @Published private(set) var tftVersion: UInt16?
    @Published private(set) var tftVersionHex: String?
    @Published private(set) var tftReadStatus = "尚未读取"
    @Published private(set) var tftDiagnosticLogs: [String] = []
    @Published private(set) var tftWifiSSID: String?
    @Published private(set) var tftWifiOtaPort: UInt16?
    @Published private(set) var tftWifiReadStatus = "尚未读取（默认端口 16868）"

    var isAuthenticated: Bool { authenticated && !disconnecting }
    var tftVersionFormatted: String? {
        guard let tftVersion else { return nil }
        let major = (tftVersion >> 8) & 0xFF
        let minor = (tftVersion >> 4) & 0x0F
        let patch = tftVersion & 0x0F
        return "\(tftVersion) (0x\(String(format: "%04X", tftVersion)) / v\(major).\(minor).\(patch))"
    }

    static var tftPartNumberFileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tft_pn.txt")
    }

    var onLog: ((String) -> Void)?
    var onVehicleAutoWake: (() -> Void)?
    var telemetryStore: NinebotTelemetryStore? = .shared
    private let telemetryPoller = NinebotTelemetryPoller()
    private var voltageSource = N3VoltageSource()
    private var keyMonitorTimer: DispatchSourceTimer?

    var canBeginPairing: Bool {
        purpose == .pairing && phase == .needsPairing && peripheral?.state == .connected
    }
    var canQuickRePair: Bool {
        canScan && garage.selected != nil
    }
    var canClearStaleKey: Bool {
        canScan && staleKeyVehicleID != nil
    }
    var canScan: Bool { purpose == nil && pendingProjection == nil && pendingRePair == nil && peripheral == nil }
    var canChooseVehicle: Bool { canScan && !scanRequested }
    var isPairing: Bool { purpose == .pairing || scanRequested || pendingRePair != nil }
    var activeVehicleName: String? { attemptVehicle?.name ?? pendingRePair?.name }

    private enum Purpose { case pairing, projection }

    private struct Outgoing {
        let data: Data
        var offset: Int = 0
    }

    private static let service = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let writeID = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let notifyID = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let garageKey = "ninebot.vehicle.selection"
    static let centralRestoreIdentifier = "com.carwithin.ninebot.ble.central"

    private var central: CBCentralManager!
    private var passiveWakePeripheral: CBPeripheral?
    private var passiveWakeRearmTask: DispatchWorkItem?
    private var passiveWakeCooldownUntil: TimeInterval = 0
    private let defaults: UserDefaults
    private let keyStore = NinebotVehicleKeyStore()
    private var purpose: Purpose?
    private var attemptVehicle: NinebotVehicle?
    private var pendingProjection: NinebotVehicle?
    private var pendingRePair: NinebotVehicle?
    private var autoPairOnPrecomm = false
    // Explicit consent belongs only to the selected peripheral and this attempt.
    private var firstPairing = FirstVehiclePairing()
    private var replaceCandidate = false
    private var rePairScanTargetID: UUID?
    private var wantsSession = false
    private var scanRequested = false
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var scanDetails: [UUID: DiscoveryEvidence] = [:]
    @Published private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var crypto = V2Crypto()
    private var assembler = VehicleBLEFrameAssembler(encrypted: true, maxBufferedBytes: 1024)
    private var authParameter: Data?
    private var serialNumber: Data?
    private var nameBytes = Data()
    private var candidateKeys: [Data] = []
    // Retained across transport attempts so an uncommitted pending key cannot
    // starve the original confirmed key when a wrong key yields only bad MACs.
    private var authenticationAttempts = VehicleAuthenticationAttempts()
    private var currentKey: Data?
    private var authenticated = false
    private var outgoing: [Outgoing] = []
    private var queuedBytes = 0
    private var lastWriteProgress = DispatchTime.now().uptimeNanoseconds
    private var epoch: UInt64 = 0
    private var deadlineTask: DispatchWorkItem?
    private var retryTask: DispatchWorkItem?
    private var reconnectTask: DispatchWorkItem?
    private var writeWatchdog: DispatchWorkItem?
    private var disconnectFallbackTask: DispatchWorkItem?
    private var tftIdentityRetryTask: DispatchWorkItem?
    private var sessionTftPnReceived = false
    private var sessionTftVersionReceived = false
    private var loggedDiscovered: Set<UUID> = []
    private var retries = 0
    private var pairingAckWaitRetries = 0
    private var reconnectCount = 0
    private var pairingDeadline: UInt64 = 0
    private var disconnecting = false
    private var reconnectAfterDisconnect = false
    private var invalidPacketCount = 0
    private var dashboardExitHandled = false
    private var endingAfterExitReply = false
    private var endingAfterStopWrite = false
    private var stopWriteSubmitted = false

    private enum TftStorageKeys {
        static let partNumber = "ninebot.tft.partNumber"
        static let partNumberFormat = "ninebot.tft.partNumberFormat"
        static let partNumberHex = "ninebot.tft.partNumberHex"
        static let version = "ninebot.tft.version"
        static let versionHex = "ninebot.tft.versionHex"
        static let readStatus = "ninebot.tft.readStatus"
        static let diagnosticLogs = "ninebot.tft.diagnosticLogs"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        garage = defaults.data(forKey: Self.garageKey)
            .flatMap { try? JSONDecoder().decode(NinebotVehicleSelection.self, from: $0) }
            ?? NinebotVehicleSelection()
        super.init()
        loadPersistedTftIdentity()
        if garage.selected != nil { status = CWL("启动投屏时将自动连接车辆。") }
    }

    private func prepareCentral() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionShowPowerAlertKey: true,
            CBCentralManagerOptionRestoreIdentifierKey: Self.centralRestoreIdentifier
        ])
    }

    /// Ensures the restored `CBCentralManager` exists when iOS wakes Ninebot_4.3 in background for `.bluetoothCentrals`.
    func ensureCentralRestored() {
        prepareCentral()
    }

    /// Arms a passive, zero-scan `bluetoothd` pending connection to the selected paired Ninebot vehicle
    /// so powering on the scooter wakes Ninebot_4.3 without unlocking the iPhone.
    func syncPassiveAutoWake(cooldownSeconds: TimeInterval = 0) {
        passiveWakeRearmTask?.cancel()
        passiveWakeRearmTask = nil
        let enabled = ProjectionDisplayConfigStore.shared.current.autoStartOnVehicleBLEWake
        guard enabled, let vehicle = garage.selected,
              Advertisement.canAttemptLocalAuthentication(version: vehicle.protocolVersion) else {
            disarmPassiveAutoWake()
            return
        }
        guard canScan else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if cooldownSeconds > 0 {
            passiveWakeCooldownUntil = max(passiveWakeCooldownUntil, now + cooldownSeconds)
        }
        if now < passiveWakeCooldownUntil {
            let wait = passiveWakeCooldownUntil - now
            let task = DispatchWorkItem { [weak self] in self?.syncPassiveAutoWake() }
            passiveWakeRearmTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: task)
            return
        }
        prepareCentral()
        guard central.state == .poweredOn else { return }
        guard passiveWakePeripheral?.identifier != vehicle.id else { return }
        disarmPassiveAutoWake()
        guard let item = peripherals[vehicle.id] ?? central.retrievePeripherals(withIdentifiers: [vehicle.id]).first else {
            return
        }
        passiveWakePeripheral = item
        peripherals[item.identifier] = item
        central.connect(item, options: nil)
        logBLE("已布防锁屏蓝牙无感唤醒：等待 \(vehicle.name) 上电靠近")
    }

    func disarmPassiveAutoWake() {
        passiveWakeRearmTask?.cancel()
        passiveWakeRearmTask = nil
        if let item = passiveWakePeripheral {
            passiveWakePeripheral = nil
            if central?.state == .poweredOn, item !== peripheral, item.state != .disconnected {
                central.cancelPeripheralConnection(item)
            }
        }
    }

    private static let logTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func isHighFrequencyTelemetryFrame(board: UInt8, command: UInt8) -> Bool {
        guard authenticated, board != NinebotTftIdentityProtocol.boardTFT else { return false }
        return command == NinebotTelemetryRegister.cmdRead
            || command == NinebotTelemetryRegister.cmdReadACK
            || command == NinebotTelemetryRegister.cmdInitiativeReport
    }

    private func logBLE(_ message: String) {
        let line = "\(Self.logTimeFormatter.string(from: Date())) \(message)"
        debugLogs.append(line)
        if debugLogs.count > 80 { debugLogs.removeFirst(debugLogs.count - 80) }
        onLog?("九号 BLE：\(message)")
    }

    func clearDebugLogs() {
        debugLogs.removeAll()
    }

    /// Read-only diagnostic query (`cmd=0x01`) for TFT hardware part number (`rTftPN`, 0x23/0x02, 16B)
    /// and TFT firmware version (`rTftV`, 0x23/0x01, 2B). Never writes any vehicle state.
    @discardableResult
    func readTftIdentity(trigger: String = "manual") -> Bool {
        guard authenticated else {
            tftReadStatus = "未认证，无法读取"
            logTftDiagnostic("TFT_PN 跳过（\(trigger)）：尚未完成车辆认证 (authenticated=false, phase=\(phase.rawValue))")
            persistTftIdentitySnapshot()
            return false
        }
        guard !disconnecting else {
            tftReadStatus = "连接正在断开"
            logTftDiagnostic("TFT_PN 跳过（\(trigger)）：蓝牙正在断开 (disconnecting=true, phase=\(phase.rawValue))")
            persistTftIdentitySnapshot()
            return false
        }
        guard peripheral?.state == .connected, writeCharacteristic != nil else {
            tftReadStatus = "蓝牙通道未就绪"
            logTftDiagnostic("TFT_PN 跳过（\(trigger)）：蓝牙发送通道尚未就绪 (phase=\(phase.rawValue))")
            persistTftIdentitySnapshot()
            return false
        }

        tftReadStatus = "正在读取 TFT 料号与版本…"
        var pnSent = false
        var verSent = false
        do {
            try send(command: NinebotTftIdentityProtocol.cmdRead,
                     destination: NinebotTftIdentityProtocol.boardTFT,
                     index: NinebotTftIdentityProtocol.indexPartNumber,
                     payload: Data([NinebotTftIdentityProtocol.partNumberRequestLength]))
            pnSent = true
            logTftDiagnostic("已发送 rTftPN 读取请求（\(trigger)）：dst=0x23 cmd=0x01 idx=0x02 len=0x10")
        } catch {
            tftReadStatus = "rTftPN 发送失败：\(error.localizedDescription)"
            logTftDiagnostic("TFT_PN 发送失败（\(trigger)）：\(error.localizedDescription)")
        }

        do {
            try send(command: NinebotTftIdentityProtocol.cmdRead,
                     destination: NinebotTftIdentityProtocol.boardTFT,
                     index: NinebotTftIdentityProtocol.indexVersion,
                     payload: Data([NinebotTftIdentityProtocol.versionRequestLength]))
            verSent = true
            logTftDiagnostic("已发送 rTftV 读取请求（\(trigger)）：dst=0x23 cmd=0x01 idx=0x01 len=0x02")
        } catch {
            logTftDiagnostic("TFT_VERSION 发送失败（\(trigger)）：\(error.localizedDescription)")
        }
        persistTftIdentitySnapshot()
        return pnSent || verSent
    }

    func tftDiagnosticSummaryText() -> String {
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withInternetDateTime]
        let versionLine: String
        if let v = tftVersion {
            let hex = tftVersionHex ?? String(format: "%04X", v)
            let major = (v >> 8) & 0xFF
            let minor = (v >> 4) & 0x0F
            let patch = v & 0x0F
            versionLine = "\(v) (0x\(hex) / v\(major).\(minor).\(patch))"
        } else {
            versionLine = "(none)"
        }
        var lines: [String] = [
            "# Ninebot_4.3 Ninebot N3 TFT Identity (Read-Only)",
            "updated_at=\(df.string(from: Date()))",
            "vehicle=\(attemptVehicle?.name ?? garage.selected?.name ?? "(none)")",
            "tft_pn=\(tftPartNumber ?? "(none)")",
            "tft_pn_format=\(tftPartNumberFormat?.rawValue ?? "(none)")",
            "tft_pn_hex=\(tftPartNumberHex ?? "(none)")",
            "tft_version=\(versionLine)",
            "status=\(tftReadStatus)",
        ]
        if !tftDiagnosticLogs.isEmpty {
            lines.append("")
            lines.append("[tft_diagnostic_log]")
            lines.append(contentsOf: tftDiagnosticLogs)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func scheduleAutoTftIdentityRead(delaySeconds: Double, trigger: String) {
        tftIdentityRetryTask?.cancel()
        let captured = epoch
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == captured, self.authenticated, !self.disconnecting else { return }
            guard !self.sessionTftPnReceived || !self.sessionTftVersionReceived else { return }
            _ = self.readTftIdentity(trigger: trigger)
        }
        tftIdentityRetryTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: task)
    }

    private func logTftDiagnostic(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "\(formatter.string(from: Date())) \(message)"
        tftDiagnosticLogs.append(line)
        if tftDiagnosticLogs.count > 40 {
            tftDiagnosticLogs.removeFirst(tftDiagnosticLogs.count - 40)
        }
        logBLE(message)
        LocalDiagnosticLog.append("九号 BLE：\(message)")
    }

    private func loadPersistedTftIdentity() {
        tftPartNumber = defaults.string(forKey: TftStorageKeys.partNumber)
        if let rawFmt = defaults.string(forKey: TftStorageKeys.partNumberFormat) {
            tftPartNumberFormat = NinebotTftPartNumberFormat(rawValue: rawFmt)
        }
        tftPartNumberHex = defaults.string(forKey: TftStorageKeys.partNumberHex)
        if defaults.object(forKey: TftStorageKeys.version) != nil {
            let v = defaults.integer(forKey: TftStorageKeys.version)
            if v >= 0 && v <= Int(UInt16.max) { tftVersion = UInt16(v) }
        }
        tftVersionHex = defaults.string(forKey: TftStorageKeys.versionHex)
        if let savedStatus = defaults.string(forKey: TftStorageKeys.readStatus), !savedStatus.isEmpty {
            tftReadStatus = savedStatus
        }
        if let savedLogs = defaults.stringArray(forKey: TftStorageKeys.diagnosticLogs) {
            tftDiagnosticLogs = Array(savedLogs.suffix(40))
        }
    }

    private func persistTftIdentitySnapshot() {
        defaults.set(tftPartNumber, forKey: TftStorageKeys.partNumber)
        defaults.set(tftPartNumberFormat?.rawValue, forKey: TftStorageKeys.partNumberFormat)
        defaults.set(tftPartNumberHex, forKey: TftStorageKeys.partNumberHex)
        if let tftVersion {
            defaults.set(Int(tftVersion), forKey: TftStorageKeys.version)
        }
        defaults.set(tftVersionHex, forKey: TftStorageKeys.versionHex)
        defaults.set(tftReadStatus, forKey: TftStorageKeys.readStatus)
        defaults.set(tftDiagnosticLogs, forKey: TftStorageKeys.diagnosticLogs)

        let text = tftDiagnosticSummaryText()
        let url = Self.tftPartNumberFileURL
        if let data = text.data(using: .utf8) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func handleTftPartNumberReply(_ frame: VehicleBLEFrame) {
        switch NinebotTftIdentityParser.parsePartNumber(frame: frame) {
        case .success(let parsed):
            sessionTftPnReceived = true
            tftPartNumber = parsed.value
            tftPartNumberFormat = parsed.format
            tftPartNumberHex = parsed.rawHex
            tftReadStatus = "已读取 (\(parsed.format.rawValue))"
            let extra16 = parsed.fullAscii16.map { " full16=\($0)" } ?? ""
            logTftDiagnostic("TFT_PN hex=\(parsed.rawHex) ascii=\(parsed.value) fmt=\(parsed.format.rawValue) len=\(parsed.payloadLength)\(extra16)")
            persistTftIdentitySnapshot()
        case .failure(let error):
            let rawHex = NinebotTftIdentityParser.hexString(frame.payload)
            tftPartNumberHex = rawHex
            switch error {
            case let .payloadTooShort(expectedAtLeast, actual, _):
                tftReadStatus = "解析失败：长度不足 (\(actual)B < \(expectedAtLeast)B)"
                logTftDiagnostic("TFT_PN 解析失败（长度不足）：len=\(actual) min=\(expectedAtLeast) hex=\(rawHex)")
            case let .nonPrintableASCII(format, _):
                tftReadStatus = "解析失败：非可打印 ASCII (\(format.rawValue))"
                logTftDiagnostic("TFT_PN 解析失败（非ASCII）：fmt=\(format.rawValue) len=\(frame.payload.count) hex=\(rawHex)")
            case .unexpectedFrame:
                tftReadStatus = "解析失败：非预期应答帧"
                logTftDiagnostic("TFT_PN 解析失败：\(error.localizedDescription)")
            }
            persistTftIdentitySnapshot()
        }
    }

    /// Strictly read-only BLE query for TFT Wi-Fi hotspot SSID (`0x23/0x01/0xE3`, 16B) and
    /// TFT Wi-Fi OTA TCP server port (`0x23/0x01/0xF3`, 4B, default 16868). Never writes to vehicle.
    @discardableResult
    func readTftWifiOtaInfo(trigger: String = "manual") -> Bool {
        guard authenticated else {
            tftWifiReadStatus = "未通过车辆蓝牙认证（请先连车）"
            logTftDiagnostic("TFT_WIFI_OTA 跳过读取(\(trigger))：未通过 BLE 认证")
            return false
        }
        guard !disconnecting else {
            tftWifiReadStatus = "正在断开连接"
            return false
        }
        do {
            try send(command: 0x01, destination: 0x23, index: 0xE3, payload: Data([0x10]))
            try send(command: 0x01, destination: 0x23, index: 0xF3, payload: Data([0x04]))
            tftWifiReadStatus = "正在读取 rSSID / rWifiPORT…"
            logTftDiagnostic("TFT_WIFI_OTA 已发送只读查询(\(trigger))：rSSID(0x23/0xE3) & rWifiPORT(0x23/0xF3)")
            return true
        } catch {
            tftWifiReadStatus = "查询失败：\(error.localizedDescription)"
            logTftDiagnostic("TFT_WIFI_OTA 发送失败(\(trigger))：\(error.localizedDescription)")
            return false
        }
    }

    private func handleTftWifiSsidReply(_ frame: VehicleBLEFrame) {
        let trimmed = frame.payload.prefix { $0 != 0 }
        if let str = String(data: Data(trimmed), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            tftWifiSSID = str
            tftWifiReadStatus = "已读取 SSID=\(str)"
            logTftDiagnostic("TFT_WIFI_SSID=\(str) len=\(frame.payload.count)")
        }
    }

    private func handleTftWifiOtaPortReply(_ frame: VehicleBLEFrame) {
        guard frame.payload.count >= 2 else { return }
        let b = [UInt8](frame.payload)
        let portLE = UInt16(b[0]) | (UInt16(b[1]) << 8)
        let port32 = frame.payload.count >= 4
            ? (UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24))
            : UInt32(portLE)
        if port32 >= 1024 && port32 <= 65535 {
            tftWifiOtaPort = UInt16(port32)
            tftWifiReadStatus = "已读取 OTA TCP 端口 \(port32)"
            logTftDiagnostic("TFT_WIFI_OTA_PORT=\(port32) (0x\(String(format: "%04X", port32)))")
        }
    }

    private func handleTftVersionReply(_ frame: VehicleBLEFrame) {
        switch NinebotTftIdentityParser.parseVersion(frame: frame) {
        case .success(let parsed):
            sessionTftVersionReceived = true
            tftVersion = parsed.value
            tftVersionHex = parsed.hex
            logTftDiagnostic("TFT_VERSION=\(parsed.value) hex=\(parsed.hex) dotted=v\(parsed.dottedString) raw=\(parsed.rawHex)")
            persistTftIdentitySnapshot()
        case .failure(let error):
            let rawHex = NinebotTftIdentityParser.hexString(frame.payload)
            logTftDiagnostic("TFT_VERSION 解析失败：\(error.localizedDescription) hex=\(rawHex)")
            persistTftIdentitySnapshot()
        }
    }

    func clearStaleKey() {
        guard canClearStaleKey, let id = staleKeyVehicleID else { return }
        let name = staleKeyVehicleName ?? id.uuidString
        do {
            try keyStore.remove(for: id)
            staleKeyVehicleID = nil
            staleKeyVehicleName = nil
            logBLE("已清除未完成配对的残留密钥：\(name)")
            transition(.idle, CWL("已清除本机残留密钥，请重新扫描并点选车辆以按 P 键配对。"))
        } catch {
            logBLE("清除残留密钥失败：\(error.localizedDescription)")
            transition(.failed, CWL("删除配对记录失败（{1}）。", [error.localizedDescription]))
        }
    }

    func startScan() {
        guard canScan else { return }
        scanRequested = true
        prepareCentral()
        guard central.state == .poweredOn else {
            reportBluetoothState()
            return
        }
        central.stopScan()
        scanDetails.removeAll()
        devices.removeAll()
        peripherals.removeAll()
        loggedDiscovered.removeAll()
        logBLE("开始扫描九号车辆（centralState=\(central.state.rawValue)）")
        // Some supported vehicles omit the UART service from their advertisement.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        isScanning = true
        transition(.scanning, CWL("正在扫描九号车辆…"))
    }

    func stopScan() {
        scanRequested = false
        if central?.isScanning == true { central.stopScan() }
        isScanning = false
        if phase == .scanning { transition(.idle, CWL("扫描已停止。")) }
    }

    func connectForPairing(_ device: Device) {
        guard canScan else { return }
        guard central?.state == .poweredOn, let evidence = scanDetails[device.id], evidence.isEligible,
              let advertisement = evidence.advertisement, let found = peripherals[device.id] else {
            transition(.failed, CWL("尚未收到可连接的车辆广播，请重新扫描。"))
            return
        }
        let vehicle = NinebotVehicle(id: device.id, name: evidence.localName,
                                     protocolVersion: advertisement.protocolVersion,
                                     serialLength: advertisement.serialNumberLength)
        stopScan()
        begin(.pairing, vehicle: vehicle)
        connectPeripheral(found, ownerInitiated: true)
    }

    private func begin(_ purpose: Purpose, vehicle: NinebotVehicle) {
        self.purpose = purpose
        attemptVehicle = vehicle
        wantsSession = true
        reconnectCount = 0
        authenticationAttempts = VehicleAuthenticationAttempts()
    }

    /// Explicit UI action only. Reconnects to the currently selected vehicle and
    /// immediately triggers SET_PWD so the user only needs to press the P button.
    func rePairSelectedVehicle() {
        guard canScan, let vehicle = garage.selected else { return }
        logBLE("发起一键重新配对：\(vehicle.name)")
        pendingRePair = vehicle
        prepareCentral()
        if central.state == .poweredOn { startPendingRePair() }
        else { reportBluetoothState() }
    }

    private func startPendingRePair() {
        guard peripheral == nil, let vehicle = pendingRePair else { return }
        pendingRePair = nil
        replaceCandidate = true
        autoPairOnPrecomm = true
        begin(.pairing, vehicle: vehicle)
        if let item = peripherals[vehicle.id] ?? central.retrievePeripherals(withIdentifiers: [vehicle.id]).first {
            connectPeripheral(item)
        } else {
            rePairScanTargetID = vehicle.id
            logBLE("系统缓存中无已保存外设，启动定向扫描：\(vehicle.name)")
            central.stopScan()
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            isScanning = true
            transition(.scanning, CWL("正在查找已保存车辆 {1}…", [vehicle.name]))
            armDeadline(seconds: 15) { connection in
                connection.rePairScanTargetID = nil
                if connection.central?.isScanning == true { connection.central.stopScan() }
                connection.isScanning = false
                connection.fail(CWL("未扫描到已保存车辆，请确认车辆已通电且未被其他 App 占用蓝牙。"), retryable: false)
            }
        }
    }

    /// Requires the owner’s explicit pairing action. Neither restoration nor authentication failure
    /// is permitted to call SET_PWD or generate a replacement key automatically.
    func beginPairing(forceNew: Bool = false) {
        guard canBeginPairing, let selection = attemptVehicle, let authParameter else { return }
        do {
            let key = try keyStore.prepareCandidate(for: selection.id, forceNew: forceNew)
            authenticationAttempts = VehicleAuthenticationAttempts()
            candidateKeys.removeAll()
            currentKey = key
            wantsSession = true
            try crypto.setKey(nameBytes, authParameter)
            readyForButtonPress = false
            pairingAckWaitRetries = 0
            pairingDeadline = DispatchTime.now().uptimeNanoseconds + 60_000_000_000
            transition(.pairing, CWL("正在等待车机进入配对状态（约 5–8 秒），请先不要按 P 键…"))
            try send(command: 0x5c, destination: 0x04, payload: key)
            schedulePairingRetry()
        } catch {
            fail(CWL("无法开始配对：{1}", [error.localizedDescription]), retryable: false)
        }
    }

    func selectVehicle(_ id: UUID?) {
        guard canChooseVehicle else { return }
        updateGarage { $0.select(id) }
        transition(.idle, garage.selected == nil ? CWL("已关闭自动连接。") : CWL("启动投屏时将自动连接车辆。"))
    }

    func forgetVehicle(_ id: UUID) {
        guard canChooseVehicle, garage.vehicles.contains(where: { $0.id == id }) else { return }
        do {
            try keyStore.remove(for: id)
            updateGarage { $0.remove(id) }
            transition(.idle, CWL("已删除本机配对记录。"))
        } catch {
            transition(.failed, CWL("删除配对记录失败（{1}）。", [error.localizedDescription]))
        }
    }

    private func updateGarage(_ update: (inout NinebotVehicleSelection) -> Void) {
        var changed = garage
        update(&changed)
        garage = changed
        defaults.set(try? JSONEncoder().encode(changed), forKey: Self.garageKey)
    }

    func cancelPairing() {
        pendingRePair = nil
        autoPairOnPrecomm = false
        rePairScanTargetID = nil
        stopScan()
        guard purpose == .pairing else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        if disconnecting { finishAttempt() }
        else { finishDisconnect(message: CWL("已结束车辆配对连接。")) }
    }

    func startProjection() {
        guard let vehicle = garage.selected, pendingProjection == nil else { return }
        if purpose == .projection && wantsSession { return }
        passiveWakeRearmTask?.cancel()
        passiveWakeRearmTask = nil
        passiveWakePeripheral = nil
        pendingProjection = vehicle
        cancelPairing()
        startPendingProjection()
    }

    private func startPendingProjection() {
        guard peripheral == nil, let vehicle = pendingProjection else { return }
        pendingProjection = nil
        begin(.projection, vehicle: vehicle)
        prepareCentral()
        if central.state == .poweredOn { reconnectVehicle() }
        else { reportBluetoothState() }
    }

    func stopProjection() {
        pendingProjection = nil
        guard purpose == .projection, wantsSession else { return }
        wantsSession = false
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAfterDisconnect = false
        retryTask?.cancel()
        deadlineTask?.cancel()
        if disconnecting {
            finishAttempt()
            return
        }
        guard let peripheral, peripheral.state == .connected, authenticated,
              phase == .starting || phase == .active else {
            finishDisconnect(message: CWL("车辆导航连接已停止。"))
            return
        }
        // Complete a partially submitted frame before sending STOP on the byte stream.
        retainOnlyPartialWrite()
        transition(.stopping, CWL("正在通知仪表停止导航…"))
        endingAfterStopWrite = true
        stopWriteSubmitted = false
        armDeadline(seconds: 2) { connection in
            connection.finishDisconnect(message: connection.stopWriteSubmitted
                ? CWL("停止指令已发送，会话已断开。") : CWL("会话已断开；停止指令未完整发送。"))
        }
        do {
            try send(command: 0x71, destination: 0x23, payload: Data([0]))
        } catch { finishDisconnect(message: CWL("已断开；停止指令未能发送。")) }
    }

    private func transition(_ next: Phase, _ message: String) {
        phase = next
        status = message
    }

    private func upsert(_ device: Device) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            if devices[index] != device { devices[index] = device }
        }
        else if devices.count < 100 { devices.append(device) }
    }

    private func connectPeripheral(_ item: CBPeripheral, ownerInitiated: Bool = false) {
        guard central.state == .poweredOn, wantsSession, let selection = attemptVehicle,
              item.identifier == selection.id, Advertisement.canAttemptLocalAuthentication(version: selection.protocolVersion) else { return }
        resetAttempt()
        if ownerInitiated && purpose == .pairing { firstPairing.authorize(selection.id) }
        peripheral = item
        peripherals[item.identifier] = item
        item.delegate = self
        nameBytes = Data(selection.name.utf8.suffix(16))
        logBLE("发起连接 \(selection.name) · purpose=\(purpose == .pairing ? "pairing" : "projection") · v\(selection.protocolVersion) · advSNLen=\(selection.serialLength.map(String.init) ?? "nil") · state=\(item.state.rawValue)")
        transition(.connecting, CWL("正在连接 {1}…", [selection.name]))
        if item.state == .disconnecting {
            disconnecting = true
            reconnectAfterDisconnect = true
            transition(.reconnecting, CWL("等待上一条蓝牙连接完全断开后再恢复会话。"))
            scheduleDisconnectFallback()
        } else {
            // A system-connected peripheral may belong only to another app.
            // Claim it through this central before using its GATT services.
            central.connect(item)
            armDeadline(seconds: 15) { $0.fail(CWL("蓝牙连接超时。"), retryable: true) }
        }
    }

    private func discover(_ item: CBPeripheral) {
        guard isCurrent(item), !disconnecting, wantsSession else { return }
        deadlineTask?.cancel()
        logBLE("蓝牙已连接，开始发现服务 6E400001")
        transition(.discovering, CWL("正在查找指令服务和通知通道…"))
        item.discoverServices([Self.service])
        armDeadline(seconds: 12) { $0.fail(CWL("蓝牙服务发现或通知启用超时。"), retryable: true) }
    }

    private func beginPrecommunication() {
        guard wantsSession, !disconnecting, let selection = attemptVehicle else { return }
        do {
            deadlineTask?.cancel()
            assembler.reset()
            crypto = V2Crypto()
            crypto.resetSerial()
            try crypto.setKey(nameBytes, nil)
            // Read before proceeding: a locked/unavailable Keychain must not look
            // like an unpaired vehicle and trigger accidental key replacement.
            let record = try keyStore.load(for: selection.id)
            if record.confirmedKey == nil, record.pendingKey != nil,
               !garage.vehicles.contains(where: { $0.id == selection.id }) {
                staleKeyVehicleID = selection.id
                staleKeyVehicleName = selection.name
            }
            firstPairing.inspect(selection.id, known: garage.vehicles.contains { $0.id == selection.id },
                                 hasStoredKey: record.confirmedKey != nil || record.pendingKey != nil)
            candidateKeys = autoPairOnPrecomm ? [] : authenticationAttempts.remaining(from: record.authenticationCandidates)
            logBLE("开始 0x5B PRE_COMM：nameLen=\(nameBytes.count) · confirmed=\(record.confirmedKey?.count ?? 0)B · pending=\(record.pendingKey?.count ?? 0)B(ack=\(record.pendingWriteAcknowledged)) · candidates=\(candidateKeys.count) · autoPair=\(autoPairOnPrecomm)")
            retries = 0
            transition(.preparing, CWL("正在读取车辆认证参数…"))
            try send(command: 0x5b, destination: 0x04)
            scheduleHandshakeRetry(for: .preparing)
        } catch { fail(CWL("读取认证参数失败：{1}", [error.localizedDescription]), retryable: false) }
    }

    private func beginAuthentication(with key: Data) {
        guard let authParameter, let serialNumber else { return }
        do {
            retryTask?.cancel()
            retries = 0
            currentKey = key
            try crypto.setKey(key, authParameter)
            logBLE("开始 0x5D AUTH：keyLen=\(key.count)B · snLen=\(serialNumber.count)B")
            transition(.authenticating, CWL("正在用本机保存的密钥认证…"))
            try send(command: 0x5d, destination: 0x04, payload: serialNumber)
            scheduleHandshakeRetry(for: .authenticating)
        } catch { fail(CWL("认证指令发送失败：{1}", [error.localizedDescription]), retryable: false) }
    }

    private func requestNavigation() {
        do {
            retries = 0
            transition(.starting, CWL("认证成功，正在等待仪表确认开启导航…"))
            try send(command: 0x71, destination: 0x23, payload: Data([1]))
            scheduleHandshakeRetry(for: .starting)
        } catch { fail(CWL("开启导航失败：{1}", [error.localizedDescription]), retryable: true) }
    }

    private func startTelemetryPolling() {
        let sessionEpoch = epoch
        voltageSource = N3VoltageSource()
        telemetryPoller.start { [weak self] board, index, length in
            Task { @MainActor [weak self] in
                guard let self, self.epoch == sessionEpoch, self.authenticated, !self.disconnecting else { return }
                if index == NinebotTelemetryRegister.packVoltage.index {
                    guard self.purpose == .projection, self.wantsSession, self.phase == .active,
                          !self.endingAfterStopWrite, self.outgoing.isEmpty else { return }
                    let query = self.voltageSource.next(ProcessInfo.processInfo.systemUptime)
                    try? self.send(command: NinebotTelemetryRegister.cmdRead, destination: query.board,
                                   index: query.index, payload: Data([length]))
                    return
                }
                try? self.send(command: NinebotTelemetryRegister.cmdRead, destination: board,
                               index: index, payload: Data([length]))
            }
        }
        keyMonitorTimer?.cancel()
        NinebotBLEKeyMonitor.shared.onWriteBackRequest = { [weak self] board, index, value in
            Task { @MainActor [weak self] in
                guard let self, self.authenticated, !self.disconnecting else { return }
                let lo = UInt8(value & 0xFF)
                let hi = UInt8((value >> 8) & 0xFF)
                do {
                    try self.send(command: 0x03, destination: board, index: index, payload: Data([lo, hi]))
                    self.logBLE(String(format: "已自动反向写回 0x%02X 0x%02X = 0x%04X (setFunBool)", board, index, value))
                } catch {
                    self.logBLE("自动反向写回失败：\(error.localizedDescription)")
                }
            }
        }
        let kt = DispatchSource.makeTimerSource(queue: .main)
        kt.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(140), leeway: .milliseconds(25))
        kt.setEventHandler { [weak self] in
            guard let self, self.authenticated, !self.disconnecting else { return }
            if let req = NinebotBLEKeyMonitor.shared.nextPollRequest() {
                try? self.send(command: NinebotTelemetryRegister.cmdRead, destination: req.board,
                               index: req.index, payload: Data([req.length]))
            }
        }
        keyMonitorTimer = kt
        kt.resume()
    }

    private func handle(_ frame: VehicleBLEFrame) {
        if !isHighFrequencyTelemetryFrame(board: frame.src, command: frame.command) {
            let dataDetail = frame.command == 0x71 && !frame.payload.isEmpty
                ? " data=" + frame.payload.map { String(format: "%02X", Int($0)) }.joined()
                : ""
            logBLE("RX src=0x\(String(format: "%02X", Int(frame.src))) dst=0x\(String(format: "%02X", Int(frame.dst))) cmd=0x\(String(format: "%02X", Int(frame.command))) idx=0x\(String(format: "%02X", Int(frame.index))) len=\(frame.payload.count)\(dataDetail) phase=\(phase.rawValue)")
        }
        guard frame.dst == 0x3e, !disconnecting else { return }
        if frame.src == NinebotTftIdentityProtocol.boardTFT,
           frame.command == NinebotTftIdentityProtocol.cmdReadACK,
           frame.index == NinebotTftIdentityProtocol.indexPartNumber {
            handleTftPartNumberReply(frame)
            return
        }
        if frame.src == NinebotTftIdentityProtocol.boardTFT,
           frame.command == NinebotTftIdentityProtocol.cmdReadACK,
           frame.index == NinebotTftIdentityProtocol.indexVersion {
            handleTftVersionReply(frame)
            return
        }
        if frame.src == NinebotTftIdentityProtocol.boardTFT,
           frame.command == NinebotTftIdentityProtocol.cmdReadACK,
           frame.index == 0xE3 {
            handleTftWifiSsidReply(frame)
            return
        }
        if frame.src == NinebotTftIdentityProtocol.boardTFT,
           frame.command == NinebotTftIdentityProtocol.cmdReadACK,
           frame.index == 0xF3 {
            handleTftWifiOtaPortReply(frame)
            return
        }
        if frame.command == NinebotTelemetryRegister.cmdReadACK || frame.command == NinebotTelemetryRegister.cmdInitiativeReport {
            if authenticated, purpose == .projection, wantsSession, phase == .active,
               !endingAfterStopWrite, frame.command == NinebotTelemetryRegister.cmdReadACK {
                let now = ProcessInfo.processInfo.systemUptime
                if let cv = voltageSource.accept(board: frame.src, index: frame.index, payload: frame.payload, now: now),
                   frame.src != NinebotTelemetryRegister.boardDIS {
                    telemetryStore?.acceptBMSVoltage(cv, now: now)
                }
            }
            NinebotBLEKeyMonitor.shared.ingestFrame(board: frame.src, command: frame.command, index: frame.index, payload: frame.payload)
            if frame.src == NinebotTelemetryRegister.boardDIS {
                if authenticated && !disconnecting {
                    telemetryStore?.ingestFrame(board: frame.src, command: frame.command, index: frame.index, payload: frame.payload)
                }
                return
            }
            if frame.src == 0x09 || frame.src == 0x23 {
                return
            }
        }
        if frame.src == 0x23, frame.command == 0x71 {
            if frame.index == 0xff, frame.payload == Data([0]), authenticated, purpose == .projection {
                handleDashboardExit()
            } else if frame.index == 0x30, authenticated, wantsSession, purpose == .projection {
                // An asynchronous inquiry, never a start ACK and never a timer.
                do {
                    try send(command: 0x71, destination: 0x23, index: 0x30, payload: Data([1]))
                } catch { fail(CWL("回复仪表导航状态失败。"), retryable: true) }
            } else if VehicleNavigationPolicy.isNavigationStartAcknowledgement(frame) {
                if phase == .starting, authenticated, wantsSession {
                    retryTask?.cancel()
                    reconnectCount = 0
                    logBLE("仪表已确认导航开启（0x71 ACK）")
                    transition(.active, CWL("仪表已确认导航开启。"))
                    startTelemetryPolling()
                    if !sessionTftPnReceived || !sessionTftVersionReceived {
                        scheduleAutoTftIdentityRead(delaySeconds: 0.8, trigger: "post-active-retry")
                    }
                }
                // STOP has the same empty ACK as START. An older START ACK can
                // arrive here, so it must never clear a still-queued STOP or be
                // described as a confirmed stop. STOP uses a bounded flush below.
            }
            return
        }
        guard frame.src == 0x04 else { return }
        do {
            switch (phase, frame.command) {
            case (.preparing, 0x5b):
                let remaining = frame.payload.count - 16
                let advLen = attemptVehicle?.serialLength
                let serialLength: Int
                if let advLen, advLen > 0, advLen <= 64, remaining >= advLen {
                    serialLength = advLen
                } else if remaining > 0, remaining <= 64 {
                    serialLength = remaining
                } else {
                    serialLength = 14
                }
                logBLE("0x5B 回包：idx=\(frame.index) · payloadLen=\(frame.payload.count) · rem=\(remaining) · advSNLen=\(advLen.map(String.init) ?? "nil") · usedSNLen=\(serialLength)")
                guard serialLength > 0, serialLength <= 64,
                      frame.payload.count >= 16 + serialLength else {
                    fail(CWL("车辆返回的认证信息长度无效。"), retryable: false)
                    return
                }
                retryTask?.cancel()
                authParameter = Data(frame.payload.prefix(16))
                serialNumber = Data(frame.payload.dropFirst(16).prefix(serialLength))
                try crypto.setAuthParam(authParameter!)
                crypto.startSerial()
                if frame.index != 0, !candidateKeys.isEmpty {
                    beginAuthentication(with: candidateKeys.removeFirst())
                } else {
                    guard purpose == .pairing else {
                        fail(CWL("此车需要重新配对。请停止投屏，再打开「车辆配对」。"), retryable: false)
                        return
                    }
                    if autoPairOnPrecomm || firstPairing.consume(attemptVehicle?.id, validIndex: frame.index <= 1) {
                        autoPairOnPrecomm = false
                        let fresh = replaceCandidate
                        replaceCandidate = false
                        transition(.needsPairing, CWL("正在发起配对，请等待车机提示…"))
                        beginPairing(forceNew: fresh)
                    } else {
                        wantsSession = false
                        transition(.needsPairing, CWL("点击「建立本机配对」，然后按一下车上的 P 键确认。"))
                    }
                }
            case (.pairing, 0x5c):
                if frame.index == 1, let key = currentKey, let selection = attemptVehicle {
                    retryTask?.cancel()
                    readyForButtonPress = false
                    logBLE("0x5C 已收到车端确认(idx=1)，切入 0x5D 认证")
                    try keyStore.acknowledgeWrite(key, for: selection.id)
                    candidateKeys.removeAll()
                    beginAuthentication(with: key)
                } else if frame.index == 0, !readyForButtonPress {
                    readyForButtonPress = true
                    pairingAckWaitRetries = 0
                    pairingDeadline = DispatchTime.now().uptimeNanoseconds + 60_000_000_000
                    logBLE("车机已进入配对确认状态(0x5C idx=0)，现在请按 P 键")
                    #if canImport(UIKit)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                    transition(.pairing, CWL("车机已就绪！请现在短按一下车上的 P 键确认配对。"))
                }
                // Repeated idx=0 replies mean the vehicle is still waiting for P button press.
            case (.authenticating, 0x5d):
                retryTask?.cancel()
                if frame.index == 1, let key = currentKey, let selection = attemptVehicle {
                    try keyStore.confirmAuthentication(key, for: selection.id)
                    staleKeyVehicleID = nil
                    staleKeyVehicleName = nil
                    authenticated = true
                    authenticationAttempts = VehicleAuthenticationAttempts()
                    candidateKeys.removeAll()
                    logBLE("0x5D 认证成功！purpose=\(purpose == .pairing ? "pairing" : "projection")")
                    if purpose == .pairing {
                        updateGarage { $0.saveAuthenticated(selection) }
                        finishDisconnect(message: garage.selected?.id == selection.id
                            ? CWL("认证通过，配对凭据已保存。返回首页即可启动投屏。")
                            : CWL("认证通过，配对凭据已保存。请在「已配对车辆」中选择这台车。"))
                    } else if purpose == .projection && wantsSession {
                        requestNavigation()
                        scheduleAutoTftIdentityRead(delaySeconds: 0.25, trigger: "post-auth")
                    }
                } else {
                    logBLE("0x5D 被车端拒绝：idx=\(frame.index)")
                    authenticationFailed(CWL("车辆未接受保存的密钥。"))
                }
            default: break
            }
        } catch { fail(CWL("认证处理失败：{1}", [error.localizedDescription]), retryable: false) }
    }

    private func send(command: UInt8, destination: UInt8, index: UInt8 = 0, payload: Data = Data()) throws {
        guard let peripheral, peripheral.state == .connected, writeCharacteristic != nil else {
            throw SessionError.message(CWL("蓝牙发送通道尚未就绪。"))
        }
        let frame = VehicleBLEFrame(src: 0x3e, dst: destination, command: command, index: index, payload: payload)
        guard VehicleNavigationPolicy.permits(frame, pairing: purpose == .pairing && phase == .pairing,
                                             authenticated: authenticated,
                                             wantsNavigation: purpose == .projection && wantsSession) else {
            throw SessionError.message(CWL("当前车辆会话不允许发送该命令。"))
        }
        let plain = try frame.encode()
        let wire = try crypto.encrypt(plain)
        if !isHighFrequencyTelemetryFrame(board: destination, command: command) {
            logBLE("TX dst=0x\(String(format: "%02X", Int(destination))) cmd=0x\(String(format: "%02X", Int(command))) idx=0x\(String(format: "%02X", Int(index))) payloadLen=\(payload.count) wireLen=\(wire.count) canWriteNR=\(peripheral.canSendWriteWithoutResponse)")
        }
        guard outgoing.count < 16, queuedBytes + wire.count <= 4096 else {
            throw SessionError.message(CWL("蓝牙发送队列拥塞。"))
        }
        let wasEmpty = outgoing.isEmpty
        outgoing.append(Outgoing(data: wire))
        queuedBytes += wire.count
        if wasEmpty { lastWriteProgress = DispatchTime.now().uptimeNanoseconds }
        pumpWrites()
    }

    private func pumpWrites() {
        guard let peripheral, peripheral.state == .connected, let characteristic = writeCharacteristic,
              !disconnecting else { return }
        let maximum = peripheral.maximumWriteValueLength(for: .withoutResponse)
        guard maximum > 0 else { fail(CWL("蓝牙协商的写入长度无效。"), retryable: false); return }
        while peripheral.canSendWriteWithoutResponse && !outgoing.isEmpty {
            var first = outgoing[0]
            let end = min(first.data.count, first.offset + maximum)
            let chunk = first.data.subdata(in: first.offset..<end)
            peripheral.writeValue(chunk, for: characteristic, type: .withoutResponse)
            first.offset = end
            queuedBytes -= chunk.count
            lastWriteProgress = DispatchTime.now().uptimeNanoseconds
            if first.offset == first.data.count { outgoing.removeFirst() }
            else { outgoing[0] = first }
        }
        writeWatchdog?.cancel()
        writeWatchdog = nil
        if !outgoing.isEmpty { scheduleWriteWatchdog() }
        else if endingAfterExitReply {
            // writeNR has no protocol ACK. Give the controller a bounded flush
            // window, then release BLE without ever setting navigation to 1 again.
            endingAfterExitReply = false
            armDeadline(seconds: 0.5) { $0.finishDisconnect(message: CWL("仪表已主动结束导航，会话已停止。")) }
        } else if endingAfterStopWrite {
            endingAfterStopWrite = false
            stopWriteSubmitted = true
            armDeadline(seconds: 0.5) { $0.finishDisconnect(message: CWL("停止指令已发送，会话已断开。")) }
        }
    }

    private func retainOnlyPartialWrite() {
        if let first = outgoing.first, first.offset > 0 {
            outgoing = [first]
            queuedBytes = first.data.count - first.offset
        } else {
            outgoing.removeAll()
            queuedBytes = 0
        }
    }

    private func handleDashboardExit() {
        // Firmware sends this report three times. Clearing intent immediately and
        // handling it once also prevents late start ACKs or reconnects reviving it.
        guard !dashboardExitHandled else { return }
        dashboardExitHandled = true
        wantsSession = false
        reconnectAfterDisconnect = false
        reconnectTask?.cancel()
        retryTask?.cancel()
        retainOnlyPartialWrite()
        transition(.stopping, CWL("仪表已主动结束导航，正在确认退出；不会自动重新开启。"))
        endingAfterExitReply = true
        armDeadline(seconds: 2) { $0.finishDisconnect(message: CWL("仪表已主动结束导航，会话已停止。")) }
        do {
            // M5 setNaviExit is writeNR, command 71/index FF with absent data.
            try send(command: 0x71, destination: 0x23, index: 0xff)
        } catch { finishDisconnect(message: CWL("仪表已主动结束导航，会话已停止。")) }
    }

    private func scheduleWriteWatchdog() {
        let captured = epoch
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == captured, !self.outgoing.isEmpty else { return }
            if DispatchTime.now().uptimeNanoseconds - self.lastWriteProgress >= 8_000_000_000 {
                self.fail(CWL("蓝牙写入长时间受阻，将重新建立会话。"), retryable: true)
            } else { self.pumpWrites() }
        }
        writeWatchdog = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: task)
    }

    private func scheduleHandshakeRetry(for expected: Phase) {
        retryTask?.cancel()
        let captured = epoch
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == captured, self.phase == expected,
                  self.wantsSession, !self.disconnecting else { return }
            guard self.outgoing.isEmpty else { self.scheduleHandshakeRetry(for: expected); return }
            guard self.retries < (expected == .starting ? 4 : 2) else {
                if expected == .authenticating { self.authenticationFailed(CWL("车辆密钥认证超时。")) }
                else {
                    let timeout = expected == .starting
                        ? CWL("仪表开启导航确认超时。")
                        : CWL("读取车辆认证参数超时。")
                    self.fail(timeout, retryable: true)
                }
                return
            }
            self.retries += 1
            do {
                switch expected {
                case .preparing: try self.send(command: 0x5b, destination: 0x04)
                case .authenticating:
                    guard let serial = self.serialNumber else { return }
                    try self.send(command: 0x5d, destination: 0x04, payload: serial)
                case .starting: try self.send(command: 0x71, destination: 0x23, payload: Data([1]))
                default: return
                }
                self.scheduleHandshakeRetry(for: expected)
            } catch { self.fail(CWL("蓝牙重试发送失败。"), retryable: true) }
        }
        retryTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + (expected == .starting ? 1 : 3), execute: task)
    }

    private func schedulePairingRetry() {
        retryTask?.cancel()
        let captured = epoch
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == captured, self.phase == .pairing, self.wantsSession else { return }
            if DispatchTime.now().uptimeNanoseconds >= self.pairingDeadline {
                self.readyForButtonPress = false
                self.currentKey = nil
                self.wantsSession = false
                self.transition(.needsPairing, CWL("等待 P 键确认超时。请重新点击「建立本机配对」，等提示「车机已就绪」后再按车上的 P 键。"))
                return
            }
            if !self.readyForButtonPress {
                self.pairingAckWaitRetries += 1
                if self.pairingAckWaitRetries >= 8 {
                    self.logBLE("连续 8 次 0x5C 未收到车机就绪回包(idx=0)，自动重连重试配对")
                    self.autoPairOnPrecomm = true
                    self.fail(CWL("车机未响应配对请求，正在自动重连重试（请先不要按 P 键）…"), retryable: true)
                    return
                }
            }
            do {
                if self.outgoing.isEmpty, let key = self.currentKey {
                    try self.send(command: 0x5c, destination: 0x04, payload: key)
                }
                self.schedulePairingRetry()
            } catch { self.fail(CWL("配对发送失败，待确认密钥仍已保存。"), retryable: false) }
        }
        retryTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: task)
    }

    private func armDeadline(seconds: Double, action: @escaping (NinebotVehicleConnection) -> Void) {
        deadlineTask?.cancel()
        let captured = epoch
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == captured else { return }
            action(self)
        }
        deadlineTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: task)
    }

    private func resetAttempt() {
        firstPairing = FirstVehiclePairing()
        epoch &+= 1
        deadlineTask?.cancel()
        retryTask?.cancel()
        writeWatchdog?.cancel()
        disconnectFallbackTask?.cancel()
        tftIdentityRetryTask?.cancel()
        deadlineTask = nil
        retryTask = nil
        writeWatchdog = nil
        disconnectFallbackTask = nil
        tftIdentityRetryTask = nil
        sessionTftPnReceived = false
        sessionTftVersionReceived = false
        outgoing.removeAll()
        queuedBytes = 0
        assembler.reset()
        crypto = V2Crypto()
        authenticated = false
        voltageSource = N3VoltageSource()
        telemetryPoller.stop()
        telemetryStore?.clearVoltage()
        keyMonitorTimer?.cancel()
        keyMonitorTimer = nil
        authParameter = nil
        serialNumber = nil
        currentKey = nil
        candidateKeys.removeAll()
        writeCharacteristic = nil
        notifyCharacteristic = nil
        invalidPacketCount = 0
        readyForButtonPress = false
        pairingAckWaitRetries = 0
        dashboardExitHandled = false
        endingAfterExitReply = false
        endingAfterStopWrite = false
        stopWriteSubmitted = false
        disconnecting = false
    }

    private func scheduleDisconnectFallback() {
        disconnectFallbackTask?.cancel()
        let captured = epoch
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == captured, self.disconnecting else { return }
            self.logBLE("断开连接回调超时，强制复位 BLE 状态（reconnect=\(self.reconnectAfterDisconnect)）")
            let retry = self.wantsSession && self.reconnectAfterDisconnect
            self.disconnecting = false
            self.reconnectAfterDisconnect = false
            self.peripheral = nil
            if retry { self.scheduleReconnect() }
            else if self.purpose != nil { self.finishAttempt() }
            else { self.startPendingProjection() }
        }
        disconnectFallbackTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: task)
    }

    private func authenticationFailed(_ reason: String) {
        logBLE("认证失败：\(reason) · remainingCandidates=\(authenticationAttempts.remaining(from: candidateKeys).count)")
        if let currentKey { authenticationAttempts.reject(currentKey) }
        if !authenticationAttempts.remaining(from: candidateKeys).isEmpty {
            fail(CWL("{1} 将重新握手尝试另一份已保存密钥。", [reason]), retryable: true)
        } else {
            if let selection = attemptVehicle, !garage.vehicles.contains(where: { $0.id == selection.id }) {
                staleKeyVehicleID = selection.id
                staleKeyVehicleName = selection.name
            }
            fail(CWL("{1} 已停止自动重试。可在「车辆配对」清除残留密钥后重新扫描配对。", [reason]), retryable: false)
        }
    }

    private func fail(_ message: String, retryable: Bool) {
        logBLE("状态失败(phase=\(phase.rawValue), retryable=\(retryable), reconnectCount=\(reconnectCount))：\(message)")
        reconnectTask?.cancel()
        reconnectTask = nil
        let shouldReconnect = retryable && wantsSession && reconnectCount < 5
        transition(shouldReconnect ? .reconnecting : .failed, message)
        if !shouldReconnect { finishAttempt() }
        resetAttempt()
        reconnectAfterDisconnect = shouldReconnect
        if let peripheral, peripheral.state != .disconnected {
            disconnecting = true
            central.cancelPeripheralConnection(peripheral)
            scheduleDisconnectFallback()
            // Never start another attempt on the same CBPeripheral until its old
            // connection has actually ended: delegates do not carry our epoch.
        } else {
            peripheral = nil
            if shouldReconnect { scheduleReconnect() }
            else { startPendingProjection() }
        }
    }

    private func finishDisconnect(message: String) {
        logBLE("结束连接：\(message)")
        finishAttempt()
        resetAttempt()
        reconnectAfterDisconnect = false
        transition(.idle, message)
        if let peripheral, peripheral.state != .disconnected {
            disconnecting = true
            central.cancelPeripheralConnection(peripheral)
            scheduleDisconnectFallback()
        } else {
            peripheral = nil
            startPendingProjection()
        }
    }

    private func finishAttempt() {
        firstPairing = FirstVehiclePairing()
        replaceCandidate = false
        wantsSession = false
        purpose = nil
        attemptVehicle = nil
        autoPairOnPrecomm = false
        rePairScanTargetID = nil
    }

    private func scheduleReconnect() {
        guard wantsSession, central.state == .poweredOn, !disconnecting else { return }
        guard reconnectCount < 5 else {
            finishAttempt()
            transition(.failed, CWL("连续重连失败。请重新发起连接。"))
            return
        }
        reconnectTask?.cancel()
        reconnectCount += 1
        let delay = min(20.0, pow(2.0, Double(reconnectCount)))
        let message = autoPairOnPrecomm
            ? CWL("正在重置配对会话，{1} 秒后重连（{2}/5），请先不要按 P 键…", [String(Int(delay)), String(reconnectCount)])
            : CWL("连接中断，{1} 秒后重连（{2}/5）；不会自动重新配对。", [String(Int(delay)), String(reconnectCount)])
        transition(.reconnecting, message)
        let captured = epoch
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == captured, self.wantsSession else { return }
            self.reconnectVehicle()
        }
        reconnectTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    private func reconnectVehicle() {
        guard central.state == .poweredOn, let selection = attemptVehicle,
              Advertisement.canAttemptLocalAuthentication(version: selection.protocolVersion), wantsSession, peripheral == nil else { return }
        if let item = peripherals[selection.id] ?? central.retrievePeripherals(withIdentifiers: [selection.id]).first {
            connectPeripheral(item)
        } else {
            finishAttempt()
            transition(.failed, CWL("系统找不到已保存的车辆，请重新扫描。"))
        }
    }

    private func isCurrent(_ item: CBPeripheral) -> Bool { peripheral === item }

    private func reportBluetoothState() {
        switch central.state {
        case .poweredOff: transition(.unavailable, CWL("蓝牙已关闭，请在系统设置开启。"))
        case .unauthorized: transition(.unavailable, CWL("未获蓝牙权限，请在系统设置允许此 App 使用蓝牙。"))
        case .unsupported: transition(.unavailable, CWL("此设备不支持低功耗蓝牙。"))
        case .resetting: transition(.unavailable, CWL("系统蓝牙正在重置，等待恢复。"))
        case .unknown: transition(.unavailable, CWL("正在等待系统蓝牙就绪。"))
        case .poweredOn: break
        @unknown default: transition(.unavailable, CWL("系统蓝牙暂不可用。"))
        }
    }

    private enum SessionError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let value) = self { return value }; return nil }
    }
}

extension NinebotVehicleConnection: @preconcurrency CBCentralManagerDelegate {
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else { return }
        for item in restored {
            peripherals[item.identifier] = item
            if let selected = garage.selected, item.identifier == selected.id {
                passiveWakePeripheral = item
                logBLE("iOS 后台恢复九号蓝牙外设：\(selected.name) (state=\(item.state.rawValue))")
                if ProjectionDisplayConfigStore.shared.current.autoStartOnVehicleBLEWake,
                   item.state == .connected, canScan {
                    passiveWakePeripheral = nil
                    onVehicleAutoWake?()
                    if purpose == nil && pendingProjection == nil {
                        central.cancelPeripheralConnection(item)
                        syncPassiveAutoWake(cooldownSeconds: 30)
                    }
                }
            }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            isScanning = false
            pendingRePair = nil
            passiveWakePeripheral = nil
            reconnectTask?.cancel()
            resetAttempt()
            peripheral = nil
            if (purpose == .pairing && !wantsSession) || phase == .stopping { finishAttempt() }
            reportBluetoothState()
            return
        }
        if scanRequested { startScan() }
        else if wantsSession, peripheral == nil { reconnectVehicle() }
        else if pendingRePair != nil { startPendingRePair() }
        else if pendingProjection != nil { startPendingProjection() }
        else {
            if phase == .unavailable { transition(.idle, CWL("蓝牙已就绪。")) }
            syncPassiveAutoWake()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover item: CBPeripheral,
                        advertisementData: [String: Any], rssi _: NSNumber) {
        guard isScanning else { return }
        if let targetID = rePairScanTargetID, item.identifier == targetID {
            rePairScanTargetID = nil
            deadlineTask?.cancel()
            central.stopScan()
            isScanning = false
            peripherals[item.identifier] = item
            logBLE("定向扫描已找到车辆，立即连接")
            connectPeripheral(item)
            return
        }
        var evidence = scanDetails[item.identifier] ?? DiscoveryEvidence()
        let identified = evidence.merge(
            manufacturerData: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
            localName: advertisementData[CBAdvertisementDataLocalNameKey] as? String,
            isConnectable: (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        )
        guard identified, let advertisement = evidence.advertisement else {
            // Retain bounded name-first/connectability-first packets, without
            // displaying an unverified peripheral as supported or selectable.
            guard !evidence.localName.isEmpty || evidence.hasConnectableAdvertisement,
                  scanDetails[item.identifier] != nil || scanDetails.count < 100 else { return }
            scanDetails[item.identifier] = evidence
            return
        }
        if scanDetails[item.identifier] == nil && scanDetails.count >= 100 {
            guard let unverified = scanDetails.first(where: { $0.value.advertisement == nil })?.key else { return }
            scanDetails.removeValue(forKey: unverified)
        }
        if peripherals[item.identifier] == nil && peripherals.count >= 100 {
            guard let unverified = peripherals.keys.first(where: {
                $0 != peripheral?.identifier && scanDetails[$0]?.advertisement == nil
            }) else { return }
            peripherals.removeValue(forKey: unverified)
            devices.removeAll { $0.id == unverified }
        }
        peripherals[item.identifier] = item
        scanDetails[item.identifier] = evidence
        let detail: String
        if !advertisement.canAttemptLocalAuthentication { detail = CWL("尚未实现广播版本 v{1} 的握手。", [String(advertisement.protocolVersion)]) }
        else if evidence.localName.isEmpty { detail = CWL("已识别，等待设备广播名称。") }
        else if !evidence.hasConnectableAdvertisement { detail = CWL("已识别，等待可连接的广播。") }
        else { detail = CWL("已识别，可连接（广播 v{1}）。", [String(advertisement.protocolVersion)]) }
        let displayName = evidence.localName.isEmpty ? (item.name ?? CWL("未命名设备")) : evidence.localName
        if evidence.isEligible, loggedDiscovered.insert(item.identifier).inserted {
            let tlvSummary = advertisement.rawTLVs.map { "t\($0.type)=\($0.value.count)B" }.joined(separator: ",")
            logBLE("发现车辆：\(displayName) · mfg=0x\(String(format: "%04X", Int(advertisement.manufacturerID))) · v\(advertisement.protocolVersion) · advSNLen=\(advertisement.serialNumberLength.map(String.init) ?? "nil") · tlvs=[\(tlvSummary)]")
        }
        upsert(Device(id: item.identifier, name: displayName,
                      isConnectable: evidence.isEligible, detail: detail))
    }

    func centralManager(_ central: CBCentralManager, didConnect item: CBPeripheral) {
        if let wake = passiveWakePeripheral, wake === item, purpose == nil {
            passiveWakePeripheral = nil
            peripherals[item.identifier] = item
            if ProjectionDisplayConfigStore.shared.current.autoStartOnVehicleBLEWake,
               garage.selected?.id == item.identifier {
                logBLE("检测到九号车辆上电靠近，自动后台拉起投屏")
                onVehicleAutoWake?()
                if purpose == nil && pendingProjection == nil {
                    central.cancelPeripheralConnection(item)
                    syncPassiveAutoWake(cooldownSeconds: 30)
                }
                return
            }
            central.cancelPeripheralConnection(item)
            return
        }
        guard isCurrent(item), !disconnecting, wantsSession else {
            central.cancelPeripheralConnection(item)
            return
        }
        discover(item)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect item: CBPeripheral, error: Error?) {
        guard isCurrent(item) else { return }
        logBLE("BLE 建链失败：\(error?.localizedDescription ?? "未知错误")")
        resetAttempt()
        peripheral = nil
        if wantsSession { scheduleReconnect() }
        else if purpose != nil { finishDisconnect(message: CWL("车辆蓝牙连接已断开。")) }
        else { startPendingProjection() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral item: CBPeripheral, error: Error?) {
        guard isCurrent(item) else { return }
        logBLE("BLE 断开：phase=\(phase.rawValue) · disconnecting=\(disconnecting) · err=\(error?.localizedDescription ?? "无")")
        if !disconnecting && phase == .authenticating {
            authenticationFailed(CWL("认证期间连接中断。"))
            return
        }
        if !disconnecting && phase == .pairing {
            fail(CWL("配对连接已中断，已停止自动重试；待确认密钥已保留。"), retryable: false)
            return
        }
        let retry = wantsSession && (reconnectAfterDisconnect || phase != .stopping)
        resetAttempt()
        peripheral = nil
        reconnectAfterDisconnect = false
        if retry { scheduleReconnect() }
        else if purpose != nil { finishDisconnect(message: CWL("车辆蓝牙连接已断开。")) }
        else { startPendingProjection() }
    }
}

extension NinebotVehicleConnection: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ item: CBPeripheral, didDiscoverServices error: Error?) {
        guard isCurrent(item), !disconnecting, phase == .discovering else { return }
        guard error == nil, let service = item.services?.first(where: { $0.uuid == Self.service }) else {
            let uuids = item.services?.map(\.uuid.uuidString).joined(separator: ",") ?? "none"
            logBLE("服务发现失败：err=\(error?.localizedDescription ?? "无") · services=[\(uuids)]")
            fail(CWL("未发现九号指令服务。"), retryable: false)
            return
        }
        logBLE("已发现 6E400001 服务，查找读写特征")
        item.discoverCharacteristics([Self.writeID, Self.notifyID], for: service)
    }

    func peripheral(_ item: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard isCurrent(item), !disconnecting, phase == .discovering, service.uuid == Self.service else { return }
        guard error == nil,
              let write = service.characteristics?.first(where: { $0.uuid == Self.writeID }),
              write.properties.contains(.writeWithoutResponse),
              let notify = service.characteristics?.first(where: { $0.uuid == Self.notifyID }),
              notify.properties.contains(.notify) || notify.properties.contains(.indicate) else {
            logBLE("特征发现失败：err=\(error?.localizedDescription ?? "无")")
            fail(CWL("指令服务缺少写入或通知能力。"), retryable: false)
            return
        }
        writeCharacteristic = write
        notifyCharacteristic = notify
        let maxLen = item.maximumWriteValueLength(for: .withoutResponse)
        logBLE("特征就绪：maxWriteNR=\(maxLen) · isNotifying=\(notify.isNotifying)")
        if notify.isNotifying { beginPrecommunication() }
        else { item.setNotifyValue(true, for: notify) }
    }

    func peripheral(_ item: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard isCurrent(item), !disconnecting, characteristic === notifyCharacteristic else { return }
        guard error == nil, characteristic.isNotifying else {
            logBLE("开启通知失败：err=\(error?.localizedDescription ?? "无") · isNotifying=\(characteristic.isNotifying)")
            fail(CWL("蓝牙通知已关闭或启用失败。"), retryable: true)
            return
        }
        logBLE("BLE 通知已启用")
        if phase == .discovering { beginPrecommunication() }
    }

    func peripheral(_ item: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isCurrent(item), !disconnecting, characteristic === notifyCharacteristic else { return }
        guard error == nil, let data = characteristic.value else {
            logBLE("读取通知值失败：err=\(error?.localizedDescription ?? "无")")
            fail(CWL("读取蓝牙通知失败。"), retryable: true)
            return
        }
        let captured = epoch
        for wire in assembler.append(data) {
            guard epoch == captured, !disconnecting else { return }
            do {
                let plain = try crypto.decrypt(wire)
                let frame = try VehicleBLEFrame.decode(plain)
                invalidPacketCount = 0
                handle(frame)
            } catch {
                invalidPacketCount += 1
                if invalidPacketCount == 1 || invalidPacketCount == 8 {
                    let wireSerial: UInt16 = wire.count >= 2
                        ? (UInt16(wire[wire.count - 2]) << 8 | UInt16(wire[wire.count - 1]))
                        : 0
                    logBLE("RX 解密/解析失败(#\(invalidPacketCount))：phase=\(phase.rawValue) · wireLen=\(wire.count) · wireSerial=\(wireSerial) · err=\(error.localizedDescription)")
                    if phase == .pairing && !readyForButtonPress && wire.count == 13 && wireSerial == 2 {
                        logBLE("检测到车机就绪前收到旧会话包（可能提前按了 P 键），自动重连重新发起配对")
                        autoPairOnPrecomm = true
                        fail(CWL("检测到提前按了 P 键，正在自动重连重试；请等提示「车机已就绪」后再按 P 键…"), retryable: true)
                        return
                    }
                }
                if invalidPacketCount >= 8 {
                    if phase == .authenticating { authenticationFailed(CWL("保存的密钥无法验证车辆回复。")) }
                    else { fail(CWL("连续收到无法验证的蓝牙数据，将重新认证。"), retryable: wantsSession) }
                    return
                }
            }
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse item: CBPeripheral) {
        guard isCurrent(item), !disconnecting else { return }
        pumpWrites()
    }

    func peripheral(_ item: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard isCurrent(item), !disconnecting, invalidatedServices.contains(where: { $0.uuid == Self.service }) else { return }
        fail(CWL("车辆指令服务已变化，将重新连接。"), retryable: true)
    }
}
