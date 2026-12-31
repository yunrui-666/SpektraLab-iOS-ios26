//  StyleLUT.swift — the 22 custom "特调" looks carried over from
//  TRED-FilmCamera's `custom_luts` catalogue.
//
//  The Android project ships each look as a binary `.lut3d` blob ("TLUT"
//  magic, 8-byte header + `size³` triples of little-endian UInt16). All 22
//  are packed into one bundle file, `style-luts.bin`:
//
//      [4-byte LE manifest length][UTF-8 JSON manifest][concatenated blobs]
//
//  A look can be previewed in the viewfinder (the renderer's 3D LUT is
//  replaced with the style cube) and baked into the captured frame through
//  Core Image's CIColorCube.

import CoreGraphics
import CoreImage
import Foundation
import SwiftUI
import UIKit

/// One look in the style library.
struct StyleLUTStyle: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let brand: String
    let subtitle: String
    let shortTag: String
    let accentHex: String
    let category: String

    var categoryTitle: String {
        switch category {
        case "COLOR_NEG": return "彩色负片"
        case "INSTANT": return "拍立得"
        case "CINE": return "电影卷"
        case "FUJI_SIM": return "富士色彩"
        case "SLIDE": return "反转片"
        case "RETRO_CAM": return "经典相机"
        default: return "其他"
        }
    }
}

/// A parsed 3D LUT: `size³` RGB triplets, red varying fastest.
struct StyleCube: @unchecked Sendable {
    let size: Int
    let rgb: [Float32]
}

/// Loads `style-luts.bin` and hands out parsed cubes, cached.
final class StyleLUTLibrary: @unchecked Sendable {
    static let shared = StyleLUTLibrary()

    let styles: [StyleLUTStyle]

    private let blob: [UInt8]
    private var ranges: [String: (offset: Int, length: Int)] = [:]
    private var cubeCache: [String: StyleCube] = [:]
    private var rgbaCache: [String: Data] = [:]
    private let lock = NSLock()

    private struct ManifestEntry: Decodable {
        let id: String
        let name: String
        let brand: String
        let subtitle: String
        let shortTag: String
        let accentHex: String
        let category: String
        let offset: Int
        let length: Int
    }

    private init() {
        var loadedStyles: [StyleLUTStyle] = []
        var payload: [UInt8] = []
        var loadedRanges: [String: (Int, Int)] = [:]

        if let url = Bundle.main.url(forResource: "style-luts", withExtension: "bin"),
           let raw = try? Data(contentsOf: url),
           raw.count > 4 {
            let bytes = [UInt8](raw)
            let mlen = Int(bytes[0]) | (Int(bytes[1]) << 8)
                | (Int(bytes[2]) << 16) | (Int(bytes[3]) << 24)
            if mlen > 0, 4 + mlen <= bytes.count {
                let manifestData = Data(bytes[4..<(4 + mlen)])
                if let entries = try? JSONDecoder().decode([ManifestEntry].self, from: manifestData) {
                    payload = Array(bytes[(4 + mlen)...])
                    for e in entries {
                        loadedStyles.append(StyleLUTStyle(
                            id: e.id, name: e.name, brand: e.brand,
                            subtitle: e.subtitle, shortTag: e.shortTag,
                            accentHex: e.accentHex, category: e.category))
                        loadedRanges[e.id] = (e.offset, e.length)
                    }
                }
            }
        }
        self.styles = loadedStyles
        self.blob = payload
        self.ranges = loadedRanges
    }

    /// The parsed cube for a style, or nil when the bundle does not carry it.
    func cube(for id: String) -> StyleCube? {
        lock.lock()
        defer { lock.unlock() }
        return cubeLocked(id)
    }

    private func cubeLocked(_ id: String) -> StyleCube? {
        if let cached = cubeCache[id] { return cached }
        guard let range = ranges[id],
              range.offset >= 0,
              range.offset + range.length <= blob.count,
              range.length >= 8 else { return nil }
        let start = range.offset
        // "TLUT" magic, version, size.
        guard blob[start] == 0x54, blob[start + 1] == 0x4C,
              blob[start + 2] == 0x55, blob[start + 3] == 0x54 else { return nil }
        let n = Int(blob[start + 5])
        guard n >= 2, n <= 64 else { return nil }
        let count = n * n * n
        guard range.length >= 8 + count * 6 else { return nil }
        var rgb = [Float32](repeating: 0, count: count * 3)
        var p = start + 8
        let inv: Float32 = 1.0 / 65535.0
        for i in 0..<(count * 3) {
            let lo = UInt16(blob[p])
            let hi = UInt16(blob[p + 1])
            rgb[i] = Float32(lo | (hi << 8)) * inv
            p += 2
        }
        let cube = StyleCube(size: n, rgb: rgb)
        cubeCache[id] = cube
        return cube
    }

    /// RGBA half-float cube for the viewfinder's 3D texture.
    func halfCubeRGBA(for id: String) -> (data: [Float16], size: Int)? {
        guard let cube = cube(for: id) else { return nil }
        let count = cube.size * cube.size * cube.size
        var out = [Float16](repeating: 0, count: count * 4)
        for i in 0..<count {
            out[i * 4] = Float16(cube.rgb[i * 3])
            out[i * 4 + 1] = Float16(cube.rgb[i * 3 + 1])
            out[i * 4 + 2] = Float16(cube.rgb[i * 3 + 2])
            out[i * 4 + 3] = 1
        }
        return (out, cube.size)
    }

    /// Float32 RGBA data for `CIColorCube`. Public so the darkroom's grader can
    /// apply the same 22 looks after the engine has developed the print.
    func colorCubeData(for id: String) -> (data: Data, size: Int)? {
        rgbaCubeData(for: id)
    }

    /// Float32 RGBA data for `CIColorCube`.
    private func rgbaCubeData(for id: String) -> (data: Data, size: Int)? {
        lock.lock()
        defer { lock.unlock() }
        guard let cube = cubeLocked(id) else { return nil }
        if let cached = rgbaCache[id] {
            return (cached, cube.size)
        }
        let count = cube.size * cube.size * cube.size
        var rgba = [Float32](repeating: 0, count: count * 4)
        for i in 0..<count {
            rgba[i * 4] = cube.rgb[i * 3]
            rgba[i * 4 + 1] = cube.rgb[i * 3 + 1]
            rgba[i * 4 + 2] = cube.rgb[i * 3 + 2]
            rgba[i * 4 + 3] = 1
        }
        let data = rgba.withUnsafeBufferPointer { buffer -> Data in
            Data(bytes: buffer.baseAddress!, count: buffer.count * MemoryLayout<Float32>.size)
        }
        rgbaCache[id] = data
        return (data, cube.size)
    }

    /// Bake a style into a JPEG. Returns nil when the style or image cannot be
    /// processed, so the caller can fall back to the ungraded frame.
    func applyLUT(to data: Data, styleID: String) -> Data? {
        guard let image = CIImage(data: data),
              let cube = rgbaCubeData(for: styleID),
              let filter = CIFilter(name: "CIColorCube") else { return nil }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(cube.size, forKey: "inputCubeDimension")
        filter.setValue(cube.data, forKey: "inputCubeData")
        guard let output = filter.outputImage else { return nil }
        let context = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])
        guard let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.95)
    }
}

/// The sheet that picks a custom look from the 22-style library.
struct StyleLUTSheet: View {
    let selectedID: String?
    let onSelect: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var category = "全部"

    private let library = StyleLUTLibrary.shared

    private var categories: [String] {
        var list = ["全部"]
        for style in library.styles where !list.contains(style.categoryTitle) {
            list.append(style.categoryTitle)
        }
        return list
    }

    private var filtered: [StyleLUTStyle] {
        category == "全部"
            ? library.styles
            : library.styles.filter { $0.categoryTitle == category }
    }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("STYLE LIBRARY")
                            .font(.system(size: 9, weight: .bold))
                            .tracking(1.6)
                            .foregroundStyle(Color.labRed.opacity(0.82))
                        Text("特调风格库")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Color.labCream)
                    }
                    Spacer()
                    Button("完成") { dismiss() }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.labCream)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(categories, id: \.self) { item in
                            Button {
                                category = item
                            } label: {
                                Text(item)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(category == item ? Color.labInk
                                                                      : Color.labCream.opacity(0.85))
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background(category == item ? Color.labCream
                                                                 : Color.white.opacity(0.08),
                                                in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                ScrollView {
                    LazyVStack(spacing: 8) {
                        styleRow(id: nil, name: "原片直出",
                                 subtitle: "不加特调 LUT，回到所选胶片本身",
                                 tag: "RAW", hex: "#9A9A9A")
                        ForEach(filtered) { style in
                            styleRow(id: style.id, name: style.name,
                                     subtitle: style.subtitle, tag: style.shortTag,
                                     hex: style.accentHex)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func styleRow(id: String?, name: String, subtitle: String,
                          tag: String, hex: String) -> some View {
        let selected = (id ?? "") == (selectedID ?? "")
        return Button {
            onSelect(id)
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(color(hex: hex).opacity(0.85))
                    .frame(width: 46, height: 46)
                    .overlay {
                        Text(tag)
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                            .padding(.horizontal, 3)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.labCream)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.labCream.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.labRed)
                }
            }
            .padding(10)
            .background(selected ? Color.labRed.opacity(0.14) : Color.white.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(selected ? Color.labRed.opacity(0.6) : Color.white.opacity(0.08),
                            lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    private func color(hex: String) -> Color {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return .white }
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}
