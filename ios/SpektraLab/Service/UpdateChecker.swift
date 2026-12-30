//  UpdateChecker.swift — "检查更新" against the self-hosted server.
//
//  The server publishes one `latest.json` at `/api/update/latest`. Its top
//  level describes the Android APK (that is what the Android build reads); an
//  optional `ios` object describes the iOS IPA:
//
//      "ios": {
//        "latest_version": "1.3.0",
//        "latest_build": 7,
//        "url": "https://.../download/OnePhoto-ios-1.3.0.ipa",
//        "headline": "...",
//        "changelog": [{"title": "..."}]
//      }
//
//  iOS builds are installed through Sideloadly (re-signed with a personal
//  Apple ID), so the app cannot install the update itself; it shows what is
//  new and opens the download link. When `ios` is absent the server has only
//  an Android release, which means this iOS build is the newest one here.

import Foundation

struct AppUpdate: Identifiable, Sendable {
    let id = UUID()
    let version: String
    let build: Int
    let url: URL?
    let headline: String
    let notes: [String]
}

enum UpdateOutcome: Sendable {
    case latest(version: String)
    case available(AppUpdate)
    case failed(String)
}

@MainActor
final class UpdateChecker: ObservableObject {

    static let shared = UpdateChecker()

    @Published private(set) var isChecking = false
    /// Set only by the automatic check, so the wall can put the notice up.
    @Published var availableUpdate: AppUpdate?

    private var lastAutoCheck: Date?
    private static let autoInterval: TimeInterval = 6 * 3600

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    /// Automatic check on launch / foreground, throttled. Only a newer iOS
    /// build raises the notice; failures stay silent.
    func autoCheck() async {
        let now = Date()
        if let last = lastAutoCheck, now.timeIntervalSince(last) < Self.autoInterval { return }
        lastAutoCheck = now
        let outcome = await check(manual: false)
        if case .available(let update) = outcome {
            availableUpdate = update
        }
    }

    /// Check the server. `manual` is the Settings button: it returns the
    /// outcome to display inline and never raises the wall's auto notice.
    func check(manual: Bool) async -> UpdateOutcome {
        guard !isChecking else { return .latest(version: currentVersion) }
        isChecking = true
        defer { isChecking = false }
        guard let request = OwnServer.request("/api/update/latest",
                                              headers: ["Accept": "application/json"],
                                              timeout: 12) else {
            return .failed("服务器地址无效")
        }
        do {
            let (data, http) = try await OwnServer.data(for: request)
            guard http.statusCode == 200 else {
                DebugSink.note("update", "http \(http.statusCode)")
                return .failed("服务器返回 \(http.statusCode)")
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failed("服务器数据格式不对")
            }
            DebugSink.note("update", "latest.json \(data.count) bytes")
            let currentBuild = self.currentBuild
            if let ios = json["ios"] as? [String: Any] {
                let build = Self.intValue(ios["latest_build"])
                let version = (ios["latest_version"] as? String)
                    ?? (json["latest_version_name"] as? String) ?? "?"
                let headline = (ios["headline"] as? String)
                    ?? (json["headline"] as? String) ?? "One Photo \(version)"
                let notes = Self.parseNotes(ios["changelog"] ?? json["changelog"])
                let urlString = (ios["url"] as? String)
                    ?? (json["manualUrl"] as? String) ?? OwnServer.base + "/download/"
                let update = AppUpdate(version: version,
                                       build: build,
                                       url: URL(string: urlString),
                                       headline: headline,
                                       notes: notes)
                if build > currentBuild {
                    return .available(update)
                }
                return .latest(version: version)
            }
            // No iOS package published yet: the Android release in this file
            // is not installable here, so this build is up to date.
            return .latest(version: currentVersion)
        } catch {
            DebugSink.note("update", "check failed: \(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    private static func intValue(_ raw: Any?) -> Int {
        if let number = raw as? NSNumber { return number.intValue }
        if let text = raw as? String { return Int(text) ?? 0 }
        return 0
    }

    static func parseNotes(_ raw: Any?) -> [String] {
        if let list = raw as? [Any] {
            return list.compactMap { item in
                if let text = item as? String {
                    return text.isEmpty ? nil : text
                }
                guard let dict = item as? [String: Any] else { return nil }
                let title = (dict["title"] as? String) ?? (dict["text"] as? String) ?? ""
                guard !title.isEmpty else { return nil }
                let group = (dict["group"] as? String ?? "").lowercased()
                let prefix: String
                switch group {
                case "added": prefix = "增加 · "
                case "improved": prefix = "优化 · "
                case "fixed": prefix = "修复 · "
                default: prefix = ""
                }
                let detail = (dict["desc"] as? String) ?? (dict["detail"] as? String) ?? ""
                return prefix + title + (detail.isEmpty ? "" : "：\(detail)")
            }
        }
        if let single = raw as? String, !single.isEmpty { return [single] }
        return []
    }
}
