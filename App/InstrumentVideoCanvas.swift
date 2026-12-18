import CoreImage
import CoreVideo
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// Streamlined GPU-accelerated canvas dedicated to Ninebot 4.3" (480×272) JPEG projection
/// and pixel-identical in-app live simulator preview.
final class InstrumentVideoCanvas {
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    /// Software CIContext is required on iOS because Metal GPU work is forbidden while the app runs
    /// in the background / lock screen (when the rider locks the iPhone in their pocket).
    private lazy var compositor = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private let wallpaperRenderer = DynamicWallpaperRenderer()
    private let ambientSampler = AmbientColorSampler()
    private var cachedJPEG: Data?
    private var cachedBounds: CGRect?

    /// Pure fullscreen 480×272 CarPlay JPEG renderer for Ninebot N3 4.3" (v19).
    /// Wallpaper and radar video projection from iPhone are completely removed — Asuka OS 2.1 renders
    /// native 24 FPS wallpaper & 24GHz radar on the instrument, while Ninebot_4.3 streams clean fullscreen CarPlay only.
    func jpegNinebot43(_ carPlayImage: CVPixelBuffer?,
                       in bounds: CGRect,
                       refresh: Bool,
                       mode: ProjectionDisplayMode,
                       config: ProjectionDisplayConfig,
                       telemetry: NinebotTelemetrySnapshot,
                       radar: RadarSnapshot,
                       toast: String?,
                       now: TimeInterval) -> Data? {
        let quality = config.clampedJPEGQuality

        guard let carPlayImage else {
            // Clean black 480×272 standby frame while waiting for the first CarPlay IDR keyframe.
            if let cached = cachedJPEG, cachedBounds == bounds { return cached }
            let blank = CIImage(color: .black).cropped(to: bounds)
            let data = compositor.jpegRepresentation(
                of: blank,
                colorSpace: Self.rgbColorSpace,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
            )
            cachedJPEG = data
            cachedBounds = bounds
            return data
        }

        if !refresh, let cached = cachedJPEG, cachedBounds == bounds {
            return cached
        }

        let outputImage = fittedCarPlayCanvas(carPlayImage, in: bounds, config: config)
        let data = compositor.jpegRepresentation(
            of: outputImage,
            colorSpace: Self.rgbColorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
        )
        cachedJPEG = data
        cachedBounds = bounds
        return data
    }

    #if canImport(UIKit)
    /// Pixel-identical 480×272 offline preview for Dynamic Wallpaper and Fullscreen Radar.
    func renderNinebot43SimulatorUIImage(mode: ProjectionDisplayMode,
                                         config: ProjectionDisplayConfig,
                                         telemetry: NinebotTelemetrySnapshot,
                                         radar: RadarSnapshot,
                                         toast: String?,
                                         showNativeOverlay: Bool,
                                         now: TimeInterval) -> UIImage {
        return wallpaperRenderer.renderSimulatorUIImage(
            mode: mode == .radar ? .radar : .wallpaper,
            config: config,
            telemetry: telemetry,
            radar: radar,
            toast: toast,
            showNativeOverlay: showNativeOverlay,
            scale: 2.0,
            now: now
        )
    }
    #endif

    /// Fits CarPlay strictly into the calibrated safe area below `topInset` and left of `effectiveRightInset`.
    private func fittedCarPlayCanvas(_ image: CVPixelBuffer, in bounds: CGRect, config: ProjectionDisplayConfig) -> CIImage {
        let safeTop = CGFloat(min(config.clampedTopInset, Int(bounds.height) - 80))
        let safeRight = config.avoidRightHUDInCarPlay ? CGFloat(min(config.effectiveRightInset, Int(bounds.width) - 160)) : 0
        let targetW = max(1, bounds.width - safeRight)
        let targetH = max(1, bounds.height - safeTop)

        let source = CIImage(cvPixelBuffer: image)
        let scale = min(targetW / source.extent.width, targetH / source.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let positioned = scaled.transformed(by: CGAffineTransform(
            translationX: (targetW - scaled.extent.width) / 2,
            y: (targetH - scaled.extent.height) / 2))
        return positioned.composited(over: CIImage(color: .black)).cropped(to: bounds)
    }
}
