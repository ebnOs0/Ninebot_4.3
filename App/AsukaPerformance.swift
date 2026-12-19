import Foundation

/// One fixed-size RTCP snapshot. No persistence, no control or heartbeat effects.
final class AsukaPerformance: @unchecked Sendable {
    static let shared = AsukaPerformance()
    private let lock = NSLock()
    private var latest: (Data, Double)?

    func reset() { lock.withLock { latest = nil } }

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
                  [12,16,20,24,30].contains(Int(b[j+14])), b[j+15] <= (b[12] == 2 ? 101 : 0) else { return false }
        }
        return true
    }

    private static func stamp(_ b: Data) -> UInt32 {
        let p = 16 + ((Int(b[13])+15)%16)*16
        return b[p..<(p+4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    func receive(_ b: Data, at now: Double) {
        guard Self.valid(b) else { return }
        lock.withLock {
            if let (old, time) = latest, now-time < 3,
               Int32(bitPattern: Self.stamp(b) &- Self.stamp(old)) <= 0 { return }
            latest = (b, now)
        }
    }

    func summary() -> String {
        guard let (b, time) = lock.withLock({ latest }) else {
            return "暂无采样。请连接 CarPlay 投屏，等待约 2 秒后重新打开。主控 CPU 数据需要 Asuka 2.8。"
        }
        let age = max(0, Int(ProcessInfo.processInfo.systemUptime-time))
        let pages = ["主页","投屏页","雷达","信息","设置","菜单"]
        var lines = ["\(age) 秒前的快照 · 最近 \(b[14]) 次采样"]
        func word(_ i: Int) -> Int { Int(b[i])*256 + Int(b[i+1]) }
        for i in 0..<Int(b[14]) {
            let j = 16 + ((Int(b[13])+15-i)%16)*16
            let dt = Double(word(j+4))/1000
            func fps(_ n: UInt8) -> String { String(format:"%.1f",Double(n)/dt) }
            let cpu = b[j+15] == 0 ? "—" : "\(Int(b[j+15])-1)%"
            if i == 0 {
                lines.append("壁纸目标 \(b[j+14]) FPS · 界面循环 \(Int(Double(word(j+6))/dt)) 次/秒")
                lines.append("页面 · 主页更新/投屏 FPS · CPU · 界面 · 间隔")
            }
            lines.append("\(pages[Int(b[j+13])])  \(fps(b[j+8]))/\(fps(b[j+9]))  \(cpu)  \(b[j+12])%  \(word(j+10))ms")
        }
        lines.append("主页更新包含星环局部绘制或动态壁纸换帧，非屏幕物理刷新率。按结束页从新到旧。CPU 按主控非空闲时间估算，— 表示不可用。界面耗时含等待，间隔取最大值。")
        return lines.joined(separator:"\n")
    }
}
