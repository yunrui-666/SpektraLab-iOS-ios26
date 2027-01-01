//  LocalSiteServer.swift — a tiny HTTP/1.1 server bound to 127.0.0.1.
//
//  Why not `loadFileURL` / a custom WKURLSchemeHandler: the page asks for
//  `window.isSecureContext` before it will open the camera viewfinder, and
//  WebKit only treats http://127.0.0.1 (and https) as a secure context. A
//  custom scheme is not trustworthy, and file:// has no origin. Serving the
//  pack over loopback HTTP gives the page a normal secure origin so
//  getUserMedia, clipboard, IndexedDB and localStorage all behave like they do
//  on the real site.
//
//  The site is stored as one archive (`polaroid.pack`) plus an index of
//  (offset, size) per path, so there are no per-file copies to manage.

import Foundation
import Network

final class LocalSiteServer: @unchecked Sendable {
    /// Fixed first, so the origin (and with it localStorage / IndexedDB) stays
    /// stable across launches; falls back to an ephemeral port if it is busy.
    static let preferredPort: UInt16 = 47831

    private let entries: [String: SiteEntry]
    private let fd: Int32
    private let queue = DispatchQueue(label: "app.onephoto.polaroid.site")
    private var listener: ListenerBox?
    private(set) var port: UInt16 = 0

    init(entries: [String: SiteEntry], packPath: String) throws {
        self.entries = entries
        let descriptor = open(packPath, O_RDONLY)
        guard descriptor >= 0 else {
            throw NSError(domain: "PolaroidSite", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法打开离线资源包"])
        }
        self.fd = descriptor
    }

    deinit {
        if fd >= 0 { close(fd) }
    }

    /// Starts listening and returns the port that was bound.
    func start() throws -> UInt16 {
        var lastError: Error?
        for candidate in [Self.preferredPort, 0] {
            do {
                let bound = try start(on: candidate)
                port = bound
                return bound
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "PolaroidSite", code: 2,
                                   userInfo: [NSLocalizedDescriptionKey: "无法启动本地服务"])
    }

    func stop() {
        listener?.listener?.cancel()
        listener = nil
    }

    private func start(on candidate: UInt16) throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let endpointPort = NWEndpoint.Port(rawValue: candidate) ?? .any
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: endpointPort)
        let l = try NWListener(using: params)
        let state = StartState()
        l.stateUpdateHandler = { s in
            switch s {
            case .ready:
                state.complete(port: state.listener?.port?.rawValue ?? 0, error: nil)
            case .failed(let error):
                state.complete(port: 0, error: error)
            case .cancelled:
                state.complete(port: 0, error: NSError(domain: "PolaroidSite", code: 3))
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] nw in
            guard let self else { nw.cancel(); return }
            let c = Conn(nw)
            c.start(on: self.queue)
            self.process(c, buffer: Data())
        }
        state.listener = l
        l.start(queue: queue)
        if state.sem.wait(timeout: .now() + 4) == .timedOut {
            l.cancel()
            throw NSError(domain: "PolaroidSite", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "启动本地服务超时"])
        }
        if let error = state.error {
            l.cancel()
            throw error
        }
        let bound = state.port
        guard bound > 0 else {
            l.cancel()
            throw NSError(domain: "PolaroidSite", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "本地服务没有绑定端口"])
        }
        listener = ListenerBox(l)
        return bound
    }

    // MARK: - connection handling (all on `queue`)

    private func process(_ c: Conn, buffer: Data) {
        if let (head, rest) = Self.splitRequest(buffer) {
            handle(c, head: head, rest: rest)
            return
        }
        if buffer.count > 128 * 1024 {
            c.send(Data("HTTP/1.1 431 Request Header Fields Too Large\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)) { _ in c.cancel() }
            return
        }
        c.receive { [weak self] data, isComplete, error in
            guard let self else { c.cancel(); return }
            var buf = buffer
            if let data, !data.isEmpty { buf.append(data) }
            if isComplete && error == nil {
                if let (head, rest) = Self.splitRequest(buf) {
                    self.handle(c, head: head, rest: rest)
                } else {
                    c.cancel()
                }
                return
            }
            if error != nil {
                c.cancel()
                return
            }
            self.process(c, buffer: buf)
        }
    }

    private func handle(_ c: Conn, head: Data, rest: Data) {
        guard let text = String(data: head, encoding: .utf8) else {
            c.send(Data("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)) { _ in c.cancel() }
            return
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            c.cancel()
            return
        }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else {
            c.send(Data("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)) { _ in c.cancel() }
            return
        }
        let method = parts[0].uppercased()
        let version = parts.count > 2 ? parts[2] : "HTTP/1.1"
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let keepAlive = version == "HTTP/1.1" && !(headers["connection"]?.lowercased().contains("close") ?? false)

        let rawTarget = parts[1]
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        let decoded = pathOnly.removingPercentEncoding ?? pathOnly
        var key = decoded
        while key.hasPrefix("/") { key.removeFirst() }
        if key.isEmpty { key = "index.html" }

        // The page reports usage/visitors to /api/*; answer locally and close
        // (the POST body is deliberately not read, so the socket is not reused).
        if method == "POST" || key.hasPrefix("api/") || key == "api" {
            let body = Data("{\"ok\":true}".utf8)
            var response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
            response += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var payload = Data(response.utf8)
            payload.append(body)
            c.send(payload) { _ in c.cancel() }
            return
        }

        guard method == "GET" || method == "HEAD" else {
            c.send(Data("HTTP/1.1 405 Method Not Allowed\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)) { _ in c.cancel() }
            return
        }

        guard let entry = entries[key], entry.size > 0 else {
            let body = Data("not found".utf8)
            var response = "HTTP/1.1 404 Not Found\r\nContent-Type: text/plain; charset=utf-8\r\n"
            response += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var payload = Data(response.utf8)
            payload.append(body)
            c.send(payload) { _ in c.cancel() }
            return
        }

        let total = entry.size
        var start: Int64 = 0
        var end: Int64 = total - 1
        var partial = false
        if let rangeHeader = headers["range"], rangeHeader.hasPrefix("bytes="), total > 0 {
            let spec = rangeHeader.dropFirst("bytes=".count).split(separator: ",").first.map(String.init) ?? ""
            let halves = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if halves.count == 2 {
                if halves[0].isEmpty {
                    if let suffix = Int64(halves[1]) {
                        start = max(0, total - suffix)
                        end = total - 1
                        partial = true
                    }
                } else if let s = Int64(halves[0]) {
                    start = s
                    end = halves[1].isEmpty ? total - 1 : min(total - 1, Int64(halves[1]) ?? total - 1)
                    if start >= 0 && start <= end && start < total { partial = true }
                }
            }
            if !partial {
                let body = Data("range not satisfiable".utf8)
                var response = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Type: text/plain\r\n"
                response += "Content-Range: bytes */\(total)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                var payload = Data(response.utf8)
                payload.append(body)
                c.send(payload) { _ in c.cancel() }
                return
            }
        }

        let length = end - start + 1
        var response = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\n"
        response += "Content-Type: \(Self.mimeType(for: key))\r\n"
        response += "Content-Length: \(length)\r\n"
        response += "Accept-Ranges: bytes\r\n"
        if partial { response += "Content-Range: bytes \(start)-\(end)/\(total)\r\n" }
        let isShell = key == "index.html" || key == "lab.js" || key == "lab.css" || key == "arrival.js"
        response += "Cache-Control: \(isShell ? "no-cache" : "public, max-age=31536000, immutable")\r\n"
        response += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"

        let headData = Data(response.utf8)
        if method == "HEAD" {
            c.send(headData) { [weak self] _ in
                guard let self else { c.cancel(); return }
                if keepAlive { self.process(c, buffer: rest) } else { c.cancel() }
            }
            return
        }

        let fileOffset = entry.offset + start
        c.send(headData) { [weak self] error in
            guard let self, error == nil else { c.cancel(); return }
            self.stream(c, offset: fileOffset, length: length) {
                if keepAlive {
                    self.process(c, buffer: rest)
                } else {
                    c.cancel()
                }
            }
        }
    }

    private func stream(_ c: Conn, offset: Int64, length: Int64, then: @escaping @Sendable () -> Void) {
        guard length > 0 else { then(); return }
        let chunkSize = 256 * 1024
        let n = Int(min(Int64(chunkSize), length))
        var data = Data(count: n)
        let got: Int = data.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return pread(fd, base, n, off_t(offset))
        }
        guard got > 0 else {
            c.cancel()
            return
        }
        let payload: Data = got == n ? data : Data(data.prefix(got))
        c.send(payload) { [weak self] error in
            guard let self else { c.cancel(); return }
            if error != nil { c.cancel(); return }
            self.stream(c, offset: offset + Int64(got), length: length - Int64(got), then: then)
        }
    }

    // MARK: - parsing helpers

    private static func splitRequest(_ buffer: Data) -> (head: Data, rest: Data)? {
        let sep = Data([13, 10, 13, 10])
        guard let range = buffer.range(of: sep) else { return nil }
        let head = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
        let rest = buffer.subdata(in: range.upperBound..<buffer.endIndex)
        return (head, rest)
    }

    private static func mimeType(for path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "wasm": return "application/wasm"
        case "webp": return "image/webp"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "ogg": return "audio/ogg"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "xml": return "application/xml"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

/// Sendable wrapper around NWConnection so the server's escaping closures can
/// capture it under strict concurrency.
final class Conn: @unchecked Sendable {
    let nw: NWConnection

    init(_ connection: NWConnection) {
        nw = connection
    }

    func start(on queue: DispatchQueue) {
        nw.start(queue: queue)
    }

    func cancel() {
        nw.cancel()
    }

    func send(_ data: Data, _ done: @escaping @Sendable (NWError?) -> Void) {
        nw.send(content: data, completion: .contentProcessed { error in
            done(error)
        })
    }

    func receive(_ done: @escaping @Sendable (Data?, Bool, NWError?) -> Void) {
        nw.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
            done(data, isComplete, error)
        }
    }
}

private final class ListenerBox: @unchecked Sendable {
    let listener: NWListener?
    init(_ l: NWListener?) { listener = l }
}

private final class StartState: @unchecked Sendable {
    let sem = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var done = false
    private var _port: UInt16 = 0
    private var _error: Error?
    var listener: NWListener?

    func complete(port: UInt16, error: Error?) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        _port = port
        _error = error
        lock.unlock()
        sem.signal()
    }

    var port: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return _port
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return _error
    }
}
