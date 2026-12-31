//  ColorGradeSheet.swift — HSL mixer, tone curve and histogram.
//
//  Everything here feeds `PostGrade`: it runs after the engine has developed
//  the print, inside the same sRGB working space as the style LUTs.

import SwiftUI

struct ColorGradeSheet: View {
    @ObservedObject var model: ViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var band: HSLBand = .red

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    histogramSection
                    hslSection
                    curveSection
                    Button {
                        model.resetColorGrade()
                    } label: {
                        Text("重置 HSL 与曲线")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.labCream)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color.white.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
            }
            .background(Color.labInk.ignoresSafeArea())
            .navigationTitle("色彩分级")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .tint(Color.labRed)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationBackground(Color.labInk)
    }

    // MARK: - histogram

    private var histogramSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("直方图", systemImage: "chart.bar")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.labCream)
            HistogramView(histogram: model.histogram)
                .frame(height: 84)
            Text("来自当前渲染结果 · R / G / B 通道叠加")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.white.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.075), lineWidth: 1)
        }
    }

    // MARK: - HSL

    private var hslSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("HSL 色彩混合", systemImage: "paintpalette")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.labCream)
            Text("按 8 个色段单独调整色相、饱和度与明度，作用在渲染完成的画面上。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(HSLBand.allCases) { item in
                        Button {
                            band = item
                        } label: {
                            Text(item.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(band == item ? Color.labInk : Color.labCream.opacity(0.85))
                                .padding(.horizontal, 13)
                                .frame(height: 30)
                                .background(band == item ? Color.labCream : Color.white.opacity(0.08),
                                            in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.title)色段")
                    }
                }
            }

            gradeSlider(title: "色相", value: Binding(
                get: { model.hslValue(band, channel: "hue") },
                set: { model.setHSL(band, channel: "hue", value: $0) }),
                        range: -1...1, format: { String(format: "%+.0f", $0 * 60) })
            gradeSlider(title: "饱和度", value: Binding(
                get: { model.hslValue(band, channel: "sat") },
                set: { model.setHSL(band, channel: "sat", value: $0) }),
                        range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
            gradeSlider(title: "明度", value: Binding(
                get: { model.hslValue(band, channel: "lum") },
                set: { model.setHSL(band, channel: "lum", value: $0) }),
                        range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
        }
        .padding(14)
        .background(Color.white.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.075), lineWidth: 1)
        }
    }

    // MARK: - tone curve

    private var curveSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("色调曲线", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.labCream)
            Text("黑位到白位的 5 点响应曲线，三段之间线性插值。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            CurvePreview(curve: model.curve)
                .frame(height: 110)
                .padding(.vertical, 4)
            ForEach(0..<ToneCurve.pointCount, id: \.self) { index in
                gradeSlider(title: ToneCurve.titles[index],
                            value: Binding(
                                get: { model.curve.indices.contains(index) ? model.curve[index] : 0 },
                                set: { model.setCurvePoint(index, value: $0) }),
                            range: -0.5...0.5,
                            format: { String(format: "%+.2f", $0) })
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.075), lineWidth: 1)
        }
    }

    private func gradeSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>,
                             format: @escaping (Double) -> String) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title).font(.footnote).foregroundStyle(Color.labCream.opacity(0.9))
                Spacer()
                Text(format(value.wrappedValue))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .tint(Color.labRed)
        }
    }
}

/// The 32-bin RGB histogram of the rendered print.
struct HistogramView: View {
    let histogram: PostGrade.Histogram

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.28))
                if histogram.isUsable {
                    channel(histogram.r, color: Color(red: 0.96, green: 0.27, blue: 0.24), size: geo.size)
                    channel(histogram.g, color: Color(red: 0.38, green: 0.82, blue: 0.48), size: geo.size)
                    channel(histogram.b, color: Color(red: 0.35, green: 0.56, blue: 0.95), size: geo.size)
                } else {
                    Text("暂无直方图")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func channel(_ bins: [Float], color: Color, size: CGSize) -> some View {
        Path { path in
            let n = bins.count
            guard n > 1 else { return }
            let step = size.width / CGFloat(n - 1)
            path.move(to: CGPoint(x: 0, y: size.height))
            for (i, v) in bins.enumerated() {
                let y = size.height * (1 - CGFloat(min(max(v, 0), 1))) * 0.92
                path.addLine(to: CGPoint(x: CGFloat(i) * step, y: y))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
        }
        .fill(color.opacity(0.34))
        .blendMode(.plusLighter)
    }
}

/// The 5-point curve drawn on a small grid.
struct CurvePreview: View {
    let curve: [Double]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.28))
                Path { path in
                    for i in 1..<4 {
                        let x = w * CGFloat(i) / 4
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: h))
                        let y = h * CGFloat(i) / 4
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
                Path { path in
                    let steps = 48
                    for s in 0...steps {
                        let x = Double(s) / Double(steps)
                        let y = ToneCurve.evaluate(x: x, curve: curve)
                        let pt = CGPoint(x: CGFloat(x) * w, y: (1 - CGFloat(min(max(y, 0), 1))) * h)
                        if s == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                }
                .stroke(Color.labCream, lineWidth: 1.6)
                ForEach(0..<ToneCurve.pointCount, id: \.self) { index in
                    let x = CGFloat(ToneCurve.xs[index])
                    let delta = curve.indices.contains(index) ? curve[index] : 0
                    let y = min(max(ToneCurve.xs[index] + delta, 0), 1)
                    Circle()
                        .fill(Color.labRed)
                        .frame(width: 7, height: 7)
                        .position(x: x * w, y: (1 - CGFloat(y)) * h)
                }
            }
        }
    }
}
