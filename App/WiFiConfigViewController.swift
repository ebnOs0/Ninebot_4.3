import UIKit

/// Clean Apple-native Wi-Fi preset & Keychain credential manager required by iOS CarPlay (`SameDeviceProbe`).
/// Automatically inherits any existing `WiFiPresetStore` presets and `WiFiCredentials` Keychain passwords
/// saved by earlier versions of Ninebot_4.3.
final class WiFiConfigViewController: UITableViewController {
    private var presets: [WiFiPreset] = []
    private var selectedSSID: String?

    init() {
        super.init(style: .insetGrouped)
        title = "CarPlay Wi-Fi 配置"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        tableView.backgroundColor = .black
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add,
            target: self,
            action: #selector(addPreset)
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadPresets()
    }

    private func reloadPresets() {
        presets = WiFiPresetStore.presets()
        selectedSSID = WiFiPresetStore.selected()?.ssid
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "已保存的 Wi-Fi 预设（点击切换当前使用）" : "操作"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return "本机拉起 CarPlay 必须提供当前手机所连 Wi-Fi 的名称（SSID）与密码（若仪表热点无密码请开启「开放网络」）。可同时保存「九号仪表热点」和「家中测试 Wi-Fi」，一键切换。"
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? max(1, presets.count) : 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 1 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = UIColor(white: 0.11, alpha: 1)
            cell.textLabel?.text = "新增 / 修改 Wi-Fi 配置"
            cell.textLabel?.textColor = .systemBlue
            return cell
        }

        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = UIColor(white: 0.11, alpha: 1)
        if presets.isEmpty {
            cell.textLabel?.text = "尚未配置 Wi-Fi"
            cell.textLabel?.textColor = .systemOrange
            cell.detailTextLabel?.text = "点击下方「新增 / 修改 Wi-Fi 配置」填写仪表或家中 Wi-Fi"
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell
        }

        let p = presets[indexPath.row]
        let pwdSaved = (try? WiFiCredentials.password(for: p.ssid))?.isEmpty == false
        let secDesc = p.isOpen ? "开放网络（无密码）" : (pwdSaved ? "密码已存 Keychain" : "未填密码（请编辑）")
        cell.textLabel?.text = p.ssid
        cell.detailTextLabel?.text = "信道 \(p.channel) · \(secDesc)"
        cell.detailTextLabel?.textColor = (!p.isOpen && !pwdSaved) ? .systemOrange : .secondaryLabel
        cell.accessoryType = (p.ssid == selectedSSID) ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 {
            presentEditor(existing: nil)
            return
        }
        guard indexPath.row < presets.count else { return }
        let p = presets[indexPath.row]
        if p.ssid == selectedSSID {
            presentEditor(existing: p)
        } else {
            WiFiPresetStore.select(p.ssid)
            reloadPresets()
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 0, indexPath.row < presets.count else { return nil }
        let p = presets[indexPath.row]
        let edit = UIContextualAction(style: .normal, title: "编辑") { [weak self] _, _, done in
            self?.presentEditor(existing: p)
            done(true)
        }
        edit.backgroundColor = .systemBlue
        let del = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            try? WiFiCredentials.forget(p.ssid)
            WiFiPresetStore.remove(p.ssid)
            self?.reloadPresets()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [del, edit])
    }

    @objc private func addPreset() {
        presentEditor(existing: nil)
    }

    private func presentEditor(existing: WiFiPreset?) {
        let alert = UIAlertController(
            title: existing == nil ? "新增 CarPlay Wi-Fi" : "编辑 \(existing!.ssid)",
            message: "填写当前手机连接的 Wi-Fi 名称与密码；若为无密码开放热点，密码留空即可。",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "Wi-Fi 名称 (SSID)"
            tf.text = existing?.ssid
            tf.autocorrectionType = .no
            tf.autocapitalizationType = .none
        }
        alert.addTextField { tf in
            tf.placeholder = "Wi-Fi 密码（8～63 位，开放网络留空）"
            if let ssid = existing?.ssid, let pwd = try? WiFiCredentials.password(for: ssid) {
                tf.text = pwd
            }
            tf.isSecureTextEntry = true
            tf.autocorrectionType = .no
            tf.autocapitalizationType = .none
        }
        alert.addTextField { tf in
            tf.placeholder = "信道（默认 36）"
            tf.text = String(existing?.channel ?? 36)
            tf.keyboardType = .numberPad
        }

        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存并选用", style: .default) { [weak self] _ in
            let ssid = (alert.textFields?[0].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let pwd = alert.textFields?[1].text ?? ""
            let chRaw = Int((alert.textFields?[2].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 36
            let channel = UInt8(min(196, max(1, chRaw)))
            let isOpen = pwd.isEmpty

            guard (1...32).contains(ssid.utf8.count), !ssid.contains("\0") else {
                self?.showError("Wi-Fi 名称（SSID）不能为空且不超过 32 字节。")
                return
            }
            guard isOpen || (8...63).contains(pwd.utf8.count) else {
                self?.showError("WPA2 密码必须为 8～63 位；若为开放网络请将密码留空。")
                return
            }

            if isOpen {
                try? WiFiCredentials.forget(ssid)
            } else {
                do {
                    try WiFiCredentials.save(pwd, for: ssid)
                } catch {
                    self?.showError("保存密码失败：\(error.localizedDescription)")
                    return
                }
            }
            WiFiPresetStore.upsert(ssid: ssid, channel: channel, isOpen: isOpen)
            WiFiPresetStore.select(ssid)
            self?.reloadPresets()
        })
        present(alert, animated: true)
    }

    private func showError(_ msg: String) {
        let a = UIAlertController(title: "配置无效", message: msg, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default))
        present(a, animated: true)
    }
}
