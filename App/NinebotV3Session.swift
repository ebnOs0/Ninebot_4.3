import Foundation
import Security

// MARK: - Errors

/// Every failure carries the stage it happened in, so a field run can be triaged
/// without guessing. Stages follow the SDK auth-state numbering:
/// 0 Initial … 11 Success, 12 Failed.
enum NinebotV3Error: Error, LocalizedError, Equatable {
    case notConnected
    case timeout(command: UInt16, stage: Int)
    case unexpectedReply(command: UInt16, stage: Int, detail: String)
    case missingContext(field: String)
    case crypto(code: Int32, stage: Int)
    case rejected(command: UInt16, code: UInt8, stage: Int)
    case cancelled

    var stage: Int {
        switch self {
        case .notConnected: return 0
        case let .timeout(_, stage): return stage
        case let .unexpectedReply(_, stage, _): return stage
        case .missingContext: return 5
        case let .crypto(_, stage): return stage
        case let .rejected(_, _, stage): return stage
        case .cancelled: return 12
        }
    }

    var errorDescription: String? {
        switch self {
        case .notConnected: return "蓝牙未连接"
        case let .timeout(command, stage): return String(format: "命令 0x%04X 超时（阶段 %d）", command, stage)
        case let .unexpectedReply(command, stage, detail):
            return String(format: "命令 0x%04X 回复异常（阶段 %d）：%@", command, stage, detail)
        case let .missingContext(field): return "缺少认证字段：\(field)"
        case let .crypto(code, stage): return String(format: "加密运算失败（阶段 %d，码 %d）", stage, code)
        case let .rejected(command, code, stage):
            return String(format: "命令 0x%04X 被拒绝（阶段 %d，码 %d）", command, stage, Int(code))
        case .cancelled: return "已取消"
        }
    }
}

// MARK: - Wire values

/// A decoded 6002 security reply. Fields stay opaque byte arrays: the session
/// layer echoes them back in 6003 and never interprets their meaning.
struct NinebotV3SecurityReply: Equatable {
    var signature: [UInt8] = []
    var nonce: [UInt8] = []
    var devicePublicKey: [UInt8] = []
    var clientCertificate: [UInt8] = []
}

/// TLV builders and parsers. Mirrors `esp32/include/ninebot_v3_tlv.h` line for
/// line; that file is the reference implementation and its synthetic vectors are
/// the acceptance evidence.
enum NinebotV3Frames {
    static let maxFieldLength = 255

    static func tlv(tag: UInt8, value: [UInt8]) -> [UInt8] {
        [tag, UInt8(value.count)] + value
    }

    /// 6001: tag1 = level, tag2 = nonce. level 2 adds tag8, level 4 adds tag3/tag4.
    static func build6001(level: UInt8,
                          nonce: [UInt8],
                          cloudPublicKey: [UInt8]? = nil,
                          serverCertificate: [UInt8]? = nil,
                          cloudSignature: [UInt8]? = nil) throws -> [UInt8] {
        guard level == 1 || level == 2 || level == 4 else {
            throw NinebotV3Error.unexpectedReply(command: 0x6001, stage: 2, detail: "level 只能是 1/2/4")
        }
        guard !nonce.isEmpty, nonce.count <= maxFieldLength else {
            throw NinebotV3Error.unexpectedReply(command: 0x6001, stage: 2, detail: "nonce 长度非法")
        }
        var out = tlv(tag: 1, value: [level]) + tlv(tag: 2, value: nonce)
        if level == 2 {
            guard let key = cloudPublicKey, !key.isEmpty, key.count <= maxFieldLength else {
                throw NinebotV3Error.missingContext(field: "cloudPublicKey")
            }
            out += tlv(tag: 8, value: key)
        }
        if level == 4 {
            guard let cert = serverCertificate, !cert.isEmpty, cert.count <= maxFieldLength else {
                throw NinebotV3Error.missingContext(field: "serverCertificate")
            }
            guard let signature = cloudSignature, !signature.isEmpty, signature.count <= maxFieldLength else {
                throw NinebotV3Error.missingContext(field: "cloudSignature")
            }
            out += tlv(tag: 3, value: cert) + tlv(tag: 4, value: signature)
        }
        return out
    }

    /// Strict TLV walk: rejects a truncated tail and duplicate required tags.
    static func walk(_ data: [UInt8]) throws -> [(tag: UInt8, value: [UInt8])] {
        var index = 0
        var fields: [(tag: UInt8, value: [UInt8])] = []
        while index < data.count {
            guard index + 2 <= data.count else {
                throw NinebotV3Error.unexpectedReply(command: 0x6002, stage: 3, detail: "TLV 尾部截断")
            }
            let tag = data[index]
            let length = Int(data[index + 1])
            guard index + 2 + length <= data.count else {
                throw NinebotV3Error.unexpectedReply(command: 0x6002, stage: 3, detail: "TLV 长度越界")
            }
            fields.append((tag, Array(data[(index + 2)..<(index + 2 + length)])))
            index += 2 + length
        }
        return fields
    }

    /// 6002: tag7 signature and tag2 nonce are required; level>1 needs tag6,
    /// level 4 needs tag5. Unknown tags are skipped, duplicates are rejected.
    static func parse6002(_ data: [UInt8], level: UInt8) throws -> NinebotV3SecurityReply {
        guard level == 1 || level == 2 || level == 4 else {
            throw NinebotV3Error.unexpectedReply(command: 0x6002, stage: 3, detail: "level 非法")
        }
        var reply = NinebotV3SecurityReply()
        var seen = Set<UInt8>()
        for field in try walk(data) {
            let target: WritableKeyPath<NinebotV3SecurityReply, [UInt8]>?
            switch field.tag {
            case 7: target = \.signature
            case 2: target = \.nonce
            case 6: target = \.devicePublicKey
            case 5: target = \.clientCertificate
            default: target = nil
            }
            guard let path = target else { continue }
            guard !seen.contains(field.tag), !field.value.isEmpty else {
                throw NinebotV3Error.unexpectedReply(command: 0x6002, stage: 3,
                                                     detail: "字段重复或为空（tag \(field.tag)）")
            }
            seen.insert(field.tag)
            reply[keyPath: path] = field.value
        }
        guard !reply.signature.isEmpty else { throw NinebotV3Error.missingContext(field: "signature(tag7)") }
        guard !reply.nonce.isEmpty else { throw NinebotV3Error.missingContext(field: "nonce(tag2)") }
        if level > 1, reply.devicePublicKey.isEmpty {
            throw NinebotV3Error.missingContext(field: "devicePublicKey(tag6)")
        }
        if level == 4, reply.clientCertificate.isEmpty {
            throw NinebotV3Error.missingContext(field: "clientCertificate(tag5)")
        }
        return reply
    }

    /// 6003: tag 0x10, tag 0x17, tag 2 in that order. Inputs are opaque fields
    /// taken from the 6002 reply; this builder never derives or chooses keys.
    static func build6003(field16: [UInt8], field23: [UInt8], nonce: [UInt8]) throws -> [UInt8] {
        for (name, field) in [("field16", field16), ("field23", field23), ("nonce", nonce)] {
            guard !field.isEmpty, field.count <= maxFieldLength else {
                throw NinebotV3Error.missingContext(field: name)
            }
        }
        return tlv(tag: 0x10, value: field16) + tlv(tag: 0x17, value: field23) + tlv(tag: 2, value: nonce)
    }

    /// 6005 inner plaintext: tag 0x0c, length 4, Unix seconds little endian.
    static func challengePlain(seconds: UInt32) -> [UInt8] {
        [0x0c, 0x04,
         UInt8(seconds & 0xff),
         UInt8((seconds >> 8) & 0xff),
         UInt8((seconds >> 16) & 0xff),
         UInt8((seconds >> 24) & 0xff)]
    }

    /// 6005 payload: tag 0x13 (6-byte ciphertext + 16-byte tag) then tag 2 (nonce) = 34 bytes.
    static func pack6005(sealed: [UInt8], nonce: [UInt8]) throws -> [UInt8] {
        guard sealed.count == 22 else {
            throw NinebotV3Error.crypto(code: -1, stage: 9)
        }
        guard nonce.count == 8 else {
            throw NinebotV3Error.crypto(code: -2, stage: 9)
        }
        return tlv(tag: 0x13, value: sealed) + tlv(tag: 2, value: nonce)
    }
}

// MARK: - Crypto seam

/// Declarations mirror `ios/NinebotV3Crypto/nb_v3_crypto.h`. The implementation
/// is the generic layer's deliverable; this file only consumes it.
protocol NinebotV3Crypto: AnyObject {
    func ccmKey(key1: [UInt8], key2: [UInt8]) throws -> [UInt8]
    func ccmSeal(key: [UInt8], nonce: [UInt8], plain: [UInt8]) throws -> (cipher: [UInt8], tag: [UInt8])
    func ccmOpen(key: [UInt8], nonce: [UInt8], cipher: [UInt8], tag: [UInt8]) throws -> [UInt8]
}

// MARK: - Transport seam

/// Implemented by the CoreBluetooth adapter (see `NinebotV3BluetoothTransport`).
/// One `exchange` sends a command and resolves with the reply payload, or fails.
protocol NinebotV3Transport: AnyObject {
    func connect(address: String, timeout: TimeInterval,
                 completion: @escaping (Result<Void, NinebotV3Error>) -> Void)
    func exchange(command: UInt16, payload: [UInt8], timeout: TimeInterval,
                  completion: @escaping (Result<[UInt8], NinebotV3Error>) -> Void)
    func close()
}

// MARK: - Plan and events

/// Protocol knobs kept out of the control flow so a field run can adjust them
/// without touching the state machine.
struct NinebotV3Plan {
    var level: UInt8 = 1
    var send6003 = true
    var send6004 = false
    var send6007 = true
    var commandTimeout: TimeInterval = 4
    var handshakeTimeout: TimeInterval = 30
}

/// Redaction-safe event, suitable for the in-app log and for export.
struct NinebotV3Event {
    enum Kind: String {
        case connected, commandSent, replyReceived, stageAdvanced, failed, finished
    }
    let kind: Kind
    let stage: Int
    let command: UInt16?
    let detail: String
    let elapsedMilliseconds: Int
    let replyBytes: Int
}

// MARK: - Session

/// Runs 6001 → 6002 → (6003) → (6004) → 6005 → 6006 → (6007).
/// It never invents key material: key1 and key2 are injected by the caller,
/// which reads them from the owner-imported credential in the keychain.
final class NinebotV3Session {
    private let transport: NinebotV3Transport
    private let crypto: NinebotV3Crypto
    private let clock: () -> UInt32
    private let logger: (NinebotV3Event) -> Void
    private var started = Date()
    private var cancelled = false

    init(transport: NinebotV3Transport,
         crypto: NinebotV3Crypto,
         clock: @escaping () -> UInt32 = { UInt32(Date().timeIntervalSince1970) },
         logger: @escaping (NinebotV3Event) -> Void = { _ in }) {
        self.transport = transport
        self.crypto = crypto
        self.clock = clock
        self.logger = logger
    }

    func cancel() {
        cancelled = true
        transport.close()
    }

    /// - Parameters:
    ///   - key1: 16 bytes derived from the vehicle serial (caller's responsibility).
    ///   - key2: 16 bytes decoded from the credential's `next` slot.
    func run(address: String,
             key1: [UInt8],
             key2: [UInt8],
             plan: NinebotV3Plan = NinebotV3Plan(),
             completion: @escaping (Result<Void, NinebotV3Error>) -> Void) {
        started = Date()
        guard key1.count == 16, key2.count == 16 else {
            completion(.failure(.missingContext(field: "key1/key2(16 bytes)")))
            return
        }
        emit(.connected, stage: 1, command: nil, detail: "连接 \(address)", replyBytes: 0)
        transport.connect(address: address, timeout: plan.commandTimeout) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.finish(.failure(error), completion: completion)
            case .success:
                self.step6001(key1: key1, key2: key2, plan: plan, completion: completion)
            }
        }
    }

    // MARK: steps

    private func step6001(key1: [UInt8], key2: [UInt8], plan: NinebotV3Plan,
                          completion: @escaping (Result<Void, NinebotV3Error>) -> Void) {
        let nonce = Self.randomBytes(16)
        let payload: [UInt8]
        do {
            payload = try NinebotV3Frames.build6001(level: plan.level, nonce: nonce)
        } catch let error as NinebotV3Error {
            finish(.failure(error), completion: completion)
            return
        } catch {
            finish(.failure(.unexpectedReply(command: 0x6001, stage: 2, detail: "\(error)")), completion: completion)
            return
        }
        emit(.commandSent, stage: 2, command: 0x6001, detail: "level=\(plan.level) nonce=\(nonce.count)B", replyBytes: 0)
        send(command: 0x6001, payload: payload, timeout: plan.commandTimeout, stage: 3) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.finish(.failure(error), completion: completion)
            case .success(let reply):
                do {
                    let security = try NinebotV3Frames.parse6002(reply, level: plan.level)
                    self.emit(.stageAdvanced, stage: 3, command: 0x6002,
                              detail: "signature=\(security.signature.count)B nonce=\(security.nonce.count)B",
                              replyBytes: reply.count)
                    self.stepKeyDistribution(security: security, key1: key1, key2: key2,
                                             plan: plan, completion: completion)
                } catch let error as NinebotV3Error {
                    self.finish(.failure(error), completion: completion)
                } catch {
                    self.finish(.failure(.unexpectedReply(command: 0x6002, stage: 3, detail: "\(error)")),
                                completion: completion)
                }
            }
        }
    }

    private func stepKeyDistribution(security: NinebotV3SecurityReply,
                                     key1: [UInt8], key2: [UInt8], plan: NinebotV3Plan,
                                     completion: @escaping (Result<Void, NinebotV3Error>) -> Void) {
        guard plan.send6003 else {
            step6005(key1: key1, key2: key2, plan: plan, completion: completion)
            return
        }
        let payload: [UInt8]
        do {
            // field16 / field23 are opaque values echoed from the vehicle's reply.
            // Their exact provenance is not yet proven on this vehicle model, so a
            // missing value is reported instead of being filled with a constant.
            let field16 = security.signature
            let field23 = security.devicePublicKey
            guard !field16.isEmpty, !field23.isEmpty else {
                throw NinebotV3Error.missingContext(field: "6003 field16/field23")
            }
            payload = try NinebotV3Frames.build6003(field16: field16, field23: field23, nonce: security.nonce)
        } catch let error as NinebotV3Error {
            finish(.failure(error), completion: completion)
            return
        } catch {
            finish(.failure(.unexpectedReply(command: 0x6003, stage: 7, detail: "\(error)")), completion: completion)
            return
        }
        emit(.commandSent, stage: 7, command: 0x6003, detail: "key distribution", replyBytes: 0)
        send(command: 0x6003, payload: payload, timeout: plan.commandTimeout, stage: 8) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.finish(.failure(error), completion: completion)
            case .success(let reply):
                self.emit(.stageAdvanced, stage: 8, command: 0x6004, detail: "key distribution ack",
                          replyBytes: reply.count)
                self.step6005(key1: key1, key2: key2, plan: plan, completion: completion)
            }
        }
    }

    private func step6005(key1: [UInt8], key2: [UInt8], plan: NinebotV3Plan,
                          completion: @escaping (Result<Void, NinebotV3Error>) -> Void) {
        do {
            let key = try crypto.ccmKey(key1: key1, key2: key2)
            let nonce = Self.randomBytes(8)
            let plain = NinebotV3Frames.challengePlain(seconds: clock())
            let sealed = try crypto.ccmSeal(key: key, nonce: nonce, plain: plain)
            guard sealed.cipher.count == 6, sealed.tag.count == 16 else {
                throw NinebotV3Error.crypto(code: -3, stage: 9)
            }
            let payload = try NinebotV3Frames.pack6005(sealed: sealed.cipher + sealed.tag, nonce: nonce)
            emit(.commandSent, stage: 9, command: 0x6005, detail: "ccm challenge \(payload.count)B", replyBytes: 0)
            send(command: 0x6005, payload: payload, timeout: plan.commandTimeout, stage: 10) { [weak self] result in
                guard let self else { return }
                switch result {
                case .failure(let error):
                    self.finish(.failure(error), completion: completion)
                case .success(let reply):
                    self.emit(.stageAdvanced, stage: 10, command: 0x6006,
                              detail: "session key / verify", replyBytes: reply.count)
                    self.step6007(plan: plan, completion: completion)
                }
            }
        } catch let error as NinebotV3Error {
            finish(.failure(error), completion: completion)
        } catch {
            finish(.failure(.crypto(code: -4, stage: 9)), completion: completion)
        }
    }

    private func step6007(plan: NinebotV3Plan, completion: @escaping (Result<Void, NinebotV3Error>) -> Void) {
        guard plan.send6007 else {
            finish(.success(()), completion: completion)
            return
        }
        emit(.commandSent, stage: 11, command: 0x6007, detail: "user confirm", replyBytes: 0)
        send(command: 0x6007, payload: [], timeout: plan.commandTimeout, stage: 11) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.finish(.failure(error), completion: completion)
            case .success(let reply):
                self.emit(.finished, stage: 11, command: 0x6007, detail: "authenticated", replyBytes: reply.count)
                completion(.success(()))
            }
        }
    }

    // MARK: plumbing

    private func send(command: UInt16, payload: [UInt8], timeout: TimeInterval, stage: Int,
                      completion: @escaping (Result<[UInt8], NinebotV3Error>) -> Void) {
        guard !cancelled else {
            completion(.failure(.cancelled))
            return
        }
        transport.exchange(command: command, payload: payload, timeout: timeout) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.emit(.failed, stage: stage, command: command, detail: "\(error.localizedDescription)",
                          replyBytes: 0)
                completion(.failure(error))
            case .success(let reply):
                self.emit(.replyReceived, stage: stage, command: command,
                          detail: "ok", replyBytes: reply.count)
                completion(.success(reply))
            }
        }
    }

    private func finish(_ result: Result<Void, NinebotV3Error>,
                        completion: @escaping (Result<Void, NinebotV3Error>) -> Void) {
        transport.close()
        if case .failure(let error) = result {
            emit(.failed, stage: error.stage, command: nil, detail: error.localizedDescription, replyBytes: 0)
        }
        completion(result)
    }

    private func emit(_ kind: NinebotV3Event.Kind, stage: Int, command: UInt16?,
                      detail: String, replyBytes: Int) {
        logger(NinebotV3Event(kind: kind, stage: stage, command: command, detail: detail,
                              elapsedMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
                              replyBytes: replyBytes))
    }

    private static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return bytes
    }
}

// MARK: - Screen-on trigger

/// `setNaviStart` is the only entry that pushes a cold-booted instrument into
/// projection receiving state. Payload 0x02 and 0x03 are both plausible for this
/// panel, so both are tried and the one that produces a display verdict is kept.
struct NinebotScreenOnCommand {
    let tft: UInt8 = 0x23
    let command: UInt16 = 0x71
    let index: UInt8 = 0
    let payload: UInt8

    static var candidates: [NinebotScreenOnCommand] {
        [NinebotScreenOnCommand(payload: 0x02), NinebotScreenOnCommand(payload: 0x03)]
    }
}

/// Drives the trigger and judges success from the reply stream. The verdict must
/// come from the instrument: RTCP subtype 4, or mode ∈ {1, 2}. Heartbeat counters
/// alone are explicitly not a verdict.
final class NinebotScreenOnRunner {
    struct Verdict {
        let command: NinebotScreenOnCommand
        let confirmed: Bool
        let detail: String
        let elapsedMilliseconds: Int
    }

    private let exchange: (NinebotScreenOnCommand, TimeInterval,
                           @escaping (Result<[UInt8], NinebotV3Error>) -> Void) -> Void
    private let judge: ([UInt8]) -> Bool
    private let logger: (String) -> Void

    init(exchange: @escaping (NinebotScreenOnCommand, TimeInterval,
                              @escaping (Result<[UInt8], NinebotV3Error>) -> Void) -> Void,
         judge: @escaping ([UInt8]) -> Bool,
         logger: @escaping (String) -> Void = { _ in }) {
        self.exchange = exchange
        self.judge = judge
        self.logger = logger
    }

    func run(timeout: TimeInterval = 3,
             completion: @escaping (Verdict) -> Void) {
        tryCandidate(NinebotScreenOnCommand.candidates, timeout: timeout, completion: completion)
    }

    private func tryCandidate(_ remaining: [NinebotScreenOnCommand], timeout: TimeInterval,
                              completion: @escaping (Verdict) -> Void) {
        guard let candidate = remaining.first else {
            completion(Verdict(command: NinebotScreenOnCommand(payload: 0x02), confirmed: false,
                               detail: "两种 payload 均未取得显示判据", elapsedMilliseconds: 0))
            return
        }
        let started = Date()
        logger(String(format: "下发 setNaviStart tft=0x%02X cmd=0x%04X idx=%d payload=0x%02X",
                      candidate.tft, candidate.command, Int(candidate.index), candidate.payload))
        exchange(candidate, timeout) { [weak self] result in
            guard let self else { return }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            switch result {
            case .failure(let error):
                self.logger("setNaviStart 失败：\(error.localizedDescription)")
                self.tryCandidate(Array(remaining.dropFirst()), timeout: timeout, completion: completion)
            case .success(let reply):
                let ok = self.judge(reply)
                self.logger("setNaviStart 回包 \(reply.count)B，判据 \(ok ? "命中" : "未命中")")
                if ok {
                    completion(Verdict(command: candidate, confirmed: true,
                                       detail: "判据命中", elapsedMilliseconds: elapsed))
                } else {
                    self.tryCandidate(Array(remaining.dropFirst()), timeout: timeout, completion: completion)
                }
            }
        }
    }
}

// MARK: - Crypto implementation

/// CCM lives in `NinebotCCM` (pure Swift, validated against the 48 retained
/// native vectors). This adapter only adds argument checks and stage tagging.
final class NinebotV3CryptoSwift: NinebotV3Crypto {
    func ccmKey(key1: [UInt8], key2: [UInt8]) throws -> [UInt8] {
        guard key1.count == 16, key2.count == 16 else {
            throw NinebotV3Error.missingContext(field: "key1/key2(16 bytes)")
        }
        return NinebotCCM.ccmKey(key1: key1, key2: key2)
    }

    func ccmSeal(key: [UInt8], nonce: [UInt8], plain: [UInt8]) throws -> (cipher: [UInt8], tag: [UInt8]) {
        guard key.count == 16, nonce.count == 8 else {
            throw NinebotV3Error.crypto(code: -10, stage: 9)
        }
        return NinebotCCM.seal(key: key, nonce: nonce, plain: plain)
    }

    func ccmOpen(key: [UInt8], nonce: [UInt8], cipher: [UInt8], tag: [UInt8]) throws -> [UInt8] {
        guard key.count == 16, nonce.count == 8, tag.count == 16 else {
            throw NinebotV3Error.crypto(code: -11, stage: 10)
        }
        guard let plain = NinebotCCM.open(key: key, nonce: nonce, cipher: cipher, tag: tag) else {
            throw NinebotV3Error.crypto(code: -12, stage: 10)
        }
        return plain
    }
}