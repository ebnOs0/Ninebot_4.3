import UIKit

/// Clean 480×272 Offline Preview dedicated strictly to Dynamic Wallpaper, Proposal A Power Arc,
/// Traffic-Light Capsule demo, and real ESP32-C3 (`N3-RADAR`) 24GHz Radar testing at home.
/// All simulated/mirrored CarPlay code has been removed; real CarPlay runs natively on the Home screen.
final class InstrumentSimulatorViewController: UIViewController {
    private let canvas = InstrumentVideoCanvas()
    private var displayTimer: Timer?
    private var radarListenerID: UUID?

    private var previewMode: ProjectionDisplayMode = .wallpaper
    private var showNativeOverlay = true
    private var simulateRadarDemo = false
    private var autoPowerWave = false
    private var simSpeedKmh: Double = 42.0
    private var simPowerW: Int = 1820
    private let demoStartTime = ProcessInfo.processInfo.systemUptime

    private let screenImageView = UIImageView()
    private let statusLabel = UILabel()
    private let modeSegment = UISegmentedControl(items: ["动态壁纸", "独立雷达"])
    private let themeSegment = UISegmentedControl(items: ["明日香(动态)", "零二 02(动态)", "深海绫波丽"])
    private let bleRadarSwitch = UISwitch()
    private let demoRadarSwitch = UISwitch()
    private let demoTrafficLightSwitch = UISwitch()
    private let nativeMaskSwitch = UISwitch()
    private let autoPowerSwitch = UISwitch()
    private let expandFovSwitch = UISwitch()
    private let flipXSwitch = UISwitch()
    private let speedSlider = UISlider()
    private let speedValLabel = UILabel()
    private let powerSlider = UISlider()
    private let powerValLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        title = "壁纸与雷达预览"
        view.backgroundColor = .black
        buildLayout()
        syncControlsFromStores()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        WeatherStatusStore.shared.startIfNeeded()
        syncControlsFromStores()
        radarListenerID = RadarStore.shared.addListener { [weak self] _ in
            DispatchQueue.main.async { self?.syncStatusLine() }
        }
        startRenderLoop()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        displayTimer?.invalidate()
        displayTimer = nil
        if let id = radarListenerID {
            RadarStore.shared.removeListener(id)
            radarListenerID = nil
        }
    }

    private func startRenderLoop() {
        displayTimer?.invalidate()
        displayTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.renderTick()
        }
        renderTick()
    }

    private func buildLayout() {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24)
        ])

        // 1. Ninebot 4.3" Bezel + 480×272 Screen
        let bezel = UIView()
        bezel.backgroundColor = UIColor(white: 0.08, alpha: 1)
        bezel.layer.cornerRadius = 16
        bezel.layer.borderWidth = 1
        bezel.layer.borderColor = UIColor(white: 1, alpha: 0.12).cgColor
        bezel.translatesAutoresizingMaskIntoConstraints = false

        screenImageView.contentMode = .scaleAspectFit
        screenImageView.backgroundColor = .black
        screenImageView.layer.cornerRadius = 8
        screenImageView.clipsToBounds = true
        screenImageView.translatesAutoresizingMaskIntoConstraints = false
        bezel.addSubview(screenImageView)

        NSLayoutConstraint.activate([
            screenImageView.topAnchor.constraint(equalTo: bezel.topAnchor, constant: 10),
            screenImageView.leadingAnchor.constraint(equalTo: bezel.leadingAnchor, constant: 10),
            screenImageView.trailingAnchor.constraint(equalTo: bezel.trailingAnchor, constant: -10),
            screenImageView.bottomAnchor.constraint(equalTo: bezel.bottomAnchor, constant: -10),
            screenImageView.heightAnchor.constraint(equalTo: screenImageView.widthAnchor, multiplier: 272.0 / 480.0)
        ])
        stack.addArrangedSubview(bezel)

        statusLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2
        stack.addArrangedSubview(statusLabel)

        // 2. Clean 2-Mode & 3-Theme Selectors
        modeSegment.selectedSegmentIndex = 0
        modeSegment.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.previewMode = (self.modeSegment.selectedSegmentIndex == 1) ? .radar : .wallpaper
            self.syncStatusLine()
        }, for: .valueChanged)
        stack.addArrangedSubview(modeSegment)

        themeSegment.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let next: WallpaperTheme
            switch self.themeSegment.selectedSegmentIndex {
            case 0: next = .asuka
            case 1: next = .zeroTwo
            default: next = .rei
            }
            ProjectionDisplayConfigStore.shared.update { $0.wallpaperTheme = next; $0.customWallpaperPath = nil }
        }, for: .valueChanged)
        stack.addArrangedSubview(themeSegment)

        // 3. Radar & Display Toggles Card
        let toggleCard = makeCard(title: "雷达与显示测试开关", rows: [
            makeSwitchRow(title: "直连 ESP32-C3 真实雷达 (N3-RADAR)", sw: bleRadarSwitch) { [weak self] isOn in
                if isOn {
                    self?.simulateRadarDemo = false
                    self?.demoRadarSwitch.setOn(false, animated: true)
                    RadarStore.shared.attach(source: C3RadarBLEClient.shared)
                } else {
                    RadarStore.shared.detach()
                }
                self?.syncStatusLine()
            },
            makeSwitchRow(title: "虚拟多车逼近演示（联动 AirPods 3D 音频）", sw: demoRadarSwitch) { [weak self] isOn in
                self?.simulateRadarDemo = isOn
                self?.syncStatusLine()
            },
            makeSwitchRow(title: "模拟壁纸红绿灯（读秒→遮挡推算→通行→等1轮）", sw: demoTrafficLightSwitch) { isOn in
                CarPlayTrafficLightDetector.shared.setSimulationEnabled(isOn)
            },
            makeSwitchRow(title: "叠加九号原厂遮挡模拟（35px / D标）", sw: nativeMaskSwitch) { [weak self] isOn in
                self?.showNativeOverlay = isOn
            },
            makeSwitchRow(title: "雷达扇区横向展开（±15° → ±36°）", sw: expandFovSwitch) { isOn in
                ProjectionDisplayConfigStore.shared.update { $0.radarExpandFOV = isOn }
            },
            makeSwitchRow(title: "雷达左右方位镜像翻转", sw: flipXSwitch) { isOn in
                ProjectionDisplayConfigStore.shared.update { $0.radarFlipX = isOn }
            }
        ])
        stack.addArrangedSubview(toggleCard)

        var helmetBtnCfg = UIButton.Configuration.tinted()
        helmetBtnCfg.title = "打开 AirPods 空间音频校准台"
        helmetBtnCfg.image = UIImage(systemName: "airpodspro")
        helmetBtnCfg.imagePadding = 8
        helmetBtnCfg.cornerStyle = .medium
        helmetBtnCfg.baseForegroundColor = .systemBlue
        helmetBtnCfg.baseBackgroundColor = .systemBlue
        let helmetBtn = UIButton(configuration: helmetBtnCfg)
        helmetBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        helmetBtn.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(HelmetAudioCalibrationViewController(), animated: true)
        }, for: .touchUpInside)
        stack.addArrangedSubview(helmetBtn)

        // 4. Simulated Power & Speed Sliders
        speedSlider.minimumValue = 0
        speedSlider.maximumValue = 85
        speedSlider.value = Float(simSpeedKmh)
        speedSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.simSpeedKmh = Double(self.speedSlider.value.rounded())
            self.speedValLabel.text = "\(Int(self.simSpeedKmh)) km/h"
        }, for: .valueChanged)

        powerSlider.minimumValue = -800
        powerSlider.maximumValue = 4000
        powerSlider.value = Float(simPowerW)
        powerSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.simPowerW = Int((self.powerSlider.value / 50.0).rounded() * 50)
            self.powerValLabel.text = "\(self.simPowerW) W"
        }, for: .valueChanged)

        let telemetryCard = makeCard(title: "功率弧表与遥测测试", rows: [
            makeSwitchRow(title: "自动功率波动测试（方案 A 环形动画）", sw: autoPowerSwitch) { [weak self] isOn in
                self?.autoPowerWave = isOn
            },
            makeSliderRow(title: "模拟车速", valueLabel: speedValLabel, slider: speedSlider),
            makeSliderRow(title: "模拟功率（负值=回收）", valueLabel: powerValLabel, slider: powerSlider)
        ])
        stack.addArrangedSubview(telemetryCard)
    }

    private func syncControlsFromStores() {
        let cfg = ProjectionDisplayConfigStore.shared.current
        modeSegment.selectedSegmentIndex = (previewMode == .radar) ? 1 : 0
        switch cfg.wallpaperTheme {
        case .asuka:   themeSegment.selectedSegmentIndex = 0
        case .zeroTwo: themeSegment.selectedSegmentIndex = 1
        case .rei:     themeSegment.selectedSegmentIndex = 2
        }
        bleRadarSwitch.isOn = RadarStore.shared.isSourceAttached
        demoRadarSwitch.isOn = simulateRadarDemo
        demoTrafficLightSwitch.isOn = CarPlayTrafficLightDetector.shared.isSimulationEnabled
        nativeMaskSwitch.isOn = showNativeOverlay
        autoPowerSwitch.isOn = autoPowerWave
        expandFovSwitch.isOn = cfg.radarExpandFOV
        flipXSwitch.isOn = cfg.radarFlipX
        speedValLabel.text = "\(Int(simSpeedKmh)) km/h"
        powerValLabel.text = "\(simPowerW) W"
        syncStatusLine()
    }

    private func syncStatusLine() {
        let snap = RadarStore.shared.current
        let radarDesc: String
        if simulateRadarDemo {
            radarDesc = "虚拟多车演示"
        } else if snap.connected {
            radarDesc = "真雷达(\(snap.targets.count)目标)"
        } else if RadarStore.shared.isSourceAttached {
            radarDesc = "扫描 N3-RADAR…"
        } else {
            radarDesc = "雷达未连"
        }
        statusLabel.text = "480×272 离线预览 · \(previewMode.displayName) · \(radarDesc)"
    }

    private func makeDemoRadarSnapshot(now: TimeInterval) -> RadarSnapshot {
        let t = now - demoStartTime
        let p1 = (t * 0.18).truncatingRemainder(dividingBy: 1.0)
        let d1 = max(5.0, 86.0 - p1 * 81.0)
        let a1 = 4.0 + sin(p1 * .pi) * 6.0

        let p2 = (t * 0.13 + 0.42).truncatingRemainder(dividingBy: 1.0)
        let d2 = max(14.0, 94.0 - p2 * 70.0)
        let a2 = -8.0 - cos(p2 * .pi) * 3.0

        let targets: [RadarLD2451Target] = [
            RadarLD2451Target(angleDeg: a1, distanceM: d1, approaching: true, speedKmh: 36, snr: 32, trackID: 1),
            RadarLD2451Target(angleDeg: a2, distanceM: d2, approaching: true, speedKmh: 24, snr: 25, trackID: 2),
            RadarLD2451Target(angleDeg: 12.0, distanceM: 78.0, approaching: false, speedKmh: 16, snr: 17, trackID: 3)
        ]
        return RadarSnapshot(connected: true, isSimulated: true, alarm: d1 <= 20, targets: targets, lidar: nil, updatedAt: now)
    }

    private func renderTick() {
        let now = ProcessInfo.processInfo.systemUptime
        let cfg = ProjectionDisplayConfigStore.shared.current

        if autoPowerWave {
            let phase = (now - demoStartTime) * 0.85
            let p = 1400.0 + 2100.0 * sin(phase) + 550.0 * sin(phase * 2.3)
            simPowerW = Int(max(-800, min(4000, p)))
            simSpeedKmh = max(0, min(80, 38.0 + 22.0 * sin(phase * 0.6)))
            powerSlider.value = Float(simPowerW)
            powerValLabel.text = "\(simPowerW) W"
            speedSlider.value = Float(simSpeedKmh)
            speedValLabel.text = "\(Int(simSpeedKmh)) km/h"
        }

        let telemetry = NinebotTelemetrySnapshot(
            speedKmh: simSpeedKmh,
            powerWatts: simPowerW,
            batteryPercent: 82,
            remainingRangeKm: 56.0,
            tripDistanceKm: 8.4,
            hasSpeed: true,
            hasPower: true,
            hasBattery: true,
            hasRange: true,
            isSimulated: true,
            updatedAt: now
        )

        let radarSnap: RadarSnapshot = simulateRadarDemo
            ? makeDemoRadarSnapshot(now: now)
            : RadarStore.shared.current

        if simulateRadarDemo {
            RadarHelmetAudioEngine.shared.ingestRadarSnapshot(radarSnap, now: now)
        }

        screenImageView.image = canvas.renderNinebot43SimulatorUIImage(
            mode: previewMode,
            config: cfg,
            telemetry: telemetry,
            radar: radarSnap,
            toast: nil,
            showNativeOverlay: showNativeOverlay,
            now: now
        )
    }

    // MARK: - Card Helpers

    private func makeCard(title: String, rows: [UIView]) -> UIView {
        let card = UIView()
        card.backgroundColor = UIColor(white: 0.11, alpha: 1)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous

        let vStack = UIStackView()
        vStack.axis = .vertical
        vStack.spacing = 10
        vStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(vStack)

        let header = UILabel()
        header.text = title
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        header.textColor = .secondaryLabel
        vStack.addArrangedSubview(header)

        for r in rows { vStack.addArrangedSubview(r) }

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            vStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            vStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            vStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        return card
    }

    private func makeSwitchRow(title: String, sw: UISwitch, onChange: @escaping (Bool) -> Void) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 14.5)
        lbl.numberOfLines = 1
        lbl.adjustsFontSizeToFitWidth = true
        lbl.minimumScaleFactor = 0.8
        sw.addAction(UIAction { _ in onChange(sw.isOn) }, for: .valueChanged)
        row.addArrangedSubview(lbl)
        row.addArrangedSubview(sw)
        return row
    }

    private func makeSliderRow(title: String, valueLabel: UILabel, slider: UISlider) -> UIView {
        let box = UIStackView()
        box.axis = .vertical
        box.spacing = 4
        let top = UIStackView()
        top.axis = .horizontal
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 14)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)
        valueLabel.textColor = .secondaryLabel
        valueLabel.textAlignment = .right
        top.addArrangedSubview(lbl)
        top.addArrangedSubview(valueLabel)
        box.addArrangedSubview(top)
        box.addArrangedSubview(slider)
        return box
    }
}
