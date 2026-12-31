//  ToolboxScreen.swift — the home "工具箱": one place for the print studio
//  tools (photo book, frames, collage) and whatever gets ported next.

import SwiftUI

struct ToolboxScreen: View {
    @EnvironmentObject private var model: ViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showFolio = false
    @State private var binderyMode: BinderyScreen.Mode? = nil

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
                            showFolio = true
                        }
                        toolCard(
                            icon: "photo.artframe",
                            title: "照片边框",
                            detail: "胶片 / 画廊边框 · EXIF 印字",
                            badge: nil,
                            accent: Color.labCream
                        ) {
                            binderyMode = .frames
                        }
                        toolCard(
                            icon: "square.grid.2x2",
                            title: "拼图",
                            detail: "多图拼图折页 · 手写注记",
                            badge: nil,
                            accent: Color.labCream
                        ) {
                            binderyMode = .collage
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
        .fullScreenCover(isPresented: $showFolio) {
            FolioStudioScreen()
                .environmentObject(model)
        }
        .fullScreenCover(item: $binderyMode) { mode in
            BinderyScreen(sourceIDs: [], initialMode: mode)
                .environmentObject(model)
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
                Text("装帧与印刷工作室 · 照片书 / 边框 / 拼图")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.labCream.opacity(0.48))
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
