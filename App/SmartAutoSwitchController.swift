import Foundation

/// Coordinates automatic screen switching between Dynamic Wallpaper, CarPlay, and Fullscreen Radar
/// while always giving manual handlebar / button inputs strict top priority.
///
/// Behaviors (each independently toggleable in Settings):
/// 1. **Radar High-Danger Auto-Switch (`autoSwitchRadarOnDanger`)**:
///    - Confirmed approaching high-danger target (2 consecutive frames, TTC <= 2.2 s or dist <= 18 m & speed >= 15 km/h)
///      automatically switches from Wallpaper/CarPlay → Fullscreen Radar.
///    - Once danger stays clear for 3.0 s, automatically restores the pre-danger screen.
/// 2. **Red-Light Stop / Takeoff Smart Switch (`autoSwitchWallpaperOnStop`)**:
///    - In CarPlay mode, staying at <= 1.0 km/h for >= 3.0 s automatically switches to Dynamic Wallpaper
///      (where the Scheme-A Traffic Light Capsule floats).
///    - Accelerating >= 12 km/h (or Red → Green transition from CarPlay traffic-light detector) automatically
///      returns to CarPlay navigation.
final class SmartAutoSwitchController {
    static let shared = SmartAutoSwitchController()

    private let queue = DispatchQueue(label: "Ninebot_4.3.smartSwitch", qos: .utility)
    private var started = false
    private var radarListenerID: UUID?
    private var telemetryListenerID: UUID?
    private var actionListenerID: UUID?
    private var watchdogTimer: DispatchSourceTimer?

    // Radar danger auto-switch state
    private var dangerConfirmCount: Int = 0
    private var lastDangerSeenAt: TimeInterval = 0
    private var preDangerMode: ProjectionDisplayMode? = nil

    // Stop / Go auto-switch state
    private var stoppedSince: TimeInterval? = nil
    private var autoSwitchedToWallpaperOnStop = false
    private var manualOverrideLockedForCurrentStop = false

    func start() {
        queue.async { [weak self] in
            guard let self, !self.started else { return }
            self.started = true

            self.radarListenerID = RadarStore.shared.addListener { [weak self] snap in
                self?.ingestRadarSnapshot(snap)
            }
            self.telemetryListenerID = NinebotTelemetryStore.shared.addListener { [weak self] snap in
                self?.ingestTelemetrySnapshot(snap)
            }
            self.actionListenerID = ProjectionControlBus.shared.addActionListener { [weak self] _, source in
                guard !source.hasPrefix("auto-"), source != "session-start" else { return }
                self?.queue.async {
                    // Rider always wins: cancel pending auto-reverts immediately on any manual switch.
                    self?.preDangerMode = nil
                    self?.autoSwitchedToWallpaperOnStop = false
                    self?.manualOverrideLockedForCurrentStop = true
                }
            }

            CarPlayTrafficLightDetector.shared.onRedToGreenTransition = { [weak self] in
                RadarHelmetAudioEngine.shared.playGreenLightChime()
                self?.handleRedToGreenTransition()
            }

            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 0.5, repeating: .milliseconds(500))
            t.setEventHandler { [weak self] in
                self?.checkDangerClearTimeout(now: ProcessInfo.processInfo.systemUptime)
            }
            self.watchdogTimer = t
            t.resume()
        }
    }

    func ingestRadarSnapshot(_ snapshot: RadarSnapshot,
                             now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        queue.async { [weak self] in
            self?.evaluateRadar(snapshot, now: now)
        }
    }

    func ingestTelemetrySnapshot(_ snapshot: NinebotTelemetrySnapshot,
                                 now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        queue.async { [weak self] in
            self?.evaluateTelemetry(snapshot, now: now)
        }
    }

    // MARK: - Radar High-Danger Auto-Switch (Disabled in v19 CarPlay-Only Projection)

    private func evaluateRadar(_ snapshot: RadarSnapshot, now: TimeInterval) {
        // v19 streams pure fullscreen CarPlay only; radar display is handled natively by TFT Asuka OS 2.1.
        // Helmet spatial audio continues independently via RadarHelmetAudioEngine.
        dangerConfirmCount = 0
        preDangerMode = nil
    }

    private func checkDangerClearTimeout(now: TimeInterval) {
        preDangerMode = nil
    }

    // MARK: - Stop / Takeoff Smart Switch (Disabled in v19 CarPlay-Only Projection)

    private func evaluateTelemetry(_ telemetry: NinebotTelemetrySnapshot, now: TimeInterval) {
        stoppedSince = nil
        autoSwitchedToWallpaperOnStop = false
        manualOverrideLockedForCurrentStop = false
    }

    private func handleRedToGreenTransition() {
        // No screen mode switch in v19 CarPlay-only mode.
    }
}
