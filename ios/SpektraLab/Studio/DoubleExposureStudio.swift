//  DoubleExposureStudio.swift — M4 "重曝工坊": blend two wall photographs.
//
//  Unlike the camera's in-shot double exposure (which overlays two exposures
//  at capture time), this studio takes any two photographs already on the
//  wall, lays the second over the first with a blend mode (滤色 / 变亮 / 变暗 /
//  叠加 / 平均), lets the strength be dialled, and files the result back on
//  the wall as a new print ("无效果 / 原片" recipe, so the composite is shown
//  exactly as composed). Rendering is Core Image at preview resolution.

import CoreImage
import SwiftUI
import UIKit

enum DoubleExposureBlend: String, CaseIterable, Identifiable {
    case screen = "滤色"
    case lighten = "变亮"
    case darken = "变暗"
    case overlay = "叠加"
    case average = "平均"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .screen: return "两张都保留高光，像二次曝光叠加亮部"
        case .lighten: return "每个像素取两张中更亮的一方"
        case .darken: return "每个像素取两张中更暗的一方"
        case .overlay: return "暗部压暗、亮部提亮，反差重"
        case .average: return "两张各占一半，柔和叠印"
        }
    }
}

enum DoubleExposureComposer {
    /// Compose `overlay` over `base` in `blend` mode, faded in by `strength`
    /// (0 = base only, 1 = full blend).
    static func compose(base: UIImage, overlay: UIImage,
                        blend: DoubleExposureBlend, strength: Double) -> UIImage? {
        guard let a = CIImage(image: base), let bRaw = CIImage(image: overlay),
              a.extent.width > 1, a.extent.height > 1 else { return nil }
        let extent = a.extent
        let b = fit(bRaw, into: extent)

        let blended: CIImage
        switch blend {
        case .screen:
            blended = filter("CIScreenBlendMode", image: b, background: a) ?? b
        case .lighten:
            blended = filter("CILightenBlendMode", image: b, background: a) ?? b
        case .darken:
            blended = filter("CIDarkenBlendMode", image: b, background: a) ?? b
        case .overlay:
            blended = filter("CIOverlayBlendMode", image: b, background: a) ?? b
        case .average:
            let ha = scale(a, 0.5)
            let hb = scale(b, 0.5)
            blended = filter("CIAdditionCompositing", image: hb, background: ha) ?? b
        }

        let s = CGFloat(min(max(strength, 0), 1))
        let mixed: CIImage
        if s >= 0.995 {
            mixed = blended
        } else {
            let faded = scaleWithAlpha(blended, s)
            mixed = filter("CISourceOverCompositing", image: faded, background: a) ?? blended
        }
        let output = mixed.cropped(to: extent)
        let context = CIContext()
        guard let cg = context.createCGImage(output, from: extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func fit(_ image: CIImage, into rect: CGRect) -> CIImage {
        let e = image.extent
        guard e.width > 0, e.height > 0 else { return image }
        let scale = max(rect.width / e.width, rect.height / e.height)
        var t = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        t = t.transformed(by: CGAffineTransform(translationX: rect.midX - t.extent.midX,
                                                y: rect.midY - t.extent.midY))
        return t.cropped(to: rect)
    }

    private static func filter(_ name: String, image: CIImage, background: CIImage) -> CIImage? {
        guard let f = CIFilter(name: name) else { return nil }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(background, forKey: kCIInputBackgroundImageKey)
        return f.outputImage
    }

    private static func scale(_ image: CIImage, _ s: CGFloat) -> CIImage {
        guard let f = CIFilter(name: "CIColorMatrix") else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(CIVector(x: s, y: 0, z: 0, w: 0), forKey: "inputRVector")
        f.setValue(CIVector(x: 0, y: s, z: 0, w: 0), forKey: "inputGVector")
        f.setValue(CIVector(x: 0, y: 0, z: s, w: 0), forKey: "inputBVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        return f.outputImage ?? image
    }

    private static func scaleWithAlpha(_ image: CIImage, _ s: CGFloat) -> CIImage {
        guard let f = CIFilter(name: "CIColorMatrix") else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(CIVector(x: s, y: 0, z: 0, w: 0), forKey: "inputRVector")
        f.setValue(CIVector(x: 0, y: s, z: 0, w: 0), forKey: "inputGVector")
        f.setValue(CIVector(x: 0, y: 0, z: s, w: 0), forKey: "inputBVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: s), forKey: "inputAVector")
        return f.outputImage ?? image
    }
}

struct DoubleExposureStudio: View {
    @EnvironmentObject private var model: ViewModel
    let onClose: () -> Void

    @State private var firstID: UUID?
    @State private var secondID: UUID?
    @State private var blend: DoubleExposureBlend = .screen
    @State private var strength: Double = 0.78
    @State private var preview: UIImage?
    @State private var busy = false

    private let amber = Color(red: 0.84, green: 0.66, blue: 0.33)

    private var photos: [LibraryPhoto] { model.library }

    private var renderKey: String {
        "\(firstID?.uuidString ?? "-")|\(secondID?.uuidString ?? "-")|\(blend.rawValue)|\(Int(strength * 100))"
    }

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.06).ignoresSafeArea()
            VStack(spacing: 10) {
                header
                previewArea
                pickers
                controls
            }
        }
        .preferredColorScheme(.dark)
        .task(id: renderKey) {
            await renderPreview()
        }
    }

    // MARK: - header

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("DOUBLE EXPOSURE")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.6)
                    .foregroundStyle(amber.opacity(0.85))
                Text("重曝工坊")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95))
            }
            Spacer()
            Button("关闭") { onClose() }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Color.white.opacity(0.08), in: Capsule())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    // MARK: - preview

    private var previewArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.05))
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(6)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "square.on.square")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(amber.opacity(0.8))
                    Text("从下方各选一张照片作为 A 和 B")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            if busy {
                ProgressView()
                    .tint(amber)
                    .padding(14)
                    .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 320)
        .padding(.horizontal, 14)
    }

    // MARK: - pickers

    private var pickers: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(firstID == nil ? "选择底图 A" : (secondID == nil ? "选择叠印图 B" : "A × B"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(amber.opacity(0.9))
                Spacer()
                if firstID != nil || secondID != nil {
                    Button("重选") {
                        firstID = nil
                        secondID = nil
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if photos.isEmpty {
                        Text("照片墙还是空的，先拍几张再来")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.horizontal, 6)
                    }
                    ForEach(photos) { photo in
                        pickTile(photo)
                    }
                }
                .padding(.horizontal, 14)
            }
            .frame(height: 84)
        }
    }

    private func pickTile(_ photo: LibraryPhoto) -> some View {
        let isA = photo.id == firstID
        let isB = photo.id == secondID
        return Button {
            choose(photo.id)
        } label: {
            ZStack(alignment: .topLeading) {
                Image(uiImage: photo.thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                if isA || isB {
                    Text(isA ? "A" : "B")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.black)
                        .frame(width: 20, height: 20)
                        .background(amber, in: Circle())
                        .padding(4)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isA || isB ? amber : Color.white.opacity(0.12),
                                  lineWidth: isA || isB ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo.name)
    }

    private func choose(_ id: UUID) {
        if firstID == id {
            firstID = nil
            return
        }
        if secondID == id {
            secondID = nil
            return
        }
        if firstID == nil {
            firstID = id
        } else {
            secondID = id
        }
    }

    // MARK: - controls

    private var controls: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(DoubleExposureBlend.allCases) { item in
                        Button {
                            blend = item
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(blend == item ? Color.black : Color.white.opacity(0.82))
                                .padding(.horizontal, 13)
                                .frame(height: 30)
                                .background(blend == item ? amber : Color.white.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }
            HStack(spacing: 10) {
                Text("强度")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                Slider(value: $strength, in: 0.05...1.0)
                    .tint(amber)
                Text("\(Int(strength * 100))%")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 40, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            if let message = model.libraryMessage {
                Text(message)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Button {
                Task { await save() }
            } label: {
                Text(preview == nil ? "选好两张照片后可保存" : "保存到照片墙")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(preview == nil ? Color.white.opacity(0.35) : Color.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(preview == nil ? Color.white.opacity(0.08) : amber,
                                in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(preview == nil || busy)
            .padding(.horizontal, 16)
            Text(blend.detail)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
                .padding(.bottom, 6)
        }
    }

    // MARK: - actions

    @MainActor
    private func renderPreview() async {
        guard let a = photos.first(where: { $0.id == firstID }),
              let b = photos.first(where: { $0.id == secondID }) else {
            preview = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(90))
        guard !Task.isCancelled else { return }
        let base = Self.downscale(a.thumbnail, maxEdge: 1200)
        let overlay = Self.downscale(b.thumbnail, maxEdge: 1200)
        let mode = blend
        let s = strength
        preview = DoubleExposureComposer.compose(base: base, overlay: overlay,
                                                 blend: mode, strength: s)
    }

    private func save() async {
        guard let image = preview, !busy else { return }
        busy = true
        defer { busy = false }
        _ = await model.addCompositePhoto(image: image, name: "重曝 \(Self.timestamp())")
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMdd-HHmm"
        return formatter.string(from: Date())
    }

    /// Downscale a wall thumbnail to at most `maxEdge` on its long side, so
    /// the Core Image blend stays interactive while the slider moves.
    private static func downscale(_ image: UIImage, maxEdge: CGFloat) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        let m = max(w, h)
        guard m > maxEdge, m > 0 else { return image }
        let s = maxEdge / m
        let size = CGSize(width: w * s, height: h * s)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
