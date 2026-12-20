import UIKit
import Combine
import UniformTypeIdentifiers

/// Ninebot N3 4.3" TFT (1945) Wi-Fi OTA Flasher & One-Click Stock Restore UI.
/// Combines `NinebotDebug` / `NinebotDebug-iOS` battle-tested wire engine with
/// official Ninebot 6.10.10 App (`WifiFirmwareUpdater.java`, `device_firmware_update_v2.json`)
/// and real N3 4.3" TFT 1945 binary timings, plus persistent crash-safe file logging.
@MainActor
final class NinebotTftOtaViewController: UITableViewController, UIDocumentPickerDelegate {
    private let client = NinebotTftOtaClient()
    private let vault = NinebotTftFirmwareVault.shared
    private let logger = NinebotTftOtaSessionLogger.shared
    private var cancellables = Set<AnyCancellable>()

    private var targetHost: String
    private var targetPort: UInt16
    private var customInfo: NinebotTftFirmwareInspection?
    private var stockInfo: NinebotTftFirmwareInspection?
    private var pickingStockSlot = false

    private var preflightSummaryText = "点击执行：BLE 读版本/端口 + TCP 连通 + 双包核验 + 电量检查"
    private var probeStatusText = "点击测试 TCP 16868 连通性（只读握手，不写数据）"
    private var lastProbeSuccess = false
    private var flashTask: Task<Void, Never>?
    private var isFlashing = false
    private var activeFlashTitle: String?
    private var stageText = "待机：请先执行「一键只读全检」并备齐原厂极速还原包"
    private var progressSnapshot: NinebotTftOtaClient.ProgressSnapshot?

    init() {
        let coord = ProjectionSessionCoordinator.shared
        if let local = ReceiverConfiguration.wifiIPv4Address() {
            self.targetHost = InstrumentRoute.target(configured: coord.savedNinebotAddress, local: local)
        } else {
            self.targetHost = coord.savedNinebotAddress
        }
        self.targetPort = coord.ninebotVehicle.tftWifiOtaPort ?? NinebotTftOtaProtocol.defaultPort
        super.init(style: .insetGrouped)
        self.title = "4.3寸 TFT 刷写与还原"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        tableView.backgroundColor = .black
        UIDevice.current.isBatteryMonitoringEnabled = true

        reloadVault()
        observeVehicle()
    }

    deinit {
        flashTask?.cancel()
    }

    private func reloadVault() {
        customInfo = vault.currentCustomCandidate()
        stockInfo = vault.currentStockRestore()
        tableView.reloadData()
    }

    private func observeVehicle() {
        let vehicle = ProjectionSessionCoordinator.shared.ninebotVehicle
        vehicle.$tftWifiOtaPort
            .combineLatest(vehicle.$tftWifiSSID, vehicle.$tftWifiReadStatus, vehicle.$tftVersion)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] port, _, _, _ in
                guard let self else { return }
                if let port, !self.isFlashing { self.targetPort = port }
                self.tableView.reloadSections(IndexSet(integer: 0), with: .none)
            }
            .store(in: &cancellables)
    }

    private func phonePowerStatus() -> (percent: Int?, charging: Bool, lowPower: Bool) {
        let raw = UIDevice.current.batteryLevel
        let pct = raw >= 0 ? Int((raw * 100.0).rounded()) : nil
        let st = UIDevice.current.batteryState
        let charging = (st == .charging || st == .full)
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        return (pct, charging, lowPower)
    }

    private func currentEnvironmentMetadata() -> [(String, String)] {
        let coord = ProjectionSessionCoordinator.shared
        let vehicle = coord.ninebotVehicle
        let telem = NinebotTelemetryStore.shared.current
        let phone = phonePowerStatus()
        let appVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let appBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return [
            ("app", "Ninebot_4.3 \(appVer) (Build \(appBuild))"),
            ("ios", "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"),
            ("target", "\(targetHost):\(targetPort)"),
            ("ble_tft_pn", vehicle.tftPartNumber ?? "unread"),
            ("ble_tft_ver", vehicle.tftVersion.map(String.init) ?? "unread"),
            ("ble_wifi_port", vehicle.tftWifiOtaPort.map(String.init) ?? "unread"),
            ("vehicle_speed_kmh", (telem.hasSpeed && !telem.isSimulated) ? String(format: "%.1f", telem.speedKmh) : "unknown"),
            ("vehicle_battery_pct", (telem.hasBattery && !telem.isSimulated) ? "\(telem.batteryPercent)%" : "unknown"),
            ("iphone_battery", phone.percent.map { "\($0)% (charging=\(phone.charging))" } ?? "unknown"),
            ("iphone_low_power_mode", "\(phone.lowPower)"),
            ("vault_custom", customInfo.map { "\($0.kind.shortLabel)" } ?? "none"),
            ("vault_stock", stockInfo.map { "\($0.kind.shortLabel)" } ?? "none"),
        ]
    }

    private func currentPreflightInput(for inspection: NinebotTftFirmwareInspection) -> NinebotTftOtaClient.PreflightInput {
        let coord = ProjectionSessionCoordinator.shared
        let telem = NinebotTelemetryStore.shared.current
        let phone = phonePowerStatus()
        return NinebotTftOtaClient.PreflightInput(
            host: targetHost,
            port: targetPort,
            hasSpeed: telem.hasSpeed && !telem.isSimulated,
            speedKmh: telem.speedKmh,
            hasBattery: telem.hasBattery && !telem.isSimulated,
            batteryPercent: telem.batteryPercent,
            tftVersion: coord.ninebotVehicle.tftVersion,
            phoneBatteryPercent: phone.percent,
            phoneCharging: phone.charging,
            inspection: inspection
        )
    }

    // MARK: - Table Data Source

    override func numberOfSections(in tableView: UITableView) -> Int { 4 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "1. 刷前 6 项准备与只读全检（TCP 16868）"
        case 1: return "2. 本机离线固件库"
        case 2: return "3. 增量安全刷写与一键原厂还原"
        case 3: return "4. 持久化刷写日志（实时落盘 · 可分享导出）"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0:
            return "对照九号出行 6.10.10 与 N3 1945 固件：仪表仅校验车速 <= 1.0 km/h，TCP 16868 为明文 5A A5 v3。请关闭手机低电量模式、确保车电 > 30%、手机电量 >= 25%，先点「一键只读全检」。"
        case 1:
            return "支持 N3 仪表 OS 与 .rfs、.ttf 资源。含 BL、BLE 或未知目标将整包拒绝。请只使用可信的实车固件，勿导入模拟包。"
        case 2:
            return "写入前请核对车型和固件来源。分区检查不能验证程序行为。全程保持供电，等待仪表自行重启。"
        case 3:
            return "每次全检、导入与刷写均即时同步写入手机本地 Documents/TFTFirmware/ota-logs/*.log（不含密钥与私密无线帧），即使闪退也能完整保留并分享。"
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 5
        case 1: return 4
        case 2: return 3
        case 3: return 2
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let vehicle = ProjectionSessionCoordinator.shared.ninebotVehicle
        let telem = NinebotTelemetryStore.shared.current
        let phone = phonePowerStatus()

        switch (indexPath.section, indexPath.row) {
        // Section 0: Pre-Flash Preparation & Readonly Audit
        case (0, 0):
            cell.textLabel?.text = "🔍 一键只读全检（刷前 6 项准备 + 写入诊断日志）"
            cell.textLabel?.textColor = isFlashing ? .tertiaryLabel : .systemGreen
            cell.detailTextLabel?.text = preflightSummaryText
            cell.detailTextLabel?.textColor = lastProbeSuccess ? .systemGreen : .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 3
            cell.selectionStyle = isFlashing ? .none : .default
        case (0, 1):
            cell.textLabel?.text = "仪表 IP 与 OTA 端口（支持 SoftAP / P2P GO 切换）"
            cell.detailTextLabel?.text = "\(targetHost):\(targetPort)（点击修改或切换 192.168.100.1 / 192.168.169.1）"
            cell.detailTextLabel?.textColor = NinebotTftOtaProtocol.isValidLocalInstrumentIPv4(targetHost) ? .systemCyan : .systemRed
            cell.detailTextLabel?.numberOfLines = 2
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = isFlashing ? .none : .default
        case (0, 2):
            cell.textLabel?.text = "车辆与 iPhone 安全状态门控"
            let pn = vehicle.tftPartNumber ?? "未读"
            let ver = vehicle.tftVersion.map(String.init) ?? "未读"
            let speedText = (telem.hasSpeed && !telem.isSimulated)
                ? String(format: "%.1f km/h", telem.speedKmh) : "未读(需0km/h)"
            let batText = (telem.hasBattery && !telem.isSimulated)
                ? "\(telem.batteryPercent)%" : "未读(>30%)"
            let phoneText = phone.percent.map { "\($0)%\(phone.charging ? "⚡" : "")" } ?? "未知"
            let lpmText = phone.lowPower ? "⚠️低电量模式开" : "正常"
            cell.detailTextLabel?.text = "PN:\(pn) · Ver:\(ver) · 车速:\(speedText) · 车电:\(batText)\niPhone:\(phoneText) (\(lpmText))"
            cell.detailTextLabel?.numberOfLines = 3
            let danger = (telem.hasSpeed && !telem.isSimulated && telem.speedKmh > 0.5)
                || (telem.hasBattery && !telem.isSimulated && telem.batteryPercent <= NinebotTftOtaClient.minimumBatteryPercent)
                || (vehicle.tftVersion != nil && vehicle.tftVersion != NinebotTftOtaClient.expectedN3TftVersion)
                || (phone.percent != nil && !phone.charging && (phone.percent ?? 100) < NinebotTftOtaClient.minimumPhoneBatteryPercent)
            let warn = (telem.hasBattery && !telem.isSimulated && telem.batteryPercent <= NinebotTftOtaClient.recommendedBatteryPercent)
                || phone.lowPower
                || (phone.percent != nil && !phone.charging && (phone.percent ?? 100) < 25)
            cell.detailTextLabel?.textColor = danger ? .systemRed : (warn ? .systemOrange : .systemGreen)
        case (0, 3):
            cell.textLabel?.text = "仪表热点辅助（复制 SSID/密码 · 打开 Wi-Fi 设置）"
            cell.textLabel?.textColor = .systemCyan
            let ssid = vehicle.tftWifiSSID ?? (WiFiPresetStore.selected()?.ssid ?? "未读取（可手动连九号热点）")
            cell.detailTextLabel?.text = "当前热点：\(ssid) · BLE状态：\(vehicle.tftWifiReadStatus)"
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 2
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = isFlashing ? .none : .default
        case (0, 4):
            cell.textLabel?.text = "单独测试仪表 TCP \(targetPort) 连通性（只读握手）"
            cell.textLabel?.textColor = .systemTeal
            cell.detailTextLabel?.text = probeStatusText
            cell.detailTextLabel?.textColor = lastProbeSuccess ? .systemGreen : .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 2
            cell.selectionStyle = isFlashing ? .none : .default

        // Section 1: Offline Firmware Vault
        case (1, 0):
            cell.textLabel?.text = "导入定制固件（.bin）"
            cell.textLabel?.textColor = .systemBlue
            cell.detailTextLabel?.text = customInfo.map { "\($0.kind.badgeTitle) · \($0.sizeMBString)" }
                ?? "尚未导入（点击从「文件」选择 .bin）"
            cell.detailTextLabel?.textColor = customInfo != nil ? .systemGreen : .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 2
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = isFlashing ? .none : .default
        case (1, 1):
            cell.textLabel?.text = "定制包写入范围"
            if let c = customInfo {
                cell.detailTextLabel?.text = "\(c.kind.shortLabel) · \(c.packetCount128B) 包 · 不含 BL / BLE"
                cell.detailTextLabel?.font = .monospacedSystemFont(ofSize: 11.2, weight: .regular)
            } else {
                cell.detailTextLabel?.text = "导入后显示分区范围"
            }
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 2
        case (1, 2):
            cell.textLabel?.text = "导入原厂 1945 还原包（仅 OS）"
            cell.textLabel?.textColor = .systemOrange
            cell.detailTextLabel?.text = stockInfo.map { "\($0.kind.badgeTitle) · \($0.sizeMBString)" }
                ?? "强烈建议先导入 Stock-1945-OS-Only-Restore.bin (3.43 MB)"
            cell.detailTextLabel?.textColor = stockInfo != nil ? .systemGreen : .systemOrange
            cell.detailTextLabel?.numberOfLines = 2
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = isFlashing ? .none : .default
        case (1, 3):
            cell.textLabel?.text = "原厂还原包写入范围"
            if let s = stockInfo {
                cell.detailTextLabel?.text = "\(s.kind.shortLabel) · \(s.packetCount128B) 包 · 不含 BL / BLE"
                cell.detailTextLabel?.font = .monospacedSystemFont(ofSize: 11.2, weight: .regular)
            } else {
                cell.detailTextLabel?.text = "导入后显示分区范围"
            }
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 2

        // Section 2: Flash & Restore Controls
        case (2, 0):
            let ready = (customInfo != nil) && !isFlashing
            cell.textLabel?.text = "刷入定制固件（\(customInfo?.kind.shortLabel ?? "定制固件")）"
            cell.textLabel?.textColor = ready ? .systemGreen : .tertiaryLabel
            if let c = customInfo {
                cell.detailTextLabel?.text = stockInfo == nil
                    ? "⚠️ 尚未导入原厂还原包；建议先导入 3.43 MB 原厂极速还原包备存（\(c.sizeMBString)）"
                    : "已备好原厂还原包 · 点击进入双确认并开始写入（\(c.sizeMBString)）"
            } else {
                cell.detailTextLabel?.text = "请先在上方导入 兼容固件"
            }
            cell.detailTextLabel?.textColor = ready ? .secondaryLabel : .tertiaryLabel
            cell.detailTextLabel?.numberOfLines = 2
            cell.selectionStyle = ready ? .default : .none
        case (2, 1):
            let ready = (stockInfo != nil) && !isFlashing
            cell.textLabel?.text = "一键还原原厂 1945（\(stockInfo?.kind.shortLabel ?? "未导入")）"
            cell.textLabel?.textColor = ready ? .systemOrange : .tertiaryLabel
            cell.detailTextLabel?.text = stockInfo.map {
                "将官方 1945 原厂镜像写入备用槽并重启切槽（\($0.sizeMBString)，\($0.packetCount128B) 包）"
            } ?? "请先在上方导入 Stock-1945-OS-Only-Restore.bin "
            cell.detailTextLabel?.textColor = ready ? .secondaryLabel : .tertiaryLabel
            cell.detailTextLabel?.numberOfLines = 2
            cell.selectionStyle = ready ? .default : .none
        case (2, 2):
            if isFlashing {
                let title = activeFlashTitle ?? "刷写中"
                if let p = progressSnapshot {
                    let kbps = p.bytesPerSecond / 1024.0
                    let etaText = p.etaSeconds > 1 ? String(format: "剩余 %.0fs", p.etaSeconds) : "即将回读校验"
                    cell.textLabel?.text = "⏳ \(title)：\(p.percent)%（\(p.ackedPackets)/\(p.totalPackets) 包 · 点击取消）"
                    cell.detailTextLabel?.text = String(format: "%.1f KB/s · %@ · %@", kbps, etaText, stageText)
                } else {
                    cell.textLabel?.text = "⏳ \(title)（点击可安全取消）"
                    cell.detailTextLabel?.text = stageText
                }
                cell.textLabel?.textColor = .systemYellow
                cell.detailTextLabel?.textColor = .label
                cell.detailTextLabel?.numberOfLines = 3
                cell.selectionStyle = .default
            } else {
                cell.textLabel?.text = "当前刷写状态"
                cell.textLabel?.textColor = .label
                cell.detailTextLabel?.text = stageText
                cell.detailTextLabel?.textColor = .secondaryLabel
                cell.detailTextLabel?.numberOfLines = 3
                cell.selectionStyle = .none
            }

        // Section 3: Persistent File-Backed Logs
        case (3, 0):
            let lines = logger.snapshotLines()
            cell.textLabel?.text = "查看 / 分享本次详细日志（已落盘 \(lines.count) 行）"
            cell.textLabel?.textColor = .systemCyan
            cell.detailTextLabel?.text = lines.last ?? "点击查看完整逐帧日志并支持 AirDrop / 文件导出"
            cell.detailTextLabel?.font = .monospacedSystemFont(ofSize: 11.2, weight: .regular)
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 2
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        case (3, 1):
            let savedCount = logger.listSavedLogFiles().count
            cell.textLabel?.text = "历史刷写日志归档（共 \(savedCount) 份 .log 文件）"
            cell.textLabel?.textColor = .systemTeal
            cell.detailTextLabel?.text = logger.activeLogURL?.lastPathComponent ?? "Documents/TFTFirmware/ota-logs/"
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        default:
            break
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            guard !isFlashing else { return }
            runOneTapReadonlyPreflightCheck()
        case (0, 1):
            guard !isFlashing else { return }
            editTargetEndpoint()
        case (0, 3):
            guard !isFlashing else { return }
            showHotspotHelperSheet()
        case (0, 4):
            guard !isFlashing else { return }
            runTcpReachabilityProbe(logOnly: false)
        case (1, 0):
            guard !isFlashing else { return }
            presentPicker(forStock: false)
        case (1, 2):
            guard !isFlashing else { return }
            presentPicker(forStock: true)
        case (2, 0):
            guard !isFlashing, let customInfo else { return }
            requestFlashConfirmation(inspection: customInfo, asStockRestore: false)
        case (2, 1):
            guard !isFlashing, let stockInfo else { return }
            requestFlashConfirmation(inspection: stockInfo, asStockRestore: true)
        case (2, 2):
            guard isFlashing else { return }
            confirmCancelActiveFlash()
        case (3, 0):
            let vc = NinebotTftOtaLogViewController(
                logURL: logger.activeLogURL,
                fallbackText: logger.fullActiveLogText(),
                title: logger.activeLogURL?.lastPathComponent ?? "当前刷写日志"
            )
            navigationController?.pushViewController(vc, animated: true)
        case (3, 1):
            showSavedLogsPicker()
        default:
            break
        }
    }

    // MARK: - One-Tap Readonly Pre-Flash Audit

    private func runOneTapReadonlyPreflightCheck() {
        logger.beginSession(title: "Readonly Pre-Flash Readiness Audit", metadata: currentEnvironmentMetadata())
        let vehicle = ProjectionSessionCoordinator.shared.ninebotVehicle
        let bleWifiTriggered = vehicle.readTftWifiOtaInfo(trigger: "ota-preflight")
        let bleIdTriggered = vehicle.readTftIdentity(trigger: "ota-preflight")
        logger.log("PREFLIGHT", "BLE readonly queries triggered: wifi=\(bleWifiTriggered) identity=\(bleIdTriggered)")

        // Re-verify vault on disk
        reloadVault()
        logger.log("PREFLIGHT", "vault_custom=\(customInfo?.kind.shortLabel ?? "missing") vault_stock=\(stockInfo?.kind.shortLabel ?? "missing")")

        let phone = phonePowerStatus()
        var warnings: [String] = []
        if !bleWifiTriggered || !bleIdTriggered {
            if vehicle.garage.selected == nil {
                warnings.append("未选择已配对车辆")
            } else if vehicle.staleKeyVehicleID != nil {
                warnings.append("车辆蓝牙密钥失效（请重新配对；与其他投屏 App 共用同一台车会互相覆盖密钥）")
            } else {
                warnings.append("车辆蓝牙未连接/未认证（当前：\(vehicle.phase.rawValue)，刷写本身仅需 Wi-Fi TCP 连通）")
            }
        }
        if phone.lowPower { warnings.append("请关闭 iPhone 低电量模式") }
        if let p = phone.percent, !phone.charging, p < 25 { warnings.append("iPhone 电量偏低(\(p)%)") }
        if stockInfo == nil { warnings.append("尚未导入原厂 1945 极速还原包") }
        if customInfo == nil { warnings.append("尚未导入 定制固件") }

        preflightSummaryText = "正在探测 TCP \(targetHost):\(targetPort) 并汇总检查结果…"
        tableView.reloadSections(IndexSet([0, 3]), with: .none)

        client.probeConnection(host: targetHost, port: targetPort) { [weak self] res in
            guard let self else { return }
            switch res {
            case .success(let msg):
                self.lastProbeSuccess = true
                self.probeStatusText = "✅ \(msg)"
                self.logger.log("PREFLIGHT", "TCP probe OK: \(msg)")
                if warnings.isEmpty {
                    self.preflightSummaryText = "TCP 已连通，请核对本次车辆信息和仪表版本"
                    self.logger.endSession(outcome: "TCP_OK_CHECK_VEHICLE")
                } else {
                    let w = warnings.joined(separator: "；")
                    self.preflightSummaryText = "⚠️ TCP 已连通，但建议处理：\(w)"
                    self.logger.endSession(outcome: "PREFLIGHT_WARN: \(w)")
                }
            case .failure(let err):
                self.lastProbeSuccess = false
                self.probeStatusText = "❌ \(err.localizedDescription)"
                self.preflightSummaryText = "❌ TCP 未连通：\(err.localizedDescription)"
                self.logger.log("PREFLIGHT", "TCP probe FAIL: \(err.localizedDescription)")
                self.logger.endSession(outcome: "PREFLIGHT_TCP_FAIL")
            }
            self.tableView.reloadSections(IndexSet([0, 3]), with: .none)
        }
    }

    private func runTcpReachabilityProbe(logOnly: Bool) {
        probeStatusText = "正在测试 \(targetHost):\(targetPort)…"
        logger.log("PROBE", "TCP probe start target=\(targetHost):\(targetPort)")
        tableView.reloadSections(IndexSet([0, 3]), with: .none)
        client.probeConnection(host: targetHost, port: targetPort) { [weak self] res in
            guard let self else { return }
            switch res {
            case .success(let msg):
                self.lastProbeSuccess = true
                self.probeStatusText = "✅ \(msg)"
                self.logger.log("PROBE", "OK: \(msg)")
            case .failure(let err):
                self.lastProbeSuccess = false
                self.probeStatusText = "❌ \(err.localizedDescription)"
                self.logger.log("PROBE", "FAIL: \(err.localizedDescription)")
            }
            self.tableView.reloadSections(IndexSet([0, 3]), with: .none)
        }
    }

    // MARK: - Flash Workflow (Double Confirm + Preflight + Persistent Logging)

    private func requestFlashConfirmation(inspection: NinebotTftFirmwareInspection, asStockRestore: Bool) {
        let preflight = currentPreflightInput(for: inspection)
        do {
            try NinebotTftOtaClient.validatePreflight(preflight)
        } catch {
            logger.log("GATE", "BLOCKED preflight: \(error.localizedDescription)")
            tableView.reloadSections(IndexSet(integer: 3), with: .none)
            showAlert(title: "刷前安全门控已阻止", message: error.localizedDescription)
            return
        }

        let phone = phonePowerStatus()
        let actionTitle = asStockRestore ? "确认一键还原原厂 1945" : "确认刷入定制固件"
        var lines: [String] = [
            "目标地址：\(targetHost):\(targetPort)",
            "固件包：\(inspection.kind.shortLabel)",
            "文件体积：\(inspection.sizeMBString)（\(inspection.packetCount128B) 包）",
            "分区数：\(inspection.partitionCount) · 无 BL / BLE",
            "",
            "请确认以下 5 项安全准备：",
            "1. 车辆完全静止（0 km/h，仪表硬门槛 <= 1.0 km/h）；",
            "2. 车辆电量 > 30%，全程不断电不锁车；",
            "3. iPhone 已连接九号仪表 Wi-Fi 且贴近车头；",
            "4. 本过程自动暂停 CarPlay、保持常亮并实时落盘日志；",
            "5. 传完后仪表将回读 SPI-NAND/TFATFS 校验 MD5（最长 60 秒），重启后再保持通电 30 秒。"
        ]
        if phone.lowPower {
            lines.append("")
            lines.append("⚠️ 检测到 iPhone 开启了「低电量模式」，强烈建议先关闭以避免系统限制网络。")
        }
        if !asStockRestore && stockInfo == nil {
            lines.append("")
            lines.append("⚠️ 提示：尚未导入原厂 1945 还原包。强烈建议先导入 Stock-1945-OS-Only-Restore.bin (3.43 MB) 备存。")
        }

        let firstAlert = UIAlertController(title: actionTitle, message: lines.joined(separator: "\n"), preferredStyle: .alert)
        firstAlert.addAction(UIAlertAction(title: "取消", style: .cancel))
        firstAlert.addAction(UIAlertAction(title: "下一步（最终确认）", style: asStockRestore ? .default : .destructive) { [weak self] _ in
            self?.presentFinalFlashConfirmation(inspection: inspection, asStockRestore: asStockRestore)
        })
        present(firstAlert, animated: true)
    }

    private func presentFinalFlashConfirmation(inspection: NinebotTftFirmwareInspection, asStockRestore: Bool) {
        let safetyNote = "写入范围：\(inspection.kind.shortLabel)。已检查分区，不含 BL / BLE。请确认固件来源及车型，写入错误固件可能导致仪表无法启动。"
        let second = UIAlertController(
            title: "最终确认：开始 Wi-Fi OTA 增量刷写？",
            message: "\(safetyNote)\n\n传输期间可随时点击进度条安全取消（通过全包 MD5/CRC 前绝不会切槽）。详细日志将实时保存至本机 .log 文件。",
            preferredStyle: .alert
        )
        second.addAction(UIAlertAction(title: "取消", style: .cancel))
        second.addAction(UIAlertAction(title: asStockRestore ? "立即还原原厂" : "立即开始刷写", style: .destructive) { [weak self] _ in
            self?.startFlash(asStockRestore: asStockRestore, expectedInspection: inspection)
        })
        present(second, animated: true)
    }

    private func startFlash(asStockRestore: Bool, expectedInspection: NinebotTftFirmwareInspection) {
        guard !isFlashing else { return }
        guard CustomThemeEngine.instrumentTransfer.wait(timeout: .now()) == .success else {
            showAlert(title: "仪表传输中", message: "请等待主题传输或固件刷写结束。")
            return
        }

        let title = asStockRestore ? "Restore Stock 1945" : "Flash \(expectedInspection.kind.shortLabel)"
        logger.beginSession(title: title, metadata: currentEnvironmentMetadata())

        // Pause CarPlay projection so Wi-Fi bandwidth & sockets are exclusively reserved for TCP 16868 OTA.
        let coord = ProjectionSessionCoordinator.shared
        if coord.running || coord.waitingForNetwork {
            coord.stop(manualCooldown: true)
            logger.log("PREP", "Stopped active CarPlay projection (manualCooldown=true) to reserve Wi-Fi for OTA")
        }

        isFlashing = true
        isModalInPresentation = true
        navigationItem.hidesBackButton = true
        UIApplication.shared.isIdleTimerDisabled = true
        logger.log("PREP", "Screen idle timer disabled (isIdleTimerDisabled=true)")
        activeFlashTitle = asStockRestore ? "还原原厂 1945" : "刷入 \(expectedInspection.kind.shortLabel)"
        progressSnapshot = nil
        stageText = "正在从本机固件库二次校验 分区范围…"
        tableView.reloadData()

        let host = targetHost
        let port = targetPort

        flashTask = Task { [weak self] in
            defer { CustomThemeEngine.instrumentTransfer.signal() }
            guard let self else { return }
            defer {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isFlashing = false
                    self.isModalInPresentation = false
                    self.navigationItem.hidesBackButton = false
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.flashTask = nil
                    self.tableView.reloadData()
                }
            }

            do {
                let (firmwareData, verifiedInfo) = try self.vault.loadVerifiedFirmwareForFlash(asStockRestore: asStockRestore)
                guard verifiedInfo.md5Bytes == expectedInspection.md5Bytes else {
                    throw NinebotTftOtaError.preflightFailed("磁盘固件指纹与界面不一致，已中止写入，请重新导入。")
                }
                let preflight = await MainActor.run { self.currentPreflightInput(for: verifiedInfo) }
                try NinebotTftOtaClient.validatePreflight(preflight)
                self.logger.log("VERIFY", "Disk re-hash OK: \(verifiedInfo.kind.shortLabel) size=\(verifiedInfo.fileSize) crc=\(verifiedInfo.iapCRCHex) checkCode=\(verifiedInfo.appCheckCode)")

                var lastProgressReloadTime: TimeInterval = 0
                var lastProgressPercent = -1

                var events = NinebotTftOtaClient.Events()
                events.onLog = { [weak self] category, msg in
                    self?.logger.log(category, msg)
                }
                events.onStage = { [weak self] msg in
                    self?.logger.log("STAGE", msg)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.stageText = msg
                        self.tableView.reloadSections(IndexSet([2, 3]), with: .none)
                    }
                }
                events.onProgress = { [weak self] snap in
                    let now = ProcessInfo.processInfo.systemUptime
                    let shouldReload = (snap.percent != lastProgressPercent) || (snap.percent >= 100) || (now - lastProgressReloadTime >= 0.2)
                    guard shouldReload else { return }
                    lastProgressReloadTime = now
                    lastProgressPercent = snap.percent
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.progressSnapshot = snap
                        self.tableView.reloadSections(IndexSet(integer: 2), with: .none)
                    }
                }
                events.validateBeforeBegin = { [weak self] in
                    try await MainActor.run {
                        guard let self else { throw NinebotTftOtaError.cancelled }
                        try NinebotTftOtaClient.validatePreflight(self.currentPreflightInput(for: verifiedInfo))
                    }
                }
                events.onConnected = { [weak self] in
                    self?.logger.log("TCP", "Preflight re-confirmed post-connect; entering IAP_BEGIN")
                }

                try await self.client.flash(
                    firmware: firmwareData,
                    inspection: verifiedInfo,
                    host: host,
                    port: port,
                    timing: .n3Production,
                    events: events
                )

                self.logger.endSession(outcome: "RESET_SENT_BOOT_UNVERIFIED (\(verifiedInfo.kind.shortLabel))")
                let logName = self.logger.activeLogURL?.lastPathComponent ?? ""
                await MainActor.run {
                    self.showAlert(
                        title: "校验通过，已发送重启指令",
                        message: "尚未确认仪表已启动或提交新槽。请保持整车通电至少 30 秒，确认仪表正常启动并核对版本。\n\n日志：\(logName)"
                    )
                }
            } catch is CancellationError {
                let acked = await MainActor.run { () -> Int in
                    self.stageText = "已取消，仪表状态待确认"
                    return self.progressSnapshot?.ackedPackets ?? 0
                }
                self.logger.endSession(outcome: "CANCELLED_BY_USER (acked=\(acked))")
                await MainActor.run {
                    self.showAlert(title: "已取消刷写", message: "请保持供电并确认仪表状态，详细日志已保存。")
                }
            } catch NinebotTftOtaError.cancelled {
                let acked = await MainActor.run { () -> Int in
                    self.stageText = "已取消，仪表状态待确认"
                    return self.progressSnapshot?.ackedPackets ?? 0
                }
                self.logger.endSession(outcome: "CANCELLED_BY_USER (acked=\(acked))")
                await MainActor.run {
                    self.showAlert(title: "已取消刷写", message: "请保持供电并确认仪表状态，详细日志已保存。")
                }
            } catch {
                let msg = error.localizedDescription
                let acked = await MainActor.run { () -> Int in
                    self.stageText = "❌ \(msg)"
                    return self.progressSnapshot?.ackedPackets ?? 0
                }
                self.logger.endSession(outcome: "FAILED: \(msg) (acked=\(acked))")
                await MainActor.run {
                    self.showAlert(
                        title: "刷写结果待确认",
                        message: "\(msg)\n\n请保持供电，核对仪表状态并保留本次日志。"
                    )
                }
            }
        }
    }

    private func confirmCancelActiveFlash() {
        let alert = UIAlertController(
            title: "取消正在进行的刷写？",
            message: "取消会中止手机端传输，已写入的数据不会自动撤销。请保持供电，等待确认仪表状态。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "继续刷写", style: .cancel))
        alert.addAction(UIAlertAction(title: "停止传输", style: .destructive) { [weak self] _ in
            self?.flashTask?.cancel()
        })
        present(alert, animated: true)
    }

    // MARK: - Helpers

    private func showSavedLogsPicker() {
        let files = logger.listSavedLogFiles()
        guard !files.isEmpty else {
            showAlert(title: "暂无历史日志", message: "点击「一键只读全检」或开始刷写后，系统会自动在 Documents/TFTFirmware/ota-logs/ 下生成时间戳 .log 文件。")
            return
        }
        let sheet = UIAlertController(title: "选择历史刷写日志", message: "共 \(files.count) 份本地落盘日志，点击即可查看或分享导出。", preferredStyle: .actionSheet)
        for url in files.prefix(10) {
            let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            sheet.addAction(UIAlertAction(title: "\(url.lastPathComponent)（\(sz) B）", style: .default) { [weak self] _ in
                let vc = NinebotTftOtaLogViewController(logURL: url, fallbackText: "", title: url.lastPathComponent)
                self?.navigationController?.pushViewController(vc, animated: true)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = tableView
            pop.sourceRect = CGRect(x: tableView.bounds.midX, y: tableView.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }

    private func showHotspotHelperSheet() {
        let vehicle = ProjectionSessionCoordinator.shared.ninebotVehicle
        let preset = WiFiPresetStore.selected()
        let ssid = vehicle.tftWifiSSID ?? preset?.ssid
        let password = ssid.flatMap { try? WiFiCredentials.password(for: $0) }

        let sheet = UIAlertController(
            title: "九号 4.3寸仪表 Wi-Fi 热点辅助",
            message: "1. 打开 iPhone「设置 → Wi-Fi」加入仪表热点\n2. 返回 Ninebot_4.3 点击「一键只读全检」\n3. 确认已授予「本地网络」权限并关闭低电量模式",
            preferredStyle: .actionSheet
        )
        if let ssid, !ssid.isEmpty {
            sheet.addAction(UIAlertAction(title: "复制热点名称：\(ssid)", style: .default) { [weak self] _ in
                UIPasteboard.general.string = ssid
                self?.showAlert(title: "已复制热点名称", message: ssid)
            })
        }
        if let password, !password.isEmpty {
            sheet.addAction(UIAlertAction(title: "复制已保存的热点密码", style: .default) { [weak self] _ in
                UIPasteboard.general.string = password
                self?.showAlert(title: "已复制热点密码", message: "请前往 iPhone Wi-Fi 设置粘贴连接。")
            })
        }
        sheet.addAction(UIAlertAction(title: "蓝牙只读查询仪表料号与端口 (rTftPN / rWifiPORT)", style: .default) { [weak self] _ in
            let ok = vehicle.readTftWifiOtaInfo(trigger: "ota-ui")
            _ = vehicle.readTftIdentity(trigger: "ota-ui")
            self?.logger.log("BLE", "Manual readonly TFT query triggered (wifi=\(ok))")
            if !ok {
                self?.showAlert(title: "蓝牙未认证（可直连热点）", message: "当前蓝牙未认证，也可直接连接九号热点使用默认端口 16868。")
            }
        })
        sheet.addAction(UIAlertAction(title: "打开 iPhone 设置", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = tableView
            pop.sourceRect = CGRect(x: tableView.bounds.midX, y: tableView.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }

    private func editTargetEndpoint() {
        let alert = UIAlertController(
            title: "仪表 OTA 地址与端口",
            message: "九号 N3 4.3寸彩屏仪表支持 SoftAP (192.168.100.1) 与 P2P GO (192.168.169.1)，TCP OTA 服务绑定 0.0.0.0:16868。",
            preferredStyle: .alert
        )
        alert.addTextField { $0.text = self.targetHost; $0.placeholder = "192.168.100.1"; $0.keyboardType = .decimalPad }
        alert.addTextField { $0.text = String(self.targetPort); $0.placeholder = "16868"; $0.keyboardType = .numberPad }
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let ip = alert?.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let pStr = alert?.textFields?[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !ip.isEmpty { self.targetHost = ip }
            if let p = UInt16(pStr), p >= 1024 { self.targetPort = p }
            self.lastProbeSuccess = false
            self.logger.log("CONFIG", "Target endpoint changed to \(self.targetHost):\(self.targetPort)")
            self.tableView.reloadSections(IndexSet([0, 3]), with: .none)
        })
        alert.addAction(UIAlertAction(title: "切至 SoftAP (192.168.100.1:16868)", style: .default) { [weak self] _ in
            guard let self else { return }
            self.targetHost = "192.168.100.1"
            self.targetPort = NinebotTftOtaProtocol.defaultPort
            self.lastProbeSuccess = false
            self.logger.log("CONFIG", "Preset SoftAP 192.168.100.1:16868")
            self.tableView.reloadSections(IndexSet([0, 3]), with: .none)
        })
        alert.addAction(UIAlertAction(title: "切至 P2P GO (192.168.169.1:16868)", style: .default) { [weak self] _ in
            guard let self else { return }
            self.targetHost = "192.168.169.1"
            self.targetPort = NinebotTftOtaProtocol.defaultPort
            self.lastProbeSuccess = false
            self.logger.log("CONFIG", "Preset P2P GO 192.168.169.1:16868")
            self.tableView.reloadSections(IndexSet([0, 3]), with: .none)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func presentPicker(forStock: Bool) {
        pickingStockSlot = forStock
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.data, UTType.item], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let picked = urls.first else { return }
        do {
            let info = try vault.importFirmware(from: picked, asStockRestore: pickingStockSlot)
            reloadVault()
            logger.log("VAULT", "IMPORT OK slot=\(pickingStockSlot ? "stock" : "custom") kind=\(info.kind.shortLabel) bytes=\(info.fileSize) crc=\(info.iapCRCHex)")
            tableView.reloadSections(IndexSet(integer: 3), with: .none)
            showAlert(
                title: pickingStockSlot ? "原厂还原包校验通过" : "定制固件校验通过",
                message: "\(info.kind.badgeTitle)\n\n文件：\(info.fileName)\n大小：\(info.sizeMBString)\n包数：\(info.packetCount128B) 包 (128B/包)\n分区：\(info.partitionCount) 项，不含 BL / BLE\n\n已安全保存至本机离线固件库。"
            )
        } catch {
            logger.log("VAULT", "IMPORT BLOCKED slot=\(pickingStockSlot ? "stock" : "custom") file=\(picked.lastPathComponent) reason=\(error.localizedDescription)")
            tableView.reloadSections(IndexSet(integer: 3), with: .none)
            showAlert(title: "固件校验未通过（已拦截）", message: error.localizedDescription)
        }
    }

    private func showAlert(title: String, message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default))
        present(a, animated: true)
    }
}
