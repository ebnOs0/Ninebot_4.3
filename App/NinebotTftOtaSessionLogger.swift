import Foundation
import UIKit

/// Crash-safe, immediately-flushed persistent session logger for Ninebot N3 4.3" TFT Wi-Fi OTA.
/// Writes structured non-secret diagnostics into `Documents/TFTFirmware/ota-logs/ota-YYYYMMDD-HHmmss.log`
/// so every preflight check, frame stage, RTT, resend burst, error, or cancellation survives crashes
/// and can be inspected in-app or exported via iOS Share Sheet (`UIActivityViewController`).
///
/// Hard privacy invariant: NEVER log raw BLE/Wi-Fi credentials, keys, or private radio frames.
final class NinebotTftOtaSessionLogger {
    static let shared = NinebotTftOtaSessionLogger()

    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var currentFileURL: URL?
    private var recentLines: [String] = []
    private let maxMemoryLines = 600

    private let fileNameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    private init() {}

    var logsDirectoryURL: URL {
        let dir = NinebotTftFirmwareVault.shared.directoryURL.appendingPathComponent("ota-logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var activeLogURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return currentFileURL
    }

    /// Starts a new timestamped `.log` file on disk (keeping the last 25 log files to preserve history safely).
    @discardableResult
    func beginSession(title: String, metadata: [(String, String)]) -> URL? {
        lock.lock()
        closeLocked()
        let dir = logsDirectoryURL
        let fileURL = dir.appendingPathComponent("ota-\(fileNameFormatter.string(from: Date())).log")
        FileManager.default.createFile(
            atPath: fileURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        fileHandle = try? FileHandle(forWritingTo: fileURL)
        currentFileURL = fileURL
        recentLines.removeAll(keepingCapacity: true)
        lock.unlock()

        pruneOldLogsIfNeeded(keep: 25)

        log("SESSION", "================================================================")
        log("SESSION", "Ninebot_4.3 N3 4.3\" TFT OTA Session: \(title)")
        for (k, v) in metadata {
            log("ENV", "\(k) = \(v)")
        }
        log("SESSION", "Log file = \(fileURL.lastPathComponent)")
        log("SESSION", "================================================================")
        return fileURL
    }

    /// Ensures a log file is open (reusing current session or opening a diagnostics session) and appends one flushed line.
    func log(_ category: String, _ message: String) {
        let stamp = timestampFormatter.string(from: Date())
        let line = "[\(stamp)] [\(category)] \(message)"
        lock.lock()
        if fileHandle == nil {
            let dir = logsDirectoryURL
            let fileURL = dir.appendingPathComponent("ota-\(fileNameFormatter.string(from: Date())).log")
            FileManager.default.createFile(
                atPath: fileURL.path,
                contents: nil,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
            fileHandle = try? FileHandle(forWritingTo: fileURL)
            currentFileURL = fileURL
        }
        if let fh = fileHandle, let data = (line + "\n").data(using: .utf8) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.synchronize()
        }
        recentLines.append(line)
        if recentLines.count > maxMemoryLines {
            recentLines.removeFirst(recentLines.count - maxMemoryLines)
        }
        lock.unlock()
    }

    func endSession(outcome: String) {
        log("RESULT", outcome)
        log("SESSION", "================================================================")
        lock.lock()
        try? fileHandle?.synchronize()
        lock.unlock()
    }

    func snapshotLines() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recentLines
    }

    func fullActiveLogText() -> String {
        lock.lock()
        let url = currentFileURL
        let mem = recentLines.joined(separator: "\n")
        lock.unlock()
        if let url, let disk = try? String(contentsOf: url, encoding: .utf8), !disk.isEmpty {
            return disk
        }
        return mem
    }

    func listSavedLogFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: logsDirectoryURL,
            includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.pathExtension == "log" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func closeLocked() {
        try? fileHandle?.synchronize()
        try? fileHandle?.close()
        fileHandle = nil
    }

    private func pruneOldLogsIfNeeded(keep: Int) {
        let files = listSavedLogFiles()
        guard files.count > keep else { return }
        for old in files.dropFirst(keep) {
            try? FileManager.default.removeItem(at: old)
        }
    }
}

/// Full-screen monospace log viewer & exporter for saved TFT OTA logs.
@MainActor
final class NinebotTftOtaLogViewController: UIViewController {
    private let logURL: URL?
    private let fallbackText: String
    private let textView = UITextView()

    init(logURL: URL?, fallbackText: String, title: String = "TFT 刷写详细日志") {
        self.logURL = logURL
        self.fallbackText = fallbackText
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.backgroundColor = UIColor(white: 0.07, alpha: 1)
        textView.textColor = UIColor(red: 0.85, green: 0.95, blue: 0.88, alpha: 1)
        textView.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 16, right: 10)
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(shareLog)),
            UIBarButtonItem(title: "复制", style: .plain, target: self, action: #selector(copyLog)),
        ]

        reloadText()
    }

    private func reloadText() {
        if let logURL, let disk = try? String(contentsOf: logURL, encoding: .utf8), !disk.isEmpty {
            textView.text = disk
        } else {
            textView.text = fallbackText.isEmpty ? "（当前尚无日志记录）" : fallbackText
        }
        let len = (textView.text as NSString).length
        if len > 0 {
            textView.scrollRangeToVisible(NSRange(location: max(0, len - 1), length: 1))
        }
    }

    @objc private func copyLog() {
        UIPasteboard.general.string = textView.text ?? ""
        let a = UIAlertController(title: "已复制全部日志", message: "共 \((textView.text ?? "").count) 字符，可直接粘贴发送用于核对。", preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default))
        present(a, animated: true)
    }

    @objc private func shareLog() {
        let items: [Any]
        if let logURL, FileManager.default.fileExists(atPath: logURL.path) {
            items = [logURL]
        } else {
            items = [textView.text ?? ""]
        }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.barButtonItem = navigationItem.rightBarButtonItems?.first
        }
        present(vc, animated: true)
    }
}
