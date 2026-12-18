import UIKit

/// Clean, zero-donate About & Contributors screen honoring the original CarWithin author (`xmz28`),
/// Ninebot 4.3" upstream contributors, and `MuoM1ng` (Ninebot N3 4.3" exclusive edition).
final class ContributorsViewController: UITableViewController {
    private struct CreditItem {
        let name: String
        let role: String
        let detail: String
        let accent: UIColor
    }

    private let coreCredits: [CreditItem] = [
        CreditItem(
            name: "xmz28",
            role: "CarWithin 原作者",
            detail: "CarWithin / TDSCarKit 原生 iOS CarPlay 无线接收框架、RTSP/MFi/AirPlay 协议栈与九号投屏底层实现",
            accent: UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 1)
        ),
        CreditItem(
            name: "MuoM1ng",
            role: "九号 N3 4.3 寸专属版定制与重构",
            detail: "九号 N3 4.3 寸专属架构精简、动态视频壁纸（明日香 / 零二 02 / 绫波丽）、ESP32-C3 24GHz 毫米波雷达适配、BLE 车把实体键切屏与 dis 0x7D 反向写回、顶栏氛围取色与天气条、方案 A 精密功率弧表与整套暗黑座舱 HMI 审美重构",
            accent: UIColor(red: 1.0, green: 122/255, blue: 92/255, alpha: 1)
        )
    ]

    private let ninebotUpstreamCredits: [CreditItem] = [
        CreditItem(
            name: "Margele",
            role: "上游贡献者",
            detail: "九号本机蓝牙车辆配对与自动导航开启原始实现",
            accent: UIColor(red: 148/255, green: 184/255, blue: 224/255, alpha: 1)
        ),
        CreditItem(
            name: "ZaNgVVB",
            role: "上游贡献者",
            detail: "九号 4.3 寸蓝牙配对与自动唤醒适配",
            accent: UIColor(red: 148/255, green: 184/255, blue: 224/255, alpha: 1)
        ),
        CreditItem(
            name: "chang797",
            role: "上游贡献者",
            detail: "九号 4.3 寸心跳校验与失联保护",
            accent: UIColor(red: 148/255, green: 184/255, blue: 224/255, alpha: 1)
        )
    ]

    init() {
        super.init(style: .insetGrouped)
        title = "关于与贡献"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 1)
        tableView.backgroundColor = UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 1)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 76
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "核心作者与定制维护"
        case 1: return "九号 4.3 寸上游社区贡献"
        case 2: return "版本信息"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return coreCredits.count
        case 1: return ninebotUpstreamCredits.count
        case 2: return 2
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 2 {
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.backgroundColor = UIColor(red: 19/255, green: 26/255, blue: 38/255, alpha: 1)
            cell.selectionStyle = .none
            if indexPath.row == 0 {
                let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.8"
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "35"
                cell.textLabel?.text = "软件版本"
                cell.detailTextLabel?.text = "Ninebot_4.3 \(ver) (Build \(build))"
            } else {
                cell.textLabel?.text = "目标仪表"
                cell.detailTextLabel?.text = "九号 N3 4.3 寸 (480×272 JPEG/RTP)"
            }
            return cell
        }

        let item = (indexPath.section == 0) ? coreCredits[indexPath.row] : ninebotUpstreamCredits[indexPath.row]
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = UIColor(red: 19/255, green: 26/255, blue: 38/255, alpha: 1)
        cell.selectionStyle = .none

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)

        let topRow = UIStackView()
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

        let nameLbl = UILabel()
        nameLbl.text = item.name
        nameLbl.font = .systemFont(ofSize: 16, weight: .bold)
        nameLbl.textColor = .white

        let roleBadge = UILabel()
        roleBadge.text = "  \(item.role)  "
        roleBadge.font = .systemFont(ofSize: 11, weight: .semibold)
        roleBadge.textColor = item.accent
        roleBadge.backgroundColor = item.accent.withAlphaComponent(0.15)
        roleBadge.layer.cornerRadius = 6
        roleBadge.clipsToBounds = true
        roleBadge.setContentHuggingPriority(.required, for: .horizontal)

        topRow.addArrangedSubview(nameLbl)
        topRow.addArrangedSubview(roleBadge)
        topRow.addArrangedSubview(UIView())

        let detailLbl = UILabel()
        detailLbl.text = item.detail
        detailLbl.font = .systemFont(ofSize: 12.5)
        detailLbl.textColor = UIColor(red: 160/255, green: 178/255, blue: 204/255, alpha: 1)
        detailLbl.numberOfLines = 0

        stack.addArrangedSubview(topRow)
        stack.addArrangedSubview(detailLbl)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor)
        ])
        return cell
    }
}
