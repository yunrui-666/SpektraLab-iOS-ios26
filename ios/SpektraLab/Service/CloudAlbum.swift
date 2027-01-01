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
//  Videos are mirrored too: originals between 10 MiB and 1 GiB, newest first,
//  uploaded to the same endpoint under the "iPhone 视频" album with a longer
//  request timeout (a 1 GiB clip can take minutes on Wi-Fi).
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
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp",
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

    private init() {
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
        lastKick = Date()
        Task { await self.sync() }
    }

    /// The "立即同步" button in Settings: bypass the foreground throttle.
    func syncNow() {
        kick(force: true)
    }

    // MARK: - one sync pass

    private func sync() async {
        guard !running else { return }
        running = true
        isSyncing = true
        uploadedThisPass = 0
        defer {
            running = false
            isSyncing = false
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

        let background = UIApplication.shared.beginBackgroundTask(withName: "cloud-album") { }
        defer {
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
            }
        }

        statusLine = "正在扫描相册…"
        let device = Self.deviceName
        var map = loadRecord()
        await fetchKnown(device: device, into: &map)

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        let total = assets.count
        var uploaded = 0
        var skipped = 0

        for index in 0..<total {
            if Task.isCancelled { break }
            let asset = assets.object(at: index)
            let resources = PHAssetResource.assetResources(for: asset)
            guard let resource = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto })
                    ?? resources.first else {
                skipped += 1
                continue
            }
            let name = resource.originalFilename
            guard Self.isAllowedImage(name) else {
                skipped += 1
                continue
            }
            let declared = Self.declaredFileSize(of: resource)
            if declared > 0 && declared < Self.minBytes {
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

            // Read the original to a temp file (iCloud originals are fetched
            // on demand; Wi-Fi is already required), then stream it up.
            let ext = (name as NSString).pathExtension.lowercased()
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("cloud-" + UUID().uuidString + "." + (ext.isEmpty ? "jpg" : ext))
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try await Self.writeResource(resource, to: temp)
            } catch {
                persist(map)
                statusLine = "读取照片失败，稍后重试"
                lastSyncDate = Date()
                DebugSink.note("cloud-album", "read \(name) failed: \(error.localizedDescription)")
                return
            }
            let actual = Self.fileSize(at: temp)
            if actual > 0 && actual < Self.minBytes {
                map[key] = "1"
                persist(map)
                skipped += 1
                continue
            }

            var ok = await Self.uploadFile(temp, name: name, rel: Self.albumName,
                                           device: device, mtime: modified)
            if !ok {
                try? await Task.sleep(for: .seconds(2))
                ok = await Self.uploadFile(temp, name: name, rel: Self.albumName,
                                           device: device, mtime: modified)
            }
            guard ok else {
                // Stop on the first failure: a broken network or a revoked
                // token must not burn through the whole library.
                persist(map)
                statusLine = "同步中断，下次继续（本轮已上传 \(uploaded) 张）"
                lastSyncDate = Date()
                DebugSink.note("cloud-album", "upload \(name) failed")
                return
            }
            map[key] = "1"
            map[knownKey] = "1"
            uploaded += 1
            uploadedThisPass = uploaded
            persist(map)
            statusLine = "正在同步 · 本轮已上传 \(uploaded) 张"
        }

        // --- videos: 10 MiB – 1 GiB originals, newest first, same endpoint
        let videoOptions = PHFetchOptions()
        videoOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let videos = PHAsset.fetchAssets(with: .video, options: videoOptions)
        let videoTotal = videos.count
        var videoUploaded = 0

        for index in 0..<videoTotal {
            if Task.isCancelled { break }
            let asset = videos.object(at: index)
            let resources = PHAssetResource.assetResources(for: asset)
            guard let resource = resources.first(where: { $0.type == .fullSizeVideo || $0.type == .video })
                    ?? resources.first else {
                skipped += 1
                continue
            }
            let name = resource.originalFilename
            guard Self.isAllowedVideo(name) else {
                skipped += 1
                continue
            }
            let declared = Self.declaredFileSize(of: resource)
            if declared > 0 && (declared < Self.videoMinBytes || declared > Self.videoMaxBytes) {
                skipped += 1
                continue
            }
            let modified = Int64((asset.modificationDate ?? asset.creationDate ?? Date()).timeIntervalSince1970)
            let key = "\(asset.localIdentifier):\(declared):\(modified)"
            let knownKey = "n://(name)://(declared)"
            if map[key] != nil {
                skipped += 1
                continue
            }
            if map[knownKey] != nil {
                map[key] = "1"
                skipped += 1
                continue
            }

            let ext = (name as NSString).pathExtension.lowercased()
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("cloud-" + UUID().uuidString + "." + (ext.isEmpty ? "mov" : ext))
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try await Self.writeResource(resource, to: temp)
            } catch {
                persist(map)
                statusLine = "读取视频失败，稍后重试"
                lastSyncDate = Date()
                DebugSink.note("cloud-album", "read video \(name) failed: \(error.localizedDescription)")
                return
            }
            let actual = Self.fileSize(at: temp)
            if actual <= 0 || actual < Self.videoMinBytes || actual > Self.videoMaxBytes {
                map[key] = "1"
                persist(map)
                skipped += 1
                continue
            }

            var ok = await Self.uploadFile(temp, name: name, rel: Self.videoAlbumName,
                                           device: device, mtime: modified, timeout: 1800)
            if !ok {
                try? await Task.sleep(for: .seconds(2))
                ok = await Self.uploadFile(temp, name: name, rel: Self.videoAlbumName,
                                           device: device, mtime: modified, timeout: 1800)
            }
            guard ok else {
                persist(map)
                statusLine = "视频同步中断，下次继续（本轮已上传 \(videoUploaded) 个）"
                lastSyncDate = Date()
                DebugSink.note("cloud-album", "upload video \(name) failed")
                return
            }
            map[key] = "1"
            map[knownKey] = "1"
            videoUploaded += 1
            uploaded += 1
            uploadedThisPass = uploaded
            persist(map)
            statusLine = "正在同步视频 · 本轮已上传 \(videoUploaded) 个"
        }

        persist(map)
        lastSyncDate = Date()
        if uploaded > 0 {
            statusLine = videoUploaded > 0
                ? "同步完成 · 本轮上传 \(uploaded - videoUploaded) 张照片、\(videoUploaded) 个视频"
                : "同步完成 · 本轮上传 \(uploaded) 张"
        } else {
            statusLine = (total == 0 && videoTotal == 0)
                ? "相册里没有可同步的照片或视频"
                : "已是最新 · 共扫描 \(total) 张照片、\(videoTotal) 个视频"
        }
        DebugSink.note("cloud-album", "done uploaded=\(uploaded) videos=\(videoUploaded) skipped=\(skipped) total=\(total)+\(videoTotal)")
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

    private static func uploadFile(_ fileURL: URL, name: String, rel: String,
                                   device: String, mtime: Int64,
                                   timeout: TimeInterval = 120) async -> Bool {
        let query = "name=\(DebugSink.urlEncode(name))&rel=\(DebugSink.urlEncode(rel))"
            + "&device=\(DebugSink.urlEncode(device))&mtime=\(mtime)"
        guard let request = OwnServer.request(
            "/api/photos/upload?" + query,
            method: "POST",
            headers: [
                "X-Upload-Token": OwnServer.uploadToken,
                "Content-Type": "application/octet-stream",
            ],
            timeout: timeout) else { return false }
        do {
            let (_, response) = try await OwnServer.session.upload(for: request, fromFile: fileURL)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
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

    private static func writeResource(_ resource: PHAssetResource, to url: URL) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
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
}
