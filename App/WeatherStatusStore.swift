import Foundation
import CoreLocation
import CoreVideo
import CoreGraphics
#if canImport(UIKit)
import UIKit
#endif

/// Lightweight, battery-friendly weather snapshot displayed in the Ninebot N3 top status bar
/// middle-right free area (between native left icons and right battery/range block).
struct WeatherSnapshot: Equatable {
    var symbol: String = "☀"
    var temperatureC: Double = 22.0
    var conditionText: String = "晴"
    var windText: String = "微风"
    var isLoaded: Bool = false
    var updatedAt: TimeInterval = 0

    var compactDisplay: String {
        "\(Int(temperatureC.rounded()))°C · \(conditionText) · \(windText)"
    }
}

/// Fetches real-time local weather via Open-Meteo (zero API key, ~250B JSON) using one-shot
/// coarse `CLLocationManager` updates every 15 minutes and caches the latest result locally.
final class WeatherStatusStore: NSObject, CLLocationManagerDelegate {
    static let shared = WeatherStatusStore()

    private let lock = NSLock()
    private var snapshot = WeatherSnapshot()
    private var locationManager: CLLocationManager?
    private var lastFetchAttempt: TimeInterval = 0
    private var started = false

    private enum Keys {
        static let symbol = "nb.weather.symbol"
        static let temp = "nb.weather.temp"
        static let cond = "nb.weather.cond"
        static let wind = "nb.weather.wind"
    }

    override init() {
        super.init()
        let d = UserDefaults.standard
        if let sym = d.string(forKey: Keys.symbol),
           let cond = d.string(forKey: Keys.cond),
           let wind = d.string(forKey: Keys.wind),
           d.object(forKey: Keys.temp) != nil {
            snapshot = WeatherSnapshot(
                symbol: sym,
                temperatureC: d.double(forKey: Keys.temp),
                conditionText: cond,
                windText: wind,
                isLoaded: true,
                updatedAt: 0
            )
        }
    }

    var current: WeatherSnapshot {
        lock.withLock { snapshot }
    }

    func startIfNeeded() {
        let shouldStart: Bool = lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            if started && (now - lastFetchAttempt) < 900 { return false }
            started = true
            lastFetchAttempt = now
            return true
        }
        guard shouldStart else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.locationManager == nil {
                let lm = CLLocationManager()
                lm.delegate = self
                lm.desiredAccuracy = kCLLocationAccuracyKilometer
                self.locationManager = lm
            }
            guard let lm = self.locationManager else { return }
            let status = lm.authorizationStatus
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                lm.requestLocation()
            } else if status == .notDetermined {
                lm.requestWhenInUseAuthorization()
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        fetchWeather(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Silently keep cached weather on transient location errors.
    }

    private func fetchWeather(lat: Double, lon: Double) {
        let urlStr = String(
            format: "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,weather_code,wind_speed_10m&timezone=auto",
            lat, lon
        )
        guard let url = URL(string: urlStr) else { return }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cur = json["current"] as? [String: Any],
                  let temp = cur["temperature_2m"] as? Double else { return }
            let code = (cur["weather_code"] as? Int) ?? 0
            let windKmh = (cur["wind_speed_10m"] as? Double) ?? 5.0
            let (sym, cond) = Self.describeWMO(code)
            let wind = Self.describeWind(windKmh)
            let next = WeatherSnapshot(
                symbol: sym,
                temperatureC: temp,
                conditionText: cond,
                windText: wind,
                isLoaded: true,
                updatedAt: ProcessInfo.processInfo.systemUptime
            )
            self.lock.withLock { self.snapshot = next }
            let d = UserDefaults.standard
            d.set(sym, forKey: Keys.symbol)
            d.set(temp, forKey: Keys.temp)
            d.set(cond, forKey: Keys.cond)
            d.set(wind, forKey: Keys.wind)
        }.resume()
    }

    private static func describeWMO(_ code: Int) -> (String, String) {
        switch code {
        case 0: return ("☀", "晴")
        case 1, 2: return ("⛅", "多云")
        case 3: return ("☁", "阴")
        case 45, 48: return ("🌫", "雾")
        case 51...57: return ("🌦", "毛毛雨")
        case 61...67: return ("🌧", "雨")
        case 71...77, 85, 86: return ("❄", "雪")
        case 80...82: return ("🌦", "阵雨")
        case 95...99: return ("⛈", "雷雨")
        default: return ("⛅", "多云")
        }
    }

    private static func describeWind(_ kmh: Double) -> String {
        switch kmh {
        case ..<12: return "微风"
        case 12..<20: return "3级风"
        case 20..<29: return "4级风"
        case 29..<39: return "5级风"
        default: return "大风"
        }
    }
}

/// Fast (<0.2ms) top-edge ambient color sampler for CarPlay `CVPixelBuffer` frames,
/// with exponential smoothing so the Ninebot top 35px status bar adapts seamlessly without flicker.
final class AmbientColorSampler {
    private var r: CGFloat = 22.0 / 255.0
    private var g: CGFloat = 34.0 / 255.0
    private var b: CGFloat = 54.0 / 255.0

    #if canImport(UIKit)
    var currentColors: (left: UIColor, right: UIColor) {
        let left = UIColor(red: r, green: g, blue: b, alpha: 0.96)
        let right = UIColor(red: r * 0.68, green: g * 0.68, blue: b * 0.72, alpha: 0.96)
        return (left, right)
    }

    func sampleTopEdge(of pixelBuffer: CVPixelBuffer) -> (left: UIColor, right: UIColor) {
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard fmt == kCVPixelFormatType_32BGRA || fmt == kCVPixelFormatType_32ARGB else {
            return currentColors
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return currentColors }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width >= 16, height >= 16 else { return currentColors }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var sumR: Double = 0, sumG: Double = 0, sumB: Double = 0
        var count = 0
        let sampleRows = [4, 12, min(height - 1, 24)]
        let stepX = max(1, width / 12)
        for row in sampleRows {
            let rowPtr = ptr.advanced(by: row * bytesPerRow)
            var x = stepX
            while x < width - stepX {
                let px = rowPtr.advanced(by: x * 4)
                if fmt == kCVPixelFormatType_32BGRA {
                    sumB += Double(px[0]); sumG += Double(px[1]); sumR += Double(px[2])
                } else {
                    sumR += Double(px[1]); sumG += Double(px[2]); sumB += Double(px[3])
                }
                count += 1
                x += stepX
            }
        }
        guard count > 0 else { return currentColors }
        // Gently darken bright daylight map frames so native Ninebot white/green top-bar icons remain crisp.
        let avgR = (sumR / Double(count)) / 255.0
        let avgG = (sumG / Double(count)) / 255.0
        let avgB = (sumB / Double(count)) / 255.0
        let luma = 0.299 * avgR + 0.587 * avgG + 0.114 * avgB
        let gain = luma > 0.42 ? (0.40 / max(0.01, luma)) : max(0.75, min(1.15, 0.24 / max(0.12, luma)))
        let targetR = CGFloat(min(0.55, max(0.07, avgR * gain)))
        let targetG = CGFloat(min(0.55, max(0.09, avgG * gain)))
        let targetB = CGFloat(min(0.60, max(0.13, avgB * gain)))

        let alpha: CGFloat = 0.16
        r += (targetR - r) * alpha
        g += (targetG - g) * alpha
        b += (targetB - b) * alpha
        return currentColors
    }
    #endif
}
