//  PolaroidLabScreen.swift — the "拍立得" tool inside the One Photo toolbox.
//  The offline site pack is bundled in the app (SiteStore reads it straight
//  from the bundle; the download path remains only as a fallback). Embedded
//  as a full-screen cover, so the web shell draws its own floating back
//  arrow, shown only on the site's 机型 home screen.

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
        let packPath = store.activePackPath
        guard !packPath.isEmpty else {
            errorText = "离线资源不存在"
            return
        }
        do {
            let s = try LocalSiteServer(entries: store.entries, packPath: packPath)
            let port = try s.start()
            server = s
            localURL = URL(string: "http://127.0.0.1:\(port)/index.html")
        } catch {
            errorText = "无法启动本地站点：\(error.localizedDescription)"
        }
    }
}

struct PolaroidLabScreen: View {
    /// Optional legacy hook; the screen also dismisses itself through the
    /// environment, so both a closure and a `fullScreenCover` binding work.
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store: SiteStore
    @StateObject private var host: SiteHost

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        let s = SiteStore.shared
        _store = StateObject(wrappedValue: s)
        _host = StateObject(wrappedValue: SiteHost(store: s))
    }

    private let paper = Color(red: 0.96, green: 0.96, blue: 0.95)
    private let ink = Color(red: 0.12, green: 0.12, blue: 0.13)
    private let accent = Color(red: 0.93, green: 0.42, blue: 0.26)

    private var hasWebShell: Bool {
        store.phase == .ready && host.localURL != nil
    }

    private func close() {
        onClose?()
        dismiss()
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            paper.ignoresSafeArea()

            content

            // While the site is still preparing there is no web shell to
            // draw the exit arrow, so the loading / error screen carries its
            // own. Once the page is up the shell owns the arrow (and shows it
            // only on the site's 机型 home screen).
            if !hasWebShell {
                closeButton
                    .padding(.leading, 12)
                    .padding(.top, 8)
            }
        }
        .preferredColorScheme(.light)
        .onAppear {
            // The site is a WebGL camera lab; free the photo-book bitmap
            // caches first so the camera pipeline has headroom.
            FolioImageCache.shared.removeAll()
            FolioRenderCache.shared.removeAll()
            store.start()
            host.prepareServer()
        }
        .onChange(of: store.phase) { _, phase in
            if phase == .ready { host.prepareServer() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.phase {
        case .checking:
            status(title: "正在准备内容", detail: "离线资源已内置在应用里，马上就好")
        case .downloading(let received, let total):
            downloading(received: received, total: total)
        case .ready:
            if let url = host.localURL {
                WebShell(url: url, allowedHost: "127.0.0.1", onBack: { close() })
                    .ignoresSafeArea()
            } else if let err = host.errorText {
                failure(err, canRetry: false)
            } else {
                status(title: "正在准备内容", detail: "")
            }
        case .failed(let message):
            failure(message, canRetry: true)
        }
    }

    // MARK: - pieces

    /// Floating back control for the loading / error states: the page has no
    /// native navigation bar, so the shell draws its own arrow-only exit.
    /// It sits inside the safe area, clear of the status bar, so the tap
    /// always reaches the button.
    private var closeButton: some View {
        Button(action: { close() }) {
            Image(systemName: "chevron.left")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Color.black.opacity(0.56), in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.28), radius: 10, x: 0, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("返回工具箱")
    }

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
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
