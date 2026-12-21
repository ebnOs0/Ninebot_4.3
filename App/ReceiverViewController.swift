import UIKit
import SwiftUI

/// Minimalist Apple-native OLED Home Screen dedicated exclusively to Ninebot N3 4.3" (480×272).
/// Binds cleanly to the app-lifetime `ProjectionSessionCoordinator.shared` so projection started
/// headlessly from a locked-screen Shortcuts Automation seamlessly reflects live UI state when opened.
final class ReceiverViewController: UIViewController {
    private let coordinator = ProjectionSessionCoordinator.shared
    private let videoSurface = H264Surface()

    private var busListenerID: UUID?
    private var cfgListenerID: UUID?

    // Minimalist Hero Card Elements
    private let heroArtworkView = UIImageView()
    private let heroStatusDot = UIView()
    private let heroStatusLabel = UILabel()
    private let heroVehicleLabel = UILabel()
    private let heroSubLabel = UILabel()
    private let primaryButton = UIButton(type: .system)
    private let videoCard = UIView()
    private let wifiBadgeLabel = UILabel()
    private let captureBadgeLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        title = "Ninebot_4.3"
        view.backgroundColor = .black

        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .always
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            style: .plain,
            target: self,
            action: #selector(openSettings)
        )

        coordinator.bootstrapIfNeeded()
        coordinator.migrateKeychainForLockScreenIfUnlocked()
        buildLayout()
        wireCoordinator()
        refreshHeroState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshHeroState()
    }

    deinit {
        if let id = busListenerID { ProjectionControlBus.shared.removeStateListener(id) }
        if let id = cfgListenerID { ProjectionDisplayConfigStore.shared.removeListener(id) }
    }

    // MARK: - Apple-Native Minimalist Layout

    private func buildLayout() {
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32)
        ])

        // 1. Focal Wallpaper Hero Card (Visual anchor + single Primary Action)
        let heroCard = UIView()
        heroCard.backgroundColor = UIColor(white: 0.11, alpha: 1)
        heroCard.layer.cornerRadius = 22
        heroCard.layer.cornerCurve = .continuous
        heroCard.clipsToBounds = true
        heroCard.layer.borderWidth = 0.5
        heroCard.layer.borderColor = UIColor(white: 1, alpha: 0.10).cgColor

        let bannerContainer = UIView()
        bannerContainer.clipsToBounds = true
        bannerContainer.translatesAutoresizingMaskIntoConstraints = false
        heroCard.addSubview(bannerContainer)

        heroArtworkView.contentMode = .scaleAspectFill
        heroArtworkView.clipsToBounds = true
        heroArtworkView.translatesAutoresizingMaskIntoConstraints = false
        bannerContainer.addSubview(heroArtworkView)

        let scrim = HeroGradientScrimView()
        scrim.translatesAutoresizingMaskIntoConstraints = false
        bannerContainer.addSubview(scrim)

        let statusPill = UIView()
        statusPill.backgroundColor = UIColor(white: 0, alpha: 0.52)
        statusPill.layer.cornerRadius = 11
        statusPill.layer.borderWidth = 0.5
        statusPill.layer.borderColor = UIColor(white: 1, alpha: 0.16).cgColor
        statusPill.translatesAutoresizingMaskIntoConstraints = false

        heroStatusDot.layer.cornerRadius = 3.5
        heroStatusDot.backgroundColor = UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 1)
        heroStatusDot.translatesAutoresizingMaskIntoConstraints = false

        heroStatusLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        heroStatusLabel.textColor = .white
        heroStatusLabel.text = "Ninebot N3 · 已就绪"
        heroStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        statusPill.addSubview(heroStatusDot)
        statusPill.addSubview(heroStatusLabel)
        bannerContainer.addSubview(statusPill)

        heroVehicleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        heroVehicleLabel.textColor = .white
        heroVehicleLabel.translatesAutoresizingMaskIntoConstraints = false

        heroSubLabel.font = .systemFont(ofSize: 13, weight: .medium)
        heroSubLabel.textColor = UIColor(white: 1, alpha: 0.72)
        heroSubLabel.numberOfLines = 1
        heroSubLabel.translatesAutoresizingMaskIntoConstraints = false

        bannerContainer.addSubview(heroVehicleLabel)
        bannerContainer.addSubview(heroSubLabel)

        let actionBox = UIView()
        actionBox.backgroundColor = UIColor(white: 0.11, alpha: 1)
        actionBox.translatesAutoresizingMaskIntoConstraints = false
        heroCard.addSubview(actionBox)

        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        primaryButton.addTarget(self, action: #selector(toggleProjection), for: .touchUpInside)
        updatePrimaryButtonAppearance()
        actionBox.addSubview(primaryButton)

        NSLayoutConstraint.activate([
            bannerContainer.topAnchor.constraint(equalTo: heroCard.topAnchor),
            bannerContainer.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor),
            bannerContainer.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor),
            bannerContainer.heightAnchor.constraint(equalToConstant: 172),

            heroArtworkView.topAnchor.constraint(equalTo: bannerContainer.topAnchor),
            heroArtworkView.bottomAnchor.constraint(equalTo: bannerContainer.bottomAnchor),
            heroArtworkView.leadingAnchor.constraint(equalTo: bannerContainer.leadingAnchor),
            heroArtworkView.trailingAnchor.constraint(equalTo: bannerContainer.trailingAnchor),

            scrim.topAnchor.constraint(equalTo: bannerContainer.topAnchor),
            scrim.bottomAnchor.constraint(equalTo: bannerContainer.bottomAnchor),
            scrim.leadingAnchor.constraint(equalTo: bannerContainer.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: bannerContainer.trailingAnchor),

            statusPill.topAnchor.constraint(equalTo: bannerContainer.topAnchor, constant: 14),
            statusPill.leadingAnchor.constraint(equalTo: bannerContainer.leadingAnchor, constant: 14),
            statusPill.heightAnchor.constraint(equalToConstant: 24),

            heroStatusDot.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: 9),
            heroStatusDot.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor),
            heroStatusDot.widthAnchor.constraint(equalToConstant: 7),
            heroStatusDot.heightAnchor.constraint(equalToConstant: 7),

            heroStatusLabel.leadingAnchor.constraint(equalTo: heroStatusDot.trailingAnchor, constant: 6),
            heroStatusLabel.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor, constant: -10),
            heroStatusLabel.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor),

            heroSubLabel.leadingAnchor.constraint(equalTo: bannerContainer.leadingAnchor, constant: 16),
            heroSubLabel.trailingAnchor.constraint(equalTo: bannerContainer.trailingAnchor, constant: -16),
            heroSubLabel.bottomAnchor.constraint(equalTo: bannerContainer.bottomAnchor, constant: -12),

            heroVehicleLabel.leadingAnchor.constraint(equalTo: bannerContainer.leadingAnchor, constant: 16),
            heroVehicleLabel.trailingAnchor.constraint(equalTo: bannerContainer.trailingAnchor, constant: -16),
            heroVehicleLabel.bottomAnchor.constraint(equalTo: heroSubLabel.topAnchor, constant: -2),

            actionBox.topAnchor.constraint(equalTo: bannerContainer.bottomAnchor),
            actionBox.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor),
            actionBox.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor),
            actionBox.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor),

            primaryButton.topAnchor.constraint(equalTo: actionBox.topAnchor, constant: 12),
            primaryButton.bottomAnchor.constraint(equalTo: actionBox.bottomAnchor, constant: -14),
            primaryButton.leadingAnchor.constraint(equalTo: actionBox.leadingAnchor, constant: 14),
            primaryButton.trailingAnchor.constraint(equalTo: actionBox.trailingAnchor, constant: -14),
            primaryButton.heightAnchor.constraint(equalToConstant: 48)
        ])
        stack.addArrangedSubview(heroCard)

        // 2. Live CarPlay Interactive Preview Card (appears cleanly only when CarPlay video is active)
        videoCard.backgroundColor = .black
        videoCard.layer.cornerRadius = 16
        videoCard.layer.cornerCurve = .continuous
        videoCard.layer.borderWidth = 0.5
        videoCard.layer.borderColor = UIColor(white: 1, alpha: 0.14).cgColor
        videoCard.clipsToBounds = true
        videoCard.isHidden = true
        videoSurface.translatesAutoresizingMaskIntoConstraints = false
        videoCard.addSubview(videoSurface)

        NSLayoutConstraint.activate([
            videoSurface.topAnchor.constraint(equalTo: videoCard.topAnchor),
            videoSurface.bottomAnchor.constraint(equalTo: videoCard.bottomAnchor),
            videoSurface.leadingAnchor.constraint(equalTo: videoCard.leadingAnchor),
            videoSurface.trailingAnchor.constraint(equalTo: videoCard.trailingAnchor),
            videoSurface.heightAnchor.constraint(equalTo: videoSurface.widthAnchor, multiplier: 272.0 / 480.0),

        ])
        stack.addArrangedSubview(videoCard)

        for label in [wifiBadgeLabel,homeRateLabel,ringRateLabel,projectionRateLabel] {
            label.font = .systemFont(ofSize:14)
            label.textColor = .secondaryLabel
        }
        stack.addArrangedSubview(makeGroupedSection(title:"显示与固件",rows:[
            makeGroupRow(icon:"circle.dashed",iconBg:.systemRed,title:"星环刷新率",customDetail:ringRateLabel,action:#selector(chooseRingRate)),
            makeGroupRow(icon:"photo",iconBg:.systemTeal,title:"动态壁纸帧率",customDetail:homeRateLabel,action:#selector(chooseHomeRate)),
            makeGroupRow(icon:"speedometer",iconBg:.systemIndigo,title:"CarPlay 帧率",customDetail:projectionRateLabel,action:#selector(chooseProjectionRate)),
            makeGroupRow(icon:"waveform.path.ecg",iconBg:.systemGreen,title:"仪表投屏诊断",action:#selector(showProjectionReport)),
            makeGroupRow(icon:"chart.bar",iconBg:.systemBlue,title:"仪表性能日志",action:#selector(showAsukaPerformance)),
            makeGroupRow(icon:"arrow.down.circle.fill",iconBg:.systemOrange,title:"仪表固件刷写",action:#selector(openTftOta))
        ]))
        stack.addArrangedSubview(makeGroupedSection(title:"连接",rows:[
            makeGroupRow(icon:"wave.3.right",iconBg:.systemGreen,title:"车辆配对与认证",action:#selector(openVehiclePairing)),
            makeGroupRow(icon:"wifi",iconBg:.systemBlue,title:"CarPlay Wi-Fi",customDetail:wifiBadgeLabel,action:#selector(openWiFiConfig))
        ]))
                let author = UIButton(type: .system)
        author.setTitle("MuoM1ng · 抖音主页 ↗", for: .normal)
        author.accessibilityLabel = "打开 MuoM1ng 的抖音主页"
        author.addAction(UIAction { _ in
            guard let profile = URL(string: "https://www.douyin.com/user/MS4wLjABAAAA6FPt66V9QtKKYDpyu9GQuFowq9ngsZvLzkcKiFVJwFHjlJFLAc7USgD0J9qf-D7Y?from_tab_name=main") else { return }
            UIApplication.shared.open(profile)
        }, for: .touchUpInside)
        author.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        author.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        stack.addArrangedSubview(author)
        let references = UILabel()
        references.text = "参考项目 · NinebotDash、CarWithin、ninebotdebug"
        references.font = .preferredFont(forTextStyle: .footnote)
        references.textColor = .secondaryLabel
        references.numberOfLines = 0
        references.textAlignment = .center
        stack.setCustomSpacing(2, after: author)
        stack.addArrangedSubview(references)
        let licenseLabel = UILabel()
        licenseLabel.text = "本软件开源免费"
        licenseLabel.font = .preferredFont(forTextStyle: .footnote)
        licenseLabel.adjustsFontForContentSizeCategory = true
        licenseLabel.textColor = .systemGreen
        licenseLabel.textAlignment = .center
        stack.setCustomSpacing(4, after: references)
        stack.addArrangedSubview(licenseLabel)
        NotificationCenter.default.addObserver(self,selector:#selector(updateRates),name:HomeRateSync.changed,object:nil)
    }
    @objc private func showAsukaPerformance() {
        let alert = UIAlertController(title:"仪表性能日志", message:AsukaPerformance.shared.summary(), preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:"关闭", style:.cancel))
        present(alert, animated:true)
    }
    private let homeRateLabel = UILabel()
    private let ringRateLabel = UILabel()
    private let projectionRateLabel = UILabel()
    @objc private func updateRates() {
        homeRateLabel.text = HomeRateSync.shared.label(.wallpaper)
        ringRateLabel.text = HomeRateSync.shared.label(.ring)
        projectionRateLabel.text = "\(ProjectionDisplayConfigStore.shared.current.carPlayFPS) FPS"
    }
    @objc private func chooseRingRate() {
        let a = UIAlertController(title:"星环刷新率", message:"适用于 Asuka OS 3.1 系列。仅调整星环光弧，静止时不重复绘制。请停车并保持 CarPlay 投屏，或在 90 秒内启动投屏。同步时会短暂显示设置画面。确认后返回仪表主页查看，冷启动恢复固件默认值。", preferredStyle:.alert)
        for fps in HomeRateSync.Target.ring.options {
            a.addAction(UIAlertAction(title:"\(fps) FPS", style:.default) { [weak self] _ in
                let vehicle = NinebotTelemetryStore.shared.current
                if vehicle.hasSpeed && !vehicle.isSimulated && vehicle.speedKmh > 0 {
                    self?.showRingParkNotice()
                    return
                }
                HomeRateSync.shared.select(fps, target:.ring)
            })
        }
        a.addAction(UIAlertAction(title:"取消",style:.cancel))
        present(a,animated:true)
    }
    private func showRingParkNotice() {
        let a = UIAlertController(title:"请停车后设置", message:"车速为零时才能同步星环刷新率。", preferredStyle:.alert)
        a.addAction(UIAlertAction(title:"好",style:.default))
        present(a,animated:true)
    }
    @objc private func chooseHomeRate() { chooseRate(home:true) }
    @objc private func chooseProjectionRate() { chooseRate(home:false) }
    private func chooseRate(home:Bool) {
        let a = UIAlertController(title:home ? "动态壁纸帧率" : "CarPlay 帧率",
            message:home ? "OS 3.1 系列支持 30 / 60 FPS。内置动画最高 24 帧，自定义壁纸按素材帧率限速。停车后同步，90 秒内启动投屏，退出投屏生效。重启恢复默认。" : "调整手机向仪表发送画面的目标帧率。",preferredStyle:.alert)
        for fps in (home ? HomeRateSync.Target.wallpaper.options : ProjectionDisplayConfig.allowedFPSOptions) {
            a.addAction(UIAlertAction(title:"\(fps) FPS",style:.default) { _ in
                if home { HomeRateSync.shared.select(fps) }
                else { ProjectionDisplayConfigStore.shared.update { $0.carPlayFPS = fps } }
            })
        }
        a.addAction(UIAlertAction(title:"取消",style:.cancel))
        present(a,animated:true)
    }

    // MARK: - Wiring

    private func wireCoordinator() {
        coordinator.onVideoFrame = { [weak self] data, codec in
            guard let self else { return }
            do {
                try self.videoSurface.enqueue(accessUnit: data, codec: codec)
                if self.videoCard.isHidden {
                    self.videoCard.isHidden = false
                    self.heroStatusLabel.text = "CarPlay 实时运行中"
                }
            } catch {
                self.coordinator.log("本地画面显示异常：\(error.localizedDescription)")
            }
        }
        coordinator.onStateChanged = { [weak self] in
            self?.refreshHeroState()
        }
        coordinator.onNeedsWiFiPrompt = { [weak self] message in
            self?.promptWiFiSetup(message: message)
        }
        coordinator.onErrorAlert = { [weak self] title, message in
            guard let self, self.presentedViewController == nil else { return }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            self.present(alert, animated: true)
        }
        coordinator.onVideoSurfaceSuspend = { [weak self] in
            self?.videoSurface.suspendForExternalOutput()
        }
        coordinator.onVideoSurfaceResume = { [weak self] skipped in
            self?.videoSurface.resumeAfterBackground(skippedFrames: skipped)
        }
        coordinator.onVideoSurfaceReset = { [weak self] in
            self?.videoSurface.reset()
            self?.videoCard.isHidden = true
        }

        videoSurface.onKeyframeNeeded = { [weak self] reason in
            self?.coordinator.receiver.requestKeyFrame(reason: reason)
        }
        videoSurface.onTouches = { [weak self] points in
            self?.coordinator.receiver.touches(source: "local", points)
        }

        busListenerID = ProjectionControlBus.shared.addStateListener { [weak self] _ in
            DispatchQueue.main.async { self?.refreshHeroState() }
        }
        cfgListenerID = ProjectionDisplayConfigStore.shared.addListener { [weak self] _ in
            DispatchQueue.main.async { self?.refreshHeroState() }
        }
    }

    // MARK: - Projection Control

    @objc private func toggleProjection() {
        if needsFirstPairing {
            let alert = UIAlertController(title: "首次连接车辆", message: "选择自己的车辆，按提示在车上确认。认证通过后，本机将保存配对凭据。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "扫描并认证", style: .default) { [weak self] _ in self?.openVehiclePairing() })
            alert.addAction(UIAlertAction(title: "仅使用 Wi-Fi 投屏", style: .default) { [weak self] _ in
                guard let self, !self.coordinator.running, !self.coordinator.waitingForNetwork else { return }
                self.coordinator.toggleProjection(allowUIAlert: true)
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
            return
        }
        coordinator.toggleProjection(allowUIAlert: true)
    }

    @objc private func toggleLocalCarPlayOnly() {
        let res = coordinator.toggleLocalCarPlayOnly(allowUIAlert: true)
        if !res.ok, let msg = res.errorMessage {
            let a = UIAlertController(title: "未连接 Wi-Fi", message: msg, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "好", style: .default))
            present(a, animated: true)
        }
    }

    private func promptWiFiSetup(message: String) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "需要配置 CarPlay Wi-Fi", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "去配置 Wi-Fi", style: .default) { [weak self] _ in
            self?.openWiFiConfig()
        })
        present(alert, animated: true)
    }

    // MARK: - Navigation Actions

    @objc private func openWiFiConfig() {
        navigationController?.pushViewController(WiFiConfigViewController(), animated: true)
    }

    @objc private func openLockScreenAutomationGuide() {
        let wifiOK = WiFiPresetStore.selected() != nil
        let vehOK = coordinator.ninebotVehicle.garage.selected != nil
        let bleWakeOn = ProjectionDisplayConfigStore.shared.current.autoStartOnVehicleBLEWake
        let trace = coordinator.persistedBackgroundTrace ?? "尚未触发过锁屏/后台启动"

        let msg = """
        当前就绪检查：
        • Wi-Fi 凭据（锁屏可读）：\(wifiOK ? "✅ 已迁移至 AfterFirstUnlock" : "⚠️ 请先配置 CarPlay Wi-Fi")
        • 九号蓝牙车辆：\(vehOK ? "✅ \(coordinator.ninebotVehicle.garage.selected!.name)" : "⚠️ 请先完成车辆配对")
        • 蓝牙靠近自动唤醒：\(bleWakeOn ? "✅ 已开启" : "未开启（可在设置页开启）")

        【方案一：iPhone 快捷指令自动化免解锁（推荐）】
        1. 打开「设置 → 通用 → CarPlay 车载 → Ninebot_4.3」，确保开启「锁定时允许使用 CarPlay 车载」。
        2. 打开「快捷指令 → 自动化 → 你的触发条件（连上九号 Wi-Fi / 连上头盔或车辆蓝牙 / 轻触 NFC）」，设为「立即运行」，关闭「运行时通知」。
        3. 若此前使用过旧的「打开 URL」方式（打开 URL 必然强制解锁！），请删除并改添加 Ninebot_4.3 原生操作「启动 Ninebot_4.3 投屏」（已在后台运行，不拉起界面）。

        【方案二：零自动化·蓝牙靠近自动唤醒】
        在「壁纸、帧率与智能切屏」里打开「九号上电蓝牙自动后台启动」，车辆通电后系统蓝牙会在后台自动唤醒 Ninebot_4.3。

        最近一次后台启动诊断：
        \(trace)
        """
        let alert = UIAlertController(title: "锁屏免解锁自动投屏", message: msg, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: bleWakeOn ? "关闭蓝牙靠近唤醒" : "开启蓝牙靠近唤醒", style: .default) { [weak self] _ in
            ProjectionDisplayConfigStore.shared.update { $0.autoStartOnVehicleBLEWake.toggle() }
            self?.coordinator.ninebotVehicle.syncPassiveAutoWake()
        })
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func openTftOta() {
        navigationController?.pushViewController(NinebotTftOtaViewController(), animated: true)
    }

    @objc private func openCarPlayKeyGuide() {
        let msg = """
        搭配 Asuka OS 2.1 固件进入全屏 CarPlay 时，九号车把实体按键通过 UDP 5013 RTCP APP ("N3KY") 零延迟直控 CarPlay：

        • 上键短按 → 上一项 (knobPrevious)
        • 下键短按 → 下一项 (knobNext)
        • 中键短按 → 确认选择 (select)
        • 上键长按 → 返回上级 (back)
        • 下键长按 → CarPlay 主页 (home)
        • 上键双击 → 播放 / 暂停 (playPause)
        • 下键双击 / 右后自定义键长按 → 唤醒 Siri
        • 右后自定义键短按 → 退出 CarPlay 返回仪表主页
        • 中键长按 / 中键双击 → 固定全局退出/菜单（永不卡死）

        所有操作均通过车机直发 HID 事件到 iOS CarPlay，不占音乐焦点，不延迟。
        """
        let alert = UIAlertController(title: "车机按键反控 CarPlay", message: msg, preferredStyle: .alert)
        if coordinator.running {
            alert.addAction(UIAlertAction(title: "发送测试：选择 (Select)", style: .default) { [weak self] _ in
                self?.coordinator.receiver.press(.select)
            })
            alert.addAction(UIAlertAction(title: "发送测试：主页 (Home)", style: .default) { [weak self] _ in
                self?.coordinator.receiver.press(.home)
            })
        }
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func openSimulator() {
        navigationController?.pushViewController(InstrumentSimulatorViewController(), animated: true)
    }

    private var needsFirstPairing: Bool {
        !coordinator.running && !coordinator.waitingForNetwork &&
        coordinator.simulatorAddress == nil && coordinator.ninebotVehicle.garage.vehicles.isEmpty
    }

    @objc private func openVehiclePairing() {
        let host = UIHostingController(rootView: NinebotVehiclePairingView(
            connection: coordinator.ninebotVehicle,
            locked: coordinator.running || coordinator.waitingForNetwork
        ))
        host.title = "九号车辆配对"
        navigationController?.pushViewController(host, animated: true)
    }

    @objc private func openSettings() {
        navigationController?.pushViewController(NinebotEnhancedSettingsViewController(), animated: true)
    }

    @objc private func openHelmetCalibration() {
        navigationController?.pushViewController(HelmetAudioCalibrationViewController(), animated: true)
    }

    @objc private func openKeyMonitor() {
        navigationController?.pushViewController(NinebotKeyMonitorViewController(), animated: true)
    }

    @objc private func captureCurrentTrafficLight() {
        let ok = CarPlayTrafficLightDetector.shared.captureLatestFrameManually()
        let msg = ok ? "已将当前 CarPlay 原始画面保存到「红绿灯抓拍日志」" : "仅在九号投屏接收到 CarPlay 画面后可手动抓拍"
        coordinator.log(msg)
        refreshHeroState()
        let a = UIAlertController(title: ok ? "抓拍成功" : "暂无画面", message: msg, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default))
        present(a, animated: true)
    }

    @objc private func openTrafficLightLogs() {
        navigationController?.pushViewController(TrafficLightLogViewController(), animated: true)
    }

    @objc private func openContributors() {
        navigationController?.pushViewController(ContributorsViewController(), animated: true)
    }

    @objc private func showProjectionReport() {
        let message = NinebotOutput.lastProjectionReport ?? "尚无仪表输出记录，请先启动九号 N3 投屏。"
        let vehicle = coordinator.ninebotVehicle
        let ble: String
        if vehicle.garage.selected == nil {
            ble = "未选择车辆，仅 Wi-Fi 投屏"
        } else if vehicle.isAuthenticated && vehicle.phase == .active {
            ble = "已认证，仪表已确认导航开启"
        } else if vehicle.isAuthenticated {
            ble = "已认证，未确认导航开启"
        } else {
            ble = "未认证（\(vehicle.phase.rawValue)）"
        }
        let alert = UIAlertController(title: "仪表投屏诊断", message: "当前蓝牙 " + ble + "\n\n最近输出\n" + message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "关闭", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func openRuntimeLogs() {
        let vc = UIViewController()
        vc.title = "运行日志"
        vc.view.backgroundColor = .black
        let tv = UITextView()
        tv.isEditable = false
        tv.backgroundColor = UIColor(white: 0.08, alpha: 1)
        tv.textColor = UIColor(white: 0.85, alpha: 1)
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        let vehicle = coordinator.ninebotVehicle
        let hasTftInfo = vehicle.tftPartNumber != nil || vehicle.tftVersion != nil || !vehicle.tftDiagnosticLogs.isEmpty
        var combinedLines: [String] = []
        if hasTftInfo {
            combinedLines.append(vehicle.tftDiagnosticSummaryText().trimmingCharacters(in: .whitespacesAndNewlines))
            combinedLines.append("---------------------------")
        }
        combinedLines.append(contentsOf: coordinator.logLines)
        let fullLogText = combinedLines.isEmpty ? "暂无运行日志" : combinedLines.joined(separator: "\n")
        tv.text = fullLogText
        tv.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(tv)
        NSLayoutConstraint.activate([
            tv.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor),
            tv.bottomAnchor.constraint(equalTo: vc.view.bottomAnchor),
            tv.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor),
            tv.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor)
        ])
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(title: "复制", style: .plain, target: nil, action: nil)
        vc.navigationItem.rightBarButtonItem?.primaryAction = UIAction { [weak vc] _ in
            UIPasteboard.general.string = fullLogText
            let a = UIAlertController(title: "已复制", message: "运行日志已复制到剪贴板", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "好", style: .default))
            vc?.present(a, animated: true)
        }
        navigationController?.pushViewController(vc, animated: true)
    }

    // MARK: - Hero State & Apple-Native Components

    private func refreshHeroState() {
        let cfg = ProjectionDisplayConfigStore.shared.current
        heroArtworkView.backgroundColor = UIColor(red: 0.06, green: 0.11, blue: 0.22, alpha: 1)
        heroArtworkView.image = nil

        let vehName = coordinator.ninebotVehicle.garage.selected?.name ?? "Ninebot N3"
        heroVehicleLabel.text = vehName
        let qText = cfg.clampedJPEGQuality >= 0.995 ? "100%" : "\(Int(cfg.clampedJPEGQuality * 100))%"
        if !coordinator.running && !coordinator.waitingForNetwork {
            heroStatusLabel.text = needsFirstPairing ? "首次连接 · 待配对" : "已就绪 · 全屏 CarPlay"
            heroSubLabel.text = "全屏 CarPlay · 480 × 272 · \(qText)"
        } else {
            heroStatusLabel.text = coordinator.statusTitle
            heroSubLabel.text = coordinator.statusSubtitle
        }
        updatePrimaryButtonAppearance()

        updateRates()
        if let preset = WiFiPresetStore.selected(), !preset.ssid.isEmpty {
            wifiBadgeLabel.text = preset.ssid
            wifiBadgeLabel.textColor = .secondaryLabel
        } else {
            wifiBadgeLabel.text = "未配置"
            wifiBadgeLabel.textColor = .systemOrange
        }
    }

    private func updatePrimaryButtonAppearance() {
        let active = coordinator.running || coordinator.waitingForNetwork
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.imagePadding = 8
        cfg.title = active ? (coordinator.waitingForNetwork ? "取消等待连接" : "停止投屏") : (needsFirstPairing ? "首次连接与认证" : "启动九号 N3 投屏")
        cfg.image = UIImage(systemName: active ? "stop.fill" : "play.fill")
        cfg.baseBackgroundColor = active ? .systemRed : .systemBlue
        cfg.baseForegroundColor = .white
        primaryButton.configuration = cfg
        heroStatusDot.backgroundColor = active
            ? UIColor(red: 10/255, green: 132/255, blue: 1, alpha: 1)
            : UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 1)
    }

    private func makeGroupedSection(title: String, rows: [UIView]) -> UIView {
        let container = UIStackView()
        container.axis = .vertical
        container.spacing = 8

        let header = UILabel()
        header.text = "  \(title)"
        header.font = .systemFont(ofSize: 13, weight: .medium)
        header.textColor = .secondaryLabel
        container.addArrangedSubview(header)

        let card = UIView()
        card.backgroundColor = UIColor(white: 0.11, alpha: 1)
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true

        let v = UIStackView()
        v.axis = .vertical
        v.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(v)

        for (idx, row) in rows.enumerated() {
            v.addArrangedSubview(row)
            if idx < rows.count - 1 {
                let sepWrap = UIView()
                sepWrap.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                let sep = UIView()
                sep.backgroundColor = UIColor(white: 1, alpha: 0.10)
                sep.translatesAutoresizingMaskIntoConstraints = false
                sepWrap.addSubview(sep)
                NSLayoutConstraint.activate([
                    sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: 56),
                    sep.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor),
                    sep.topAnchor.constraint(equalTo: sepWrap.topAnchor),
                    sep.bottomAnchor.constraint(equalTo: sepWrap.bottomAnchor)
                ])
                v.addArrangedSubview(sepWrap)
            }
        }

        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: card.topAnchor),
            v.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: card.trailingAnchor)
        ])
        container.addArrangedSubview(card)
        return container
    }

    private func makeGroupRow(icon: String, iconBg: UIColor, title: String,
                              detail: String? = nil, customDetail: UILabel? = nil, action: Selector) -> UIControl {
        let ctrl = UIControl()
        ctrl.heightAnchor.constraint(equalToConstant: 52).isActive = true
        ctrl.addTarget(self, action: action, for: .touchUpInside)

        let h = UIStackView()
        h.axis = .horizontal
        h.alignment = .center
        h.spacing = 14
        h.isUserInteractionEnabled = false
        h.translatesAutoresizingMaskIntoConstraints = false
        ctrl.addSubview(h)

        let iconBox = UIView()
        iconBox.backgroundColor = iconBg
        iconBox.layer.cornerRadius = 7
        iconBox.layer.cornerCurve = .continuous
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconBox.widthAnchor.constraint(equalToConstant: 28),
            iconBox.heightAnchor.constraint(equalToConstant: 28)
        ])
        let iv = UIImageView(image: UIImage(systemName: icon))
        iv.tintColor = .white
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(iv)
        NSLayoutConstraint.activate([
            iv.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iv.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 16),
            iv.heightAnchor.constraint(equalToConstant: 16)
        ])

        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = .systemFont(ofSize: 16, weight: .regular)
        titleLbl.textColor = .white

        h.addArrangedSubview(iconBox)
        h.addArrangedSubview(titleLbl)

        if let customDetail {
            customDetail.setContentHuggingPriority(.required, for: .horizontal)
            h.addArrangedSubview(customDetail)
        } else if let detail {
            let d = UILabel()
            d.text = detail
            d.font = .systemFont(ofSize: 14)
            d.textColor = .secondaryLabel
            d.setContentHuggingPriority(.required, for: .horizontal)
            h.addArrangedSubview(d)
        }

        let chev = UIImageView(image: UIImage(systemName: "chevron.right"))
        chev.tintColor = UIColor(white: 1, alpha: 0.28)
        chev.contentMode = .scaleAspectFit
        chev.widthAnchor.constraint(equalToConstant: 10).isActive = true
        h.addArrangedSubview(chev)

        NSLayoutConstraint.activate([
            h.leadingAnchor.constraint(equalTo: ctrl.leadingAnchor, constant: 14),
            h.trailingAnchor.constraint(equalTo: ctrl.trailingAnchor, constant: -14),
            h.centerYAnchor.constraint(equalTo: ctrl.centerYAnchor)
        ])
        return ctrl
    }
}

/// Smooth dark bottom gradient over the wallpaper poster so white typography always reads cleanly.
private final class HeroGradientScrimView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        guard let g = layer as? CAGradientLayer else { return }
        g.colors = [
            UIColor.black.withAlphaComponent(0.10).cgColor,
            UIColor.black.withAlphaComponent(0.32).cgColor,
            UIColor.black.withAlphaComponent(0.86).cgColor
        ]
        g.locations = [0.0, 0.50, 1.0]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
