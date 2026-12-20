import Foundation
import UIKit

/// One explicit, short-lived request. Never automatically interrupt a later ride.
final class HomeRateSync {
    static let shared = HomeRateSync()
    static let changed = Notification.Name("AsukaHomeRateChanged")
    enum Target: UInt8 {
        case wallpaper = 1, ring = 2
        var options: [Int] { self == .ring ? [16,20,24,30] : [12,16,20,24,30,60] }
        var prefix: UInt32 { self == .ring ? 0x52330000 : 0x4e330000 }
    }
    struct Request {
        let id = UUID()
        let target: Target
        let fps: Int
        let nonce: UInt8
        let image: Data
        let expiry: Double
    }
    private let lock = NSLock()
    private var pending: Request?
    private var status: [Target:String] = [:]
    private var started = false
    func label(_ target: Target) -> String {
        lock.withLock { status[target] ?? (target == .ring ? "默认 30 FPS" : "默认 16 FPS") }
    }
    private func notify() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }
    @MainActor func select(_ fps: Int, target: Target = .wallpaper) {
        guard target.options.contains(fps) else { return }
        let nonce = UInt8.random(in: 1...255)
        let word = target.prefix | (UInt32(fps) << 8) | UInt32(nonce)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        fmt.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: CGSize(width:480,height:272),format:fmt).jpegData(withCompressionQuality: 0.9) { ctx in
            UIColor(white:0.09,alpha:1).setFill()
            ctx.fill(CGRect(x:0,y:0,width:480,height:272))
            let name = target == .ring ? "星环局部刷新" : "动态壁纸"
            let text = "\(name)   \(fps) FPS" as NSString
            let style: [NSAttributedString.Key:Any] = [.font:UIFont.systemFont(ofSize:24,weight:.semibold),.foregroundColor:UIColor.white]
            text.draw(at:CGPoint(x:(480-text.size(withAttributes:style).width)/2,y:85),withAttributes:style)
            UIColor(white:0.9,alpha:1).setFill()
            for i in 0..<32 where (word >> (31-i)) & 1 != 0 {
                ctx.fill(CGRect(x:i*15,y:184,width:15,height:80))
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let req = Request(target:target,fps:fps,nonce:nonce,image:image,expiry:now+90)
        lock.withLock {
            if let old = pending { status[old.target] = "已取消" }
            pending = req
            started = false
            status[target] = "\(fps) · 待同步"
        }
        notify()
        DispatchQueue.main.asyncAfter(deadline:.now()+90) { self.fail(req) }
    }
    func take(at now: Double) -> Request? {
        lock.withLock {
            guard !started, let r = pending, now < r.expiry else { return nil }
            started = true
            return r
        }
    }
    func current(_ r: Request) -> Bool { lock.withLock { pending?.id == r.id } }
    func finish(_ r: Request, confirmed: Bool) {
        lock.withLock {
            guard pending?.id == r.id else { return }
            pending = nil
            status[r.target] = confirmed ? "\(r.fps) FPS · 已确认" : "\(r.fps) · 未确认"
        }
        notify()
    }
    func fail(_ r: Request) { finish(r,confirmed:false) }
}
