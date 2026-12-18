import Foundation
import CoreGraphics

/// Projection display mode rendered onto the Ninebot instrument.
enum ProjectionDisplayMode: String, CaseIterable {
    case wallpaper
    case carPlay
    case radar

    var displayName: String {
        switch self {
        case .wallpaper: return "动态壁纸"
        case .carPlay: return "CarPlay"
        case .radar: return "雷达画面"
        }
    }
}

/// Built-in dynamic wallpaper themes bundled in the app.
enum WallpaperTheme: String, CaseIterable {
    case asuka
    case zeroTwo
    case rei

    var displayName: String {
        switch self {
        case .asuka:   return "EVA 明日香（动态视频）"
        case .zeroTwo: return "零二 02 水下（动态视频）"
        case .rei:     return "深海绫波丽（插画）"
        }
    }

    var next: WallpaperTheme {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .asuka }
        return all[(idx + 1) % all.count]
    }
}

/// Persistent configuration for Ninebot 4.3" HUD avoidance (calibrated on real N3 4.3" instrument),
/// protruding left semicircle (`D` gear badge) cutout, AVRCP capture, target FPS (up to 60), and JPEG quality.
struct ProjectionDisplayConfig: Equatable {
    /// Top status bar inset (v19 default: 0 px for pure fullscreen 480×272 CarPlay on Asuka OS 2.1).
    var topInset: Int = 0
    /// Optional legacy stock-firmware top-right speed box width (unused when avoidRightHUDInCarPlay == false).
    var hudWidth: Int = 118
    /// Optional legacy stock-firmware top-right speed box height.
    var hudHeight: Int = 120
    /// Optional legacy stock-firmware semicircle radius.
    var hudNotchRadius: Int = 16
    /// Pure fullscreen 480×272 CarPlay by default (set true only if running unpatched stock TFT UI).
    var avoidRightHUDInCarPlay: Bool = false
    /// Claim iOS Now Playing audio focus (disabled by default; handlebar keys use zero-latency RTCP APP).
    var claimAVRCPControl: Bool = false
    /// Optional alignment overlay (off in release by default).
    var showCalibrationRuler: Bool = false
    /// Legacy wallpaper FPS field (retained for backward-compatible persistence; unused in v19 CarPlay-only mode).
    var wallpaperFPS: Int = 20
    /// Target FPS for 4.3" fullscreen 480×272 CarPlay JPEG streaming.
    var carPlayFPS: Int = 20
    /// JPEG compression quality for 4.3" output (0.65 / 0.75 / 0.80 / 0.90 / 1.0 = uncompressed).
    var jpegQuality: Double = 0.80
    /// Disabled in v19: Ninebot_4.3 always streams pure fullscreen CarPlay (no wallpaper/radar projection).
    var startWithWallpaper: Bool = false
    /// Optional horizontal image composition offset for custom wallpapers (-140...140 px).
    var wallpaperOffsetX: Int = 0
    /// Optional path to a user-imported custom wallpaper image in Documents.
    var customWallpaperPath: String? = nil
    /// Selected built-in wallpaper theme (default: animated Asuka video wallpaper).
    var wallpaperTheme: WallpaperTheme = .asuka
    /// Expand LD2451 ±15° sector horizontally (×2.4 -> ±36°) for better left/right legibility.
    var radarExpandFOV: Bool = true
    /// Mirror radar left/right azimuth to match physical mounting orientation.
    var radarFlipX: Bool = false
    /// Enable spatial stereo helmet Bluetooth radar directional audio cues (pure `.mixWithOthers`).
    var helmetRadarAudioEnabled: Bool = true
    /// Helmet radar directional audio gain (0.20 ... 1.00).
    var helmetRadarVolume: Double = 0.85
    /// Stereo center balance trim (-0.35 ... +0.35) to compensate asymmetric helmet speaker placement.
    var helmetStereoBalance: Double = 0.0
    /// Stereo separation width multiplier (0.50 ... 1.50) controlling how strongly left/right cues pan.
    var helmetStereoWidth: Double = 1.0
    /// 3D spatial azimuth expansion scale for AirPods HRTF (1.0× ... 4.5×, default 3.0× so LD2451 ±15° spans ±45°..±75°).
    var helmetAngleScale: Double = 3.0
    /// Use AirPods `CMHeadphoneMotionManager` head-tracking to anchor rear threats in real-world scooter space.
    var helmetHeadTrackingEnabled: Bool = true
    /// Swap left/right stereo channels if helmet speakers were mounted reversed inside cheek pads.
    var helmetSwapLR: Bool = false
    /// Play a gentle warm chime in the helmet when wallpaper traffic-light turns Red → Green.
    var helmetGreenLightChime: Bool = true
    /// Disabled in v19: radar video is rendered natively by Asuka OS 2.1 on the TFT, not projected from iPhone.
    var autoSwitchRadarOnDanger: Bool = false
    /// Disabled in v19: wallpaper video is rendered natively by Asuka OS 2.1 on the TFT, not projected from iPhone.
    var autoSwitchWallpaperOnStop: Bool = false
    /// Disabled in v19: no wallpaper projection from iPhone.
    var trafficLightOverlayEnabled: Bool = false
    /// Optional traffic-light capture logger (off by default in pure fullscreen CarPlay mode).
    var trafficLightCaptureLogEnabled: Bool = false
    /// Arm passive CoreBluetooth pending connection (`bluetooth-central` state restoration) so powering on
    /// the paired Ninebot N3 wakes Ninebot_4.3 in the background without unlocking the iPhone.
    var autoStartOnVehicleBLEWake: Bool = false

    var clampedHelmetVolume: Double { min(1.0, max(0.20, helmetRadarVolume)) }
    var clampedHelmetBalance: Double { min(0.35, max(-0.35, helmetStereoBalance)) }
    var clampedHelmetWidth: Double { min(1.50, max(0.50, helmetStereoWidth)) }
    var clampedHelmetAngleScale: Double { min(4.5, max(1.0, helmetAngleScale)) }

    static let allowedFPSOptions: [Int] = [10, 15, 20, 25, 30, 45, 60]
    static let allowedQualityOptions: [Double] = [0.65, 0.75, 0.80, 0.90, 1.0]

    func targetFPS(for mode: ProjectionDisplayMode) -> Int {
        let raw = (mode == .carPlay) ? carPlayFPS : wallpaperFPS
        return min(60, max(10, raw))
    }

    var clampedJPEGQuality: Double { min(1.0, max(0.45, jpegQuality)) }
    var clampedTopInset: Int { min(64, max(0, topInset)) }
    var clampedHUDWidth: Int { min(180, max(0, hudWidth)) }
    var clampedHUDHeight: Int { min(180, max(0, hudHeight)) }
    var clampedHUDNotchRadius: Int { min(36, max(0, hudNotchRadius)) }

    /// Total horizontal clearance needed on the right to clear BOTH the rectangular speed box
    /// and its protruding left semicircle (`D` gear badge).
    var effectiveRightInset: Int {
        clampedHUDWidth + clampedHUDNotchRadius
    }

    /// Safe CarPlay destination rectangle in 480×272 output pixels.
    func carPlayRect(width: Int, height: Int) -> CGRect {
        let top = min(clampedTopInset, max(0, height - 80))
        let right = avoidRightHUDInCarPlay ? min(effectiveRightInset, max(0, width - 160)) : 0
        return CGRect(x: 0, y: top, width: width - right, height: height - top)
    }

    /// Exact 2× CarPlay virtual screen size matching the remaining 4.3" screen space aspect ratio.
    /// Using this for BOTH CarPlay display info AND HID touch descriptor ensures CarPlay fills 100%
    /// of the remaining space with ZERO letterboxing AND 1:1 iPhone touch coordinate accuracy.
    func carPlayDisplaySize(outputWidth: Int, outputHeight: Int) -> (Int, Int) {
        let rect = carPlayRect(width: outputWidth, height: outputHeight)
        let w = max(320, (Int(rect.width) * 2) & ~1)
        let h = max(320, (Int(rect.height) * 2) & ~1)
        return (w, h)
    }

    // MARK: - Persistence

    private enum Keys {
        static let topInset = "nb.display.topInset"
        static let hudWidth = "nb.display.hudWidth"
        static let hudHeight = "nb.display.hudHeight"
        static let hudNotch = "nb.display.hudNotchRadius"
        static let avoidRight = "nb.display.avoidRightHUDInCarPlay"
        static let claimAVRCP = "nb.display.claimAVRCPControl"
        static let ruler = "nb.display.showCalibrationRuler"
        static let wallpaperFPS = "nb.display.wallpaperFPS"
        static let carPlayFPS = "nb.display.carPlayFPS"
        static let jpegQuality = "nb.display.jpegQuality"
        static let startWallpaper = "nb.display.startWithWallpaper"
        static let offsetX = "nb.display.wallpaperOffsetX"
        static let customPath = "nb.display.customWallpaperPath"
        static let wallpaperTheme = "nb.display.wallpaperTheme"
        static let radarExpand = "nb.display.radarExpandFOV"
        static let radarFlip = "nb.display.radarFlipX"
        static let helmetAudio = "nb.display.helmetRadarAudioEnabled"
        static let helmetVolume = "nb.display.helmetRadarVolume"
        static let helmetBalance = "nb.display.helmetStereoBalance"
        static let helmetWidth = "nb.display.helmetStereoWidth"
        static let helmetAngleScale = "nb.display.helmetAngleScale"
        static let helmetHeadTracking = "nb.display.helmetHeadTrackingEnabled"
        static let helmetSwapLR = "nb.display.helmetSwapLR"
        static let helmetGreenChime = "nb.display.helmetGreenLightChime"
        static let autoRadarDanger = "nb.display.autoSwitchRadarOnDanger"
        static let autoStopWallpaper = "nb.display.autoSwitchWallpaperOnStop"
        static let trafficLightOverlay = "nb.display.trafficLightOverlayEnabled"
        static let trafficLightCaptureLog = "nb.display.trafficLightCaptureLogEnabled"
        static let autoStartBLEWake = "nb.display.autoStartOnVehicleBLEWake"
        static let releaseVersion = "nb.display.releaseVersion"
    }

    private static let currentReleaseVersion = 2

    static func load(defaults: UserDefaults = .standard) -> ProjectionDisplayConfig {
        var c = ProjectionDisplayConfig()
        let savedVer = defaults.integer(forKey: Keys.releaseVersion)
        if savedVer < currentReleaseVersion {
            // Upgrade from v18 or earlier: switch to pure fullscreen 480×272 CarPlay defaults
            // while preserving the user's BLE wake & helmet audio preferences.
            if defaults.object(forKey: Keys.autoStartBLEWake) != nil {
                c.autoStartOnVehicleBLEWake = defaults.bool(forKey: Keys.autoStartBLEWake)
            }
            if defaults.object(forKey: Keys.helmetAudio) != nil {
                c.helmetRadarAudioEnabled = defaults.bool(forKey: Keys.helmetAudio)
            }
            c.save(defaults: defaults)
            return c
        }
        if defaults.object(forKey: Keys.topInset) != nil { c.topInset = defaults.integer(forKey: Keys.topInset) }
        if defaults.object(forKey: Keys.hudWidth) != nil { c.hudWidth = defaults.integer(forKey: Keys.hudWidth) }
        if defaults.object(forKey: Keys.hudHeight) != nil { c.hudHeight = defaults.integer(forKey: Keys.hudHeight) }
        if defaults.object(forKey: Keys.hudNotch) != nil { c.hudNotchRadius = defaults.integer(forKey: Keys.hudNotch) }
        if defaults.object(forKey: Keys.avoidRight) != nil { c.avoidRightHUDInCarPlay = defaults.bool(forKey: Keys.avoidRight) }
        if defaults.object(forKey: Keys.claimAVRCP) != nil { c.claimAVRCPControl = defaults.bool(forKey: Keys.claimAVRCP) }
        if defaults.object(forKey: Keys.ruler) != nil { c.showCalibrationRuler = defaults.bool(forKey: Keys.ruler) }
        if defaults.object(forKey: Keys.wallpaperFPS) != nil { c.wallpaperFPS = defaults.integer(forKey: Keys.wallpaperFPS) }
        if defaults.object(forKey: Keys.carPlayFPS) != nil { c.carPlayFPS = defaults.integer(forKey: Keys.carPlayFPS) }
        if defaults.object(forKey: Keys.jpegQuality) != nil { c.jpegQuality = defaults.double(forKey: Keys.jpegQuality) }
        if defaults.object(forKey: Keys.startWallpaper) != nil { c.startWithWallpaper = defaults.bool(forKey: Keys.startWallpaper) }
        if defaults.object(forKey: Keys.offsetX) != nil { c.wallpaperOffsetX = defaults.integer(forKey: Keys.offsetX) }
        c.customWallpaperPath = defaults.string(forKey: Keys.customPath)
        if let rawTheme = defaults.string(forKey: Keys.wallpaperTheme), let t = WallpaperTheme(rawValue: rawTheme) {
            c.wallpaperTheme = t
        }
        if defaults.object(forKey: Keys.radarExpand) != nil { c.radarExpandFOV = defaults.bool(forKey: Keys.radarExpand) }
        if defaults.object(forKey: Keys.radarFlip) != nil { c.radarFlipX = defaults.bool(forKey: Keys.radarFlip) }
        if defaults.object(forKey: Keys.helmetAudio) != nil { c.helmetRadarAudioEnabled = defaults.bool(forKey: Keys.helmetAudio) }
        if defaults.object(forKey: Keys.helmetVolume) != nil { c.helmetRadarVolume = defaults.double(forKey: Keys.helmetVolume) }
        if defaults.object(forKey: Keys.helmetBalance) != nil { c.helmetStereoBalance = defaults.double(forKey: Keys.helmetBalance) }
        if defaults.object(forKey: Keys.helmetWidth) != nil { c.helmetStereoWidth = defaults.double(forKey: Keys.helmetWidth) }
        if defaults.object(forKey: Keys.helmetAngleScale) != nil { c.helmetAngleScale = defaults.double(forKey: Keys.helmetAngleScale) }
        if defaults.object(forKey: Keys.helmetHeadTracking) != nil { c.helmetHeadTrackingEnabled = defaults.bool(forKey: Keys.helmetHeadTracking) }
        if defaults.object(forKey: Keys.helmetSwapLR) != nil { c.helmetSwapLR = defaults.bool(forKey: Keys.helmetSwapLR) }
        if defaults.object(forKey: Keys.helmetGreenChime) != nil { c.helmetGreenLightChime = defaults.bool(forKey: Keys.helmetGreenChime) }
        if defaults.object(forKey: Keys.autoRadarDanger) != nil { c.autoSwitchRadarOnDanger = defaults.bool(forKey: Keys.autoRadarDanger) }
        if defaults.object(forKey: Keys.autoStopWallpaper) != nil { c.autoSwitchWallpaperOnStop = defaults.bool(forKey: Keys.autoStopWallpaper) }
        if defaults.object(forKey: Keys.trafficLightOverlay) != nil { c.trafficLightOverlayEnabled = defaults.bool(forKey: Keys.trafficLightOverlay) }
        if defaults.object(forKey: Keys.trafficLightCaptureLog) != nil { c.trafficLightCaptureLogEnabled = defaults.bool(forKey: Keys.trafficLightCaptureLog) }
        if defaults.object(forKey: Keys.autoStartBLEWake) != nil { c.autoStartOnVehicleBLEWake = defaults.bool(forKey: Keys.autoStartBLEWake) }
        return c
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(topInset, forKey: Keys.topInset)
        defaults.set(hudWidth, forKey: Keys.hudWidth)
        defaults.set(hudHeight, forKey: Keys.hudHeight)
        defaults.set(hudNotchRadius, forKey: Keys.hudNotch)
        defaults.set(avoidRightHUDInCarPlay, forKey: Keys.avoidRight)
        defaults.set(claimAVRCPControl, forKey: Keys.claimAVRCP)
        defaults.set(showCalibrationRuler, forKey: Keys.ruler)
        defaults.set(wallpaperFPS, forKey: Keys.wallpaperFPS)
        defaults.set(carPlayFPS, forKey: Keys.carPlayFPS)
        defaults.set(jpegQuality, forKey: Keys.jpegQuality)
        defaults.set(startWithWallpaper, forKey: Keys.startWallpaper)
        defaults.set(wallpaperOffsetX, forKey: Keys.offsetX)
        defaults.set(wallpaperTheme.rawValue, forKey: Keys.wallpaperTheme)
        defaults.set(radarExpandFOV, forKey: Keys.radarExpand)
        defaults.set(radarFlipX, forKey: Keys.radarFlip)
        defaults.set(helmetRadarAudioEnabled, forKey: Keys.helmetAudio)
        defaults.set(helmetRadarVolume, forKey: Keys.helmetVolume)
        defaults.set(helmetStereoBalance, forKey: Keys.helmetBalance)
        defaults.set(helmetStereoWidth, forKey: Keys.helmetWidth)
        defaults.set(helmetAngleScale, forKey: Keys.helmetAngleScale)
        defaults.set(helmetHeadTrackingEnabled, forKey: Keys.helmetHeadTracking)
        defaults.set(helmetSwapLR, forKey: Keys.helmetSwapLR)
        defaults.set(helmetGreenLightChime, forKey: Keys.helmetGreenChime)
        defaults.set(autoSwitchRadarOnDanger, forKey: Keys.autoRadarDanger)
        defaults.set(autoSwitchWallpaperOnStop, forKey: Keys.autoStopWallpaper)
        defaults.set(trafficLightOverlayEnabled, forKey: Keys.trafficLightOverlay)
        defaults.set(trafficLightCaptureLogEnabled, forKey: Keys.trafficLightCaptureLog)
        defaults.set(autoStartOnVehicleBLEWake, forKey: Keys.autoStartBLEWake)
        defaults.set(Self.currentReleaseVersion, forKey: Keys.releaseVersion)
        if let customWallpaperPath {
            defaults.set(customWallpaperPath, forKey: Keys.customPath)
        } else {
            defaults.removeObject(forKey: Keys.customPath)
        }
    }
}

/// Shared observable container so settings UI and NinebotOutput stay in sync immediately.
final class ProjectionDisplayConfigStore {
    static let shared = ProjectionDisplayConfigStore()

    private let lock = NSLock()
    private var value: ProjectionDisplayConfig
    private var listeners: [UUID: (ProjectionDisplayConfig) -> Void] = [:]

    init(defaults: UserDefaults = .standard) {
        self.value = ProjectionDisplayConfig.load(defaults: defaults)
    }

    var current: ProjectionDisplayConfig {
        lock.withLock { value }
    }

    func update(_ mutate: (inout ProjectionDisplayConfig) -> Void) {
        let (updated, handlers): (ProjectionDisplayConfig, [(ProjectionDisplayConfig) -> Void]) = lock.withLock {
            mutate(&value)
            value.save()
            return (value, Array(listeners.values))
        }
        for h in handlers { h(updated) }
    }

    @discardableResult
    func addListener(_ handler: @escaping (ProjectionDisplayConfig) -> Void) -> UUID {
        let id = UUID()
        let currentValue: ProjectionDisplayConfig = lock.withLock {
            listeners[id] = handler
            return value
        }
        handler(currentValue)
        return id
    }

    func removeListener(_ id: UUID) {
        lock.withLock { _ = listeners.removeValue(forKey: id) }
    }
}
