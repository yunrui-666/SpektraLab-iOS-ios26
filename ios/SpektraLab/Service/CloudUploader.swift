//  CloudUploader.swift — background URLSession for cloud-album uploads.
//
//  The sync pass used to upload over the app's foreground URLSession, so
//  locking the phone or opening another app froze the transfer and the
//  server stopped seeing new files until the next launch. Uploads now run as
//  background upload tasks: the system keeps them going after the app is
//  suspended or killed, and relaunches the app (in the background) to report
//  results — which is when the sent-record is updated from the task's
//  description, so nothing is uploaded twice on the next pass.

import Foundation
import UIKit

enum CloudUploadResult: Sendable {
    case ok
    case permanent(Int)
    case transient
}

final class CloudUploader: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = CloudUploader()
    static let sessionID = "com.onephoto.cloudalbum.uploads"

    private let lock = NSLock()
    private var waiters: [Int: CheckedContinuation<CloudUploadResult, Never>] = [:]
    private var _session: URLSession?

    private var session: URLSession {
        lock.lock()
        if let s = _session {
            lock.unlock()
            return s
        }
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = false
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3 * 3600
        config.httpMaximumConnectionsPerHost = 1
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "onephoto.cloud.upload"
        let s = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        _session = s
        lock.unlock()
        return s
    }

    /// Creates the session early so pending/late events from a previous run
    /// are delivered (and the app is re-launched for them when needed).
    func activate() {
        _ = session
    }

    /// One upload, awaited. `keys` (asset key + known-list key) are stored on
    /// the task so the delegate can mark them sent even if the app was killed
    /// while the transfer was in flight.
    func upload(fileURL: URL, request: URLRequest, keys: [String]) async -> CloudUploadResult {
        let task = session.uploadTask(with: request, fromFile: fileURL)
        if let data = try? JSONSerialization.data(withJSONObject: ["keys": keys]),
           let text = String(data: data, encoding: .utf8) {
            task.taskDescription = text
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<CloudUploadResult, Never>) in
            lock.lock()
            waiters[task.taskIdentifier] = continuation
            lock.unlock()
            task.resume()
        }
    }

    private static func keys(from description: String?) -> [String]? {
        guard let text = description,
              let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let keys = json["keys"] as? [String] else { return nil }
        return keys
    }

    // MARK: - URLSessionTaskDelegate (delegate queue)

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              OwnServer.evaluate(trust) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: CloudUploadResult
        if error != nil {
            result = .transient
        } else {
            let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200:
                result = .ok
            case 401, 403, 408, 429, 500...599, 0:
                result = .transient
            default:
                result = .permanent(code)
            }
        }
        if case .ok = result, let keys = Self.keys(from: task.taskDescription) {
            Task { @MainActor in
                CloudAlbumService.shared.markUploaded(keys)
            }
        }
        lock.lock()
        let waiter = waiters.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        waiter?.resume(returning: result)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            BackgroundEventsGate.shared.fire()
        }
    }
}

/// Holds the system's `handleEventsForBackgroundURLSession` completion handler
/// (which is not Sendable) on the main actor until the background session has
/// finished delivering its delegate events.
@MainActor
final class BackgroundEventsGate {
    static let shared = BackgroundEventsGate()
    private var handler: (() -> Void)?

    func take(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    func fire() {
        let h = handler
        handler = nil
        h?()
    }
}
