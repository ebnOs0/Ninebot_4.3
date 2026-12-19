import CoreImage
import Foundation
import ImageIO
import VideoToolbox

/// Streamlined Ninebot 4.3" (480×272) JPEG/RTP UDP 5012 + RTCP UDP 5013 output engine.
/// All legacy 5-inch H.264 and 7-inch KCP paths have been removed for minimal binary size and latency.
final class NinebotOutput {
    static let fourThreeFormat = (width: 480, height: 272, fps: 10)

    private static let reportKey = "ninebot43LastProjectionReport"
    static var lastProjectionReport: String? { UserDefaults.standard.string(forKey: reportKey) }

    private let queue = DispatchQueue(label: "Ninebot_4.3.ninebot43", qos: .userInitiated)
    private var session: Session?

    deinit { stop() }

    func start(localAddress: String, targetAddress: String,
               onState: @escaping (String) -> Void,
               onLog: @escaping (String) -> Void,
               requestKeyframe: @escaping () -> Void,
               onCarPlayControl: ((CarPlayControl, UInt8) -> Void)? = nil) {
        stop()
        let next = Session(queue: queue, onState: onState, onLog: onLog,
                           requestKeyframe: requestKeyframe, onCarPlayControl: onCarPlayControl)
        session = next
        queue.async {
            AsukaPerformance.shared.reset()
            next.start(localAddress, targetAddress)
        }
    }

    func append(_ data: Data, codec: VideoCodec, keyframe: Bool) {
        guard codec == .h264 else { return }
        session?.append(data, keyframe: keyframe)
    }

    func stop() {
        guard let previous = session else { return }
        session = nil
        previous.cancel()
        queue.async { previous.close() }
    }

    private final class Session: @unchecked Sendable {
        let queue: DispatchQueue
        let onState: (String) -> Void
        let onLog: (String) -> Void
        let requestKeyframe: () -> Void
        let onCarPlayControl: ((CarPlayControl, UInt8) -> Void)?
        private var lastRemoteKeySeq: UInt8?

        private let lock = NSLock()
        private var cancelled = false
        private var acceptingFrames = true
        private var queued = 0
        private var skipping = false
        private var decoded: CVPixelBuffer?
        private var decodeError: Error?

        private var timer: DispatchSourceTimer?
        private var video: NinebotUDPSocket?
        private var control: NinebotUDPSocket?
        private let jpegPacketizer = NinebotJPEGPacketizer()
        private var rateRequest: HomeRateSync.Request?
        private var rateStart = 0.0
        private var rateCount = 0
        private var jpegTimestamp: UInt32 = 0
        private var jpegFramesSent = 0
        private var jpegFramesDropped = 0
        private var pendingJPEGInputTime: TimeInterval?
        private var lastJPEGDeliveryMS: Int?
        private var lastJPEGReport = 0.0
        private static let jpegReplyTimeout: TimeInterval = 4
        private var pendingJPEGHeartbeats: [UInt32: TimeInterval] = [:]
        private var startupRetries = 0
        private var decoder: TailingH264Decoder?
        private var parameters = VideoParameterSets(codec: .h264)
        private var waitingForIDR = true
        private var latest: CVPixelBuffer?
        private let canvas = InstrumentVideoCanvas()
        private var fresh = false
        private let origin = ProcessInfo.processInfo.systemUptime
        private var lastFrame = -Double.infinity
        private var lastCodecFailure = -Double.infinity
        private var nextHeartbeat = 0.0
        private var counter: UInt32 = .max
        private var lastReply: Double?
        private var sentPicture = false
        private var nextVideoFrame = 0.0
        private var jpegSendScheduled = false
        private var status = ""

        init(queue: DispatchQueue, onState: @escaping (String) -> Void, onLog: @escaping (String) -> Void,
             requestKeyframe: @escaping () -> Void,
             onCarPlayControl: ((CarPlayControl, UInt8) -> Void)?) {
            self.queue = queue
            self.onState = onState
            self.onLog = onLog
            self.requestKeyframe = requestKeyframe
            self.onCarPlayControl = onCarPlayControl
        }

        func start(_ local: String, _ target: String) {
            guard lock.withLock({ !cancelled && acceptingFrames }) else { return }
            do {
                let videoPort = NinebotH264Packetizer.videoPort
                let controlPort = NinebotH264Packetizer.controlPort
                video = try NinebotUDPSocket(localIP: local, localPort: videoPort, remoteIP: target, remotePort: videoPort)
                control = try NinebotUDPSocket(localIP: local, localPort: controlPort, remoteIP: target, remotePort: controlPort)
                report(CWL("等待九号 4.3 寸仪表回应…"))
                ProjectionControlBus.shared.resetForNewProjection()
                let cfg = ProjectionDisplayConfigStore.shared.current
                let qText = cfg.clampedJPEGQuality >= 0.995 ? "不压缩(100%)" : "\(Int(cfg.clampedJPEGQuality * 100))%"
                onLog("九号 4.3 寸全屏 CarPlay：JPEG/RTP UDP 5012 · RTCP UDP 5013（含车机按键反控） · 480×272 @ \(cfg.carPlayFPS) FPS · 画质 \(qText)")
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(2))
                t.setEventHandler { [weak self] in self?.tick() }
                timer = t
                t.resume()
            } catch let error as NinebotSocketError where (error.isTransient || error.isRoutingError) && startupRetries < 8 {
                startupRetries += 1
                if startupRetries == 1 { onLog(error.localizedDescription) }
                report(CWL("未收到仪表回应，请检查 Wi-Fi 和仪表 IP。"))
                queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start(local, target) }
            } catch {
                fail(error)
            }
        }

        private var active: Bool { lock.withLock { !cancelled } }
        func cancel() { lock.withLock { cancelled = true } }

        func append(_ data: Data, keyframe: Bool) {
            let (accepted, needsKeyframe) = lock.withLock {
                guard !cancelled, acceptingFrames else { return (false, false) }
                if queued >= 6 {
                    let request = !skipping
                    skipping = true
                    return (false, request)
                }
                guard !skipping || keyframe else { return (false, false) }
                skipping = false
                queued += 1
                return (true, false)
            }
            if needsKeyframe { requestKeyframe() }
            guard accepted else { return }
            let inputTime = ProcessInfo.processInfo.systemUptime
            queue.async { [self] in
                defer { lock.withLock { queued -= 1 } }
                guard lock.withLock({ !cancelled && acceptingFrames }) else { return }
                decode(data, keyframe: keyframe, inputTime: inputTime)
            }
        }

        private func decode(_ data: Data, keyframe: Bool, inputTime: TimeInterval) {
            do {
                var picture: [Data] = []
                for unit in try AnnexB.units(in: data) {
                    if VideoCodec.h264.parameterSet(unit) != nil {
                        if parameters.absorb(unit) { waitingForIDR = true }
                    } else { picture.append(unit) }
                }
                if waitingForIDR {
                    guard parameters.isComplete, keyframe, !picture.isEmpty else { return }
                    guard ProcessInfo.processInfo.systemUptime - lastCodecFailure >= 0.5 else {
                        requestKeyframe()
                        return
                    }
                    decoder?.invalidate()
                    decoder = try TailingH264Decoder(
                        configuration: parameters.decoderConfigurationRecord(),
                        output: { [weak self] image in self?.lock.withLock { self?.decoded = image } },
                        failure: { [weak self] error in self?.lock.withLock { self?.decodeError = error } }
                    )
                    waitingForIDR = false
                }
                guard let decoder, !picture.isEmpty else { return }
                try decoder.decode(
                    AnnexB.lengthPrefixed(picture),
                    presentationTimeMicroseconds: Int64(ProcessInfo.processInfo.systemUptime * 1_000_000),
                    isKeyframe: keyframe
                )
                decoder.waitForFrames()
                let (image, error) = lock.withLock {
                    defer { decoded = nil; decodeError = nil }
                    return (decoded, decodeError)
                }
                if let error { throw error }
                if let image {
                    latest = image
                    fresh = true
                    pendingJPEGInputTime = lastReply == nil ? nil : inputTime
                    scheduleFreshJPEG()
                }
            } catch {
                decoder?.invalidate()
                decoder = nil
                lock.withLock { decoded = nil; decodeError = nil }
                waitingForIDR = true
                logCodecFailure(CWL("解码"), error)
                requestKeyframe()
            }
        }

        private func tick() {
            guard active, let video, let control else { return }
            let now = ProcessInfo.processInfo.systemUptime
            do {
                if now >= nextHeartbeat {
                    nextHeartbeat = now + 1
                    counter &+= 1
                    do {
                        try control.send(NinebotJPEGPacketizer.heartbeat(counter: counter))
                        pendingJPEGHeartbeats = pendingJPEGHeartbeats.filter { now - $0.value < Self.jpegReplyTimeout }
                        pendingJPEGHeartbeats[counter] = now
                    } catch let error as NinebotSocketError where error.isTransient || error.isRoutingError {}
                }
                for _ in 0..<8 {
                    guard let response = try control.receive(toleratingRoutingErrors: true) else { break }
                    if response.count >= 12, response[1] == 204 {
                        let subtype = response[0] & 31
                        if subtype == 9 && response[0] == 0x89 &&
                            response[8...11].elementsEqual([78,51,80,70]) {
                            AsukaPerformance.shared.receive(response, at: now)
                            continue
                        }
                        if subtype == 8, response.count == 16, response[0] == 0x88,
                           response[2] == 0, response[3] == 3, response[8...11].elementsEqual([78,51,72,90]),
                           let r = rateRequest, response[12] == r.target.rawValue, response[15] == 0,
                           HomeRateSync.shared.current(r), now < r.expiry, response[13] == r.nonce, Int(response[14]) == r.fps,
                           now - rateStart <= 2 {
                            HomeRateSync.shared.finish(r,confirmed:true)
                            rateRequest = nil
                            fresh = true
                        } else if subtype == 1 {
                            onLog("九号 4.3 寸 RTCP 反馈：仪表报告链路丢包 (subtype=1)")
                        } else if subtype == 2, response.count >= 16 {
                            let reqFPS = (UInt32(response[12]) << 24) | (UInt32(response[13]) << 16)
                                       | (UInt32(response[14]) << 8) | UInt32(response[15])
                            onLog("九号 4.3 寸 RTCP 反馈：仪表建议帧率 \(reqFPS) FPS (subtype=2)")
                        } else if subtype == 7, response.count >= 16,
                                  response[8] == 0x4E, response[9] == 0x33, response[10] == 0x4B, response[11] == 0x59,
                                  response[12] == 0x4B {
                            // Asuka OS 2.1 handlebar reverse-control packet ("N3KY" + 'K', seq, action, keyIdx)
                            let seq = response[13]
                            let action = response[14]
                            let keyIdx = response[15]
                            if seq != lastRemoteKeySeq {
                                lastRemoteKeySeq = seq
                                if let ctrl = Self.mapRemoteKeyAction(action) {
                                    onLog("车机按键反控 CarPlay：seq=\(seq) key=\(keyIdx) → \(ctrl.title)")
                                    onCarPlayControl?(ctrl, keyIdx)
                                }
                            }
                        }
                    }
                    if let reply = NinebotH264Packetizer.heartbeatReplyCounter(response), counter &- reply < 8 {
                        guard let sentAt = pendingJPEGHeartbeats.removeValue(forKey: reply),
                              sentAt > (lastReply ?? -.infinity),
                              now - sentAt < Self.jpegReplyTimeout else { continue }
                        if lastReply == nil {
                            onLog(CWL("九号 4.3 寸收到 RTCP 回应 #{1}", [String(describing: reply)]))
                        }
                        lastReply = sentAt
                    }
                }
                guard let lastReply else {
                    if now - origin >= Self.jpegReplyTimeout { report(CWL("未收到仪表回应，请检查 Wi-Fi 和仪表 IP。")) }
                    return
                }
                guard now - lastReply < Self.jpegReplyTimeout else {
                    let message = CWL("仪表已停止回应，4.3 寸投屏已结束。")
                    onLog(message)
                    report(message)
                    close()
                    return
                }
                if !jpegSendScheduled { try sendJPEGFrame(to: video, at: now) }
                report(sentPicture ? CWL("仪表已回应，正在实时推流 480×272。") : CWL("仪表已回应，等待发送画面…"))
            } catch {
                fail(error)
            }
        }

        private func scheduleFreshJPEG() {
            guard !jpegSendScheduled, latest != nil, let lastReply else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastReply < Self.jpegReplyTimeout else { return }
            jpegSendScheduled = true
            queue.asyncAfter(deadline: .now() + max(0, nextVideoFrame - now)) { [weak self] in
                guard let self else { return }
                self.jpegSendScheduled = false
                guard self.active, self.fresh, let video = self.video else { return }
                do { try self.sendJPEGFrame(to: video, at: ProcessInfo.processInfo.systemUptime) }
                catch { self.fail(error) }
            }
        }

        private static func mapRemoteKeyAction(_ action: UInt8) -> CarPlayControl? {
            switch action {
            case 1: return .knobPrevious  // UP short
            case 2: return .knobNext      // DOWN short
            case 3: return .select        // MID short
            case 4: return .back          // UP long
            case 5: return .home          // DOWN long
            case 6: return .playPause     // UP double
            case 7: return .siri          // DOWN double / right-rear CUSTOM long
            default: return nil
            }
        }

        private func sendJPEGFrame(to video: NinebotUDPSocket, at now: Double) throws {
            let format = NinebotOutput.fourThreeFormat
            guard let lastReply, now - lastReply < Self.jpegReplyTimeout else { return }
            let config = ProjectionDisplayConfigStore.shared.current
            let fps = config.targetFPS(for: .carPlay)
            let isDynamic = (latest == nil)

            guard now >= nextVideoFrame else { return }
            if let r = rateRequest, !HomeRateSync.shared.current(r) || now - rateStart > 2 {
                HomeRateSync.shared.fail(r)
                rateRequest = nil
                fresh = true
            }
            if rateRequest == nil, latest != nil, let r = HomeRateSync.shared.take(at:now) {
                rateRequest = r
                rateStart = now
                rateCount = 0
            }
            if let r = rateRequest, rateCount < 5, now-rateStart < 0.75 {
                nextVideoFrame = now + 0.10
                rateCount += 1
                jpegTimestamp = UInt32(truncatingIfNeeded: Self.unixMilliseconds)
                do {
                    for packet in try jpegPacketizer.packets(for:r.image,timestamp:jpegTimestamp) {
                        guard active else { return }
                        try video.send(packet)
                    }
                } catch let e as NinebotSocketError where e.isTransient { }
                fresh = true
                return
            }
            if !isDynamic, !fresh, now - lastFrame < 0.25 { return }

            nextVideoFrame = now + (1.0 / Double(fps))
            lastFrame = now
            let bounds = CGRect(x: 0, y: 0, width: format.width, height: format.height)
            let refresh = fresh
            fresh = false
            let inputTime = pendingJPEGInputTime
            pendingJPEGInputTime = nil

            let telemetry = NinebotTelemetryStore.shared.current
            let radar = RadarStore.shared.current

            guard let jpeg = canvas.jpegNinebot43(
                latest,
                in: bounds,
                refresh: refresh,
                mode: .carPlay,
                config: config,
                telemetry: telemetry,
                radar: radar,
                toast: nil,
                now: now
            ) else {
                logCodecFailure(CWL("JPEG 编码"), ConfigurationError(CWL("无法生成九号 4.3 寸画面")))
                return
            }
            jpegTimestamp = UInt32(truncatingIfNeeded: Self.unixMilliseconds)
            let packets = try jpegPacketizer.packets(for: jpeg, timestamp: jpegTimestamp)
            do {
                for packet in packets {
                    guard active else { return }
                    try video.send(packet)
                }
                sentPicture = true
                jpegFramesSent += 1
                if let inputTime {
                    lastJPEGDeliveryMS = Int(((ProcessInfo.processInfo.systemUptime - inputTime) * 1_000).rounded())
                }
            } catch let error as NinebotSocketError where error.isTransient {
                jpegFramesDropped += 1
            }
            if now - lastJPEGReport >= 5 {
                lastJPEGReport = now
                saveJPEGReport(status)
                let latStr = lastJPEGDeliveryMS.map { " · 延迟 \($0)ms" } ?? ""
                onLog("九号 4.3 寸全屏 CarPlay [@ \(fps)FPS]：已发送 \(jpegFramesSent) 帧，丢弃 \(jpegFramesDropped) 帧，当前 \(jpeg.count) 字节\(latStr)")
            }
        }

        private func saveJPEGReport(_ state: String) {
            let time = DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .medium)
            let counts = CWL("手机已发送 {1} 帧，丢弃 {2} 帧。", [String(jpegFramesSent), String(jpegFramesDropped)])
            var lines = [time, state, counts]
            if let lastJPEGDeliveryMS { lines.append("最近新画面：手机收到至发出 \(lastJPEGDeliveryMS) ms") }
            UserDefaults.standard.set(lines.joined(separator: "\n"), forKey: NinebotOutput.reportKey)
        }

        private static var unixMilliseconds: UInt64 { UInt64(Date().timeIntervalSince1970 * 1_000) }

        private func logCodecFailure(_ stage: String, _ error: Error) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastCodecFailure > 4 { onLog(CWL("九号{1}恢复：{2}", [stage, error.localizedDescription])) }
            lastCodecFailure = now
        }

        private func report(_ message: String) {
            guard active, message != status else { return }
            status = message
            saveJPEGReport(message)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.onState(message)
            }
        }

        private func fail(_ error: Error) {
            let message = CWL("九号输出失败：{1}", [error.localizedDescription])
            onLog(message)
            report(message)
            close()
        }

        func close() {
            guard lock.withLock({
                let wasOpen = acceptingFrames
                acceptingFrames = false
                return wasOpen
            }) else { return }
            if let r = rateRequest { HomeRateSync.shared.fail(r); rateRequest = nil }
            timer?.cancel()
            timer = nil
            if !status.isEmpty { saveJPEGReport(status) }
            if let lastReply, ProcessInfo.processInfo.systemUptime - lastReply < Self.jpegReplyTimeout {
                try? control?.send(jpegPacketizer.bye(timestamp: jpegTimestamp, unixMilliseconds: Self.unixMilliseconds))
            }
            control = nil
            video = nil
            decoder?.invalidate()
            decoder = nil
            latest = nil
        }
    }
}
