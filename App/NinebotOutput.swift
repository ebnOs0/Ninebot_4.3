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

    private let queue = DispatchQueue(label: "Ninebot_4.3.ninebot43", qos: .userInteractive)
    private let decodeQueue = DispatchQueue(label: "Ninebot_4.3.ninebot43.decode", qos: .userInteractive)
    private var session: Session?

    deinit { stop() }

    func start(localAddress: String, targetAddress: String,
               onState: @escaping (String) -> Void,
               onLog: @escaping (String) -> Void,
               requestKeyframe: @escaping () -> Void,
               onCarPlayControl: ((CarPlayControl, UInt8) -> Void)? = nil) {
        stop()
        let next = Session(queue: queue, decodeQueue: decodeQueue, onState: onState, onLog: onLog,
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
        let decodeQueue: DispatchQueue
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
        private var voltageOutput: NinebotUDPSocket?
        private var voltageSentAt: TimeInterval = -1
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
        private var boundIP = ""
        private var targetIP = ""
        private var nextNetworkCheck = 0.0
        private var heartbeatAttempts = 0
        private var lastNetworkError: String?
        private var heartbeatCount = 0
        private var controlCount = 0
        private var validReplies = 0
        private var decodedFrames = 0
        private var rebinds = 0
        private var nextKeyframeRequest = 0.0
        private var lastDiagnostic = 0.0
        private var decoder: TailingH264Decoder?
        private var parameters = VideoParameterSets(codec: .h264)
        private var waitingForIDR = true
        private var latest: CVPixelBuffer?
        private let canvas = InstrumentVideoCanvas()
        private var fresh = false
        private var socketOpenedAt = 0.0
        private var lastFrame = -Double.infinity
        private var lastCodecFailure = -Double.infinity
        private var nextHeartbeat = 0.0
        private var counter: UInt32 = .max
        private var lastReply: Double?
        private var sentPicture = false
        private var nextVideoFrame = 0.0
        private var jpegSendScheduled = false
        private var status = ""

        init(queue: DispatchQueue, decodeQueue: DispatchQueue, onState: @escaping (String) -> Void, onLog: @escaping (String) -> Void,
             requestKeyframe: @escaping () -> Void,
             onCarPlayControl: ((CarPlayControl, UInt8) -> Void)?) {
            self.queue = queue
            self.decodeQueue = decodeQueue
            self.onState = onState
            self.onLog = onLog
            self.requestKeyframe = requestKeyframe
            self.onCarPlayControl = onCarPlayControl
        }

        func start(_ local: String, _ target: String) {
            guard lock.withLock({ !cancelled && acceptingFrames }) else { return }
            targetIP = target
            boundIP = local
            ProjectionControlBus.shared.resetForNewProjection()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }

        // Only rebuild the instrument UDP pair. Keep the local CarPlay decoder alive.
        private func disconnectUDP(_ message: String, now: Double) {
            video?.close()
            control?.close()
            video = nil
            voltageOutput?.close()
            voltageOutput = nil
            voltageSentAt = -1
            control = nil
            pendingJPEGHeartbeats.removeAll()
            lastReply = nil
            nextHeartbeat = 0
            nextNetworkCheck = now + 1
            sentPicture = false
            lastRemoteKeySeq = nil
            if let r = rateRequest { HomeRateSync.shared.fail(r); rateRequest = nil }
            report(message)
        }

        private func checkNetwork(_ now: Double) {
            guard now >= nextNetworkCheck else { return }
            nextNetworkCheck = now + 1
            guard let primary = ReceiverConfiguration.wifiIPv4Address() else {
                disconnectUDP("等待仪表 Wi-Fi 恢复…", now: now)
                return
            }
            let destination = InstrumentRoute.target(configured: targetIP, local: primary)
            let peerIP = ReceiverConfiguration.wifiIPv4Address(onSameNetworkAs: destination)
            let ip = peerIP ?? primary
            if video != nil && boundIP == ip && targetIP == destination { return }
            targetIP = destination
            if video != nil { disconnectUDP("Wi-Fi 地址变化，重新连接仪表…", now: now) }
            do {
                let vp = NinebotH264Packetizer.videoPort
                let cp = NinebotH264Packetizer.controlPort
                let v = try NinebotUDPSocket(localIP: ip, localPort: vp, remoteIP: targetIP, remotePort: vp)
                let c = try NinebotUDPSocket(localIP: ip, localPort: cp, remoteIP: targetIP, remotePort: cp)
                video = v
                control = c
                socketOpenedAt = now
                boundIP = ip
                rebinds += 1
                report("等待九号仪表心跳…")
            } catch let e as NinebotSocketError where e.isPermissionDenied {
                disconnectUDP("请在 iPhone 设置中允许本地网络访问，正在重试…", now: now)
            } catch let e as NinebotSocketError where e.isPortBusy {
                lastNetworkError = e.localizedDescription
                disconnectUDP("投屏端口占用，请停止其他投屏应用，正在重试…", now: now)
            } catch let e as NinebotSocketError where e.isTransient || e.isRoutingError {
                lastNetworkError = e.localizedDescription
                disconnectUDP("等待仪表 Wi-Fi 恢复…", now: now)
            } catch { fail(error) }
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
            decodeQueue.async { [self] in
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
                    queue.async { [weak self] in
                        guard let self, self.active else { return }
                        self.decodedFrames += 1
                        self.latest = image
                        self.fresh = true
                        self.pendingJPEGInputTime = self.lastReply == nil ? nil : inputTime
                        self.scheduleFreshJPEG()
                    }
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
            guard active else { return }
            let now = ProcessInfo.processInfo.systemUptime
            checkNetwork(now)
            guard let video, let control else { return }
            if now - lastDiagnostic >= 2 {
                lastDiagnostic = now
                saveJPEGReport(status)
            }
            do {
                if now >= nextHeartbeat {
                    nextHeartbeat = now + 1
                    let snap = NinebotTelemetryStore.shared.current
                    if let lastReply, now-lastReply < Self.jpegReplyTimeout,
                       let cv = snap.freshVoltage(at: now), snap.voltageAt != voltageSentAt,
                       !boundIP.isEmpty {
                        if voltageOutput == nil {
                            voltageOutput = try? NinebotUDPSocket(localIP: boundIP, localPort: 0, remoteIP: targetIP, remotePort: 16871)
                        }
                        if let output = voltageOutput {
                            let msg = Data([78, 51, 86, 49, UInt8(cv >> 8), UInt8(truncatingIfNeeded: cv)])
                            do {
                                try output.send(msg, retryOnBackpressure: false)
                                voltageSentAt = snap.voltageAt
                            } catch {
                                output.close()
                                voltageOutput = nil
                            }
                        }
                    }
                    counter &+= 1
                    heartbeatAttempts += 1
                    do {
                        try control.send(NinebotJPEGPacketizer.heartbeat(counter: counter))
                        heartbeatCount += 1
                        pendingJPEGHeartbeats = pendingJPEGHeartbeats.filter { now - $0.value < Self.jpegReplyTimeout }
                        pendingJPEGHeartbeats[counter] = now
                    } catch let error as NinebotSocketError where error.isTransient || error.isRoutingError {
                        lastNetworkError = error.localizedDescription
                        if error.isRoutingError {
                            disconnectUDP("无法通过 Wi-Fi 到达仪表，正在重试…", now: now)
                            return
                        }
                    }
                }
                for _ in 0..<8 {
                    guard let response = try control.receive(toleratingRoutingErrors: true) else { break }
                    controlCount += 1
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
                        lastNetworkError = nil
                        validReplies += 1
                        lastReply = sentAt
                    }
                }
                guard let lastReply else {
                    if now - socketOpenedAt >= 8 {
                        disconnectUDP("仪表尚未回应，正在重新绑定投屏端口…", now: now)
                    } else if now - socketOpenedAt >= Self.jpegReplyTimeout {
                        report("未收到仪表回应，请检查本地网络权限、仪表 Wi-Fi 和投屏页面。")
                    }
                    return
                }
                guard now - lastReply < Self.jpegReplyTimeout else {
                    disconnectUDP("仪表心跳超时，正在重新连接…", now: now)
                    return
                }
                guard latest != nil else {
                    if now >= nextKeyframeRequest {
                        nextKeyframeRequest = now + 2
                        requestKeyframe()
                    }
                    report("仪表已回应，等待 CarPlay 视频解码…")
                    return
                }
                if !jpegSendScheduled { try sendJPEGFrame(to: video, at: now) }
                report(sentPicture ? CWL("手机已发送画面，仪表显示待确认。") : CWL("仪表已回应，等待发送画面…"))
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
            guard let latest else { return }

            guard now >= nextVideoFrame else { return }
            if let r = rateRequest, !HomeRateSync.shared.current(r) || now - rateStart > 2 {
                HomeRateSync.shared.fail(r)
                rateRequest = nil
                fresh = true
            }
            if rateRequest == nil, let r = HomeRateSync.shared.take(at:now) {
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
            if !fresh, now - lastFrame < 0.25 { return }

            let interval = 1.0 / Double(fps)
            if now - nextVideoFrame > interval * 2 || nextVideoFrame == 0 {
                nextVideoFrame = now + interval
            } else {
                nextVideoFrame += interval
            }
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
                let pace = packets.count > 8
                for (idx, packet) in packets.enumerated() {
                    guard active else { return }
                    try video.send(packet)
                    // Gentle micro-pacing prevents D13x AIC8800 Wi-Fi RX ring drops at 25-60 FPS.
                    if pace && ((idx + 1) % 6 == 0) && (idx + 1) < packets.count {
                        usleep(80)
                    }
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
            var lines = [time, state, "Wi-Fi \(boundIP) → \(targetIP)", counts,
                "解码 \(decodedFrames) 帧 · UDP 绑定 \(rebinds) 次",
                "心跳成功/尝试 \(heartbeatCount)/\(heartbeatAttempts) · 控制包收到 \(controlCount) · 有效回应 \(validReplies)"]
            if let lastNetworkError { lines.append("最近网络错误 " + lastNetworkError) }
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
            if let e = error as? NinebotSocketError { lastNetworkError = e.localizedDescription }
            if let e = error as? NinebotSocketError, e.isPermissionDenied {
                disconnectUDP("请在 iPhone 设置中允许本地网络访问，正在重试…", now: ProcessInfo.processInfo.systemUptime)
                return
            }
            if let e = error as? NinebotSocketError, e.isRoutingError || e.isPortBusy {
                disconnectUDP("投屏网络暂时不可用，正在重试…", now: ProcessInfo.processInfo.systemUptime)
                return
            }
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
            voltageOutput?.close()
            voltageOutput = nil
            voltageSentAt = -1
            control = nil
            video = nil
            decodeQueue.async { [weak self] in
                self?.decoder?.invalidate()
                self?.decoder = nil
            }
            latest = nil
        }
    }
}
