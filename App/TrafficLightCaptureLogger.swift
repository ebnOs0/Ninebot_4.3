import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// Automatically captures raw `692×474` CarPlay JPEG frames + structured JSONL diagnostics whenever
/// `CarPlayTrafficLightDetector` sees ANY suspected traffic-light candidate on real rides.
///
/// Saved under `Documents/TrafficLightLogs/` (visible directly in iOS Files app → 我的 iPhone → Ninebot_4.3 → TrafficLightLogs,
/// and shareable in 1 tap from the in-app Log Viewer) with a rolling cap of 150 frames (~7–10 MB max).
final class TrafficLightCaptureLogger {
    static let shared = TrafficLightCaptureLogger()

    struct BlobRecord: Codable {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
        let color: String
        let score: Int
        let hasGlyph: Bool
    }

    struct CaptureRecord: Codable {
        let id: String
        let isoTime: String
        let mode: String
        let speedKmh: Double
        let decision: String
        let ocrTexts: [String]
        let blobs: [BlobRecord]
        let jpegFile: String
    }

    private let queue = DispatchQueue(label: "Ninebot_4.3.tlLogger", qos: .background)
    private let lock = NSLock()
    private let maxFiles = 150
    private var lastAutoCaptureAt: TimeInterval = 0
    /// Software renderer ensures automatic ride-time JPEG captures never fail when the iPhone screen is locked.
    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private let fileFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return f
    }()

    var rootDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return docs.appendingPathComponent("TrafficLightLogs", isDirectory: true)
    }

    var framesDirectory: URL {
        rootDirectory.appendingPathComponent("frames", isDirectory: true)
    }

    var jsonlURL: URL {
        rootDirectory.appendingPathComponent("captures.jsonl")
    }

    /// Returns current saved frame count and approximate total bytes for UI badges.
    func stats() -> (count: Int, totalBytes: Int64) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: framesDirectory, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles) else {
            return (0, 0)
        }
        var total: Int64 = 0
        var jpgCount = 0
        for url in items where url.pathExtension.lowercased() == "jpg" {
            jpgCount += 1
            if let sz = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(sz)
            }
        }
        return (jpgCount, total)
    }

    /// Lists newest-first saved capture records for in-app browsing & quick export.
    func loadRecentRecords(limit: Int = 60) -> [CaptureRecord] {
        guard let data = try? Data(contentsOf: jsonlURL),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        let lines = text.split(separator: "\n").suffix(limit).reversed()
        return lines.compactMap { line in
            line.data(using: .utf8).flatMap { try? decoder.decode(CaptureRecord.self, from: $0) }
        }
    }

    /// Records a suspected traffic-light frame automatically (throttled to <= 1 frame per 2.5 s) or manually.
    func captureIfNeeded(pixelBuffer: CVPixelBuffer,
                         mode: ProjectionDisplayMode,
                         decision: String,
                         ocrTexts: [String],
                         blobs: [BlobRecord],
                         manual: Bool = false,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard manual || ProjectionDisplayConfigStore.shared.current.trafficLightCaptureLogEnabled else { return }

        if !manual {
            let allowed: Bool = lock.withLock {
                guard (now - lastAutoCaptureAt) >= 2.5 else { return false }
                lastAutoCaptureAt = now
                return true
            }
            guard allowed else { return }
        }

        let speed = NinebotTelemetryStore.shared.current.speedKmh
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent

        queue.async { [weak self] in
            guard let self else { return }
            self.writeCapture(ciImage: ciImage, extent: extent, mode: mode, speedKmh: speed,
                              decision: decision, ocrTexts: ocrTexts, blobs: blobs)
        }
    }

    func clearAll() {
        queue.sync {
            let fm = FileManager.default
            try? fm.removeItem(at: rootDirectory)
        }
    }

    /// Exports all captured JPEGs + `captures.jsonl` into a single shareable folder / file list for AirDrop or Files.
    func exportShareItems() -> [URL] {
        let fm = FileManager.default
        var items: [URL] = []
        if fm.fileExists(atPath: jsonlURL.path) {
            items.append(jsonlURL)
        }
        if let files = try? fm.contentsOfDirectory(at: framesDirectory, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles) {
            let sorted = files
                .filter { $0.pathExtension.lowercased() == "jpg" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            items.append(contentsOf: sorted.prefix(40))
        }
        return items
    }

    private func writeCapture(ciImage: CIImage,
                              extent: CGRect,
                              mode: ProjectionDisplayMode,
                              speedKmh: Double,
                              decision: String,
                              ocrTexts: [String],
                              blobs: [BlobRecord]) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: framesDirectory, withIntermediateDirectories: true)
            let stamp = fileFormatter.string(from: Date())
            let safeTag = decision
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: " ", with: "_")
                .prefix(24)
            let fileName = "tl_\(stamp)_\(safeTag).jpg"
            let fileURL = framesDirectory.appendingPathComponent(fileName)

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let jpeg = ciContext.jpegRepresentation(
                of: ciImage.cropped(to: extent),
                colorSpace: colorSpace,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.78]
            ) else { return }
            try jpeg.write(to: fileURL, options: .atomic)

            let record = CaptureRecord(
                id: stamp,
                isoTime: isoFormatter.string(from: Date()),
                mode: mode.rawValue,
                speedKmh: (speedKmh * 10).rounded() / 10,
                decision: decision,
                ocrTexts: ocrTexts,
                blobs: blobs,
                jpegFile: "frames/\(fileName)"
            )
            if let encoded = try? JSONEncoder().encode(record),
               var line = String(data: encoded, encoding: .utf8) {
                line.append("\n")
                if let lineData = line.data(using: .utf8) {
                    if fm.fileExists(atPath: jsonlURL.path),
                       let handle = try? FileHandle(forWritingTo: jsonlURL) {
                        defer { try? handle.close() }
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: lineData)
                    } else {
                        try? lineData.write(to: jsonlURL, options: .atomic)
                    }
                }
            }
            pruneOldFramesIfNeeded()
        } catch {
            // Non-fatal background logging failure.
        }
    }

    private func pruneOldFramesIfNeeded() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: framesDirectory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return }
        let jpgs = files.filter { $0.pathExtension.lowercased() == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if jpgs.count > maxFiles {
            for old in jpgs.prefix(jpgs.count - maxFiles) {
                try? fm.removeItem(at: old)
            }
        }
    }
}

#if canImport(UIKit)
/// Clean in-app browser & 1-tap exporter for automatically captured suspected traffic-light CarPlay frames.
final class TrafficLightLogViewController: UITableViewController {
    private var records: [TrafficLightCaptureLogger.CaptureRecord] = []

    init() {
        super.init(style: .insetGrouped)
        title = "红绿灯抓拍日志"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        tableView.backgroundColor = .black
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.up"),
            style: .plain,
            target: self,
            action: #selector(exportLogs)
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadData()
    }

    private func reloadData() {
        records = TrafficLightCaptureLogger.shared.loadRecentRecords(limit: 80)
        tableView.reloadData()
    }

    @objc private func exportLogs() {
        let items = TrafficLightCaptureLogger.shared.exportShareItems()
        guard !items.isEmpty else {
            let a = UIAlertController(title: "暂无抓拍样本", message: "骑行开启 CarPlay 导航遇到疑似红绿灯时会自动保存画面到「文件 App → 我的 iPhone → Ninebot_4.3 → TrafficLightLogs」。", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "好", style: .default))
            present(a, animated: true)
            return
        }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        present(vc, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "自动抓拍控制" : "最近抓拍样本（最新在前，共 \(records.count) 条）"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            let st = TrafficLightCaptureLogger.shared.stats()
            let mb = String(format: "%.1f MB", Double(st.totalBytes) / (1024 * 1024))
            return "当前已存 \(st.count) 帧（\(mb)，上限自动滚动保留 150 帧）。也可以直接打开系统「文件」App → 我的 iPhone → Ninebot_4.3 → TrafficLightLogs 整包导出发给电脑分析。"
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 3 : max(1, records.count)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.backgroundColor = UIColor(white: 0.11, alpha: 1)
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "骑行自动抓拍疑似红绿灯画面"
                cell.selectionStyle = .none
                let sw = UISwitch()
                sw.isOn = ProjectionDisplayConfigStore.shared.current.trafficLightCaptureLogEnabled
                sw.addAction(UIAction { _ in
                    ProjectionDisplayConfigStore.shared.update { $0.trafficLightCaptureLogEnabled = sw.isOn }
                }, for: .valueChanged)
                cell.accessoryView = sw
            case 1:
                cell.textLabel?.text = "一键分享 / 导出抓拍日志与图片"
                cell.textLabel?.textColor = .systemBlue
                cell.accessoryType = .disclosureIndicator
            default:
                cell.textLabel?.text = "清空所有抓拍样本"
                cell.textLabel?.textColor = .systemRed
            }
            return cell
        }

        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = UIColor(white: 0.11, alpha: 1)
        if records.isEmpty {
            cell.textLabel?.text = "暂无抓拍记录"
            cell.detailTextLabel?.text = "开启 CarPlay 导航骑行遇到红绿灯后将自动入库"
            cell.textLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell
        }

        let rec = records[indexPath.row]
        let ocr = rec.ocrTexts.isEmpty ? "无文字" : rec.ocrTexts.joined(separator: " / ")
        cell.textLabel?.text = "\(rec.decision) · \(Int(rec.speedKmh)) km/h"
        cell.detailTextLabel?.text = "\(rec.id) · 色块 \(rec.blobs.count) · OCR: \(ocr)"
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            if indexPath.row == 1 {
                exportLogs()
            } else if indexPath.row == 2 {
                let a = UIAlertController(title: "清空抓拍日志？", message: "将删除本地所有已保存的红绿灯抓拍图片和记录。", preferredStyle: .alert)
                a.addAction(UIAlertAction(title: "取消", style: .cancel))
                a.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
                    TrafficLightCaptureLogger.shared.clearAll()
                    self?.reloadData()
                })
                present(a, animated: true)
            }
            return
        }
        guard indexPath.row < records.count else { return }
        let rec = records[indexPath.row]
        let url = TrafficLightCaptureLogger.shared.rootDirectory.appendingPathComponent(rec.jpegFile)
        guard let img = UIImage(contentsOfFile: url.path) else { return }
        let preview = UIViewController()
        preview.title = rec.decision
        preview.view.backgroundColor = .black
        let iv = UIImageView(image: img)
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        let lbl = UILabel()
        lbl.text = "时间：\(rec.isoTime)\n模式：\(rec.mode) · 车速：\(rec.speedKmh) km/h\nOCR：\(rec.ocrTexts.joined(separator: ", "))\n色块数：\(rec.blobs.count)"
        lbl.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        lbl.textColor = .lightGray
        lbl.numberOfLines = 0
        lbl.translatesAutoresizingMaskIntoConstraints = false
        preview.view.addSubview(iv)
        preview.view.addSubview(lbl)
        NSLayoutConstraint.activate([
            iv.topAnchor.constraint(equalTo: preview.view.safeAreaLayoutGuide.topAnchor, constant: 12),
            iv.leadingAnchor.constraint(equalTo: preview.view.leadingAnchor, constant: 12),
            iv.trailingAnchor.constraint(equalTo: preview.view.trailingAnchor, constant: -12),
            iv.heightAnchor.constraint(equalTo: iv.widthAnchor, multiplier: 474.0 / 692.0),
            lbl.topAnchor.constraint(equalTo: iv.bottomAnchor, constant: 14),
            lbl.leadingAnchor.constraint(equalTo: preview.view.leadingAnchor, constant: 16),
            lbl.trailingAnchor.constraint(equalTo: preview.view.trailingAnchor, constant: -16)
        ])
        preview.navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.up"),
            style: .plain,
            target: nil,
            action: nil
        )
        preview.navigationItem.rightBarButtonItem?.primaryAction = UIAction { [weak preview] _ in
            let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            preview?.present(share, animated: true)
        }
        navigationController?.pushViewController(preview, animated: true)
    }
}
#endif
