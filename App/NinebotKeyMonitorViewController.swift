import UIKit

/// Live BLE monitor page for Ninebot handlebar buttons, passing light (high-beam flash),
/// turn signals, and status bitmasks. Tapping any detected bit-flip binds it as the
/// zero-audio-conflict Wallpaper <-> CarPlay trigger!
final class NinebotKeyMonitorViewController: UITableViewController {
    private var snapshot = NinebotBLEKeyMonitor.shared.currentSnapshot
    private var listenerID: UUID?

    init() {
        super.init(style: .insetGrouped)
        self.title = "车把按键与超车灯监控"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 1)
        tableView.backgroundColor = UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 1)
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "复制日志", style: .plain, target: self, action: #selector(copyLog))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        NinebotBLEKeyMonitor.shared.setMonitoringPageOpen(true)
        listenerID = NinebotBLEKeyMonitor.shared.addListener { [weak self] snap in
            DispatchQueue.main.async {
                self?.snapshot = snap
                self?.tableView.reloadData()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        NinebotBLEKeyMonitor.shared.setMonitoringPageOpen(false)
        if let id = listenerID {
            NinebotBLEKeyMonitor.shared.removeListener(id)
            listenerID = nil
        }
    }

    @objc private func copyLog() {
        var lines: [String] = []
        lines.append("=== 九号 N3 BLE 按键/灯光监控快照 ===")
        let vehicle = ProjectionSessionCoordinator.shared.ninebotVehicle
        lines.append("TFT_PN：\(vehicle.tftPartNumber ?? "尚未读取")（hex=\(vehicle.tftPartNumberHex ?? "none")）")
        lines.append("TFT_VERSION：\(vehicle.tftVersionFormatted ?? "尚未读取")")
        lines.append("当前绑定：\(snapshot.binding.enabled ? snapshot.binding.summary : "未启用")")
        lines.append("--- 寄存器当前值 ---")
        for st in snapshot.states {
            let valStr = st.value.map { String(format: "0x%04X (%@)", $0, Self.binary16($0)) } ?? "无回复"
            lines.append("\(st.register.shortID) \(st.register.name): \(valStr) [回包 \(st.replyCount)]")
        }
        lines.append("--- 最近位变化记录 ---")
        for ev in snapshot.events {
            lines.append(ev.formattedLine)
        }
        UIPasteboard.general.string = lines.joined(separator: "\n")
        let a = UIAlertController(title: "已复制", message: "已复制全部寄存器状态与位变化日志到剪贴板。", preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default))
        present(a, animated: true)
    }

    private static func binary16(_ v: UInt16) -> String {
        var s = ""
        for i in stride(from: 15, through: 0, by: -1) {
            s.append((v & (1 << i)) != 0 ? "1" : "0")
            if i == 12 || i == 8 || i == 4 { s.append(" ") }
        }
        return s
    }

    // MARK: - Table Data Source

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "BLE 实体键切屏触发（不占音频，听歌完全不冲突）"
        case 1: return "最近检测到的位变化（点击任意一条可一键绑定）"
        case 2: return "实时寄存器监视（请先连接车辆 BLE，然后闪超车灯/按车把键）"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0: return "绑定按键后，单击一次即刻在「动态壁纸 → CarPlay → 独立雷达」三屏之间循环切换（当前：\(ProjectionControlBus.shared.currentMode.displayName)，已触发 \(snapshot.triggerCount) 次）。开启「自动反向写回」后，按下 dis 0x7D 对应键切屏时会立刻发 setFunBool 把车机原状态写回，避免改动车辆设置。"
        case 1: return snapshot.events.isEmpty ? "暂无位变化：请确保车辆已通电并连接 BLE，随后按一下车把按键或超车灯，变化会立刻出现在这里。" : nil
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 5
        case 1: return max(1, min(15, snapshot.events.count))
        case 2: return snapshot.states.count
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch indexPath.section {
        case 0:
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.selectionStyle = .none
            if indexPath.row == 0 {
                cell.textLabel?.text = "启用 BLE 实体键单击切屏"
                let sw = UISwitch(); sw.isOn = snapshot.binding.enabled
                sw.addAction(UIAction { _ in
                    NinebotBLEKeyMonitor.shared.updateBinding { $0.enabled = sw.isOn }
                }, for: .valueChanged)
                cell.accessoryView = sw
            } else if indexPath.row == 1 {
                cell.textLabel?.text = "当前绑定触发位"
                cell.detailTextLabel?.text = snapshot.binding.summary
            } else if indexPath.row == 2 {
                cell.textLabel?.text = "任意翻转都切（开关类按键推荐）"
                let sw = UISwitch(); sw.isOn = snapshot.binding.triggerOnBothEdges
                sw.addAction(UIAction { _ in
                    NinebotBLEKeyMonitor.shared.updateBinding { $0.triggerOnBothEdges = sw.isOn }
                }, for: .valueChanged)
                cell.accessoryView = sw
            } else if indexPath.row == 3 {
                cell.textLabel?.text = "dis 0x7D 切屏后自动反向写回"
                let sw = UISwitch(); sw.isOn = snapshot.binding.autoRevertFunBool
                sw.addAction(UIAction { _ in
                    NinebotBLEKeyMonitor.shared.updateBinding { $0.autoRevertFunBool = sw.isOn }
                }, for: .valueChanged)
                cell.accessoryView = sw
            } else {
                cell.textLabel?.text = "清空变化记录"
                cell.textLabel?.textColor = .systemRed
                cell.selectionStyle = .default
            }
            return cell

        case 1:
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            if snapshot.events.isEmpty {
                cell.textLabel?.text = "等待按键或超车灯变化…"
                cell.textLabel?.textColor = .secondaryLabel
                cell.selectionStyle = .none
                return cell
            }
            let ev = snapshot.events[indexPath.row]
            cell.textLabel?.text = ev.formattedLine
            cell.textLabel?.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
            cell.textLabel?.textColor = ev.newBit ? .systemGreen : .systemOrange
            cell.detailTextLabel?.text = "点击可将 \(ev.registerName) bit\(ev.bit) 绑定为「单击切屏」"
            cell.accessoryType = .disclosureIndicator
            return cell

        default:
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let st = snapshot.states[indexPath.row]
            let now = ProcessInfo.processInfo.systemUptime
            let recentlyChanged = st.lastChangeAt > 0 && (now - st.lastChangeAt) < 3.0
            let valHex = st.value.map { String(format: "0x%04X", $0) } ?? "--"
            let valBin = st.value.map { Self.binary16($0) } ?? "等待回包"
            cell.textLabel?.text = "\(st.register.shortID) \(st.register.name)  =  \(valHex)"
            cell.textLabel?.font = .monospacedSystemFont(ofSize: 13.5, weight: recentlyChanged ? .bold : .regular)
            cell.textLabel?.textColor = recentlyChanged ? .systemGreen : (st.value == nil ? .secondaryLabel : .label)
            cell.detailTextLabel?.text = "\(valBin)  ·  \(st.register.hint)（回包 \(st.replyCount)）"
            cell.detailTextLabel?.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            cell.detailTextLabel?.textColor = .secondaryLabel
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 && indexPath.row == 4 {
            NinebotBLEKeyMonitor.shared.clearEvents()
            return
        }
        if indexPath.section == 1 && !snapshot.events.isEmpty {
            let ev = snapshot.events[indexPath.row]
            let alert = UIAlertController(
                title: "绑定为单击切屏键",
                message: "将 \(ev.registerName) (0x\(String(format: "%02X", ev.index))) bit\(ev.bit) 绑定为「单击循环切换：壁纸 → CarPlay → 雷达」？",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "确认绑定并启用", style: .default) { _ in
                NinebotBLEKeyMonitor.shared.updateBinding {
                    $0.board = ev.board
                    $0.index = ev.index
                    $0.bit = ev.bit
                    $0.triggerOnBothEdges = true
                    $0.enabled = true
                }
            })
            present(alert, animated: true)
        }
    }
}
