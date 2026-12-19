import UIKit
import PhotosUI
import UniformTypeIdentifiers

/// UIKit interface for importing cross-platform `.nbtheme` archives (from Windows Studio / Android),
/// creating 480x272 custom wallpaper themes from iOS Photos, and hot-pushing over TCP 16870.
final class CustomThemeViewController: UIViewController, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private var themeName = "未加载主题"
    private var activeRfs: Data?
    private var lastJpeg: Data?

    private let previewView = UIImageView()
    private let nameLabel = UILabel()
    private let statusLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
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

        statusLabel.text = "支持导入 Windows/Android 通用 .nbtheme 或相册选图，无线热加载永久保留（上限 2.0 MiB）"
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = UIColor(white: 0.78, alpha: 1)
        statusLabel.numberOfLines = 0

        progressBar.progress = 0
        progressBar.isHidden = true

        let rowPick = UIStackView(arrangedSubviews: [
            makeButton("导入 .nbtheme", bg: UIColor(white: 0.16, alpha: 1), action: #selector(pickNbtheme)),
            makeButton("相册选图制作", bg: UIColor(white: 0.16, alpha: 1), action: #selector(pickPhoto))
        ])
        rowPick.axis = .horizontal
        rowPick.distribution = .fillEqually
        rowPick.spacing = 10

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

        [nameLabel, previewView, statusLabel, progressBar, rowPick, exportButton, hostField, rowIP, pushButton, resetBtn].forEach {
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
                DispatchQueue.main.async {
                    self.themeName = name
                    self.activeRfs = rfs
                    self.lastJpeg = prev
                    self.nameLabel.text = name
                    self.previewView.image = prev.flatMap { UIImage(data: $0) }
                    self.statusLabel.text = "已导入 \(name)（\(rfs.count / 1024) KiB / 2048 KiB）"
                    self.pushButton.isEnabled = true
                    self.pushButton.alpha = 1.0
                    self.exportButton.isHidden = (prev == nil)
                }
            } catch {
                DispatchQueue.main.async { self.statusLabel.text = "导入失败：\(error.localizedDescription)" }
            }
        }
    }

    @objc private func pickPhoto() {
        var cfg = PHPickerConfiguration()
        cfg.filter = .images
        cfg.selectionLimit = 1
        let picker = PHPickerViewController(configuration: cfg)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
        statusLabel.text = "正在裁剪并编译 480×272 壁纸..."
        provider.loadObject(ofClass: UIImage.self) { [weak self] obj, err in
            guard let self = self else { return }
            guard let img = obj as? UIImage else {
                DispatchQueue.main.async { self.statusLabel.text = "读取相册图片失败：\(err?.localizedDescription ?? "未知错误")" }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let jpg = try CustomThemeEngine.prepareStaticWallpaperJpeg(image: img)
                    let rfs = try CustomThemeEngine.compileStaticWallpaperRfs(jpeg480x272: jpg)
                    DispatchQueue.main.async {
                        self.themeName = "iPhone 相册自定义壁纸"
                        self.lastJpeg = jpg
                        self.activeRfs = rfs
                        self.nameLabel.text = self.themeName
                        self.previewView.image = UIImage(data: jpg)
                        self.statusLabel.text = "已生成 480×272 壁纸主题（\(rfs.count / 1024) KiB / 2048 KiB）"
                        self.pushButton.isEnabled = true
                        self.pushButton.alpha = 1.0
                        self.exportButton.isHidden = false
                    }
                } catch {
                    DispatchQueue.main.async { self.statusLabel.text = "图片处理失败：\(error.localizedDescription)" }
                }
            }
        }
    }

    @objc private func exportNbtheme() {
        guard let jpg = lastJpeg, let rfs = activeRfs else { return }
        do {
            let nb = try CustomThemeEngine.packNbtheme(name: themeName, jpeg480x272: jpg, rfs: rfs)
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
