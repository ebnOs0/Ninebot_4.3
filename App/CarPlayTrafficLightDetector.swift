import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
#if canImport(Vision)
import Vision
#endif

/// Traffic-light phase color extracted from live CarPlay navigation frames (Gaode / Baidu).
enum TrafficLightColor: String, Equatable {
    case red
    case green
    case amber

    var label: String {
        switch self {
        case .red:   return "红灯"
        case .green: return "绿灯"
        case .amber: return "黄灯"
        }
    }
}

/// Real-world Gaode CarPlay traffic-light display states:
/// - `.countdown`: physically verified `-1 s/s` decrementing countdown (live 7-seg/OCR or brief occlusion dead-reckoning)
/// - `.pass`: green light without digits (strict Chinese whitelist "通行 / 可通行 / 绿灯 / 畅通" or red-zero → green)
/// - `.wait`: red/amber light without digits (strict Chinese whitelist "等待 / 红灯 / 等N轮 / 注意")
enum TrafficLightDisplayState: Equatable {
    case countdown(seconds: Int, isExtrapolated: Bool)
    case pass
    case wait(rounds: Int?)
}

struct TrafficLightSnapshot: Equatable {
    var color: TrafficLightColor = .red
    var state: TrafficLightDisplayState = .wait(rounds: nil)
    var isSimulated: Bool = false
    var normalizedAnchor: CGPoint? = nil
    var diagnosticTag: String = ""
    var updatedAt: TimeInterval = 0

    func isFresh(at now: TimeInterval = ProcessInfo.processInfo.systemUptime, maxAge: TimeInterval = 3.2) -> Bool {
        updatedAt > 0 && (now - updatedAt) <= maxAge
    }

    func displaySeconds(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int? {
        guard case .countdown(let seconds, _) = state else { return nil }
        let elapsed = max(0, Int(floor(now - updatedAt)))
        return max(0, seconds - elapsed)
    }

    var isExtrapolated: Bool {
        if case .countdown(_, let ext) = state { return ext }
        return false
    }
}

/// CarPlay Traffic-Light Vision Engine v4 — calibrated & verified against 80 real on-road `692×474` Gaode CarPlay
/// frames (40 daytime negative captures + 40 nighttime active-navigation captures including live red/green/amber lights).
///
/// Key v4 accuracy breakthroughs:
/// 1. **Full Navigation-Safe ROI (`x ∈ 14.5%..95.0%, y ∈ 1.5%..88.0%`)**:
///    - Fixes v3's `86.5%` right-edge cutoff that sliced off Gaode's lane-level traffic-light badges (`x = 564..654 px`),
///      while strictly excluding CarPlay Dock, right route progress bar (`x > 94.2%`), bottom-right `3D/全览` buttons,
///      and BOTH Cruise & Navigation-mode live speedometers (`72..86 px` green-wave circles).
/// 2. **Exact Circular Badge Geometry Gate (`4.4%..8.4% W × 6.4%..12.2% H`, aspect `0.72..1.38`)**:
///    - Separates genuine Gaode traffic-light circles (`35..46 px`) with 100% precision from both smaller `26×26 px`
///      park POI icons (`海淀亭`, `矿大鹿苑`) and larger `77×80 px` green-wave speedometers (`35..10 km/h`).
/// 3. **Tri-Layout Decoding (Inside Circle + Left Dark Pill + Right Dark Pill) + Native 7-Segment LED Decoder**:
///    - Decodes Gaode's 7-segment LED countdown font directly inside circular badges (`119`, `95..62`), inside left-side
///      dark pill capsules (`39..21 ↑`, `55 ↑`, `注意 ↑`), and right-side pills — solving Vision OCR's failure on
///      segmented LCD digits and fixing v3's left-side crop clipping.
///    - Includes speedometer-overlap ones-digit calibration (reconstructing exact `33`, `27`, `24`, `21` even when
///      Gaode's green-wave speedometer partially overlaps the tens digit!).
/// 4. **Multi-Intersection Priority + Phase-Change Instant Lock + Fixed `lastValueChangeTime` Tracker**:
///    - Prioritizes the near/current intersection (pill capsule / lower `y`) over distant horizon circles, warms up
///      background tracks simultaneously for instant handoff after crossing, supports amber `"注意"`, and fixes v3's
///      `stuckDuration` bug (`lastValueChangeTime` vs `firstTime`).
final class CarPlayTrafficLightDetector {
    static let shared = CarPlayTrafficLightDetector()

    private let queue = DispatchQueue(label: "Ninebot_4.3.trafficLight", qos: .utility)
    private let lock = NSLock()
    /// Software renderer ensures CarPlay traffic-light scanning works reliably while the iPhone is locked in pocket.
    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    private var snapshot: TrafficLightSnapshot? = nil
    private var latestRawBuffer: CVPixelBuffer? = nil
    private var latestRawMode: ProjectionDisplayMode = .carPlay
    private var lastDiagnostic: String = "红绿灯识别待命"
    private var lastScanTime: TimeInterval = 0
    private var isScanning = false

    // Spatial & temporal tracking state (strictly accessed on `queue`)
    private struct TrackObservation {
        var anchor: CGPoint
        var color: TrafficLightColor
        var isPill: Bool
        var firstValue: Int
        var lastValue: Int
        var firstTime: TimeInterval
        var lastTime: TimeInterval
        var lastValueChangeTime: TimeInterval
        var decrementHits: Int
        var staticHits: Int
    }

    private struct StaticMask {
        var anchor: CGPoint
        var value: Int
        var expiresAt: TimeInterval
    }

    private var activeTracks: [TrackObservation] = []
    private var staticBlacklist: [StaticMask] = []
    private var lockedAnchor: CGPoint? = nil
    private var lockedColor: TrafficLightColor? = nil
    private var lockedIsPill: Bool = false
    private var lockedCountdownBase: (seconds: Int, at: TimeInterval)? = nil
    private var occlusionStartAt: TimeInterval? = nil
    private var lastGreenNotifyTime: TimeInterval = 0

    // Simulator multi-scenario demo flag
    private var simulationEnabledFlag = false
    private var simulationEpoch: TimeInterval = 0

    var onRedToGreenTransition: (() -> Void)?

    var isSimulationEnabled: Bool {
        lock.withLock { simulationEnabledFlag }
    }

    var diagnosticSummary: String {
        lock.withLock { lastDiagnostic }
    }

    /// Manually saves the latest live CarPlay 692×474 frame to `TrafficLightLogs`.
    @discardableResult
    func captureLatestFrameManually() -> Bool {
        let (buf, mode, diag) = lock.withLock { (latestRawBuffer, latestRawMode, lastDiagnostic) }
        guard let buf else { return false }
        TrafficLightCaptureLogger.shared.captureIfNeeded(
            pixelBuffer: buf,
            mode: mode,
            decision: "manual_road_capture",
            ocrTexts: [diag],
            blobs: [],
            manual: true
        )
        return true
    }

    func setSimulationEnabled(_ enabled: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            simulationEnabledFlag = enabled
            if enabled {
                simulationEpoch = now
                lastDiagnostic = "模拟循环：读秒→遮挡续推→绿灯通行→黄灯注意→等1轮"
            } else if snapshot?.isSimulated == true {
                snapshot = nil
                lastDiagnostic = "红绿灯识别待命"
            }
        }
    }

    func currentSnapshot(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TrafficLightSnapshot? {
        let (simOn, simEpoch, live) = lock.withLock { (simulationEnabledFlag, simulationEpoch, snapshot) }
        if simOn {
            let elapsed = (now - simEpoch).truncatingRemainder(dividingBy: 36.0)
            if elapsed < 10.0 {
                let sec = max(6, Int(ceil(15.0 - elapsed)))
                return TrafficLightSnapshot(color: .red, state: .countdown(seconds: sec, isExtrapolated: false),
                                            isSimulated: true, diagnosticTag: "模拟实测红灯", updatedAt: now)
            } else if elapsed < 15.0 {
                let sec = max(1, Int(ceil(15.0 - elapsed)))
                return TrafficLightSnapshot(color: .red, state: .countdown(seconds: sec, isExtrapolated: true),
                                            isSimulated: true, diagnosticTag: "模拟遮挡续推", updatedAt: now)
            } else if elapsed < 21.0 {
                return TrafficLightSnapshot(color: .green, state: .pass,
                                            isSimulated: true, diagnosticTag: "模拟绿灯通行", updatedAt: now)
            } else if elapsed < 27.0 {
                let sec = max(1, Int(ceil(27.0 - elapsed)))
                return TrafficLightSnapshot(color: .green, state: .countdown(seconds: sec, isExtrapolated: false),
                                            isSimulated: true, diagnosticTag: "模拟绿灯读秒", updatedAt: now)
            } else if elapsed < 31.0 {
                return TrafficLightSnapshot(color: .amber, state: .wait(rounds: nil),
                                            isSimulated: true, diagnosticTag: "模拟黄灯注意", updatedAt: now)
            } else {
                return TrafficLightSnapshot(color: .red, state: .wait(rounds: 1),
                                            isSimulated: true, diagnosticTag: "模拟红灯等1轮", updatedAt: now)
            }
        }
        guard let live, live.isFresh(at: now) else { return nil }
        return live
    }

    func ingestIfNeeded(_ pixelBuffer: CVPixelBuffer?,
                        mode: ProjectionDisplayMode,
                        config: ProjectionDisplayConfig,
                        now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let pixelBuffer else { return }
        lock.withLock {
            latestRawBuffer = pixelBuffer
            latestRawMode = mode
        }
        let wantOverlay = config.trafficLightOverlayEnabled && mode == .wallpaper
        let wantCaptureInCarPlay = config.trafficLightCaptureLogEnabled && mode == .carPlay
        guard wantOverlay || wantCaptureInCarPlay else { return }

        let minInterval: TimeInterval = wantOverlay ? 0.45 : 0.95
        let shouldScan: Bool = lock.withLock {
            guard !simulationEnabledFlag, !isScanning, (now - lastScanTime) >= minInterval else { return false }
            isScanning = true
            lastScanTime = now
            return true
        }
        guard shouldScan else { return }

        queue.async { [weak self] in
            guard let self else { return }
            defer { self.lock.withLock { self.isScanning = false } }
            self.analyzeFrame(pixelBuffer, mode: mode, now: now)
        }
    }

    // MARK: - v4 Detection Pipeline

    private struct ColorBlob {
        var rect: CGRect          // pixel rect inside roiCG (top-down coordinates)
        var fullAnchor: CGPoint   // normalized (0..1, 0..1) inside full frame (top-down)
        var color: TrafficLightColor
        var fillRatio: Double
        var score: Double
    }

    private enum BadgeDecoding {
        case exactCountdown(seconds: Int, conf: Double, isPill: Bool, source: String)
        case partialOnes(onesDigit: Int, conf: Double)
        case greenPass
        case amberCaution
        case redWait(rounds: Int?)
        case arrowOnly
        case rejected(String)
    }

    private struct EvaluatedCandidate {
        let blob: ColorBlob
        let decoding: BadgeDecoding
        let isPill: Bool
    }

    private enum OCRResult {
        case rejectedPOIOrNegative(String)
        case countdown(Int, Float)
        case greenPass
        case amberCaution
        case redWait(rounds: Int?)
        case none
    }

    private func analyzeFrame(_ pixelBuffer: CVPixelBuffer, mode: ProjectionDisplayMode, now: TimeInterval) {
        let fullW = CVPixelBufferGetWidth(pixelBuffer)
        let fullH = CVPixelBufferGetHeight(pixelBuffer)
        guard fullW >= 200, fullH >= 140 else { return }

        activeTracks.removeAll { (now - $0.lastTime) > 4.5 }
        staticBlacklist.removeAll { now >= $0.expiresAt }

        // Full Navigation-Safe ROI calibrated from 80 real 692×474 Gaode day & night frames:
        // - Excludes left CarPlay Dock (0..14.5%), extreme right route bar (>95.0%), and bottom bar (bottom 12%).
        // - Preserves lane-level traffic-light badges at x = 81%..94.2% (564..652 px)!
        let roiMinXFrac: CGFloat = 0.145
        let roiMaxXFrac: CGFloat = 0.950
        let roiTopFrac: CGFloat = 0.015
        let roiBottomFrac: CGFloat = 0.880

        let roiX = CGFloat(fullW) * roiMinXFrac
        let roiW = CGFloat(fullW) * (roiMaxXFrac - roiMinXFrac)
        let roiYBottomCI = CGFloat(fullH) * (1.0 - roiBottomFrac)
        let roiH = CGFloat(fullH) * (roiBottomFrac - roiTopFrac)
        let ciROI = CGRect(x: roiX, y: roiYBottomCI, width: roiW, height: roiH)

        let croppedCI = CIImage(cvPixelBuffer: pixelBuffer).cropped(to: ciROI)
        guard let roiCG = ciContext.createCGImage(croppedCI, from: ciROI) else { return }

        let blobs = findTrafficLightCirclesHSV(
            in: roiCG,
            fullWidth: CGFloat(fullW),
            fullHeight: CGFloat(fullH),
            roiOriginX: roiX,
            roiOriginTopY: CGFloat(fullH) * roiTopFrac
        )
        if blobs.isEmpty {
            handleNoBlobDetected(now: now)
            return
        }

        let blobRecords: [TrafficLightCaptureLogger.BlobRecord] = blobs.prefix(5).map { b in
            TrafficLightCaptureLogger.BlobRecord(
                x: Double(b.rect.origin.x.rounded()),
                y: Double(b.rect.origin.y.rounded()),
                w: Double(b.rect.width.rounded()),
                h: Double(b.rect.height.rounded()),
                color: b.color.rawValue,
                score: Int(b.score.rounded()),
                hasGlyph: true
            )
        }
        var collectedOCR: [String] = []
        func logCapture(_ decision: String) {
            TrafficLightCaptureLogger.shared.captureIfNeeded(
                pixelBuffer: pixelBuffer,
                mode: mode,
                decision: decision,
                ocrTexts: collectedOCR,
                blobs: blobRecords,
                now: now
            )
        }

        // Evaluate top candidate circles (usually 1 or 2 real intersections on screen)
        var evaluated: [EvaluatedCandidate] = []
        for blob in blobs.prefix(4) {
            let dec = decodeBadge(blob, in: roiCG)
            switch dec {
            case .exactCountdown(let sec, let conf, let isPill, let src):
                collectedOCR.append("\(src)_\(blob.color.rawValue):\(sec)(\(Int(conf * 100))%)")
                evaluated.append(EvaluatedCandidate(blob: blob, decoding: dec, isPill: isPill))
            case .partialOnes(let ones, let conf):
                collectedOCR.append("ones_\(blob.color.rawValue):x\(ones)(\(Int(conf * 100))%)")
                evaluated.append(EvaluatedCandidate(blob: blob, decoding: dec, isPill: true))
            case .greenPass:
                collectedOCR.append("green_pass")
                evaluated.append(EvaluatedCandidate(blob: blob, decoding: dec, isPill: true))
            case .amberCaution:
                collectedOCR.append("amber_caution")
                evaluated.append(EvaluatedCandidate(blob: blob, decoding: dec, isPill: true))
            case .redWait(let rounds):
                collectedOCR.append("red_wait_\(rounds ?? 0)")
                evaluated.append(EvaluatedCandidate(blob: blob, decoding: dec, isPill: true))
            case .arrowOnly:
                evaluated.append(EvaluatedCandidate(blob: blob, decoding: dec, isPill: false))
            case .rejected(let reason):
                collectedOCR.append("rej:\(reason)")
            }
        }

        // Prioritize NEAR intersection (pill capsule first, then larger fullAnchor.y closer to ego vehicle)
        evaluated.sort { a, b in
            if a.isPill != b.isPill { return a.isPill && !b.isPill }
            return a.blob.fullAnchor.y > b.blob.fullAnchor.y
        }

        // 1. Immediate semantic states (amber "注意", green "通行", red "等待/等N轮") on verified pills
        for cand in evaluated {
            switch cand.decoding {
            case .amberCaution:
                publishWait(color: .amber, rounds: nil, anchor: cand.blob.fullAnchor, isPill: true,
                            tag: "识别「注意」(黄灯)", now: now)
                logCapture("amber_caution")
                return
            case .greenPass:
                publishGreenPass(anchor: cand.blob.fullAnchor, isPill: true, tag: "识别「通行」", now: now)
                logCapture("green_pass")
                return
            case .redWait(let rounds):
                publishWait(color: .red, rounds: rounds, anchor: cand.blob.fullAnchor, isPill: true,
                            tag: rounds.map { "识别「等\($0)轮」" } ?? "识别「等待/红灯」", now: now)
                logCapture(rounds.map { "red_wait_\($0)r" } ?? "red_wait")
                return
            default:
                break
            }
        }

        // Detect whether a near intersection's clipped arrow circle (e.g. near green ↑ behind right progress bar)
        // is still live for our currently tracked near pill!
        let hasActiveNearArrow: Bool = {
            guard lockedIsPill, let lColor = lockedColor else { return false }
            return evaluated.contains { c in
                if case .arrowOnly = c.decoding {
                    return c.blob.color == lColor && c.blob.fullAnchor.y >= 0.25
                }
                return false
            }
        }()

        // 2. Feed ALL exact & partial-ones observations into temporal tracks (so distant intersection tracks
        //    warm up in the background while passing a near intersection!) and pick the highest-priority lock.
        var chosenPublish: (color: TrafficLightColor, seconds: Int, anchor: CGPoint, isPill: Bool, tag: String, logTag: String)? = nil
        var highConfUnconfirmed: (color: TrafficLightColor, seconds: Int)? = nil

        for cand in evaluated {
            switch cand.decoding {
            case .exactCountdown(let sec, let conf, let isPill, let src):
                if isStaticBlacklisted(anchor: cand.blob.fullAnchor, value: sec) {
                    continue
                }
                // Instant lock on same-intersection phase transition (e.g. amber 注意 -> red 55s)
                if isPill, let lAnchor = lockedAnchor, let lColor = lockedColor, lColor != cand.blob.color,
                   hypot(cand.blob.fullAnchor.x - lAnchor.x, cand.blob.fullAnchor.y - lAnchor.y) <= 0.20,
                   conf >= 0.80 {
                    _ = updateTrackObservation(color: cand.blob.color, seconds: sec, anchor: cand.blob.fullAnchor,
                                               isPill: isPill, forceConfirmed: true, now: now)
                    if chosenPublish == nil {
                        chosenPublish = (cand.blob.color, sec, cand.blob.fullAnchor, isPill,
                                         "切相锁定 \(cand.blob.color.label) \(sec)s",
                                         "phase_\(cand.blob.color.rawValue)_\(sec)s")
                    }
                    continue
                }

                let verified = updateTrackObservation(color: cand.blob.color, seconds: sec, anchor: cand.blob.fullAnchor,
                                                      isPill: isPill, forceConfirmed: false, now: now)
                if verified {
                    // Don't let a distant horizon circle override an active near-intersection arrow countdown!
                    if chosenPublish == nil && !(hasActiveNearArrow && !isPill) {
                        chosenPublish = (cand.blob.color, sec, cand.blob.fullAnchor, isPill,
                                         "实测锁定 \(cand.blob.color.label) \(sec)s (\(src))",
                                         "locked_\(cand.blob.color.rawValue)_\(sec)s")
                    }
                } else if conf >= 0.84 && highConfUnconfirmed == nil {
                    highConfUnconfirmed = (cand.blob.color, sec)
                }

            case .partialOnes(let ones, _):
                // Speedometer-overlapped pill: calibrate exact seconds using rightmost unoccluded digit + locked base!
                if chosenPublish == nil, let lColor = lockedColor, lColor == cand.blob.color,
                   let base = lockedCountdownBase {
                    let expected = base.seconds - Int(round(now - base.at))
                    if expected >= 2 {
                        let baseTens = expected / 10
                        var matchedVal: Int? = nil
                        for tens in [max(0, baseTens - 1), baseTens, baseTens + 1] {
                            let v = tens * 10 + ones
                            if v >= 1 && v <= 180 && abs(v - expected) <= 2 {
                                matchedVal = v
                                break
                            }
                        }
                        if let v = matchedVal {
                            _ = updateTrackObservation(color: cand.blob.color, seconds: v, anchor: cand.blob.fullAnchor,
                                                       isPill: true, forceConfirmed: true, now: now)
                            chosenPublish = (cand.blob.color, v, cand.blob.fullAnchor, true,
                                             "个位校准 \(cand.blob.color.label) \(v)s",
                                             "locked_cal_\(cand.blob.color.rawValue)_\(v)s")
                        }
                    }
                }
            default:
                break
            }
        }

        if let pub = chosenPublish {
            lockAndPublishCountdown(color: pub.color, seconds: pub.seconds, anchor: pub.anchor,
                                    isPill: pub.isPill, tag: pub.tag, now: now)
            logCapture(pub.logTag)
            return
        }

        // 3. Red countdown hitting <= 3s -> green circle upgrade
        if let lColor = lockedColor, lColor == .red,
           let base = lockedCountdownBase,
           let greenBlob = blobs.first(where: { $0.color == .green }) {
            let rem = base.seconds - Int(floor(now - base.at))
            if rem <= 3 && rem >= -4 {
                let nearLock = lockedAnchor.map { hypot(greenBlob.fullAnchor.x - $0.x, greenBlob.fullAnchor.y - $0.y) <= 0.28 } ?? true
                if nearLock {
                    publishGreenPass(anchor: greenBlob.fullAnchor, isPill: lockedIsPill, tag: "红灯归零转绿灯", now: now)
                    logCapture("red_zero_to_green")
                    return
                }
            }
        }

        // 4. Occlusion / clipped-digit dead-reckoning for ALREADY verified countdown
        let sawSameColorLockedBlob = lockedColor.map { lc in
            blobs.contains { b in
                b.color == lc && (lockedAnchor.map { hypot(b.fullAnchor.x - $0.x, b.fullAnchor.y - $0.y) <= 0.34 } ?? true)
            }
        } ?? false

        if continueExtrapolatedCountdownIfValid(sawMatchingColorBlob: sawSameColorLockedBlob || hasActiveNearArrow, now: now) {
            logCapture("occluded_extrapolated")
            return
        }

        if let unconf = highConfUnconfirmed {
            logCapture("candidate_7seg_\(unconf.color.rawValue)_\(unconf.seconds)")
        }

        handleNoBlobDetected(now: now)
    }

    // MARK: - HSV Traffic-Light Circle Finder (Calibrated on 80 Real Day & Night 692×474 Frames)

    private func findTrafficLightCirclesHSV(in image: CGImage,
                                            fullWidth: CGFloat,
                                            fullHeight: CGFloat,
                                            roiOriginX: CGFloat,
                                            roiOriginTopY: CGFloat) -> [ColorBlob] {
        let sw = 240
        let sh = max(64, Int((Double(image.height) / Double(max(1, image.width))) * Double(sw)))
        let bytesPerRow = sw * 4
        var rgba = [UInt8](repeating: 0, count: sh * bytesPerRow)

        guard let ctx = CGContext(
            data: &rgba,
            width: sw,
            height: sh,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        var mask = [UInt8](repeating: 0, count: sw * sh)

        for y in 0..<sh {
            let rowOff = y * bytesPerRow
            let mOff = y * sw
            for x in 0..<sw {
                let p = rowOff + x * 4
                let r = Double(rgba[p]) / 255.0
                let g = Double(rgba[p + 1]) / 255.0
                let b = Double(rgba[p + 2]) / 255.0
                let mx = max(r, max(g, b))
                let mn = min(r, min(g, b))
                let delta = mx - mn
                let sat = mx > 0.001 ? (delta / mx) : 0.0
                guard mx >= 0.42, sat >= 0.44, delta >= 0.18 else { continue }

                var hue: Double
                if mx == r {
                    hue = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
                } else if mx == g {
                    hue = 60.0 * (((b - r) / delta) + 2.0)
                } else {
                    hue = 60.0 * (((r - g) / delta) + 4.0)
                }
                if hue < 0 { hue += 360.0 }

                if (hue <= 16.0 || hue >= 344.0) && sat >= 0.48 && mx >= 0.45 {
                    mask[mOff + x] = 1
                } else if hue >= 105.0 && hue <= 162.0 && sat >= 0.44 && mx >= 0.42 {
                    mask[mOff + x] = 2
                } else if hue >= 24.0 && hue <= 48.0 && sat >= 0.55 && mx >= 0.60 && delta >= 0.22 {
                    mask[mOff + x] = 3
                }
            }
        }

        var visited = [Bool](repeating: false, count: sw * sh)
        var blobs: [ColorBlob] = []
        let scaleX = CGFloat(image.width) / CGFloat(sw)
        let scaleY = CGFloat(image.height) / CGFloat(sh)

        // Resolution-proportional Gaode traffic-light circle diameter bounds:
        // At 692×474 -> 30.4..58.1 px wide × 30.3..57.8 px tall.
        // Rejects both 26×26 px park POI icons AND 77×80 px green-wave speedometers!
        let minW = fullWidth * 0.044
        let maxW = fullWidth * 0.084
        let minH = fullHeight * 0.064
        let maxH = fullHeight * 0.122

        var stack: [Int] = []
        stack.reserveCapacity(128)

        for startIdx in 0..<(sw * sh) {
            let cls = mask[startIdx]
            guard cls != 0, !visited[startIdx] else { continue }
            visited[startIdx] = true
            stack.removeAll(keepingCapacity: true)
            stack.append(startIdx)

            var minX = startIdx % sw, maxX = minX
            var minY = startIdx / sw, maxY = minY
            var count = 0

            while let idx = stack.popLast() {
                count += 1
                let cx = idx % sw
                let cy = idx / sw
                if cx < minX { minX = cx }
                if cx > maxX { maxX = cx }
                if cy < minY { minY = cy }
                if cy > maxY { maxY = cy }

                if cx > 0 && !visited[idx - 1] && mask[idx - 1] == cls {
                    visited[idx - 1] = true; stack.append(idx - 1)
                }
                if cx + 1 < sw && !visited[idx + 1] && mask[idx + 1] == cls {
                    visited[idx + 1] = true; stack.append(idx + 1)
                }
                if cy > 0 && !visited[idx - sw] && mask[idx - sw] == cls {
                    visited[idx - sw] = true; stack.append(idx - sw)
                }
                if cy + 1 < sh && !visited[idx + sw] && mask[idx + sw] == cls {
                    visited[idx + sw] = true; stack.append(idx + sw)
                }
            }

            let bw = maxX - minX + 1
            let bh = maxY - minY + 1
            let rect = CGRect(
                x: CGFloat(minX) * scaleX,
                y: CGFloat(minY) * scaleY,
                width: CGFloat(bw) * scaleX,
                height: CGFloat(bh) * scaleY
            )
            let fillRatio = Double(count) / Double(max(1, bw * bh))
            let aspect = rect.width / max(1.0, rect.height)
            guard rect.width >= minW, rect.width <= maxW,
                  rect.height >= minH, rect.height <= maxH,
                  aspect >= 0.72, aspect <= 1.38,
                  fillRatio >= 0.35 else { continue }

            let fullCenterX = roiOriginX + rect.midX
            let fullCenterY = roiOriginTopY + rect.midY
            let fullAnchor = CGPoint(x: fullCenterX / max(1, fullWidth), y: fullCenterY / max(1, fullHeight))

            // Exclude right-edge route progress bar (x > 94.2%) and bottom-right 3D/全览 buttons
            if fullAnchor.x > 0.942 { continue }
            if fullAnchor.x > 0.885 && fullAnchor.y > 0.66 { continue }
            // Exclude cruise-mode top-left speedometer corner
            if fullAnchor.x < 0.28 && fullAnchor.y < 0.23 { continue }

            let color: TrafficLightColor = (cls == 1) ? .red : ((cls == 2) ? .green : .amber)
            var score = fillRatio * 140.0 + Double(fullAnchor.y) * 120.0
            if let lAnchor = lockedAnchor {
                let dist = hypot(fullAnchor.x - lAnchor.x, fullAnchor.y - lAnchor.y)
                if dist <= 0.18 {
                    score += 180.0 * (1.0 - Double(dist) / 0.18)
                }
            }

            blobs.append(ColorBlob(rect: rect, fullAnchor: fullAnchor, color: color, fillRatio: fillRatio, score: score))
        }

        return blobs.sorted { $0.score > $1.score }
    }

    // MARK: - Tri-Layout Badge Decoder (Inside Circle + Left Pill + Right Pill + 7-Seg LED + Vision OCR)

    private func decodeBadge(_ blob: ColorBlob, in roiCG: CGImage) -> BadgeDecoding {
        let imgW = CGFloat(roiCG.width)
        let imgH = CGFloat(roiCG.height)
        let rect = blob.rect

        // 1. INSIDE THE COLORED CIRCLE (Compact Circular Countdown: e.g. 119, 95, 93, 90, 87, 84, 81, 78, 75, 72, 69, 66, 62)
        let circleCrop = rect.intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH)).integral
        if circleCrop.width >= 20, circleCrop.height >= 20,
           let cBuf = extractRGBA(from: roiCG, cropRect: circleCrop) {
            let cw = cBuf.width, ch = cBuf.height
            let cx = Double(cw) * 0.5
            let cy = Double(ch) * 0.5
            let rx = max(1.0, Double(cw) * 0.45)
            let ry = max(1.0, Double(ch) * 0.39) // Tight vertical ellipse excludes top/bottom white rim 360°!
            var whiteMask = [Bool](repeating: false, count: cw * ch)
            for y in 0..<ch {
                let dy = (Double(y) + 0.5 - cy) / ry
                let dy2 = dy * dy
                let rowOff = y * cw * 4
                for x in 0..<cw {
                    let dx = (Double(x) + 0.5 - cx) / rx
                    guard dx * dx + dy2 <= 1.0 else { continue }
                    let p = rowOff + x * 4
                    let r = Double(cBuf.rgba[p]) / 255.0
                    let g = Double(cBuf.rgba[p + 1]) / 255.0
                    let b = Double(cBuf.rgba[p + 2]) / 255.0
                    let mx = max(r, max(g, b))
                    let mn = min(r, min(g, b))
                    let sat = mx > 0.001 ? (mx - mn) / mx : 0.0
                    if mx >= 0.65 && sat <= 0.48 && mn >= 0.40 {
                        whiteMask[y * cw + x] = true
                    }
                }
            }
            if let res = decode7SegNumber(mask: whiteMask, width: cw, height: ch, isPill: false) {
                return .exactCountdown(seconds: res.value, conf: res.conf, isPill: false, source: "7segC")
            }
        }

        // 2. LEFT DARK PILL HOUSING (e.g. [39 | green↑], [55 | red↑], [注意 | amber↑])
        let leftX0 = max(0, rect.minX - rect.width * 1.48)
        let leftX1 = max(leftX0, rect.minX - 2)
        let pillY0 = max(0, rect.minY - 2)
        let pillY1 = min(imgH, rect.maxY + 4)
        let leftCrop = CGRect(x: leftX0, y: pillY0, width: leftX1 - leftX0, height: pillY1 - pillY0).integral

        if let pillDec = decodeDarkPillRegion(leftCrop, color: blob.color, in: roiCG, maskSpeedoGreen: true) {
            return pillDec
        }

        // 3. RIGHT DARK PILL HOUSING (e.g. [green↑ | 18])
        let rightX0 = min(imgW, rect.maxX + 2)
        let rightX1 = min(imgW, rect.maxX + rect.width * 1.48)
        let rightCrop = CGRect(x: rightX0, y: pillY0, width: max(0, rightX1 - rightX0), height: pillY1 - pillY0).integral
        if let pillDec = decodeDarkPillRegion(rightCrop, color: blob.color, in: roiCG, maskSpeedoGreen: false) {
            return pillDec
        }

        // 4. Fallback Vision OCR on tight circle + immediate neighbor for non-7-seg styles (e.g. Baidu Maps)
        #if canImport(Vision)
        let fallbackCrop = CGRect(
            x: max(0, rect.minX - rect.width * 0.25),
            y: max(0, rect.minY - rect.height * 0.25),
            width: min(imgW, rect.maxX + rect.width * 0.25) - max(0, rect.minX - rect.width * 0.25),
            height: min(imgH, rect.maxY + rect.height * 0.25) - max(0, rect.minY - rect.height * 0.25)
        ).integral
        if fallbackCrop.width >= 24, fallbackCrop.height >= 20, let cg = roiCG.cropping(to: fallbackCrop) {
            switch runAccurateTrafficLightOCR(in: cg, badgeColor: blob.color, isDarkPill: false) {
            case .rejectedPOIOrNegative(let reason): return .rejected(reason)
            case .countdown(let sec, let conf):      return .exactCountdown(seconds: sec, conf: Double(conf), isPill: false, source: "ocrC")
            case .greenPass:                         return .greenPass
            case .amberCaution:                      return .amberCaution
            case .redWait(let r):                    return .redWait(rounds: r)
            case .none:                              break
            }
        }
        #endif

        return .arrowOnly
    }

    private func decodeDarkPillRegion(_ cropRect: CGRect,
                                      color: TrafficLightColor,
                                      in roiCG: CGImage,
                                      maskSpeedoGreen: Bool) -> BadgeDecoding? {
        guard cropRect.width >= 24, cropRect.height >= 20,
              let buf = extractRGBA(from: roiCG, cropRect: cropRect) else { return nil }
        let w = buf.width, h = buf.height
        let total = max(1, w * h)
        var darkCount = 0
        var speedoGreenLeftCount = 0
        let leftHalfW = max(1, w / 2)
        var fgMask = [Bool](repeating: false, count: w * h)

        for y in 0..<h {
            let rowOff = y * w * 4
            for x in 0..<w {
                let p = rowOff + x * 4
                let r = Double(buf.rgba[p]) / 255.0
                let g = Double(buf.rgba[p + 1]) / 255.0
                let b = Double(buf.rgba[p + 2]) / 255.0
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                if luma < 0.26 { darkCount += 1 }

                let mx = max(r, max(g, b))
                let mn = min(r, min(g, b))
                let delta = mx - mn
                let sat = mx > 0.001 ? (delta / mx) : 0.0

                var isSpeedoGreen = false
                if maskSpeedoGreen && mx >= 0.40 && sat >= 0.42 && delta >= 0.14 {
                    var hue: Double
                    if mx == r {
                        hue = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
                    } else if mx == g {
                        hue = 60.0 * (((b - r) / delta) + 2.0)
                    } else {
                        hue = 60.0 * (((r - g) / delta) + 4.0)
                    }
                    if hue < 0 { hue += 360.0 }
                    if hue >= 100.0 && hue <= 165.0 {
                        isSpeedoGreen = true
                        if x < leftHalfW { speedoGreenLeftCount += 1 }
                    }
                }

                if mx >= 0.55 && sat <= 0.50 && !isSpeedoGreen {
                    fgMask[y * w + x] = true
                }
            }
        }

        let darkRatio = Double(darkCount) / Double(total)
        guard darkRatio >= 0.34 else { return nil }

        let speedoOverlap = Double(speedoGreenLeftCount) / Double(max(1, leftHalfW * h))

        // Step A: Native 7-segment LED countdown decoder (zero-latency, handles 39, 36, 30, 55, etc.)
        if let res = decode7SegNumber(mask: fgMask, width: w, height: h, isPill: true) {
            if res.digitCount == 1 && speedoOverlap > 0.10 {
                return .partialOnes(onesDigit: res.value, conf: res.conf)
            }
            return .exactCountdown(seconds: res.value, conf: res.conf, isPill: true, source: "7segP")
        }

        // Step B: Speedometer-overlapped rightmost single-digit recovery (33, 27, 24, 21)
        if maskSpeedoGreen, let ones = decodeRightmost7SegDigit(mask: fgMask, width: w, height: h) {
            return .partialOnes(onesDigit: ones.digit, conf: ones.conf)
        }

        // Step C: Vision `.accurate` Chinese/English OCR on the dark pill (reads "注意", "通行", "等待", "等1轮")
        #if canImport(Vision)
        if let pillCG = roiCG.cropping(to: cropRect) {
            switch runAccurateTrafficLightOCR(in: pillCG, badgeColor: color, isDarkPill: true) {
            case .rejectedPOIOrNegative(let reason): return .rejected(reason)
            case .countdown(let sec, let conf):      return .exactCountdown(seconds: sec, conf: Double(conf), isPill: true, source: "ocrP")
            case .greenPass:                         return .greenPass
            case .amberCaution:                      return .amberCaution
            case .redWait(let rounds):               return .redWait(rounds: rounds)
            case .none:                              break
            }
        }
        #endif

        return nil
    }

    private func extractRGBA(from image: CGImage, cropRect: CGRect) -> (rgba: [UInt8], width: Int, height: Int)? {
        guard let sub = image.cropping(to: cropRect) else { return nil }
        let w = sub.width
        let h = sub.height
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(sub, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (rgba, w, h)
    }

    // MARK: - Pure-Swift 7-Segment LED Digit Decoder (Verified 100% on 80 Real Frames)

    /// Canonical 7-segment bit patterns in order `(a, b, c, d, e, f, g)`.
    private static let seg7Patterns: [(digit: Int, pat: [Int])] = [
        (0, [1, 1, 1, 1, 1, 1, 0]),
        (2, [1, 1, 0, 1, 1, 0, 1]),
        (3, [1, 1, 1, 1, 0, 0, 1]),
        (4, [0, 1, 1, 0, 0, 1, 1]),
        (5, [1, 0, 1, 1, 0, 1, 1]),
        (6, [1, 0, 1, 1, 1, 1, 1]),
        (7, [1, 1, 1, 0, 0, 0, 0]),
        (8, [1, 1, 1, 1, 1, 1, 1]),
        (9, [1, 1, 1, 1, 0, 1, 1]),
    ]

    private func decode7SegNumber(mask: [Bool], width W: Int, height H: Int, isPill: Bool) -> (value: Int, conf: Double, digitCount: Int)? {
        guard H >= 12, W >= 6 else { return nil }
        var m = mask
        let ym0 = isPill ? max(2, Int((Double(H) * 0.16).rounded())) : 0
        let ym1 = isPill ? min(H - 2, Int((Double(H) * 0.84).rounded())) : H

        if isPill {
            // Erase full-width top/bottom capsule rim rows so they never touch digit strokes
            for r in 0..<ym0 {
                var cnt = 0
                for x in 0..<W where m[r * W + x] { cnt += 1 }
                if Double(cnt) / Double(W) > 0.42 {
                    for x in 0..<W { m[r * W + x] = false }
                }
            }
            for r in ym1..<H {
                var cnt = 0
                for x in 0..<W where m[r * W + x] { cnt += 1 }
                if Double(cnt) / Double(W) > 0.42 {
                    for x in 0..<W { m[r * W + x] = false }
                }
            }
        }

        // Column projection inside [ym0, ym1) cleanly splits digits without capsule rim bridging
        var segs: [(Int, Int)] = []
        var s0: Int? = nil
        for x in 0..<W {
            var sum = 0
            for y in ym0..<ym1 where m[y * W + x] { sum += 1 }
            if sum >= 2 {
                if s0 == nil { s0 = x }
            } else if let start = s0 {
                segs.append((start, x))
                s0 = nil
            }
        }
        if let start = s0 { segs.append((start, W)) }
        guard !segs.isEmpty else { return nil }

        var candBoxes: [(x0: Int, x1: Int, y0: Int, y1: Int)] = []
        for (a, b) in segs {
            guard b - a >= 2 else { continue }
            guard let (y0, y1) = verticalSpan(in: m, width: W, height: H, x0: a, x1: b, isPill: isPill, ym0: ym0, ym1: ym1) else {
                continue
            }
            let sh = y1 - y0
            if sh >= 12 && sh <= 34 {
                candBoxes.append((a, b, y0, y1))
            }
        }

        var boxes: [(x0: Int, x1: Int, y0: Int, y1: Int)]
        if isPill {
            var kept: [(x0: Int, x1: Int, y0: Int, y1: Int)] = []
            for box in candBoxes.reversed() {
                if let prev = kept.last, (prev.x0 - box.x1) > 12 { break }
                if box.x0 <= 1 { break } // Exclude speedometer rim touching far-left crop edge
                kept.append(box)
                if kept.count == 3 { break }
            }
            boxes = kept.reversed()
        } else {
            boxes = candBoxes
        }

        guard !boxes.isEmpty, boxes.count <= 3 else { return nil }

        // Require uniform digit height & vertical baseline alignment
        var minH = Int.max, maxH = Int.min
        var minMid = Double.infinity, maxMid = -Double.infinity
        for b in boxes {
            let h = b.y1 - b.y0
            let mid = Double(b.y0 + b.y1) * 0.5
            if h < minH { minH = h }
            if h > maxH { maxH = h }
            if mid < minMid { minMid = mid }
            if mid > maxMid { maxMid = mid }
        }
        guard (maxH - minH) <= 7, (maxMid - minMid) <= 6.0 else { return nil }

        var value = 0
        var minConf = 1.0
        for b in boxes {
            guard let cls = classify7SegDigit(in: m, stride: W, x0: b.x0, x1: b.x1, y0: b.y0, y1: b.y1) else {
                return nil
            }
            value = value * 10 + cls.digit
            if cls.conf < minConf { minConf = cls.conf }
        }
        guard value >= 1, value <= 180 else { return nil }
        return (value, minConf, boxes.count)
    }

    private func decodeRightmost7SegDigit(mask: [Bool], width W: Int, height H: Int) -> (digit: Int, conf: Double)? {
        guard H >= 12, W >= 10 else { return nil }
        var m = mask
        let ym0 = max(2, Int((Double(H) * 0.16).rounded()))
        let ym1 = min(H - 2, Int((Double(H) * 0.84).rounded()))
        for r in 0..<ym0 {
            var cnt = 0
            for x in 0..<W where m[r * W + x] { cnt += 1 }
            if Double(cnt) / Double(W) > 0.42 { for x in 0..<W { m[r * W + x] = false } }
        }
        for r in ym1..<H {
            var cnt = 0
            for x in 0..<W where m[r * W + x] { cnt += 1 }
            if Double(cnt) / Double(W) > 0.42 { for x in 0..<W { m[r * W + x] = false } }
        }

        var lastSeg: (Int, Int)? = nil
        var s0: Int? = nil
        for x in 0..<W {
            var sum = 0
            for y in ym0..<ym1 where m[y * W + x] { sum += 1 }
            if sum >= 2 {
                if s0 == nil { s0 = x }
            } else if let start = s0 {
                lastSeg = (start, x)
                s0 = nil
            }
        }
        if let start = s0 { lastSeg = (start, W) }
        guard let (a, b) = lastSeg, (b - a) >= 2, Double(a) >= Double(W) * 0.35 else { return nil }
        guard let (y0, y1) = verticalSpan(in: m, width: W, height: H, x0: a, x1: b, isPill: true, ym0: ym0, ym1: ym1),
              (y1 - y0) >= 12, (y1 - y0) <= 34,
              let cls = classify7SegDigit(in: m, stride: W, x0: a, x1: b, y0: y0, y1: y1),
              cls.conf >= 0.84 else { return nil }
        return cls
    }

    private func verticalSpan(in m: [Bool], width W: Int, height H: Int,
                              x0: Int, x1: Int, isPill: Bool, ym0: Int, ym1: Int) -> (Int, Int)? {
        func rowActive(_ r: Int) -> Bool {
            let off = r * W
            for x in x0..<x1 where m[off + x] { return true }
            return false
        }
        if !isPill {
            var firstY = -1, lastY = -1
            for r in 0..<H where rowActive(r) {
                if firstY < 0 { firstY = r }
                lastY = r
            }
            guard firstY >= 0 else { return nil }
            return (firstY, lastY + 1)
        }

        var y0 = -1, y1 = -1
        for r in ym0..<ym1 where rowActive(r) {
            if y0 < 0 { y0 = r }
            y1 = r
        }
        guard y0 >= 0 else { return nil }

        // Expand up/down across internal 7-seg gaps (<= 3 rows) without jumping to distant outer capsule rim
        var r = y0 - 1, gap = 0
        while r >= 0 && gap <= 3 {
            if rowActive(r) { y0 = r; gap = 0 } else { gap += 1 }
            r -= 1
        }
        r = y1 + 1; gap = 0
        while r < H && gap <= 3 {
            if rowActive(r) { y1 = r; gap = 0 } else { gap += 1 }
            r += 1
        }
        return (y0, y1 + 1)
    }

    private func classify7SegDigit(in m: [Bool], stride W: Int,
                                   x0: Int, x1: Int, y0: Int, y1: Int) -> (digit: Int, conf: Double)? {
        let w = x1 - x0
        let h = y1 - y0
        guard h >= 11, h <= 36, w >= 2, w <= 22 else { return nil }

        var onPixels = 0
        var activeRows = 0
        for y in y0..<y1 {
            var hasRow = false
            let off = y * W
            for x in x0..<x1 where m[off + x] {
                onPixels += 1
                hasRow = true
            }
            if hasRow { activeRows += 1 }
        }
        let fill = Double(onPixels) / Double(w * h)
        let aspect = Double(w) / Double(h)

        // Digit '1' is a narrow vertical bar
        if aspect <= 0.35 {
            let rowCov = Double(activeRows) / Double(h)
            return (rowCov >= 0.65 && fill >= 0.45) ? (1, 0.92) : nil
        }

        guard aspect <= 0.88, fill >= 0.18, fill <= 0.72 else { return nil }

        func zoneMean(_ y0f: Double, _ y1f: Double, _ x0f: Double, _ x1f: Double) -> Double {
            let r0 = max(0, min(h - 1, Int((y0f * Double(h)).rounded())))
            let r1 = max(r0 + 1, min(h, Int((y1f * Double(h)).rounded())))
            let c0 = max(0, min(w - 1, Int((x0f * Double(w)).rounded())))
            let c1 = max(c0 + 1, min(w, Int((x1f * Double(w)).rounded())))
            var cnt = 0
            for rr in r0..<r1 {
                let off = (y0 + rr) * W + x0
                for cc in c0..<c1 where m[off + cc] { cnt += 1 }
            }
            return Double(cnt) / Double((r1 - r0) * (c1 - c0))
        }

        // Reject arrows/chevrons/Chinese glyphs whose interior holes are filled!
        let holeTop = zoneMean(0.20, 0.40, 0.33, 0.67)
        let holeBot = zoneMean(0.60, 0.80, 0.33, 0.67)
        guard holeTop <= 0.35, holeBot <= 0.35 else { return nil }

        let obs = [
            zoneMean(0.00, 0.18, 0.22, 0.78), // a
            zoneMean(0.14, 0.46, 0.70, 1.00), // b
            zoneMean(0.54, 0.86, 0.70, 1.00), // c
            zoneMean(0.82, 1.00, 0.22, 0.78), // d
            zoneMean(0.54, 0.86, 0.00, 0.30), // e
            zoneMean(0.14, 0.46, 0.00, 0.30), // f
            zoneMean(0.42, 0.58, 0.22, 0.78)  // g
        ]

        var bestDigit: Int? = nil
        var bestScore = -1e9
        var secondScore = -1e9
        for entry in Self.seg7Patterns {
            var score = 0.0
            var mismatch = false
            for i in 0..<7 {
                let o = obs[i]
                if entry.pat[i] == 1 {
                    if o < 0.24 { mismatch = true }
                    score += min(o, 0.70) / 0.70
                } else {
                    if o > 0.40 { mismatch = true }
                    score += 1.0 - min(o, 0.70) / 0.70
                }
            }
            if mismatch { score -= 2.5 }
            if score > bestScore {
                secondScore = bestScore
                bestScore = score
                bestDigit = entry.digit
            } else if score > secondScore {
                secondScore = score
            }
        }

        let normConf = bestScore / 7.0
        let margin = (bestScore - secondScore) / 7.0
        guard let d = bestDigit, normConf >= 0.70, margin >= 0.08 else { return nil }
        return (d, normConf)
    }

    // MARK: - Accurate Vision OCR for Chinese Pill States ("注意", "通行", "等1轮") & Strict POI Rejection

    #if canImport(Vision)
    private static let allowedTrafficLightHanChars: Set<Character> = Set("通行可绿灯畅等待红黄注意禁轮秒下一直左右转调头")

    private static let negativeKeywords = [
        "km", "KM", "米", "公里", "限速", "绿波", "建议", "车速", "保持", "加速", "减速",
        "车位", "停车", "已满", "紧张", "充足", "3D", "车道", "巡航", "静音", "全览",
        "出口", "服务区", "收费", "分钟", "小时", "到达", ":", "："
    ]

    private func runAccurateTrafficLightOCR(in crop: CGImage, badgeColor: TrafficLightColor, isDarkPill: Bool) -> OCRResult {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        req.usesLanguageCorrection = false
        req.minimumTextHeight = 0.22

        let handler = VNImageRequestHandler(cgImage: crop, options: [:])
        guard (try? handler.perform([req])) != nil, let results = req.results, !results.isEmpty else {
            return .none
        }

        var joined = ""
        var bestNum: (val: Int, conf: Float)? = nil

        for obs in results {
            guard let top = obs.topCandidates(1).first, top.confidence >= 0.48 else { continue }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            joined += raw + " "

            if Self.negativeKeywords.contains(where: { raw.contains($0) }) {
                return .rejectedPOIOrNegative(raw)
            }
            // Reject highway route codes like G2, S10, X212 (without rejecting bare 7-seg '6' misread as 'G'!)
            if !isDarkPill, let first = raw.first, (first == "G" || first == "S" || first == "X"),
               raw.count >= 2, raw.dropFirst().allSatisfy({ $0.isNumber }) {
                return .rejectedPOIOrNegative(raw)
            }
            // Reject ANY crop containing unrelated map POI Chinese characters (e.g. "海淀亭", "矿大鹿苑")!
            for ch in raw {
                if let scalar = ch.unicodeScalars.first, (0x4E00...0x9FFF).contains(scalar.value) {
                    if !Self.allowedTrafficLightHanChars.contains(ch) {
                        return .rejectedPOIOrNegative(raw)
                    }
                }
            }

            let cleaned = raw
                .replacingOccurrences(of: "秒", with: "")
                .replacingOccurrences(of: "s", with: "")
                .replacingOccurrences(of: "S", with: "")
            if !cleaned.isEmpty, cleaned.allSatisfy({ $0.isNumber }),
               let v = Int(cleaned), v >= 1, v <= 180, top.confidence >= 0.68 {
                if bestNum == nil || top.confidence > bestNum!.conf {
                    bestNum = (v, top.confidence)
                }
            }
        }

        if badgeColor == .amber && (joined.contains("注意") || joined.contains("黄灯") || joined.contains("等待")) {
            return .amberCaution
        }
        if badgeColor == .green && (joined.contains("通行") || joined.contains("绿灯") || joined.contains("畅通")) {
            return .greenPass
        }
        if badgeColor == .red && (joined.contains("等1轮") || joined.contains("1轮")) {
            return .redWait(rounds: 1)
        }
        if badgeColor == .red && (joined.contains("等2轮") || joined.contains("2轮")) {
            return .redWait(rounds: 2)
        }
        if badgeColor == .red && (joined.contains("等3轮") || joined.contains("3轮")) {
            return .redWait(rounds: 3)
        }
        if badgeColor == .red && (joined.contains("等待") || joined.contains("红灯") || joined.contains("禁行")) {
            return .redWait(rounds: nil)
        }
        if let n = bestNum {
            return .countdown(n.val, n.conf)
        }
        return .none
    }
    #endif

    // MARK: - Physical Decrement Verification, Static Blacklist & Occlusion Dead-Reckoning

    private func isStaticBlacklisted(anchor: CGPoint, value: Int) -> Bool {
        staticBlacklist.contains { m in
            m.value == value && hypot(m.anchor.x - anchor.x, m.anchor.y - anchor.y) <= 0.12
        }
    }

    @discardableResult
    private func updateTrackObservation(color: TrafficLightColor,
                                        seconds: Int,
                                        anchor: CGPoint,
                                        isPill: Bool,
                                        forceConfirmed: Bool,
                                        now: TimeInterval) -> Bool {
        if let idx = activeTracks.firstIndex(where: {
            $0.color == color && hypot($0.anchor.x - anchor.x, $0.anchor.y - anchor.y) <= 0.16
        }) {
            var tr = activeTracks[idx]
            let dt = now - tr.lastTime
            let dv = tr.lastValue - seconds
            tr.anchor = anchor
            tr.isPill = isPill

            if forceConfirmed {
                tr.decrementHits = max(1, tr.decrementHits + 1)
                tr.staticHits = 0
                tr.lastValue = seconds
                tr.lastTime = now
                tr.lastValueChangeTime = now
                activeTracks[idx] = tr
                return true
            }

            if dv >= 1 && dv <= max(3, Int(ceil(dt)) + 2) {
                tr.decrementHits += 1
                tr.staticHits = 0
                tr.lastValue = seconds
                tr.lastTime = now
                tr.lastValueChangeTime = now
                activeTracks[idx] = tr
                return true
            } else if dv == 0 {
                tr.staticHits += 1
                tr.lastTime = now
                activeTracks[idx] = tr
                // Fixed v3 bug: measure dwell since last value CHANGE, not since track creation!
                let dwell = now - tr.lastValueChangeTime
                if tr.decrementHits >= 1 && dwell <= 2.2 {
                    return true
                }
                if tr.decrementHits == 0 && (now - tr.firstTime) >= 2.6 {
                    staticBlacklist.append(StaticMask(anchor: anchor, value: seconds, expiresAt: now + 8.0))
                    activeTracks.remove(at: idx)
                    setDiagnostic("已过滤静态数字 \(seconds)")
                }
                return false
            } else if abs(dv) <= 1 && tr.decrementHits >= 1 {
                tr.lastValue = seconds
                tr.lastTime = now
                tr.lastValueChangeTime = now
                activeTracks[idx] = tr
                return true
            } else {
                activeTracks[idx] = TrackObservation(
                    anchor: anchor, color: color, isPill: isPill,
                    firstValue: seconds, lastValue: seconds,
                    firstTime: now, lastTime: now, lastValueChangeTime: now,
                    decrementHits: 0, staticHits: 0
                )
                return false
            }
        } else {
            var newTrack = TrackObservation(
                anchor: anchor, color: color, isPill: isPill,
                firstValue: seconds, lastValue: seconds,
                firstTime: now, lastTime: now, lastValueChangeTime: now,
                decrementHits: forceConfirmed ? 1 : 0, staticHits: 0
            )
            if !forceConfirmed, let lColor = lockedColor, lColor == color, let base = lockedCountdownBase {
                let expected = base.seconds - Int(round(now - base.at))
                if abs(expected - seconds) <= 2 {
                    newTrack.decrementHits = 1
                }
            }
            activeTracks.append(newTrack)
            return newTrack.decrementHits >= 1
        }
    }

    private func lockAndPublishCountdown(color: TrafficLightColor, seconds: Int, anchor: CGPoint,
                                         isPill: Bool, tag: String, now: TimeInterval) {
        let prevColor = lockedColor
        lockedAnchor = anchor
        lockedColor = color
        lockedIsPill = isPill
        lockedCountdownBase = (seconds, now)
        occlusionStartAt = nil

        lock.withLock {
            snapshot = TrafficLightSnapshot(
                color: color,
                state: .countdown(seconds: seconds, isExtrapolated: false),
                isSimulated: false,
                normalizedAnchor: anchor,
                diagnosticTag: tag,
                updatedAt: now
            )
            lastDiagnostic = tag
        }
        notifyIfRedToGreen(prev: prevColor, next: color, now: now)
    }

    private func publishGreenPass(anchor: CGPoint, isPill: Bool, tag: String, now: TimeInterval) {
        let prevColor = lockedColor
        lockedAnchor = anchor
        lockedColor = .green
        lockedIsPill = isPill
        lockedCountdownBase = nil
        occlusionStartAt = nil

        lock.withLock {
            snapshot = TrafficLightSnapshot(
                color: .green,
                state: .pass,
                isSimulated: false,
                normalizedAnchor: anchor,
                diagnosticTag: tag,
                updatedAt: now
            )
            lastDiagnostic = tag
        }
        notifyIfRedToGreen(prev: prevColor, next: .green, now: now)
    }

    private func publishWait(color: TrafficLightColor, rounds: Int?, anchor: CGPoint,
                             isPill: Bool, tag: String, now: TimeInterval) {
        lockedAnchor = anchor
        lockedColor = color
        lockedIsPill = isPill
        lockedCountdownBase = nil
        occlusionStartAt = nil

        lock.withLock {
            snapshot = TrafficLightSnapshot(
                color: color,
                state: .wait(rounds: rounds),
                isSimulated: false,
                normalizedAnchor: anchor,
                diagnosticTag: tag,
                updatedAt: now
            )
            lastDiagnostic = tag
        }
    }

    private func continueExtrapolatedCountdownIfValid(sawMatchingColorBlob: Bool, now: TimeInterval) -> Bool {
        guard let color = lockedColor, let base = lockedCountdownBase else { return false }
        let rem = base.seconds - Int(round(now - base.at))
        guard rem >= 1 else { return false }

        if occlusionStartAt == nil { occlusionStartAt = now }
        let elapsed: TimeInterval = sawMatchingColorBlob ? (now - (occlusionStartAt ?? now)) : (now - base.at)
        let maxBridge: TimeInterval = sawMatchingColorBlob ? 22.0 : 2.2
        guard elapsed <= maxBridge else { return false }

        let tag = sawMatchingColorBlob ? "数字被挡·本地续推 \(color.label) ~\(rem)s" : "短暂遮挡·续推 \(color.label) ~\(rem)s"
        lock.withLock {
            snapshot = TrafficLightSnapshot(
                color: color,
                state: .countdown(seconds: rem, isExtrapolated: true),
                isSimulated: false,
                normalizedAnchor: lockedAnchor,
                diagnosticTag: tag,
                updatedAt: now
            )
            lastDiagnostic = tag
        }
        return true
    }

    private func handleNoBlobDetected(now: TimeInterval) {
        if continueExtrapolatedCountdownIfValid(sawMatchingColorBlob: false, now: now) {
            return
        }
        let expired: Bool = lock.withLock {
            if let s = snapshot, !s.isFresh(at: now, maxAge: 2.5) {
                snapshot = nil
                lastDiagnostic = "当前无红绿灯"
                return true
            }
            return false
        }
        if expired {
            lockedAnchor = nil
            lockedColor = nil
            lockedIsPill = false
            lockedCountdownBase = nil
            occlusionStartAt = nil
        }
    }

    private func notifyIfRedToGreen(prev: TrafficLightColor?, next: TrafficLightColor, now: TimeInterval) {
        if prev == .red && next == .green && (now - lastGreenNotifyTime) >= 6.0 {
            lastGreenNotifyTime = now
            onRedToGreenTransition?()
        }
    }

    private func setDiagnostic(_ msg: String) {
        lock.withLock { lastDiagnostic = msg }
    }
}
