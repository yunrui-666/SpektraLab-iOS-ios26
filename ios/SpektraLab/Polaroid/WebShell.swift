//  WebShell.swift — the WKWebView container and its native bridges.
//
//  The page is the untouched 拍立得 site bundle (served from the
//  local pack as http://127.0.0.1:<port>/). Everything the page expects from a
//  mobile browser is bridged here:
//
//    camera viewfinder   getUserMedia -> requestMediaCapturePermissionFor (.grant)
//    "选择照片"          <input type=file> -> runOpenPanelWith -> PHPicker
//                        (iOS < 18.4 has no runOpenPanelWith: JS catches the
//                        input click and asks the native side for a photo)
//    "系统分享"          navigator.share (injected) -> UIActivityViewController
//    "保存照片"          a[download] with blob:/data: (captured in JS) ->
//                        Photos library, or share sheet for non-images
//    external links      opened in Safari
//    /api/usage|visitors answered with {"ok":true} by LocalSiteServer
//
//  getUserMedia is wrapped in JS to cap the requested resolution (1440x1080
//  instead of 4032x3024) and to pause briefly after a track is stopped, which
//  keeps front/back lens flipping from exhausting memory or racing the
//  previous capture session.
//
//  A small script injected at document start installs navigator.share /
//  navigator.canShare and intercepts blob downloads, since WKWebView neither
//  implements Web Share nor reliably downloads blob: URLs.

import SwiftUI
import WebKit
import PhotosUI
import Photos
import UIKit
import UniformTypeIdentifiers

struct WebShell: UIViewControllerRepresentable {
    let url: URL
    let allowedHost: String
    var onBack: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> PolaroidWebController {
        PolaroidWebController(startURL: url, allowedHost: allowedHost, onBack: onBack)
    }

    func updateUIViewController(_ controller: PolaroidWebController, context: Context) {
        controller.onBack = onBack
    }
}

@MainActor
final class PolaroidWebController: UIViewController, WKNavigationDelegate,
                                  WKUIDelegate, WKDownloadDelegate {
    private var webView: WKWebView!
    private let startURL: URL
    private let allowedHost: String
    private var openPanelCompletion: (@MainActor @Sendable ([URL]?) -> Void)?
    private var pickerCoordinator: ImagePickCoordinator?
    private var legacyCoordinator: LegacyPickCoordinator?
    private var toastLabel: UILabel?
    private var toastWork: DispatchWorkItem?
    private var downloadDestinations: [ObjectIdentifier: URL] = [:]
    private var webTop: NSLayoutConstraint?
    private var webBottom: NSLayoutConstraint?
    private var webLeft: NSLayoutConstraint?
    private var webRight: NSLayoutConstraint?
    /// Called by the floating back control.
    var onBack: (() -> Void)?
    /// The shell's own back control: a real UIKit button stacked above the
    /// web view, so it is always hit-testable. It is shown only while the
    /// page reports its 机型 home screen.
    private var backButton: UIButton?
    private var backVisible = false

    init(startURL: URL, allowedHost: String, onBack: (() -> Void)? = nil) {
        self.startURL = startURL
        self.allowedHost = allowedHost
        self.onBack = onBack
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let bg = UIColor(red: 0.96, green: 0.96, blue: 0.95, alpha: 1)
        view.backgroundColor = bg

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.userContentController.add(ScriptProxy(target: self), name: "polaroid")
        config.userContentController.addUserScript(
            WKUserScript(source: "window.__polaroidLegacyPicker = \(Self.legacyFilePicker);",
                         injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        config.userContentController.addUserScript(
            WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        web.isOpaque = false
        web.backgroundColor = bg
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        let left = web.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let right = web.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        let top = web.topAnchor.constraint(equalTo: view.topAnchor)
        let bottom = web.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([left, right, top, bottom])
        webLeft = left
        webRight = right
        webTop = top
        webBottom = bottom
        webView = web
        web.load(URLRequest(url: startURL))
        installBackButton()
    }

    // MARK: - floating back control

    /// The page has no native navigation bar, so the shell draws its own
    /// arrow in the top-left corner, beside the status-bar clock. It is a
    /// UIKit button added above the web view: a SwiftUI overlay over a
    /// `WKWebView` inside a full-screen cover did not receive taps, and a
    /// real button here is hit-tested before the page.
    private func installBackButton() {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "chevron.left",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        config.baseForegroundColor = .white
        config.contentInsets = .zero
        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = true
        button.autoresizingMask = []
        button.backgroundColor = UIColor(white: 0, alpha: 0.56)
        button.layer.cornerRadius = 20
        button.layer.masksToBounds = false
        button.layer.borderColor = UIColor(white: 1, alpha: 0.16).cgColor
        button.layer.borderWidth = 0.5
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.28
        button.layer.shadowRadius = 10
        button.layer.shadowOffset = CGSize(width: 0, height: 4)
        button.accessibilityLabel = "返回工具箱"
        button.isHidden = true
        button.addTarget(self, action: #selector(tapBack), for: .touchUpInside)
        view.addSubview(button)
        view.bringSubviewToFront(button)
        backButton = button
    }

    @objc private func tapBack() {
        onBack?()
    }

    private func setBackVisible(_ visible: Bool) {
        guard backVisible != visible else { return }
        backVisible = visible
        guard let button = backButton else { return }
        if visible {
            button.isHidden = false
            button.alpha = 0
            UIView.animate(withDuration: 0.18) { button.alpha = 1 }
        } else {
            button.isHidden = true
        }
        view.bringSubviewToFront(button)
    }

    /// The page relies on CSS `env(safe-area-inset-*)`, which does not pick
    /// up the notch inside a SwiftUI-hosted WKWebView. Keep the web content
    /// itself inside the window's safe area instead; whatever shows around
    /// it is filled with the page's own background colour, reported from JS.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.window?.safeAreaInsets ?? view.safeAreaInsets
        webTop?.constant = max(safe.top, 0)
        webBottom?.constant = -max(safe.bottom, 0)
        webLeft?.constant = max(safe.left, 0)
        webRight?.constant = -max(safe.right, 0)
        if let button = backButton {
            // Centred on the status-bar line (left of the clock, like the
            // reference screenshot) when there is a notch; below it otherwise.
            let top = max(safe.top, 0)
            let size: CGFloat = 40
            let y = top > 24 ? max(2, (top - size) / 2) : 8
            button.frame = CGRect(x: 12, y: y, width: size, height: size)
            button.layer.cornerRadius = size / 2
            view.bringSubviewToFront(button)
        }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    /// WebKit only exposes the native file picker from iOS 18.4 on; older
    /// systems take the JS-routed path instead.
    static var legacyFilePicker: Bool {
        if #available(iOS 18.4, *) { return false }
        return true
    }

    // MARK: - bridge messages

    func bridge(name: String, base64: String, fileName: String, mime: String, text: String) {
        switch name {
        case "toast":
            showToast(text)
        case "shareText":
            guard !text.isEmpty else { return }
            let av = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            presentSheet(av)
        case "shareFile":
            let safeName = Self.sanitizedFileName(fileName, fallback: "photo.jpg")
            guard let data = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]),
                  let url = writeTemp(data: data, name: safeName) else {
                showToast("无法读取文件")
                return
            }
            let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            presentSheet(av)
        case "saveFile":
            guard let data = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]) else {
                showToast("保存失败")
                return
            }
            saveExport(data: data, fileName: fileName, mime: mime)
        case "pickFile":
            presentLegacyPicker()
        case "screen":
            // Shown only on the site's home screen (the machine viewer), not
            // on the finder, result, album, notes or other sub-pages.
            setBackVisible(text == "home")
        case "chrome":
            if let color = Self.cssColor(text) {
                view.backgroundColor = color
                webView?.backgroundColor = color
            }
        default:
            break
        }
    }

    private static func cssColor(_ css: String) -> UIColor? {
        let digits = css
            .replacingOccurrences(of: "rgba(", with: "")
            .replacingOccurrences(of: "rgb(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard digits.count >= 3 else { return nil }
        return UIColor(red: CGFloat(digits[0] / 255),
                       green: CGFloat(digits[1] / 255),
                       blue: CGFloat(digits[2] / 255),
                       alpha: 1)
    }

    private func saveExport(data: Data, fileName: String, mime: String) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "tif", "tiff"]
        let isImage = mime.lowercased().hasPrefix("image/") || imageExts.contains(ext)
        if isImage {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
                guard status == .authorized || status == .limited else {
                    Task { @MainActor [weak self] in self?.showToast("没有相册写入权限") }
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }, completionHandler: { success, error in
                    let message = success ? "已保存到相册" : "保存失败：\(error?.localizedDescription ?? "未知错误")"
                    Task { @MainActor [weak self] in self?.showToast(message) }
                })
            }
        } else {
            let safeName = Self.sanitizedFileName(fileName, fallback: "save.bin")
            guard let url = writeTemp(data: data, name: safeName) else {
                showToast("保存失败")
                return
            }
            let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            presentSheet(av)
        }
    }

    private func presentSheet(_ controller: UIViewController) {
        if let pop = controller.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        present(controller, animated: true)
    }

    private func writeTemp(data: Data, name: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PolaroidOut", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(name)")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func sanitizedFileName(_ raw: String, fallback: String) -> String {
        var name = (raw as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." { name = fallback }
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        name = name.components(separatedBy: bad).joined(separator: "_")
        if name.count > 120 {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            let trimmed = String(stem.prefix(100))
            name = ext.isEmpty ? trimmed : "\(trimmed).\(ext)"
        }
        return name
    }

    private func showToast(_ message: String) {
        guard !message.isEmpty else { return }
        toastWork?.cancel()
        if toastLabel == nil {
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.textColor = .white
            label.backgroundColor = UIColor(white: 0.08, alpha: 0.88)
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.textAlignment = .center
            label.numberOfLines = 0
            label.layer.cornerRadius = 14
            label.layer.masksToBounds = true
            label.isUserInteractionEnabled = false
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                label.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -86),
                label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -56),
            ])
            toastLabel = label
        }
        guard let label = toastLabel else { return }
        label.text = "   \(message)   "
        label.alpha = 1
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.28) { self?.toastLabel?.alpha = 0 }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9, execute: work)
    }

    // MARK: - file picking

    func deliverPicked(_ urls: [URL]) {
        let completion = openPanelCompletion
        openPanelCompletion = nil
        pickerCoordinator = nil
        completion?(urls.isEmpty ? nil : urls)
    }

    // MARK: - legacy (< iOS 18.4) file picker

    private func presentLegacyPicker() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        let coordinator = LegacyPickCoordinator(controller: self)
        legacyCoordinator = coordinator
        picker.delegate = coordinator
        present(picker, animated: true)
    }

    /// Hands a picked photo back to the page: builds a File in JS and fires
    /// `change` on the pending <input type=file>.
    func deliverLegacyFile(name: String, type: String, base64: String) {
        let payload: [String: Any] = ["name": name, "type": type, "b64": base64]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.__polaroidDeliverFile && (function (p) { window.__polaroidDeliverFile(p.name, p.type, p.b64); })(\(json));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "blob" || scheme == "data" || scheme == "javascript" {
            decisionHandler(.allow)
            return
        }
        if let host = url.host, host == allowedHost {
            decisionHandler(.allow)
            return
        }
        if scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "tel" {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, let host = url.host, host != allowedHost {
            UIApplication.shared.open(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in field.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "好", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        present(alert, animated: true)
    }

    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        openPanelCompletion = completionHandler
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        let coordinator = ImagePickCoordinator(controller: self)
        pickerCoordinator = coordinator
        picker.delegate = coordinator
        present(picker, animated: true)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        decisionHandler(.grant)
    }

    // MARK: - WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let name = Self.sanitizedFileName(suggestedFilename, fallback: "download.bin")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PolaroidDl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(name)")
        downloadDestinations[ObjectIdentifier(download)] = dest
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard let dest = downloadDestinations.removeValue(forKey: key) else { return }
        let data = (try? Data(contentsOf: dest)) ?? Data()
        let name = dest.lastPathComponent
        try? FileManager.default.removeItem(at: dest)
        guard !data.isEmpty else {
            showToast("下载失败")
            return
        }
        let type = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? ""
        saveExport(data: Data(data), fileName: name, mime: type)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadDestinations.removeValue(forKey: ObjectIdentifier(download))
        showToast("下载失败")
    }
}

// MARK: - script message proxy

@MainActor
private final class ScriptProxy: NSObject, @preconcurrency WKScriptMessageHandler {
    private weak var target: PolaroidWebController?

    init(target: PolaroidWebController) {
        self.target = target
        super.init()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let name = body["name"] as? String ?? ""
        let payload = body["payload"] as? [String: Any] ?? [:]
        let data = payload["data"] as? String ?? ""
        let fileName = payload["name"] as? String ?? ""
        let mime = payload["type"] as? String ?? ""
        let text = payload["text"] as? String ?? ""
        target?.bridge(name: name, base64: data, fileName: fileName, mime: mime, text: text)
    }
}

// MARK: - PHPicker delegate

final class ImagePickCoordinator: NSObject, PHPickerViewControllerDelegate, @unchecked Sendable {
    private weak var controller: PolaroidWebController?

    init(controller: PolaroidWebController) {
        self.controller = controller
        super.init()
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        Task { @MainActor in picker.dismiss(animated: true) }
        guard let provider = results.first?.itemProvider else {
            let c = self.controller
            Task { @MainActor in c?.deliverPicked([]) }
            return
        }
        let typeId = UTType.image.identifier
        if provider.hasItemConformingToTypeIdentifier(typeId) {
            provider.loadFileRepresentation(forTypeIdentifier: typeId) { url, _ in
                var out: URL?
                if let url {
                    let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
                    let dst = FileManager.default.temporaryDirectory
                        .appendingPathComponent("pick-\(UUID().uuidString).\(ext)")
                    if (try? FileManager.default.copyItem(at: url, to: dst)) != nil {
                        out = dst
                    }
                }
                let picked = out
                Task { @MainActor [weak self] in
                    self?.controller?.deliverPicked(picked.map { [$0] } ?? [])
                }
            }
        } else {
            let c = self.controller
            Task { @MainActor in c?.deliverPicked([]) }
        }
    }
}

// MARK: - legacy PHPicker (iOS < 18.4)

final class LegacyPickCoordinator: NSObject, PHPickerViewControllerDelegate, @unchecked Sendable {
    private weak var controller: PolaroidWebController?

    init(controller: PolaroidWebController) {
        self.controller = controller
        super.init()
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        Task { @MainActor in picker.dismiss(animated: true) }
        guard let provider = results.first?.itemProvider else { return }
        let typeId = UTType.image.identifier
        guard provider.hasItemConformingToTypeIdentifier(typeId) else { return }
        provider.loadFileRepresentation(forTypeIdentifier: typeId) { url, _ in
            var payload: (String, String, String)?
            if let url = url {
                let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
                let name = "photo.\(ext)"
                if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                    let scaled = Self.downscale(image, maxEdge: 2400)
                    if let jpeg = scaled.jpegData(compressionQuality: 0.9) {
                        payload = (name, "image/jpeg", jpeg.base64EncodedString())
                    }
                } else if let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024 {
                    let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "image/jpeg"
                    payload = (name, mime, data.base64EncodedString())
                }
            }
            let result = payload
            Task { @MainActor [weak self] in
                guard let self, let r = result else { return }
                self.controller?.deliverLegacyFile(name: r.0, type: r.1, base64: r.2)
            }
        }
    }

    static func downscale(_ image: UIImage, maxEdge: CGFloat) -> UIImage {
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return image }
        let k = min(1, maxEdge / max(w, h))
        if k >= 1 { return image }
        let size = CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

// MARK: - injected bridge script

extension PolaroidWebController {
    /// Runs at document start in the page's world. Installs Web Share and
    /// catches downloads that WKWebView would silently drop (blob:/data: URLs
    /// on an <a download>), forwarding the bytes to the native side.
    static let bridgeScript = #"""
    (function () {
      if (window.__polaroidBridgeInstalled) { return; }
      window.__polaroidBridgeInstalled = true;
      var handler = (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.polaroid) || null;
      if (!handler) { return; }
      function post(name, payload) {
        try { handler.postMessage({ name: name, payload: payload || {} }); } catch (e) {}
      }

      // --- camera constraints: a WebView capture at 4032x3024 is far more
      // memory than a viewfinder needs, and flipping lenses right after
      // stopping the previous stream can race AVFoundation. Cap the size,
      // pause briefly after a stop, and relax an exact facingMode if it fails.
      var lastCameraStop = 0;
      function trackStops(stream) {
        try {
          stream.getTracks().forEach(function (t) {
            var orig = t.stop.bind(t);
            t.stop = function () {
              lastCameraStop = performance.now();
              try { orig(); } catch (e) {}
            };
          });
        } catch (e) {}
      }
      function clampIdeal(v, max) {
        if (typeof v === 'number') { return Math.min(v, max); }
        if (v && typeof v === 'object') {
          var c = {};
          for (var k in v) { if (Object.prototype.hasOwnProperty.call(v, k)) { c[k] = v[k]; } }
          if (typeof c.ideal === 'number' && c.ideal > max) { c.ideal = max; }
          if (typeof c.exact === 'number' && c.exact > max) { c.exact = max; }
          if (typeof c.min === 'number' && c.min > max) { c.min = max; }
          return c;
        }
        return v;
      }
      function calmVideo(video) {
        var out = {};
        for (var k in video) { if (Object.prototype.hasOwnProperty.call(video, k)) { out[k] = video[k]; } }
        if (out.width) { out.width = clampIdeal(out.width, 1440); }
        if (out.height) { out.height = clampIdeal(out.height, 1080); }
        out.frameRate = out.frameRate ? clampIdeal(out.frameRate, 30) : { ideal: 30 };
        return out;
      }
      try {
        var md = navigator.mediaDevices;
        var gum = md && md.getUserMedia ? md.getUserMedia.bind(md) : null;
        if (gum) {
          md.getUserMedia = function (constraints) {
            var c = constraints || {};
            if (c.video && typeof c.video === 'object') {
              var copy = {};
              for (var k in c) { if (Object.prototype.hasOwnProperty.call(c, k)) { copy[k] = c[k]; } }
              copy.video = calmVideo(c.video);
              c = copy;
            }
            var wait = Math.max(0, 240 - (performance.now() - lastCameraStop));
            return new Promise(function (resolve, reject) {
              setTimeout(function () {
                gum(c).then(function (stream) {
                  trackStops(stream);
                  resolve(stream);
                }, function (err) {
                  var v = c.video && typeof c.video === 'object' ? c.video : null;
                  if (v && v.facingMode && typeof v.facingMode === 'object' && v.facingMode.exact) {
                    var relaxed = {};
                    for (var kk in c) { if (Object.prototype.hasOwnProperty.call(c, kk)) { relaxed[kk] = c[kk]; } }
                    var rv = {};
                    for (var vk in v) { if (Object.prototype.hasOwnProperty.call(v, vk)) { rv[vk] = v[vk]; } }
                    rv.facingMode = { ideal: v.facingMode.exact };
                    relaxed.video = rv;
                    gum(relaxed).then(function (stream) {
                      trackStops(stream);
                      resolve(stream);
                    }, function () { reject(err); });
                  } else {
                    reject(err);
                  }
                });
              }, wait);
            });
          };
        }
      } catch (e) {}

      // --- file inputs on iOS < 18.4 (no runOpenPanelWith in WebKit yet):
      // route the click to the native photo picker and feed the result back.
      if (window.__polaroidLegacyPicker) {
        document.addEventListener('click', function (ev) {
          var el = ev.target;
          if (!el || !el.tagName || el.tagName !== 'INPUT' || el.type !== 'file') { return; }
          ev.preventDefault();
          ev.stopPropagation();
          window.__polaroidPendingInput = el;
          post('pickFile', { accept: el.getAttribute('accept') || '', multiple: !!el.multiple });
        }, true);
        window.__polaroidDeliverFile = function (name, type, b64) {
          var input = window.__polaroidPendingInput;
          window.__polaroidPendingInput = null;
          if (!input) { return; }
          try {
            var bin = atob(b64);
            var arr = new Uint8Array(bin.length);
            for (var i = 0; i < bin.length; i++) { arr[i] = bin.charCodeAt(i); }
            var file = new File([arr], name || 'photo.jpg', { type: type || 'image/jpeg' });
            var dt = new DataTransfer();
            dt.items.add(file);
            input.files = dt.files;
            input.dispatchEvent(new Event('input', { bubbles: true }));
            input.dispatchEvent(new Event('change', { bubbles: true }));
          } catch (e) {
            post('toast', { text: '导入失败' });
          }
        };
      }
      function toBase64(buffer) {
        var bytes = new Uint8Array(buffer);
        var binary = '';
        var chunk = 0x8000;
        for (var i = 0; i < bytes.length; i += chunk) {
          binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
        }
        return btoa(binary);
      }
      function sendBlob(blob, name, kind) {
        if (!blob) { return; }
        var fr = new FileReader();
        fr.onload = function () {
          var result = String(fr.result || '');
          var idx = result.indexOf(',');
          var fallback = name || blob.name || ('photo.' + ((blob.type || '').indexOf('png') >= 0 ? 'png' : 'jpg'));
          post(kind, {
            name: fallback,
            type: blob.type || 'image/jpeg',
            data: idx >= 0 ? result.slice(idx + 1) : result
          });
        };
        fr.onerror = function () { post('toast', { text: '读取失败' }); };
        fr.readAsDataURL(blob);
      }
      try {
        Object.defineProperty(navigator, 'share', {
          configurable: true,
          writable: true,
          value: function (data) {
            return new Promise(function (resolve) {
              try {
                if (data && data.files && data.files.length && data.files[0]) {
                  sendBlob(data.files[0], data.files[0].name, 'shareFile');
                  resolve();
                  return;
                }
                if (data && (data.text || data.title)) {
                  post('shareText', { text: String(data.text || data.title) });
                  resolve();
                  return;
                }
                resolve();
              } catch (e) { resolve(); }
            });
          }
        });
        Object.defineProperty(navigator, 'canShare', {
          configurable: true,
          writable: true,
          value: function (data) {
            if (!data) { return false; }
            if (data.files && data.files.length) { return true; }
            return !!(data.text || data.title);
          }
        });
      } catch (e) {}
      function findAnchor(node) {
        var el = node;
        while (el && el !== document) {
          if (el.tagName === 'A' && el.hasAttribute && el.hasAttribute('download')) { return el; }
          el = el.parentNode;
        }
        return null;
      }
      document.addEventListener('click', function (ev) {
        var anchor = findAnchor(ev.target);
        if (!anchor) { return; }
        var href = anchor.getAttribute('href') || '';
        var name = anchor.getAttribute('download') || anchor.download || 'photo.jpg';
        if (href.indexOf('blob:') !== 0 && href.indexOf('data:') !== 0) { return; }
        ev.preventDefault();
        ev.stopPropagation();
        try {
          fetch(href).then(function (r) { return r.blob(); }).then(function (b) {
            sendBlob(b, name, 'saveFile');
          }).catch(function () { post('toast', { text: '保存失败' }); });
        } catch (e) { post('toast', { text: '保存失败' }); }
      }, true);

      // --- report which screen the single-page site is on, so the native
      // shell only draws its back arrow on the 机型 home screen.
      var lastScreen = '';
      function isHomeScreen() {
        try {
          var nav = document.querySelector('#nav button[data-action="home"]');
          if (!nav || nav.getAttribute('aria-current') !== 'page') { return false; }
          if (document.querySelector('.finderScreen') ||
              document.querySelector('.resultScreen')) { return false; }
          if (document.body && document.body.classList.contains('sheetOpen')) { return false; }
          if (document.querySelector('dialog[open]') || document.querySelector('#panel[open]')) { return false; }
          return !!document.querySelector('#studio');
        } catch (e) { return false; }
      }
      function reportScreen() {
        var s = isHomeScreen() ? 'home' : 'other';
        if (s !== lastScreen) { lastScreen = s; post('screen', { text: s }); }
      }
      reportScreen();

      // --- report the page's own background colour at the top edge so the
      // native strips in the status-bar / home-indicator area blend in.
      var lastChrome = '';
      function reportChrome() {
        try {
          var el = document.elementFromPoint(Math.round(window.innerWidth / 2), 2);
          var color = 'rgb(245, 245, 242)';
          while (el) {
            var bg = getComputedStyle(el).backgroundColor;
            if (bg && bg !== 'rgba(0, 0, 0, 0)' && bg !== 'transparent') { color = bg; break; }
            el = el.parentElement;
          }
          if (color !== lastChrome) { lastChrome = color; post('chrome', { text: color }); }
        } catch (e) {}
      }
      setInterval(reportChrome, 500);
      window.addEventListener('load', reportChrome);

      // --- remember the last lens (front / rear) picked in the practice
      // camera: the next time the finder opens the site's own toggle is
      // flipped once so its labels stay in sync with the live stream.
      var FACING_KEY = 'polaroid.cameraFacing.v1';
      function readFacing() {
        try {
          var v = localStorage.getItem(FACING_KEY);
          return (v === 'user' || v === 'environment') ? v : null;
        } catch (e) { return null; }
      }
      function writeFacing(v) {
        try { if (v === 'user' || v === 'environment') { localStorage.setItem(FACING_KEY, v); } } catch (e) {}
      }
      function reqFacing(video) {
        if (!video) { return null; }
        if (typeof video === 'string') { return (video === 'user' || video === 'environment') ? video : null; }
        var fm = video.facingMode;
        if (!fm) { return null; }
        var v = (typeof fm === 'string') ? fm : (fm.exact || fm.ideal || null);
        return (v === 'user' || v === 'environment') ? v : null;
      }
      function streamFacing(stream) {
        try {
          var t = stream && stream.getVideoTracks && stream.getVideoTracks()[0];
          if (!t) { return null; }
          var s = t.getSettings ? t.getSettings() : {};
          if (s.facingMode === 'user' || s.facingMode === 'environment') { return s.facingMode; }
          var l = t.label || '';
          if (/前置|前面|front|facetime|selfie|user/i.test(l)) { return 'user'; }
          if (/后置|後置|背面|rear|back|environment/i.test(l)) { return 'environment'; }
        } catch (e) {}
        return null;
      }
      var autoApplyPending = readFacing() === 'user';
      try {
        var md2 = navigator.mediaDevices;
        var gum2 = md2 && md2.getUserMedia ? md2.getUserMedia.bind(md2) : null;
        if (gum2) {
          md2.getUserMedia = function (constraints) {
            var c = constraints || {};
            var wanted = reqFacing(c.video);
            return gum2(c).then(function (stream) {
              var actual = streamFacing(stream) || wanted;
              if (actual === 'user') {
                writeFacing('user');
                autoApplyPending = false;
              } else if (actual === 'environment' && !autoApplyPending) {
                writeFacing('environment');
              }
              return stream;
            });
          };
        }
      } catch (e) {}
      var finderWasOpen = false;
      function watchFinderSession() {
        var open = !!document.querySelector('.finderScreen');
        if (open && !finderWasOpen) { autoApplyPending = readFacing() === 'user'; }
        finderWasOpen = open;
      }
      try {
        new MutationObserver(watchFinderSession).observe(document.documentElement,
          { childList: true, subtree: true });
      } catch (e) {}
      function maybeAutoFlip() {
        if (!autoApplyPending) { return; }
        var scr = document.querySelector('.finderScreen');
        if (!scr) { return; }
        var v = scr.querySelector('video.liveSensor') || scr.querySelector('video');
        if (!v || v.readyState < 2 || !v.videoWidth) { return; }
        var f = streamFacing(v.srcObject);
        if (!f) { return; }
        if (f === 'user') { autoApplyPending = false; return; }
        if (f !== 'environment') { return; }
        var btn = scr.querySelector('.finderLibrary[data-action="practice:flip"]') ||
                  scr.querySelector('[data-action="practice:flip"]');
        if (!btn || btn.disabled) { return; }
        autoApplyPending = false;
        try { btn.click(); } catch (e) {}
      }
      setInterval(function () {
        try { watchFinderSession(); maybeAutoFlip(); reportScreen(); } catch (e) {}
      }, 300);
    })();
    """#
}
