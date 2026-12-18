import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// High-level actions dispatched by any vehicle control input (BLE handlebar events,
/// manual controls, smart auto-switch controller, or Siri Shortcuts).
enum ProjectionControlAction: Equatable {
    /// Primary 3-way cycling action: Dynamic Wallpaper -> CarPlay -> Fullscreen Radar -> Wallpaper.
    case toggleWallpaperCarPlay
    /// Cycle through Wallpaper -> CarPlay -> Radar.
    case cycleMode
    case showWallpaper
    case showCarPlay
    case showRadar
    case toggleCalibrationRuler
    case custom(String)

    var description: String {
        switch self {
        case .toggleWallpaperCarPlay: return "切换壁纸/CarPlay"
        case .cycleMode: return "循环切换画面"
        case .showWallpaper: return "显示动态壁纸"
        case .showCarPlay: return "显示 CarPlay"
        case .showRadar: return "显示雷达画面"
        case .toggleCalibrationRuler: return "切换校准标尺"
        case .custom(let tag): return "自定义(\(tag))"
        }
    }
}

/// Extension interface for vehicle controllers (BLE handlebar keys, external HID remotes).
protocol ProjectionControlSource: AnyObject {
    var sourceID: String { get }
    func start(emittingTo bus: ProjectionControlBus)
    func stop()
}

/// Centralized, thread-safe control bus decoupling physical vehicle inputs from projection display state.
final class ProjectionControlBus {
    static let shared = ProjectionControlBus()

    struct State: Equatable {
        var mode: ProjectionDisplayMode
        var lastToast: String?
        var toastExpiresAt: TimeInterval = 0
        var lastSource: String = "system"
    }

    private let lock = NSLock()
    private var state: State
    private var modeListeners: [UUID: (State) -> Void] = [:]
    private var actionListeners: [UUID: (ProjectionControlAction, String) -> Void] = [:]
    private var sources: [String: ProjectionControlSource] = [:]
    var onLog: ((String) -> Void)?
    var isRadarAvailable: () -> Bool = { false }

    init() {
        self.state = State(mode: .carPlay)
    }

    var currentState: State {
        lock.withLock { state }
    }

    var currentMode: ProjectionDisplayMode {
        lock.withLock { state.mode }
    }

    func register(source: ProjectionControlSource) {
        lock.withLock { sources[source.sourceID] = source }
        source.start(emittingTo: self)
        onLog?("已注册控制源：\(source.sourceID)")
    }

    func unregister(sourceID: String) {
        let removed = lock.withLock { sources.removeValue(forKey: sourceID) }
        removed?.stop()
    }

    @discardableResult
    func addStateListener(_ handler: @escaping (State) -> Void) -> UUID {
        let id = UUID()
        let snapshot: State = lock.withLock {
            modeListeners[id] = handler
            return state
        }
        handler(snapshot)
        return id
    }

    func removeStateListener(_ id: UUID) {
        lock.withLock { _ = modeListeners.removeValue(forKey: id) }
    }

    @discardableResult
    func addActionListener(_ handler: @escaping (ProjectionControlAction, String) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { actionListeners[id] = handler }
        return id
    }

    func removeActionListener(_ id: UUID) {
        lock.withLock { _ = actionListeners.removeValue(forKey: id) }
    }

    /// Resets display mode to pure fullscreen CarPlay when a new projection session begins.
    func resetForNewProjection() {
        emit(.showCarPlay, source: "session-start", showToast: false)
    }

    func emit(_ action: ProjectionControlAction, source: String, showToast: Bool = true,
              now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let (updatedState, stateHandlers, actHandlers): (State, [(State) -> Void], [(ProjectionControlAction, String) -> Void]) = lock.withLock {
            switch action {
            case .toggleWallpaperCarPlay, .cycleMode:
                // Equal-level 3-way screen cycle: Dynamic Wallpaper -> CarPlay -> Fullscreen Radar -> Wallpaper.
                switch state.mode {
                case .wallpaper: state.mode = .carPlay
                case .carPlay: state.mode = .radar
                case .radar: state.mode = .wallpaper
                }
            case .showWallpaper:
                state.mode = .wallpaper
            case .showCarPlay:
                state.mode = .carPlay
            case .showRadar:
                state.mode = .radar
            case .toggleCalibrationRuler:
                ProjectionDisplayConfigStore.shared.update { $0.showCalibrationRuler.toggle() }
            case .custom:
                break
            }
            state.lastSource = source
            if showToast {
                switch action {
                case .toggleWallpaperCarPlay, .cycleMode, .showWallpaper, .showCarPlay, .showRadar:
                    state.lastToast = "切换至 \(state.mode.displayName)"
                    state.toastExpiresAt = now + 1.8
                case .toggleCalibrationRuler:
                    let on = ProjectionDisplayConfigStore.shared.current.showCalibrationRuler
                    state.lastToast = on ? "校准标尺：开" : "校准标尺：关"
                    state.toastExpiresAt = now + 1.8
                case .custom(let tag):
                    state.lastToast = tag
                    state.toastExpiresAt = now + 1.8
                }
            }
            return (state, Array(modeListeners.values), Array(actionListeners.values))
        }
        onLog?("控制事件 [\(source)]：\(action.description) → 当前模式：\(updatedState.mode.displayName)")
        for h in actHandlers { h(action, source) }
        for h in stateHandlers { h(updatedState) }
    }
}
