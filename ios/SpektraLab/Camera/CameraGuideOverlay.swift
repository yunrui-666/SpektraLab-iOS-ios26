//  CameraGuideOverlay.swift — first-run spotlight guide for the camera (M4).
//
//  Four stops walk through the new rangefinder: the viewfinder card, the
//  unified roll shelf, the tool capsules and the shutter. The camera is dimmed
//  with an even-odd cut-out around the control being explained, an amber ring
//  marks it, and a short tip card floats next to it. Shown once (tracked in
//  UserDefaults); "跳过" dismisses at any step.

import SwiftUI

struct CameraGuideOverlay: View {
    let size: CGSize
    let cardRect: CGRect
    let shelfRect: CGRect
    let toolsRect: CGRect
    let shutterRect: CGRect
    @Binding var step: Int
    let onFinish: () -> Void

    private let amber = Color(red: 0.84, green: 0.66, blue: 0.33)

    private struct Tip {
        let title: String
        let detail: String
    }

    private let tips: [Tip] = [
        Tip(title: "3:4 取景框",
            detail: "所见即所得：画面比例与拍出的照片一致，点按对焦、双指变焦都在这块卡片里。"),
        Tip(title: "统一胶卷架",
            detail: "直出、暗房胶片、特调 LUT 和 47 款 Fotufilm 银盐卷都在这一条卷架上，左右滑动挑选，上方可按分类/收藏/搜索。"),
        Tip(title: "工具胶囊",
            detail: "色温、移轴、对比、双曝、片边、实况/连拍/RAW、手势与风格库都收在这排胶囊里。"),
        Tip(title: "快门与模式",
            detail: "琥珀环大快门；下方切换 视频 / 照片 / 实况，左下看相册，右下翻转镜头。")
    ]

    private var focusRect: CGRect {
        switch step {
        case 0: return cardRect
        case 1: return shelfRect
        case 2: return toolsRect
        default: return shutterRect
        }
    }

    private var currentTip: Tip {
        tips[min(max(step, 0), tips.count - 1)]
    }

    private var isLast: Bool { step >= tips.count - 1 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Dim everything except the highlighted control.
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRoundedRect(in: focusRect.insetBy(dx: -4, dy: -4),
                                    cornerSize: CGSize(width: 22, height: 22))
            }
            .fill(Color.black.opacity(0.74), style: FillStyle(eoFill: true))
            .ignoresSafeArea()

            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(amber, lineWidth: 2)
                .frame(width: focusRect.insetBy(dx: -4, dy: -4).width,
                       height: focusRect.insetBy(dx: -4, dy: -4).height)
                .position(x: focusRect.midX, y: focusRect.midY)
                .allowsHitTesting(false)

            tipCard
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onTapGesture { advance() }
    }

    private var tipCard: some View {
        let cardWidth = min(size.width - 44, 420)
        let above = focusRect.midY > size.height * 0.52
        let rawY = above ? focusRect.minY - 150 : focusRect.maxY + 16
        let y = min(max(rawY, 12), max(size.height - 170, 12))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("引导 \(step + 1)/\(tips.count)")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(amber)
                Text(currentTip.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
                Button("跳过") { onFinish() }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .buttonStyle(.plain)
            }
            Text(currentTip.detail)
                .font(.system(size: 12, weight: .medium))
                .lineSpacing(3)
                .foregroundStyle(.white.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button {
                    advance()
                } label: {
                    Text(isLast ? "开始拍摄" : "下一步")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .background(amber, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: cardWidth, alignment: .leading)
        .background(Color(red: 0.09, green: 0.09, blue: 0.10),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
        .position(x: size.width / 2, y: y + 75)
    }

    private func advance() {
        if isLast {
            onFinish()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { step += 1 }
        }
    }
}
