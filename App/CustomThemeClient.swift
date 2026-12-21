import Foundation
import UIKit
import AVFoundation
import Compression
import zlib

/// Ninebot N3 4.3" (480x272) Custom Theme & Wallpaper Wireless Hot-Loader (TCP 16870, N3TP)
/// Uses the compiled/active.rfs member supplied by the theme creator.
/// Never touches firmware flashing, OTA slots, BL, BLE, or stock /data/romfs/default.rfs.
enum CustomThemeEngine {
    static let instrumentTransfer = DispatchSemaphore(value: 1)
    static let tcpPort: UInt16 = 16870
    static let pktMagic: UInt32 = 0x5054_334E // "N3TP"
    static let themeMagic: UInt32 = 0x4854_334E // "N3TH"
    static let themeVersion: UInt16 = 1
    static let romfsOffset: Int = 4096
    static let chunkSize: Int = 4096

    static let maxPkgBytes: Int = 2 * 1024 * 1024     // 2.0 MiB hard cap for vehicle active.rfs
    static let maxNbthemeBytes: Int = 4 * 1024 * 1024 // 4.0 MiB hard cap for universal .nbtheme
    static let maxStaticBgBytes: Int = 64 * 1024      // 64 KiB max static 480x272 JPEG
    static let maxAnimFrameBytes: Int = 28 * 1024     // 28 KiB max per boot/anim JPEG frame
    static let maxBootFrames: Int = 60                // Up to 60 frames (2.0s@30fps .. 4.0s@15fps)
    static let flagCustomBoot: UInt16 = 0x04          // THFLAG_CUSTOM_BOOT (V20+, backward compatible)

    enum BootAnimFps: UInt8, CaseIterable {
        case fps15 = 0
        case fps20 = 1
        case fps24 = 2
        case fps30 = 3
        var hz: Int { [15, 20, 24, 30][Int(rawValue)] }
        var title: String { "\(hz) FPS" }
    }

    /// Inspect optional V20/OS3.1 custom boot animation & 60 FPS VE ROI reuse metadata from active.rfs.
    /// Returns (0, 0) for all legacy .nbtheme packages without boot animation.
    static func inspectBootAnimation(in rfs: Data) -> (frames: Int, fps: Int) {
        guard rfs.count >= 64, u32LE(rfs, 0) == themeMagic else { return (0, 0) }
        let flags = u16LE(rfs, 6)
        guard (flags & flagCustomBoot) != 0 else { return (0, 0) }
        let r0 = rfs[rfs.startIndex + 35]
        let count = Int(r0 & 0x3F)
        guard count >= 1 && count <= maxBootFrames else { return (0, 0) }
        let tier = Int((r0 >> 6) & 0x03)
        return (count, [15, 20, 24, 30][tier])
    }

    /// Inspect OS3.1 wallpaper FPS & VE Zero-Decode ROI reuse eligibility (16px aligned, <=60 frames, <=196,608 px).
    static func inspectWallpaperProfile(in rfs: Data) -> (mode: UInt8, fps: Int, frames: Int, veReuse: Bool) {
        guard rfs.count >= 64, u32LE(rfs, 0) == themeMagic else { return (0, 0, 0, false) }
        let mode = rfs[rfs.startIndex + 16]
        let fps = Int(rfs[rfs.startIndex + 17])
        let frames = Int(u16LE(rfs, 18))
        let w = Int(u16LE(rfs, 24))
        let h = Int(u16LE(rfs, 26))
        let reuse = (mode == 3) && (1...60).contains(frames) && w > 0 && h > 0 &&
                    (w % 16 == 0) && (h % 16 == 0) && (w * h * frames <= 196_608)
        return (mode, fps, frames, reuse)
    }

    enum Cmd: UInt8 {
        case hello = 0x01
        case beginPkg = 0x02
        case dataChunk = 0x03
        case commitPkg = 0x04
        case resetDef = 0x05
        case liveLayout = 0x06
        case ack = 0x80
        case err = 0x81
    }

    enum ThemeError: LocalizedError {
        case invalidSize(String)
        case invalidArchive(String)
        case network(String)
        case deviceRejected(code: UInt32, detail: UInt32)

        var errorDescription: String? {
            switch self {
            case .invalidSize(let m), .invalidArchive(let m), .network(let m): return m
            case .deviceRejected(let c, let d):
                return String(format: "车机拒绝请求 (code=%u, detail=0x%08X)", c, d)
            }
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(data.count)))
        }
    }

    private static func align16(_ n: Int) -> Int { (n + 15) & ~15 }

    private static func romfsChecksum(_ bytes: [UInt8], count: Int) -> UInt32 {
        var total: UInt32 = 0
        var i = 0
        while i + 4 <= count {
            let w = (UInt32(bytes[i]) << 24) | (UInt32(bytes[i + 1]) << 16) |
                    (UInt32(bytes[i + 2]) << 8) | UInt32(bytes[i + 3])
            total = total &+ w
            i += 4
        }
        return (0 &- total)
    }

    /// Build stock-compatible Linux `-rom1fs-` image (identical to theme_compiler.py & Android).
    static func buildRomfs(files: [String: Data], volumeName: String = "utheme") -> Data {
        final class Node {
            var dirs: [String: Node] = [:]
            var files: [String: Data] = [:]
        }
        let root = Node()
        for (rawPath, content) in files.sorted(by: { $0.key < $1.key }) {
            let parts = rawPath.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            var cur = root
            for p in parts.dropLast() {
                if let next = cur.dirs[p] { cur = next }
                else { let n = Node(); cur.dirs[p] = n; cur = n }
            }
            cur.files[parts.last!] = content
        }

        var buf: [UInt8] = []
        func appendBE32(_ v: UInt32) {
            buf.append(UInt8((v >> 24) & 0xFF))
            buf.append(UInt8((v >> 16) & 0xFF))
            buf.append(UInt8((v >> 8) & 0xFF))
            buf.append(UInt8(v & 0xFF))
        }
        func putBE32(_ pos: Int, _ v: UInt32) {
            buf[pos] = UInt8((v >> 24) & 0xFF)
            buf[pos + 1] = UInt8((v >> 16) & 0xFF)
            buf[pos + 2] = UInt8((v >> 8) & 0xFF)
            buf[pos + 3] = UInt8(v & 0xFF)
        }
        func appendName(_ s: String) {
            let raw = Array(s.utf8) + [0]
            buf.append(contentsOf: raw)
            let pad = align16(raw.count) - raw.count
            if pad > 0 { buf.append(contentsOf: repeatElement(UInt8(0), count: pad)) }
        }
        func patchCsum(_ start: Int, _ end: Int) {
            putBE32(start + 12, 0)
            let slice = Array(buf[start..<end])
            putBE32(start + 12, romfsChecksum(slice, count: slice.count))
        }

        buf.append(contentsOf: Array("-rom1fs-".utf8))
        appendBE32(0)
        appendBE32(0)
        appendName(volumeName)

        func emitDir(_ node: Node) -> Int {
            let firstOff = buf.count
            let allKeys = (Array(node.dirs.keys) + Array(node.files.keys)).sorted()
            var prevOff = -1
            var prevHdrEnd = -1
            for name in allKeys {
                let entryOff = buf.count
                if prevOff >= 0 {
                    let prevWord = (UInt32(buf[prevOff]) << 24) | (UInt32(buf[prevOff + 1]) << 16) |
                                   (UInt32(buf[prevOff + 2]) << 8) | UInt32(buf[prevOff + 3])
                    putBE32(prevOff, (UInt32(entryOff) & 0xFFFF_FFF0) | (prevWord & 0xF))
                    patchCsum(prevOff, prevHdrEnd)
                }
                let hdrEnd: Int
                if let content = node.files[name] {
                    appendBE32(2) // regular file
                    appendBE32(0)
                    appendBE32(UInt32(content.count))
                    appendBE32(0)
                    appendName(name)
                    hdrEnd = buf.count
                    patchCsum(entryOff, hdrEnd)
                    buf.append(contentsOf: content)
                    let pad = align16(content.count) - content.count
                    if pad > 0 { buf.append(contentsOf: repeatElement(UInt8(0), count: pad)) }
                } else if let sub = node.dirs[name] {
                    appendBE32(1) // directory
                    appendBE32(0)
                    appendBE32(0)
                    appendBE32(0)
                    appendName(name)
                    hdrEnd = buf.count
                    let childOff = (!sub.dirs.isEmpty || !sub.files.isEmpty) ? emitDir(sub) : 0
                    putBE32(entryOff + 4, UInt32(childOff))
                    patchCsum(entryOff, hdrEnd)
                } else {
                    continue
                }
                prevOff = entryOff
                prevHdrEnd = hdrEnd
            }
            return firstOff
        }

        _ = emitDir(root)
        putBE32(8, UInt32(buf.count))
        let sbLen = min(512, buf.count)
        putBE32(12, romfsChecksum(Array(buf[0..<sbLen]), count: sbLen))
        return Data(buf)
    }

    private static func appendLE<T: FixedWidthInteger>(_ d: inout Data, _ v: T) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    /// Compile a 480x272 static JPEG + optional V20 custom boot animation into active.rfs (<= 2.0 MiB).
    /// When bootFrames is empty, produces a 100% legacy-compatible active.rfs (flags without 0x04, reserved0=0).
    static func compileStaticWallpaperRfs(
        jpeg480x272: Data,
        bootFrames: [Data] = [],
        bootFps: BootAnimFps = .fps20,
        themeId: UInt32 = 3001,
        keepSafetyBar: Bool = true
    ) throws -> Data {
        guard jpeg480x272.count <= maxStaticBgBytes else {
            throw ThemeError.invalidSize("静态壁纸 \(jpeg480x272.count / 1024) KiB 超过 64 KiB 单帧上限")
        }
        guard bootFrames.count <= maxBootFrames else {
            throw ThemeError.invalidSize("开机动画帧数 \(bootFrames.count) 超过 \(maxBootFrames) 帧上限")
        }
        for (i, frame) in bootFrames.enumerated() {
            guard frame.count >= 4 && frame.count <= maxAnimFrameBytes else {
                throw ThemeError.invalidSize("开机动画第 \(i + 1) 帧超过 28 KiB 上限")
            }
        }
        var payload = Data()
        // Widget 0: bottom card (BOX)
        payload.append(contentsOf: [4, 0, 1, 175])
        appendLE(&payload, Int16(18)); appendLE(&payload, Int16(234))
        appendLE(&payload, UInt16(444)); appendLE(&payload, UInt16((8 << 8) | 24))
        appendLE(&payload, UInt16(0)); payload.append(contentsOf: [1, 5])
        appendLE(&payload, Int16(0)); appendLE(&payload, Int16(100)); appendLE(&payload, UInt32(0))
        // Widget 1: SOC bar (BAR)
        payload.append(contentsOf: [2, 3, 1, 245])
        appendLE(&payload, Int16(30)); appendLE(&payload, Int16(242))
        appendLE(&payload, UInt16(180)); appendLE(&payload, UInt16(8))
        appendLE(&payload, UInt16(0)); payload.append(contentsOf: [1, 3])
        appendLE(&payload, Int16(0)); appendLE(&payload, Int16(100)); appendLE(&payload, UInt32(0))
        // Widget 2: Power bar (BAR)
        payload.append(contentsOf: [2, 5, 1, 245])
        appendLE(&payload, Int16(270)); appendLE(&payload, Int16(242))
        appendLE(&payload, UInt16(180)); appendLE(&payload, UInt16(8))
        appendLE(&payload, UInt16(0)); payload.append(contentsOf: [1, 0])
        appendLE(&payload, Int16(0)); appendLE(&payload, Int16(4000)); appendLE(&payload, UInt32(0))
        // Rule 0: SOC <= 20 -> red (#1); Rule 1: Regen == 1 -> green (#3)
        payload.append(contentsOf: [1, 3, 4, 5]); appendLE(&payload, Int16(20)); appendLE(&payload, Int16(1))
        payload.append(contentsOf: [2, 6, 1, 5]); appendLE(&payload, Int16(1)); appendLE(&payload, Int16(3))

        let hasBoot = !bootFrames.isEmpty
        let flags: UInt16 = (keepSafetyBar ? 1 : 0) | 2 | (hasBoot ? flagCustomBoot : 0)
        let reserved0: UInt8 = hasBoot ? ((bootFps.rawValue << 6) | UInt8(bootFrames.count)) : 0

        var hdr = Data()
        appendLE(&hdr, themeMagic)
        appendLE(&hdr, themeVersion)
        appendLE(&hdr, flags)
        appendLE(&hdr, themeId)
        appendLE(&hdr, crc32(payload))
        hdr.append(contentsOf: [1, 12]) // TBG_STATIC_FULL, 12 FPS
        appendLE(&hdr, UInt16(1))
        appendLE(&hdr, Int16(0)); appendLE(&hdr, Int16(0)); appendLE(&hdr, UInt16(480)); appendLE(&hdr, UInt16(272))
        appendLE(&hdr, UInt32(0x0B0F1A))
        hdr.append(contentsOf: [3, 2, 7, reserved0])
        for c: UInt32 in [0x00E5FF, 0xFF3D5A, 0xFFB300, 0x00E676, 0xFFFFFF, 0x141B29, 0x7C4DFF] {
            appendLE(&hdr, c)
        }

        var padded = hdr + payload
        if padded.count < romfsOffset {
            padded.append(Data(count: romfsOffset - padded.count))
        }
        var romFiles: [String: Data] = ["bg/000.jpg": jpeg480x272]
        for (i, frame) in bootFrames.enumerated() {
            romFiles[String(format: "boot/%03d.jpg", i)] = frame
        }
        let out = padded + buildRomfs(files: romFiles)
        guard out.count <= maxPkgBytes else {
            throw ThemeError.invalidSize("active.rfs (\(out.count / 1024) KiB) 超过 2.0 MiB 车机硬上限，请缩短开机动画或降低帧率")
        }
        return out
    }

    /// Extract up to `maxFrames` 480x272 JPEG frames (each <= 28 KiB, total <= 1.7 MiB) from a video URL.
    static func prepareBootAnimationFrames(
        fromVideoURL url: URL,
        maxFrames: Int = 45,
        fps: BootAnimFps = .fps15
    ) throws -> [Data] {
        let clampedMax = min(max(1, maxFrames), maxBootFrames)
        let asset = AVURLAsset(url: url)
        let durSec = CMTimeGetSeconds(asset.duration)
        guard durSec.isFinite && durSec > 0.05 else {
            throw ThemeError.invalidArchive("无法读取视频时长或视频过短")
        }
        let targetDur = min(durSec, Double(clampedMax) / Double(fps.hz))
        let count = max(1, min(clampedMax, Int((targetDur * Double(fps.hz)).rounded(.down))))
        let maxTotalBytes = 1750 * 1024
        let perFrameBudget = min(maxAnimFrameBytes, maxTotalBytes / count)

        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: Int32(fps.hz * 2))
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: Int32(fps.hz * 2))
        gen.maximumSize = CGSize(width: 480, height: 480)

        let target = CGSize(width: 480, height: 272)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: fmt)

        var frames: [Data] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            let sec = Double(i) / Double(fps.hz)
            let t = CMTime(seconds: sec, preferredTimescale: 600)
            guard let cg = try? gen.copyCGImage(at: t, actualTime: nil) else { continue }
            let src = UIImage(cgImage: cg)
            let cropped = renderer.image { _ in
                let scale = max(target.width / src.size.width, target.height / src.size.height)
                let w = src.size.width * scale
                let h = src.size.height * scale
                src.draw(in: CGRect(x: (target.width - w) / 2, y: (target.height - h) / 2, width: w, height: h))
            }
            var q: CGFloat = 0.72
            var chosen: Data?
            while q >= 0.14 {
                if let d = cropped.jpegData(compressionQuality: q), d.count <= perFrameBudget {
                    chosen = d; break
                }
                q -= 0.08
            }
            if chosen == nil, let fb = cropped.jpegData(compressionQuality: 0.12), fb.count <= maxAnimFrameBytes {
                chosen = fb
            }
            if let d = chosen { frames.append(d) }
        }
        guard !frames.isEmpty else {
            throw ThemeError.invalidArchive("未能从视频提取有效帧，请换一段视频")
        }
        return frames
    }

    /// Center-crop and compress a UIImage into 480x272 JPEG <= 64 KiB.
    static func prepareStaticWallpaperJpeg(image: UIImage) throws -> Data {
        let target = CGSize(width: 480, height: 272)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let cropped = renderer.image { _ in
            let scale = max(target.width / image.size.width, target.height / image.size.height)
            let w = image.size.width * scale
            let h = image.size.height * scale
            image.draw(in: CGRect(x: (target.width - w) / 2, y: (target.height - h) / 2, width: w, height: h))
        }
        var q: CGFloat = 0.84
        while q >= 0.15 {
            if let data = cropped.jpegData(compressionQuality: q), data.count <= maxStaticBgBytes {
                return data
            }
            q -= 0.05
        }
        guard let fallback = cropped.jpegData(compressionQuality: 0.15), fallback.count <= maxStaticBgBytes else {
            throw ThemeError.invalidSize("图片压缩后仍超过 64 KiB 上限，请换一张纹理更简洁的图片")
        }
        return fallback
    }

    /// Minimal pure-Swift ZIP extractor (supports Stored=0 & Deflated=8) for universal .nbtheme archives.
    static func extractFromNbtheme(_ zipData: Data, collect: ((String, Data) -> Void)? = nil) throws -> (name: String, rfs: Data, preview: Data?) {
        guard zipData.count <= maxNbthemeBytes else {
            throw ThemeError.invalidSize(".nbtheme 超过 4.0 MiB 跨端硬上限")
        }
        let bytes = [UInt8](zipData)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | (Int(bytes[i + 1]) << 8) }
        func u32(_ i: Int) -> Int {
            Int(bytes[i]) | (Int(bytes[i + 1]) << 8) | (Int(bytes[i + 2]) << 16) | (Int(bytes[i + 3]) << 24)
        }

        // Locate End of Central Directory (PK\x05\x06)
        var eocd = -1
        let minPos = max(0, bytes.count - 65557)
        if bytes.count >= 22 {
            for i in stride(from: bytes.count - 22, through: minPos, by: -1) {
                if bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
                    eocd = i; break
                }
            }
        }
        guard eocd >= 0 else { throw ThemeError.invalidArchive("无效的 .nbtheme（非标准 ZIP）") }

        let cdOffset = u32(eocd + 16)
        let cdCount = u16(eocd + 10)
        guard cdCount <= 1024, cdOffset <= eocd else { throw ThemeError.invalidArchive("主题目录无效") }
        var budget = 12 * 1024 * 1024
        var pos = cdOffset
        var themeName = "Custom Theme"
        var rfsData: Data?
        var previewData: Data?
        var seen = Set<String>()
        var declaredCRC: UInt32?

        for _ in 0..<cdCount {
            guard pos + 46 <= bytes.count,
                  bytes[pos] == 0x50, bytes[pos + 1] == 0x4B, bytes[pos + 2] == 0x01, bytes[pos + 3] == 0x02 else { break }
            let expectedCRC = UInt32(u32(pos + 16))
            let method = u16(pos + 10)
            let compSize = u32(pos + 20)
            let uncompSize = u32(pos + 24)
            let nameLen = u16(pos + 28)
            let extraLen = u16(pos + 30)
            let commentLen = u16(pos + 32)
            let lfhOff = u32(pos + 42)
            guard pos + 46 + nameLen <= bytes.count else { break }
            let entryName = String(bytes: bytes[(pos + 46)..<(pos + 46 + nameLen)], encoding: .utf8) ?? ""
            pos += 46 + nameLen + extraLen + commentLen

            guard collect != nil || entryName == "manifest.json" || entryName == "compiled/active.rfs" ||
                  entryName == "preview.jpg" || entryName == "bg/000.jpg" else { continue }
            guard seen.insert(entryName).inserted, lfhOff + 30 <= cdOffset,
                  u32(lfhOff) == 0x04034b50, u16(lfhOff + 8) == method else {
                throw ThemeError.invalidArchive("主题文件重复或目录损坏")
            }
            let lNameLen = u16(lfhOff + 26)
            let lExtraLen = u16(lfhOff + 28)
            let dataStart = lfhOff + 30 + lNameLen + lExtraLen
            guard dataStart + compSize <= cdOffset, lNameLen == nameLen,
                  String(bytes: bytes[(lfhOff + 30)..<(lfhOff + 30 + lNameLen)], encoding: .utf8) == entryName else {
                throw ThemeError.invalidArchive("主题条目偏移或名称错误")
            }

            guard uncompSize <= budget, !entryName.isEmpty, !entryName.hasPrefix("/"),
                  !entryName.contains("\\"), !entryName.split(separator: "/").contains("..") else {
                throw ThemeError.invalidArchive("资源路径或解压大小异常")
            }
            budget -= uncompSize
            let payload: Data
            if method == 0 {
                payload = Data(bytes[dataStart..<(dataStart + compSize)])
            } else if method == 8 {
                guard uncompSize >= 0 && uncompSize <= maxNbthemeBytes else {
                    throw ThemeError.invalidSize("\(entryName) 解压体积超出 4.0 MiB 上限")
                }
                if uncompSize == 0 {
                    payload = Data()
                } else {
                    let comp = Data(bytes[dataStart..<(dataStart + compSize)])
                    var dst = Data(count: uncompSize)
                    let decoded = dst.withUnsafeMutableBytes { dstPtr -> Int in
                        comp.withUnsafeBytes { srcPtr in
                            guard let dBase = dstPtr.bindMemory(to: UInt8.self).baseAddress,
                                  let sBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                            return compression_decode_buffer(dBase, uncompSize, sBase, compSize, nil, COMPRESSION_ZLIB)
                        }
                    }
                    guard decoded == uncompSize else {
                        throw ThemeError.invalidArchive("解压 \(entryName) 失败")
                    }
                    payload = dst
                }
            } else {
                throw ThemeError.invalidArchive("不支持的压缩格式")
            }

            guard payload.count == uncompSize, crc32(payload) == expectedCRC else {
                throw ThemeError.invalidArchive("主题条目校验失败 \(entryName)")
            }
            collect?(entryName, payload)
            if entryName == "manifest.json" {
                guard let obj = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
                    throw ThemeError.invalidArchive("主题清单格式错误")
                }
                if let n = obj["name"] as? String, !n.isEmpty { themeName = n }
                if let raw = obj["rfs_crc32"] as? String {
                    let hex = raw.lowercased()
                    declaredCRC = UInt32(hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex, radix: 16)
                    guard declaredCRC != nil else { throw ThemeError.invalidArchive("主题清单 CRC 格式错误") }
                }
            } else if entryName == "compiled/active.rfs" {
                rfsData = payload
            } else if entryName == "preview.jpg" || (entryName == "bg/000.jpg" && previewData == nil) {
                previewData = payload
            }
        }

        guard pos <= eocd, collect == nil || seen.count == cdCount else { throw ThemeError.invalidArchive("主题目录不完整") }
        guard let finalRfs = rfsData else {
            throw ThemeError.invalidArchive("该 .nbtheme 不包含 compiled/active.rfs")
        }
        guard finalRfs.count >= romfsOffset + 32 && finalRfs.count <= maxPkgBytes else {
            throw ThemeError.invalidSize("active.rfs 体积非法 (\(finalRfs.count) B / 上限 2.0 MiB)")
        }
        guard u32LE(finalRfs, 0) == themeMagic else {
            throw ThemeError.invalidArchive("active.rfs 头部魔数无效 (期望 N3TH)")
        }
        if let declaredCRC, crc32(finalRfs) != declaredCRC {
            throw ThemeError.invalidArchive("主题资源与清单校验值不一致")
        }
        let romMagic = String(data: finalRfs.subdata(in: romfsOffset..<(romfsOffset + 8)), encoding: .ascii)
        guard romMagic == "-rom1fs-" else {
            throw ThemeError.invalidArchive("active.rfs 缺少有效的 -rom1fs- 镜像")
        }
        let end = 64 + Int(finalRfs[32]) * 24 + Int(finalRfs[33]) * 8
        guard u16LE(finalRfs, 4) == themeVersion, finalRfs[32] <= 48, finalRfs[33] <= 96,
              end <= romfsOffset, crc32(finalRfs.subdata(in: 64..<end)) == u32LE(finalRfs, 12),
              Int(u32LE(finalRfs, romfsOffset + 8).byteSwapped) == finalRfs.count - romfsOffset else {
            throw ThemeError.invalidArchive("主题版本、布局校验或资源长度不正确")
        }
        return (themeName, finalRfs, previewData)
    }

    /// Pack Stored-mode standard ZIP `.nbtheme` (100% readable by Windows Studio, Android & legacy apps).
    static func packNbtheme(name: String, jpeg480x272: Data, rfs: Data) throws -> Data {
        guard rfs.count <= maxPkgBytes else { throw ThemeError.invalidSize("active.rfs 超过 2.0 MiB") }
        let bootInfo = inspectBootAnimation(in: rfs)
        var manifestObj: [String: Any] = [
            "schema_version": 1, "name": name, "author": "Ninebot_4.3_iOS",
            "target_screen": "480x272", "rfs_size_bytes": rfs.count,
            "rfs_crc32": String(format: "0x%08X", crc32(rfs))
        ]
        var themeObj: [String: Any] = [
            "theme_id": 3001, "keep_stock_safety_bar": true, "shift_pause_anim": true,
            "background": ["mode": "static_full", "fps": 12, "frame_count": 1, "color": "#0B0F1A"],
            "palette": ["#00E5FF", "#FF3D5A", "#FFB300", "#00E676", "#FFFFFF", "#141B29", "#7C4DFF"]
        ]
        if bootInfo.frames > 0 {
            manifestObj["has_boot_animation"] = true
            themeObj["boot_animation"] = ["frame_count": bootInfo.frames, "fps": bootInfo.fps]
        }
        var entries: [(String, Data)] = [
            ("manifest.json", (try? JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted])) ?? Data()),
            ("theme.json", (try? JSONSerialization.data(withJSONObject: themeObj, options: [.prettyPrinted])) ?? Data()),
            ("preview.jpg", jpeg480x272),
            ("bg/000.jpg", jpeg480x272),
            ("compiled/active.rfs", rfs)
        ]

        if bootInfo.frames > 0 {
            let files = try romFiles(rfs)
            entries += files.filter { $0.key.hasPrefix("boot/") }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }
        return try zipEntries(entries)
    }

    // Read the compiled image, never the preview. Reject unsupported layouts atomically.
    static func romFiles(_ rfs: Data) throws -> [String: Data] {
        let bad = ThemeError.invalidArchive("资源目录无法安全编辑，已保留原主题")
        guard rfs.count >= romfsOffset + 32, rfs.count <= maxPkgBytes else { throw bad }
        let rom = Data(rfs.dropFirst(romfsOffset))
        func word(_ off: Int) -> Int { Int(u32LE(rom, off).byteSwapped) }
        guard word(8) == rom.count else { throw bad }
        var visited = Set<Int>(), names = Set<String>()
        var assets: [String: Data] = [:]
        var remaining = maxPkgBytes
        func walk(_ first: Int, _ prefix: String, _ depth: Int) throws {
            var off = first
            while off != 0 {
                guard depth <= 4, off >= 32, off % 16 == 0, off + 32 <= rom.count,
                      visited.count < 1024, visited.insert(off).inserted,
                      let end = rom[(off+16)..<min(off+48,rom.count)].firstIndex(of: 0),
                      let name = String(data: rom[(off+16)..<end], encoding: .utf8),
                      !name.isEmpty, name != ".", name != "..", !name.contains("/"),
                      !name.contains("\\"), names.insert(prefix+name).inserted else { throw bad }
                let next = word(off), start = align16(end+1), size = word(off+8)
                switch next & 7 {
                case 1:
                    try walk(word(off+4), prefix+name+"/", depth+1)
                case 2:
                    guard size <= remaining, start+size <= rom.count else { throw bad }
                    assets[prefix+name] = rom.subdata(in: start..<(start+size))
                    remaining -= size
                default: throw bad
                }
                off = next & ~15
            }
        }
        guard let end = rom[16..<min(rom.count,48)].firstIndex(of: 0) else { throw bad }
        try walk(align16(end+1), "", 0)
        return assets
    }

    static func editingBoot(_ original: Data, frames: [Data], fps: BootAnimFps) throws -> (Data, Data) {
        var source: [String: Data] = [:]
        let parsed = try extractFromNbtheme(original) { source[$0] = $1 }
        var files = try romFiles(parsed.rfs).filter { !$0.key.hasPrefix("boot/") }
        source = source.filter { !$0.key.hasPrefix("boot/") }
        guard frames.count <= maxBootFrames else { throw ThemeError.invalidSize("开机帧过多") }
        for (index, frame) in frames.enumerated() {
            guard frame.count >= 4, frame.count <= maxAnimFrameBytes else { throw ThemeError.invalidSize("开机帧大小无效") }
            let path = String(format: "boot/%03d.jpg", index)
            files[path] = frame
            source[path] = frame
        }
        var result = Data(parsed.rfs.prefix(romfsOffset))
        result[6] = (result[6] & 0xfb) | (frames.isEmpty ? 0 : 4)
        result[35] = frames.isEmpty ? 0 : (fps.rawValue << 6) | UInt8(frames.count)
        result.append(buildRomfs(files: files))
        guard result.count <= maxPkgBytes, try romFiles(result) == files else {
            throw ThemeError.invalidSize("资源超过上限或回读不一致，已保留原主题")
        }
        source["compiled/active.rfs"] = result
        for key in ["manifest.json","theme.json"] {
            guard let data = source[key] else { continue }
            guard var doc = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ThemeError.invalidArchive("主题描述格式错误")
            }
            if key == "manifest.json" {
                doc["has_boot_animation"] = !frames.isEmpty
                doc["rfs_size_bytes"] = result.count
                doc["rfs_bytes"] = result.count
                doc["rfs_crc32"] = String(format: "0x%08X", crc32(result))
            } else if frames.isEmpty {
                doc.removeValue(forKey: "boot_animation")
            } else {
                doc["boot_animation"] = ["fps": fps.hz, "frame_count": frames.count]
            }
            source[key] = try JSONSerialization.data(withJSONObject: doc)
        }
        let zip = try zipEntries(source.sorted { $0.key < $1.key }.map { ($0.key,$0.value) })
        guard try extractFromNbtheme(zip).rfs == result else { throw ThemeError.invalidArchive("主题回读失败") }
        return (result,zip)
    }

    private static func zipEntries(_ entries: [(String,Data)]) throws -> Data {
        guard entries.count <= 1024 else { throw ThemeError.invalidSize("资源条目过多") }
        var out = Data()
        var cd = Data()
        for (fname, data) in entries {
            let nameData = Data(fname.utf8)
            let crc = crc32(data)
            let lfhOff = UInt32(out.count)
            // Local file header
            appendLE(&out, UInt32(0x04034B50))
            appendLE(&out, UInt16(20)); appendLE(&out, UInt16(0)); appendLE(&out, UInt16(0))
            appendLE(&out, UInt16(0)); appendLE(&out, UInt16(0))
            appendLE(&out, crc); appendLE(&out, UInt32(data.count)); appendLE(&out, UInt32(data.count))
            appendLE(&out, UInt16(nameData.count)); appendLE(&out, UInt16(0))
            out.append(nameData); out.append(data)
            // Central directory entry
            appendLE(&cd, UInt32(0x02014B50))
            appendLE(&cd, UInt16(20)); appendLE(&cd, UInt16(20)); appendLE(&cd, UInt16(0)); appendLE(&cd, UInt16(0))
            appendLE(&cd, UInt16(0)); appendLE(&cd, UInt16(0))
            appendLE(&cd, crc); appendLE(&cd, UInt32(data.count)); appendLE(&cd, UInt32(data.count))
            appendLE(&cd, UInt16(nameData.count)); appendLE(&cd, UInt16(0)); appendLE(&cd, UInt16(0))
            appendLE(&cd, UInt16(0)); appendLE(&cd, UInt16(0)); appendLE(&cd, UInt32(0))
            appendLE(&cd, lfhOff); cd.append(nameData)
        }
        let cdOff = UInt32(out.count)
        out.append(cd)
        appendLE(&out, UInt32(0x06054B50))
        appendLE(&out, UInt16(0)); appendLE(&out, UInt16(0))
        appendLE(&out, UInt16(entries.count)); appendLE(&out, UInt16(entries.count))
        appendLE(&out, UInt32(cd.count)); appendLE(&out, cdOff); appendLE(&out, UInt16(0))
        guard out.count <= maxNbthemeBytes else { throw ThemeError.invalidSize(".nbtheme 超过 4.0 MiB 上限") }
        return out
    }

    // MARK: - TCP 16870 N3TP Client

    private static func connectTCP(host: String, port: UInt16, timeoutSec: Int = 8) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ThemeError.network("创建 Socket 失败") }
        var noSignal: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            close(fd)
            throw ThemeError.network("无法设置连接保护")
        }
        var tv = timeval(tv_sec: timeoutSec, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            close(fd); throw ThemeError.network("无效的仪表 IP: \(host)")
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            close(fd)
            throw ThemeError.network("无法连接车机 \(host):\(port)，请确认已连上仪表 Wi-Fi")
        }
        return fd
    }

    private static func sendAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = send(fd, ptr.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { throw ThemeError.network("发送超时或连接断开") }
                sent += n
            }
        }
    }

    private static func recvExact(_ fd: Int32, _ count: Int) throws -> Data {
        var buf = Data(count: count)
        var got = 0
        try buf.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            while got < count {
                let n = recv(fd, ptr.advanced(by: got), count - got, 0)
                if n <= 0 { throw ThemeError.network("接收车机响应超时") }
                got += n
            }
        }
        return buf
    }

    private static func sendAndExpectAck(_ fd: Int32, cmd: Cmd, payload: Data = Data(), p0: UInt32 = 0, p1: UInt32 = 0) throws -> (UInt32, UInt32) {
        var pkt = Data(capacity: 16 + payload.count)
        appendLE(&pkt, pktMagic)
        pkt.append(cmd.rawValue); pkt.append(0)
        appendLE(&pkt, UInt16(payload.count))
        appendLE(&pkt, p0); appendLE(&pkt, p1)
        pkt.append(payload)
        try sendAll(fd, pkt)

        let rsp = try recvExact(fd, 16)
        let magic = u32LE(rsp, 0)
        guard magic == pktMagic else { throw ThemeError.network("车机响应魔数异常") }
        let rcmd = rsp[4]
        let rlen = Int(u16LE(rsp, 6))
        let rp0 = u32LE(rsp, 8)
        let rp1 = u32LE(rsp, 12)
        guard rlen == 0 else { throw ThemeError.network("应答长度异常") }
        if rcmd == Cmd.err.rawValue { throw ThemeError.deviceRejected(code: rp0, detail: rp1) }
        guard rcmd == Cmd.ack.rawValue else { throw ThemeError.network("车机返回未知命令: \(rcmd)") }
        return (rp0, rp1)
    }

    private static func u16LE(_ data: Data, _ off: Int) -> UInt16 {
        let b0 = UInt16(data[data.startIndex + off])
        let b1 = UInt16(data[data.startIndex + off + 1])
        return b0 | (b1 << 8)
    }

    private static func u32LE(_ data: Data, _ off: Int) -> UInt32 {
        let s = data.startIndex + off
        return UInt32(data[s]) | (UInt32(data[s + 1]) << 8) | (UInt32(data[s + 2]) << 16) | (UInt32(data[s + 3]) << 24)
    }

    static func pushRfs(host: String, port: UInt16 = tcpPort, rfsData: Data, progress: ((Int, Int) -> Void)? = nil) throws -> (UInt32, UInt32) {
        guard rfsData.count >= romfsOffset + 32 && rfsData.count <= maxPkgBytes else {
            throw ThemeError.invalidSize("active.rfs 超出 2.0 MiB 车机硬上限")
        }
        guard instrumentTransfer.wait(timeout: .now()) == .success else { throw ThemeError.network("正在刷写或传输主题") }
        defer { instrumentTransfer.signal() }
        let fullCrc = crc32(rfsData)
        let themeId = u32LE(rfsData, 8)

        let fd = try connectTCP(host: host, port: port)
        defer { close(fd) }
        let hello = try sendAndExpectAck(fd, cmd: .hello)
        guard hello.1 >= UInt32(rfsData.count) else { throw ThemeError.invalidSize("主题超过仪表容量限制") }
        let begin = try sendAndExpectAck(fd, cmd: .beginPkg, p0: UInt32(rfsData.count), p1: fullCrc)
        guard begin.0 == 0, begin.1 == UInt32(rfsData.count) else { throw ThemeError.network("仪表未确认主题大小") }
        var off = 0
        while off < rfsData.count {
            let end = min(rfsData.count, off + chunkSize)
            let chunk = rfsData.subdata(in: off..<end)
            let ack = try sendAndExpectAck(fd, cmd: .dataChunk, payload: chunk, p0: UInt32(off), p1: crc32(chunk))
            guard ack.0 == UInt32(end), ack.1 == UInt32(rfsData.count) else { throw ThemeError.network("仪表确认的分片位置不一致") }
            off = end
            progress?(off, rfsData.count)
        }
        let result = try sendAndExpectAck(fd, cmd: .commitPkg, p0: UInt32(rfsData.count), p1: themeId)
        guard result.1 == themeId else { throw ThemeError.network("仪表返回的主题编号不一致") }
        return result
    }

    static func resetToDefault(host: String, port: UInt16 = tcpPort) throws {
        guard instrumentTransfer.wait(timeout: .now()) == .success else { throw ThemeError.network("正在刷写或传输主题") }
        defer { instrumentTransfer.signal() }
        let fd = try connectTCP(host: host, port: port)
        defer { close(fd) }
        _ = try sendAndExpectAck(fd, cmd: .resetDef)
    }
}
