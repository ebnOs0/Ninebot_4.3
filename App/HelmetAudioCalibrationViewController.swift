import UIKit
import AVFoundation

/// Interactive dark-cockpit Spatial Helmet Audio Calibration Studio.
/// Lets the rider wear their Bluetooth helmet while music plays (`.mixWithOthers`),
/// drag or tap any rear azimuth (-16°..+16°), run a continuous left↔right sweep,
/// and calibrate center balance, stereo separation width, L/R speaker swap, and volume.
final class HelmetAudioCalibrationViewController: UIViewController {
    private let bgColor = UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 1)
    private let cardColor = UIColor(red: 19/255, green: 26/255, blue: 38/255, alpha: 1)
    private let cyan = UIColor(red: 56/255, green: 232/255, blue: 1, alpha: 1)
    private let green = UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 1)
    private let red = UIColor(red: 1, green: 66/255, blue: 104/255, alpha: 1)

    private let routeBadgeLabel = UILabel()
    private let headTrackLabel = UILabel()
    private let cueStatusLabel = UILabel()
    private let arcView = SpatialCalibrationArcView()
    private let dangerSeg = UISegmentedControl(items: ["常规来车音", "高危双脉冲"])
    private let sweepButton = UIButton(type: .system)

    private let enableSwitch = UISwitch()
    private let headTrackSwitch = UISwitch()
    private let swapLRSwitch = UISwitch()
    private let greenChimeSwitch = UISwitch()
    private let angleScaleSlider = UISlider()
    private let angleScaleLabel = UILabel()
    private let volumeSlider = UISlider()
    private let volumeLabel = UILabel()
    private let balanceSlider = UISlider()
    private let balanceLabel = UILabel()
    private let widthSlider = UISlider()
    private let widthLabel = UILabel()

    private var sweepTimer: Timer?
    private var headUITimer: Timer?
    private var sweepPhase: Double = 0
    private var lastDragPlayAt: TimeInterval = 0
    private var routeObserver: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        title = "头盔空间音频校准"
        view.backgroundColor = bgColor
        buildLayout()
        syncFromConfig()
        refreshRouteStatus()

        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshRouteStatus()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        headUITimer?.invalidate()
        headUITimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            self?.refreshHeadTrackingUI()
        }
        refreshHeadTrackingUI()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSweep()
        headUITimer?.invalidate()
        headUITimer = nil
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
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
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -28)
        ])

        // 1. Live Audio Route & Mix Status Card
        let routeCard = makeCard()
        let routeV = UIStackView()
        routeV.axis = .vertical
        routeV.spacing = 5
        routeV.translatesAutoresizingMaskIntoConstraints = false
        routeCard.addSubview(routeV)

        routeBadgeLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        routeBadgeLabel.textColor = green
        routeBadgeLabel.numberOfLines = 0

        let htRow = UIStackView()
        htRow.axis = .horizontal
        htRow.alignment = .center
        htRow.spacing = 8
        headTrackLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        headTrackLabel.textColor = cyan
        headTrackLabel.text = "AirPods 空间头部追踪：检测中…"
        var recenterCfg = UIButton.Configuration.tinted()
        recenterCfg.title = "朝向归零"
        recenterCfg.cornerStyle = .capsule
        recenterCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        recenterCfg.baseForegroundColor = cyan
        recenterCfg.baseBackgroundColor = cyan
        let recenterBtn = UIButton(configuration: recenterCfg)
        recenterBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        recenterBtn.setContentHuggingPriority(.required, for: .horizontal)
        recenterBtn.addAction(UIAction { [weak self] _ in
            RadarHelmetAudioEngine.shared.recenterHeadTracking()
            self?.cueStatusLabel.text = "已将当前头部朝向归零为正前方 0°"
        }, for: .touchUpInside)
        htRow.addArrangedSubview(headTrackLabel)
        htRow.addArrangedSubview(recenterBtn)

        cueStatusLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        cueStatusLabel.textColor = UIColor(white: 1, alpha: 0.65)
        cueStatusLabel.text = "佩戴 AirPods 边听歌边转动头部，点击下方方位校准 3D 空间声像"
        cueStatusLabel.numberOfLines = 2

        routeV.addArrangedSubview(routeBadgeLabel)
        routeV.addArrangedSubview(htRow)
        routeV.addArrangedSubview(cueStatusLabel)
        pinInside(routeV, in: routeCard, pad: 14)
        stack.addArrangedSubview(routeCard)

        // 2. Interactive Rear-View Spatial Arc Pad
        let padCard = makeCard()
        let padV = UIStackView()
        padV.axis = .vertical
        padV.spacing = 12
        padV.translatesAutoresizingMaskIntoConstraints = false
        padCard.addSubview(padV)

        let padTitle = UILabel()
        padTitle.text = "后向声场交互校准盘（点击或左右拖动）"
        padTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        padTitle.textColor = UIColor(white: 1, alpha: 0.72)

        arcView.translatesAutoresizingMaskIntoConstraints = false
        arcView.heightAnchor.constraint(equalToConstant: 196).isActive = true
        arcView.onAngleSelected = { [weak self] angle, isDrag in
            self?.handleAngleInteraction(angle: angle, isDrag: isDrag)
        }

        dangerSeg.selectedSegmentIndex = 1
        dangerSeg.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.arcView.isDangerStyle = (self.dangerSeg.selectedSegmentIndex == 1)
        }, for: .valueChanged)
        arcView.isDangerStyle = true

        // 5 Direct Calibration Angle Presets
        let presetRow = UIStackView()
        presetRow.axis = .horizontal
        presetRow.spacing = 6
        presetRow.distribution = .fillEqually
        let presets: [(String, Double)] = [
            ("左远\n-15°", -15),
            ("左偏\n-6°", -6),
            ("正后\n0°", 0),
            ("右偏\n+6°", 6),
            ("右远\n+15°", 15)
        ]
        for (title, deg) in presets {
            var cfg = UIButton.Configuration.tinted()
            cfg.title = title
            cfg.baseForegroundColor = (deg == 0) ? cyan : .white
            cfg.baseBackgroundColor = (deg == 0) ? cyan : UIColor(white: 1, alpha: 0.18)
            cfg.cornerStyle = .medium
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2)
            cfg.titleAlignment = .center
            let btn = UIButton(configuration: cfg)
            btn.titleLabel?.numberOfLines = 2
            btn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            btn.addAction(UIAction { [weak self] _ in
                self?.stopSweep()
                self?.arcView.setAngle(deg, pulse: true)
                self?.fireCalibratedCue(angleDeg: deg)
            }, for: .touchUpInside)
            presetRow.addArrangedSubview(btn)
        }

        // Sweep & Green Light Row
        let actionRow = UIStackView()
        actionRow.axis = .horizontal
        actionRow.spacing = 10
        actionRow.distribution = .fillEqually

        updateSweepButtonStyle(running: false)
        sweepButton.heightAnchor.constraint(equalToConstant: 42).isActive = true
        sweepButton.addAction(UIAction { [weak self] _ in
            self?.toggleSweep()
        }, for: .touchUpInside)

        var greenCfg = UIButton.Configuration.tinted()
        greenCfg.title = "测试绿灯叮咚"
        greenCfg.image = UIImage(systemName: "bell.badge.fill")
        greenCfg.imagePadding = 6
        greenCfg.cornerStyle = .medium
        greenCfg.baseForegroundColor = green
        greenCfg.baseBackgroundColor = green
        let greenBtn = UIButton(configuration: greenCfg)
        greenBtn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        greenBtn.addAction(UIAction { [weak self] _ in
            RadarHelmetAudioEngine.shared.playTestCue(.greenLight)
            self?.cueStatusLabel.text = "已播报：绿灯起步轻提示音（居中）"
        }, for: .touchUpInside)

        actionRow.addArrangedSubview(sweepButton)
        actionRow.addArrangedSubview(greenBtn)

        padV.addArrangedSubview(padTitle)
        padV.addArrangedSubview(arcView)
        padV.addArrangedSubview(dangerSeg)
        padV.addArrangedSubview(presetRow)
        padV.addArrangedSubview(actionRow)
        pinInside(padV, in: padCard, pad: 14)
        stack.addArrangedSubview(padCard)

        // 3. Spatial Calibration Sliders & Switches Card
        let calibCard = makeCard()
        let calibV = UIStackView()
        calibV.axis = .vertical
        calibV.spacing = 14
        calibV.translatesAutoresizingMaskIntoConstraints = false
        calibCard.addSubview(calibV)

        let calibTitle = UILabel()
        calibTitle.text = "空间定位参数校准（实时生效并自动保存）"
        calibTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        calibTitle.textColor = UIColor(white: 1, alpha: 0.72)
        calibV.addArrangedSubview(calibTitle)

        calibV.addArrangedSubview(makeSwitchRow("启用 AirPods / 头盔 3D 空间提示音", sw: enableSwitch) { isOn in
            ProjectionDisplayConfigStore.shared.update { $0.helmetRadarAudioEnabled = isOn }
        })

        calibV.addArrangedSubview(makeSwitchRow("启用 AirPods 头部追踪（转头锁定后车真方位）", sw: headTrackSwitch) { isOn in
            ProjectionDisplayConfigStore.shared.update { $0.helmetHeadTrackingEnabled = isOn }
        })

        angleScaleSlider.minimumValue = 1.0
        angleScaleSlider.maximumValue = 4.5
        angleScaleSlider.tintColor = cyan
        angleScaleSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let s = (Double(self.angleScaleSlider.value) * 10.0).rounded() / 10.0
            ProjectionDisplayConfigStore.shared.update { $0.helmetAngleScale = s }
            self.angleScaleLabel.text = String(format: "%.1f× (±%d°)", s, min(85, Int((15.0 * s).rounded())))
            self.arcView.setNeedsDisplay()
        }, for: .valueChanged)
        calibV.addArrangedSubview(makeSliderRow("空间角度放大倍率（拉开 ±15° 区分度）", valueLabel: angleScaleLabel, slider: angleScaleSlider))

        volumeSlider.minimumValue = 0.20
        volumeSlider.maximumValue = 1.00
        volumeSlider.tintColor = cyan
        volumeSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let v = Double(self.volumeSlider.value)
            ProjectionDisplayConfigStore.shared.update { $0.helmetRadarVolume = v }
            self.volumeLabel.text = "\(Int((v * 100).rounded()))%"
        }, for: .valueChanged)
        calibV.addArrangedSubview(makeSliderRow("提示音混音音量", valueLabel: volumeLabel, slider: volumeSlider))

        balanceSlider.minimumValue = -0.35
        balanceSlider.maximumValue = 0.35
        balanceSlider.tintColor = cyan
        balanceSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            var b = Double(self.balanceSlider.value)
            if abs(b) < 0.025 { b = 0; self.balanceSlider.value = 0 }
            ProjectionDisplayConfigStore.shared.update { $0.helmetStereoBalance = b }
            self.updateBalanceLabel(b)
        }, for: .valueChanged)
        calibV.addArrangedSubview(makeSliderRow("正后方居中微调（修正耳机贴耳偏差）", valueLabel: balanceLabel, slider: balanceSlider))

        widthSlider.minimumValue = 0.50
        widthSlider.maximumValue = 1.50
        widthSlider.tintColor = cyan
        widthSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let w = Double(self.widthSlider.value)
            ProjectionDisplayConfigStore.shared.update { $0.helmetStereoWidth = w }
            self.widthLabel.text = "\(Int((w * 100).rounded()))%"
        }, for: .valueChanged)
        calibV.addArrangedSubview(makeSliderRow("左右空间声场分离度", valueLabel: widthLabel, slider: widthSlider))

        calibV.addArrangedSubview(makeSwitchRow("头盔左右耳机反接互换 (Swap L/R)", sw: swapLRSwitch) { [weak self] isOn in
            ProjectionDisplayConfigStore.shared.update { $0.helmetSwapLR = isOn }
            self?.cueStatusLabel.text = isOn ? "已开启左右声道互换，请再点「左远 / 右远」核对" : "已恢复默认左右声道"
        })

        calibV.addArrangedSubview(makeSwitchRow("壁纸红绿灯变绿时轻声叮咚提醒", sw: greenChimeSwitch) { isOn in
            ProjectionDisplayConfigStore.shared.update { $0.helmetGreenLightChime = isOn }
        })

        var resetCfg = UIButton.Configuration.plain()
        resetCfg.title = "恢复默认空间音频校准值"
        resetCfg.baseForegroundColor = UIColor(white: 1, alpha: 0.55)
        let resetBtn = UIButton(configuration: resetCfg)
        resetBtn.addAction(UIAction { [weak self] _ in
            ProjectionDisplayConfigStore.shared.update {
                $0.helmetRadarVolume = 0.85
                $0.helmetAngleScale = 3.0
                $0.helmetHeadTrackingEnabled = true
                $0.helmetStereoBalance = 0.0
                $0.helmetStereoWidth = 1.0
                $0.helmetSwapLR = false
            }
            RadarHelmetAudioEngine.shared.recenterHeadTracking()
            self?.syncFromConfig()
            self?.cueStatusLabel.text = "已恢复默认 AirPods 3D 空间参数（角度 3.0×），可点「正后 0°」复核"
        }, for: .touchUpInside)
        calibV.addArrangedSubview(resetBtn)

        pinInside(calibV, in: calibCard, pad: 14)
        stack.addArrangedSubview(calibCard)

        let tip = UILabel()
        tip.text = "校准建议：\n1. 先戴好头盔并用网易云/QQ音乐/Apple Music 播放一首歌，确认提示音清晰穿透且绝不暂停音乐。\n2. 点「正后 0°」，若听感偏左或偏右，拖动「正后方居中微调」直到声音稳稳落在脑后正中。\n3. 依次点「左远 -15°」「右远 +15°」，若方向相反，打开「左右耳机反接互换」即可一键修正。"
        tip.font = .systemFont(ofSize: 12)
        tip.textColor = UIColor(white: 1, alpha: 0.56)
        tip.numberOfLines = 0
        stack.addArrangedSubview(tip)
    }

    // MARK: - Interactions

    private func syncFromConfig() {
        let cfg = ProjectionDisplayConfigStore.shared.current
        enableSwitch.isOn = cfg.helmetRadarAudioEnabled
        headTrackSwitch.isOn = cfg.helmetHeadTrackingEnabled
        swapLRSwitch.isOn = cfg.helmetSwapLR
        greenChimeSwitch.isOn = cfg.helmetGreenLightChime
        angleScaleSlider.value = Float(cfg.clampedHelmetAngleScale)
        angleScaleLabel.text = String(format: "%.1f× (±%d°)", cfg.clampedHelmetAngleScale, min(85, Int((15.0 * cfg.clampedHelmetAngleScale).rounded())))
        volumeSlider.value = Float(cfg.clampedHelmetVolume)
        volumeLabel.text = "\(Int((cfg.clampedHelmetVolume * 100).rounded()))%"
        balanceSlider.value = Float(cfg.clampedHelmetBalance)
        updateBalanceLabel(cfg.clampedHelmetBalance)
        widthSlider.value = Float(cfg.clampedHelmetWidth)
        widthLabel.text = "\(Int((cfg.clampedHelmetWidth * 100).rounded()))%"
    }

    private func refreshHeadTrackingUI() {
        let st = RadarHelmetAudioEngine.shared.currentStatus
        let info = RadarHelmetAudioEngine.currentAudioRouteSummary()
        if info.headTrackingAvailable {
            let yaw = Int(st.headRelativeYawDeg.rounded())
            let dir = yaw > 2 ? "左转 \(yaw)°" : (yaw < -2 ? "右转 \(-yaw)°" : "正前 0°")
            headTrackLabel.text = st.headTrackingActive ? "AirPods 头部追踪已激活 · \(dir)" : "AirPods 头部追踪已暂停"
            headTrackLabel.textColor = st.headTrackingActive ? green : UIColor(white: 1, alpha: 0.55)
            arcView.headYawDeg = st.headTrackingActive ? st.headRelativeYawDeg : 0
        } else {
            headTrackLabel.text = "3D HRTF 静态空间模式（佩戴支持空间音频的 AirPods 自动启用头部追踪）"
            headTrackLabel.textColor = UIColor(white: 1, alpha: 0.58)
            arcView.headYawDeg = 0
        }
    }

    private func updateBalanceLabel(_ b: Double) {
        let pct = Int((b * 100).rounded())
        if pct == 0 {
            balanceLabel.text = "居中 0%"
        } else if pct < 0 {
            balanceLabel.text = "偏左 \(-pct)%"
        } else {
            balanceLabel.text = "偏右 +\(pct)%"
        }
    }

    private func refreshRouteStatus() {
        let info = RadarHelmetAudioEngine.currentAudioRouteSummary()
        let mixTag = info.isMixing ? "· 纯混音(不抢歌)" : "· 准备混音"
        routeBadgeLabel.text = "当前音频通道：\(info.routeName) \(mixTag)"
        routeBadgeLabel.textColor = info.isBluetoothStereo ? green : cyan
    }

    private func handleAngleInteraction(angle: Double, isDrag: Bool) {
        stopSweep()
        let now = ProcessInfo.processInfo.systemUptime
        if isDrag && (now - lastDragPlayAt) < 0.24 { return }
        lastDragPlayAt = now
        fireCalibratedCue(angleDeg: angle)
    }

    private func fireCalibratedCue(angleDeg: Double) {
        let danger = (dangerSeg.selectedSegmentIndex == 1)
        let cfg = ProjectionDisplayConfigStore.shared.current
        let exp = Int(RadarHelmetAudioEngine.expandedSpatialAngle(rawAngleDeg: angleDeg, config: cfg).rounded())
        RadarHelmetAudioEngine.shared.playCalibratedAzimuth(angleDeg: angleDeg, distanceM: danger ? 10.0 : 22.0, isDanger: danger)
        let d = Int(angleDeg.rounded())
        let rawDir = d < -2 ? "左\(-d)°" : (d > 2 ? "右\(d)°" : "正后0°")
        let expDir = exp < -2 ? "左后\(-exp)°" : (exp > 2 ? "右后\(exp)°" : "正后0°")
        cueStatusLabel.text = "3D HRTF 试听：雷达 \(rawDir) → 空间音场 \(expDir) · \(danger ? "高危" : "常规")"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.refreshRouteStatus()
        }
    }

    private func toggleSweep() {
        if sweepTimer != nil {
            stopSweep()
            return
        }
        sweepPhase = 0
        updateSweepButtonStyle(running: true)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.36, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Smooth triangle/sine sweep: -15° -> 0° -> +15° -> 0° -> -15°
            let angle = sin(self.sweepPhase) * 15.0
            self.sweepPhase += 0.38
            self.arcView.setAngle(angle, pulse: true)
            self.fireCalibratedCue(angleDeg: angle)
        }
        sweepTimer = timer
        timer.fire()
    }

    private func stopSweep() {
        sweepTimer?.invalidate()
        sweepTimer = nil
        updateSweepButtonStyle(running: false)
    }

    private func updateSweepButtonStyle(running: Bool) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = running ? "停止左右扫频" : "自动左右扫频校准"
        cfg.image = UIImage(systemName: running ? "stop.fill" : "waveform.path")
        cfg.imagePadding = 6
        cfg.cornerStyle = .medium
        cfg.baseBackgroundColor = running ? red : UIColor(red: 36/255, green: 118/255, blue: 245/255, alpha: 1)
        sweepButton.configuration = cfg
    }

    // MARK: - Card Helpers

    private func makeCard() -> UIView {
        let v = UIView()
        v.backgroundColor = cardColor
        v.layer.cornerRadius = 14
        v.layer.borderWidth = 1
        v.layer.borderColor = UIColor(white: 1, alpha: 0.08).cgColor
        return v
    }

    private func pinInside(_ child: UIView, in parent: UIView, pad: CGFloat) {
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: pad),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -pad),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: pad),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -pad)
        ])
    }

    private func makeSwitchRow(_ title: String, sw: UISwitch, onChange: @escaping (Bool) -> Void) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 14, weight: .medium)
        lbl.textColor = .white
        lbl.numberOfLines = 0
        sw.addAction(UIAction { _ in onChange(sw.isOn) }, for: .valueChanged)
        row.addArrangedSubview(lbl)
        row.addArrangedSubview(sw)
        return row
    }

    private func makeSliderRow(_ title: String, valueLabel: UILabel, slider: UISlider) -> UIView {
        let v = UIStackView()
        v.axis = .vertical
        v.spacing = 4
        let hdr = UIStackView()
        hdr.axis = .horizontal
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 13.5, weight: .medium)
        lbl.textColor = .white
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        valueLabel.textColor = cyan
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        hdr.addArrangedSubview(lbl)
        hdr.addArrangedSubview(valueLabel)
        v.addArrangedSubview(hdr)
        v.addArrangedSubview(slider)
        return v
    }
}

/// Interactive rear-view spatial radar pad for HelmetAudioCalibrationViewController.
private final class SpatialCalibrationArcView: UIView {
    var onAngleSelected: ((Double, Bool) -> Void)?
    var isDangerStyle: Bool = true { didSet { setNeedsDisplay() } }
    var headYawDeg: Double = 0.0 { didSet { if abs(headYawDeg - oldValue) > 1.2 { setNeedsDisplay() } } }
    private var currentAngleDeg: Double = 0.0
    private var pulseStrength: CGFloat = 0.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 11/255, green: 16/255, blue: 26/255, alpha: 1)
        layer.cornerRadius = 12
        layer.borderWidth = 1
        layer.borderColor = UIColor(white: 1, alpha: 0.10).cgColor
        isMultipleTouchEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setAngle(_ deg: Double, pulse: Bool) {
        currentAngleDeg = max(-16.0, min(16.0, deg))
        if pulse { pulseStrength = 1.0 }
        setNeedsDisplay()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pt = touches.first?.location(in: self) { updateFromPoint(pt, isDrag: false) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pt = touches.first?.location(in: self) { updateFromPoint(pt, isDrag: true) }
    }

    private func updateFromPoint(_ pt: CGPoint, isDrag: Bool) {
        let origin = CGPoint(x: bounds.midX, y: 28)
        let dx = pt.x - origin.x
        let dy = max(24, pt.y - origin.y)
        let visualRad = atan2(dx, dy) // 0 = straight down (rear), negative = left, positive = right
        // Visual sector spans ±48° representing LD2451 ±16°
        let norm = max(-1.0, min(1.0, Double(visualRad) / (48.0 * .pi / 180.0)))
        let deg = norm * 16.0
        setAngle(deg, pulse: true)
        onAngleSelected?(deg, isDrag)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let origin = CGPoint(x: rect.midX, y: 28)
        let maxR = min(rect.height - 44, rect.width * 0.44)
        let halfVis: CGFloat = 48.0 * .pi / 180.0
        let startA = CGFloat.pi * 0.5 - halfVis
        let endA = CGFloat.pi * 0.5 + halfVis

        // Concentric rear-view range arcs
        ctx.setStrokeColor(UIColor(white: 1, alpha: 0.12).cgColor)
        ctx.setLineWidth(1.0)
        for frac in [0.38, 0.68, 1.0] as [CGFloat] {
            let r = maxR * frac
            let p = UIBezierPath(arcCenter: origin, radius: r, startAngle: startA, endAngle: endA, clockwise: true)
            ctx.addPath(p.cgPath)
            ctx.strokePath()
        }

        // Left / Center / Right radial guide lines
        for deg in [-48.0, -24.0, 0.0, 24.0, 48.0] {
            let rad = CGFloat(deg * .pi / 180.0)
            let ex = origin.x + sin(rad) * maxR
            let ey = origin.y + cos(rad) * maxR
            ctx.setStrokeColor(UIColor(white: 1, alpha: deg == 0 ? 0.22 : 0.10).cgColor)
            ctx.move(to: origin)
            ctx.addLine(to: CGPoint(x: ex, y: ey))
            ctx.strokePath()
        }

        // Rider helmet anchor icon at origin
        let riderColor = UIColor(red: 56/255, green: 232/255, blue: 1, alpha: 1)
        ctx.setFillColor(riderColor.withAlphaComponent(0.22).cgColor)
        ctx.fillEllipse(in: CGRect(x: origin.x - 13, y: origin.y - 13, width: 26, height: 26))
        ctx.setFillColor(riderColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: origin.x - 6, y: origin.y - 6, width: 12, height: 12))

        // Active spatial beam & glowing target dot
        let norm = CGFloat(currentAngleDeg / 16.0)
        let visAngle = norm * halfVis
        let targetR = maxR * 0.72
        let tx = origin.x + sin(visAngle) * targetR
        let ty = origin.y + cos(visAngle) * targetR
        let beamColor = isDangerStyle
            ? UIColor(red: 1, green: 66/255, blue: 104/255, alpha: 1)
            : UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 1)

        ctx.setStrokeColor(beamColor.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(2.2)
        ctx.move(to: origin)
        ctx.addLine(to: CGPoint(x: tx, y: ty))
        ctx.strokePath()

        // Outer halo + crisp target orb
        ctx.setFillColor(beamColor.withAlphaComponent(0.28).cgColor)
        ctx.fillEllipse(in: CGRect(x: tx - 18, y: ty - 18, width: 36, height: 36))
        ctx.setFillColor(beamColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: tx - 8, y: ty - 8, width: 16, height: 16))
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: tx - 3, y: ty - 3, width: 6, height: 6))

        // Labels
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: UIColor(white: 1, alpha: 0.65)
        ]
        ("头盔 (车头朝上)" as NSString).draw(at: CGPoint(x: origin.x - 42, y: 4), withAttributes: attrs)
        ("左耳 ←" as NSString).draw(at: CGPoint(x: 14, y: rect.height - 26), withAttributes: attrs)
        ("→ 右耳" as NSString).draw(at: CGPoint(x: rect.width - 54, y: rect.height - 26), withAttributes: attrs)

        let cfg = ProjectionDisplayConfigStore.shared.current
        let expDeg = RadarHelmetAudioEngine.expandedSpatialAngle(rawAngleDeg: currentAngleDeg, config: cfg)
        let d = Int(currentAngleDeg.rounded())
        let e = Int(expDeg.rounded())
        let rawTxt = d < 0 ? "左\(-d)°" : (d > 0 ? "右\(d)°" : "0°")
        let expTxt = e < 0 ? "左后\(-e)°" : (e > 0 ? "右后\(e)°" : "正后0°")
        let readout = "雷达 \(rawTxt) → 3D \(expTxt)"
        let readoutAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .bold),
            .foregroundColor: beamColor
        ]
        let sz = (readout as NSString).size(withAttributes: readoutAttrs)
        (readout as NSString).draw(at: CGPoint(x: rect.midX - sz.width * 0.5, y: rect.height - 27), withAttributes: readoutAttrs)

        // Draw live AirPods head facing nose indicator on rider helmet circle
        let yawRad = CGFloat(-headYawDeg * .pi / 180.0)
        let noseX = origin.x + sin(yawRad) * 14
        let noseY = origin.y - cos(yawRad) * 14
        ctx.setStrokeColor(UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 0.95).cgColor)
        ctx.setLineWidth(2.4)
        ctx.move(to: origin)
        ctx.addLine(to: CGPoint(x: noseX, y: noseY))
        ctx.strokePath()
    }
}
