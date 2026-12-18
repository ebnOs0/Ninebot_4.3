import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CoreMotion)
import CoreMotion
#endif

/// True 3D Binaural Spatial Audio Engine tailored for AirPods & Bluetooth Stereo Helmets.
///
/// Acoustic & iOS Engineering Highlights:
/// 1. **Apple `.HRTFHQ` 3D Spatialization (`AVAudioEnvironmentNode`)**:
///    - Positions every approaching vehicle in real 3D rear-hemisphere OpenAL space (`+Z` behind the rider,
///      `-X` left, `+X` right, radius `0.9..4.8 m` mapped from radar distance).
///    - Synthesizes mono 48 kHz sonar cues containing crisp `2–8 kHz` pinna-localization transients & harmonics
///      (pure low sine waves cannot trigger HRTF front/back & exact-angle pinna cues!).
/// 2. **AirPods Head-Tracking (`CMHeadphoneMotionManager`)**:
///    - Reads live AirPods attitude and feeds relative Yaw/Pitch/Roll into `listenerAngularOrientation`,
///      anchoring rear vehicles in scooter coordinates so micro head movements deliver pinpoint 3D accuracy.
/// 3. **Configurable Spatial Angle Expansion (`helmetAngleScale`: 1.0× – 4.5×, default 3.0×)**:
///    - Expands LD2451's narrow `±15°` sector into a wide `±45°..±82°` rear acoustic hemisphere so you
///      clearly distinguish `0°` vs `5°` vs `12°` vs `15°`, not just coarse left/right.
/// 4. **Pure `.mixWithOthers` Long-Duration Stability**:
///    - Mixes cleanly alongside NetEase/QQ/Apple Music & Gaode voice over A2DP stereo without pausing music
///      or entering HFP mono mode, and auto-recovers from interruptions, route changes, and engine resets.
final class RadarHelmetAudioEngine {
    static let shared = RadarHelmetAudioEngine()

    enum SpatialSector: String, Equatable {
        case left = "左后方"
        case center = "正后方"
        case right = "右后方"
    }

    enum TestCue {
        case leftCaution
        case leftDanger
        case centerDanger
        case rightCaution
        case rightDanger
        case greenLight
    }

    struct LiveStatus: Equatable {
        var activeSector: SpatialSector? = nil
        var isDanger: Bool = false
        var activeTTC: Double? = nil
        var lastCueLabel: String = "待命"
        var totalAlertsPlayed: Int = 0
        var headTrackingActive: Bool = false
        var headRelativeYawDeg: Double = 0
        var usingHRTF3D: Bool = false
    }

    private let queue = DispatchQueue(label: "Ninebot_4.3.helmetAudio", qos: .userInitiated)
    private var started = false
    private var radarListenerID: UUID?
    private var observers: [NSObjectProtocol] = []

    // Multi-frame confirmation & directional hysteresis state (accessed strictly on `queue`)
    private var confirmCount: Int = 0
    private var lastConfirmTime: TimeInterval = 0
    private var lockedSector: SpatialSector? = nil
    private var lastAlertTime: TimeInterval = 0
    private var latestStatus = LiveStatus()
    private let statusLock = NSLock()

    #if canImport(AVFoundation)
    private enum CueKey: Hashable {
        case leftCaution
        case leftDanger
        case centerCaution
        case centerDanger
        case rightCaution
        case rightDanger
        case greenLight
    }

    private var engine: AVAudioEngine?
    private var environment: AVAudioEnvironmentNode?
    /// Pool of 3 spatialized mono `AVAudioPlayerNode` voices so rapid danger pulses overlap with natural decay.
    private var spatialVoices: [AVAudioPlayerNode] = []
    private var voiceCursor: Int = 0
    private var monoFormat: AVAudioFormat?
    private var monoBuffers: [CueKey: AVAudioPCMBuffer] = [:]
    private var lastEngineRestartAt: TimeInterval = 0
    #endif

    #if canImport(CoreMotion)
    private let motionManager = CMHeadphoneMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "Ninebot_4.3.airpodsMotion"
        q.maxConcurrentOperationCount = 1
        return q
    }()
    private var referenceAttitude: CMAttitude? = nil
    #endif

    var currentStatus: LiveStatus {
        statusLock.withLock { latestStatus }
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            #if canImport(AVFoundation)
            self.buildMonoBuffersIfNeeded()
            self.registerAudioObservers()
            #endif
            #if canImport(CoreMotion)
            self.startHeadTrackingIfAvailable()
            #endif
            self.radarListenerID = RadarStore.shared.addListener { [weak self] snapshot in
                self?.ingestRadarSnapshot(snapshot)
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.started else { return }
            self.started = false
            if let id = self.radarListenerID {
                RadarStore.shared.removeListener(id)
                self.radarListenerID = nil
            }
            self.observers.forEach(NotificationCenter.default.removeObserver)
            self.observers = []
            #if canImport(CoreMotion)
            if self.motionManager.isDeviceMotionActive {
                self.motionManager.stopDeviceMotionUpdates()
            }
            self.referenceAttitude = nil
            #endif
            #if canImport(AVFoundation)
            self.teardownEngine()
            #endif
        }
    }

    /// Re-zeros AirPods head-tracking reference so your current forward-looking head pose equals 0°.
    func recenterHeadTracking() {
        #if canImport(CoreMotion)
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            if let current = self.motionManager.deviceMotion?.attitude.copy() as? CMAttitude {
                self.referenceAttitude = current
            } else {
                self.referenceAttitude = nil
            }
            self.statusLock.withLock {
                self.latestStatus.headRelativeYawDeg = 0
            }
            #if canImport(AVFoundation)
            self.queue.async {
                self.environment?.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: 0, pitch: 0, roll: 0)
            }
            #endif
        }
        #endif
    }

    /// Feeds either real `N3-RADAR` BLE snapshots or Simulator virtual radar snapshots into the spatial engine.
    func ingestRadarSnapshot(_ snapshot: RadarSnapshot,
                             now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        queue.async { [weak self] in
            self?.processRadarSnapshot(snapshot, now: now)
        }
    }

    /// Plays a gentle warm chime overhead/front-center when wallpaper traffic-light turns Red → Green.
    func playGreenLightChime() {
        let cfg = ProjectionDisplayConfigStore.shared.current
        guard cfg.helmetRadarAudioEnabled, cfg.helmetGreenLightChime else { return }
        queue.async { [weak self] in
            guard let self else { return }
            #if canImport(AVFoundation)
            let pos = AVAudio3DPoint(x: 0, y: 0.45, z: -1.4) // gently in front & slightly above (distinct from rear radar!)
            self.playSpatialCue(.greenLight, at: pos, volumeScale: Float(min(1.0, cfg.clampedHelmetVolume * 0.72)), label: "绿灯放行提示")
            #endif
        }
    }

    /// Plays a calibrated 3D spatial cue at an exact raw rear radar angle (-18°..+18°) and distance (meters),
    /// applying the user's live `helmetAngleScale`, `helmetStereoBalance`, `helmetSwapLR`, and AirPods head-tracking.
    func playCalibratedAzimuth(angleDeg: Double, distanceM: Double = 14.0, isDanger: Bool) {
        let cfg = ProjectionDisplayConfigStore.shared.current
        let vol = Float(cfg.clampedHelmetVolume)
        queue.async { [weak self] in
            guard let self else { return }
            #if canImport(AVFoundation)
            let (cueKey, point, sector, expandedDeg) = self.compute3DPoint(
                rawAngleDeg: angleDeg,
                distanceM: distanceM,
                isDanger: isDanger,
                config: cfg,
                useHysteresis: false
            )
            let rawInt = Int(angleDeg.rounded())
            let expInt = Int(expandedDeg.rounded())
            let rawDir = rawInt < 0 ? "左\(-rawInt)°" : (rawInt > 0 ? "右\(rawInt)°" : "0°")
            let expDir = expInt < 0 ? "左后\(-expInt)°" : (expInt > 0 ? "右后\(expInt)°" : "正后0°")
            let label = "3D空间：雷达\(rawDir) → 音场\(expDir) · \(isDanger ? "高危" : "常规")"
            self.playSpatialCue(cueKey, at: point, volumeScale: isDanger ? vol : vol * 0.85, label: label)
            _ = sector
            #endif
        }
    }

    /// Computes the expanded 3D acoustic angle for UI visualization.
    static func expandedSpatialAngle(rawAngleDeg: Double, config: ProjectionDisplayConfig) -> Double {
        let scaled = rawAngleDeg * config.clampedHelmetAngleScale * config.clampedHelmetWidth
        return max(-82.0, min(82.0, scaled))
    }

    /// Reports active iOS audio route, AirPods head-tracking capability, and `.mixWithOthers` state.
    static func currentAudioRouteSummary() -> (routeName: String, isBluetoothStereo: Bool, isMixing: Bool, headTrackingAvailable: Bool) {
        #if canImport(AVFoundation)
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let name = outputs.first?.portName ?? "系统默认输出"
        let isA2DP = outputs.contains { $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE }
        let isBT = isA2DP || outputs.contains { $0.portType == .bluetoothHFP }
        let isMix = session.categoryOptions.contains(.mixWithOthers)
        let tag = isA2DP ? "\(name) (A2DP 立体声)" : (isBT ? "\(name) (蓝牙)" : name)
        #if canImport(CoreMotion)
        let htAvail = shared.motionManager.isDeviceMotionAvailable
        #else
        let htAvail = false
        #endif
        return (tag, isA2DP, isMix, htAvail)
        #else
        return ("不可用", false, false, false)
        #endif
    }

    func playTestCue(_ cue: TestCue) {
        switch cue {
        case .leftCaution:  playCalibratedAzimuth(angleDeg: -12.0, distanceM: 24.0, isDanger: false)
        case .leftDanger:   playCalibratedAzimuth(angleDeg: -14.0, distanceM: 10.0, isDanger: true)
        case .centerDanger: playCalibratedAzimuth(angleDeg: 0.0, distanceM: 10.0, isDanger: true)
        case .rightCaution: playCalibratedAzimuth(angleDeg: 12.0, distanceM: 24.0, isDanger: false)
        case .rightDanger:  playCalibratedAzimuth(angleDeg: 14.0, distanceM: 10.0, isDanger: true)
        case .greenLight:
            let cfg = ProjectionDisplayConfigStore.shared.current
            queue.async { [weak self] in
                #if canImport(AVFoundation)
                let pos = AVAudio3DPoint(x: 0, y: 0.45, z: -1.4)
                self?.playSpatialCue(.greenLight, at: pos, volumeScale: Float(cfg.clampedHelmetVolume * 0.78), label: "测试：绿灯起步叮咚")
                #endif
            }
        }
    }

    // MARK: - AirPods Head Tracking (CoreMotion)

    #if canImport(CoreMotion)
    private func startHeadTrackingIfAvailable() {
        guard motionManager.isDeviceMotionAvailable else { return }
        guard !motionManager.isDeviceMotionActive else { return }
        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            if self.referenceAttitude == nil {
                self.referenceAttitude = motion.attitude.copy() as? CMAttitude
            }
            let relative = motion.attitude.copy() as? CMAttitude
            if let ref = self.referenceAttitude {
                relative?.multiply(byInverseOf: ref)
            }
            let yawDeg = (relative?.yaw ?? 0) * 180.0 / .pi
            let pitchDeg = (relative?.pitch ?? 0) * 180.0 / .pi
            let rollDeg = (relative?.roll ?? 0) * 180.0 / .pi

            let htEnabled = ProjectionDisplayConfigStore.shared.current.helmetHeadTrackingEnabled
            self.statusLock.withLock {
                self.latestStatus.headTrackingActive = htEnabled
                self.latestStatus.headRelativeYawDeg = yawDeg
            }
            #if canImport(AVFoundation)
            self.queue.async { [weak self] in
                guard let env = self?.environment else { return }
                if htEnabled {
                    env.listenerAngularOrientation = AVAudio3DAngularOrientation(
                        yaw: Float(yawDeg),
                        pitch: Float(max(-35, min(35, pitchDeg))),
                        roll: Float(max(-35, min(35, rollDeg)))
                    )
                } else {
                    env.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: 0, pitch: 0, roll: 0)
                }
            }
            #endif
        }
    }
    #endif

    // MARK: - Core Threat Evaluation & 3D Coordinate Mapping

    private func processRadarSnapshot(_ snapshot: RadarSnapshot, now: TimeInterval) {
        let cfg = ProjectionDisplayConfigStore.shared.current
        guard cfg.helmetRadarAudioEnabled else {
            resetTrackingState()
            return
        }

        let candidates = snapshot.targets.filter { t in
            guard t.approaching, t.distanceM > 0.5, t.distanceM <= 42.0, t.speedKmh >= 8.0 else { return false }
            if !snapshot.isSimulated && t.snr < 18 { return false }
            return true
        }

        guard let primary = candidates.min(by: { a, b in
            let ttcA = a.distanceM / max(1.0, a.speedKmh / 3.6)
            let ttcB = b.distanceM / max(1.0, b.speedKmh / 3.6)
            if abs(ttcA - ttcB) > 0.35 { return ttcA < ttcB }
            return a.distanceM < b.distanceM
        }) else {
            if now - lastConfirmTime > 0.45 { resetTrackingState() }
            return
        }

        let closingMps = max(0.5, primary.speedKmh / 3.6)
        let ttc = primary.distanceM / closingMps
        let isDanger = (ttc <= 2.3) || (primary.distanceM <= 16.0 && primary.speedKmh >= 14.0)
        let isCaution = isDanger || (ttc <= 5.0) || (primary.distanceM <= 34.0 && primary.speedKmh >= 12.0)

        guard isCaution else {
            if now - lastConfirmTime > 0.45 { resetTrackingState() }
            return
        }

        if now - lastConfirmTime <= 0.65 {
            confirmCount = min(confirmCount + 1, 20)
        } else {
            confirmCount = 1
        }
        lastConfirmTime = now
        guard confirmCount >= 2 else { return }

        let effAngle = cfg.radarFlipX ? -primary.angleDeg : primary.angleDeg
        let interval: TimeInterval
        if isDanger {
            let norm = min(1.0, max(0.0, (ttc - 0.8) / 1.5))
            interval = 0.28 + norm * 0.22
        } else {
            let norm = min(1.0, max(0.0, (ttc - 2.3) / 2.7))
            interval = 0.68 + norm * 0.52
        }

        #if canImport(AVFoundation)
        let (key, point, sector, _) = compute3DPoint(
            rawAngleDeg: effAngle,
            distanceM: primary.distanceM,
            isDanger: isDanger,
            config: cfg,
            useHysteresis: true
        )

        statusLock.withLock {
            latestStatus.activeSector = sector
            latestStatus.isDanger = isDanger
            latestStatus.activeTTC = ttc
        }

        guard (now - lastAlertTime) >= interval else { return }
        lastAlertTime = now

        let baseVol = Float(cfg.clampedHelmetVolume)
        let dynamicVol = isDanger ? baseVol : (baseVol * 0.80)
        let label = "\(sector.rawValue)\(isDanger ? "高危" : "来车") · \(Int(primary.distanceM))m · \(String(format: "%.1fs", ttc))"
        playSpatialCue(key, at: point, volumeScale: dynamicVol, label: label)
        #endif
    }

    #if canImport(AVFoundation)
    private func compute3DPoint(rawAngleDeg: Double,
                                distanceM: Double,
                                isDanger: Bool,
                                config: ProjectionDisplayConfig,
                                useHysteresis: Bool) -> (CueKey, AVAudio3DPoint, SpatialSector, Double) {
        let logicalSector: SpatialSector
        if useHysteresis {
            logicalSector = resolveSectorWithHysteresis(angleDeg: rawAngleDeg)
        } else if rawAngleDeg <= -2.5 {
            logicalSector = .left
        } else if rawAngleDeg >= 2.5 {
            logicalSector = .right
        } else {
            logicalSector = .center
        }

        let acousticSector: SpatialSector
        if config.helmetSwapLR {
            switch logicalSector {
            case .left:   acousticSector = .right
            case .right:  acousticSector = .left
            case .center: acousticSector = .center
            }
        } else {
            acousticSector = logicalSector
        }

        let signedRaw = config.helmetSwapLR ? -rawAngleDeg : rawAngleDeg
        // Expand LD2451 ±15° into a wide ±45°..±82° rear hemisphere + user balance trim!
        let expanded = max(-85.0, min(85.0,
            signedRaw * config.clampedHelmetAngleScale * config.clampedHelmetWidth + config.clampedHelmetBalance * 28.0
        ))
        let rad = expanded * .pi / 180.0

        // Map real radar distance (5..42 m) to 3D HRTF sphere radius (0.9..4.6 m) so closer cars feel physically closer!
        let distNorm = min(1.0, max(0.0, (distanceM - 5.0) / 37.0))
        let radius = Float(0.95 + distNorm * 3.65)
        // OpenAL coordinates: listener faces -Z, so +Z is BEHIND the rider, -X is Left, +X is Right!
        let x = Float(sin(rad)) * radius
        let z = Float(cos(rad)) * radius
        let y: Float = isDanger ? 0.05 : -0.18

        let key: CueKey
        switch (acousticSector, isDanger) {
        case (.left, false):   key = .leftCaution
        case (.left, true):    key = .leftDanger
        case (.center, false): key = .centerCaution
        case (.center, true):  key = .centerDanger
        case (.right, false):  key = .rightCaution
        case (.right, true):   key = .rightDanger
        }
        return (key, AVAudio3DPoint(x: x, y: y, z: z), logicalSector, expanded)
    }
    #endif

    private func resolveSectorWithHysteresis(angleDeg: Double) -> SpatialSector {
        let enterSide = 3.2
        let leaveSide = 1.4
        let next: SpatialSector
        switch lockedSector {
        case .left:
            if angleDeg > enterSide { next = .right }
            else if angleDeg > -leaveSide { next = .center }
            else { next = .left }
        case .right:
            if angleDeg < -enterSide { next = .left }
            else if angleDeg < leaveSide { next = .center }
            else { next = .right }
        case .center, .none:
            if angleDeg <= -enterSide { next = .left }
            else if angleDeg >= enterSide { next = .right }
            else { next = .center }
        }
        lockedSector = next
        return next
    }

    private func resetTrackingState() {
        confirmCount = 0
        lockedSector = nil
        statusLock.withLock {
            latestStatus.activeSector = nil
            latestStatus.isDanger = false
            latestStatus.activeTTC = nil
        }
    }

    // MARK: - AVAudioEngine + AVAudioEnvironmentNode (.HRTFHQ) Lifecycle

    #if canImport(AVFoundation)
    private func registerAudioObservers() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async { self?.teardownEngine() }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async {
                    #if canImport(CoreMotion)
                    self?.startHeadTrackingIfAvailable()
                    #endif
                    self?.teardownEngine()
                }
            },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self?.queue.async { self?.teardownEngine() }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async {
                    // Debounced lazy rebuild on next cue avoids rapid restart churn.
                    self?.teardownEngine()
                }
            }
        ]
    }

    private func ensureMixableSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            if session.category != .playback && session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else if session.category == .playback && !session.categoryOptions.contains(.mixWithOthers) {
                try session.setCategory(.playback, mode: session.mode,
                                        options: session.categoryOptions.union(.mixWithOthers))
            }
            try session.setActive(true)
        } catch {
            // Non-fatal: retry cleanly on next cue.
        }
    }

    private func ensureEngineReady() -> Bool {
        if let engine, engine.isRunning, !spatialVoices.isEmpty {
            return true
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastEngineRestartAt >= 0.4 else { return false }
        lastEngineRestartAt = now

        teardownEngine()
        ensureMixableSession()
        buildMonoBuffersIfNeeded()
        guard let monoFmt = monoFormat else { return false }

        let eng = AVAudioEngine()
        let hwFormat = eng.outputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            statusLock.withLock { latestStatus.usingHRTF3D = false }
            return false
        }
        let env = AVAudioEnvironmentNode()
        env.outputType = .headphones
        env.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        env.listenerVectorOrientation = AVAudio3DVectorOrientation(
            forward: AVAudio3DVector(x: 0, y: 0, z: -1),
            up: AVAudio3DVector(x: 0, y: 1, z: 0)
        )
        env.distanceAttenuationParameters.distanceAttenuationModel = .inverse
        env.distanceAttenuationParameters.referenceDistance = 1.0
        env.distanceAttenuationParameters.maximumDistance = 10.0
        env.distanceAttenuationParameters.rolloffFactor = 0.65

        eng.attach(env)
        // Passing `format: nil` lets CoreAudio negotiate a valid hardware mixer format safely across route switches.
        eng.connect(env, to: eng.mainMixerNode, format: nil)

        var voices: [AVAudioPlayerNode] = []
        for _ in 0..<3 {
            let v = AVAudioPlayerNode()
            v.renderingAlgorithm = .HRTFHQ
            v.sourceMode = .spatializeIfMono
            eng.attach(v)
            eng.connect(v, to: env, format: monoFmt)
            voices.append(v)
        }

        eng.prepare()
        do {
            try eng.start()
            self.engine = eng
            self.environment = env
            self.spatialVoices = voices
            self.voiceCursor = 0
            statusLock.withLock { latestStatus.usingHRTF3D = true }
            return true
        } catch {
            statusLock.withLock { latestStatus.usingHRTF3D = false }
            return false
        }
    }

    private func teardownEngine() {
        spatialVoices.forEach { $0.stop() }
        spatialVoices.removeAll()
        engine?.stop()
        engine?.reset()
        engine = nil
        environment = nil
        statusLock.withLock { latestStatus.usingHRTF3D = false }
    }

    private func playSpatialCue(_ key: CueKey, at point: AVAudio3DPoint, volumeScale: Float, label: String) {
        guard ensureEngineReady(),
              let eng = engine, eng.isRunning,
              let buffer = monoBuffers[key],
              !spatialVoices.isEmpty else { return }
        let voice = spatialVoices[voiceCursor % spatialVoices.count]
        voiceCursor = (voiceCursor + 1) % spatialVoices.count
        guard voice.engine === eng, eng.isRunning else { return }

        voice.stop()
        voice.position = point
        voice.volume = max(0.08, min(1.0, volumeScale * 1.15))
        voice.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        guard eng.isRunning else { return }
        voice.play()

        statusLock.withLock {
            latestStatus.lastCueLabel = label
            latestStatus.totalAlertsPlayed += 1
        }
    }

    // MARK: - Broadband-Rich 48 kHz Mono PCM Cue Synthesizer (Optimized for Apple `.HRTFHQ` Pinna Cues)

    private func buildMonoBuffersIfNeeded() {
        guard monoBuffers.isEmpty else { return }
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1) else { return }
        monoFormat = fmt

        // Rich harmonics + subtle crisp 3–7 kHz pinna transient click give Apple `.HRTFHQ` maximum 3D rear localization!
        monoBuffers[.leftCaution]   = makeMonoBuffer(format: fmt, tones: [(587.3, 0.00, 0.072), (784.0, 0.056, 0.082)],
                                                     harmonicRichness: 0.36, clickGain: 0.22, totalSec: 0.16)
        monoBuffers[.leftDanger]    = makeMonoBuffer(format: fmt, tones: [(659.3, 0.00, 0.056), (987.8, 0.070, 0.070)],
                                                     harmonicRichness: 0.48, clickGain: 0.32, totalSec: 0.16)

        monoBuffers[.centerCaution] = makeMonoBuffer(format: fmt, tones: [(659.3, 0.00, 0.092), (987.8, 0.00, 0.092)],
                                                     harmonicRichness: 0.34, clickGain: 0.22, totalSec: 0.13)
        monoBuffers[.centerDanger]  = makeMonoBuffer(format: fmt, tones: [(740.0, 0.00, 0.052), (1108.7, 0.00, 0.052),
                                                                          (740.0, 0.072, 0.062), (1108.7, 0.072, 0.062)],
                                                     harmonicRichness: 0.48, clickGain: 0.32, totalSec: 0.16)

        monoBuffers[.rightCaution]  = makeMonoBuffer(format: fmt, tones: [(784.0, 0.00, 0.072), (1046.5, 0.056, 0.082)],
                                                     harmonicRichness: 0.36, clickGain: 0.22, totalSec: 0.16)
        monoBuffers[.rightDanger]   = makeMonoBuffer(format: fmt, tones: [(880.0, 0.00, 0.056), (1318.5, 0.070, 0.070)],
                                                     harmonicRichness: 0.48, clickGain: 0.32, totalSec: 0.16)

        monoBuffers[.greenLight]    = makeMonoBuffer(format: fmt, tones: [(523.25, 0.00, 0.11), (659.25, 0.09, 0.14), (783.99, 0.17, 0.16)],
                                                     harmonicRichness: 0.16, clickGain: 0.06, totalSec: 0.36)
    }

    private func makeMonoBuffer(format: AVAudioFormat,
                                tones: [(freq: Double, start: Double, dur: Double)],
                                harmonicRichness: Double,
                                clickGain: Double,
                                totalSec: Double) -> AVAudioPCMBuffer? {
        let sr = 48_000.0
        let count = max(1, Int(sr * totalSec))
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let ch = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = AVAudioFrameCount(count)
        for i in 0..<count { ch[i] = 0 }

        var rng: UInt32 = 0x5A17C3E1
        for tone in tones {
            let s0 = max(0, Int(tone.start * sr))
            let len = max(1, Int(tone.dur * sr))
            let s1 = min(count, s0 + len)
            let attack = max(1.0, 0.0035 * sr)
            let release = max(1.0, 0.022 * sr)
            let clickLen = Int(0.007 * sr) // 7 ms crisp high-frequency ping transient for pinna HRTF cues

            for i in s0..<s1 {
                let local = Double(i - s0)
                let rem = Double(s1 - 1 - i)
                let envA = local < attack ? 0.5 * (1.0 - cos(.pi * local / attack)) : 1.0
                let envR = rem < release ? 0.5 * (1.0 - cos(.pi * rem / release)) : 1.0
                let env = envA * envR
                let t = local / sr

                // Fundamental + rich upper harmonics (2x, 3x, 5x, 7x) into the 3–7 kHz HRTF localization band!
                var sample = sin(2.0 * .pi * tone.freq * t)
                sample += harmonicRichness * 0.55 * sin(2.0 * .pi * (tone.freq * 2.0) * t)
                sample += harmonicRichness * 0.38 * sin(2.0 * .pi * (tone.freq * 3.0) * t)
                sample += harmonicRichness * 0.24 * sin(2.0 * .pi * (tone.freq * 5.0) * t)
                sample += harmonicRichness * 0.14 * sin(2.0 * .pi * (tone.freq * 7.0) * t)

                // Short crisp broadband radar ping transient at onset (boosts outer-ear front/back & angle sharpness!)
                if (i - s0) < clickLen && clickGain > 0 {
                    rng = rng &* 1664525 &+ 1013904223
                    let white = (Double(rng >> 8) / Double(1 << 24)) * 2.0 - 1.0
                    let cEnv = exp(-Double(i - s0) / (0.0022 * sr))
                    let carrier = sin(2.0 * .pi * 4600.0 * t)
                    sample += (white * 0.55 + carrier * 0.45) * clickGain * cEnv
                }

                ch[i] += Float(sample * env * 0.36)
            }
        }
        for i in 0..<count {
            ch[i] = Float(tanh(Double(ch[i])))
        }
        return buf
    }
    #endif
}
