//  RootView.swift — bootstrap UI (first-launch download) and the switch to
//  the local site once the pack is on disk.

import SwiftUI

final class SiteHost: ObservableObject {
    let store: SiteStore
    @Published var localURL: URL?
    @Published var errorText: String?
    private var server: LocalSiteServer?

    init(store: SiteStore) {
        self.store = store
    }

    func prepareServer() {
        guard server == nil, localURL == nil, store.phase == .ready else { return }
        do {
            let s = try LocalSiteServer(entries: store.entries, packPath: store.packURL.path)
            let port = try s.start()
            server = s
            localURL = URL(string: "http://127.0.0.1:\(port)/index.html")
        } catch {
            errorText = "无法启动本地站点：\(error.localizedDescription)"
        }
    }
}

struct RootView: View {
    @StateObject private var store: SiteStore
    @StateObject private var host: SiteHost
    @State private var online = false

    init() {
        let s = SiteStore.shared
        _store = StateObject(wrappedValue: s)
        _host = StateObject(wrappedValue: SiteHost(store: s))
    }

    private let paper = Color(red: 0.96, green: 0.96, blue: 0.95)
    private let ink = Color(red: 0.12, green: 0.12, blue: 0.13)
    private let accent = Color(red: 0.93, green: 0.42, blue: 0.26)

    var body: some View {
        ZStack {
            paper.ignoresSafeArea()

            switch store.phase {
            case .checking:
                status(title: "正在准备离线内容", detail: "首次启动需要下载约 224 MB 资源，之后完全离线可用")
            case .downloading(let received, let total):
                downloading(received: received, total: total)
            case .ready:
                if let url = host.localURL {
                    WebShell(url: url, allowedHost: "127.0.0.1")
                        .ignoresSafeArea()
                } else if let err = host.errorText {
                    failure(err, canRetry: false)
                } else {
                    status(title: "正在准备离线内容", detail: "")
                }
            case .failed(let message):
                failure(message, canRetry: true)
            }

            if online {
                WebShell(url: URL(string: "https://polaroid.wenyanwu.com/")!, allowedHost: "polaroid.wenyanwu.com")
                    .ignoresSafeArea()
            }
        }
        .preferredColorScheme(.light)
        .onAppear {
            store.start()
            host.prepareServer()
        }
        .onChange(of: store.phase) { _, phase in
            if phase == .ready { host.prepareServer() }
        }
    }

    // MARK: - pieces

    private var brandMark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white)
                .frame(width: 118, height: 144)
                .shadow(color: .black.opacity(0.16), radius: 16, x: 0, y: 9)
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        Color(red: 0.97, green: 0.77, blue: 0.47),
                        Color(red: 0.93, green: 0.54, blue: 0.36),
                        Color(red: 0.48, green: 0.43, blue: 0.63),
                        Color(red: 0.15, green: 0.22, blue: 0.43),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(.top, 11)
                Spacer(minLength: 0)
            }
            .frame(width: 118, height: 144)
        }
        .frame(width: 126, height: 152)
    }

    private func status(title: String, detail: String) -> some View {
        VStack(spacing: 18) {
            Spacer()
            brandMark
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ink)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.black.opacity(0.48))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 44)
            }
            ProgressView()
                .tint(accent)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func downloading(received: Int64, total: Int64) -> some View {
        let frac: Double = total > 0 ? min(1.0, Double(received) / Double(total)) : 0
        let gotMB = Double(received) / 1_048_576
        let totalMB = Double(total) / 1_048_576
        return VStack(spacing: 20) {
            Spacer()
            brandMark
            Text("正在下载离线内容")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ink)
            Text("首次启动只需下载一次，之后无需联网")
                .font(.system(size: 13))
                .foregroundStyle(Color.black.opacity(0.48))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.08))
                    Capsule()
                        .fill(accent)
                        .frame(width: max(6, geo.size.width * frac))
                }
            }
            .frame(width: 220, height: 7)
            Text(total > 0
                 ? String(format: "%d%%  ·  %.1f / %.0f MB", Int(frac * 100), gotMB, totalMB)
                 : "正在连接服务器…")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.black.opacity(0.45))
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failure(_ message: String, canRetry: Bool) -> some View {
        VStack(spacing: 16) {
            Spacer()
            brandMark
            Text("无法加载页面")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ink)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(Color.black.opacity(0.5))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            if canRetry {
                Button {
                    store.retry()
                } label: {
                    Text("重新下载")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .background(accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Button {
                online = true
            } label: {
                Text("先在线使用")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.black.opacity(0.55))
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
