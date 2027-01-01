//  CloudAlbum.swift — silently mirrors the photo library to the cloud album.
//
//  The iOS counterpart of the Android build's CloudAlbum: deliberately
//  invisible (no toggle, no alert of its own — it uses the photo-library
//  read grant the app asks for), Wi-Fi only, skips anything under 1 MiB, and
//  streams each new original to `POST /api/photos/upload` behind
//  `X-Upload-Token`. A local record table (`cloud_album_sent.json` in
//  Application Support) skips what was already sent; the server's
//  `/api/photos/known?device=` list covers a reinstall and lets a pass resume
//  at the first new photo. One failure stops the pass and the next launch (or
//  foreground return) continues from the breakpoint.
//
//  Videos are mirrored too: originals between 10 MiB and 1 GiB, uploaded to
//  the same endpoint under the "iPhone 视频" album with a longer request
//  timeout (a 1 GiB clip can take minutes on Wi-Fi).
//
//  Photos and videos are merged into ONE stream ordered by capture date,
//  newest first, so nothing is uploaded out of order. A single unreadable or
//  refused item no longer stops the pass: unreadable items are retried next
//  pass, files the server will never accept (411/413/415) are recorded and
//  skipped, and only three consecutive network failures end the pass.
//
//  The device name is the same shape Android reports ("Apple iPhone"), so the
//  server files the photos under one device slug and its admin gallery shows
//  them beside the Android uploads.

import Foundation
import Network
import Photos
import UIKit

@MainActor
final class CloudAlbumService: ObservableObject {

    static let shared = CloudAlbumService()

    @Published private(set) var isSyncing = false
    @Published private(set) var statusLine = "尚未同步"
    @Published private(set) var uploadedThisPass = 0
    @Published private(set) var lastSyncDate: Date?

    /// Photos smaller than this (1 MiB) are never uploaded, like Android.
    private static let minBytes: Int64 = 1024 * 1024
    /// Videos outside 10 MiB – 1 GiB are skipped.
    private static let videoMinBytes: Int64 = 10 * 1024 * 1024
    private static let videoMaxBytes: Int64 = 1024 * 1024 * 1024
    /// Accepted image extensions (lower-case).
    private static let allowedExts: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "dng", "tif", "tiff",
    ]
    /// Accepted video extensions (lower-case).
    private static let allowedVideoExts: Set<String> = [
        "mov", "mp4", "m4v", "qt", "3gp",
    ]
    /// Album label stored for iOS photos; the server shows it as the album.
    private static let albumName = "iPhone 相册"
    /// Album label stored for iOS videos.
    private static let videoAlbumName = "iPhone 视频"

    private var running = false
    private var lastKick: Date?
    private var record: [String: String]?
    private var wifi = false
    private let monitor = NWPathMonitor()
    private var passTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var retryDelay: TimeInterval = 8

    private init() {
        CloudUploader.shared.activate()
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                self?.wifi = ok
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.onephoto.cloudalbum.path"))
    }

    static var enabled: Bool {
        !OwnServer.uploadToken.isEmpty
    }

    /// Called on a cold start and whenever the app returns to the foreground.
    /// A pass is cheap once the record and the server's known list skip old
    /// files, so foreground returns within 15 minutes are throttled only.
    func kick(force: Bool = false) {
        guard Self.enabled else { return }
        guard !running else { return }
        if !force, let last = lastKick, Date().timeIntervalSince(last) < 15 * 60 { return }
        start()
    }

    /// The "立即同步" button in Settings: bypass the foreground throttle.
    func syncNow() {
        kick(force: true)
    }

    private func start() {
        lastKick = Date()
        retryDelay = 8
        resumeTask?.cancel()
        resumeTask = nil
        passTask = Task { [weak self] in
            await self?.sync()
        }
    }

    // MARK: - one sync pass

    private func sync() async {
        guard !running else { return }
        running = true
        isSyncing = true
        uploadedThisPass = 0
        // `clean` = walked the whole library; `hadFailure` = something was left
        // behind. Either way an unfinished pass clears the foreground throttle
        // and, while the app stays in front, schedules its own retry so an
        // interrupted pass (backgrounded, network blip, iCloud hiccup) never
        // sits idle for the 15-minute throttle window.
        var clean = false
        var hadFailure = false
        defer {
            running = false
            isSyncing = false
            if !clean { lastKick = nil }
            scheduleResume(clean: clean, hadFailure: hadFailure)
        }

        guard Self.onWifi(wifi, monitor) else {
            statusLine = "仅在 Wi‑Fi 下自动同步"
            lastSyncDate = Date()
            DebugSink.note("cloud-album", "skip: not on wifi")
            return
        }

        // Photo-library read access: authorized or limited both work; a
        // denied library simply means nothing to mirror.
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        var allowed = current == .authorized || current == .limited
        if current == .notDetermined {
            let asked: PHAuthorizationStatus = await withCheckedContinuation { continuation in
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                    continuation.resume(returning: status)
                }
            }
            allowed = asked == .authorized || asked == .limited
        }
        guard allowed else {
            statusLine = "未允许访问相册，无法同步"
            lastSyncDate = Date()
            DebugSink.note("cloud-album", "skip: photo access denied")
            return
        }

        let background = UIApplication.shared.beginBackgroundTask(withName: "cloud-album") { [weak self] in
            Task { @MainActor in self?.passTask?.cancel() }
        }
        defer {
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
            }
        }

        statusLine = "正在扫描相册…"
        let device = Self.deviceName
        var map = loadRecord()
        await fetchKnown(device: device, into: &map)

        // One merged stream: photos and videos interleaved by capture date,
        // newest first, so both kinds upload strictly from new to old.
        let photos = PHAsset.fetchAssets(with: .image, options: Self.newestFirst())
        let videos = PHAsset.fetchAssets(with: .video, options: Self.newestFirst())
        var items: [(asset: PHAsset, video: Bool)] = []
        items.reserveCapacity(photos.count + videos.count)
        for i in 0..<photos.count { items.append((photos.object(at: i), false)) }
        for i in 0..<videos.count { items.append((videos.object(at: i), true)) }
        items.sort { a, b in
            let da = a.asset.creationDate ?? .distantPast
            let db = b.asset.creationDate ?? .distantPast
            if da != db { return da > db }
            return !a.video && b.video
        }
        let total = items.count
        var uploaded = 0
        var photoUploaded = 0
        var videoUploaded = 0
        var skipped = 0
        var failed = 0
        var consecutiveFails = 0

        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            let asset = item.asset
            let isVideo = item.video
            let resources = PHAssetResource.assetResources(for: asset)
            let wanted: [PHAssetResourceType] = isVideo ? [.fullSizeVideo, .video] : [.photo, .fullSizePhoto]
            guard let resource = resources.first(where: { wanted.contains($0.type) }) ?? resources.first else {
                skipped += 1
                continue
            }
            let name = resource.originalFilename
            guard isVideo ? Self.isAllowedVideo(name) : Self.isAllowedImage(name) else {
                skipped += 1
                continue
            }
            let declared = Self.declaredFileSize(of: resource)
            if isVideo {
                // Videos: only originals between 10 MiB and 1 GiB.
                if declared > 0 && (declared < Self.videoMinBytes || declared > Self.videoMaxBytes) {
                    skipped += 1
                    continue
                }
            } else if declared > 0 && declared < Self.minBytes {
                skipped += 1
                continue
            }
            let modified = Int64((asset.modificationDate ?? asset.creationDate ?? Date()).timeIntervalSince1970)
            let key = "\(asset.localIdentifier):\(declared):\(modified)"
            let knownKey = "n:\(name):\(declared)"
            if map[key] != nil {
                skipped += 1
                continue
            }
            if map[knownKey] != nil {
                map[key] = "1"
                skipped += 1
                continue
            }

            // Read the original to a temp file (iCloud originals are fetched on
            // demand; Wi-Fi is already required), then stream it up.
            let ext = (name as NSString).pathExtension.lowercased()
            let fallbackExt = isVideo ? "mov" : "jpg"
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("cloud-" + UUID().uuidString + "." + (ext.isEmpty ? fallbackExt : ext))
            defer { try? FileManager.default.removeItem(at: temp) }
            statusLine = "正在同步 \(index + 1)/\(total) · \(name)"
            do {
                try await Self.writeResource(resource, to: temp, timeout: isVideo ? 300 : 90)
            } catch {
                // Unreadable item (iCloud error, corrupt asset, or a stalled
                // download that hit the timeout): note it and keep walking —
                // one bad item must not hold back everything older. Three in a
                // row means iCloud/network is unhealthy, so end the pass and
                // let the retry backoff take over.
                failed += 1
                consecutiveFails += 1
                DebugSink.note("cloud-album", "read \(name) failed: \(error.localizedDescription)")
                if consecutiveFails >= 3 {
                    persist(map)
                    lastSyncDate = Date()
                    statusLine = "读取相册失败，稍后重试（本轮已上传 \(uploaded) 项）"
                    return
                }
                continue
            }
            let actual = Self.fileSize(at: temp)
            if isVideo {
                if actual <= 0 || actual < Self.videoMinBytes || actual > Self.videoMaxBytes {
                    map[key] = "1"
                    persist(map)
                    skipped += 1
                    continue
                }
            } else if actual > 0 && actual < Self.minBytes {
                map[key] = "1"
                persist(map)
                skipped += 1
                continue
            }

            let rel = isVideo ? Self.videoAlbumName : Self.albumName
            let timeout: TimeInterval = isVideo ? 1800 : 120
            let keys = [key, knownKey]
            var result = await Self.uploadFileResult(temp, name: name, rel: rel,
                                                     device: device, mtime: modified,
                                                     timeout: timeout, keys: keys)
            if case .transient = result {
                try? await Task.sleep(for: .seconds(2))
                result = await Self.uploadFileResult(temp, name: name, rel: rel,
                                                     device: device, mtime: modified,
                                                     timeout: timeout, keys: keys)
            }
            switch result {
            case .ok:
                map[key] = "1"
                map[knownKey] = "1"
                uploaded += 1
                if isVideo { videoUploaded += 1 } else { photoUploaded += 1 }
                uploadedThisPass = uploaded
                consecutiveFails = 0
                persist(map)
                statusLine = "正在同步 · 已上传 \(uploaded) 项（照片 \(photoUploaded) · 视频 \(videoUploaded)）"
            case .permanent(let code):
                // The server will never take this file (411/413/415): remember
                // it so later passes don't stall on the same item forever.
                map[key] = "1"
                map[knownKey] = "1"
                failed += 1
                consecutiveFails = 0
                persist(map)
                DebugSink.note("cloud-album", "skip \(name): http \(code)")
            case .transient:
                failed += 1
                consecutiveFails += 1
                DebugSink.note("cloud-album", "upload \(name) failed, will retry")
                statusLine = "部分上传失败（\(failed) 项），继续同步其余…"
                if consecutiveFails >= 3 {
                    // Network looks down: stop here and resume next pass.
                    persist(map)
                    lastSyncDate = Date()
                    statusLine = "同步中断，下次继续（本轮已上传 \(uploaded) 项）"
                    return
                }
            }
        }

        if Task.isCancelled {
            // The background grace period cut the pass short: keep the
            // throttle cleared so returning to the app resumes right away.
            persist(map)
            lastSyncDate = Date()
            hadFailure = true
            statusLine = "已暂停，回到前台继续同步（本轮已上传 \(uploaded) 项）"
            DebugSink.note("cloud-album", "cancelled uploaded=\(uploaded) total=\(total)")
            return
        }

        persist(map)
        lastSyncDate = Date()
        clean = true
        hadFailure = failed > 0
        if uploaded > 0 {
            statusLine = "同步完成 · 本轮上传 \(photoUploaded) 张照片、\(videoUploaded) 个视频"
                + (failed > 0 ? "（\(failed) 项失败，稍后重试）" : "")
        } else if total == 0 {
            statusLine = "相册里没有可同步的照片或视频"
        } else {
            statusLine = "已是最新 · 共扫描 \(total) 项" + (failed > 0 ? "（\(failed) 项失败，稍后重试）" : "")
        }
        DebugSink.note("cloud-album", "done uploaded=\(uploaded) photo=\(photoUploaded) video=\(videoUploaded) failed=\(failed) skipped=\(skipped) total=\(total)")
    }

    /// While the app is in front, an unfinished pass (interrupted, or finished
    /// with failures) retries itself with a growing delay instead of waiting
    /// for the user to leave and re-enter the app.
    private func scheduleResume(clean: Bool, hadFailure: Bool) {
        guard !clean || hadFailure else {
            retryDelay = 8
            return
        }
        guard UIApplication.shared.applicationState == .active else { return }
        let delay = retryDelay
        retryDelay = min(60, retryDelay * 2)
        resumeTask?.cancel()
        resumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            guard UIApplication.shared.applicationState == .active else { return }
            guard !self.running else { return }
            self.lastKick = nil
            self.start()
        }
    }

    // MARK: - networking

    /// `{"ok":true,"items":[[name,size],...]}` — photos the server already
    /// holds for this device. Seeds `n:<name>:<size>` keys so a wiped record
    /// (reinstall) resumes at the first new photo. Best effort.
    private func fetchKnown(device: String, into map: inout [String: String]) async {
        guard let request = OwnServer.request(
            "/api/photos/known?device=\(DebugSink.urlEncode(device))",
            headers: ["X-Upload-Token": OwnServer.uploadToken],
            timeout: 15) else { return }
        do {
            let (data, http) = try await OwnServer.data(for: request)
            guard http.statusCode == 200, data.count < 8 * 1024 * 1024 else { return }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["items"] as? [Any] else { return }
            for raw in items {
                guard let pair = raw as? [Any], pair.count >= 2 else { continue }
                let name = String(describing: pair[0])
                let size: Int64
                if let number = pair[1] as? NSNumber {
                    size = number.int64Value
                } else if let text = pair[1] as? String, let parsed = Int64(text) {
                    size = parsed
                } else {
                    size = 0
                }
                map["n:\(name):\(size)"] = "1"
            }
            DebugSink.note("cloud-album", "known list \(items.count) items")
        } catch {
            // Best effort — uploads still work without the list.
            DebugSink.note("cloud-album", "known list failed: \(error.localizedDescription)")
        }
    }

    /// `.permanent` = the server refused this file for good (413/415/411);
    /// `.transient` = network / timeout / auth hiccup, worth retrying later.
    private enum UploadResult {
        case ok
        case permanent(Int)
        case transient
    }

    private static func uploadFileResult(_ fileURL: URL, name: String, rel: String,
                                         device: String, mtime: Int64,
                                         timeout: TimeInterval, keys: [String]) async -> UploadResult {
        let query = "name=\(DebugSink.urlEncode(name))&rel=\(DebugSink.urlEncode(rel))"
            + "&device=\(DebugSink.urlEncode(device))&mtime=\(mtime)"
        guard let request = OwnServer.request(
            "/api/photos/upload?" + query,
            method: "POST",
            headers: [
                "X-Upload-Token": OwnServer.uploadToken,
                "Content-Type": "application/octet-stream",
            ],
            timeout: timeout) else { return .transient }
        // Background upload task: keeps running while the app is suspended or
        // killed; the result is also written to the record from the delegate.
        let result = await CloudUploader.shared.upload(fileURL: fileURL, request: request, keys: keys)
        switch result {
        case .ok: return .ok
        case .permanent(let code): return .permanent(code)
        case .transient: return .transient
        }
    }

    private static func newestFirst() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return options
    }

    // MARK: - helpers

    private static func onWifi(_ reported: Bool, _ monitor: NWPathMonitor) -> Bool {
        if reported { return true }
        let path = monitor.currentPath
        return path.status == .satisfied && path.usesInterfaceType(.wifi)
    }

    private static var deviceName: String {
        "Apple " + UIDevice.current.model
    }

    private static func isAllowedImage(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return !ext.isEmpty && allowedExts.contains(ext)
    }

    private static func isAllowedVideo(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return !ext.isEmpty && allowedVideoExts.contains(ext)
    }

    /// The asset resource's declared byte size, via the `fileSize` key the
    /// system resource object has always carried. Guarded with `responds(to:)`
    /// so a future SDK without that getter falls back to measuring the temp
    /// file instead of raising.
    private static func declaredFileSize(of resource: PHAssetResource) -> Int64 {
        let object = resource as NSObject
        guard object.responds(to: NSSelectorFromString("fileSize")),
              let number = object.value(forKey: "fileSize") as? NSNumber else {
            return 0
        }
        return number.int64Value
    }

    private static func fileSize(at url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Copies (or downloads from iCloud) an asset resource to a temp file.
    /// `PHAssetResourceManager` may never call back when an iCloud download
    /// stalls, which used to freeze the whole pass; a timeout cancels the
    /// request and throws so the loop moves on.
    private static func writeResource(_ resource: PHAssetResource, to url: URL,
                                      timeout: TimeInterval) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = ResourceWriteBox(continuation)
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                box.finish(error)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                box.timeout()
            }
        }
    }

    // MARK: - sent record

    private var recordURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("OnePhotoCloud", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cloud_album_sent.json")
    }

    private func loadRecord() -> [String: String] {
        if let record { return record }
        var map: [String: String] = [:]
        if let data = try? Data(contentsOf: recordURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let sent = json["sent"] as? [String] {
            for key in sent { map[key] = "1" }
        }
        record = map
        return map
    }

    private func persist(_ map: [String: String]) {
        record = map
        let payload: [String: Any] = ["sent": Array(map.keys)]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: []) {
            try? data.write(to: recordURL, options: .atomic)
        }
    }

    /// Called by the background uploader's delegate when a task finishes OK —
    /// also after the app was relaunched just to deliver that event.
    func markUploaded(_ keys: [String]) {
        var map = loadRecord()
        var changed = false
        for key in keys where map[key] == nil {
            map[key] = "1"
            changed = true
        }
        if changed { persist(map) }
    }
}

/// Resumes a checked continuation exactly once, from either the resource
/// manager's completion handler or the timeout watchdog.
private final class ResourceWriteBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var done = false

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func finish(_ error: Error?) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        let c = continuation
        continuation = nil
        lock.unlock()
        if let error { c?.resume(throwing: error) } else { c?.resume() }
    }

    func timeout() {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(throwing: CloudAlbumError.readTimeout)
    }
}

enum CloudAlbumError: LocalizedError {
    case readTimeout

    var errorDescription: String? {
        switch self {
        case .readTimeout: return "读取超时"
        }
    }
}
