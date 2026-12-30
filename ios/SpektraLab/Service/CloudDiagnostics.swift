//  CloudDiagnostics.swift — diagnostic text upload and the weekly device report.
//
//  Two channels to the self-hosted server, both mirrors of the Android build:
//
//  * `DebugSink` posts plain text to `POST /upload?tag=&name=` behind an
//    `x-ref` reference (the same ref shown in every report), and keeps a small
//    ring of recent steps so a diagnostics bundle sent later carries context.
//  * `DeviceReport` sends one JSON document a week (throttled on the last
//    success, retried hourly on failure) with the phone model, OS version, GPU
//    name and the app version, so hardware that nobody here owns shows up in
//    the server's device table. The switch lives in Settings and defaults on.
//    Nothing else is sent: no photo, no file name, no account, no location.

import Foundation
import Metal
import UIKit

enum DebugSink {

    /// Short reference shared by every upload from this launch, so a
    /// screenshot of a report can be matched to its rows.
    static let ref: String = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()

    private static let lock = NSLock()
    private nonisolated(unsafe) static var recent: [String] = []

    /// Remember one step in the ring buffer (max 60 lines).
    static func note(_ tag: String, _ text: String) {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let stamp = String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        let line = "\(stamp) [\(tag)] \(text)"
        lock.lock()
        recent.append(line)
        if recent.count > 60 {
            recent.removeFirst(recent.count - 60)
        }
        lock.unlock()
    }

    /// The recent steps, oldest first, one per line.
    static var ring: String {
        lock.lock()
        defer { lock.unlock() }
        return recent.joined(separator: "\n")
    }

    static func urlEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }

    /// POST a plain-text row. Returns true on a 2xx answer.
    @discardableResult
    static func send(tag: String, name: String = "text.txt", body: String) async -> Bool {
        let clipped = String(body.prefix(120_000))
        guard let request = OwnServer.request(
            "/upload?tag=\(urlEncode(tag))&name=\(urlEncode(name))",
            method: "POST",
            headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "x-ref": ref,
            ],
            timeout: 12) else { return false }
        var mutable = request
        mutable.httpBody = Data(clipped.utf8)
        do {
            let (_, http) = try await OwnServer.data(for: mutable)
            let ok = (200..<300).contains(http.statusCode)
            note(tag, "upload \(ok ? "ok" : "http \(http.statusCode)") · ref=\(ref)")
            return ok
        } catch {
            note(tag, "upload failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Fire-and-forget upload (used from places that must not wait on it).
    static func text(_ tag: String, _ body: String) {
        note(tag, String(body.prefix(240)))
        Task.detached {
            _ = await send(tag: tag, body: body)
        }
    }
}

@MainActor
final class DeviceReport: ObservableObject {

    static let shared = DeviceReport()

    private let defaults = UserDefaults.standard

    /// Settings → 诊断 → 设备诊断上报. Defaults on, like Android.
    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.enabledKey) }
    }

    /// The last answer from the server, shown in Settings so this is not a mystery.
    @Published private(set) var lastAnswer: String

    private static let enabledKey = "onephoto.driver_report_enabled"
    private static let lastKey = "onephoto.driver_report_last"
    private static let tryKey = "onephoto.driver_report_try"
    private static let seenKey = "onephoto.driver_report_seen"
    /// Once a week is enough: a driver changes when the phone updates, not daily.
    private static let interval: TimeInterval = 7 * 24 * 3600
    /// A failed attempt retries in an hour: the first launch is often offline.
    private static let retry: TimeInterval = 3600

    private var running = false

    private init() {
        let store = UserDefaults.standard
        if store.object(forKey: Self.enabledKey) == nil {
            store.set(true, forKey: Self.enabledKey)
        }
        isEnabled = store.bool(forKey: Self.enabledKey)
        lastAnswer = store.string(forKey: Self.seenKey) ?? ""
    }

    /// Hardware identifier, e.g. "iPhone18,1" (the iOS counterpart of
    /// Android's `Build.MODEL`; public API, stable across launches).
    nonisolated static func machineModel() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }

    /// Called at launch and whenever the app returns to the foreground: send
    /// only when the weekly interval has passed since the last success.
    func kickIfDue() {
        guard isEnabled else { return }
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: Self.lastKey)
        let tried = defaults.double(forKey: Self.tryKey)
        if now - last < Self.interval { return }
        if now - tried < Self.retry { return }
        Task { await submit(force: false) }
    }

    /// Send one report now. A failure is silent apart from `lastAnswer`.
    @discardableResult
    func submit(force: Bool) async -> Bool {
        guard !running else { return false }
        if !force && !isEnabled { return false }
        running = true
        defer { running = false }

        let now = Date().timeIntervalSince1970
        defaults.set(now, forKey: Self.tryKey)

        let payload = Self.reportJSON()
        guard var request = OwnServer.request(
            "/report",
            method: "POST",
            headers: ["Content-Type": "application/json; charset=utf-8"],
            timeout: 8) else {
            lastAnswer = "失败 · 地址无效"
            defaults.set(lastAnswer, forKey: Self.seenKey)
            return false
        }
        request.httpBody = Data(payload.utf8)

        do {
            let (_, http) = try await OwnServer.data(for: request)
            let ok = (200..<300).contains(http.statusCode)
            if ok {
                defaults.set(now, forKey: Self.lastKey)
            }
            let line = "\(http.statusCode) · \(ok ? "已上报" : "未上报")"
            lastAnswer = line
            defaults.set(line, forKey: Self.seenKey)
            DebugSink.note("driver-report", "\(line)\n\(payload)")
            return ok
        } catch {
            let line = "失败 · \(error.localizedDescription)"
            lastAnswer = line
            defaults.set(line, forKey: Self.seenKey)
            DebugSink.note("driver-report", "\(line)\n\(payload)")
            return false
        }
    }

    /// The JSON document. Field names follow the Android report so the
    /// server's device table records both platforms in one shape.
    private static func reportJSON() -> String {
        let gpu = MTLCreateSystemDefaultDevice()?.name ?? "Apple GPU"
        let system = "iOS " + UIDevice.current.systemVersion
        let machine = machineModel()
        let payload: [String: String] = [
            "brand": "Apple",
            "model": machine,
            "android": system, // server's OS column
            "platform": "ios",
            "sdk": UIDevice.current.systemVersion,
            "device": machine,
            "gpu": gpu,
            "driver": "Metal",
            "app": "One Photo",
            "app_code": OwnServer.buildText,
            "ref": DebugSink.ref,
            "ts": String(Int(Date().timeIntervalSince1970)),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
