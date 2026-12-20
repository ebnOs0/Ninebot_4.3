import Foundation

/// Legacy performance snapshot plus an optional V11 projection sample. No persistence, no control or heartbeat effects.
final class AsukaPerformance: @unchecked Sendable {
    static let shared = AsukaPerformance()
    private let lock = NSLock()
    private var latest: (Data, Double)?

    private var projection: (Data, Double)?

    func reset() {
        lock.withLock {
            latest = nil
            projection = nil
        }
    }

    static func valid(_ b: Data) -> Bool {
        guard b.startIndex == 0, b.count == 272,
              b.prefix(12).elementsEqual([137,204,0,67,0,0,0,1,78,51,80,70]),
              b[12] == 1 || b[12] == 2,
              b[13] < 16, (1...16).contains(b[14]), b[15] == 0,
              b[14] == 16 || b[13] == b[14] else { return false }
        for i in 0..<Int(b[14]) {
            let j = 16 + i * 16
            guard Int(b[j+4])*256 + Int(b[j+5]) >= 1000,
                  b[j+12] <= 100, b[j+13] <= 5,
                  [12,16,20,24,30,60].contains(Int(b[j+14])), b[j+15] <= (b[12] == 2 ? 101 : 0) else { return false }
        }
        return true
    }

    private static func stamp(_ b: Data) -> UInt32 {
        let p = 16 + ((Int(b[13])+15)%16)*16
        return b[p..<(p+4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func littleWord(_ b: Data, _ i: Int) -> Int {
        Int(b[i]) | (Int(b[i + 1]) << 8)
    }

    private static func projectionStamp(_ b: Data) -> UInt32 {
        b[16..<20].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    func receive(_ b: Data, at now: Double) {
        if b.count == 32 {
            guard b.startIndex == 0,
                  b.prefix(16).elementsEqual([137,204,0,7,0,0,0,1,78,51,80,70,3,0,0,0]),
                  Self.littleWord(b, 30) >= 1000, b[21] <= b[20] else { return }
            lock.withLock {
                if let (old, time) = projection, now - time < 3,
                   Int32(bitPattern: Self.projectionStamp(b) &- Self.projectionStamp(old)) <= 0 { return }
                projection = (b, now)
            }
            return
        }
        guard Self.valid(b) else { return }
        lock.withLock {
            if let (old, time) = latest, now-time < 3,
               Int32(bitPattern: Self.stamp(b) &- Self.stamp(old)) <= 0 { return }
            latest = (b, now)
        }
    }

    func summary() -> String {
        let (snapshot, detail) = lock.withLock { (latest, projection) }
        guard let (b, time) = snapshot else {
            return "暂无采样。请连接 CarPlay 投屏，等待约 2 秒后重新打开。主控 CPU 数据需要 Asuka 2.8。"
        }
        let age = max(0, Int(ProcessInfo.processInfo.systemUptime-time))
        let pages = ["主页","投屏页","雷达","信息","设置","菜单"]
        var lines = ["\(age) 秒前的快照 · 最近 \(b[14]) 次采样"]
        if let (d, received) = detail, ProcessInfo.processInfo.systemUptime - received < 3 {
            let seconds = Double(Self.littleWord(d, 30)) / 1000
            let input = String(format: "%.1f", Double(d[20]) / seconds)
            let output = String(format: "%.1f", Double(d[21]) / seconds)
            lines.append("投屏取帧 \(input) · 提交 \(output) FPS")
            lines.append("冲突 \(d[22]) · 黑带暂缓 \(d[23]) · 重复 \(d[24]) · 显存不足 \(d[25])")
            lines.append("峰值耗时　复制 \(Self.littleWord(d, 26)) ms · 界面 \(Self.littleWord(d, 28)) ms")
        }
        func word(_ i: Int) -> Int { Int(b[i])*256 + Int(b[i+1]) }
        for i in 0..<Int(b[14]) {
            let j = 16 + ((Int(b[13])+15-i)%16)*16
            let dt = Double(word(j+4))/1000
            func fps(_ n: UInt8) -> String { String(format:"%.1f",Double(n)/dt) }
            let cpu = b[j+15] == 0 ? "—" : "\(Int(b[j+15])-1)%"
            if i == 0 {
                lines.append("壁纸目标 \(b[j+14]) FPS · 界面循环 \(Int(Double(word(j+6))/dt)) 次/秒")
                lines.append("页面 · 主页更新/投屏提交 FPS · CPU · 界面 · 间隔")
            }
            lines.append("\(pages[Int(b[j+13])])  \(fps(b[j+8]))/\(fps(b[j+9]))  \(cpu)  \(b[j+12])%  \(word(j+10))ms")
        }
        lines.append("投屏取帧按仪表读取计数，提交不代表物理屏刷新。主页目标与投屏设置独立。按结束页从新到旧。CPU 按主控非空闲时间估算，— 表示不可用。界面耗时含等待，间隔取最大值。")
        return lines.joined(separator:"\n")
    }
}
