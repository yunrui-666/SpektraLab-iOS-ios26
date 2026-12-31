//  GradeRecipe.swift — the extra grading that sits outside the film engine.
//
//  The engine develops the film print. These controls finish the frame the way
//  TRED-FilmCamera's darkroom does: the 22 custom LUT styles, white balance,
//  the 8-band HSL mixer, a 5-point tone curve, crop/rotate and tilt-shift.
//  Everything here is stored on the recipe (`PhotoRecipe.grade`) so a look can
//  be copied, pasted, exported and restored exactly.

import CoreGraphics
import CoreImage
import Foundation
import UIKit

/// One of the crop shapes offered by the frame controls. `longShort` is the
/// long edge over the short edge; `centerCrop(aspect:)` keeps the photograph's
/// own orientation.
enum CropAspectPreset: String, CaseIterable, Identifiable, Sendable {
    case original = "original"
    case square = "1:1"
    case fourFive = "4:5"
    case fourThree = "4:3"
    case twoThree = "2:3"
    case wide = "16:9"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "原图"
        case .square: return "1:1"
        case .fourFive: return "4:5"
        case .fourThree: return "4:3"
        case .twoThree: return "2:3"
        case .wide: return "16:9"
        }
    }

    /// long/short ratio; nil = no crop.
    var longShort: CGFloat? {
        switch self {
        case .original: return nil
        case .square: return 1
        case .fourFive: return 1.25
        case .fourThree: return 4.0 / 3.0
        case .twoThree: return 1.5
        case .wide: return 16.0 / 9.0
        }
    }
}

/// The 8 colour bands of the HSL mixer.
enum HSLBand: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    var id: String { rawValue }

    var title: String {
        switch self {
        case .red: return "红"
        case .orange: return "橙"
        case .yellow: return "黄"
        case .green: return "绿"
        case .aqua: return "青"
        case .blue: return "蓝"
        case .purple: return "紫"
        case .magenta: return "品红"
        }
    }

    /// Hue angle in degrees where this band peaks.
    var center: Double {
        switch self {
        case .red: return 0
        case .orange: return 30
        case .yellow: return 60
        case .green: return 120
        case .aqua: return 180
        case .blue: return 240
        case .purple: return 275
        case .magenta: return 320
        }
    }

    /// Peaks ±60° around `center`, like Lightroom's colour mixer.
    static let halfWidth: Double = 60

    func key(_ channel: String) -> String { "\(rawValue)_\(channel)" }
}

/// Everything the app grades outside the engine. Optional fields keep older
/// library manifests decodable.
struct GradeRecipe: Codable, Equatable, Sendable {
    var styleID: String?
    var kelvin: Double?
    var tint: Double?
    var quarterTurns: Int
    var flipH: Bool
    var flipV: Bool
    var cropAspect: String?
    var tiltShift: Double
    var hsl: [String: Double]
    var curve: [Double]?

    static let identity = GradeRecipe(styleID: nil, kelvin: nil, tint: nil,
                                      quarterTurns: 0, flipH: false, flipV: false,
                                      cropAspect: nil, tiltShift: 0, hsl: [:], curve: nil)

    var cropPreset: CropAspectPreset {
        guard let cropAspect, let preset = CropAspectPreset(rawValue: cropAspect) else {
            return .original
        }
        return preset
    }

    var quarterTurnsNormalized: Int { ((quarterTurns % 4) + 4) % 4 }

    var hasGeometry: Bool {
        quarterTurnsNormalized != 0 || flipH || flipV || cropPreset != .original
    }

    var hasWhiteBalance: Bool {
        abs((kelvin ?? 6500) - 6500) > 0.5 || abs(tint ?? 0) > 0.5
    }

    var hasColorGrade: Bool {
        hsl.values.contains { abs($0) > 0.0005 }
            || (curve?.contains { abs($0) > 0.0005 } ?? false)
    }

    var hasTiltShift: Bool { tiltShift > 0.001 }

    /// True when the pixel look (anything `PostGrade` applies) changes.
    var isPixelIdentity: Bool {
        styleID == nil && !hasWhiteBalance && !hasColorGrade && !hasTiltShift
    }

    /// Anything at all: used to decide whether a render must go the long way.
    var isIdentity: Bool { isPixelIdentity && !hasGeometry }
}

/// The tone-curve control points: black, shadow, mid, highlight, white.
enum ToneCurve {
    static let pointCount = 5
    static let neutral: [Double] = Array(repeating: 0, count: pointCount)
    static let xs: [Double] = [0, 0.25, 0.5, 0.75, 1]
    static let titles: [String] = ["黑位", "暗部", "中间调", "亮部", "白位"]

    /// `curve` holds the vertical offset of each point (−1...1). Returns the
    /// evaluated tone response for an input 0...1.
    static func evaluate(x: Double, curve: [Double]) -> Double {
        guard curve.count == pointCount else { return x }
        var ys = [Double](repeating: 0, count: pointCount)
        for i in 0..<pointCount {
            ys[i] = min(max(xs[i] + curve[i], 0), 1)
        }
        if x <= xs[0] { return ys[0] }
        if x >= xs[pointCount - 1] { return ys[pointCount - 1] }
        for i in 0..<(pointCount - 1) {
            if x >= xs[i], x <= xs[i + 1] {
                let t = (x - xs[i]) / max(xs[i + 1] - xs[i], 0.0001)
                return ys[i] + (ys[i + 1] - ys[i]) * t
            }
        }
        return x
    }
}

/// The Core Image side of the extra grading. All filters run in an sRGB
/// working space, so the 3D LUTs see the same encoded values the camera's
/// viewfinder baked them from.
enum PostGrade {
    static let cubeSize = 17
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        .cacheIntermediates: false,
    ])

    // MARK: - white balance

    /// Planckian-locus white-balance gains; 6500 K is neutral, higher Kelvin is
    /// warmer (the same dial as the camera).
    static func whiteBalanceGains(kelvin: Double, tint: Double) -> SIMD3<Float> {
        func planck(_ kelvin: Double) -> (Double, Double, Double) {
            let t = kelvin / 100
            var r = 0.0, g = 0.0, b = 0.0
            if t <= 66 {
                r = 255
                g = 99.4708025861 * log(t) - 161.1195681661
                if t <= 19 {
                    b = 0
                } else {
                    b = 138.5177312231 * log(t - 10) - 305.0447927307
                }
            } else {
                r = 329.698727446 * pow(t - 60, -0.1332047592)
                g = 288.1221695283 * pow(t - 60, -0.0755148492)
                b = 255
            }
            return (min(max(r, 0), 255) / 255, min(max(g, 0), 255) / 255, min(max(b, 0), 255) / 255)
        }
        let base = planck(6500)
        let cur = planck(kelvin)
        var gr = base.0 / max(cur.0, 0.02)
        var gg = base.1 / max(cur.1, 0.02)
        var gb = base.2 / max(cur.2, 0.02)
        let tt = tint / 100
        if tt != 0 {
            gr *= 1 + 0.12 * tt
            gb *= 1 + 0.12 * tt
            gg *= 1 - 0.12 * tt
        }
        return SIMD3(Float(max(gr, 0.05)), Float(max(gg, 0.05)), Float(max(gb, 0.05)))
    }

    // MARK: - HSL + tone curve cube

    /// Build (and cache) a 17³ cube combining the tone curve and the 8-band
    /// HSL mixer. Nil when both are neutral.
    static func gradingCubeData(hsl: [String: Double], curve: [Double]?) -> Data? {
        let hasHSL = hsl.values.contains { abs($0) > 0.0005 }
        let hasCurve = curve?.contains { abs($0) > 0.0005 } ?? false
        guard hasHSL || hasCurve else { return nil }
        let key = cubeKey(hsl: hsl, curve: curve)
        if let cached = cache.data(for: key) { return cached }

        let n = cubeSize
        let count = n * n * n
        var rgba = [Float32](repeating: 0, count: count * 4)
        let step = 1.0 / Double(n - 1)
        var i = 0
        for bi in 0..<n {
            let b = Double(bi) * step
            for gi in 0..<n {
                let g = Double(gi) * step
                for ri in 0..<n {
                    let r = Double(ri) * step
                    var rr = r, gg = g, bb = b
                    if let curve, hasCurve {
                        rr = ToneCurve.evaluate(x: rr, curve: curve)
                        gg = ToneCurve.evaluate(x: gg, curve: curve)
                        bb = ToneCurve.evaluate(x: bb, curve: curve)
                    }
                    if hasHSL {
                        let out = applyHSL(r: rr, g: gg, b: bb, hsl: hsl)
                        rr = out.0; gg = out.1; bb = out.2
                    }
                    rgba[i * 4] = Float32(min(max(rr, 0), 1))
                    rgba[i * 4 + 1] = Float32(min(max(gg, 0), 1))
                    rgba[i * 4 + 2] = Float32(min(max(bb, 0), 1))
                    rgba[i * 4 + 3] = 1
                    i += 1
                }
            }
        }
        let data = rgba.withUnsafeBufferPointer { buffer -> Data in
            Data(bytes: buffer.baseAddress!, count: buffer.count * MemoryLayout<Float32>.size)
        }
        cache.store(data, for: key)
        return data
    }

    private static func cubeKey(hsl: [String: Double], curve: [Double]?) -> String {
        let hslPart = HSLBand.allCases.flatMap { band in
            ["hue", "sat", "lum"].map { ch -> String in
                String(format: "%.3f", hsl[band.key(ch)] ?? 0)
            }
        }.joined(separator: ",")
        let curvePart = (curve ?? ToneCurve.neutral).map { String(format: "%.3f", $0) }
            .joined(separator: ",")
        return hslPart + "|" + curvePart
    }

    /// RGB → HSL, shift by the band mixers, HSL → RGB.
    private static func applyHSL(r: Double, g: Double, b: Double,
                                 hsl: [String: Double]) -> (Double, Double, Double) {
        let maxc = max(r, max(g, b))
        let minc = min(r, min(g, b))
        var h = 0.0
        var s = 0.0
        let l = (maxc + minc) / 2
        let d = maxc - minc
        if d > 0.00001 {
            s = l > 0.5 ? d / max(2 - maxc - minc, 0.00001) : d / max(maxc + minc, 0.00001)
            if maxc == r {
                h = (g - b) / d + (g < b ? 6 : 0)
            } else if maxc == g {
                h = (b - r) / d + 2
            } else {
                h = (r - g) / d + 4
            }
            h *= 60
        }
        var dHue = 0.0
        var dSat = 0.0
        var dLum = 0.0
        for band in HSLBand.allCases {
            var dist = abs(h - band.center)
            if dist > 180 { dist = 360 - dist }
            guard dist < HSLBand.halfWidth else { continue }
            let w = 1 - dist / HSLBand.halfWidth
            dHue += w * (hsl[band.key("hue")] ?? 0) * 60
            dSat += w * (hsl[band.key("sat")] ?? 0)
            dLum += w * (hsl[band.key("lum")] ?? 0) * 0.5
        }
        guard dHue != 0 || dSat != 0 || dLum != 0 else { return (r, g, b) }
        var nh = (h + dHue).truncatingRemainder(dividingBy: 360)
        if nh < 0 { nh += 360 }
        let ns = min(max(s * (1 + dSat), 0), 1)
        let nl = min(max(l + dLum, 0), 1)
        return hslToRGB(h: nh, s: ns, l: nl)
    }

    private static func hslToRGB(h: Double, s: Double, l: Double) -> (Double, Double, Double) {
        if s <= 0.00001 { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func hue2rgb(_ t: Double) -> Double {
            var tt = t
            if tt < 0 { tt += 1 }
            if tt > 1 { tt -= 1 }
            if tt < 1.0 / 6.0 { return p + (q - p) * 6 * tt }
            if tt < 0.5 { return q }
            if tt < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - tt) * 6 }
            return p
        }
        let hn = h / 360
        return (hue2rgb(hn + 1.0 / 3.0), hue2rgb(hn), hue2rgb(hn - 1.0 / 3.0))
    }

    // MARK: - applying the grade

    /// Rotate / flip / crop a CGImage in Core Image. Used by the no-effect
    /// preview and export paths, which bypass the decoder entirely.
    static func geometry(cgImage: CGImage, grade: GradeRecipe) -> CGImage {
        guard grade.hasGeometry else { return cgImage }
        var image = CIImage(cgImage: cgImage)
        image = oriented(image, quarterTurns: grade.quarterTurnsNormalized,
                         flipH: grade.flipH, flipV: grade.flipV)
        if let ratio = grade.cropPreset.longShort {
            let w = image.extent.width
            let h = image.extent.height
            let crop = centerCropRect(width: w, height: h, longShort: ratio)
            image = image.cropped(to: CGRect(x: image.extent.minX + crop.minX,
                                             y: image.extent.minY + crop.minY,
                                             width: crop.width, height: crop.height))
        }
        let extent = image.extent
        guard let out = context.createCGImage(image, from: extent) else { return cgImage }
        return out
    }

    private static func oriented(_ image: CIImage, quarterTurns: Int,
                                 flipH: Bool, flipV: Bool) -> CIImage {
        var out = image
        if flipH {
            out = out.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
        }
        if flipV {
            out = out.transformed(by: CGAffineTransform(scaleX: 1, y: -1))
        }
        if quarterTurns != 0 {
            out = out.transformed(by: CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2))
        }
        if flipH || flipV || quarterTurns != 0 {
            let e = out.extent
            out = out.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        }
        return out
    }

    private static func centerCropRect(width: CGFloat, height: CGFloat,
                                       longShort: CGFloat) -> CGRect {
        guard width > 0, height > 0, longShort > 0 else { return CGRect(x: 0, y: 0, width: width, height: height) }
        let sourceAspect = width / height
        let target = sourceAspect >= 1 ? longShort : 1 / longShort
        var cw = width, ch = height
        if sourceAspect > target {
            cw = min(width, (height * target).rounded())
        } else if sourceAspect < target {
            ch = min(height, (width / target).rounded())
        }
        return CGRect(x: ((width - cw) / 2).rounded(), y: ((height - ch) / 2).rounded(),
                      width: cw, height: ch)
    }

    /// Apply the pixel grade to a rendered image: white balance → HSL/curve →
    /// style LUT → tilt-shift. Geometry is expected to be baked in already.
    static func apply(cgImage: CGImage, grade: GradeRecipe) -> CGImage {
        guard !grade.isPixelIdentity else { return cgImage }
        let extent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        var image = CIImage(cgImage: cgImage)

        if grade.hasWhiteBalance {
            let gains = whiteBalanceGains(kelvin: grade.kelvin ?? 6500, tint: grade.tint ?? 0)
            if let filter = CIFilter(name: "CIColorMatrix") {
                filter.setValue(image, forKey: kCIInputImageKey)
                filter.setValue(CIVector(x: CGFloat(gains.x), y: 0, z: 0, w: 0), forKey: "inputRVector")
                filter.setValue(CIVector(x: 0, y: CGFloat(gains.y), z: 0, w: 0), forKey: "inputGVector")
                filter.setValue(CIVector(x: 0, y: 0, z: CGFloat(gains.z), w: 0), forKey: "inputBVector")
                filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
                if let out = filter.outputImage {
                    image = out.cropped(to: extent)
                }
            }
        }

        if let cubeData = gradingCubeData(hsl: grade.hsl, curve: grade.curve),
           let filter = CIFilter(name: "CIColorCube") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(cubeSize, forKey: "inputCubeDimension")
            filter.setValue(cubeData, forKey: "inputCubeData")
            if let out = filter.outputImage {
                image = out.cropped(to: extent)
            }
        }

        if let styleID = grade.styleID,
           let cube = StyleLUTLibrary.shared.colorCubeData(for: styleID),
           let filter = CIFilter(name: "CIColorCube") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(cube.size, forKey: "inputCubeDimension")
            filter.setValue(cube.data, forKey: "inputCubeData")
            if let out = filter.outputImage {
                image = out.cropped(to: extent)
            }
        }

        if grade.hasTiltShift {
            image = tiltShift(image, strength: grade.tiltShift)
        }

        guard let out = context.createCGImage(image, from: extent) else { return cgImage }
        return out
    }

    /// Horizontal band tilt-shift: the middle stays sharp, top and bottom
    /// blur proportionally to `strength` (0...1).
    static func tiltShift(_ image: CIImage, strength: Double) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let radius = CGFloat(min(max(strength, 0), 1)) * min(extent.width, extent.height) * 0.045
        guard radius > 0.5 else { return image }
        let blurred = image.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)
        let h = extent.height
        let inner = h * 0.20
        let bottom = CIFilter(name: "CILinearGradient")
        bottom?.setValue(CIVector(x: extent.minX, y: extent.minY), forKey: "inputPoint0")
        bottom?.setValue(CIVector(x: extent.minX, y: extent.minY + inner), forKey: "inputPoint1")
        bottom?.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 1), forKey: "inputColor0")
        bottom?.setValue(CIColor(red: 1, green: 1, blue: 1, alpha: 1), forKey: "inputColor1")
        let top = CIFilter(name: "CILinearGradient")
        top?.setValue(CIVector(x: extent.minX, y: extent.maxY - inner), forKey: "inputPoint0")
        top?.setValue(CIVector(x: extent.minX, y: extent.maxY), forKey: "inputPoint1")
        top?.setValue(CIColor(red: 1, green: 1, blue: 1, alpha: 1), forKey: "inputColor0")
        top?.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 1), forKey: "inputColor1")
        guard let g1 = bottom?.outputImage?.cropped(to: extent),
              let g2 = top?.outputImage?.cropped(to: extent),
              let maskFilter = CIFilter(name: "CIMultiplyBlendMode") else { return image }
        maskFilter.setValue(g1, forKey: kCIInputImageKey)
        maskFilter.setValue(g2, forKey: kCIInputBackgroundImageKey)
        guard let mask = maskFilter.outputImage?.cropped(to: extent),
              let blend = CIFilter(name: "CIBlendWithMask") else { return image }
        blend.setValue(image, forKey: kCIInputImageKey)
        blend.setValue(blurred, forKey: kCIInputBackgroundImageKey)
        blend.setValue(mask, forKey: "inputMaskImage")
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    // MARK: - histogram

    struct Histogram: Equatable, Sendable {
        var r: [Float]
        var g: [Float]
        var b: [Float]
        static let empty = Histogram(r: [], g: [], b: [])
        var isUsable: Bool { !r.isEmpty }
    }

    /// A 32-bin RGB histogram of a rendered preview. The image is drawn into
    /// a small 8-bit buffer first, so this costs a couple of milliseconds.
    static func histogram(of cgImage: CGImage) -> Histogram {
        let side = 96
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &pixels, width: side, height: side,
                                  bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                                      | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return .empty
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bins = 32
        var r = [Float](repeating: 0, count: bins)
        var g = [Float](repeating: 0, count: bins)
        var b = [Float](repeating: 0, count: bins)
        var total: Float = 0
        var i = 0
        while i < pixels.count {
            let rv = Int(pixels[i]) * bins / 256
            let gv = Int(pixels[i + 1]) * bins / 256
            let bv = Int(pixels[i + 2]) * bins / 256
            r[min(rv, bins - 1)] += 1
            g[min(gv, bins - 1)] += 1
            b[min(bv, bins - 1)] += 1
            total += 1
            i += 4
        }
        let norm = max(total / Float(bins), 1)
        return Histogram(r: r.map { min($0 / norm, 1) },
                         g: g.map { min($0 / norm, 1) },
                         b: b.map { min($0 / norm, 1) })
    }

    // MARK: - cube cache

    private final class CubeCache: @unchecked Sendable {
        private let lock = NSLock()
        private var store: [String: Data] = [:]
        private var order: [String] = []

        func data(for key: String) -> Data? {
            lock.lock(); defer { lock.unlock() }
            return store[key]
        }

        func store(_ data: Data, for key: String) {
            lock.lock(); defer { lock.unlock() }
            if store[key] == nil {
                order.append(key)
                if order.count > 24 {
                    let oldest = order.removeFirst()
                    store.removeValue(forKey: oldest)
                }
            }
            store[key] = data
        }
    }

    private static let cache = CubeCache()
}
