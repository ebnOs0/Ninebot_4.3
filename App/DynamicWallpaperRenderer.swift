import Foundation
import CoreGraphics
import CoreImage
import CoreText
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif

/// Muted, zero-audio-focus looping H.264 video frame provider for animated wallpapers (`asuka_wallpaper.mp4`).
/// Uses `AVPlayer` + `.AVPlayerItemDidPlayToEndTime` instead of `AVPlayerLooper` so `AVPlayerItemVideoOutput`
/// stays attached to the actual playing `AVPlayerItem` (fixing cloned-item output loss).
private final class LoopingVideoWallpaperPlayer {
    private let lock = NSLock()
    private var player: AVPlayer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var endObserver: NSObjectProtocol?
    /// Software renderer guarantees zero background Metal GPU crashes when the iPhone screen is locked.
    private let ciContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private var lastFrame: CGImage?
    private var loadedResource: String?

    deinit {
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func currentFrame(resourceName: String, ext: String = "mp4") -> CGImage? {
        lock.lock()
        defer { lock.unlock() }

        if loadedResource != resourceName {
            stopLocked()
            loadedResource = resourceName
            if let url = Bundle.main.url(forResource: resourceName, withExtension: ext) {
                let asset = AVURLAsset(url: url)
                let item = AVPlayerItem(asset: asset)
                let attrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
                ]
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
                item.add(output)

                let avPlayer = AVPlayer(playerItem: item)
                avPlayer.isMuted = true
                avPlayer.actionAtItemEnd = .none
                avPlayer.preventsDisplaySleepDuringVideoPlayback = false
                avPlayer.play()

                endObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: nil
                ) { [weak avPlayer] _ in
                    avPlayer?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                        avPlayer?.play()
                    }
                }

                self.player = avPlayer
                self.videoOutput = output
            }
        }

        guard let player, let output = videoOutput else { return lastFrame }
        if player.rate == 0, player.currentItem?.status == .readyToPlay {
            player.play()
        }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: itemTime),
           let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
            let ci = CIImage(cvPixelBuffer: pb)
            if let cg = ciContext.createCGImage(ci, from: ci.extent) {
                lastFrame = cg
            }
        }
        return lastFrame
    }

    func pause() {
        lock.lock()
        defer { lock.unlock() }
        player?.pause()
    }

    private func stopLocked() {
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        player?.pause()
        player = nil
        videoOutput = nil
        lastFrame = nil
    }
}

/// Renders the approved 480×272 Dynamic Wallpaper (Asuka Animated Video / Rei Ayanami), Fullscreen Radar Fan View,
/// CarPlay bottom-right mini-widget, Beta Calibration Ruler Grid, and 360° Stepless Radar Edge Alerts
/// using pure CoreGraphics + UIKit text drawing for 1:1 visual fidelity on Ninebot 4.3" instruments.
final class DynamicWallpaperRenderer {
    private var cachedBaseImage: CGImage?
    private var cachedCustomPath: String?
    private var cachedTheme: WallpaperTheme?
    private let videoPlayer = LoopingVideoWallpaperPlayer()
    private let startTime = ProcessInfo.processInfo.systemUptime
    /// Smoothed power value (Watts) for silky frame-rate-independent Proposal A arc animation.
    private var smoothedPowerW: Double = 0
    private var lastSmoothTime: TimeInterval = 0
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let hhmmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    #if canImport(UIKit)
    private static let registerSpeedFontOnce: Void = {
        if let url = Bundle.main.url(forResource: "ChakraPetch-BoldItalic", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    /// Bundled Chakra Petch Bold Italic font for all numeric HUD readouts (except top-bar weather).
    private func hudNumFont(size: CGFloat) -> UIFont {
        _ = Self.registerSpeedFontOnce
        return UIFont(name: "ChakraPetch-BoldItalic", size: size) ?? .monospacedDigitSystemFont(ofSize: size, weight: .heavy)
    }
    #endif

    private func advanceSmoothedPower(targetW: Int, now: TimeInterval) -> Double {
        if lastSmoothTime == 0 {
            lastSmoothTime = now
            smoothedPowerW = Double(targetW)
            return smoothedPowerW
        }
        let dt = min(0.25, max(0.001, now - lastSmoothTime))
        lastSmoothTime = now
        let alpha = 1.0 - exp(-dt * 12.0)
        smoothedPowerW += (Double(targetW) - smoothedPowerW) * alpha
        return smoothedPowerW
    }

    private struct Mote {
        var x: CGFloat
        var y: CGFloat
        var r: CGFloat
        var spd: CGFloat
        var alpha: CGFloat
    }

    private var motes: [Mote] = DynamicWallpaperRenderer.makeInitialMotes()

    private static func makeInitialMotes() -> [Mote] {
        var list: [Mote] = []
        list.reserveCapacity(16)
        for i in 0..<16 {
            let x = CGFloat((i * 29) % 480)
            let y = CGFloat(38 + ((i * 47) % 218))
            let r = CGFloat(1.2) + CGFloat(i % 3) * CGFloat(1.1)
            let spd = CGFloat(0.4) + CGFloat(i % 4) * CGFloat(0.35)
            let alpha = CGFloat(0.25) + CGFloat(i % 4) * CGFloat(0.14)
            list.append(Mote(x: x, y: y, r: r, spd: spd, alpha: alpha))
        }
        return list
    }

    private func loadWallpaperImage(customPath: String?, theme: WallpaperTheme) -> CGImage? {
        if customPath == nil && theme == .asuka {
            if let liveFrame = videoPlayer.currentFrame(resourceName: "asuka_wallpaper", ext: "mp4") {
                return liveFrame
            }
        } else if customPath == nil && theme == .zeroTwo {
            if let liveFrame = videoPlayer.currentFrame(resourceName: "zerotwo_wallpaper", ext: "mp4") {
                return liveFrame
            }
        } else {
            videoPlayer.pause()
        }

        if customPath == cachedCustomPath, theme == cachedTheme, let cached = cachedBaseImage {
            return cached
        }
        cachedCustomPath = customPath
        cachedTheme = theme
        #if canImport(UIKit)
        if let customPath, let img = UIImage(contentsOfFile: customPath)?.cgImage {
            cachedBaseImage = img
            return img
        }
        let resName: String
        switch theme {
        case .asuka:   resName = "asuka_wallpaper"
        case .zeroTwo: resName = "zerotwo_wallpaper"
        case .rei:     resName = "rei_wallpaper"
        }
        if let url = Bundle.main.url(forResource: resName, withExtension: "jpg"),
           let img = UIImage(contentsOfFile: url.path)?.cgImage {
            cachedBaseImage = img
            return img
        }
        #endif
        return nil
    }

    /// Renders a complete frame (Wallpaper or Fullscreen Radar) into a `CIImage` at `bounds`.
    func renderFrame(mode: ProjectionDisplayMode,
                     in bounds: CGRect,
                     config: ProjectionDisplayConfig,
                     telemetry: NinebotTelemetrySnapshot,
                     radar: RadarSnapshot,
                     toast: String?,
                     now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CIImage? {
        #if canImport(UIKit)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        let image = renderer.image { uiCtx in
            let ctx = uiCtx.cgContext
            let w = bounds.width, h = bounds.height
            let t = now - startTime

            // Pure black base guarantees top safe strip & L-cutout stay 100% black.
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.fill(bounds)

            switch mode {
            case .wallpaper:
                drawWallpaper(in: ctx, w: w, h: h, config: config, telemetry: telemetry, radar: radar, t: t, now: now)
            case .radar:
                drawFullscreenRadar(in: ctx, w: w, h: h, config: config, telemetry: telemetry, radar: radar, t: t, now: now)
            case .carPlay:
                break
            }

            let topY = CGFloat(config.clampedTopInset)
            if topY > 0 && mode != .carPlay {
                let topCols = ambientTopColors(for: mode, config: config, radar: radar, now: now)
                drawAmbientTopBar(in: ctx, w: w, topY: topY, leftColor: topCols.left, rightColor: topCols.right)
            }
            if mode == .wallpaper {
                let activeRect = CGRect(x: 0, y: topY, width: w, height: max(1, h - topY))
                RadarOverlayRenderer.drawSteplessEdgeAlerts(in: ctx, activeRect: activeRect, snapshot: radar, time: t)
            }

            if config.showCalibrationRuler {
                drawCalibrationRuler(in: ctx, w: w, h: h, config: config)
            }
            if let toast, !toast.isEmpty {
                let hudX = w - CGFloat(config.clampedHUDWidth)
                drawToast(toast, centerX: hudX * 0.5, topY: topY + 10, in: ctx)
            }
        }
        return image.cgImage.map { CIImage(cgImage: $0) }
        #else
        return nil
        #endif
    }

    #if canImport(UIKit)
    /// Renders a live 480×272 UIImage for the in-app Offline Instrument Simulator,
    /// using the exact same CoreGraphics renderer as real Ninebot projection,
    /// plus a realistic CarPlay preview frame and optional simulated Ninebot native HUD mask.
    func renderSimulatorUIImage(mode: ProjectionDisplayMode,
                                config: ProjectionDisplayConfig,
                                telemetry: NinebotTelemetrySnapshot,
                                radar: RadarSnapshot,
                                toast: String?,
                                showNativeOverlay: Bool,
                                scale: CGFloat = 2.0,
                                now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> UIImage {
        let bounds = CGRect(x: 0, y: 0, width: 480, height: 272)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { uiCtx in
            let ctx = uiCtx.cgContext
            let w = bounds.width, h = bounds.height
            let t = now - startTime
            let topY = CGFloat(config.clampedTopInset)

            ctx.setFillColor(UIColor.black.cgColor)
            ctx.fill(bounds)

            switch mode {
            case .radar:
                drawFullscreenRadar(in: ctx, w: w, h: h, config: config, telemetry: telemetry, radar: radar, t: t, now: now)
            case .wallpaper, .carPlay:
                drawWallpaper(in: ctx, w: w, h: h, config: config, telemetry: telemetry, radar: radar, t: t, now: now)
                let activeRect = CGRect(x: 0, y: topY, width: w, height: max(1, h - topY))
                RadarOverlayRenderer.drawSteplessEdgeAlerts(in: ctx, activeRect: activeRect, snapshot: radar, time: t)
            }

            if topY > 0 {
                let topCols = ambientTopColors(for: mode, config: config, radar: radar, now: now)
                drawAmbientTopBar(in: ctx, w: w, topY: topY, leftColor: topCols.left, rightColor: topCols.right)
            }

            if config.showCalibrationRuler {
                drawCalibrationRuler(in: ctx, w: w, h: h, config: config)
            }
            if let toast, !toast.isEmpty {
                let hudX = w - CGFloat(config.clampedHUDWidth)
                drawToast(toast, centerX: hudX * 0.5, topY: topY + 10, in: ctx)
            }
            if showNativeOverlay {
                drawSimulatedNativeNinebotMask(in: ctx, w: w, h: h, config: config, telemetry: telemetry)
            }
        }
    }
    #endif

    /// Renders ONLY the transparent overlay layer to composite on top of CarPlay frames:
    /// ambient colored top bar + weather pill, Proposal A bottom-right power arc gauge,
    /// 360° stepless radar edge ribbon, optional Beta calibration ruler, and mode switch toast.
    func renderCarPlayOverlay(in bounds: CGRect,
                              config: ProjectionDisplayConfig,
                              telemetry: NinebotTelemetrySnapshot,
                              radar: RadarSnapshot,
                              toast: String?,
                              carPlayTopColors: (left: UIColor, right: UIColor)? = nil,
                              now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CIImage? {
        #if canImport(UIKit)
        let topY = CGFloat(config.clampedTopInset)
        let hasAlert = !radar.approachingTargets.isEmpty
        let needsWidget = config.avoidRightHUDInCarPlay
        guard topY > 0 || needsWidget || hasAlert || config.showCalibrationRuler || (toast != nil && !toast!.isEmpty) else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        let image = renderer.image { uiCtx in
            let ctx = uiCtx.cgContext
            let w = bounds.width, h = bounds.height
            let t = now - startTime
            let hudW = CGFloat(config.clampedHUDWidth)
            let hudH = CGFloat(config.clampedHUDHeight)
            let hudX = w - hudW

            if config.avoidRightHUDInCarPlay {
                // Embedded OEM 8px rounded glass rim around the CarPlay viewport
                let cpRect = CGRect(x: 1, y: topY + 1, width: max(1, (hudX - CGFloat(config.clampedHUDNotchRadius)) - 2), height: max(1, h - topY - 2))
                ctx.setStrokeColor(UIColor(white: 1, alpha: 0.14).cgColor)
                ctx.setLineWidth(1.0)
                ctx.addPath(UIBezierPath(roundedRect: cpRect, cornerRadius: 8).cgPath)
                ctx.strokePath()
            }

            if topY > 0 {
                let cols = carPlayTopColors ?? (
                    UIColor(red: 22/255, green: 34/255, blue: 54/255, alpha: 0.96),
                    UIColor(red: 16/255, green: 24/255, blue: 38/255, alpha: 0.96)
                )
                drawAmbientTopBar(in: ctx, w: w, topY: topY, leftColor: cols.left, rightColor: cols.right)
            }

            if needsWidget {
                let brY = topY + hudH + 4
                let brH = h - brY - 4
                if brH >= 64 {
                    drawBottomRightPowerArcGauge(
                        in: ctx,
                        rect: CGRect(x: hudX + 2, y: brY, width: hudW - 4, height: brH),
                        telemetry: telemetry,
                        radar: radar,
                        accentStart: UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 1),
                        accentEnd: UIColor(red: 167/255, green: 139/255, blue: 250/255, alpha: 1),
                        t: t,
                        now: now
                    )
                }
            }

            let activeRect = CGRect(x: 0, y: topY, width: w, height: max(1, h - topY))
            RadarOverlayRenderer.drawSteplessEdgeAlerts(in: ctx, activeRect: activeRect, snapshot: radar, time: t)

            if config.showCalibrationRuler {
                drawCalibrationRuler(in: ctx, w: w, h: h, config: config)
            }
            if let toast, !toast.isEmpty {
                let activeW = config.avoidRightHUDInCarPlay ? hudX : w
                drawToast(toast, centerX: activeW * 0.5, topY: topY + 10, in: ctx)
            }
        }
        return image.cgImage.map { CIImage(cgImage: $0) }
        #else
        return nil
        #endif
    }

    #if canImport(UIKit)
    private func drawWallpaper(in ctx: CGContext, w: CGFloat, h: CGFloat,
                               config: ProjectionDisplayConfig,
                               telemetry: NinebotTelemetrySnapshot,
                               radar: RadarSnapshot,
                               t: Double,
                               now: TimeInterval) {
        let topY = CGFloat(config.clampedTopInset)
        let effH = max(1, h - topY)
        let hudW = CGFloat(config.clampedHUDWidth)
        let hudH = CGFloat(config.clampedHUDHeight)
        let notchR = CGFloat(config.clampedHUDNotchRadius)
        let hudX = w - hudW
        let hudSafeLeftX = hudX - notchR
        let hudBottom = topY + hudH

        let speed = telemetry.speedKmh
        let speedRatio = CGFloat(min(1.0, max(0.0, speed / 85.0)))
        let isAsuka = (config.customWallpaperPath == nil && config.wallpaperTheme == .asuka)
        let isZeroTwo = (config.customWallpaperPath == nil && config.wallpaperTheme == .zeroTwo)
        let accent: UIColor
        let accent2: UIColor
        let baseTone: UIColor
        let scrimTint: (r: CGFloat, g: CGFloat, b: CGFloat)
        let eyebrowTitle: String
        if isAsuka {
            accent = UIColor(red: 1.0, green: 122/255, blue: 92/255, alpha: 1.0)
            accent2 = UIColor(red: 1.0, green: 209/255, blue: 102/255, alpha: 1.0)
            baseTone = UIColor(red: 225/255, green: 102/255, blue: 58/255, alpha: 1.0)
            scrimTint = (24/255, 10/255, 12/255)
            eyebrowTitle = "UNIT-02 · ASUKA"
        } else if isZeroTwo {
            accent = UIColor(red: 1.0, green: 111/255, blue: 165/255, alpha: 1.0)
            accent2 = UIColor(red: 92/255, green: 232/255, blue: 242/255, alpha: 1.0)
            baseTone = UIColor(red: 24/255, green: 92/255, blue: 118/255, alpha: 1.0)
            scrimTint = (6/255, 18/255, 26/255)
            eyebrowTitle = "CODE 002 · ZERO TWO"
        } else {
            accent = UIColor(red: 126/255, green: 232/255, blue: 1.0, alpha: 1.0)
            accent2 = UIColor(red: 184/255, green: 169/255, blue: 1.0, alpha: 1.0)
            baseTone = UIColor(red: 28/255, green: 91/255, blue: 158/255, alpha: 1.0)
            scrimTint = (7/255, 14/255, 28/255)
            eyebrowTitle = "EVA-00 · REI"
        }

        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: topY, width: w, height: effH))

        // 1. Base background tone matching selected artwork
        ctx.setFillColor(baseTone.cgColor)
        ctx.fill(CGRect(x: 0, y: topY, width: w, height: effH))

        // 2. Wallpaper artwork (live looping MP4 for Asuka & Zero Two, parallax still for Rei / custom)
        if let cgImg = loadWallpaperImage(customPath: config.customWallpaperPath, theme: config.wallpaperTheme) {
            let iw = CGFloat(cgImg.width), ih = CGFloat(cgImg.height)
            if isAsuka {
                let scale = effH / ih
                let dw = iw * scale, dh = ih * scale
                let ox = CGFloat(-114 + config.wallpaperOffsetX)
                let dest = CGRect(x: (w - dw) * 0.5 + ox, y: topY + (effH - dh) * 0.5, width: dw, height: dh)
                UIImage(cgImage: cgImg).draw(in: dest)
            } else if isZeroTwo {
                let scale = effH / ih
                let dw = iw * scale, dh = ih * scale
                let ox = CGFloat(-98 + config.wallpaperOffsetX)
                let dest = CGRect(x: (w - dw) * 0.5 + ox, y: topY + (effH - dh) * 0.5, width: dw, height: dh)
                UIImage(cgImage: cgImg).draw(in: dest)
            } else {
                let scale = max(w / iw, effH / ih) * 0.96
                let dw = iw * scale, dh = ih * scale
                let breatheX = CGFloat(sin(t * 0.9)) * (1.2 + speedRatio * 2.5)
                let breatheY = CGFloat(cos(t * 0.7)) * 1.4
                let ox = CGFloat(-52 + config.wallpaperOffsetX) + breatheX
                let oy = CGFloat(12) + breatheY
                let dest = CGRect(x: (w - dw) * 0.5 + ox, y: topY + (effH - dh) * 0.5 + oy, width: dw, height: dh)
                UIImage(cgImage: cgImg).draw(in: dest)
            }
        }

        // 3. Theme-tinted editorial scrim (liberates 65%+ of artwork while guaranteeing WCAG AAA text contrast)
        let scrimStart: CGFloat = 166
        let scrimColors = [
            UIColor(red: scrimTint.r, green: scrimTint.g, blue: scrimTint.b, alpha: 0.0).cgColor,
            UIColor(red: scrimTint.r, green: scrimTint.g, blue: scrimTint.b, alpha: 0.62).cgColor,
            UIColor(red: scrimTint.r, green: scrimTint.g, blue: scrimTint.b, alpha: 0.92).cgColor
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: scrimColors, locations: [0, 0.42, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: scrimStart, y: topY),
                                   end: CGPoint(x: hudX + 8, y: topY), options: [.drawsAfterEndLocation])
        }

        // 4. Subtle speed-reactive light motes confined to right telemetry zone (never crossing character face!)
        let speedMult = 0.45 + speedRatio * 4.8
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 184, y: topY, width: w - 184, height: effH))
        for i in 0..<motes.count {
            motes[i].x -= motes[i].spd * speedMult
            if motes[i].x < 176 {
                motes[i].x = w + 8
                motes[i].y = topY + 12 + CGFloat((i * 37) % max(20, Int(effH - 24)))
            }
            let m = motes[i]
            let col = (m.r > 2.2 ? accent2 : accent).withAlphaComponent(m.alpha * (0.35 + speedRatio * 0.50))
            ctx.setFillColor(col.cgColor)
            if speedRatio > 0.35 {
                let len = 4 + speedRatio * 16 * m.spd
                let path = UIBezierPath(roundedRect: CGRect(x: m.x, y: m.y, width: len, height: m.r * 1.0),
                                        cornerRadius: m.r * 0.5)
                ctx.addPath(path.cgPath)
                ctx.fillPath()
            } else {
                ctx.fillEllipse(in: CGRect(x: m.x - m.r, y: m.y - m.r, width: m.r * 2, height: m.r * 2))
            }
        }
        ctx.restoreGState()

        // 5. Aesthetic v2 Frameless Floating Sports Telemetry Stack (Zero heavy black boxes, zero duplicate power/battery cards!)
        let tx = max(214, hudSafeLeftX - 122)
        let tw = max(96, hudSafeLeftX - tx - 8)
        let isRegen = telemetry.isRegenerating

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 6, color: UIColor(white: 0, alpha: 0.65).cgColor)

        // 5a. Theme micro-eyebrow
        drawText(eyebrowTitle, at: CGPoint(x: tx, y: topY + 16),
                 font: .systemFont(ofSize: 8.5, weight: .bold), color: accent, align: .left)

        // 5b. Oversized Chakra Petch Hero Speed (58pt floating)
        let speedText = telemetry.hasSpeed || telemetry.isSimulated ? "\(Int(speed.rounded()))" : "--"
        drawText(speedText, at: CGPoint(x: tx - 2, y: topY + 26),
                 font: hudNumFont(size: 58), color: .white, align: .left)
        drawText("KM/H", at: CGPoint(x: tx + tw, y: topY + 68),
                 font: hudNumFont(size: 10.5), color: accent, align: .right)

        // 5c. Slim glowing speed energy hairline
        let barY = topY + 95
        let barRect = CGRect(x: tx, y: barY, width: tw, height: 3.5)
        ctx.setFillColor(UIColor(white: 1, alpha: 0.16).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: barRect, cornerRadius: 1.75).cgPath)
        ctx.fillPath()
        let fillW = max(6, tw * speedRatio)
        let fillRect = CGRect(x: tx, y: barY, width: fillW, height: 3.5)
        ctx.saveGState()
        ctx.addPath(UIBezierPath(roundedRect: fillRect, cornerRadius: 1.75).cgPath)
        ctx.clip()
        if let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [accent.cgColor, accent2.cgColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(bg, start: CGPoint(x: tx, y: barY), end: CGPoint(x: tx + tw, y: barY), options: [])
        }
        ctx.restoreGState()

        // 5d. Non-redundant Ride Stat 1: Single Trip Distance (本次骑行)
        let r1Y = barY + 18
        drawText("本次骑行", at: CGPoint(x: tx, y: r1Y),
                 font: .systemFont(ofSize: 9, weight: .semibold), color: UIColor(white: 1, alpha: 0.56), align: .left)
        let tripStr = (telemetry.tripDistanceKm > 0 || telemetry.isSimulated) ? String(format: "%.1f", telemetry.tripDistanceKm) : "--"
        drawText(tripStr, at: CGPoint(x: tx, y: r1Y + 12),
                 font: hudNumFont(size: 22), color: .white, align: .left)
        drawText("km", at: CGPoint(x: tx + 44, y: r1Y + 23),
                 font: .systemFont(ofSize: 10, weight: .semibold), color: UIColor(white: 1, alpha: 0.58), align: .left)

        // Subtle airy divider
        ctx.setFillColor(UIColor(white: 1, alpha: 0.14).cgColor)
        ctx.fill(CGRect(x: tx, y: r1Y + 45, width: tw, height: 1))

        // 5e. Non-redundant Ride Stat 2: Remaining Range + Compact Mode Pill
        let r2Y = r1Y + 54
        let soc = telemetry.batteryPercent
        let batCol = soc <= 15 ? UIColor(red: 1, green: 66/255, blue: 104/255, alpha: 1)
                               : (soc <= 30 ? UIColor(red: 1, green: 200/255, blue: 69/255, alpha: 1)
                                            : UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 1))
        drawText("续航", at: CGPoint(x: tx, y: r2Y),
                 font: .systemFont(ofSize: 9, weight: .semibold), color: UIColor(white: 1, alpha: 0.56), align: .left)
        let rngStr = (telemetry.hasRange || telemetry.isSimulated) ? String(format: "%.1f", telemetry.remainingRangeKm) : "--"
        drawText(rngStr, at: CGPoint(x: tx, y: r2Y + 12),
                 font: hudNumFont(size: 18), color: batCol, align: .left)
        drawText("km", at: CGPoint(x: tx + 46, y: r2Y + 20),
                 font: .systemFont(ofSize: 9.5, weight: .semibold), color: UIColor(white: 1, alpha: 0.56), align: .left)

        ctx.restoreGState()

        // Clean mode badge aligned right
        let badgeRect = CGRect(x: tx + tw - 44, y: r2Y + 15, width: 44, height: 16)
        let badgeCol = isRegen ? UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 0.22)
                               : UIColor(white: 1, alpha: 0.10)
        ctx.setFillColor(badgeCol.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: badgeRect, cornerRadius: 8).cgPath)
        ctx.fillPath()
        drawText(isRegen ? "REGEN" : "SPORT",
                 at: CGPoint(x: badgeRect.midX, y: badgeRect.minY + 3),
                 font: .boldSystemFont(ofSize: 8.5),
                 color: isRegen ? UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 1) : accent2,
                 align: .center)

        // 5f. Scheme A Mecha Traffic Light Countdown Capsule (supports live countdown, occluded dead-reckoning, "通行", & "等N轮")
        if config.trafficLightOverlayEnabled,
           let tl = CarPlayTrafficLightDetector.shared.currentSnapshot(at: now) {
            drawTrafficLightCapsule(in: ctx, rect: CGRect(x: 10, y: topY + 10, width: 98, height: 36),
                                    snapshot: tl, t: t, now: now)
        }

        // 6. Top-right Native Ninebot Speed HUD Cutout (rectangle + protruding left D-badge semicircle)
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fill(CGRect(x: hudX, y: topY, width: hudW, height: hudH))
        if notchR > 0 {
            let notchCY = topY + hudH * 0.46
            ctx.fillEllipse(in: CGRect(x: hudX - notchR, y: notchCY - notchR, width: notchR * 2, height: notchR * 2))
        }

        // 7. Bottom-right Proposal A: Frameless Dynamic Power Arc Gauge
        let brY = hudBottom + 4
        let brH = h - brY - 4
        if brH >= 64 {
            drawBottomRightPowerArcGauge(
                in: ctx,
                rect: CGRect(x: hudX + 2, y: brY, width: hudW - 4, height: brH),
                telemetry: telemetry,
                radar: radar,
                accentStart: accent,
                accentEnd: accent2,
                t: t,
                now: now
            )
        }

        ctx.restoreGState()
    }

    /// Scheme A: Frosted dark-glass mecha traffic-light capsule for the Dynamic Wallpaper.
    /// Supports all 4 real-world Gaode CarPlay states: live countdown, occluded dead-reckoning,
    /// green "通行" (no digits), and red "等待 / 等N轮".
    private func drawTrafficLightCapsule(in ctx: CGContext, rect: CGRect,
                                         snapshot: TrafficLightSnapshot, t: Double, now: TimeInterval) {
        let lightColor: UIColor
        switch snapshot.color {
        case .red:   lightColor = UIColor(red: 1.0, green: 59/255, blue: 78/255, alpha: 1.0)
        case .green: lightColor = UIColor(red: 34/255, green: 229/255, blue: 139/255, alpha: 1.0)
        case .amber: lightColor = UIColor(red: 1.0, green: 184/255, blue: 48/255, alpha: 1.0)
        }
        let sec = snapshot.displaySeconds(at: now)
        let urgentPulse: CGFloat = (sec != nil && sec! <= 3) ? CGFloat(0.55 + 0.45 * sin(t * 9.0)) : 1.0

        ctx.saveGState()
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 11).cgPath
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: UIColor(white: 0, alpha: 0.65).cgColor)
        ctx.setFillColor(UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 0.85).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        // Subtle tinted rim matching light phase (dashed/softer glow when extrapolating through occlusion)
        ctx.setStrokeColor(lightColor.withAlphaComponent((snapshot.isExtrapolated ? 0.44 : 0.62) * urgentPulse).cgColor)
        ctx.setLineWidth(1.2)
        ctx.addPath(path)
        ctx.strokePath()

        // Left luminous signal lens with soft halo
        let lensCenter = CGPoint(x: rect.minX + 18, y: rect.midY)
        ctx.setFillColor(lightColor.withAlphaComponent(0.24 * urgentPulse).cgColor)
        ctx.fillEllipse(in: CGRect(x: lensCenter.x - 10, y: lensCenter.y - 10, width: 20, height: 20))
        ctx.setFillColor(lightColor.withAlphaComponent(0.95 * urgentPulse).cgColor)
        ctx.fillEllipse(in: CGRect(x: lensCenter.x - 6, y: lensCenter.y - 6, width: 12, height: 12))
        ctx.setFillColor(UIColor.white.withAlphaComponent(0.55).cgColor)
        ctx.fillEllipse(in: CGRect(x: lensCenter.x - 3, y: lensCenter.y - 4.2, width: 3.2, height: 3.2))

        // Right readout tailored per real-world state
        switch snapshot.state {
        case .countdown(_, let isExt):
            let secStr = sec.map { isExt ? "~\($0)" : "\($0)" } ?? "--"
            drawText(secStr, at: CGPoint(x: rect.minX + 33, y: rect.minY + 4),
                     font: hudNumFont(size: isExt ? 19 : 22),
                     color: isExt ? UIColor(white: 1, alpha: 0.88) : .white, align: .left)
            drawText("s", at: CGPoint(x: rect.maxX - 7, y: rect.maxY - 14),
                     font: .systemFont(ofSize: 9.5, weight: .bold), color: UIColor(white: 1, alpha: 0.62), align: .right)
            drawText(isExt ? "推算" : snapshot.color.label, at: CGPoint(x: rect.maxX - 7, y: rect.minY + 4),
                     font: .systemFont(ofSize: 8.5, weight: .bold),
                     color: isExt ? UIColor(red: 1, green: 200/255, blue: 80/255, alpha: 0.95) : lightColor,
                     align: .right)
        case .pass:
            drawText("通行", at: CGPoint(x: rect.minX + 35, y: rect.minY + 7),
                     font: .systemFont(ofSize: 16.5, weight: .bold), color: lightColor, align: .left)
            drawText("绿灯", at: CGPoint(x: rect.maxX - 7, y: rect.minY + 4),
                     font: .systemFont(ofSize: 8.5, weight: .bold), color: UIColor(white: 1, alpha: 0.58), align: .right)
        case .wait(let rounds):
            let title = rounds.map { "等\($0)轮" } ?? (snapshot.color == .amber ? "注意" : "等待")
            drawText(title, at: CGPoint(x: rect.minX + 34, y: rect.minY + 7),
                     font: .systemFont(ofSize: rounds != nil ? 15.5 : 16.5, weight: .bold),
                     color: snapshot.color == .amber ? lightColor : .white, align: .left)
            drawText(snapshot.color.label, at: CGPoint(x: rect.maxX - 7, y: rect.minY + 4),
                     font: .systemFont(ofSize: 8.5, weight: .bold), color: lightColor, align: .right)
        }
        ctx.restoreGState()
    }

    private enum RadarRiskTier {
        case offline, clear, normal, caution, danger, recede

        var color: UIColor {
            switch self {
            case .danger:  return UIColor(red: 1.0, green: 59/255, blue: 92/255, alpha: 1)
            case .caution: return UIColor(red: 1.0, green: 184/255, blue: 48/255, alpha: 1)
            case .normal:  return UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 1)
            case .clear:   return UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 1)
            case .recede:  return UIColor(red: 112/255, green: 135/255, blue: 166/255, alpha: 1)
            case .offline: return UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1)
            }
        }
    }

    private func radarTTC(_ target: RadarLD2451Target) -> Double {
        guard target.approaching, target.speedKmh > 0.5 else { return .infinity }
        return target.distanceM / (target.speedKmh / 3.6)
    }

    private func radarRisk(_ target: RadarLD2451Target) -> RadarRiskTier {
        guard target.approaching else { return .recede }
        let ttc = radarTTC(target)
        if ttc <= 3.0 || target.distanceM <= 15.0 { return .danger }
        if ttc <= 6.0 || target.distanceM <= 35.0 { return .caution }
        return .normal
    }

    private func formatRadarDirection(_ angleDeg: Double) -> String {
        let a = Int(angleDeg.rounded())
        if abs(a) <= 1 { return "正后 0°" }
        return (a < 0 ? "左 " : "右 ") + "\(abs(a))°"
    }

    private func drawTriangle(in ctx: CGContext, center: CGPoint, size: CGFloat, pointingUp: Bool,
                              fill: UIColor?, stroke: UIColor?, lineWidth: CGFloat = 1.5) {
        ctx.beginPath()
        if pointingUp {
            ctx.move(to: CGPoint(x: center.x, y: center.y - size))
            ctx.addLine(to: CGPoint(x: center.x - size * 0.88, y: center.y + size * 0.72))
            ctx.addLine(to: CGPoint(x: center.x + size * 0.88, y: center.y + size * 0.72))
        } else {
            ctx.move(to: CGPoint(x: center.x, y: center.y + size))
            ctx.addLine(to: CGPoint(x: center.x - size * 0.88, y: center.y - size * 0.72))
            ctx.addLine(to: CGPoint(x: center.x + size * 0.88, y: center.y - size * 0.72))
        }
        ctx.closePath()
        if let fill {
            ctx.setFillColor(fill.cgColor)
            if let stroke {
                ctx.setStrokeColor(stroke.cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.drawPath(using: .fillStroke)
            } else {
                ctx.fillPath()
            }
        } else if let stroke {
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokePath()
        }
    }

    /// Approved 1:1 3-zone 480×272 Fullscreen 24GHz Millimeter-Wave Radar UI
    /// respecting calibrated Ninebot N3 cutouts (topInset=35, hud=118×120, notchR=16).
    private func drawFullscreenRadar(in ctx: CGContext, w: CGFloat, h: CGFloat,
                                     config: ProjectionDisplayConfig,
                                     telemetry: NinebotTelemetrySnapshot,
                                     radar: RadarSnapshot,
                                     t: Double,
                                     now: TimeInterval) {
        let topY = CGFloat(config.clampedTopInset)
        let effH = max(1, h - topY)
        let hudW = CGFloat(config.clampedHUDWidth)
        let hudH = CGFloat(config.clampedHUDHeight)
        let notchR = CGFloat(config.clampedHUDNotchRadius)
        let hudX = w - hudW

        let isOnline = radar.connected && (radar.isSimulated || radar.updatedAt == 0 || (now - radar.updatedAt) <= 3.0)
        let ageMs: Int = (radar.updatedAt > 0 && now >= radar.updatedAt) ? min(999, Int((now - radar.updatedAt) * 1000)) : 80

        // Apply optional left/right mirror
        let mappedTargets: [RadarLD2451Target] = radar.targets.enumerated().map { idx, tr in
            var copy = tr
            if config.radarFlipX { copy.angleDeg = -copy.angleDeg }
            if copy.trackID == 0 { copy.trackID = UInt8(idx + 1) }
            return copy
        }

        let approaching = mappedTargets.filter { $0.approaching }.sorted { a, b in
            let ta = radarTTC(a), tb = radarTTC(b)
            if abs(ta - tb) > 0.35 { return ta < tb }
            return a.distanceM < b.distanceM
        }
        let primary = approaching.first
        let overallRisk: RadarRiskTier = !isOnline ? .offline : (primary.map { radarRisk($0) } ?? .clear)

        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: topY, width: w, height: effH))

        // 1. Deep obsidian graphite radial background
        let bgColors: [CGColor]
        switch overallRisk {
        case .danger:
            bgColors = [
                UIColor(red: 29/255, green: 17/255, blue: 34/255, alpha: 1).cgColor,
                UIColor(red: 12/255, green: 18/255, blue: 32/255, alpha: 1).cgColor,
                UIColor(red: 7/255, green: 11/255, blue: 19/255, alpha: 1).cgColor
            ]
        case .caution:
            bgColors = [
                UIColor(red: 26/255, green: 23/255, blue: 28/255, alpha: 1).cgColor,
                UIColor(red: 11/255, green: 19/255, blue: 34/255, alpha: 1).cgColor,
                UIColor(red: 7/255, green: 11/255, blue: 19/255, alpha: 1).cgColor
            ]
        default:
            bgColors = [
                UIColor(red: 15/255, green: 31/255, blue: 54/255, alpha: 1).cgColor,
                UIColor(red: 9/255, green: 18/255, blue: 33/255, alpha: 1).cgColor,
                UIColor(red: 6/255, green: 10/255, blue: 18/255, alpha: 1).cgColor
            ]
        }
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors as CFArray, locations: [0, 0.55, 1.0]) {
            ctx.drawRadialGradient(grad,
                                   startCenter: CGPoint(x: 110, y: topY + 26), startRadius: 10,
                                   endCenter: CGPoint(x: 110, y: topY + 120), endRadius: 260,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        // =========================================================
        // ZONE 1: LEFT REAR-VIEW RADAR FAN (x: 6..210, y: 40..264)
        // =========================================================
        let fanCX: CGFloat = 108
        let fanOY: CGFloat = topY + 22
        let maxR: CGFloat = min(166, effH - 70)
        let fovHalfDeg: Double = 15.0
        let spreadScale: Double = config.radarExpandFOV ? 2.4 : 1.0
        let visualHalfRad = CGFloat(fovHalfDeg * spreadScale * .pi / 180.0)
        let arcStart = CGFloat.pi / 2 - visualHalfRad
        let arcEnd = CGFloat.pi / 2 + visualHalfRad

        func project(_ distM: Double, _ angDeg: Double) -> (pt: CGPoint, outOfFov: Bool) {
            let clampedD = max(0.0, min(100.0, distM))
            let clampedA = max(-fovHalfDeg, min(fovHalfDeg, angDeg))
            let rad = CGFloat(clampedA * spreadScale * .pi / 180.0)
            let r = CGFloat(clampedD / 100.0) * maxR
            return (CGPoint(x: fanCX + sin(rad) * r, y: fanOY + cos(rad) * r), abs(angDeg) > fovHalfDeg)
        }

        let coneColor: UIColor = (overallRisk == .danger)
            ? UIColor(red: 1.0, green: 59/255, blue: 92/255, alpha: 1)
            : (overallRisk == .caution ? UIColor(red: 1.0, green: 184/255, blue: 48/255, alpha: 1)
                                       : UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 1))

        // Soft filled radar cone + inner 25m danger-zone tint when danger
        ctx.saveGState()
        ctx.beginPath()
        ctx.move(to: CGPoint(x: fanCX, y: fanOY))
        ctx.addArc(center: CGPoint(x: fanCX, y: fanOY), radius: maxR, startAngle: arcStart, endAngle: arcEnd, clockwise: false)
        ctx.closePath()
        ctx.clip()
        let coneCols: [CGColor] = [
            coneColor.withAlphaComponent(0.14).cgColor,
            coneColor.withAlphaComponent(0.06).cgColor,
            coneColor.withAlphaComponent(0.015).cgColor
        ]
        if let cg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: coneCols as CFArray, locations: [0, 0.5, 1.0]) {
            ctx.drawRadialGradient(cg, startCenter: CGPoint(x: fanCX, y: fanOY), startRadius: 4,
                                   endCenter: CGPoint(x: fanCX, y: fanOY), endRadius: maxR, options: [])
        }
        if overallRisk == .danger {
            ctx.setFillColor(RadarRiskTier.danger.color.withAlphaComponent(0.22).cgColor)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: fanCX, y: fanOY))
            ctx.addArc(center: CGPoint(x: fanCX, y: fanOY), radius: maxR * 0.25, startAngle: arcStart, endAngle: arcEnd, clockwise: false)
            ctx.closePath()
            ctx.fillPath()
        }
        if isOnline {
            let sweepFrac = CGFloat((t * 0.42).truncatingRemainder(dividingBy: 1.0))
            let sweepR = sweepFrac * maxR
            ctx.setStrokeColor(coneColor.withAlphaComponent((1.0 - sweepFrac) * 0.28).cgColor)
            ctx.setLineWidth(2.0)
            ctx.beginPath()
            ctx.addArc(center: CGPoint(x: fanCX, y: fanOY), radius: sweepR, startAngle: arcStart, endAngle: arcEnd, clockwise: false)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Radial azimuth lines (-15, -10, -5, 0, +5, +10, +15)
        for deg in [-15.0, -10.0, -5.0, 0.0, 5.0, 10.0, 15.0] {
            let rad = CGFloat(deg * spreadScale * .pi / 180.0)
            let ex = fanCX + sin(rad) * maxR
            let ey = fanOY + cos(rad) * maxR
            ctx.beginPath()
            ctx.move(to: CGPoint(x: fanCX, y: fanOY))
            ctx.addLine(to: CGPoint(x: ex, y: ey))
            if abs(deg) == 15.0 {
                ctx.setStrokeColor(UIColor(red: 56/255, green: 210/255, blue: 1.0, alpha: 0.36).cgColor)
                ctx.setLineWidth(1.15)
                ctx.setLineDash(phase: 0, lengths: [])
            } else if deg == 0.0 {
                ctx.setStrokeColor(UIColor(red: 148/255, green: 196/255, blue: 235/255, alpha: 0.22).cgColor)
                ctx.setLineWidth(1.0)
                ctx.setLineDash(phase: 0, lengths: [3, 4])
            } else {
                ctx.setStrokeColor(UIColor(red: 148/255, green: 196/255, blue: 235/255, alpha: 0.10).cgColor)
                ctx.setLineWidth(0.85)
                ctx.setLineDash(phase: 0, lengths: [2, 4])
            }
            ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])

        // Concentric distance rings: 25, 50, 75, 100m
        for distM in [25, 50, 75, 100] {
            let r = CGFloat(Double(distM) / 100.0) * maxR
            let isMajor = (distM == 50 || distM == 100)
            ctx.beginPath()
            ctx.addArc(center: CGPoint(x: fanCX, y: fanOY), radius: r, startAngle: arcStart, endAngle: arcEnd, clockwise: false)
            ctx.setStrokeColor(UIColor(red: 56/255, green: 210/255, blue: 1.0, alpha: isMajor ? 0.30 : 0.15).cgColor)
            ctx.setLineWidth(isMajor ? 1.1 : 0.85)
            ctx.setLineDash(phase: 0, lengths: isMajor ? [] : [2, 3])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            let labelCol = isMajor
                ? UIColor(red: 175/255, green: 220/255, blue: 248/255, alpha: 0.72)
                : UIColor(red: 130/255, green: 168/255, blue: 205/255, alpha: 0.48)
            drawText("\(distM)m", at: CGPoint(x: fanCX, y: fanOY + r - 11),
                     font: hudNumFont(size: 8.5), color: labelCol, align: .center)
        }

        // Azimuth ticks below 100m arc (-15°, 0°, +15°)
        let tickCol = UIColor(red: 148/255, green: 184/255, blue: 218/255, alpha: 0.62)
        drawText("0°", at: CGPoint(x: fanCX, y: fanOY + maxR + 3),
                 font: hudNumFont(size: 8.5), color: tickCol, align: .center)
        let leftEdge = project(100, -15).pt
        let rightEdge = project(100, 15).pt
        drawText("-15°", at: CGPoint(x: max(8, leftEdge.x - 4), y: leftEdge.y + 3),
                 font: hudNumFont(size: 8.5), color: tickCol, align: .left)
        drawText("+15°", at: CGPoint(x: min(208, rightEdge.x + 4), y: rightEdge.y + 3),
                 font: hudNumFont(size: 8.5), color: tickCol, align: .right)

        // Subtle forward headlight beam above own-vehicle chevron (spatial orientation anchor)
        ctx.saveGState()
        ctx.beginPath()
        ctx.move(to: CGPoint(x: fanCX, y: fanOY))
        ctx.addArc(center: CGPoint(x: fanCX, y: fanOY), radius: 22,
                   startAngle: -CGFloat.pi / 2 - 0.52, endAngle: -CGFloat.pi / 2 + 0.52, clockwise: false)
        ctx.closePath()
        ctx.clip()
        if let hl = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor(red: 56/255, green: 232/255, blue: 1, alpha: 0.30).cgColor,
                                        UIColor(red: 56/255, green: 232/255, blue: 1, alpha: 0).cgColor] as CFArray,
                               locations: [0, 1]) {
            ctx.drawRadialGradient(hl, startCenter: CGPoint(x: fanCX, y: fanOY - 3), startRadius: 2,
                                   endCenter: CGPoint(x: fanCX, y: fanOY - 16), endRadius: 20, options: [])
        }
        ctx.restoreGState()

        // Own vehicle chevron at apex
        ctx.setFillColor(UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 0.16).cgColor)
        ctx.fillEllipse(in: CGRect(x: fanCX - 9, y: fanOY - 9, width: 18, height: 18))
        drawTriangle(in: ctx, center: CGPoint(x: fanCX, y: fanOY - 0.5), size: 5.5, pointingUp: true,
                     fill: UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 1), stroke: .white, lineWidth: 1.3)

        // Draw targets (non-primary first, primary on top)
        var outOfFovCount = 0
        let orderedTargets = mappedTargets.sorted { a, b in
            let aIsP = (a == primary)
            let bIsP = (b == primary)
            if aIsP != bIsP { return !aIsP }
            return a.distanceM > b.distanceM
        }
        for tr in orderedTargets {
            let proj = project(tr.distanceM, tr.angleDeg)
            if proj.outOfFov { outOfFovCount += 1 }
            let col = radarRisk(tr).color
            let isPrimary = (tr == primary)

            if isPrimary {
                ctx.saveGState()
                ctx.beginPath()
                ctx.move(to: proj.pt)
                ctx.addLine(to: CGPoint(x: fanCX, y: fanOY + 8))
                ctx.setStrokeColor(col.withAlphaComponent(0.35).cgColor)
                ctx.setLineWidth(1.2)
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])

                let pulse = CGFloat((t * 2.2).truncatingRemainder(dividingBy: 1.0))
                let pr = 9.0 + pulse * 8.0
                ctx.setStrokeColor(col.withAlphaComponent((1.0 - pulse) * 0.70).cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: CGRect(x: proj.pt.x - pr, y: proj.pt.y - pr, width: pr * 2, height: pr * 2))

                ctx.setStrokeColor(col.withAlphaComponent(0.85).cgColor)
                ctx.setLineWidth(1.4)
                ctx.strokeEllipse(in: CGRect(x: proj.pt.x - 10.5, y: proj.pt.y - 10.5, width: 21, height: 21))
                ctx.restoreGState()
            }

            if tr.approaching {
                drawTriangle(in: ctx, center: proj.pt, size: isPrimary ? 6.2 : 5.0, pointingUp: true,
                             fill: col, stroke: isPrimary ? .white : nil, lineWidth: 1.4)
            } else {
                drawTriangle(in: ctx, center: proj.pt, size: 4.8, pointingUp: false,
                             fill: UIColor(red: 10/255, green: 16/255, blue: 28/255, alpha: 0.85), stroke: col, lineWidth: 1.5)
            }

            let labelOffset: CGFloat = isPrimary ? 13 : 8
            drawText("\(tr.trackID)", at: CGPoint(x: proj.pt.x + labelOffset, y: proj.pt.y - 5.5),
                     font: hudNumFont(size: isPrimary ? 10 : 9),
                     color: isPrimary ? .white : UIColor(red: 220/255, green: 235/255, blue: 250/255, alpha: 0.85),
                     align: .left)
        }

        // Bottom status bar inside Zone 1
        let statusY = h - 15
        let dotCol: UIColor = !isOnline
            ? UIColor(red: 1.0, green: 94/255, blue: 122/255, alpha: 1)
            : (overallRisk == .danger ? RadarRiskTier.danger.color
               : (overallRisk == .caution ? RadarRiskTier.caution.color : RadarRiskTier.clear.color))
        ctx.setFillColor(dotCol.cgColor)
        ctx.fillEllipse(in: CGRect(x: 12.5, y: statusY - 3.5, width: 7, height: 7))

        let linkText = isOnline ? "在线 \(ageMs)ms" : "等待 N3-RADAR"
        drawText(linkText, at: CGPoint(x: 24, y: statusY - 6),
                 font: .systemFont(ofSize: 10, weight: .semibold),
                 color: UIColor(red: 225/255, green: 236/255, blue: 248/255, alpha: 0.86), align: .left)

        let modeBadge = CGRect(x: 114, y: statusY - 8, width: 30, height: 16)
        ctx.setFillColor(UIColor(red: 56/255, green: 210/255, blue: 1.0, alpha: 0.14).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: modeBadge, cornerRadius: 4).cgPath)
        ctx.fillPath()
        drawText(config.radarExpandFOV ? "展开" : "原角", at: CGPoint(x: modeBadge.midX, y: statusY - 5.5),
                 font: .systemFont(ofSize: 8.5, weight: .bold),
                 color: UIColor(red: 124/255, green: 232/255, blue: 1.0, alpha: 1), align: .center)

        let cntTxt = outOfFovCount > 0 ? "目标 \(mappedTargets.count)(外\(outOfFovCount))" : "目标 \(mappedTargets.count)"
        drawText(cntTxt, at: CGPoint(x: 206, y: statusY - 6),
                 font: .systemFont(ofSize: 9.5, weight: .semibold),
                 color: UIColor(red: 165/255, green: 188/255, blue: 215/255, alpha: 0.85), align: .right)

        // Vertical hairline divider between Zone 1 and Zone 2
        ctx.setStrokeColor(UIColor(red: 148/255, green: 184/255, blue: 224/255, alpha: 0.16).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 214, y: topY + 10))
        ctx.addLine(to: CGPoint(x: 214, y: h - 10))
        ctx.strokePath()

        // =========================================================
        // ZONE 2: MIDDLE PRIMARY THREAT PANEL (x: 221..341, w: 120)
        // =========================================================
        let z2X: CGFloat = 221
        let z2W: CGFloat = min(120, max(96, (hudX - notchR) - z2X - 5))

        // 2a. Alert Status Pill
        let pillRect = CGRect(x: z2X, y: topY + 8, width: z2W, height: 24)
        let bannerText: String
        let bannerBg: UIColor
        let bannerBorder: UIColor
        let bannerFg: UIColor
        switch overallRisk {
        case .danger:
            bannerText = "快速逼近"
            bannerBg = RadarRiskTier.danger.color
            bannerBorder = UIColor(red: 1.0, green: 107/255, blue: 133/255, alpha: 1)
            bannerFg = .white
        case .caution:
            bannerText = "后方来车"
            bannerBg = RadarRiskTier.caution.color.withAlphaComponent(0.22)
            bannerBorder = RadarRiskTier.caution.color
            bannerFg = UIColor(red: 1.0, green: 209/255, blue: 102/255, alpha: 1)
        case .offline:
            bannerText = "等待雷达"
            bannerBg = UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.15)
            bannerBorder = UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.35)
            bannerFg = RadarRiskTier.offline.color
        default:
            bannerText = "后方安全"
            bannerBg = RadarRiskTier.clear.color.withAlphaComponent(0.14)
            bannerBorder = RadarRiskTier.clear.color.withAlphaComponent(0.45)
            bannerFg = RadarRiskTier.clear.color
        }
        ctx.setFillColor(bannerBg.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: 6).cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(bannerBorder.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: 6).cgPath)
        ctx.strokePath()
        drawText(bannerText, at: CGPoint(x: pillRect.midX, y: pillRect.minY + 4.5),
                 font: .systemFont(ofSize: 12.5, weight: .heavy), color: bannerFg, align: .center)

        // 2b. Center-balanced Hero Distance Readout + TTC Urgency Bar
        let distY = pillRect.maxY + 3
        let ttcVal = primary.map { radarTTC($0) } ?? .infinity
        if let primary {
            let pCol = radarRisk(primary).color
            drawText("\(Int(primary.distanceM.rounded()))",
                     at: CGPoint(x: z2X + z2W * 0.46, y: distY),
                     font: hudNumFont(size: 46),
                     color: pCol, align: .center)
            drawText("m",
                     at: CGPoint(x: z2X + z2W * 0.74, y: distY + 26),
                     font: hudNumFont(size: 14),
                     color: UIColor(red: 200/255, green: 218/255, blue: 238/255, alpha: 0.76), align: .left)

            // Live TTC urgency hairline bar right beneath distance
            let uBar = CGRect(x: z2X + 2, y: distY + 51, width: z2W - 4, height: 3.5)
            ctx.setFillColor(UIColor(white: 1, alpha: 0.12).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: uBar, cornerRadius: 1.75).cgPath)
            ctx.fillPath()
            let urgency = CGFloat(min(1.0, max(0.08, 1.0 - min(8.0, ttcVal) / 8.0)))
            ctx.setFillColor(pCol.cgColor)
            ctx.addPath(UIBezierPath(roundedRect: CGRect(x: uBar.minX, y: uBar.minY, width: uBar.width * urgency, height: uBar.height), cornerRadius: 1.75).cgPath)
            ctx.fillPath()
        } else {
            let dashCol = isOnline
                ? UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 0.55)
                : UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.60)
            drawText("--", at: CGPoint(x: z2X + z2W / 2, y: distY + 2),
                     font: hudNumFont(size: 42), color: dashCol, align: .center)
        }

        // 2c. Key-Value Telemetry Rows (接近 / 闭合 / 方位)
        let rowStartY = distY + 60
        let rowStep: CGFloat = 19.5
        let pRiskCol = primary.map { radarRisk($0).color } ?? .white
        let keyCol = UIColor(red: 150/255, green: 172/255, blue: 200/255, alpha: 0.78)
        let valDefault = UIColor(red: 230/255, green: 237/255, blue: 247/255, alpha: 1)

        let spdValStr = primary.map { "\(Int($0.speedKmh.rounded())) km/h" } ?? "--"
        let spdValCol = (primary != nil && primary!.speedKmh >= 30) ? pRiskCol : valDefault
        let ttcValStr = (primary != nil && ttcVal.isFinite && ttcVal < 99) ? String(format: "%.1f s", ttcVal) : "--"
        let ttcValCol = ttcVal <= 3.0 ? RadarRiskTier.danger.color : (ttcVal <= 6.0 ? RadarRiskTier.caution.color : valDefault)
        let dirValStr = primary.map { formatRadarDirection($0.angleDeg) } ?? "--"

        let metricRows: [(String, String, UIColor)] = [
            ("接近", spdValStr, spdValCol),
            ("闭合", ttcValStr, ttcValCol),
            ("方位", dirValStr, valDefault)
        ]
        for (idx, row) in metricRows.enumerated() {
            let y = rowStartY + CGFloat(idx) * rowStep
            drawText(row.0, at: CGPoint(x: z2X + 2, y: y),
                     font: .systemFont(ofSize: 11, weight: .semibold), color: keyCol, align: .left)
            drawText(row.1, at: CGPoint(x: z2X + z2W - 2, y: y - 1),
                     font: hudNumFont(size: 13.5), color: row.2, align: .right)
        }

        // Divider before multi-target list
        let listTop = rowStartY + CGFloat(metricRows.count) * rowStep + 2
        ctx.setStrokeColor(UIColor(red: 148/255, green: 184/255, blue: 224/255, alpha: 0.16).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: z2X, y: listTop))
        ctx.addLine(to: CGPoint(x: z2X + z2W, y: listTop))
        ctx.strokePath()

        // 2d. Compact Multi-Target Mini-List (top 3 nearest)
        let listY0 = listTop + 6
        if !isOnline {
            drawText("请开启尾部 ESP32-C3", at: CGPoint(x: z2X + z2W / 2, y: listY0 + 12),
                     font: .systemFont(ofSize: 10.5, weight: .semibold),
                     color: UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.72), align: .center)
            drawText("BLE: N3-RADAR", at: CGPoint(x: z2X + z2W / 2, y: listY0 + 30),
                     font: .systemFont(ofSize: 9.5, weight: .semibold),
                     color: UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.45), align: .center)
        } else if mappedTargets.isEmpty {
            drawText("后方 100m 畅通", at: CGPoint(x: z2X + z2W / 2, y: listY0 + 12),
                     font: .systemFont(ofSize: 11, weight: .semibold),
                     color: RadarRiskTier.clear.color.withAlphaComponent(0.85), align: .center)
            drawText("LD2451 24GHz 监测中", at: CGPoint(x: z2X + z2W / 2, y: listY0 + 30),
                     font: .systemFont(ofSize: 9.5, weight: .semibold),
                     color: UIColor(red: 148/255, green: 184/255, blue: 218/255, alpha: 0.50), align: .center)
        } else {
            let nearestThree = mappedTargets.sorted { $0.distanceM < $1.distanceM }.prefix(3)
            for (idx, tr) in nearestThree.enumerated() {
                let y = listY0 + CGFloat(idx) * 18.5
                let col = radarRisk(tr).color
                if tr == primary {
                    let hiRect = CGRect(x: z2X - 2, y: y - 2, width: z2W + 4, height: 17.5)
                    ctx.setFillColor(col.withAlphaComponent(0.15).cgColor)
                    ctx.addPath(UIBezierPath(roundedRect: hiRect, cornerRadius: 4.5).cgPath)
                    ctx.fillPath()
                }
                let badge = CGRect(x: z2X, y: y, width: 15, height: 14)
                ctx.setFillColor(col.cgColor)
                ctx.addPath(UIBezierPath(roundedRect: badge, cornerRadius: 3.5).cgPath)
                ctx.fillPath()
                drawText("\(tr.trackID)", at: CGPoint(x: badge.midX, y: y + 0.5),
                         font: hudNumFont(size: 9.5),
                         color: tr.approaching ? UIColor(red: 7/255, green: 11/255, blue: 19/255, alpha: 1) : .white,
                         align: .center)
                drawText("\(Int(tr.distanceM.rounded()))m", at: CGPoint(x: z2X + 20, y: y),
                         font: hudNumFont(size: 11), color: valDefault, align: .left)
                drawText(formatRadarDirection(tr.angleDeg), at: CGPoint(x: z2X + z2W - 14, y: y + 0.5),
                         font: hudNumFont(size: 10),
                         color: UIColor(red: 165/255, green: 188/255, blue: 215/255, alpha: 0.85), align: .right)
                drawText(tr.approaching ? "▲" : "▽", at: CGPoint(x: z2X + z2W - 1, y: y + 1),
                         font: .boldSystemFont(ofSize: 9), color: col, align: .right)
            }
        }

        // =========================================================
        // ZONE 3: TOP-RIGHT L-CUTOUT + BOTTOM-RIGHT STATUS CARD
        // =========================================================
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fill(CGRect(x: hudX, y: topY, width: hudW, height: hudH))
        if notchR > 0 {
            let notchCY = topY + hudH * 0.46
            ctx.fillEllipse(in: CGRect(x: hudX - notchR, y: notchCY - notchR, width: notchR * 2, height: notchR * 2))
        }

        let brY = topY + hudH + 4
        let brH = h - brY - 4
        if brH >= 64 {
            let radStart = (overallRisk == .danger)
                ? RadarRiskTier.danger.color
                : (overallRisk == .caution ? RadarRiskTier.caution.color : UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 1))
            let radEnd = (overallRisk == .danger)
                ? UIColor(red: 1.0, green: 140/255, blue: 92/255, alpha: 1)
                : UIColor(red: 167/255, green: 139/255, blue: 250/255, alpha: 1)
            drawBottomRightPowerArcGauge(
                in: ctx,
                rect: CGRect(x: hudX + 2, y: brY, width: hudW - 4, height: brH),
                telemetry: telemetry,
                radar: radar,
                accentStart: radStart,
                accentEnd: radEnd,
                t: t,
                now: now
            )
        }

        // =========================================================
        // PERIPHERAL EDGE ALERT GLOW ON DANGER
        // =========================================================
        if overallRisk == .danger, let primary {
            let pulse = CGFloat(0.55 + 0.45 * sin(t * 9.0))
            let red = RadarRiskTier.danger.color
            if primary.angleDeg < -3,
               let lg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [red.withAlphaComponent(0.72 * pulse).cgColor, red.withAlphaComponent(0).cgColor] as CFArray,
                                   locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: topY, width: 18, height: effH))
                ctx.drawLinearGradient(lg, start: CGPoint(x: 0, y: topY), end: CGPoint(x: 18, y: topY), options: [])
                ctx.restoreGState()
            } else if primary.angleDeg > 3,
                      let rg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                          colors: [red.withAlphaComponent(0.72 * pulse).cgColor, red.withAlphaComponent(0).cgColor] as CFArray,
                                          locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: w - 18, y: topY + hudH, width: 18, height: max(1, effH - hudH)))
                ctx.drawLinearGradient(rg, start: CGPoint(x: w, y: topY + hudH), end: CGPoint(x: w - 18, y: topY + hudH), options: [])
                ctx.restoreGState()
            }
            if let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [red.withAlphaComponent(0.65 * pulse).cgColor, red.withAlphaComponent(0).cgColor] as CFArray,
                                   locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: h - 14, width: w, height: 14))
                ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h - 14), options: [])
                ctx.restoreGState()
            }
        }

        ctx.restoreGState()
    }

    /// Simulated Ninebot N3 native top status bar + right speed floating box + protruding D semicircle
    /// for realistic offline preview on iPhone.
    private func drawSimulatedNativeNinebotMask(in ctx: CGContext, w: CGFloat, h: CGFloat,
                                                config: ProjectionDisplayConfig,
                                                telemetry: NinebotTelemetrySnapshot) {
        let topY = CGFloat(config.clampedTopInset)
        let hudW = CGFloat(config.clampedHUDWidth)
        let hudH = CGFloat(config.clampedHUDHeight)
        let notchR = CGFloat(config.clampedHUDNotchRadius)
        let hudX = w - hudW

        ctx.saveGState()
        if topY > 0 {
            drawText("\(Self.hhmmFormatter.string(from: Date()))  ᛒ", at: CGPoint(x: 12, y: max(4, (topY - 12) * 0.5)),
                     font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                     color: UIColor(white: 1, alpha: 0.70), align: .left)

            let batBadge = CGRect(x: w - 96, y: max(4, (topY - 18) * 0.5), width: 28, height: 18)
            ctx.setFillColor(UIColor(red: 107/255, green: 203/255, blue: 61/255, alpha: 1).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: batBadge, cornerRadius: 4).cgPath)
            ctx.fillPath()
            drawText("\(telemetry.batteryPercent)", at: CGPoint(x: batBadge.midX, y: batBadge.minY + 2),
                     font: .systemFont(ofSize: 11, weight: .heavy), color: UIColor(red: 10/255, green: 20/255, blue: 5/255, alpha: 1), align: .center)
            drawText("\(Int(telemetry.remainingRangeKm.rounded()))km", at: CGPoint(x: w - 62, y: batBadge.minY + 2),
                     font: .systemFont(ofSize: 11, weight: .semibold), color: UIColor(white: 1, alpha: 0.90), align: .left)
        }

        let box = CGRect(x: hudX + 6, y: topY + 2, width: max(20, hudW - 10), height: max(20, hudH - 4))
        ctx.setFillColor(UIColor(red: 38/255, green: 42/255, blue: 50/255, alpha: 0.90).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 8).cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor(red: 1, green: 193/255, blue: 7/255, alpha: 0.55).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 8).cgPath)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        if notchR > 0 {
            let notchCY = topY + hudH * 0.46
            let r = notchR - 1
            let circle = CGRect(x: hudX - r, y: notchCY - r, width: r * 2, height: r * 2)
            ctx.setFillColor(UIColor(red: 56/255, green: 130/255, blue: 214/255, alpha: 0.92).cgColor)
            ctx.fillEllipse(in: circle)
            ctx.setStrokeColor(UIColor(red: 1, green: 193/255, blue: 7/255, alpha: 0.55).cgColor)
            ctx.setLineDash(phase: 0, lengths: [3, 2])
            ctx.strokeEllipse(in: circle)
            ctx.setLineDash(phase: 0, lengths: [])
            drawText("D", at: CGPoint(x: hudX, y: notchCY - 7.5),
                     font: .systemFont(ofSize: 13, weight: .heavy), color: .white, align: .center)
        }

        let spdText = telemetry.speedKmh < 1 ? "P" : "\(Int(telemetry.speedKmh.rounded()))"
        drawText(spdText, at: CGPoint(x: box.midX, y: box.minY + 34),
                 font: .monospacedDigitSystemFont(ofSize: 44, weight: .heavy), color: .white, align: .center)
        drawText("原厂速度窗(模拟)", at: CGPoint(x: box.midX, y: box.maxY - 16),
                 font: .systemFont(ofSize: 8.5, weight: .semibold),
                 color: UIColor(red: 1, green: 193/255, blue: 7/255, alpha: 0.80), align: .center)
        ctx.restoreGState()
    }

    /// Computes the ambient top-bar gradient colors matching the active screen theme or radar risk state.
    private func ambientTopColors(for mode: ProjectionDisplayMode,
                                  config: ProjectionDisplayConfig,
                                  radar: RadarSnapshot,
                                  now: TimeInterval) -> (left: UIColor, right: UIColor) {
        switch mode {
        case .wallpaper:
            if config.customWallpaperPath == nil && config.wallpaperTheme == .asuka {
                return (
                    UIColor(red: 138/255, green: 52/255, blue: 34/255, alpha: 0.96),
                    UIColor(red: 58/255, green: 28/255, blue: 28/255, alpha: 0.96)
                )
            }
            if config.customWallpaperPath == nil && config.wallpaperTheme == .zeroTwo {
                return (
                    UIColor(red: 24/255, green: 96/255, blue: 118/255, alpha: 0.96),
                    UIColor(red: 14/255, green: 48/255, blue: 68/255, alpha: 0.96)
                )
            }
            return (
                UIColor(red: 20/255, green: 62/255, blue: 108/255, alpha: 0.96),
                UIColor(red: 14/255, green: 34/255, blue: 62/255, alpha: 0.96)
            )
        case .radar:
            let approaching = radar.targets.filter { $0.approaching }
            let primary = approaching.min { radarTTC($0) < radarTTC($1) }
            let tier: RadarRiskTier = primary.map { radarRisk($0) } ?? .clear
            switch tier {
            case .danger:
                return (
                    UIColor(red: 78/255, green: 18/255, blue: 34/255, alpha: 0.96),
                    UIColor(red: 28/255, green: 14/255, blue: 26/255, alpha: 0.96)
                )
            case .caution:
                return (
                    UIColor(red: 74/255, green: 50/255, blue: 16/255, alpha: 0.96),
                    UIColor(red: 24/255, green: 20/255, blue: 30/255, alpha: 0.96)
                )
            default:
                return (
                    UIColor(red: 15/255, green: 36/255, blue: 62/255, alpha: 0.96),
                    UIColor(red: 10/255, green: 20/255, blue: 36/255, alpha: 0.96)
                )
            }
        case .carPlay:
            return (
                UIColor(red: 22/255, green: 34/255, blue: 54/255, alpha: 0.96),
                UIColor(red: 16/255, green: 24/255, blue: 38/255, alpha: 0.96)
            )
        }
    }

    /// Renders the ambient-colored 35px top bar (with a soft 10px downward feather into content — zero harsh seam)
    /// + sleek Dynamic-Island style live Weather & Temp pill (`x: 184..352`).
    private func drawAmbientTopBar(in ctx: CGContext, w: CGFloat, topY: CGFloat, leftColor: UIColor, rightColor: UIColor) {
        WeatherStatusStore.shared.startIfNeeded()

        ctx.saveGState()
        let barRect = CGRect(x: 0, y: 0, width: w, height: topY)
        ctx.saveGState()
        ctx.clip(to: barRect)

        let colors: [CGColor] = [
            leftColor.cgColor,
            rightColor.cgColor,
            UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 0.94).cgColor
        ]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.62, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: w, y: 0), options: [])
        }
        ctx.restoreGState()

        // Soft 10px downward vignette feather below topY so the top bar melts organically into the screen
        if let fg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor(red: 6/255, green: 9/255, blue: 16/255, alpha: 0.30).cgColor,
                                        UIColor(red: 6/255, green: 9/255, blue: 16/255, alpha: 0.0).cgColor] as CFArray,
                               locations: [0, 1]) {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: topY, width: w, height: 10))
            ctx.drawLinearGradient(fg, start: CGPoint(x: 0, y: topY), end: CGPoint(x: 0, y: topY + 10), options: [])
            ctx.restoreGState()
        }

        // Weather & Temperature pill in middle-right open space (x: 184..352, keeping clean system font as requested)
        let weather = WeatherStatusStore.shared.current
        if weather.isLoaded, topY >= 24 {
            let pillH: CGFloat = min(22, topY - 9)
            let pillY = (topY - pillH) * 0.5
            let pillRect = CGRect(x: 184, y: pillY, width: 168, height: pillH)
            ctx.setFillColor(UIColor(white: 0, alpha: 0.28).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: pillH * 0.5).cgPath)
            ctx.fillPath()
            ctx.setStrokeColor(UIColor(white: 1, alpha: 0.16).cgColor)
            ctx.setLineWidth(0.75)
            ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: pillH * 0.5).cgPath)
            ctx.strokePath()

            drawText(weather.symbol, at: CGPoint(x: pillRect.minX + 10, y: pillRect.minY + 3.5),
                     font: .boldSystemFont(ofSize: 11.5),
                     color: UIColor(red: 1.0, green: 209/255, blue: 102/255, alpha: 1), align: .left)
            drawText(weather.compactDisplay, at: CGPoint(x: pillRect.minX + 27, y: pillRect.minY + 4),
                     font: .systemFont(ofSize: 11, weight: .semibold), color: UIColor(white: 1, alpha: 0.94), align: .left)
        }
        ctx.restoreGState()
    }

    /// Proposal A v2 (Flagship Precision Dial): Frameless Dynamic Power Arc Gauge with 13 outer watch-dial ticks,
    /// luminous gliding leading-edge tip dot, frame-rate-independent smoothing, and color-disciplined radar pill.
    private func drawBottomRightPowerArcGauge(in ctx: CGContext, rect: CGRect,
                                              telemetry: NinebotTelemetrySnapshot,
                                              radar: RadarSnapshot,
                                              accentStart: UIColor,
                                              accentEnd: UIColor,
                                              t: Double,
                                              now: TimeInterval) {
        let hasPower = telemetry.hasPower || telemetry.isSimulated
        let smoothedW = hasPower ? advanceSmoothedPower(targetW: telemetry.powerWatts, now: now) : 0
        let isRegen = smoothedW < -30
        let frac: CGFloat = hasPower
            ? CGFloat(min(1.0, max(0.0, isRegen ? (abs(smoothedW) / 1000.0) : (smoothedW / 4000.0))))
            : 0

        let cx = rect.midX
        let pillH: CGFloat = 17
        let gaugeAreaH = rect.height - pillH - 6
        let cy = rect.minY + gaugeAreaH * 0.55
        let radius = min(rect.width * 0.33, gaugeAreaH * 0.42, 34)

        let startA: CGFloat = 0.78 * .pi
        let endA: CGFloat = 2.22 * .pi
        let sweepSpan = endA - startA

        // Soft frameless radial ambient halo behind dial
        let glowColor = isRegen ? UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 0.16)
                                : accentStart.withAlphaComponent(0.10)
        if let rg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [glowColor.cgColor, UIColor.clear.cgColor] as CFArray,
                               locations: [0, 1]) {
            ctx.drawRadialGradient(rg, startCenter: CGPoint(x: cx, y: cy), startRadius: 4,
                                   endCenter: CGPoint(x: cx, y: cy), endRadius: radius + 16, options: [])
        }

        // 13 subtle outer watch-dial tick marks (Porsche / Ducati precision aesthetic)
        ctx.saveGState()
        for i in 0...12 {
            let a = startA + (CGFloat(i) / 12.0) * sweepSpan
            let isMajor = (i % 3 == 0)
            let r0 = radius + (isMajor ? 5.2 : 6.2)
            let r1 = radius + (isMajor ? 8.8 : 8.0)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: cx + cos(a) * r0, y: cy + sin(a) * r0))
            ctx.addLine(to: CGPoint(x: cx + cos(a) * r1, y: cy + sin(a) * r1))
            ctx.setStrokeColor(UIColor(white: 1, alpha: isMajor ? 0.34 : 0.14).cgColor)
            ctx.setLineWidth(isMajor ? 1.15 : 0.8)
            ctx.strokePath()
        }

        // Background track arc
        ctx.setLineCap(.round)
        ctx.setLineWidth(5.5)
        ctx.setStrokeColor(UIColor(white: 1, alpha: 0.12).cgColor)
        ctx.beginPath()
        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: startA, endAngle: endA, clockwise: false)
        ctx.strokePath()

        // Active smooth power arc + luminous leading-edge needle tip
        if frac > 0.008 {
            let activeA = isRegen ? (endA - sweepSpan * frac) : (startA + sweepSpan * frac)
            let arcPath = UIBezierPath(arcCenter: CGPoint(x: cx, y: cy), radius: radius,
                                       startAngle: isRegen ? activeA : startA,
                                       endAngle: isRegen ? endA : activeA,
                                       clockwise: true)
            let stroked = arcPath.cgPath.copy(strokingWithWidth: 6.0, lineCap: .round, lineJoin: .round, miterLimit: 2)
            ctx.saveGState()
            ctx.addPath(stroked)
            ctx.clip()
            let gradCols: [CGColor] = isRegen
                ? [UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 1).cgColor,
                   UIColor(red: 56/255, green: 232/255, blue: 1.0, alpha: 1).cgColor]
                : (frac > 0.80
                   ? [accentStart.cgColor, UIColor(red: 1.0, green: 59/255, blue: 92/255, alpha: 1).cgColor]
                   : [accentStart.cgColor, accentEnd.cgColor])
            if let ag = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradCols as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    ag,
                    start: CGPoint(x: cx - radius - 4, y: cy),
                    end: CGPoint(x: cx + radius + 4, y: cy),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            ctx.restoreGState()

            // Luminous gliding leading-edge tip dot
            let tipX = cx + cos(activeA) * radius
            let tipY = cy + sin(activeA) * radius
            let tipHalo = isRegen ? UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 0.36)
                                  : UIColor(white: 1, alpha: 0.30)
            ctx.setFillColor(tipHalo.cgColor)
            ctx.fillEllipse(in: CGRect(x: tipX - 5.2, y: tipY - 5.2, width: 10.4, height: 10.4))
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: tipX - 2.5, y: tipY - 2.5, width: 5.0, height: 5.0))
        }
        ctx.restoreGState()

        // Center Chakra Petch power readout (clean unit hierarchy)
        let valStr: String
        let unitStr: String
        if !hasPower {
            valStr = "--"
            unitStr = "kW"
        } else if abs(smoothedW) >= 1000 {
            valStr = String(format: "%.1f", smoothedW / 1000.0)
            unitStr = isRegen ? "kW REGEN" : "kW"
        } else {
            valStr = "\(Int(smoothedW.rounded()))"
            unitStr = isRegen ? "W REGEN" : "W"
        }
        drawText(valStr, at: CGPoint(x: cx, y: cy - 16),
                 font: hudNumFont(size: 22), color: .white, align: .center)
        let subCol = isRegen ? UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 0.92)
                             : UIColor(white: 1, alpha: 0.54)
        drawText(unitStr, at: CGPoint(x: cx, y: cy + 8),
                 font: .systemFont(ofSize: 8.2, weight: .bold), color: subCol, align: .center)

        // Color-disciplined bottom radar micro-pill (quiet translucent dark glass when safe, vivid red ONLY on real threat)
        let nearest = radar.approachingTargets.first
        let pulse = CGFloat(0.55 + 0.45 * sin(t * 8.0))
        let pillW = min(88, rect.width - 12)
        let pill = CGRect(x: cx - pillW * 0.5, y: rect.maxY - pillH - 2, width: pillW, height: pillH)
        if let n = nearest {
            ctx.setFillColor(UIColor(red: 1.0, green: 59/255, blue: 92/255, alpha: 0.65 + pulse * 0.30).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: pill, cornerRadius: pillH * 0.5).cgPath)
            ctx.fillPath()
            drawText("▲ 来车 \(Int(n.distanceM.rounded()))m", at: CGPoint(x: pill.midX, y: pill.minY + 2.5),
                     font: hudNumFont(size: 10), color: .white, align: .center)
        } else {
            ctx.setFillColor(UIColor(white: 1, alpha: 0.07).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: pill, cornerRadius: pillH * 0.5).cgPath)
            ctx.fillPath()
            ctx.setStrokeColor(UIColor(white: 1, alpha: 0.12).cgColor)
            ctx.setLineWidth(0.7)
            ctx.addPath(UIBezierPath(roundedRect: pill, cornerRadius: pillH * 0.5).cgPath)
            ctx.strokePath()

            let dotCol = radar.connected ? UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 1)
                                         : UIColor(white: 1, alpha: 0.42)
            ctx.setFillColor(dotCol.cgColor)
            ctx.fillEllipse(in: CGRect(x: pill.minX + 10, y: pill.midY - 2.6, width: 5.2, height: 5.2))
            drawText(radar.connected ? "后方安全" : "雷达待机", at: CGPoint(x: pill.midX + 4, y: pill.minY + 3),
                     font: .systemFont(ofSize: 9, weight: .semibold),
                     color: UIColor(red: 220/255, green: 236/255, blue: 248/255, alpha: 0.80), align: .center)
        }
    }

    private func drawCalibrationRuler(in ctx: CGContext, w: CGFloat, h: CGFloat, config: ProjectionDisplayConfig) {
        let topY = CGFloat(config.clampedTopInset)
        let hudW = CGFloat(config.clampedHUDWidth)
        let hudH = CGFloat(config.clampedHUDHeight)
        let notchR = CGFloat(config.clampedHUDNotchRadius)
        let hudX = w - hudW

        ctx.saveGState()
        ctx.setStrokeColor(UIColor(red: 0, green: 1, blue: 160/255, alpha: 0.42).cgColor)
        ctx.setLineWidth(1)
        for x in stride(from: CGFloat(20), to: w, by: 20) {
            ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: h))
        }
        for y in stride(from: CGFloat(20), to: h, by: 20) {
            ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: w, y: y))
        }
        ctx.strokePath()

        ctx.setStrokeColor(UIColor(red: 0, green: 1, blue: 157/255, alpha: 1).cgColor)
        ctx.setLineWidth(2)
        if topY > 0 { ctx.stroke(CGRect(x: 1, y: 1, width: w - 2, height: topY - 1)) }
        if hudW > 0 && hudH > 0 { ctx.stroke(CGRect(x: hudX + 1, y: topY + 1, width: hudW - 2, height: hudH - 2)) }
        if notchR > 0 {
            let notchCY = topY + hudH * 0.46
            ctx.strokeEllipse(in: CGRect(x: hudX - notchR, y: notchCY - notchR, width: notchR * 2, height: notchR * 2))
        }

        let tagRect = CGRect(x: 8, y: topY + 6, width: 235, height: 18)
        ctx.setFillColor(UIColor(white: 0, alpha: 0.82).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: tagRect, cornerRadius: 4).cgPath)
        ctx.fillPath()
        drawText("TOP=\(Int(topY)) HUD=\(Int(hudW))x\(Int(hudH)) R=\(Int(notchR))",
                 at: CGPoint(x: tagRect.minX + 6, y: tagRect.minY + 2.5),
                 font: .monospacedSystemFont(ofSize: 10.5, weight: .bold),
                 color: UIColor(red: 0, green: 1, blue: 157/255, alpha: 1), align: .left)
        ctx.restoreGState()
    }

    private func drawToast(_ text: String, centerX: CGFloat, topY: CGFloat, in ctx: CGContext) {
        let rect = CGRect(x: centerX - 96, y: topY, width: 192, height: 24)
        ctx.setFillColor(UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 0.92).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 12).cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor(red: 126/255, green: 232/255, blue: 1, alpha: 0.85).cgColor)
        ctx.setLineWidth(1.2)
        ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 12).cgPath)
        ctx.strokePath()
        drawText(text, at: CGPoint(x: rect.midX, y: rect.minY + 4.5),
                 font: .boldSystemFont(ofSize: 11), color: .white, align: .center)
    }

    private func powerColor(_ power: Int, accent: UIColor) -> UIColor {
        if power < -30 { return UIColor(red: 50/255, green: 245/255, blue: 160/255, alpha: 1) }
        let ratio = min(1.0, max(0.0, Double(power) / 4000.0))
        if ratio < 0.55 { return accent }
        if ratio < 0.80 { return UIColor(red: 1, green: 200/255, blue: 69/255, alpha: 1) }
        return UIColor(red: 1, green: 66/255, blue: 104/255, alpha: 1)
    }

    private func drawText(_ text: String, at point: CGPoint, font: UIFont, color: UIColor, align: NSTextAlignment) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let ns = text as NSString
        let size = ns.size(withAttributes: attrs)
        let x: CGFloat
        switch align {
        case .center: x = point.x - size.width * 0.5
        case .right:  x = point.x - size.width
        default:      x = point.x
        }
        ns.draw(at: CGPoint(x: x, y: point.y), withAttributes: attrs)
    }
    #endif
}
