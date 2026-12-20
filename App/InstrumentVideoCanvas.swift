import CoreImage
import CoreVideo
import Foundation
import ImageIO
import VideoToolbox
#if canImport(UIKit)
import UIKit
#endif

/// Streamlined low-latency canvas dedicated to Ninebot 4.3" (480×272) JPEG projection
/// and pixel-identical in-app live simulator preview.
final class InstrumentVideoCanvas {
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    /// Software CIContext fallback (Metal GPU work is forbidden while the app runs in background/lock screen).
    private lazy var compositor = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private let wallpaperRenderer = DynamicWallpaperRenderer()
    private let ambientSampler = AmbientColorSampler()
    private var cachedJPEG: Data?
    private var cachedBounds: CGRect?
    private var transferSession: VTPixelTransferSession?
    private var scaledBuffer: CVPixelBuffer?
    private var scaledSize: (Int, Int) = (0, 0)

    deinit {
        if let transferSession { VTPixelTransferSessionInvalidate(transferSession) }
    }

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

        // Hard cap < 48 KB (stock 1945 RTP reassembly buffer is 0xC000 = 49,152 B).
        // At >= 45 FPS keep frames <= 16 KB (~11 UDP packets -> < 8 Mbps at 60 FPS); >= 30 FPS <= 22 KB.
        let fps = config.targetFPS(for: mode)
        let maxBytes = fps >= 45 ? 16_000 : (fps >= 30 ? 22_000 : 44_000)

        let data: Data?
        if config.clampedTopInset == 0 && !config.avoidRightHUDInCarPlay,
           let fast = fastHardwareScaleJPEG(carPlayImage, width: Int(bounds.width), height: Int(bounds.height),
                                            quality: quality, maxBytes: maxBytes) {
            data = fast
        } else {
            let outputImage = fittedCarPlayCanvas(carPlayImage, in: bounds, config: config)
            var encoded = compositor.jpegRepresentation(
                of: outputImage,
                colorSpace: Self.rgbColorSpace,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
            )
            if let d = encoded, d.count > maxBytes {
                let lowerQ = min(max(0.45, quality - 0.20), 0.62)
                encoded = compositor.jpegRepresentation(
                    of: outputImage,
                    colorSpace: Self.rgbColorSpace,
                    options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: lowerQ]
                ) ?? d
            }
            data = encoded
        }
        cachedJPEG = data
        cachedBounds = bounds
        return data
    }

    /// Background/lock-screen safe 2D scale via VTPixelTransferSession + direct CGImageDestination JPEG.
    /// Avoids slow CPU CIContext graph evaluation and enforces stock 1945 RTP buffer size ceiling.
    private func fastHardwareScaleJPEG(_ src: CVPixelBuffer, width: Int, height: Int,
                                       quality: Double, maxBytes: Int) -> Data? {
        guard width > 0, height > 0 else { return nil }
        if transferSession == nil {
            var session: VTPixelTransferSession?
            if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &session) == noErr,
               let session {
                _ = VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode,
                                         value: kVTScalingMode_Letterbox)
                transferSession = session
            }
        }
        guard let transferSession else { return nil }
        if scaledBuffer == nil || scaledSize != (width, height) {
            var buf: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            if CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                   attrs as CFDictionary, &buf) == kCVReturnSuccess, let buf {
                scaledBuffer = buf
                scaledSize = (width, height)
            }
        }
        guard let dst = scaledBuffer else { return nil }
        guard VTPixelTransferSessionTransferImage(transferSession, from: src, to: dst) == noErr else { return nil }

        CVPixelBufferLockBaseAddress(dst, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(dst, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(dst) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(dst)
        let totalBytes = bytesPerRow * height
        guard let provider = CGDataProvider(dataInfo: nil, data: base, size: totalBytes, releaseData: { _, _, _ in }) else {
            return nil
        }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: Self.rgbColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return nil }

        func encodeJPEG(_ q: Double) -> Data? {
            guard let out = NSMutableData(capacity: 24_576),
                  let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
                return nil
            }
            let opts: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: q,
                kCGImageDestinationOptimizeColorForSharing: false
            ]
            CGImageDestinationAddImage(dest, cgImage, opts as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return nil }
            return out as Data
        }

        guard let first = encodeJPEG(quality) else { return nil }
        if first.count <= maxBytes { return first }
        let reducedQ = min(max(0.45, quality - 0.18), 0.62)
        if let second = encodeJPEG(reducedQ), second.count <= 44_000 { return second }
        return encodeJPEG(0.48) ?? first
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
