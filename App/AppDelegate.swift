import UIKit
import AppIntents

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    /// Strongly references all AppIntent & AppShortcutsProvider types so `-whole-module-optimization`
    /// and `-dead_strip` can never eliminate their Swift runtime descriptors or conformances.
    private static var retainedIntentTypes: [Any.Type] = []

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if #available(iOS 16.0, *) {
            Self.retainedIntentTypes = [
                StartCarWithinIntent.self,
                StopCarWithinIntent.self,
                SwitchWallpaperCarPlayIntent.self,
                CaptureTrafficLightIntent.self,
                StartCarWithinForegroundIntent.self,
                CarWithinShortcuts.self
            ]
            CarWithinShortcuts.updateAppShortcutParameters()
        }
        let restoredBLE = (launchOptions?[.bluetoothCentrals] as? [String])?.isEmpty == false
        Task { @MainActor in
            ProjectionSessionCoordinator.shared.bootstrapIfNeeded(restoreBluetooth: restoredBLE)
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Receiver", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        ProjectionSessionCoordinator.shared.bootstrapIfNeeded()
        let window = UIWindow(windowScene: scene)
        let navigation = UINavigationController(rootViewController: ReceiverViewController())
        navigation.overrideUserInterfaceStyle = .dark
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = .black
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        appearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        appearance.shadowColor = .clear
        navigation.navigationBar.standardAppearance = appearance
        navigation.navigationBar.scrollEdgeAppearance = appearance
        navigation.navigationBar.tintColor = .systemBlue
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        self.window = window
        // Cold launch via carwithin://start (Shortcuts "Open URL").
        if let url = connectionOptions.urlContexts.first?.url, let command = ShortcutCommand(url: url) {
            ShortcutRouter.shared.submit(command)
        }
    }

    // Warm launch via carwithin://start|stop|toggle.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts {
            if let command = ShortcutCommand(url: context.url) { ShortcutRouter.shared.submit(command) }
        }
    }
}

// MARK: - Shortcuts / automation interface

enum ShortcutCommand: String {
    case start, stop, toggle, switchscreen, nextwallpaper, capture

    /// Accepts carwithin://start, carwithin://stop, carwithin://toggle, carwithin://switchscreen, carwithin://nextwallpaper, carwithin://capture.
    init?(url: URL) {
        guard url.scheme?.lowercased() == "carwithin" else { return nil }
        let name = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        if name == "switch" || name == "wallpaper" {
            self = .switchscreen
            return
        }
        self.init(rawValue: name)
    }
}

/// Bridges Shortcuts / URL commands directly to the headless `ProjectionSessionCoordinator`
/// so commands execute immediately even when no `UIWindowScene` exists (locked screen background launch).
final class ShortcutRouter {
    static let shared = ShortcutRouter()

    func submit(_ command: ShortcutCommand) {
        if command == .switchscreen {
            ProjectionControlBus.shared.emit(.cycleMode, source: "shortcut")
            return
        }
        if command == .nextwallpaper {
            var nextName = ""
            ProjectionDisplayConfigStore.shared.update {
                $0.wallpaperTheme = $0.wallpaperTheme.next
                $0.customWallpaperPath = nil
                nextName = $0.wallpaperTheme.displayName
            }
            ProjectionControlBus.shared.emit(.custom("壁纸：\(nextName)"), source: "shortcut-wallpaper")
            return
        }
        if command == .capture {
            let ok = CarPlayTrafficLightDetector.shared.captureLatestFrameManually()
            ProjectionControlBus.shared.emit(.custom(ok ? "已手动抓拍红绿灯样本" : "暂无 CarPlay 画面"), source: "shortcut-capture")
            return
        }
        Task { @MainActor in
            ProjectionSessionCoordinator.shared.bootstrapIfNeeded()
            let allowUI = UIApplication.shared.applicationState == .active
            ProjectionSessionCoordinator.shared.handleShortcut(command, allowUIAlert: allowUI)
        }
    }
}

// MARK: - Lock-Screen Ready AppIntents (`openAppWhenRun = false`, `authenticationPolicy = .alwaysAllowed`)

@available(iOS 16.0, *)
public struct StartCarWithinIntent: AudioStartingIntent {
    public static var title: LocalizedStringResource = "启动 Ninebot_4.3 投屏"
    public static var description = IntentDescription("无需解锁 iPhone，直接在后台启动九号 N3 投屏（支持锁屏快捷指令自动化立即运行）。")
    public static var openAppWhenRun: Bool = false
    public static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    public init() {}

    public func perform() async throws -> some IntentResult {
        _ = await ProjectionSessionCoordinator.shared.startFromBackgroundIntent()
        return .result()
    }
}

@available(iOS 16.0, *)
public struct StopCarWithinIntent: AppIntent {
    public static var title: LocalizedStringResource = "停止 Ninebot_4.3 投屏"
    public static var description = IntentDescription("无需解锁 iPhone，直接在后台停止当前 Ninebot_4.3 投屏。")
    public static var openAppWhenRun: Bool = false
    public static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MainActor.run {
            ProjectionSessionCoordinator.shared.stopFromBackgroundIntent()
        }
        return .result()
    }
}

@available(iOS 16.0, *)
public struct SwitchWallpaperCarPlayIntent: AppIntent {
    public static var title: LocalizedStringResource = "循环切换仪表画面"
    public static var description = IntentDescription("无需解锁 iPhone，在九号仪表动态壁纸、CarPlay 与独立雷达之间循环切换。")
    public static var openAppWhenRun: Bool = false
    public static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    public init() {}

    public func perform() async throws -> some IntentResult {
        ProjectionControlBus.shared.emit(.cycleMode, source: "app-intent")
        return .result()
    }
}

@available(iOS 16.0, *)
public struct CaptureTrafficLightIntent: AppIntent {
    public static var title: LocalizedStringResource = "抓拍红绿灯样本"
    public static var description = IntentDescription("无需解锁 iPhone，保存当前 CarPlay 画面到红绿灯抓拍日志。")
    public static var openAppWhenRun: Bool = false
    public static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    public init() {}

    public func perform() async throws -> some IntentResult {
        let ok = CarPlayTrafficLightDetector.shared.captureLatestFrameManually()
        ProjectionControlBus.shared.emit(.custom(ok ? "已手动抓拍红绿灯样本" : "暂无 CarPlay 画面"), source: "app-intent-capture")
        return .result()
    }
}

@available(iOS 16.0, *)
public struct StartCarWithinForegroundIntent: AppIntent {
    public static var title: LocalizedStringResource = "打开并启动 Ninebot_4.3（前台）"
    public static var description = IntentDescription("打开 Ninebot_4.3 界面并启动投屏（亮屏解锁场景备用）。")
    public static var openAppWhenRun: Bool = true
    public static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    public init() {}

    public func perform() async throws -> some IntentResult {
        ShortcutRouter.shared.submit(.start)
        return .result()
    }
}

@available(iOS 16.0, *)
public struct CarWithinShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartCarWithinIntent(), phrases: ["用 \(.applicationName) 启动投屏", "Start \(.applicationName)"],
                    shortTitle: "后台启动投屏", systemImageName: "play.fill")
        AppShortcut(intent: StopCarWithinIntent(), phrases: ["用 \(.applicationName) 停止投屏", "Stop \(.applicationName)"],
                    shortTitle: "后台停止投屏", systemImageName: "stop.fill")
        AppShortcut(intent: SwitchWallpaperCarPlayIntent(), phrases: ["用 \(.applicationName) 切换壁纸", "用 \(.applicationName) 切换 CarPlay"],
                    shortTitle: "切换壁纸/CarPlay", systemImageName: "rectangle.2.swap")
        AppShortcut(intent: CaptureTrafficLightIntent(), phrases: ["用 \(.applicationName) 抓拍红绿灯"],
                    shortTitle: "抓拍红绿灯", systemImageName: "camera.viewfinder")
    }
}
