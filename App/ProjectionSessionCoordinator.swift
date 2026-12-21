import Foundation
import UIKit
import Combine
import Network

/// App-lifetime headless projection coordinator so Ninebot_4.3 can launch and sustain
/// Ninebot N3 4.3" + CarPlay projection even when cold-launched in the background on a locked iPhone
/// (via `AppIntent` with `openAppWhenRun = false` or CoreBluetooth `bluetooth-central` wake)
/// with NO `UIWindowScene` or `ReceiverViewController` created.
@MainActor
final class ProjectionSessionCoordinator {
    static let shared = ProjectionSessionCoordinator()

    static let ninebotAddressKey = "ninebot43Address"
    static let defaultNinebotAddress = "192.168.100.1"
    // One manual launch only. Never redirect an automated vehicle session.
    var simulatorAddress: String?
    private static let bgTraceKey = "carwithin.lastBackgroundLaunchTrace.v1"

    let receiver = NativeReceiver()
    let sameDevice = SameDeviceProbe()
    let controlBrowser = CarPlayControlBrowser()
    let keepAlive = BackgroundKeepAlive()
    let ninebotVehicle = NinebotVehicleConnection()
    private let wifiMonitor = NWPathMonitor(requiredInterfaceType: .wifi)

    private(set) var identity: AccessoryIdentity?
    private(set) var running = false
    private(set) var waitingForNetwork = false
    private(set) var activeNinebotTarget: String?
    private(set) var activeLocalIP: String?
    private(set) var statusTitle: String = "已就绪"
    private(set) var statusSubtitle: String = ""
    private(set) var logLines: [String] = []
    private(set) var skippedLocalVideo = false

    var onVideoFrame: ((Data, VideoCodec) -> Void)?
    var onStateChanged: (() -> Void)?
    var onNeedsWiFiPrompt: ((String) -> Void)?
    var onErrorAlert: ((String, String) -> Void)?
    var onVideoSurfaceSuspend: (() -> Void)?
    var onVideoSurfaceResume: ((Bool) -> Void)?
    var onVideoSurfaceReset: (() -> Void)?

    private var bootstrapped = false
    private var didScheduleKeychainMigration = false
    private var localStartupID: UUID?
    private var networkStartupTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var cfgListenerID: UUID?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var bgTraceLines: [String] = []

    var savedNinebotAddress: String {
        let raw = (UserDefaults.standard.string(forKey: Self.ninebotAddressKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? Self.defaultNinebotAddress : raw
    }

    var persistedBackgroundTrace: String? {
        UserDefaults.standard.string(forKey: Self.bgTraceKey)
    }

    private init() {}

    func bootstrapIfNeeded(restoreBluetooth: Bool = false) {
        if !bootstrapped {
            bootstrapped = true
            if let prevTrace = persistedBackgroundTrace, !prevTrace.isEmpty {
                logLines.append("--- 上次后台/锁屏启动记录 ---")
                logLines.append(contentsOf: prevTrace.split(separator: "\n").map(String.init))
                logLines.append("---------------------------")
            }
            loadIdentity()
            wireServices()
            RadarHelmetAudioEngine.shared.start()
            SmartAutoSwitchController.shared.start()
            WeatherStatusStore.shared.startIfNeeded()
        }
        if restoreBluetooth || ProjectionDisplayConfigStore.shared.current.autoStartOnVehicleBLEWake {
            ninebotVehicle.ensureCentralRestored()
            ninebotVehicle.syncPassiveAutoWake()
        }
        if UIApplication.shared.applicationState == .active {
            migrateKeychainForLockScreenIfUnlocked()
        }
    }

    private func loadIdentity() {
        do {
            identity = try (try? AccessoryIdentityStore.load()) ?? AccessoryIdentityStore.loadFromBundle()
        } catch {
            log("加载 CarPlay 证书失败：\(error.localizedDescription)")
        }
    }

    /// Silently upgrades saved Wi-Fi Keychain items from `WhenUnlocked` to `AfterFirstUnlockThisDeviceOnly`
    /// the first time the app opens unlocked so future locked-screen automations succeed without unlocking.
    func migrateKeychainForLockScreenIfUnlocked() {
        guard !didScheduleKeychainMigration else { return }
        let ssids = WiFiPresetStore.presets().map(\.ssid)
        guard !ssids.isEmpty else { return }
        didScheduleKeychainMigration = true
        DispatchQueue.global(qos: .utility).async {
            WiFiCredentials.migrateToAfterFirstUnlockIfNeeded(for: ssids)
        }
    }

    private func wireServices() {
        receiver.onLog = { [weak self] in self?.log($0) }
        receiver.onControlConnected = { [weak self] in
            guard let self else { return }
            self.sameDevice.didConnectControl()
            self.statusSubtitle = "CarPlay 控制已连接，等待画面…"
            self.recordBGStage("5.CarPlay控制已连")
            self.onStateChanged?()
        }
        receiver.onNinebotState = { [weak self] msg in
            guard let self else { return }
            if self.ninebotVehicle.staleKeyVehicleID != nil || self.ninebotVehicle.phase == .failed {
                self.statusSubtitle = "蓝牙异常：\(self.ninebotVehicle.status)｜\(msg)"
            } else {
                self.statusSubtitle = msg
            }
            self.onStateChanged?()
        }
        receiver.onFailure = { [weak self] in
            self?.stop(manualCooldown: false)
        }
        receiver.onRemoteCarPlayControl = { [weak self] control, keyIdx in
            self?.log("已执行车机按键反控 CarPlay：key=\(keyIdx) → \(control.title)")
        }
        receiver.onVideo = { [weak self] data, codec in
            guard let self, self.running else { return }
            guard UIApplication.shared.applicationState == .active else { return }
            self.onVideoFrame?(data, codec)
        }

        sameDevice.onLog = { [weak self] in self?.log($0) }
        sameDevice.onStage = { [weak self] stage in
            DispatchQueue.main.async {
                guard let self, self.running else { return }
                self.statusSubtitle = stage
                self.onStateChanged?()
            }
        }
        sameDevice.onFinished = { [weak self] reason in
            DispatchQueue.main.async {
                guard let self else { return }
                self.log("iAP2 结束：\(reason)")
                self.recordBGStage("5.iAP2结束:\(reason)")
                if self.running {
                    self.statusSubtitle = reason
                    self.onStateChanged?()
                }
            }
        }
        controlBrowser.onLog = { [weak self] in self?.log($0) }

        ninebotVehicle.onLog = { [weak self] in self?.log($0) }
        ninebotVehicle.telemetryStore = NinebotTelemetryStore.shared
        ninebotVehicle.onVehicleAutoWake = { [weak self] in
            self?.startFromBluetoothWake()
        }
        keepAlive.onLog = { [weak self] in self?.log($0) }

        ninebotVehicle.$garage.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.ninebotVehicle.syncPassiveAutoWake()
            self?.onStateChanged?()
        }.store(in: &cancellables)

        ninebotVehicle.$status.receive(on: DispatchQueue.main).sink { [weak self] msg in
            guard let self, self.running || self.waitingForNetwork else { return }
            self.statusSubtitle = msg
            self.onStateChanged?()
        }.store(in: &cancellables)

        cfgListenerID = ProjectionDisplayConfigStore.shared.addListener { [weak self] _ in
            DispatchQueue.main.async {
                self?.ninebotVehicle.syncPassiveAutoWake()
                self?.onStateChanged?()
            }
        }

        registerLifecycleObservers()

        wifiMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            DispatchQueue.main.async {
                self?.handleWiFiPathUpdated()
            }
        }
        wifiMonitor.start(queue: DispatchQueue(label: "Ninebot_4.3.wifi"))
    }

    private func registerLifecycleObservers() {
        let nc = NotificationCenter.default
        lifecycleObservers = [
            nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.running || self.waitingForNetwork {
                        if !self.keepAlive.isRunning { _ = self.keepAlive.start() }
                        if self.activeNinebotTarget != nil {
                            self.receiver.setLocalVideoEnabled(false)
                            self.skippedLocalVideo = true
                            self.onVideoSurfaceSuspend?()
                        }
                    }
                }
            },
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.running || self.waitingForNetwork {
                        if !self.keepAlive.isRunning, self.keepAlive.start() {
                            self.log("进入后台时已补启后台音频保持")
                        }
                        if self.keepAlive.isRunning {
                            self.log("App 已进入后台，CarPlay 与九号 N3 投屏继续运行")
                        }
                    } else {
                        self.ninebotVehicle.syncPassiveAutoWake()
                    }
                }
            },
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.migrateKeychainForLockScreenIfUnlocked()
                    self.receiver.setLocalVideoEnabled(true)
                    if self.running {
                        UIApplication.shared.isIdleTimerDisabled = true
                        self.onVideoSurfaceResume?(self.skippedLocalVideo)
                        self.skippedLocalVideo = false
                        if !self.keepAlive.isRunning { _ = self.keepAlive.start() }
                    } else if !self.waitingForNetwork {
                        self.ninebotVehicle.syncPassiveAutoWake()
                    }
                    self.onStateChanged?()
                }
            }
        ]
    }

    // MARK: - Lock-Screen & Background Auto-Start Entry Points

    /// Invoked directly by `StartCarWithinIntent` (`openAppWhenRun = false`) on a locked or unlocked iPhone.
    /// Runs completely headlessly (no `UIWindowScene` required) and holds briefly so audio keep-alive,
    /// BLE wake, and iAP2/RTSP listener initialize cleanly before the AppIntent returns.
    func startFromBackgroundIntent() async -> String {
        bootstrapIfNeeded(restoreBluetooth: false)
        beginBGTrace(source: "AppIntent(lockScreen=\(UIApplication.shared.applicationState != .active))")

        if running {
            recordBGStage("已在运行中")
            return "Ninebot_4.3 投屏已在运行中"
        }
        if waitingForNetwork {
            if !keepAlive.isRunning { _ = keepAlive.start() }
            recordBGStage("等待九号Wi-Fi中(keepAlive=\(keepAlive.isRunning))")
            return "正在等待九号仪表 Wi-Fi 连接"
        }

        let started = startNinebot43Projection(allowUIAlert: false, source: "app-intent")
        guard started else {
            return statusSubtitle.isEmpty ? "启动失败，请打开 Ninebot_4.3 查看运行日志" : statusSubtitle
        }

        // Hold the AppIntent execution assertion briefly while BackgroundKeepAlive + BLE + RTSP settle.
        for delayNs in [UInt64(450_000_000), UInt64(950_000_000)] {
            try? await Task.sleep(nanoseconds: delayNs)
            if (running || waitingForNetwork) && !keepAlive.isRunning {
                let ok = keepAlive.start()
                recordBGStage("1b.KeepAlive重试=\(ok)")
            }
        }
        recordBGStage("intent返回:running=\(running),waitWiFi=\(waitingForNetwork),keepAlive=\(keepAlive.isRunning),ip=\(activeLocalIP ?? "nil")")
        return running ? "Ninebot_4.3 已在后台启动九号 N3 投屏" : "已通过蓝牙唤醒九号仪表，等待连接仪表 Wi-Fi"
    }

    func stopFromBackgroundIntent() {
        bootstrapIfNeeded(restoreBluetooth: false)
        stop(manualCooldown: true)
    }

    private func startFromBluetoothWake() {
        guard !running && !waitingForNetwork else { return }
        beginBGTrace(source: "BLE-AutoWake(state=\(UIApplication.shared.applicationState.rawValue))")
        _ = startNinebot43Projection(allowUIAlert: false, source: "ble-auto-wake")
    }

    // MARK: - Projection Control

    func toggleProjection(allowUIAlert: Bool = true) {
        if running || waitingForNetwork {
            stop(manualCooldown: true)
            return
        }
        _ = startNinebot43Projection(allowUIAlert: allowUIAlert, source: "manual")
    }

    private func loadActiveWiFiCredentials(allowUIAlert: Bool) -> (ssid: String, password: String, channel: UInt8)? {
        guard let preset = WiFiPresetStore.selected(), !preset.ssid.isEmpty else {
            let msg = "启动 CarPlay 必须填写当前连接的 Wi-Fi 名称与密码（九号仪表 Wi-Fi 或家中 Wi-Fi）。"
            statusSubtitle = msg
            recordBGStage("2.WiFi未配置")
            if allowUIAlert { onNeedsWiFiPrompt?(msg) }
            onStateChanged?()
            return nil
        }
        if preset.isOpen {
            recordBGStage("2.WiFi开放网络:\(preset.ssid)")
            return (preset.ssid, "", preset.channel)
        }
        do {
            let pwd = try WiFiCredentials.password(for: preset.ssid) ?? ""
            if pwd.isEmpty {
                let msg = "Wi-Fi「\(preset.ssid)」尚未填写密码（若为无密码开放网络请留空保存）。"
                statusSubtitle = msg
                recordBGStage("2.WiFi密码为空:\(preset.ssid)")
                if allowUIAlert { onNeedsWiFiPrompt?(msg) }
                onStateChanged?()
                return nil
            }
            recordBGStage("2.WiFi凭据就绪:\(preset.ssid)")
            return (preset.ssid, pwd, preset.channel)
        } catch {
            let nsErr = error as NSError
            let msg = nsErr.code == Int(errSecInteractionNotAllowed)
                ? "Wi-Fi 密码仍受旧锁屏权限保护（-25308），请解锁打开一次 Ninebot_4.3 完成自动迁移。"
                : "读取 Wi-Fi Keychain 失败（\(nsErr.code)）：\(error.localizedDescription)"
            log(msg)
            statusSubtitle = msg
            recordBGStage("2.Keychain失败:\(nsErr.code)")
            if allowUIAlert { onNeedsWiFiPrompt?(msg) }
            onStateChanged?()
            return nil
        }
    }

    @discardableResult
    func startNinebot43Projection(allowUIAlert: Bool = true, source: String = "manual") -> Bool {
        bootstrapIfNeeded(restoreBluetooth: false)
        guard let identity else {
            let msg = "当前安装包未内置 CarPlay MFi 身份证书，且本机 Keychain 中也未导入证书。请安装带内置证书的 full 版本，或通过「文件 → Ninebot_4.3 → IdentityImport」导入证书后再试。"
            statusTitle = "缺少 CarPlay 身份证书"
            statusSubtitle = msg
            log("无法启动投屏：缺少 CarPlay 身份证书")
            recordBGStage("0.缺少MFi证书")
            if allowUIAlert { onErrorAlert?("缺少 CarPlay 身份证书", msg) }
            onStateChanged?()
            return false
        }
        guard let wifi = loadActiveWiFiCredentials(allowUIAlert: allowUIAlert) else { return false }

        // Start BackgroundKeepAlive IMMEDIATELY — even before Wi-Fi connects!
        // Prevents iOS from suspending a lock-screen background launch while BLE wakes the N3 Wi-Fi AP.
        let keepAliveOK = keepAlive.start()
        recordBGStage("1.KeepAlive=\(keepAliveOK)(src=\(source))")

        let simulation = source == "manual" ? simulatorAddress : nil
        let targetIP = simulation ?? savedNinebotAddress
        if simulation != nil { simulatorAddress = nil }
        if let localIP = ReceiverConfiguration.wifiIPv4Address() {
            recordBGStage("4.WiFiIP=\(localIP)")
            launchSession(localIP: localIP, targetIP: targetIP, wifi: wifi, identity: identity)
            return true
        } else {
            waitingForNetwork = true
            activeNinebotTarget = targetIP
            activeLocalIP = nil
            statusTitle = "等待仪表 Wi-Fi…"
            statusSubtitle = "正在蓝牙唤醒九号车辆，等待自动加入「\(wifi.ssid)」"
            recordBGStage("3.BLE唤醒+等待WiFi(\(wifi.ssid))")
            onStateChanged?()
            ninebotVehicle.startProjection()
            networkStartupTask?.cancel()
            networkStartupTask = Task { [weak self] in
                for _ in 0..<90 {
                    if Task.isCancelled { return }
                    if let ip = ReceiverConfiguration.wifiIPv4Address() {
                        await MainActor.run {
                            guard let self, self.waitingForNetwork else { return }
                            self.waitingForNetwork = false
                            self.recordBGStage("4.WiFi已连IP=\(ip)")
                            self.launchSession(localIP: ip, targetIP: targetIP, wifi: wifi, identity: identity)
                        }
                        return
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                await MainActor.run {
                    guard let self, self.waitingForNetwork else { return }
                    self.recordBGStage("4.等待WiFi超时90s")
                    self.stop(manualCooldown: false)
                    self.statusSubtitle = "等待仪表 Wi-Fi 超时，请检查车辆通电与 Wi-Fi 自动加入"
                    self.onStateChanged?()
                }
            }
            return true
        }
    }

    @discardableResult
    func toggleLocalCarPlayOnly(allowUIAlert: Bool = true) -> (ok: Bool, errorMessage: String?) {
        bootstrapIfNeeded(restoreBluetooth: false)
        if running || waitingForNetwork {
            stop(manualCooldown: true)
            return (true, nil)
        }
        guard let identity else {
            statusTitle = "缺少 CarPlay 身份证书"
            onStateChanged?()
            return (false, "缺少 CarPlay 身份证书")
        }
        guard let wifi = loadActiveWiFiCredentials(allowUIAlert: allowUIAlert) else {
            return (false, nil)
        }
        guard let localIP = ReceiverConfiguration.wifiIPv4Address() else {
            return (false, "请先让 iPhone 连上「\(wifi.ssid)」或任意局域网 Wi-Fi，再启动本机 CarPlay。")
        }
        launchSession(localIP: localIP, targetIP: nil, wifi: wifi, identity: identity)
        return (true, nil)
    }

    private func handleWiFiPathUpdated() {
        guard let newIP = ReceiverConfiguration.wifiIPv4Address() else { return }
        if waitingForNetwork, let targetIP = activeNinebotTarget, let identity,
           let wifi = loadActiveWiFiCredentials(allowUIAlert: false) {
            waitingForNetwork = false
            networkStartupTask?.cancel()
            networkStartupTask = nil
            recordBGStage("4.PathMonitor检测到WiFi=\(newIP)")
            launchSession(localIP: newIP, targetIP: targetIP, wifi: wifi, identity: identity)
            return
        }
        // If already running on a non-Ninebot Wi-Fi (e.g. home Wi-Fi 192.168.1.x) and the iPhone just
        // auto-joined the Ninebot hotspot (192.168.100.x matching targetIP subnet), seamlessly re-bind!
        if running, let previousTarget = activeNinebotTarget, let currentIP = activeLocalIP, currentIP != newIP,
           case let targetIP = InstrumentRoute.target(configured: previousTarget, local: newIP),
           Self.sameSlash24(newIP, targetIP), !Self.sameSlash24(currentIP, targetIP),
           let identity, let wifi = loadActiveWiFiCredentials(allowUIAlert: false) {
            log("检测到 Wi-Fi 已切换到九号仪表网段（\(currentIP) → \(newIP)），自动重绑投屏会话")
            recordBGStage("4b.切网重绑:\(currentIP)->\(newIP)")
            rebindSessionForNewWiFi(localIP: newIP, targetIP: targetIP, wifi: wifi, identity: identity)
        }
    }

    private static func sameSlash24(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: ".")
        let pb = b.split(separator: ".")
        return pa.count == 4 && pb.count == 4 && pa[0] == pb[0] && pa[1] == pb[1] && pa[2] == pb[2]
    }

    private func rebindSessionForNewWiFi(localIP: String,
                                         targetIP: String,
                                         wifi: (ssid: String, password: String, channel: UInt8),
                                         identity: AccessoryIdentity) {
        receiver.onListening = nil
        sameDevice.stop()
        controlBrowser.stop()
        receiver.stop()
        launchSession(localIP: localIP, targetIP: targetIP, wifi: wifi, identity: identity)
    }

    private func launchSession(localIP: String,
                               targetIP configuredTarget: String?,
                               wifi: (ssid: String, password: String, channel: UInt8),
                               identity: AccessoryIdentity) {
        let targetIP = configuredTarget.map { InstrumentRoute.target(configured: $0, local: localIP) }
        let dim = ProjectionDisplayConfigStore.shared.current.carPlayDisplaySize(
            outputWidth: NinebotOutput.fourThreeFormat.width,
            outputHeight: NinebotOutput.fourThreeFormat.height
        )
        let config = ReceiverConfiguration(
            name: "Ninebot_4.3",
            address: localIP,
            ssid: wifi.ssid,
            password: wifi.password,
            width: dim.0,
            height: dim.1,
            maxFPS: 60,
            videoCodec: .h264,
            wifiChannel: wifi.channel,
            audioEnabled: false,
            deviceID: ReceiverConfiguration.persistentDeviceID(),
            ninebotAddress: targetIP
        )
        do {
            try config.validate(requiresLocalAddress: true, requiresWiFiCredentials: true)
        } catch {
            statusSubtitle = error.localizedDescription
            log("无法启动 CarPlay：\(error.localizedDescription)")
            recordBGStage("4.配置校验失败:\(error.localizedDescription)")
            stop(manualCooldown: false)
            return
        }
        if !keepAlive.isRunning {
            _ = keepAlive.start()
        }
        let isForeground = UIApplication.shared.applicationState == .active
        running = true
        activeNinebotTarget = targetIP
        activeLocalIP = localIP
        skippedLocalVideo = !isForeground
        receiver.setLocalVideoEnabled(isForeground)
        if let targetIP {
            statusTitle = "正在连接九号仪表…"
            statusSubtitle = "\(wifi.ssid) · \(localIP) → \(targetIP):5012"
        } else {
            statusTitle = "正在拉起本机 CarPlay…"
            statusSubtitle = "Wi-Fi：\(wifi.ssid) (\(localIP))"
        }
        if isForeground {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        onStateChanged?()

        let startupID = UUID()
        localStartupID = startupID
        receiver.onListening = { [weak self] port in
            guard let self, self.running, self.localStartupID == startupID else { return }
            var live = config; live.port = port
            self.recordBGStage("5.RTSP:\(port)->发起iAP2")
            self.controlBrowser.start()
            self.sameDevice.start(configuration: live, identity: identity)
        }
        receiver.start(configuration: config, identity: identity)
        if targetIP != nil {
            ninebotVehicle.startProjection()
        }
    }

    func stop(manualCooldown: Bool = true) {
        networkStartupTask?.cancel()
        networkStartupTask = nil
        waitingForNetwork = false
        running = false
        activeNinebotTarget = nil
        activeLocalIP = nil
        skippedLocalVideo = false
        localStartupID = nil
        receiver.onListening = nil
        receiver.setLocalVideoEnabled(true)
        sameDevice.stop()
        controlBrowser.stop()
        receiver.stop()
        ninebotVehicle.stopProjection()
        keepAlive.stop()
        onVideoSurfaceReset?()
        if UIApplication.shared.applicationState == .active {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        statusTitle = "已就绪"
        if manualCooldown {
            ninebotVehicle.syncPassiveAutoWake(cooldownSeconds: 45)
        } else {
            // Back off after automatic/failure stops so standing near the scooter cannot spin
            // in an immediate BLE didConnect -> fail -> reconnect loop on the main thread.
            ninebotVehicle.syncPassiveAutoWake(cooldownSeconds: 20)
        }
        onStateChanged?()
    }

    func handleShortcut(_ command: ShortcutCommand, allowUIAlert: Bool = false) {
        switch command {
        case .start:
            if !running && !waitingForNetwork {
                _ = startNinebot43Projection(allowUIAlert: allowUIAlert, source: "shortcut")
            }
        case .stop:
            if running || waitingForNetwork { stop(manualCooldown: true) }
        case .toggle:
            toggleProjection(allowUIAlert: allowUIAlert)
        case .switchscreen, .nextwallpaper, .capture:
            break
        }
    }

    func log(_ msg: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.logLines.append(msg)
            if self.logLines.count > 200 { self.logLines.removeFirst(self.logLines.count - 200) }
        }
    }

    private func beginBGTrace(source: String) {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm:ss"
        let header = "[\(df.string(from: Date()))] \(source)"
        bgTraceLines = [header]
        persistBGTrace()
        log("后台启动：\(header)")
    }

    private func recordBGStage(_ stage: String) {
        guard !bgTraceLines.isEmpty else { return }
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let line = "[\(df.string(from: Date()))] \(stage)"
        bgTraceLines.append(line)
        if bgTraceLines.count > 24 { bgTraceLines.removeFirst(bgTraceLines.count - 24) }
        persistBGTrace()
    }

    private func persistBGTrace() {
        UserDefaults.standard.set(bgTraceLines.joined(separator: "\n"), forKey: Self.bgTraceKey)
    }
}
