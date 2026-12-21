import UIKit
import PhotosUI
import UniformTypeIdentifiers

/// UIKit interface for importing cross-platform `.nbtheme` archives (from Windows Studio / Android),
/// creating 480x272 custom wallpaper themes from iOS Photos, and hot-pushing over TCP 16870.
final class CustomThemeViewController: UIViewController, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private var themeName = "未加载主题"
    private var activeRfs: Data?
    private var lastJpeg: Data?
    private var importedArchive: Data?
    private var revision = 0
    private func beginEdit() -> Int {
        revision += 1
        pushButton.isEnabled = false
        exportButton.isEnabled = false
        return revision
    }
    private func finishEdit(_ token: Int) -> Bool {
        guard revision == token else { return false }
        pushButton.isEnabled = activeRfs != nil
        exportButton.isEnabled = true
        return true
    }
    private func editError(_ token: Int, _ message: String) {
        DispatchQueue.main.async {
            guard self.finishEdit(token) else { return }
            self.bootFpsSeg.selectedSegmentIndex = Int(self.bootFps.rawValue)
            self.statusLabel.text = message
        }
    }
    private var bootFrames: [Data] = []
    private var bootFps: CustomThemeEngine.BootAnimFps = .fps15
    private var pickingVideoForBoot = false

    private let previewView = UIImageView()
    private let nameLabel = UILabel()
    private let bootBadgeLabel = UILabel()
    private let statusLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let bootFpsSeg = UISegmentedControl(items: ["15 FPS", "20 FPS", "24 FPS", "30 FPS"])
    private let hostField = UITextField()
    private let pushButton = UIButton(type: .system)
    private let exportButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        title = "自定义主题壁纸"
        view.backgroundColor = .black
        setupUI()
    }

    private func setupUI() {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -32)
        ])

        nameLabel.text = themeName
        nameLabel.font = .boldSystemFont(ofSize: 17)
        nameLabel.textColor = .white

        previewView.backgroundColor = UIColor(white: 0.1, alpha: 1)
        previewView.contentMode = .scaleAspectFill
        previewView.clipsToBounds = true
        previewView.layer.cornerRadius = 12
        previewView.layer.borderWidth = 1
        previewView.layer.borderColor = UIColor(white: 0.25, alpha: 1).cgColor
        previewView.heightAnchor.constraint(equalTo: previewView.widthAnchor, multiplier: 272.0 / 480.0).isActive = true

        statusLabel.text = "支持导入新/旧版 .nbtheme、相册选图及可选开机动画视频（V20+ 生效，总大小上限 2.0 MiB）"
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = UIColor(white: 0.78, alpha: 1)
        statusLabel.numberOfLines = 0

        bootBadgeLabel.text = "开机动画：未附加（使用车机内置 ASUKA 开机动画）"
        bootBadgeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        bootBadgeLabel.textColor = UIColor(red: 0.45, green: 0.85, blue: 1.0, alpha: 1)
        bootBadgeLabel.numberOfLines = 0

        bootFpsSeg.selectedSegmentIndex = 0
        bootFpsSeg.addTarget(self, action: #selector(bootFpsChanged), for: .valueChanged)

        progressBar.progress = 0
        progressBar.isHidden = true

        let rowPick = UIStackView(arrangedSubviews: [
            makeButton("导入 .nbtheme", bg: UIColor(white: 0.16, alpha: 1), action: #selector(pickNbtheme)),
            makeButton("相册选图制作", bg: UIColor(white: 0.16, alpha: 1), action: #selector(pickPhoto))
        ])
        rowPick.axis = .horizontal
        rowPick.distribution = .fillEqually
        rowPick.spacing = 10

        let rowBoot = UIStackView(arrangedSubviews: [
            makeButton("选择开机动画视频", bg: UIColor(red: 0.14, green: 0.22, blue: 0.34, alpha: 1), action: #selector(pickBootVideo)),
            makeButton("清除开机动画", bg: UIColor(white: 0.16, alpha: 1), action: #selector(clearBootAnim))
        ])
        rowBoot.axis = .horizontal
        rowBoot.distribution = .fillEqually
        rowBoot.spacing = 10

        exportButton.setTitle("导出通用 .nbtheme（互通 Windows / Android）", for: .normal)
        exportButton.setTitleColor(.white, for: .normal)
        exportButton.backgroundColor = UIColor(red: 0.12, green: 0.25, blue: 0.36, alpha: 1)
        exportButton.layer.cornerRadius = 10
        exportButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        exportButton.addTarget(self, action: #selector(exportNbtheme), for: .touchUpInside)
        exportButton.isHidden = true

        hostField.text = InstrumentRoute.softAP
        hostField.placeholder = "仪表 IP（默认 192.168.100.1）"
        hostField.borderStyle = .roundedRect
        hostField.keyboardType = .decimalPad

        let rowIP = UIStackView(arrangedSubviews: [
            makeButton("SoftAP (100.1)", bg: UIColor(white: 0.14, alpha: 1), action: #selector(useSoftAP)),
            makeButton("Direct (169.1)", bg: UIColor(white: 0.14, alpha: 1), action: #selector(useDirect))
        ])
        rowIP.axis = .horizontal
        rowIP.distribution = .fillEqually
        rowIP.spacing = 10

        pushButton.setTitle("热推送并永久保存到车机 (TCP 16870)", for: .normal)
        pushButton.setTitleColor(.white, for: .normal)
        pushButton.titleLabel?.font = .boldSystemFont(ofSize: 15)
        pushButton.backgroundColor = UIColor(red: 0.0, green: 0.52, blue: 0.68, alpha: 1)
        pushButton.layer.cornerRadius = 10
        pushButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
        pushButton.isEnabled = false
        pushButton.alpha = 0.5
        pushButton.addTarget(self, action: #selector(pushToDevice), for: .touchUpInside)

        let resetBtn = makeButton("一键恢复车机内置默认主题", bg: UIColor(red: 0.38, green: 0.12, blue: 0.16, alpha: 1), action: #selector(resetDevice))

        [nameLabel, previewView, bootBadgeLabel, statusLabel, progressBar, rowPick, rowBoot, bootFpsSeg, exportButton, hostField, rowIP, pushButton, resetBtn].forEach {
            stack.addArrangedSubview($0)
        }
    }

    private func makeButton(_ title: String, bg: UIColor, action: Selector) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        b.backgroundColor = bg
        b.layer.cornerRadius = 10
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addTarget(self, action: action, for: .touchUpInside)
        return b
    }

    @objc private func useSoftAP() { hostField.text = InstrumentRoute.softAP }
    @objc private func useDirect() { hostField.text = InstrumentRoute.direct }

    @objc private func pickNbtheme() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.item], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let token = beginEdit()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard url.pathExtension.lowercased() == "nbtheme" else {
                    throw CustomThemeEngine.ThemeError.invalidArchive("请选择 .nbtheme 文件。若下载的是 ZIP，请先解压。")
                }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= CustomThemeEngine.maxNbthemeBytes else {
                    throw CustomThemeEngine.ThemeError.invalidSize("主题文件为空或超过 4 MiB")
                }
                let raw = try Data(contentsOf: url)
                let (name, rfs, prev) = try CustomThemeEngine.extractFromNbtheme(raw)
                let bootInfo = CustomThemeEngine.inspectBootAnimation(in: rfs)
                let wpInfo = CustomThemeEngine.inspectWallpaperProfile(in: rfs)
                var existing: [Data] = []
                if bootInfo.frames > 0, let files = try? CustomThemeEngine.romFiles(rfs) {
                    existing = (0..<bootInfo.frames).compactMap { files[String(format:"boot/%03d.jpg",$0)] }
                    if existing.count != bootInfo.frames { existing = [] }
                }
                let originalFrames = existing
                DispatchQueue.main.async {
                    guard self.finishEdit(token) else { return }
                    self.themeName = name
                    self.activeRfs = rfs
                    self.lastJpeg = nil
                    self.importedArchive = raw
                    self.bootFrames = originalFrames
                    self.bootFps = CustomThemeEngine.BootAnimFps.allCases.first { $0.hz == bootInfo.fps } ?? .fps15
                    self.bootFpsSeg.selectedSegmentIndex = Int(self.bootFps.rawValue)
                    self.nameLabel.text = name
                    self.previewView.image = prev.flatMap { UIImage(data: $0) }
                    let veTag = wpInfo.veReuse ? "局部动画 \(wpInfo.fps) FPS · 符合缓存尺寸预算" : (wpInfo.mode >= 2 ? "VE硬解\(wpInfo.fps)FPS/\(wpInfo.frames)帧" : "静态壁纸")
                    if bootInfo.frames > 0 {
                        let sec = Double(bootInfo.frames) / Double(max(1, bootInfo.fps))
                        self.bootBadgeLabel.text = String(format: "开机动画：%d 帧 @ %d FPS（%.1f秒）｜%@", bootInfo.frames, bootInfo.fps, sec, veTag)
                    } else {
                        self.bootBadgeLabel.text = "开机动画：无（旧版 .nbtheme 兼容）｜\(veTag)"
                    }
                    self.statusLabel.text = "已导入 \(name)（\(rfs.count / 1024) KiB / 2048 KiB）"
                    self.pushButton.isEnabled = true
                    self.pushButton.alpha = 1.0
                    self.exportButton.isHidden = false
                }
            } catch { self.editError(token, "导入失败：\(error.localizedDescription)") }
        }
    }

    @objc private func bootFpsChanged() {
        let fps = CustomThemeEngine.BootAnimFps(rawValue: UInt8(bootFpsSeg.selectedSegmentIndex)) ?? .fps15
        if bootFrames.isEmpty {
            if let rfs = activeRfs, CustomThemeEngine.inspectBootAnimation(in: rfs).frames > 0 {
                bootFpsSeg.selectedSegmentIndex = Int(bootFps.rawValue)
                statusLabel.text = "原始开机帧不完整，请重新选择视频"
                return
            }
            revision += 1
            _ = finishEdit(revision)
            bootFps = fps
            return
        }
        rebuild(bootFrames, fps, beginEdit())
    }

    @objc private func clearBootAnim() {
        rebuild([], bootFps, beginEdit())
    }

    private func rebuild(_ frames: [Data], _ fps: CustomThemeEngine.BootAnimFps, _ token: Int) {
        guard token == revision else { return }
        let archive = importedArchive, jpg = lastJpeg
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let rfs: Data
                let updated: Data?
                if let archive {
                    (rfs, updated) = try CustomThemeEngine.editingBoot(archive, frames: frames, fps: fps)
                } else if let jpg {
                    rfs = try CustomThemeEngine.compileStaticWallpaperRfs(jpeg480x272: jpg, bootFrames: frames, bootFps: fps)
                    updated = nil
                } else {
                    throw CustomThemeEngine.ThemeError.invalidArchive("请先导入主题或选择壁纸")
                }
                DispatchQueue.main.async {
                    guard self.finishEdit(token) else { return }
                    self.activeRfs = rfs
                    self.importedArchive = updated
                    self.bootFrames = frames
                    self.bootFps = fps
                    self.bootFpsSeg.selectedSegmentIndex = Int(fps.rawValue)
                    self.bootBadgeLabel.text = frames.isEmpty ? "开机动画：使用内置动画" :
                        String(format:"开机动画：%d 帧 @ %d FPS（%.1f 秒）",frames.count,fps.hz,Double(frames.count)/Double(fps.hz))
                    self.statusLabel.text = "已更新开机动画，主页布局保留（\(rfs.count / 1024) KiB）"
                    self.pushButton.isEnabled = true
                    self.exportButton.isHidden = false
                }
            } catch { self.editError(token, "编辑失败，保留原主题：\(error.localizedDescription)") }
        }
    }

    @objc private func pickBootVideo() {
        guard lastJpeg != nil || importedArchive != nil else {
            statusLabel.text = "请先导入主题或选择相册壁纸"
            return
        }
        pickingVideoForBoot = true
        var cfg = PHPickerConfiguration()
        cfg.filter = .videos
        cfg.selectionLimit = 1
        let picker = PHPickerViewController(configuration: cfg)
        picker.delegate = self
        present(picker, animated: true)
    }

    @objc private func pickPhoto() {
        pickingVideoForBoot = false
        var cfg = PHPickerConfiguration()
        cfg.filter = .images
        cfg.selectionLimit = 1
        let picker = PHPickerViewController(configuration: cfg)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        if pickingVideoForBoot {
            guard provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) else { return }
            let token = beginEdit()
            let fps = bootFps
            statusLabel.text = "正在抽帧并压缩 480×272 开机动画（\(fps.title)）..."
            provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { [weak self] url, err in
                guard let self = self else { return }
                guard let srcUrl = url else {
                    self.editError(token, "读取视频失败：\(err?.localizedDescription ?? "未知错误")")
                    return
                }
                let tmpCopy = FileManager.default.temporaryDirectory.appendingPathComponent("boot_src_\(UUID().uuidString).mov")
                do {
                    try FileManager.default.copyItem(at: srcUrl, to: tmpCopy)
                    defer { try? FileManager.default.removeItem(at: tmpCopy) }
                    let frames = try CustomThemeEngine.prepareBootAnimationFrames(fromVideoURL: tmpCopy, maxFrames: 45, fps: fps)
                    DispatchQueue.main.async {
                        self.rebuild(frames, fps, token)
                    }
                } catch {
                    self.editError(token, "开机动画处理失败：\(error.localizedDescription)")
                }
            }
            return
        }
        guard provider.canLoadObject(ofClass: UIImage.self) else { return }
        let token = beginEdit()
        let frames = importedArchive == nil ? bootFrames : []
        let fps = bootFps
        statusLabel.text = "正在裁剪并编译 480×272 壁纸..."
        provider.loadObject(ofClass: UIImage.self) { [weak self] obj, err in
            guard let self = self else { return }
            guard let img = obj as? UIImage else {
                self.editError(token, "读取相册图片失败：\(err?.localizedDescription ?? "未知错误")")
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let jpg = try CustomThemeEngine.prepareStaticWallpaperJpeg(image: img)
                    let rfs = try CustomThemeEngine.compileStaticWallpaperRfs(jpeg480x272: jpg, bootFrames: frames, bootFps: fps)
                    DispatchQueue.main.async {
                        guard self.finishEdit(token) else { return }
                        self.importedArchive = nil
                        self.bootFrames = frames
                        if frames.isEmpty { self.bootBadgeLabel.text = "开机动画：使用内置动画" }
                        self.themeName = "iPhone 相册自定义主题"
                        self.lastJpeg = jpg
                        self.activeRfs = rfs
                        self.nameLabel.text = self.themeName
                        self.previewView.image = UIImage(data: jpg)
                        self.statusLabel.text = "已生成 480×272 主题（\(rfs.count / 1024) KiB / 2048 KiB）"
                        self.pushButton.isEnabled = true
                        self.pushButton.alpha = 1.0
                        self.exportButton.isHidden = false
                    }
                } catch {
                    self.editError(token, "图片处理失败：\(error.localizedDescription)")
                }
            }
        }
    }

    @objc private func exportNbtheme() {
        guard let rfs = activeRfs else { return }
        do {
            let nb: Data
            if let archive = importedArchive { nb = archive }
            else if let jpg = lastJpeg { nb = try CustomThemeEngine.packNbtheme(name: themeName, jpeg480x272: jpg, rfs: rfs) }
            else { return }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("custom_theme.nbtheme")
            try nb.write(to: tmp)
            let av = UIActivityViewController(activityItems: [tmp], applicationActivities: nil)
            av.popoverPresentationController?.sourceView = exportButton
            av.popoverPresentationController?.sourceRect = exportButton.bounds
            present(av, animated: true)
        } catch {
            statusLabel.text = "导出失败：\(error.localizedDescription)"
        }
    }

    @objc private func pushToDevice() {
        guard let rfs = activeRfs else { return }
        let host = (hostField.text ?? InstrumentRoute.softAP).trimmingCharacters(in: .whitespacesAndNewlines)
        pushButton.isEnabled = false
        progressBar.isHidden = false
        progressBar.progress = 0
        statusLabel.text = "正在热推送到 \(host):16870 ..."

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (gen, _) = try CustomThemeEngine.pushRfs(host: host, rfsData: rfs) { sent, tot in
                    DispatchQueue.main.async {
                        self.progressBar.progress = Float(sent) / Float(max(1, tot))
                    }
                }
                DispatchQueue.main.async {
                    self.statusLabel.text = "仪表已确认加载主题（第 \(gen) 次加载），请核对主页显示。"
                    self.pushButton.isEnabled = true
                    self.progressBar.isHidden = true
                }
            } catch {
                DispatchQueue.main.async {
                    self.statusLabel.text = "推送失败：\(error.localizedDescription)"
                    self.pushButton.isEnabled = true
                    self.progressBar.isHidden = true
                }
            }
        }
    }

    @objc private func resetDevice() {
        let host = (hostField.text ?? InstrumentRoute.softAP).trimmingCharacters(in: .whitespacesAndNewlines)
        statusLabel.text = "正在恢复车机默认主题..."
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try CustomThemeEngine.resetToDefault(host: host)
                DispatchQueue.main.async { self.statusLabel.text = "车机已即时恢复内置默认 Asuka 主题" }
            } catch {
                DispatchQueue.main.async { self.statusLabel.text = "恢复失败：\(error.localizedDescription)" }
            }
        }
    }
}
