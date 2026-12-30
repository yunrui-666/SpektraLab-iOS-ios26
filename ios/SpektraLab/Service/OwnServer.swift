//  OwnServer.swift — the self-hosted One Photo backend.
//
//  The same server the Android build talks to: https://123.56.13.217. It
//  serves an IP certificate issued by Caddy's local root CA (the domain is not
//  ICP-filed, and the gateway resets TLS handshakes that carry a domain SNI),
//  so there is no system trust anchor for it. The root certificate from the
//  Android build (`res/raw/onephoto_ca.pem`) is embedded here and the app
//  pins it: only a chain that terminates at that CA is accepted.
//
//  Info.plist also carries an ATS exception for the host; URLSession still
//  evaluates its own trust through `TrustDelegate`, so the pinning is the
//  check that actually decides.

import Foundation
import Security

enum OwnServer {

    /// The server address. Kept in one place; every cloud feature builds its
    /// URL through `url(_:)`.
    static let base = "https://123.56.13.217"

    /// Cloud-album upload token (`X-Upload-Token`), the same one the Android
    /// build injects. A token that were empty would switch the cloud album
    /// off, mirroring Android's "compiled out when no token" behaviour.
    static let uploadToken = "75c7e9be4b9840e4ab7a6312f8427728"

    /// "1.3.0 (7)" — the app version as the server and diagnostics see it.
    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let name = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(name) (\(build))"
    }

    /// The build number alone, for the short `app_code` field.
    static var buildText: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    static func url(_ path: String) -> URL? {
        let full = (path.hasPrefix("/") || path.isEmpty) ? base + path : base + "/" + path
        return URL(string: full)
    }

    // MARK: - pinned trust

    /// Caddy local root CA ("Caddy Local Authority - 2026 ECC Root"), copied
    /// from the Android build's `res/raw/onephoto_ca.pem`.
    private static let rootPEM = """
    -----BEGIN CERTIFICATE-----
    MIIBojCCAUmgAwIBAgIQVuALNvSWt/MwUl+u7C2rSjAKBggqhkjOPQQDAjAwMS4w
    LAYDVQQDEyVDYWRkeSBMb2NhbCBBdXRob3JpdHkgLSAyMDI2IEVDQyBSb290MB4X
    DTI2MTIyOTEwMjQyOVoXDTM2MTEwNjEwMjQyOVowMDEuMCwGA1UEAxMlQ2FkZHkg
    TG9jYWwgQXV0aG9yaXR5IC0gMjAyNiBFQ0MgUm9vdDBZMBMGByqGSM49AgEGCCqG
    SM49AwEHA0IABPx0p2UCkjsObkkpRPupn8PrtxqUAfNhvktSIXTErE3tdDmXbZxE
    DGuReOuOF86SxE+l5KNkSBiQ/8Nq194ZGbGjRTBDMA4GA1UdDwEB/wQEAwIBBjAS
    BgNVHRMBAf8ECDAGAQH/AgEBMB0GA1UdDgQWBBQ96aEb86G2hd5fGDUIVmyu9rFM
    sjAKBggqhkjOPQQDAgNHADBEAiArkRKJkb+wSNP3i52KMjNxEiR9rKE1vo3adSps
    4gI5ywIgBNT+dxH6QouyENLYhpZtvtEObn4tp7wMWadjfgO5FIw=
    -----END CERTIFICATE-----
    """

    private static let rootCertificates: [SecCertificate] = {
        let body = rootPEM.split(separator: "\n")
            .filter { !$0.hasPrefix("-----") }
            .joined()
        guard let der = Data(base64Encoded: body),
              let cert = SecCertificateCreateWithData(nil, der as CFData) else {
            return []
        }
        return [cert]
    }()

    /// Evaluate a server trust against the embedded root CA only.
    static func evaluate(_ trust: SecTrust) -> Bool {
        guard !rootCertificates.isEmpty else { return false }
        SecTrustSetAnchorCertificates(trust, rootCertificates as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// The shared session. Its delegate answers the server-trust challenge
    /// with the pinned CA instead of the system anchor list.
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 1800
        config.waitsForConnectivity = true
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config,
                          delegate: TrustDelegate(),
                          delegateQueue: nil)
    }()

    static func request(_ path: String,
                        method: String = "GET",
                        headers: [String: String] = [:],
                        timeout: TimeInterval = 20) -> URLRequest? {
        guard let url = url(path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("OnePhoto-iOS/\(versionText)", forHTTPHeaderField: "User-Agent")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    /// Send a request and return the body plus the HTTP response.
    static func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

/// Answers the server-trust challenge with the embedded Caddy root CA.
final class TrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if OwnServer.evaluate(trust) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
