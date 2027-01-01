//  SettingsView.swift — settings: updates, diagnostics, feedback and the app
//  version. Reached by the gear on the photo wall.
//
//  Everything here talks to the self-hosted One Photo server through
//  `OwnServer`; the wording and behaviour mirror the Android build's settings
//  entries (云相册 status, 检查更新, 设备诊断上报, 问题反馈 with the same
//  WeChat / QQ accounts).

import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var model: ViewModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var device = DeviceReport.shared
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var cloud = CloudAlbumService.shared

    @State private var checking = false
    @State private var checkOutcome: UpdateOutcome?
    @State private var uploading = false
    @State private var uploadNote: String?
    @State private var manualReport = false
    @State private var copyNote: String?

    var body: some View {
        ZStack {
            LabBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    cloudCard
                    updateCard
                    diagnosticsCard
                    feedbackCard
                    footer
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ONE PHOTO")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.8)
                    .foregroundStyle(Color.labRed.opacity(0.82))
                Text("设置")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color.labCream)
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.labCream)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭设置")
        }
        .padding(.bottom, 4)
    }

    // MARK: - cloud album

    private var cloudCard: some View {
        card("云相册同步", symbol: "icloud.and.arrow.up") {
            HStack(spacing: 8) {
                Text(cloud.statusLine)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.labCream.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if cloud.isSyncing {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.labCream)
                }
            }
            if cloud.uploadedThisPass > 0 || cloud.lastSyncDate != nil {
                HStack(spacing: 6) {
                    if cloud.uploadedThisPass > 0 {
                        Text("本轮已上传 \(cloud.uploadedThisPass) 项")
                    }
                    if let d = cloud.lastSyncDate {
                        Text("上次同步 \(d.formatted(date: .omitted, time: .shortened))")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                pillButton("立即同步", symbol: "arrow.clockwise", busy: cloud.isSyncing) {
                    cloud.syncNow()
                }
            }
            note("自动上传照片与视频（视频 10MB–1GB），按拍摄时间从新到旧，仅在 Wi‑Fi 下进行；请保持 App 在前台，切到后台会被系统暂停。")
        }
    }

    // MARK: - updates

    private var updateCard: some View {
        card("更新", symbol: "arrow.down.circle") {
            HStack {
                Text("当前版本")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.labCream.opacity(0.85))
                Spacer()
                Text("\(updates.currentVersion) (\(updates.currentBuild))")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.labCream)
            }
            HStack(spacing: 10) {
                pillButton("检查更新", symbol: "arrow.clockwise", busy: checking) {
                    Task { @MainActor in await runCheck() }
                }
                if checking {
                    Text("正在检查…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let outcome = checkOutcome {
                outcomeView(outcome)
            }
        }
    }

    @ViewBuilder
    private func outcomeView(_ outcome: UpdateOutcome) -> some View {
        switch outcome {
        case .latest(let version):
            Label("当前已是最新版本（\(version)）", systemImage: "checkmark.seal.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.green.opacity(0.9))
        case .failed(let why):
            Label("检查失败：\(why)", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.labRed)
        case .available(let update):
            VStack(alignment: .leading, spacing: 7) {
                Text(update.headline)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.labCream)
                ForEach(update.notes.indices, id: \.self) { index in
                    Text("· \(update.notes[index])")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.labCream.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let url = update.url {
                    Button {
                        UIApplication.shared.open(url)
                    } label: {
                        Label("下载 \(update.version)（\(update.build)）", systemImage: "arrow.down.to.line")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(Color.labRed, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                note("iOS 版需下载 IPA 后用 Sideloadly 重签安装；已安装的版本不会被自动替换。")
            }
            .padding(.top, 2)
        }
    }

    // MARK: - diagnostics

    private var diagnosticsCard: some View {
        card("诊断", symbol: "stethoscope") {
            Toggle(isOn: $device.isEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("设备诊断上报")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.labCream)
                    Text("每周一次上报机型、系统版本、GPU 与应用版本")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .tint(Color.labRed)

            note("仅用于排查引擎兼容性，不含照片、文件名、账号或位置信息。")

            HStack(spacing: 10) {
                pillButton("立即上报", symbol: "paperplane", busy: manualReport) {
                    Task { @MainActor in
                        manualReport = true
                        await DeviceReport.shared.submit(force: true)
                        manualReport = false
                    }
                }
                pillButton("上传诊断日志", symbol: "square.and.arrow.up", busy: uploading) {
                    Task { @MainActor in await uploadDiagnostics() }
                }
            }
            if !device.lastAnswer.isEmpty {
                Text("上次上报：\(device.lastAnswer)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let uploadNote {
                Text(uploadNote)
                    .font(.caption2)
                    .foregroundStyle(Color.labCream.opacity(0.82))
            }
        }
    }

    // MARK: - feedback

    private var feedbackCard: some View {
        card("问题反馈", symbol: "bubble.left.and.bubble.right") {
            note("使用中遇到问题或有建议，直接联系 One Photo 作者；也可以长按识别下面的二维码。")
            HStack(alignment: .top, spacing: 12) {
                contactTile(title: "微信", account: "chenwy810", imageName: "WechatQR")
                contactTile(title: "QQ", account: "920887047", imageName: "QQQR")
            }
            if let copyNote {
                Text(copyNote)
                    .font(.caption2)
                    .foregroundStyle(Color.green.opacity(0.9))
            }
        }
    }

    private func contactTile(title: String, account: String, imageName: String) -> some View {
        VStack(spacing: 6) {
            Group {
                if let image = UIImage(named: imageName) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                        .overlay {
                            Image(systemName: "qrcode")
                                .font(.system(size: 26))
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 104, height: 104)
            .padding(5)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text("\(title) · \(account)")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Button {
                UIPasteboard.general.string = account
                copyNote = "已复制\(title)号：\(account)"
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if copyNote?.contains(account) == true {
                        copyNote = nil
                    }
                }
            } label: {
                Text("复制\(title)号")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.labCream)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - footer

    private var footer: some View {
        VStack(spacing: 4) {
            Text("One Photo \(OwnServer.versionText)")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.6))
            Text("基于 SpektraLab 的 GPL-3.0 修改版")
                .font(.system(size: 9.5))
                .foregroundStyle(Color.labCream.opacity(0.35))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 4)
    }

    // MARK: - building blocks

    private func card<Content: View>(_ title: String, symbol: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .bold))
                Text(title)
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.6)
            }
            .foregroundStyle(Color.labCream.opacity(0.72))
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.labPanel.opacity(0.72),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(Color.labCream.opacity(0.48))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pillButton(_ title: String, symbol: String?, busy: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.labCream)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color.labCream)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Color.white.opacity(0.09), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - actions

    private func runCheck() async {
        checking = true
        checkOutcome = nil
        defer { checking = false }
        checkOutcome = await updates.check(manual: true)
    }

    private func uploadDiagnostics() async {
        uploading = true
        uploadNote = nil
        defer { uploading = false }
        let body = diagnosticsBundle()
        let ok = await DebugSink.send(tag: "diagnostics", name: "diagnostics.txt", body: body)
        uploadNote = ok ? "已上传诊断日志 · ref \(DebugSink.ref)" : "上传失败，请检查网络后重试"
    }

    private func diagnosticsBundle() -> String {
        [
            "One Photo iOS \(OwnServer.versionText)",
            "ref=\(DebugSink.ref)",
            "device=\(DeviceReport.machineModel()) · \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "--- engine ---",
            model.diagnostics,
            "device report: \(device.lastAnswer)",
            "--- recent steps ---",
            DebugSink.ring,
        ].joined(separator: "\n")
    }
}

/// The "发现新版本" notice raised by the automatic launch check.
struct UpdateNoticeSheet: View {
    let update: AppUpdate
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            LabBackdrop()
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("发现新版本")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.4)
                            .foregroundStyle(Color.labRed.opacity(0.85))
                        Text("One Photo \(update.version) (\(update.build))")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Color.labCream)
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.labCream)
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.08), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                if !update.headline.isEmpty {
                    Text(update.headline)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.labCream)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(update.notes.indices, id: \.self) { index in
                            HStack(alignment: .top, spacing: 7) {
                                Circle()
                                    .fill(Color.labRed.opacity(0.8))
                                    .frame(width: 4, height: 4)
                                    .padding(.top, 6)
                                Text(update.notes[index])
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color.labCream.opacity(0.86))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)

                Text("iOS 版需下载 IPA 后用 Sideloadly 重签安装；已安装的版本不会被自动替换。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.labCream.opacity(0.5))

                HStack(spacing: 10) {
                    Button {
                        if let url = update.url {
                            UIApplication.shared.open(url)
                        }
                        dismiss()
                    } label: {
                        Text("前往下载")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(Color.labRed, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(update.url == nil)

                    Button {
                        dismiss()
                    } label: {
                        Text("稍后")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.labCream)
                            .frame(width: 84)
                            .frame(height: 42)
                            .background(Color.white.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
            .frame(maxWidth: 420)
            .background(Color.labPanel.opacity(0.92),
                        in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            }
            .padding(.horizontal, 18)
        }
        .preferredColorScheme(.dark)
    }
}
