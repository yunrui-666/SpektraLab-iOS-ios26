//  WebShell.swift — the WKWebView container and its native bridges.
//
//  The page is the untouched polaroid.wenyanwu.com bundle (served from the
//  local pack as http://127.0.0.1:<port>/). Everything the page expects from a
//  mobile browser is bridged here:
//
//    camera viewfinder   getUserMedia -> requestMediaCapturePermissionFor (.grant)
//    "选择照片"          <input type=file> -> runOpenPanelWith -> PHPicker
//    "系统分享"          navigator.share (injected) -> UIActivityViewController
//    "保存照片"          a[download] with blob:/data: (captured in JS) ->
//                        Photos library, or share sheet for non-images
//    external links      opened in Safari (the site credits @zgszwwy)
//    /api/usage|visitors answered with {"ok":true} by LocalSiteServer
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

    func makeUIViewController(context: Context) -> PolaroidWebController {
        PolaroidWebController(startURL: url, allowedHost: allowedHost)
    }

    func updateUIViewController(_ controller: PolaroidWebController, context: Context) {}
}

@MainActor
final class PolaroidWebController: UIViewController, WKNavigationDelegate,
                                  WKUIDelegate, WKDownloadDelegate {
    private var webView: WKWebView!
    private let startURL: URL
    private let allowedHost: String
    private var openPanelCompletion: (@MainActor @Sendable ([URL]?) -> Void)?
    private var pickerCoordinator: ImagePickCoordinator?
    private var toastLabel: UILabel?
    private var toastWork: DispatchWorkItem?
    private var downloadDestinations: [ObjectIdentifier: URL] = [:]

    init(startURL: URL, allowedHost: String) {
        self.startURL = startURL
        self.allowedHost = allowedHost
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
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.topAnchor.constraint(equalTo: view.topAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        webView = web
        web.load(URLRequest(url: startURL))
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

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
        default:
            break
        }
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
    })();
    """#
}
