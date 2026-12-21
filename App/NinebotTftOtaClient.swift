import Foundation
import CryptoKit
import Network

// MARK: - Verified Ninebot N3 4.3" TFT 1945 Firmware Classification & Safety Validator

enum NinebotTftFirmwareKind: Equatable {
    case custom(Int), stock, rejected(String)
    var isAllowed: Bool { if case .rejected = self { return false }; return true }
    var isStockRestore: Bool { self == .stock }
    var isCustomFirmware: Bool { if case .custom = self { return true }; return false }
    var shortLabel: String {
        switch self {
        case .custom(let n): return n == 1 ? "仪表 OS" : "仪表 OS + \(n-1) 项资源"
        case .stock: return "原厂 1945 OS"
        case .rejected(let reason): return reason
        }
    }
    var badgeTitle: String { shortLabel }
}

struct NinebotTftFirmwareInspection: Equatable {
    let url: URL
    let fileName: String
    let fileSize: Int
    let partitionCount: Int
    let md5Bytes: Data
    let md5Hex: String
    let sha256Hex: String
    let iapCRC: UInt32
    let appCheckCode: Int

    let kind: NinebotTftFirmwareKind

    var iapCRCHex: String { String(format: "0x%08X", iapCRC) }
    var packetCount128B: Int { (fileSize + NinebotTftOtaProtocol.packetPayloadSize - 1) / NinebotTftOtaProtocol.packetPayloadSize }
    var sizeMBString: String { String(format: "%.2f MB (%d B)", Double(fileSize) / 1_048_576.0, fileSize) }
}

enum NinebotTftFirmwareValidator {
    /// Known QEMU/simulator inner SHA-256 digests that share real partition names and must never be flashed to a vehicle.
    private static let simulatorDigests: Set<String> = [
        "f7e27df16b27995f511cd25e08bde2cac02ec71dc77cb804789ac64c3acf1262",
        "2e4c78eaeb9e3e311c917fc62df8873ea15b406f2d530b9322d3772624e6659a",
        "983f59ca6dcb0ffa6c7166b9faf34bd68bcfb4316f626a4a8c036fdf8b9c2f8c",
        "5c196af755c3c51cdf107cd54c0877c989a86bf5f3c4f2b93b3ed49de0a666b3",
        "882564bfb009e039abca095202cbdf6eabb98948501ed81639de3b2e274d5527",
        "7cd2ed526aeda89ee67fd82127301f393a9734906d62bfd44c81137800dd303d",
        "2d705f18a8b9b83edcc04a454b8cab08bd7307d17f9e24676f02fd0bbf31033f",
        "1231f5686eb4c48e981ed144a7e5714960f2e6e3ce4d7c3f64fb830cb791cd06",
        "3f9b7fe181400db04b5aeee25d9c3ccf75985d9643f959122b21782ea66dc850",
        "d7ddb2124f2dec9de886072ab6f45adb61808240eda46455554d2910994f8f25",
        "893d4fc6e8dd10184cef4897864febb5864ed15cbe5716fe5d448064d9c7e561",
        "b849a974bd801104ec174a46814ed219062fc752a9a801d402f23ed4591d9cea",
        "9c73f9100509d3b0af12b72462c041e2166d74b3f9d9a08b6a5553d51f75005c",
        "fa978978db99276e694f9584079d5b7190334456959f1c13e4744391ef0674fe",
        "314ae2a248535a12e2df2f40842c0e93592bf37a26193cff2d02dc974901c32f"
    ]

    static func partitionCount(_ data: Data) -> Int {
        let sha = SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
        if simulatorDigests.contains(sha) {
            return -5
        }
        var copy = data
        return copy.withUnsafeMutableBytes { ptr in
            Int(n3InspectOTA(ptr.bindMemory(to: UInt8.self).baseAddress, ptr.count))
        }
    }

    static func computeIapCRC(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        data.withUnsafeBytes { raw in
            for b in raw.bindMemory(to: UInt8.self) {
                sum &+= UInt32(b)
            }
        }
        return ~sum
    }

    /// Official Ninebot App `checkCode = Math.abs((int)iapCRC * 17) % 100_000_000` (32-bit wrapping multiply, matching `02-固件升级协议.md` & `build_report.json`).
    static func computeAppCheckCode(iapCRC: UInt32) -> Int {
        let wrapped = Int32(bitPattern: iapCRC) &* 17
        return Int(abs(Int64(wrapped)) % 100_000_000)
    }

    static func inspect(url: URL) throws -> NinebotTftFirmwareInspection {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return inspect(data: data, url: url, fileName: url.lastPathComponent)
    }

    static func inspect(data: Data, url: URL, fileName: String) -> NinebotTftFirmwareInspection {
        let md5Digest = Insecure.MD5.hash(data: data)
        let md5Bytes = Data(md5Digest)
        let md5Hex = md5Bytes.map { String(format: "%02x", $0) }.joined()
        let sha256Hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let crc = computeIapCRC(data)
        let checkCode = computeAppCheckCode(iapCRC: crc)
        let count: Int
        if simulatorDigests.contains(sha256Hex) {
            count = -5
        } else {
            var copy = data
            count = copy.withUnsafeMutableBytes { ptr in
                Int(n3InspectOTA(ptr.bindMemory(to: UInt8.self).baseAddress, ptr.count))
            }
        }
        let kind: NinebotTftFirmwareKind
        switch count {
        case -5: kind = .rejected("这是模拟器专用固件，禁止刷入车辆。")
        case -4: kind = .rejected("含 BL、BLE、未知分区或不支持的资源路径，整包已拒绝。")
        case -2: kind = .rejected("固件容器或分区损坏，请重新获取。")
        case ...0: kind = .rejected("无法确认 N3 仪表固件结构，已阻止写入。")
        case 1 where md5Hex == "161b9a3b4b9735a620b7535acee1da3b":
            kind = .stock // Identify the original restore slot only, never authorize by digest.
        default: kind = .custom(count)
        }

        return NinebotTftFirmwareInspection(
            url: url,
            fileName: fileName,
            fileSize: data.count,
            partitionCount: count,
            md5Bytes: md5Bytes,
            md5Hex: md5Hex,
            sha256Hex: sha256Hex,
            iapCRC: crc,
            appCheckCode: checkCode,
            kind: kind
        )
    }
}

// MARK: - Local Offline Firmware Vault (Documents/TFTFirmware/)

final class NinebotTftFirmwareVault {
    static let shared = NinebotTftFirmwareVault()

    private init() {}

    var directoryURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TFTFirmware", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var stock1945URL: URL { directoryURL.appendingPathComponent("stock_1945.bin") }
    var customCandidateURL: URL { directoryURL.appendingPathComponent("custom_candidate.bin") }

    func currentStockRestore() -> NinebotTftFirmwareInspection? {
        guard FileManager.default.fileExists(atPath: stock1945URL.path),
              let info = try? NinebotTftFirmwareValidator.inspect(url: stock1945URL),
              info.kind.isStockRestore else { return nil }
        return info
    }

    func currentCustomCandidate() -> NinebotTftFirmwareInspection? {
        guard FileManager.default.fileExists(atPath: customCandidateURL.path),
              let info = try? NinebotTftFirmwareValidator.inspect(url: customCandidateURL),
              info.kind.isCustomFirmware else { return nil }
        return info
    }

    /// Re-reads and re-verifies firmware bytes from disk right before opening TCP 16868.
    func loadVerifiedFirmwareForFlash(asStockRestore: Bool) throws -> (Data, NinebotTftFirmwareInspection) {
        let url = asStockRestore ? stock1945URL : customCandidateURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NinebotTftOtaError.preflightFailed(
                asStockRestore
                    ? "尚未导入原厂 1945 还原固件，请先导入 Stock-1945-OS-Only-Restore.bin。"
                    : "尚未导入定制固件，请先导入兼容的 .bin 文件。"
            )
        }
        let data = try Data(contentsOf: url)
        let info = NinebotTftFirmwareValidator.inspect(data: data, url: url, fileName: url.lastPathComponent)
        guard info.kind.isAllowed else {
            throw NinebotTftOtaError.preflightFailed("磁盘固件二次校验失败：\(info.kind.badgeTitle)")
        }
        if asStockRestore && !info.kind.isStockRestore {
            throw NinebotTftOtaError.preflightFailed("原厂还原槽文件类型异常：\(info.kind.shortLabel)")
        }
        if !asStockRestore && !info.kind.isCustomFirmware {
            throw NinebotTftOtaError.preflightFailed("定制固件槽文件类型异常：\(info.kind.shortLabel)")
        }
        return (data, info)
    }

    /// Imports a user-selected `.bin` file into the requested vault slot after full validation.
    func importFirmware(from pickedURL: URL, asStockRestore: Bool) throws -> NinebotTftFirmwareInspection {
        let accessed = pickedURL.startAccessingSecurityScopedResource()
        defer { if accessed { pickedURL.stopAccessingSecurityScopedResource() } }

        let size = try pickedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 && size <= 28 * 1024 * 1024 else {
            throw NinebotTftOtaError.preflightFailed("文件大小不在支持范围内")
        }
        let data = try Data(contentsOf: pickedURL)
        let inspection = NinebotTftFirmwareValidator.inspect(
            data: data,
            url: pickedURL,
            fileName: pickedURL.lastPathComponent
        )
        guard inspection.kind.isAllowed else {
            throw NinebotTftOtaError.preflightFailed(inspection.kind.badgeTitle)
        }
        if asStockRestore && !inspection.kind.isStockRestore {
            throw NinebotTftOtaError.preflightFailed(
                "原厂槽仅用于原厂 1945 OS 单分区还原包，其他兼容包请用定制槽。"
            )
        }
        if !asStockRestore && !inspection.kind.isCustomFirmware {
            throw NinebotTftOtaError.preflightFailed(
                "已识别为原厂还原包，请放入还原槽。"
            )
        }
        let dest = asStockRestore ? stock1945URL : customCandidateURL
        try data.write(to: dest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return NinebotTftFirmwareValidator.inspect(data: data, url: dest, fileName: pickedURL.lastPathComponent)
    }
}

// MARK: - N3 4.3" TFT 1945 TCP 16868 5A A5 Protocol Codec (Cross-Verified vs Stock 1945 & Official App 6.10.10)

enum NinebotTftOtaError: LocalizedError, Equatable {
    case preflightFailed(String)
    case localNetworkDenied
    case connectionUnavailable(String)
    case protocolError(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .preflightFailed(let msg): return msg
        case .localNetworkDenied:
            return "没有「本地网络」权限：请到 iPhone「设置 → 隐私与安全性 → 本地网络」中允许 Ninebot_4.3 访问本地网络。"
        case .connectionUnavailable(let msg): return msg
        case .protocolError(let msg): return msg
        case .cancelled: return "已取消本次固件刷写（传输未完成，仪表不会安装）。"
        }
    }
}

enum NinebotTftOtaProtocol {
    /// Verified Ninebot N3 4.3" TFT 1945 AP gateway & TCP OTA server (`0x4002991e`: `0x41E4` = 16868).
    static let defaultHost = "192.168.100.1"
    static let defaultPort: UInt16 = 16868
    static let srcApp: UInt8 = 0x3E
    static let dstTFT: UInt8 = 0x23
    static let packetPayloadSize = 128      // Verified at 0x401A436C (sltiu len, 129) & 0x401A5656 (<< 7)
    static let defaultWindowN3 = 255        // Verified at 0x40326E98 (t_ack = 0xFF = 255 on N3 4.3" TFT 1945)

    static let cmdIapBegin: UInt8 = 7
    static let cmdIapWrite: UInt8 = 8
    static let cmdIapCRC: UInt8 = 9
    static let cmdFirmwareReset: UInt8 = 10
    static let cmdAck: UInt8 = 11

    struct Frame: Equatable {
        let raw: Data
        let src: UInt8
        let dst: UInt8
        let command: UInt8
        let index: UInt8
        let payload: Data

        var status: UInt8 { index }

        /// Validates `5A A5 len src dst cmd idx payload csum_lo csum_hi`.
        init?(rawBytes bytes: Data) {
            guard bytes.count >= 9, bytes[bytes.startIndex] == 0x5A, bytes[bytes.startIndex + 1] == 0xA5 else { return nil }
            let len = Int(bytes[bytes.startIndex + 2])
            guard len <= NinebotTftOtaProtocol.packetPayloadSize, bytes.count == len + 9 else { return nil }
            let body = Array(bytes[(bytes.startIndex + 2) ..< (bytes.startIndex + 7 + len)])
            let expected = NinebotTftOtaProtocol.frameChecksum(body)
            let actual = UInt16(bytes[bytes.startIndex + 7 + len]) | (UInt16(bytes[bytes.startIndex + 8 + len]) << 8)
            guard actual == expected else { return nil }
            self.raw = bytes
            self.src = bytes[bytes.startIndex + 3]
            self.dst = bytes[bytes.startIndex + 4]
            self.command = bytes[bytes.startIndex + 5]
            self.index = bytes[bytes.startIndex + 6]
            self.payload = Data(bytes[(bytes.startIndex + 7) ..< (bytes.startIndex + 7 + len)])
        }

        init(src: UInt8, dst: UInt8, command: UInt8, index: UInt8, payload: Data, raw: Data = Data()) {
            self.raw = raw
            self.src = src
            self.dst = dst
            self.command = command
            self.index = index
            self.payload = payload
        }
    }

    /// Computes exact 16-bit Ninebot `5A A5` frame checksum (`~sum(bytes) & 0xFFFF`, verified at `0x401AA476`).
    static func frameChecksum(_ body: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for b in body { sum &+= UInt32(b) }
        return UInt16(truncatingIfNeeded: ~sum)
    }

    static func encodeFrame(src: UInt8 = srcApp, dst: UInt8 = dstTFT,
                            command: UInt8, index: UInt8, payload: Data = Data()) -> Data {
        precondition(payload.count <= packetPayloadSize, "5A A5 payload exceeds 128 bytes")
        var body: [UInt8] = [UInt8(payload.count), src, dst, command, index]
        body.append(contentsOf: payload)
        let cksum = frameChecksum(body)
        var wire = Data(capacity: 2 + body.count + 2)
        wire.append(0x5A)
        wire.append(0xA5)
        wire.append(contentsOf: body)
        wire.append(UInt8(cksum & 0xFF))
        wire.append(UInt8((cksum >> 8) & 0xFF))
        return wire
    }

    /// Builds `iapBegin` (`cmd=7, idx=0, payload = uint32LE(size) + 16B raw MD5`) activating TFT OTA v3.
    static func encodeIapBegin(fileSize: Int, md5Bytes: Data) -> Data {
        var payload = Data(capacity: 20)
        var sz = UInt32(fileSize).littleEndian
        withUnsafeBytes(of: &sz) { payload.append(contentsOf: $0) }
        payload.append(md5Bytes.prefix(16))
        return encodeFrame(command: cmdIapBegin, index: 0, payload: payload)
    }

    /// Builds `iapWrite` (`cmd=8, idx = packetIndex % tAck` for v3, or `packetIndex & 0xFF` for v1).
    static func encodeIapWrite(packetIndex: Int, otaVersion: UInt8, tAck: Int, chunk: Data) -> Data {
        let idxByte: UInt8
        if otaVersion == 3 {
            idxByte = UInt8(packetIndex % max(1, tAck))
        } else {
            idxByte = UInt8(packetIndex & 0xFF)
        }
        return encodeFrame(command: cmdIapWrite, index: idxByte, payload: chunk)
    }

    /// Builds `iapCRC` (`cmd=9, idx=0, payload = uint32LE(~sum)`).
    static func encodeIapCRC(_ crc: UInt32) -> Data {
        var payload = Data(capacity: 4)
        var c = crc.littleEndian
        withUnsafeBytes(of: &c) { payload.append(contentsOf: $0) }
        return encodeFrame(command: cmdIapCRC, index: 0, payload: payload)
    }

    /// Builds `firmwareReset` (`cmd=10, idx=0, empty payload`, matching stock 1945 `mcu_reset_process`).
    static func encodeFirmwareReset() -> Data {
        encodeFrame(command: cmdFirmwareReset, index: 0, payload: Data())
    }

    struct BeginAck: Equatable {
        let status: UInt8      // 0=OK, 1=too large, 4=condition fail (speed>0), 6=busy, 9=speed/error
        let otaVersion: UInt8  // 3 (v3 with MD5 + t_ack) or 1
        let tAck: Int          // ACK window (1..255; N3 4.3" TFT 1945 uses 255)
        let recvedIndex: Int32 // < 0 (bit 31 set, e.g. -1 or 0x80000000) = fresh start; >= 0 = breakpoint resume

        /// Official Ninebot App (`UpdateInfo.java:30-34`): bit 31 set (< 0) means start from packet 0.
        var startPacketIndex: Int { recvedIndex < 0 ? 0 : Int(recvedIndex) + 1 }
        var isResuming: Bool { recvedIndex >= 0 }
    }

    static func parseBeginAck(_ frame: Frame) -> BeginAck? {
        guard frame.command == cmdAck else { return nil }
        if frame.payload.count >= 7 {
            let b = [UInt8](frame.payload)
            let ver = b[0]
            var tAck = Int(UInt16(b[1]) | (UInt16(b[2]) << 8))
            if tAck <= 0 || tAck > 255 { tAck = defaultWindowN3 }
            let rawIdx = UInt32(b[3]) | (UInt32(b[4]) << 8) | (UInt32(b[5]) << 16) | (UInt32(b[6]) << 24)
            let recved = Int32(bitPattern: rawIdx)
            return BeginAck(status: frame.index, otaVersion: ver, tAck: tAck, recvedIndex: recved)
        }
        return BeginAck(status: frame.index, otaVersion: 1, tAck: 1, recvedIndex: -1)
    }

    struct WriteAck: Equatable {
        let status: UInt8       // 0=OK, 4=condition fail, 5=index error (resume!), 8=verify fail, 9=error
        let recvedIndex: Int32? // Last accepted packet index on TFT (4B LE for v3)
    }

    static func parseWriteAck(_ frame: Frame, otaVersion: UInt8) -> WriteAck? {
        guard frame.command == cmdAck else { return nil }
        if otaVersion == 3, frame.payload.count >= 4 {
            let b = [UInt8](frame.payload)
            let raw = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
            return WriteAck(status: frame.index, recvedIndex: Int32(bitPattern: raw))
        } else if otaVersion != 3, frame.payload.count >= 1 {
            return WriteAck(status: frame.index, recvedIndex: Int32(Int8(bitPattern: frame.payload[frame.payload.startIndex])))
        }
        return WriteAck(status: frame.index, recvedIndex: nil)
    }

    /// Unified status text matching Ninebot Official App & N3 4.3" TFT 1945 `ota_protocol.c`.
    static func statusDescription(_ code: UInt8) -> String {
        switch code {
        case 0:  return "成功 (0)"
        case 1:  return "固件体积超出仪表存储限制，已被拒绝 (1)"
        case 3:  return "仪表写入 Flash/存储失败，已停止 (3)"
        case 4:  return "升级条件不满足或会话被中止（请确保车辆静止、通电且电量充足）(4)"
        case 5:  return "包序号错位，仪表请求断点重传 (5)"
        case 6:  return "仪表正在升级或忙 (6)"
        case 7:  return "固件包头或包长无效，仪表已拒绝（不会安装）(7)"
        case 8:  return "固件完整性校验失败（MD5/CRC 不符），仪表已放弃安装 (8)"
        case 9:  return "仪表拒绝升级或状态异常（请确认车辆完全静止）(9)"
        case 11: return "仪表拒绝 TFT 写入 (11)"
        default: return "仪表返回未知状态码 (\(code))"
        }
    }

    /// Validates that `host` is a local/private IPv4 address.
    static func isValidLocalInstrumentIPv4(_ host: String) -> Bool {
        guard let addr = IPv4Address(host) else { return false }
        let o = Array(addr.rawValue)
        guard o.count == 4 else { return false }
        let isPrivate = o[0] == 10
            || (o[0] == 172 && (16...31).contains(o[1]))
            || (o[0] == 192 && o[1] == 168)
            || (o[0] == 169 && o[1] == 254)
        return isPrivate && o[3] != 0 && o[3] != 255
    }

    /// Strict TCP stream parser yielding only `src == 0x23 -> dst == 0x3E, cmd == 0x0B` responses.
    struct ResponseStream {
        enum Outcome: Equatable {
            case response(Frame)
            case invalid
        }

        private var buffer = Data()

        mutating func append(_ chunk: Data) {
            buffer.append(chunk)
        }

        mutating func next() -> Outcome? {
            while true {
                while buffer.count >= 2, !(buffer[buffer.startIndex] == 0x5A && buffer[buffer.startIndex + 1] == 0xA5) {
                    buffer.removeFirst()
                }
                if buffer.count == 1 {
                    if buffer[buffer.startIndex] != 0x5A { buffer.removeAll(keepingCapacity: true) }
                    return nil
                }
                guard buffer.count >= 3 else { return nil }
                let len = Int(buffer[buffer.startIndex + 2])
                guard len <= packetPayloadSize else {
                    buffer.removeFirst()
                    continue
                }
                let total = len + 9
                guard buffer.count >= total else { return nil }
                let candidate = Data(buffer.prefix(total))
                buffer.removeFirst(total)
                guard let frame = Frame(rawBytes: candidate) else { return .invalid }
                guard frame.src == dstTFT, frame.dst == srcApp, frame.command == cmdAck else { continue }
                return .response(frame)
            }
        }
    }
}

// MARK: - Deterministic, Cancellation-Safe & Timer-Leak-Free TCP Transport Layer

enum NinebotTftTcpChunk: Equatable {
    case data(Data)
    case closed(String?)
    case timeout
}

protocol NinebotTftTcpConnection: AnyObject {
    func open() async throws
    func send(_ data: Data) async throws
    func receive(timeout: TimeInterval?) async -> NinebotTftTcpChunk
    func close()
}

private final class NinebotTftInboundBuffer {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<NinebotTftTcpChunk, Never>
    }

    private let lock = NSLock()
    private let timerQueue = DispatchQueue(label: "Ninebot_4.3.tftOta.timeout")
    private var chunks: [Data] = []
    private var waiters: [Waiter] = []
    private var timers: [UUID: DispatchWorkItem] = [:]
    private var closed = false
    private var closeReason: String?

    func push(_ data: Data) {
        lock.lock()
        let waiter: Waiter? = waiters.isEmpty ? nil : waiters.removeFirst()
        if let waiter {
            timers.removeValue(forKey: waiter.id)?.cancel()
        } else {
            chunks.append(data)
        }
        lock.unlock()
        waiter?.continuation.resume(returning: .data(data))
    }

    func close(reason: String?) {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        closeReason = reason
        let pending = waiters
        waiters.removeAll()
        let works = Array(timers.values)
        timers.removeAll()
        lock.unlock()
        for work in works { work.cancel() }
        for waiter in pending { waiter.continuation.resume(returning: .closed(reason)) }
    }

    func next(timeout: TimeInterval?) async -> NinebotTftTcpChunk {
        let id = UUID()
        let timer = timeout.map { _ in
            DispatchWorkItem { [weak self] in self?.timedOut(id) }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                if !chunks.isEmpty {
                    let chunk = chunks.removeFirst()
                    lock.unlock()
                    timer?.cancel()
                    continuation.resume(returning: .data(chunk))
                    return
                }
                if closed || Task.isCancelled {
                    let reason = closeReason
                    lock.unlock()
                    timer?.cancel()
                    continuation.resume(returning: .closed(reason))
                    return
                }
                waiters.append(Waiter(id: id, continuation: continuation))
                if let timer { timers[id] = timer }
                lock.unlock()
                if let timer, let timeout {
                    timerQueue.asyncAfter(deadline: .now() + timeout, execute: timer)
                }
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(id)
        }
    }

    private func cancelWaiter(_ id: UUID) {
        lock.lock()
        guard let idx = waiters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let waiter = waiters.remove(at: idx)
        timers.removeValue(forKey: id)?.cancel()
        let reason = closeReason
        lock.unlock()
        waiter.continuation.resume(returning: .closed(reason))
    }

    private func timedOut(_ id: UUID) {
        lock.lock()
        guard let idx = waiters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let waiter = waiters.remove(at: idx)
        timers.removeValue(forKey: id)
        lock.unlock()
        waiter.continuation.resume(returning: .timeout)
    }
}

/// Network.framework TCP connection hardened for N3 4.3" TFT 1945 OTA:
/// - `tcp.noDelay = true`, `allowLocalEndpointReuse = true`
/// - Does NOT force `.requiredInterfaceType = .wifi` (avoids iOS real-car stalls)
/// - Cancels every send/connect timeout `DispatchWorkItem` immediately on settle (zero timer leak across 15,000+ sends)
/// - Full `withTaskCancellationHandler` on open, send, and receive for instant cancellation
final class NinebotTftNetworkTcpConnection: NinebotTftTcpConnection, @unchecked Sendable {
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let parameters: NWParameters
    private let connectTimeout: TimeInterval
    private let sendTimeout: TimeInterval
    private let queue = DispatchQueue(label: "Ninebot_4.3.tftOta.tcp", qos: .userInitiated)
    private let inbound = NinebotTftInboundBuffer()
    private var connection: NWConnection?
    private var connectTimer: DispatchWorkItem?
    private var activeSendTimer: DispatchWorkItem?
    private var opened = false
    private var closed = false
    private var failureReason: String?
    private var localNetworkDenied = false

    init(host: String, port: UInt16 = NinebotTftOtaProtocol.defaultPort,
         connectTimeout: TimeInterval = 8, sendTimeout: TimeInterval = 20) {
        self.host = NWEndpoint.Host(host)
        self.port = NWEndpoint.Port(rawValue: port) ?? 16868
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = max(1, Int(connectTimeout.rounded()))
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        self.parameters = params
        self.connectTimeout = connectTimeout
        self.sendTimeout = sendTimeout
    }

    func open() async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await openSocket()
        } onCancel: {
            self.close()
        }
    }

    private func openSocket() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !self.closed else {
                    continuation.resume(throwing: NinebotTftOtaError.cancelled)
                    return
                }
                guard self.connection == nil, !self.opened else {
                    continuation.resume(throwing: NinebotTftOtaError.protocolError("该 TCP 连接实例不可复用"))
                    return
                }
                let conn = NWConnection(host: self.host, port: self.port, using: self.parameters)
                self.connection = conn
                let address = "\(self.host):\(self.port)"
                var settled = false
                let settle: (Result<Void, Error>) -> Void = { result in
                    guard !settled else { return }
                    settled = true
                    self.connectTimer?.cancel()
                    self.connectTimer = nil
                    switch result {
                    case .success:
                        self.opened = true
                        continuation.resume()
                    case .failure(let err):
                        continuation.resume(throwing: err)
                    }
                }
                conn.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.failureReason = nil
                        self.localNetworkDenied = false
                        guard !settled else { return }
                        settle(.success(()))
                        self.receiveLoop(conn)
                    case .failed(.posix(.ECANCELED)):
                        settle(.failure(NinebotTftOtaError.cancelled))
                        conn.cancel()
                    case .waiting(let error):
                        self.failureReason = Self.describe(error)
                        self.localNetworkDenied = self.localNetworkDenied
                            || conn.currentPath?.unsatisfiedReason == .localNetworkDenied
                            || Self.isPermissionError(error)
                    case .failed(let error):
                        self.failureReason = Self.describe(error)
                        self.localNetworkDenied = self.localNetworkDenied || Self.isPermissionError(error)
                        let reason = self.failureReason ?? ""
                        self.inbound.close(reason: reason)
                        settle(.failure(self.connectFailure(address, reason: reason, path: conn.currentPath)))
                        conn.cancel()
                    case .cancelled:
                        let reason = self.failureReason ?? ""
                        self.inbound.close(reason: reason)
                        settle(.failure(NinebotTftOtaError.cancelled))
                        conn.stateUpdateHandler = nil
                    default:
                        break
                    }
                }
                conn.start(queue: self.queue)
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if self.failureReason == nil { self.failureReason = "连接超时" }
                    settle(.failure(self.connectFailure(address, reason: self.failureReason ?? "连接超时",
                                                        path: conn.currentPath)))
                    conn.cancel()
                }
                self.connectTimer = work
                self.queue.asyncAfter(deadline: .now() + self.connectTimeout, execute: work)
            }
        }
    }

    private func connectFailure(_ address: String, reason: String, path: NWPath?) -> Error {
        if localNetworkDenied || path?.unsatisfiedReason == .localNetworkDenied {
            return NinebotTftOtaError.localNetworkDenied
        }
        return NinebotTftOtaError.connectionUnavailable(
            "连不上 N3 仪表 \(address)\(reason.isEmpty ? "" : "（\(reason)）")。请确认 iPhone 已加入九号仪表 Wi-Fi 热点，并允许 Ninebot_4.3 访问本地网络。"
        )
    }

    private static func isPermissionError(_ error: NWError) -> Bool {
        guard case .posix(let code) = error else { return false }
        return code == .EPERM || code == .EACCES
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            switch code {
            case .EPERM, .EACCES: return "没有本地网络权限"
            case .ENETDOWN: return "网络不可用 (ENETDOWN)"
            case .ENETUNREACH, .EHOSTUNREACH, .ENETRESET: return "仪表网络不可达 (\(code.rawValue))"
            case .ECONNREFUSED: return "仪表端口被拒绝（请确认仪表已开机且热点就绪）"
            case .ETIMEDOUT: return "超时"
            case .ECANCELED: return "已取消"
            default: return code.rawValue == 0 ? "" : "网络错误 \(code.rawValue)"
            }
        case .dns(let code): return "地址错误 \(code)"
        case .tls(let status): return "TLS 错误 \(status)"
        default: return error.localizedDescription
        }
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.inbound.push(data) }
            if let error, self.failureReason == nil { self.failureReason = Self.describe(error) }
            if isComplete || error != nil {
                self.inbound.close(reason: self.failureReason)
                return
            }
            self.receiveLoop(conn)
        }
    }

    func send(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await sendData(data)
        } onCancel: {
            self.close()
        }
    }

    private func sendData(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !self.closed else {
                    continuation.resume(throwing: NinebotTftOtaError.cancelled)
                    return
                }
                guard let conn = self.connection, self.opened else {
                    continuation.resume(throwing: NinebotTftOtaError.protocolError("仪表 TCP 连接已关闭"))
                    return
                }
                var settled = false
                var timerWork: DispatchWorkItem?
                let settle: (Error?) -> Void = { err in
                    guard !settled else { return }
                    settled = true
                    timerWork?.cancel()
                    if self.activeSendTimer === timerWork {
                        self.activeSendTimer = nil
                    }
                    timerWork = nil
                    if let err { continuation.resume(throwing: err) } else { continuation.resume() }
                }
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !settled else { return }
                    settle(NinebotTftOtaError.protocolError("发送超时（\(Int(self.sendTimeout))s）：仪表停止接收数据"))
                    conn.cancel()
                }
                timerWork = work
                self.activeSendTimer?.cancel()
                self.activeSendTimer = work
                self.queue.asyncAfter(deadline: .now() + self.sendTimeout, execute: work)

                conn.send(content: data, completion: .contentProcessed { err in
                    if let err {
                        if self.closed {
                            settle(NinebotTftOtaError.cancelled)
                        } else {
                            if self.failureReason == nil { self.failureReason = Self.describe(err) }
                            settle(NinebotTftOtaError.protocolError("发送失败：仪表断开了连接（可能已重启，传输未完成不会安装）"))
                        }
                    } else {
                        settle(nil)
                    }
                })
            }
        }
    }

    func receive(timeout: TimeInterval?) async -> NinebotTftTcpChunk {
        await inbound.next(timeout: timeout)
    }

    func close() {
        queue.async {
            self.closed = true
            self.connectTimer?.cancel()
            self.connectTimer = nil
            self.activeSendTimer?.cancel()
            self.activeSendTimer = nil
            self.connection?.cancel()
            self.connection = nil
            self.inbound.close(reason: self.failureReason)
        }
    }
}

// MARK: - Live Ninebot N3 4.3" TFT 1945 Wi-Fi OTA Client

final class NinebotTftOtaClient {
    struct Timing {
        /// Official Ninebot App (`WifiFirmwareUpdater.java:296`) waits 200ms after TCP connect before `IAP_BEGIN`.
        var postConnectSettleDelay: TimeInterval = 0.2
        /// Official Ninebot App (`WifiFirmwareUpdater.java:333`) retries `IAP_BEGIN` up to 2 times on timeout (3 attempts total).
        var beginMaxAttempts: Int = 3
        var beginTimeout: TimeInterval = 6
        var writeTimeout: TimeInterval = 10
        /// N3 4.3" TFT uses t_ack=255 (~32.6 KB per window, triggers NAND block flush) & 30s monitor timeout -> 25s limit.
        var writeWindowLimit: TimeInterval = 25
        /// N3 `ota_verify_process` (`0x401a4c20`) reads back full SPI-NAND OS + TFATFS for MD5 before replying -> 60s limit.
        var verifyTimeout: TimeInterval = 60
        /// Coalesce bursts of status=5 resend requests for 0.5s before re-transmitting.
        var quietAfterResend: TimeInterval = 0.5
        var maxResends: Int = 5
        /// Flush every 4 packets (~548 B) to feed dashboard TCP kfifo smoothly without bursts.
        var packetsPerSend: Int = 4

        static let n3Production = Timing()
    }

    struct ProgressSnapshot: Equatable {
        let percent: Int
        let ackedPackets: Int
        let totalPackets: Int
        let bytesPerSecond: Double
        let etaSeconds: Double
    }

    struct Events {
        var onStage: (String) -> Void = { _ in }
        var onLog: (String, String) -> Void = { _, _ in }
        var onProgress: (ProgressSnapshot) -> Void = { _ in }
        var validateBeforeBegin: () async throws -> Void = {}
        var onConnected: () -> Void = {}
    }

    /// Preflight safety gate combining Official Ninebot App (`0x4003af74`) and iPhone battery/power protection.
    struct PreflightInput {
        let host: String
        let port: UInt16
        let hasSpeed: Bool
        let speedKmh: Double
        let hasBattery: Bool
        let batteryPercent: Int
        let tftVersion: UInt16?
        let phoneBatteryPercent: Int?
        let phoneCharging: Bool
        let inspection: NinebotTftFirmwareInspection
    }

    static let minimumBatteryPercent = 20
    static let recommendedBatteryPercent = 30
    static let minimumPhoneBatteryPercent = 15
    static let expectedN3TftVersion: UInt16 = 1945

    static func validatePreflight(_ input: PreflightInput) throws {
        guard input.inspection.kind.isAllowed else {
            throw NinebotTftOtaError.preflightFailed("固件未通过分区检查：\(input.inspection.kind.badgeTitle)")
        }
        guard NinebotTftOtaProtocol.isValidLocalInstrumentIPv4(input.host) else {
            throw NinebotTftOtaError.preflightFailed("仪表 IP 地址无效（仅允许局域网私有 IPv4，如 192.168.100.1 或 192.168.169.1）：\(input.host)")
        }
        guard input.port >= 1024 else {
            throw NinebotTftOtaError.preflightFailed("仪表 OTA 端口无效：\(input.port)")
        }
        if input.hasSpeed && input.speedKmh > 0.5 {
            throw NinebotTftOtaError.preflightFailed(
                String(format: "车辆正在移动（当前 %.1f km/h，仪表硬门槛 <= 1.0 km/h），已阻止刷写。请停稳驻车（0 km/h）后重试。", input.speedKmh)
            )
        }
        if input.hasBattery && input.batteryPercent <= minimumBatteryPercent {
            throw NinebotTftOtaError.preflightFailed(
                "车辆电量偏低（当前 \(input.batteryPercent)%），为防刷写中途断电已阻止写入。请充电至高于 \(recommendedBatteryPercent)% 后重试。"
            )
        }
        if let ver = input.tftVersion, ver != expectedN3TftVersion {
            throw NinebotTftOtaError.preflightFailed(
                "检测到仪表 TFT 版本为 \(ver)（非本包适配的 N3 4.3 寸 1945），已阻止跨版本刷写！"
            )
        }
        if let phoneBat = input.phoneBatteryPercent, !input.phoneCharging, phoneBat < minimumPhoneBatteryPercent {
            throw NinebotTftOtaError.preflightFailed(
                "iPhone 电量过低（当前 \(phoneBat)% 且未充电），为防手机关机中断刷写已阻止写入。请先充电至 \(minimumPhoneBatteryPercent)% 以上。"
            )
        }
    }

    private let makeConnection: (String, UInt16) -> NinebotTftTcpConnection

    init(makeConnection: @escaping (String, UInt16) -> NinebotTftTcpConnection = { host, port in
        NinebotTftNetworkTcpConnection(host: host, port: port, connectTimeout: 8, sendTimeout: 20)
    }) {
        self.makeConnection = makeConnection
    }

    /// Non-destructive TCP reachability test for `<host>:<port>` (sends ZERO bytes, reports RTT ms).
    func probeConnection(host: String, port: UInt16, completion: @escaping (Result<String, Error>) -> Void) {
        Task {
            let t0 = ProcessInfo.processInfo.systemUptime
            do {
                guard NinebotTftOtaProtocol.isValidLocalInstrumentIPv4(host) else {
                    throw NinebotTftOtaError.preflightFailed("仪表 IP 无效（需为局域网 IPv4，如 192.168.100.1 或 192.168.169.1）")
                }
                let conn = try await openInstrumentConnection(host: host, port: port, maxAttempts: 1, onStage: { _ in }, onLog: { _, _ in })
                let rttMs = Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000.0).rounded())
                conn.close()
                await MainActor.run {
                    completion(.success("TCP \(host):\(port) 已连通（RTT \(rttMs)ms · 九号 4.3 寸 TFT OTA 服务在线）"))
                }
            } catch {
                await MainActor.run {
                    completion(.failure(error))
                }
            }
        }
    }

    /// Runs the full 4-stage N3 4.3" TFT 1945 Wi-Fi OTA pipeline (cross-verified against stock 1945 & Official App 6.10.10):
    /// 1. TCP connect (3× retry) + 200ms post-connect settle + re-validate vehicle state
    /// 2. `IAP_BEGIN` (cmd=7, size + MD5, up to 3× timeout retry) -> parse `t_ack` (1..255) & `startPacketIndex` (bit-31 safe)
    /// 3. `IAP_WRITE` (cmd=8, 128B/pkt, 4-pkt batching, `status=5` burst coalescing & arbitrary breakpoint rollback resume)
    /// 4. Drain trailing WRITE ACKs -> `IAP_CRC` (cmd=9, `~sum`, 60s SPI-NAND+TFATFS MD5 window) -> `IAP_RESET` (cmd=10)
    func flash(
        firmware: Data,
        inspection: NinebotTftFirmwareInspection,
        host: String,
        port: UInt16,
        timing: Timing = .n3Production,
        events: Events = Events()
    ) async throws {
        guard !firmware.isEmpty, let firmwareSize = UInt32(exactly: firmware.count) else {
            throw NinebotTftOtaError.preflightFailed("固件数据为空或大小越界")
        }
        guard inspection.kind.isAllowed,
              NinebotTftFirmwareValidator.partitionCount(firmware) == inspection.partitionCount,
              Data(Insecure.MD5.hash(data: firmware)) == inspection.md5Bytes else {
            throw NinebotTftOtaError.preflightFailed("固件未通过安全校验：\(inspection.kind.badgeTitle)")
        }

        let sessionStart = ProcessInfo.processInfo.systemUptime
        let packetCount = (firmware.count + NinebotTftOtaProtocol.packetPayloadSize - 1) / NinebotTftOtaProtocol.packetPayloadSize
        var stream = NinebotTftOtaProtocol.ResponseStream()
        events.onLog(
            "PLAN",
            "target=\(host):\(port) file=\(inspection.fileName) kind=\(inspection.kind.shortLabel) bytes=\(firmware.count) packets=\(packetCount) md5=\(inspection.md5Hex) iapCRC=\(inspection.iapCRCHex) checkCode=\(inspection.appCheckCode)"
        )

        try Task.checkCancellation()
        events.onStage("正在连接 N3 仪表 \(host):\(port)…")
        let connectT0 = ProcessInfo.processInfo.systemUptime
        let connection = try await openInstrumentConnection(host: host, port: port, maxAttempts: 3, onStage: events.onStage, onLog: events.onLog)
        defer { connection.close() }
        let connectMs = Int(((ProcessInfo.processInfo.systemUptime - connectT0) * 1000.0).rounded())
        events.onLog("TCP", "connected host=\(host):\(port) rtt_ms=\(connectMs)")

        if timing.postConnectSettleDelay > 0 {
            let settleNs = UInt64((timing.postConnectSettleDelay * 1_000_000_000.0).rounded())
            events.onLog("TCP", "post-connect settle \(Int((timing.postConnectSettleDelay * 1000).rounded()))ms")
            try await Task.sleep(nanoseconds: settleNs)
        }

        try Task.checkCancellation()
        try await events.validateBeforeBegin()
        try Task.checkCancellation()
        events.onConnected()

        // Stage 1: IAP_BEGIN (cmd=7, payload = uint32LE(size) + 16B MD5, retry up to beginMaxAttempts on timeout)
        events.onStage("已连通仪表，发送 IAP BEGIN（\(inspection.kind.shortLabel)，\(firmware.count) B，共 \(packetCount) 包）…")
        let beginFrame = NinebotTftOtaProtocol.encodeIapBegin(fileSize: Int(firmwareSize), md5Bytes: inspection.md5Bytes)
        var beginReply: NinebotTftOtaProtocol.Frame?
        let beginMax = max(1, timing.beginMaxAttempts)
        for attempt in 1...beginMax {
            try Task.checkCancellation()
            let bT0 = ProcessInfo.processInfo.systemUptime
            events.onLog("BEGIN", "TX cmd=7 attempt=\(attempt)/\(beginMax) size=\(firmwareSize) md5_prefix=\(inspection.md5Hex.prefix(8)) timeout=\(Int(timing.beginTimeout))s")
            do {
                let reply = try await exchange(
                    beginFrame,
                    timeout: timing.beginTimeout,
                    stage: "IAP BEGIN",
                    connection: connection,
                    stream: &stream
                )
                let bMs = Int(((ProcessInfo.processInfo.systemUptime - bT0) * 1000.0).rounded())
                events.onLog("BEGIN", "RX cmd=\(reply.command) status=\(reply.status) payloadLen=\(reply.payload.count) rtt_ms=\(bMs)")
                beginReply = reply
                break
            } catch let err as NinebotTftOtaError {
                if case .protocolError(let msg) = err, msg.contains("超时"), attempt < beginMax {
                    events.onLog("BEGIN", "timeout on attempt \(attempt)/\(beginMax), retrying after 300ms")
                    events.onStage("IAP BEGIN 首次超时，正在重试（\(attempt + 1)/\(beginMax)）…")
                    try await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                throw err
            }
        }
        guard let beginReply, let beginAck = NinebotTftOtaProtocol.parseBeginAck(beginReply) else {
            throw NinebotTftOtaError.protocolError("IAP BEGIN 应答格式异常")
        }
        guard beginAck.status == 0 else {
            events.onLog("BEGIN", "REJECTED status=\(beginAck.status) desc=\(NinebotTftOtaProtocol.statusDescription(beginAck.status))")
            throw NinebotTftOtaError.protocolError("IAP BEGIN 被仪表拒绝：\(NinebotTftOtaProtocol.statusDescription(beginAck.status))")
        }

        let window = max(1, min(255, beginAck.tAck))
        let otaVer = beginAck.otaVersion
        var packetIndex = beginAck.startPacketIndex
        guard packetIndex >= 0, packetIndex <= packetCount else {
            throw NinebotTftOtaError.protocolError("仪表返回的断点位置非法：\(beginAck.recvedIndex)/\(packetCount)")
        }
        let resumeNote = beginAck.isResuming ? "（检测到断点，从第 \(packetIndex + 1) 包续传）" : ""
        events.onLog("BEGIN", "ACCEPTED otaVer=\(otaVer) t_ack=\(window) recvedIndex=\(beginAck.recvedIndex) startPacket=\(packetIndex)/\(packetCount)")
        events.onStage("IAP BEGIN 成功：OTA v\(otaVer)，window=\(window)，resume=\(beginAck.recvedIndex)\(resumeNote)")

        // Stage 2: IAP_WRITE (cmd=8, 128B/pkt, 4-pkt batching, status=5 burst coalescing & breakpoint resume)
        var resends = 0
        var totalResendRounds = 0
        var lastLoggedPercentBucket = -1
        let transferStart = ProcessInfo.processInfo.systemUptime
        let startPacket = packetIndex
        let batchLimit = max(1, timing.packetsPerSend)

        while packetIndex < packetCount {
            try Task.checkCancellation()
            let winStartTime = ProcessInfo.processInfo.systemUptime
            let windowEnd = min(packetCount - 1, packetIndex + (window - 1 - packetIndex % window))
            var batch = Data()
            batch.reserveCapacity(batchLimit * (NinebotTftOtaProtocol.packetPayloadSize + 9))

            for idx in packetIndex...windowEnd {
                let offset = idx * NinebotTftOtaProtocol.packetPayloadSize
                let end = min(firmware.count, offset + NinebotTftOtaProtocol.packetPayloadSize)
                let chunk = firmware.subdata(in: offset..<end)
                let frame = NinebotTftOtaProtocol.encodeIapWrite(
                    packetIndex: idx,
                    otaVersion: otaVer,
                    tAck: window,
                    chunk: chunk
                )
                batch.append(frame)
                if (idx - packetIndex + 1) % batchLimit == 0 || idx == windowEnd {
                    try await connection.send(batch)
                    batch.removeAll(keepingCapacity: true)
                }
            }

            // Wait for window ACK; coalesce bursts of status=5 resend requests until quiet (0.5s)
            var resendFrom: Int?
            var resendBurstCount = 0
            var confirmed = false
            let writeDeadline = Self.deadline(after: timing.writeWindowLimit)
            var responseDeadline = writeDeadline

            while !confirmed {
                guard let response = try await nextResponse(
                    connection,
                    stream: &stream,
                    deadline: responseDeadline,
                    readTimeout: timing.writeTimeout
                ) else {
                    if resendFrom != nil { break }
                    events.onLog("WRITE", "TIMEOUT waiting ACK for windowEnd=\(windowEnd)/\(packetCount - 1)")
                    throw NinebotTftOtaError.protocolError(
                        "等待仪表确认第 \(windowEnd + 1)/\(packetCount) 包超时（未收到写入应答，可重新刷写自动续传）。"
                    )
                }
                let writeAck = NinebotTftOtaProtocol.parseWriteAck(response, otaVersion: otaVer)
                let ackedIndex = writeAck?.recvedIndex.map(Int.init)

                switch response.status {
                case 0:
                    guard resendFrom == nil else { continue }
                    if otaVer == 3 && (response.payload.count != 4 || ackedIndex != windowEnd) {
                        events.onLog("WRITE", "Ignored unmatched v3 ACK, expected=\(windowEnd) received=\(ackedIndex ?? -1)")
                        continue
                    }
                    confirmed = true
                case 5:
                    let acked = ackedIndex ?? (packetIndex - 1)
                    // Accept any valid rollback index in -1..<windowEnd (including NAND page rollback < packetIndex-1).
                    guard acked >= -1, acked < windowEnd else { continue }
                    resendBurstCount += 1
                    let candidateFrom = max(0, acked + 1)
                    resendFrom = resendFrom.map { min($0, candidateFrom) } ?? candidateFrom
                    responseDeadline = min(writeDeadline, Self.deadline(after: timing.quietAfterResend))
                default:
                    events.onLog("WRITE", "ERROR status=\(response.status) windowEnd=\(windowEnd) acked=\(ackedIndex.map(String.init) ?? "nil")")
                    throw NinebotTftOtaError.protocolError(
                        "IAP WRITE 失败：\(NinebotTftOtaProtocol.statusDescription(response.status))（packet=\(windowEnd)）"
                    )
                }
            }

            if let from = resendFrom {
                guard resends < timing.maxResends else {
                    events.onLog("WRITE", "ABORT maxResends=\(timing.maxResends) reached at packet=\(from)")
                    throw NinebotTftOtaError.protocolError(
                        "仪表连续 \(timing.maxResends) 次请求重传，已中止（最后停在第 \(from + 1) 包，可重试续传）。"
                    )
                }
                resends += 1
                totalResendRounds += 1
                events.onLog("RESEND", "round=\(resends)/\(timing.maxResends) totalRounds=\(totalResendRounds) burstFrames=\(resendBurstCount) resumeFrom=\(from) windowEnd=\(windowEnd)")
                events.onStage("仪表请求断点补包（\(resends)/\(timing.maxResends)），从第 \(from + 1)/\(packetCount) 包重发…")
                packetIndex = from
                continue
            }

            resends = 0
            packetIndex = windowEnd + 1

            let winMs = Int(((ProcessInfo.processInfo.systemUptime - winStartTime) * 1000.0).rounded())
            let elapsed = max(0.05, ProcessInfo.processInfo.systemUptime - transferStart)
            let sentBytes = Double(max(0, packetIndex - startPacket) * NinebotTftOtaProtocol.packetPayloadSize)
            let bps = sentBytes / elapsed
            let remainingBytes = Double(max(0, (packetCount - packetIndex) * NinebotTftOtaProtocol.packetPayloadSize))
            let eta = bps > 100 ? remainingBytes / bps : 0
            let pct = min(99, packetIndex * 100 / max(1, packetCount))
            let bucket = pct / 5
            if bucket != lastLoggedPercentBucket || packetIndex == packetCount {
                lastLoggedPercentBucket = bucket
                events.onLog("WRITE", String(format: "progress=%d%% acked=%d/%d speed=%.1fKB/s win_ms=%d eta=%.1fs totalResends=%d",
                                             pct, packetIndex, packetCount, bps / 1024.0, winMs, eta, totalResendRounds))
            }
            events.onProgress(ProgressSnapshot(
                percent: pct,
                ackedPackets: packetIndex,
                totalPackets: packetCount,
                bytesPerSecond: bps,
                etaSeconds: eta
            ))
        }

        // Drain any trailing WRITE ACKs before sending IAP_CRC
        let drained = try await drainTrailingAcks(connection, stream: &stream)
        if drained > 0 {
            events.onLog("DRAIN", "drained \(drained) trailing WRITE status=0 ACK(s) before IAP_CRC")
        }

        // Stage 3: IAP_CRC (cmd=9, payload = uint32LE(~sum), 60s timeout for N3 SPI-NAND + TFATFS MD5 readback)
        events.onStage("全部 \(packetCount) 包传输完成，等待仪表回读 SPI-NAND 与 TFATFS 核验 MD5 / CRC（最长 60 秒，请勿断电）…")
        let crcT0 = ProcessInfo.processInfo.systemUptime
        events.onLog("CRC", "TX cmd=9 iapCRC=\(inspection.iapCRCHex) checkCode=\(inspection.appCheckCode) timeout=\(Int(timing.verifyTimeout))s")
        let crcFrame = NinebotTftOtaProtocol.encodeIapCRC(inspection.iapCRC)
        let verifyReply = try await exchange(
            crcFrame,
            timeout: timing.verifyTimeout,
            stage: "IAP CRC 校验",
            connection: connection,
            stream: &stream
        ) { response in
            // Skip late 4-byte WRITE status=0/5 frames; accept VERIFY reply (< 4B payload or error status)
            response.payload.count < 4 || (response.status != 0 && response.status != 5)
        }
        let crcMs = Int(((ProcessInfo.processInfo.systemUptime - crcT0) * 1000.0).rounded())
        events.onLog("CRC", "RX status=\(verifyReply.status) payloadLen=\(verifyReply.payload.count) verify_ms=\(crcMs)")
        guard verifyReply.status == 0 else {
            throw NinebotTftOtaError.protocolError(
                "仪表固件校验未通过：\(NinebotTftOtaProtocol.statusDescription(verifyReply.status))（未发送重启指令，请保留日志）"
            )
        }

        // Stage 4: IAP_RESET (cmd=10, empty payload) — ONLY sent after IAP_CRC returns status == 0!
        events.onStage("仪表全包 MD5/CRC 校验通过（耗时 \(String(format: "%.1f", Double(crcMs) / 1000.0))s）！正在发送重启切槽指令…")
        events.onLog("RESET", "TX cmd=10 (mcu_reset_process -> nb_ota_exit(5) A/B slot switch)")
        let resetFrame = NinebotTftOtaProtocol.encodeFirmwareReset()
        do {
            try await connection.send(resetFrame)
        } catch {
            events.onLog("RESET", "TX error: \(error.localizedDescription)")
            throw NinebotTftOtaError.protocolError("校验已通过，但重启指令未确认：\(error.localizedDescription)")
        }
        try? await Task.sleep(nanoseconds: 600_000_000)

        let totalSec = ProcessInfo.processInfo.systemUptime - sessionStart
        events.onLog("DONE", String(format: "reset_sent_boot_unverified total_s=%.1f packets=%d totalResends=%d", totalSec, packetCount, totalResendRounds))
        events.onProgress(ProgressSnapshot(
            percent: 100,
            ackedPackets: packetCount,
            totalPackets: packetCount,
            bytesPerSecond: 0,
            etaSeconds: 0
        ))
        events.onStage("校验通过，已发送重启指令。请保持通电至少 30 秒，等待确认仪表启动。")
    }

    // MARK: - Connection & Framing Helpers

    private func openInstrumentConnection(
        host: String,
        port: UInt16,
        maxAttempts: Int,
        onStage: (String) -> Void,
        onLog: (String, String) -> Void
    ) async throws -> NinebotTftTcpConnection {
        guard NinebotTftOtaProtocol.isValidLocalInstrumentIPv4(host) else {
            throw NinebotTftOtaError.preflightFailed("仪表 Wi-Fi 地址无效：\(host)")
        }
        var attempt = 1
        while true {
            try Task.checkCancellation()
            onLog("TCP", "dial attempt=\(attempt)/\(maxAttempts) target=\(host):\(port)")
            let conn = makeConnection(host, port)
            do {
                try await conn.open()
                return conn
            } catch {
                conn.close()
                if Task.isCancelled { throw NinebotTftOtaError.cancelled }
                onLog("TCP", "attempt \(attempt)/\(maxAttempts) failed: \(error.localizedDescription)")
                if case NinebotTftOtaError.connectionUnavailable(let reason) = error, attempt < maxAttempts {
                    attempt += 1
                    onStage("仪表 TCP 暂未连通，准备重试（\(attempt)/\(maxAttempts)）：\(reason)")
                    try await Task.sleep(nanoseconds: 400_000_000)
                    continue
                }
                throw error
            }
        }
    }

    private func exchange(
        _ frame: Data,
        timeout: TimeInterval,
        stage: String,
        connection: NinebotTftTcpConnection,
        stream: inout NinebotTftOtaProtocol.ResponseStream,
        accepts: (NinebotTftOtaProtocol.Frame) -> Bool = { _ in true }
    ) async throws -> NinebotTftOtaProtocol.Frame {
        try await connection.send(frame)
        let responseDeadline = Self.deadline(after: timeout)
        while let response = try await nextResponse(connection, stream: &stream, deadline: responseDeadline) {
            if accepts(response) { return response }
        }
        throw NinebotTftOtaError.protocolError("\(stage)：仪表超时未应答（连接可能已断开，本次不会安装）")
    }

    @discardableResult
    private func drainTrailingAcks(
        _ connection: NinebotTftTcpConnection,
        stream: inout NinebotTftOtaProtocol.ResponseStream
    ) async throws -> Int {
        var count = 0
        let drainDeadline = Self.deadline(after: 0.05)
        while true {
            try Task.checkCancellation()
            readLoop: while true {
                switch stream.next() {
                case .response(let frame):
                    guard frame.status == 0 else {
                        throw NinebotTftOtaError.protocolError(
                            "IAP WRITE 尾部异常：\(NinebotTftOtaProtocol.statusDescription(frame.status))"
                        )
                    }
                    count += 1
                case .invalid:
                    throw NinebotTftOtaError.protocolError("仪表应答帧校验和不符，已立即中止传输（不会安装）")
                case nil:
                    break readLoop
                }
            }
            let left = drainDeadline - ProcessInfo.processInfo.systemUptime
            guard left > 0, case .data(let chunk) = await connection.receive(timeout: left) else { return count }
            stream.append(chunk)
        }
    }

    private func nextResponse(
        _ connection: NinebotTftTcpConnection,
        stream: inout NinebotTftOtaProtocol.ResponseStream,
        deadline: TimeInterval,
        readTimeout: TimeInterval? = nil
    ) async throws -> NinebotTftOtaProtocol.Frame? {
        while true {
            if Task.isCancelled { throw NinebotTftOtaError.cancelled }
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { return nil }
            switch stream.next() {
            case .response(let frame):
                return frame
            case .invalid:
                throw NinebotTftOtaError.protocolError("仪表应答帧校验和不符，已立即中止传输（不会安装）")
            case nil:
                break
            }
            switch await connection.receive(timeout: min(left, readTimeout ?? left)) {
            case .data(let chunk):
                stream.append(chunk)
            case .closed(let reason):
                if Task.isCancelled { throw NinebotTftOtaError.cancelled }
                throw NinebotTftOtaError.protocolError(
                    "仪表断开了连接\(reason.map { "（\($0)）" } ?? "")。本次传输未完成，仪表不会安装。"
                )
            case .timeout:
                return nil
            }
        }
    }

    private static func deadline(after interval: TimeInterval) -> TimeInterval {
        ProcessInfo.processInfo.systemUptime + interval
    }
}
