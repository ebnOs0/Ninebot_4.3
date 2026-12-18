import Foundation
import CoreGraphics
#if canImport(CoreBluetooth)
import CoreBluetooth
#endif

/// Target model aligned 1:1 with `C:\Users\张铭宇\Desktop\Code\RADAR\include\ld2451.h`.
struct RadarLD2451Target: Equatable {
    /// Continuous bearing in degrees: 0° = straight rear, -90° = left, +90° = right, ±180° = front.
    var angleDeg: Double
    /// Radial distance in meters (0..100 m).
    var distanceM: Double
    /// true = approaching, false = receding.
    var approaching: Bool
    /// Relative radial speed magnitude in km/h.
    var speedKmh: Double
    /// Signal-to-noise ratio (0..255).
    var snr: UInt8
    /// Optional tracker ID.
    var trackID: UInt8 = 0
}

/// Optional 360° LiDAR contour aligned with `STL-50B2` 1° sector bins (mm, 0 = no return).
struct RadarLidarScan360: Equatable {
    var distancesMm: [UInt16] = Array(repeating: 0, count: 360)
    var updatedAt: TimeInterval = 0
}

/// Unified radar telemetry snapshot consumed by both the 360° stepless edge overlay and fullscreen radar page.
struct RadarSnapshot: Equatable {
    var connected: Bool = false
    var isSimulated: Bool = false
    var alarm: Bool = false
    var targets: [RadarLD2451Target] = []
    var lidar: RadarLidarScan360? = nil
    var updatedAt: TimeInterval = 0

    func isFresh(at now: TimeInterval = ProcessInfo.processInfo.systemUptime, maxAge: TimeInterval = 1.5) -> Bool {
        updatedAt > 0 && (now - updatedAt) <= maxAge
    }

    /// Active approaching targets sorted nearest-first for priority rendering.
    var approachingTargets: [RadarLD2451Target] {
        targets.filter { $0.approaching && $0.distanceM > 0 && $0.distanceM <= 45 }
            .sorted { $0.distanceM < $1.distanceM }
    }
}

/// Standardized data source protocol for ESP32-C3 SuperMini radar links (BLE GATT or future Wi-Fi/Mock).
protocol RadarDataSource: AnyObject {
    var sourceName: String { get }
    func start(onUpdate: @escaping (RadarSnapshot) -> Void)
    func stop()
}

/// Thread-safe shared store for live/simulated radar state.
final class RadarStore {
    static let shared = RadarStore()

    private let lock = NSLock()
    private var snapshot = RadarSnapshot()
    private var activeSource: RadarDataSource?
    private var listeners: [UUID: (RadarSnapshot) -> Void] = [:]

    var current: RadarSnapshot {
        lock.withLock { snapshot }
    }

    var isSourceAttached: Bool {
        lock.withLock { activeSource != nil }
    }

    func attach(source: RadarDataSource) {
        let prev = lock.withLock { () -> RadarDataSource? in
            let old = activeSource
            activeSource = source
            return old
        }
        prev?.stop()
        source.start { [weak self] next in
            self?.publish(next)
        }
    }

    func detach() {
        let prev = lock.withLock { () -> RadarDataSource? in
            let old = activeSource
            activeSource = nil
            snapshot = RadarSnapshot()
            return old
        }
        prev?.stop()
        publish(RadarSnapshot())
    }

    func publish(_ next: RadarSnapshot) {
        let handlers: [(RadarSnapshot) -> Void] = lock.withLock {
            snapshot = next
            return Array(listeners.values)
        }
        for h in handlers { h(next) }
    }

    @discardableResult
    func addListener(_ handler: @escaping (RadarSnapshot) -> Void) -> UUID {
        let id = UUID()
        let snap: RadarSnapshot = lock.withLock {
            listeners[id] = handler
            return snapshot
        }
        handler(snap)
        return id
    }

    func removeListener(_ id: UUID) {
        lock.withLock { _ = listeners.removeValue(forKey: id) }
    }
}

/// Wire parser for ESP32-C3 SuperMini BLE radar payloads (aligned with `RADAR/include/ld2451.h` & `radio_protocol.h`).
enum C3RadarPacketParser {
    /// Decodes a raw LD2451 report payload: `[count:1][alarm:1][5B per target: angle+128, distM, dir, speedKmh, snr]`.
    static func decodeLD2451Payload(_ data: Data, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> RadarSnapshot? {
        let bytes = [UInt8](data)
        if bytes.isEmpty {
            return RadarSnapshot(connected: true, isSimulated: false, alarm: false, targets: [], lidar: nil, updatedAt: now)
        }
        guard bytes.count >= 2 else { return nil }
        let count = Int(bytes[0])
        let alarm = bytes[1] != 0
        guard bytes[1] <= 1, bytes.count == 2 + 5 * count else { return nil }
        var targets: [RadarLD2451Target] = []
        targets.reserveCapacity(count)
        for i in 0..<count {
            let base = 2 + 5 * i
            let dist = bytes[base + 1]
            let dir = bytes[base + 2]
            let spd = bytes[base + 3]
            guard dist <= 100, dir <= 1, spd <= 120 else { return nil }
            let angle = Double(Int(bytes[base]) - 128)
            targets.append(RadarLD2451Target(
                angleDeg: angle,
                distanceM: Double(dist),
                approaching: dir == 1,
                speedKmh: Double(spd),
                snr: bytes[base + 4],
                trackID: UInt8(i + 1)
            ))
        }
        return RadarSnapshot(connected: true, isSimulated: false, alarm: alarm, targets: targets, lidar: nil, updatedAt: now)
    }
}

#if canImport(CoreBluetooth)
/// Reserved BLE GATT client for future ESP32-C3 SuperMini direct connection (does not occupy投屏 Wi-Fi).
/// Service/characteristic UUIDs follow Nordic UART (NUS) convention or custom `RDR1` UUIDs.
final class C3RadarBLEClient: NSObject, RadarDataSource, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = C3RadarBLEClient()
    static let serviceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let notifyUUID  = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    static let advertisedNamePrefix = "N3-RADAR"

    let sourceName = "ESP32-C3 BLE Radar"
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var onUpdate: ((RadarSnapshot) -> Void)?
    var onLog: ((String) -> Void)?

    func start(onUpdate: @escaping (RadarSnapshot) -> Void) {
        self.onUpdate = onUpdate
        central = CBCentralManager(delegate: self, queue: DispatchQueue(label: "Ninebot_4.3.radar.ble"))
    }

    func stop() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        central?.stopScan()
        peripheral = nil
        central = nil
        onUpdate = nil
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        onLog?("雷达 BLE 开始扫描前缀 \(Self.advertisedNamePrefix)…")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        guard name.uppercased().hasPrefix(Self.advertisedNamePrefix) else { return }
        onLog?("发现 ESP32-C3 雷达：\(name)")
        self.peripheral = peripheral
        peripheral.delegate = self
        central.stopScan()
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        onLog?("ESP32-C3 雷达已连接，正在发现服务…")
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        onLog?("ESP32-C3 雷达已断开，等待重连…")
        onUpdate?(RadarSnapshot(connected: false))
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics([Self.notifyUUID], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for ch in service.characteristics ?? [] where ch.uuid == Self.notifyUUID {
            peripheral.setNotifyValue(true, for: ch)
            onLog?("ESP32-C3 雷达数据通知已订阅")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        if let snapshot = C3RadarPacketParser.decodeLD2451Payload(data) {
            onUpdate?(snapshot)
        }
    }
}
#endif

/// CoreGraphics renderer for BOTH:
/// 1) 360° stepless screen-edge threat ribbon (overlays Wallpaper & CarPlay without blocking center content)
/// 2) Fullscreen deep-slate radar fan view (aligned with `RADAR/docs/fusion-ui.md`, respecting top/right cutouts)
enum RadarOverlayRenderer {
    /// Renders the 360° stepless perimeter-hugging threat ribbon around `activeRect`.
    /// Coordinates use top-left UIKit/screen origin (`CGContext` already flipped to top-left).
    static func drawSteplessEdgeAlerts(in ctx: CGContext, activeRect: CGRect, snapshot: RadarSnapshot, time: Double) {
        let targets = snapshot.approachingTargets
        guard !targets.isEmpty else { return }

        let x0 = activeRect.minX, y0 = activeRect.minY
        let rw = activeRect.width, rh = activeRect.height
        let cx = x0 + rw * 0.5, cy = y0 + rh * 0.5
        let perimeter = 2 * (rw + rh)

        func pointAtS(_ sRaw: CGFloat) -> (x: CGFloat, y: CGFloat, nx: CGFloat, ny: CGFloat) {
            var s = sRaw.truncatingRemainder(dividingBy: perimeter)
            if s < 0 { s += perimeter }
            if s <= rw { return (x0 + s, y0, 0, 1) }
            s -= rw
            if s <= rh { return (x0 + rw, y0 + s, -1, 0) }
            s -= rh
            if s <= rw { return (x0 + rw - s, y0 + rh, 0, -1) }
            s -= rw
            return (x0, y0 + rh - s, 1, 0)
        }

        ctx.saveGState()
        ctx.clip(to: activeRect)

        for target in targets.prefix(3) {
            // Expand LD2451 narrow rear FOV (±15°) across the full bottom edge & left/right corners
            // so rear-left (-15°) glows at bottom-left corner and rear-right (+15°) glows at bottom-right corner!
            let expandedDeg: Double
            if abs(target.angleDeg) <= 20.0 {
                expandedDeg = max(-75.0, min(75.0, target.angleDeg * 4.0))
            } else {
                expandedDeg = target.angleDeg
            }
            // Map angle: 0° = rear (bottom, +pi/2), -90° = left (pi), +90° = right (0), ±180° = front (-pi/2)
            let canvasAngle = CGFloat.pi / 2 - CGFloat(expandedDeg * .pi / 180.0)
            let urgency = CGFloat(max(0.0, min(1.0, 1.0 - (target.distanceM - 3.0) / 30.0)))
            let pulse = CGFloat(0.68 + 0.32 * sin(time * (6.0 + Double(urgency) * 10.0)))
            let isHigh = urgency > 0.55
            let r: CGFloat = 1.0
            let g: CGFloat = isHigh ? (36.0 / 255.0) : (168.0 / 255.0)
            let b: CGFloat = isHigh ? (72.0 / 255.0) : (24.0 / 255.0)

            let dirX = cos(canvasAngle), dirY = sin(canvasAngle)
            let txEdge = abs(dirX) > 1e-5 ? (rw * 0.5) / abs(dirX) : 1e9
            let tyEdge = abs(dirY) > 1e-5 ? (rh * 0.5) / abs(dirY) : 1e9
            let tHit = min(txEdge, tyEdge)
            let hitX = cx + dirX * tHit
            let hitY = cy + dirY * tHit

            let s0: CGFloat
            if txEdge < tyEdge {
                s0 = dirX > 0 ? (rw + (hitY - y0)) : (2 * rw + rh + (y0 + rh - hitY))
            } else {
                s0 = dirY < 0 ? (hitX - x0) : (rw + rh + (x0 + rw - hitX))
            }

            // 1) Inward ambient edge bloom at exact border point
            let bloomR = 52 + urgency * 46
            let colors = [
                CGColor(red: r, green: g, blue: b, alpha: (0.45 + urgency * 0.40) * pulse),
                CGColor(red: r, green: g, blue: b, alpha: (0.16 + urgency * 0.16) * pulse),
                CGColor(red: r, green: g, blue: b, alpha: 0)
            ] as CFArray
            let locs: [CGFloat] = [0, 0.5, 1]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
                ctx.drawRadialGradient(grad, startCenter: CGPoint(x: hitX, y: hitY), startRadius: 2,
                                       endCenter: CGPoint(x: hitX, y: hitY), endRadius: bloomR, options: [])
            }

            // 2) Corner-wrapping stepless perimeter neon ribbon
            let halfSpanPx = 56 + urgency * 54
            let segs = 28
            let maxThick = 5 + urgency * 5.5
            ctx.setLineCap(.round)
            for i in 0..<segs {
                let u0 = (CGFloat(i) / CGFloat(segs)) * 2 - 1
                let u1 = (CGFloat(i + 1) / CGFloat(segs)) * 2 - 1
                let p0 = pointAtS(s0 + u0 * halfSpanPx)
                let p1 = pointAtS(s0 + u1 * halfSpanPx)
                let midU = (u0 + u1) * 0.5
                let taper = max(0.05, cos(midU * .pi * 0.5))
                let thick = maxThick * taper

                ctx.setStrokeColor(CGColor(red: r, green: g, blue: b, alpha: taper * (0.72 + 0.28 * pulse)))
                ctx.setLineWidth(thick)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: p0.x + p0.nx * (thick * 0.5), y: p0.y + p0.ny * (thick * 0.5)))
                ctx.addLine(to: CGPoint(x: p1.x + p1.nx * (thick * 0.5), y: p1.y + p1.ny * (thick * 0.5)))
                ctx.strokePath()

                if abs(midU) < 0.28 {
                    let coreTaper = cos((midU / 0.28) * .pi * 0.5)
                    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: coreTaper * 0.85 * pulse))
                    ctx.setLineWidth(2.2 * coreTaper)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: p0.x + p0.nx * 1.5, y: p0.y + p0.ny * 1.5))
                    ctx.addLine(to: CGPoint(x: p1.x + p1.nx * 1.5, y: p1.y + p1.ny * 1.5))
                    ctx.strokePath()
                }
            }
        }
        ctx.restoreGState()
    }
}
