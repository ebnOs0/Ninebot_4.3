import UIKit
import Combine

/// Dedicated Beta settings panel for Ninebot N3 4.3" Dynamic Wallpaper, Native HUD Cutout
/// Calibration Sliders (topInset / hudWidth / hudHeight / Ruler Grid), 4.3" FPS & JPEG Quality,
/// AVRCP Reverse Control, ESP32-C3 Radar BLE toggle, read-only TFT Identity diagnostics, and V3 Owner Credential entry.
final class NinebotEnhancedSettingsViewController: UITableViewController {
    private var config: ProjectionDisplayConfig
    private var radarBLEActive = false
    private var v3Session: NinebotV3Session?
    private var v3StatusText = "未启动 V3 认证"
    private var cancellables = Set<AnyCancellable>()

    init() {
        self.config = ProjectionDisplayConfigStore.shared.current
        super.init(style: .insetGrouped)
        self.title = "设置"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        tableView.backgroundColor = .black
        if (navigationController?.viewControllers.count ?? 0) <= 1 {
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(closeSelf))
        }
    }

    @objc private func closeSelf() {
        dismiss(animated: true)
    }

    private func updateConfig(_ mutate: (inout ProjectionDisplayConfig) -> Void) {
        ProjectionDisplayConfigStore.shared.update(mutate)
        config = ProjectionDisplayConfigStore.shared.current
        tableView.reloadData()
    }

    // MARK: - Table Data Source

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == sections.count - 1 else { return nil }
        return "首次连接请从首页「车辆配对与认证」进入。按 P 键完成本机配对无需导入 JSON。此处仅用于单独的 V3 车主凭据。"
    }

    private let sections = ["投屏与主题","雷达","头盔提示音","V3 车主认证（可选）"]
    private let rows = [[(0,2),(3,1),(0,4)],[(4,0),(4,1)],[(1,1),(1,0)],[(6,0),(6,1),(6,2)]]
    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section] }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows[section].count }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.selectionStyle = .none

        switch rows[indexPath.section][indexPath.row] {
        // Section 0: Fullscreen CarPlay, TFT OTA & Auto-Wake
        case (0, 2):
            cell.textLabel?.text = "靠近车辆自动启动"
            let sw = UISwitch(); sw.isOn = config.autoStartOnVehicleBLEWake
            sw.addAction(UIAction { [weak self] _ in
                self?.updateConfig { $0.autoStartOnVehicleBLEWake = sw.isOn }
                ProjectionSessionCoordinator.shared.ninebotVehicle.syncPassiveAutoWake()
            }, for: .valueChanged)
            cell.accessoryView = sw
        case (0, 4):
            cell.textLabel?.text = "自定义主题壁纸"
            cell.textLabel?.textColor = UIColor(red: 0, green: 229/255, blue: 1, alpha: 1)
            cell.detailTextLabel?.text = ".nbtheme / 热加载"
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        // Section 1: Spatial Helmet Audio (Audio-Only)
        case (1, 0):
            cell.textLabel?.text = "空间音频校准"
            cell.textLabel?.textColor = UIColor(red: 56/255, green: 232/255, blue: 1, alpha: 1)
            cell.detailTextLabel?.text = config.helmetRadarAudioEnabled ? "音量 \(Int((config.clampedHelmetVolume * 100).rounded()))%" : "已静音"
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        case (1, 1):
            cell.textLabel?.text = "雷达方位提示音"
            let sw = UISwitch(); sw.isOn = config.helmetRadarAudioEnabled
            sw.addAction(UIAction { [weak self] _ in self?.updateConfig { $0.helmetRadarAudioEnabled = sw.isOn } }, for: .valueChanged)
            cell.accessoryView = sw

        case (3, 1):
            cell.textLabel?.text = "JPEG 压缩画质"
            cell.detailTextLabel?.text = config.clampedJPEGQuality >= 0.995 ? "不压缩 (100%)" : "\(Int(config.clampedJPEGQuality * 100))%"
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        // Section 4: ESP32-C3 Radar BLE (Audio-Only)
        case (4, 0):
            cell.textLabel?.text = "连接 N3-RADAR"
            let sw = UISwitch(); sw.isOn = RadarStore.shared.isSourceAttached
            sw.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.radarBLEActive = sw.isOn
                if sw.isOn {
                    RadarStore.shared.attach(source: C3RadarBLEClient.shared)
                } else {
                    RadarStore.shared.detach()
                }
                self.tableView.reloadData()
            }, for: .valueChanged)
            cell.accessoryView = sw
        case (4, 1):
            let snap = RadarStore.shared.current
            cell.textLabel?.text = "雷达状态（仅音频，不投屏）"
            cell.detailTextLabel?.text = snap.connected ? "已连接 (\(snap.targets.count) 目标)" : (RadarStore.shared.isSourceAttached ? "扫描中…" : "未连接")

        // Section 6: Ninebot V3 Auth
        case (6, 0):
            let cred = try? NinebotOwnerCredentialStore.current()
            cell.textLabel?.text = "车主 V3 凭据"
            cell.detailTextLabel?.text = cred != nil ? "已导入 (\(cred!.routeASerial))" : "未导入（点击从剪贴板导入）"
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        case (6, 1):
            cell.textLabel?.text = "开始 V3 车辆授权"
            cell.textLabel?.textColor = .systemBlue
            cell.selectionStyle = .default
        case (6, 2):
            cell.textLabel?.text = "V3 状态"
            cell.detailTextLabel?.text = v3StatusText

        default: break
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows[indexPath.section][indexPath.row] {
        case (0, 0):
            navigationController?.pushViewController(NinebotTftOtaViewController(), animated: true)
        case (0, 3):
            navigationController?.pushViewController(NinebotKeyMonitorViewController(), animated: true)
        case (0, 4):
            navigationController?.pushViewController(CustomThemeViewController(), animated: true)
        case (1, 0):
            navigationController?.pushViewController(HelmetAudioCalibrationViewController(), animated: true)
        case (3, 0):
            presentFPSPicker(title: "CarPlay 全屏目标帧率") { [weak self] fps in self?.updateConfig { $0.carPlayFPS = fps } }
        case (3, 1):
            let alert = UIAlertController(title: "JPEG 压缩画质", message: nil, preferredStyle: .actionSheet)
            for q in ProjectionDisplayConfig.allowedQualityOptions {
                let label = q >= 0.995 ? "不压缩 (100%)" : "\(Int(q * 100))%"
                alert.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                    self?.updateConfig { $0.jpegQuality = q }
                })
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
        case (3, 2):
            editSimulatorAddress()
        case (5, 0):
            copyTftPartNumberOnly()
        case (5, 2):
            showTftDiagnosticDetail()
        case (5, 3):
            triggerManualTftRead()
        case (5, 4):
            presentTftExportSheet()
        case (6, 0):
            importV3CredentialFromPasteboard()
        case (6, 1):
            startV3Auth()
        default: break
        }
    }

    private func editSimulatorAddress() {
        let coordinator = ProjectionSessionCoordinator.shared
        let alert = UIAlertController(title: "Asuka 模拟器", message: "填入同一可信局域网内电脑的 IPv4 地址。下一次手动启动会将画面发送到该电脑，使用后自动恢复仪表。", preferredStyle: .alert)
        alert.addTextField {
            $0.keyboardType = .decimalPad
            $0.placeholder = "模拟器显示的本机 IP"
            $0.text = coordinator.simulatorAddress
        }
        alert.addAction(UIAlertAction(title: "仅下次使用", style: .default) { [weak self, weak alert] _ in
            let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let octets = raw.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
            guard octets.count == 4, octets.map({ String($0) }).joined(separator: ".") == raw,
                  (octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
                   (octets[0] == 192 && octets[1] == 168)),
                  raw != ReceiverConfiguration.wifiIPv4Address() else {
                let error = UIAlertController(title: "地址无效", message: "请输入电脑的局域网 IPv4 地址。", preferredStyle: .alert)
                error.addAction(UIAlertAction(title: "知道了", style: .default))
                self?.present(error, animated: true)
                return
            }
            coordinator.simulatorAddress = raw
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "恢复仪表", style: .destructive) { [weak self] _ in
            coordinator.simulatorAddress = nil
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func presentFPSPicker(title: String, onSelect: @escaping (Int) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for fps in ProjectionDisplayConfig.allowedFPSOptions {
            alert.addAction(UIAlertAction(title: "\(fps) FPS", style: .default) { _ in onSelect(fps) })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func makeSliderCell(title: String, value: Int, min: Int, max: Int, step: Int, unit: String,
                                onChange: @escaping (Int) -> Void) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 15)
        let valueLabel = UILabel()
        valueLabel.text = "\(value) \(unit)"
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        valueLabel.textColor = .secondaryLabel
        valueLabel.textAlignment = .right

        let topRow = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        topRow.axis = .horizontal
        topRow.distribution = .fill

        let slider = UISlider()
        slider.minimumValue = Float(min)
        slider.maximumValue = Float(max)
        slider.value = Float(value)
        slider.isContinuous = true
        slider.addAction(UIAction { _ in
            let snapped = (Int(slider.value.rounded()) / step) * step
            valueLabel.text = "\(snapped) \(unit)"
        }, for: .valueChanged)
        slider.addAction(UIAction { _ in
            let snapped = (Int(slider.value.rounded()) / step) * step
            onChange(snapped)
        }, for: [.touchUpInside, .touchUpOutside])

        let stack = UIStackView(arrangedSubviews: [topRow, slider])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10)
        ])
        return cell
    }

    private func importV3CredentialFromPasteboard() {
        guard let text = UIPasteboard.general.string, let data = text.data(using: .utf8) else {
            showAlert(title: "剪贴板为空", message: "请先复制车主 V3 凭据 JSON，再点击此处导入。")
            return
        }
        do {
            let cred = try NinebotOwnerCredentialStore.importData(data)
            v3StatusText = "已导入 \(cred.routeASerial)"
            tableView.reloadData()
            showAlert(title: "导入成功", message: "车辆 SN：\(cred.routeASerial)\nBLE 地址：\(cred.routeAAddress)")
        } catch {
            showAlert(title: "导入失败", message: error.localizedDescription)
        }
    }

    private func startV3Auth() {
        guard let cred = try? NinebotOwnerCredentialStore.current() else {
            showAlert(title: "未导入凭据", message: "请先导入车主 V3 凭据 JSON。")
            return
        }
        guard let key1 = NinebotOwnerCredentialStore.deriveKey1(serial: cred.routeASerial),
              let key2 = NinebotOwnerCredentialStore.decodeHex16(cred.routeANext) else {
            showAlert(title: "凭据格式异常", message: "请重新导入有效的车主凭据。")
            return
        }
        v3StatusText = "连接中 (\(cred.routeAAddress))…"
        tableView.reloadData()
        let transport = NinebotV3BluetoothTransport()
        let session = NinebotV3Session(transport: transport, crypto: NinebotV3CryptoSwift()) { [weak self] ev in
            DispatchQueue.main.async {
                self?.v3StatusText = "\(ev.detail) (\(ev.elapsedMilliseconds)ms)"
                self?.tableView.reloadData()
            }
        }
        v3Session = session
        // Uses credential address directly (no hardcoded BLE MAC).
        session.run(address: cred.routeAAddress, key1: key1, key2: key2) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    self?.v3StatusText = "V3 认证成功"
                case .failure(let err):
                    self?.v3StatusText = "失败：\(err.localizedDescription)"
                }
                self?.tableView.reloadData()
            }
        }
    }

    private func copyTftPartNumberOnly() {
        let vehicle = ProjectionSessionCoordinator.shared.ninebotVehicle
        if let pn = vehicle.tftPartNumber {
            UIPasteboard.general.string = pn
            let ver = vehicle.tftVersionFormatted ?? "尚未读取"
            showAlert(title: "已复制 TFT 料号", message: "tft_pn：\(pn)\nTFT 版本：\(ver)\n\n已同时保存至「文件 → Ninebot_4.3 → tft_pn.txt」。")
        } else {
            showAlert(title: "尚未读取 TFT 料号", message: "请先在首页点击「启动九号 N3 投屏」与车辆完成蓝牙认证（认证通过后会自动读取），或连车后点「手动读取 TFT 料号（只读）」。")
        }
    }

    private func showTftDiagnosticDetail() {
        let summary = ProjectionSessionCoordinator.shared.ninebotVehicle.tftDiagnosticSummaryText()
        let alert = UIAlertController(title: "TFT 料号只读诊断", message: summary, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "复制全部", style: .default) { _ in
            UIPasteboard.general.string = summary
        })
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        present(alert, animated: true)
    }

    private func triggerManualTftRead() {
        let vehicle = ProjectionSessionCoordinator.shared.ninebotVehicle
        let sent = vehicle.readTftIdentity(trigger: "settings-manual")
        tableView.reloadData()
        if sent {
            showAlert(title: "已发送只读查询", message: "已通过已认证 BLE 通道发送 rTftPN (0x23/0x02) 与 rTftV (0x23/0x01)，请稍候 1–2 秒查看上方结果。")
        } else {
            showAlert(title: "暂无法读取", message: "当前状态：\(vehicle.tftReadStatus)。\n请先回到首页点击「启动九号 N3 投屏」完成车辆 BLE 认证（认证成功后会自动读取）。本次失败原因已写入日志。")
        }
    }

    private func presentTftExportSheet() {
        let vehicle = ProjectionSessionCoordinator.shared.ninebotVehicle
        let summary = vehicle.tftDiagnosticSummaryText()
        let fileURL = NinebotVehicleConnection.tftPartNumberFileURL
        if let data = summary.data(using: .utf8) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        let alert = UIAlertController(title: "导出 TFT 料号", message: vehicle.tftPartNumber.map { "tft_pn = \($0)" } ?? "尚未读取到有效 tft_pn，仍可导出诊断日志。", preferredStyle: .actionSheet)
        if let pn = vehicle.tftPartNumber {
            alert.addAction(UIAlertAction(title: "仅复制 tft_pn (\(pn))", style: .default) { [weak self] _ in
                UIPasteboard.general.string = pn
                self?.showAlert(title: "已复制", message: pn)
            })
        }
        alert.addAction(UIAlertAction(title: "复制完整诊断文本", style: .default) { [weak self] _ in
            UIPasteboard.general.string = summary
            self?.showAlert(title: "已复制", message: "已复制 TFT 料号、版本号及诊断日志到剪贴板。")
        })
        alert.addAction(UIAlertAction(title: "分享 tft_pn.txt 文件", style: .default) { [weak self] _ in
            guard let self else { return }
            let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
            if let pop = activity.popoverPresentationController {
                pop.sourceView = self.view
                pop.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
            }
            self.present(activity, animated: true)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = alert.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(alert, animated: true)
    }

    private func showAlert(title: String, message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default))
        present(a, animated: true)
    }
}
