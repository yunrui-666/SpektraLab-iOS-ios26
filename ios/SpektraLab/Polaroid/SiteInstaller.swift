//  SiteInstaller.swift — first-launch download of the offline site pack.
//
//  The 拍立得 site is a pure static bundle: an index.html, lab.css, lab.js,
//  arrival.js and 4257 assets under assets/. It is packed on the build machine
//  into one blob (`polaroid.pack`) plus a JSON index (`polaroid.index.json`:
//  path -> [offset, size], plus a revision tag) and both are hosted at
//  `/download/` on the One Photo server, so the IPA itself stays tiny.
//
//  On first launch (or when the revision tag changes) the pack is downloaded
//  once (progress reported to the UI), then the whole site runs from disk with
//  no network at all.

import Foundation
import UIKit

struct SiteEntry: Sendable {
    let offset: Int64
    let size: Int64
}

/// Downloads the pack + index and owns the on-disk copies.
final class SiteStore: NSObject, ObservableObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Phase: Equatable {
        case checking
        case downloading(received: Int64, total: Int64)
        case ready
        case failed(String)
    }

    static let shared = SiteStore()

    static let remoteBase = "https://123.56.13.217/download/"
    static let indexName = "polaroid.index.json"
    static let packName = "polaroid.pack"
    /// Bump together with the `rev` written by the packer; a local pack built
    /// from an older revision is discarded and downloaded again.
    static let siteRevision = "2027-01-01.2"

    @Published private(set) var phase: Phase = .checking
    private(set) var entries: [String: SiteEntry] = [:]
    /// The pack the local server should serve: the copy inside the app bundle
    /// when the site shipped with the app, otherwise the downloaded copy in
    /// Application Support.
    private(set) var activePackPath = ""
    let dir: URL

    private enum Kind { case index, pack }
    private struct TaskInfo {
        let dest: URL
        let kind: Kind
    }

    private var session: URLSession?
    private var tasks: [Int: TaskInfo] = [:]
    private var order: [Kind] = []
    private var started = false

    override init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        dir = base.appendingPathComponent("PolaroidSite", isDirectory: true)
        super.init()
    }

    var packURL: URL { dir.appendingPathComponent(Self.packName) }
    var indexURL: URL { dir.appendingPathComponent(Self.indexName) }

    func start() {
        guard !started else { return }
        started = true
        begin()
    }

    func retry() {
        begin()
    }

    private func begin() {
        phase = .checking
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Local first: the site shell and its assets are inside the app, so
        // the tool opens offline and instantly. Anything downloaded by an
        // older build is a stale duplicate now and is removed.
        if loadBundled() {
            try? FileManager.default.removeItem(at: indexURL)
            try? FileManager.default.removeItem(at: packURL)
            phase = .ready
            return
        }
        if loadExisting() {
            phase = .ready
            return
        }
        try? FileManager.default.removeItem(at: indexURL)
        try? FileManager.default.removeItem(at: packURL)
        entries = [:]

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "polaroid.download"
        let s = URLSession(configuration: config, delegate: self, delegateQueue: q)
        session = s
        tasks = [:]
        order = [.index, .pack]
        phase = .downloading(received: 0, total: 0)
        startNext()
    }

    private func startNext() {
        guard let session else { return }
        guard !order.isEmpty else {
            if loadExisting() {
                phase = .ready
            } else {
                fail("离线资源校验失败，请重试")
            }
            return
        }
        let kind = order.removeFirst()
        guard let base = URL(string: Self.remoteBase) else {
            fail("服务器地址无效")
            return
        }
        let name = kind == .index ? Self.indexName : Self.packName
        let task = session.downloadTask(with: base.appendingPathComponent(name))
        tasks[task.taskIdentifier] = TaskInfo(dest: dir.appendingPathComponent(name), kind: kind)
        task.resume()
    }

    private func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func parseIndex(_ data: Data, expectedPackSize: Int64) -> [String: SiteEntry]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let packSize = (json["packSize"] as? NSNumber)?.int64Value,
              packSize == expectedPackSize, packSize > 0,
              let rawEntries = json["entries"] as? [String: Any] else { return nil }
        var parsed: [String: SiteEntry] = [:]
        parsed.reserveCapacity(rawEntries.count)
        for (key, value) in rawEntries {
            guard let arr = value as? [Any], arr.count == 2,
                  let offset = (arr[0] as? NSNumber)?.int64Value,
                  let size = (arr[1] as? NSNumber)?.int64Value else { continue }
            parsed[key] = SiteEntry(offset: offset, size: size)
        }
        guard parsed["index.html"] != nil else { return nil }
        return parsed
    }

    /// The pack that ships inside the .app: no network, no first-launch
    /// download, and nothing to break if a remote host changes.
    private func loadBundled() -> Bool {
        guard let pack = Bundle.main.url(forResource: "polaroid", withExtension: "pack"),
              let idx = Bundle.main.url(forResource: "polaroid.index", withExtension: "json"),
              let data = try? Data(contentsOf: idx),
              let parsed = parseIndex(data, expectedPackSize: fileSize(pack)) else { return false }
        entries = parsed
        activePackPath = pack.path
        return true
    }

    private func loadExisting() -> Bool {
        guard let data = try? Data(contentsOf: indexURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["rev"] as? String) == Self.siteRevision,
              let parsed = parseIndex(data, expectedPackSize: fileSize(packURL)) else { return false }
        entries = parsed
        activePackPath = packURL.path
        return true
    }

    private func fail(_ message: String) {
        session?.invalidateAndCancel()
        session = nil
        tasks = [:]
        order = []
        phase = .failed(message)
    }

    // MARK: - URLSessionDownloadDelegate (download queue)

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        let written = totalBytesWritten
        let total = max(0, totalBytesExpectedToWrite)
        Task { @MainActor [weak self] in
            guard let self, let info = self.tasks[id], info.kind == .pack else { return }
            // Publish at most every 256 KB so SwiftUI does not redraw per chunk.
            if case .downloading(let old, let oldTotal) = self.phase,
               oldTotal == total, old > 0, written < total,
               written - old < 262_144 {
                return
            }
            self.phase = .downloading(received: written, total: total)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        // The temporary file is removed when this method returns; move it out now.
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("polaroid-dl-\(id)-\(UUID().uuidString).part")
        var ok = false
        if status == 200 || status == 206 {
            if (try? FileManager.default.copyItem(at: location, to: staged)) != nil { ok = true }
        }
        let stagedURL: URL? = ok ? staged : nil
        Task { @MainActor [weak self] in
            self?.finish(taskID: id, staged: stagedURL, status: status)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let id = task.taskIdentifier
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, self.tasks[id] != nil else { return }
            self.tasks[id] = nil
            self.fail("下载失败：\(message)")
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // The server uses Caddy's internal CA (a domain cert cannot be used on
        // a mainland IP without ICP filing); the app pins the host by accepting
        // the trust evaluation for this pinned origin only.
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = space.serverTrust,
           space.host == "123.56.13.217" {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    // MARK: - main-actor side

    private func finish(taskID: Int, staged: URL?, status: Int) {
        guard let info = tasks[taskID] else { return }
        tasks[taskID] = nil
        guard let staged else {
            fail(status == 0 ? "下载失败，请检查网络" : "服务器返回 \(status)")
            return
        }
        do {
            try? FileManager.default.removeItem(at: info.dest)
            try FileManager.default.moveItem(at: staged, to: info.dest)
        } catch {
            fail("保存失败：\(error.localizedDescription)")
            return
        }
        startNext()
    }
}
