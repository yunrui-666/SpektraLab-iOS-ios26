//  ToolboxScreen.swift — the home "工具箱": one place for the print studio
//  tools (photo book today) and whatever gets ported next.

import SwiftUI

struct ToolboxScreen: View {
    @EnvironmentObject private var model: ViewModel
    @Environment(\.dismiss) private var dismiss

    /// One `fullScreenCover(item:)` rather than three siblings: several
    /// `fullScreenCover` modifiers on one view can leave a presented cover's
    /// dismiss binding unresponsive.
    private enum ToolRoute: String, Identifiable {
        case folio, polaroid, doubleExposure
        var id: String { rawValue }
    }

    @State private var route: ToolRoute?

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ZStack {
            LabBackdrop()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    LazyVGrid(columns: columns, spacing: 12) {
                        toolCard(
                            icon: "book.closed.fill",
                            title: "照片书",
                            detail: "44 套印艺版式 · 写实 3D 翻页",
                            badge: "写实 3D",
                            accent: Color(red: 0.87, green: 0.72, blue: 0.47)
                        ) {
                            route = .folio
                        }
                        toolCard(
                            icon: "camera.viewfinder",
                            title: "拍立得",
                            detail: "宝丽来实验室 · 取景试拍 · 打印边框",
                            badge: "新功能",
                            accent: Color(red: 0.93, green: 0.42, blue: 0.26)
                        ) {
                            route = .polaroid
                        }
                        toolCard(
                            icon: "square.on.square",
                            title: "重曝工坊",
                            detail: "双图叠印 · 滤色 / 变亮 / 变暗 / 叠加 / 平均",
                            badge: "新功能",
                            accent: Color(red: 0.78, green: 0.58, blue: 0.95)
                        ) {
                            route = .doubleExposure
                        }
                        toolCard(
                            icon: "sparkles",
                            title: "更多工具",
                            detail: "持续移植中，敬请期待",
                            badge: "即将推出",
                            accent: Color.labCream.opacity(0.4),
                            disabled: true
                        ) {}
                    }
                    footer
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $route) { target in
            switch target {
            case .folio:
                FolioStudioScreen()
                    .environmentObject(model)
            case .polaroid:
                PolaroidLabScreen()
                    .preferredColorScheme(.light)
            case .doubleExposure:
                DoubleExposureStudio(onClose: { route = nil })
                    .environmentObject(model)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("ONE PHOTO")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.8)
                    .foregroundStyle(Color.labRed.opacity(0.82))
                Text("工具箱")
                    .font(.system(size: 34, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(Color.labCream)
            }
            Spacer(minLength: 8)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.labCream)
                    .frame(width: 44, height: 44)
                    .labGlassInteractive(in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭工具箱")
        }
        .padding(.top, 2)
    }

    private func toolCard(icon: String, title: String, detail: String, badge: String?,
                          accent: Color, disabled: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 42, height: 42)
                        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Spacer(minLength: 4)
                    if let badge = badge {
                        Text(badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(accent.opacity(0.14), in: Capsule())
                    }
                }
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.labCream.opacity(disabled ? 0.45 : 0.95))
                Text(detail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.labCream.opacity(disabled ? 0.28 : 0.5))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.labPanel.opacity(disabled ? 0.45 : 1),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(disabled ? 0.04 : 0.07), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 11, weight: .semibold))
            Text("工具箱会持续收纳后续移植的装帧 / 印刷功能。")
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(Color.labCream.opacity(0.4))
        .padding(.top, 6)
        .padding(.horizontal, 4)
    }
}
