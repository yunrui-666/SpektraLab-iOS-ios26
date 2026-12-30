//  FilmPreviewLUT.swift — the film look shown in the live viewfinder.
//
//  The darkroom's final print is rendered by the physical engine (measured
//  stock profiles, exposure solving, paper, grain). A viewfinder needs an
//  answer in one frame at 30 fps, so the camera screen uses a small 3D LUT
//  per stock, baked on demand from a look table derived from the profile
//  (monochrome vs colour, negative vs slide, and the stock's colour family).
//  The print that comes out of the darkroom is still the engine's; the
//  viewfinder is a close, fast preview of the stock that will develop it.

import Foundation
import simd

enum FilmPreviewLUT {
    /// Cube edge length. 32³ is 256 kB as half floats and smooth enough for a
    /// viewfinder; the sampler interpolates trilinearly in the shader.
    static let dimension = 32

    /// Interleaved RGBA half-float cube data, ordered r fastest, then g, then
    /// b — the Metal 3D texture's x, y, z order.
    static func cube(for stock: Stock) -> [Float16] {
        let look = FilmLook(stock: stock)
        let n = dimension
        let step = 1 / Float(n - 1)
        var data = [Float16](repeating: 0, count: n * n * n * 4)
        var index = 0
        for b in 0..<n {
            let fb = Float(b) * step
            for g in 0..<n {
                let fg = Float(g) * step
                for r in 0..<n {
                    let fr = Float(r) * step
                    let out = look.grade(r: fr, g: fg, b: fb)
                    data[index] = Float16(min(max(out.0, 0), 1))
                    data[index + 1] = Float16(min(max(out.1, 0), 1))
                    data[index + 2] = Float16(min(max(out.2, 0), 1))
                    data[index + 3] = 1
                    index += 4
                }
            }
        }
        return data
    }
}

/// The per-stock grade the cube samples. Values are sRGB-encoded in and out:
/// the camera delivers display-referred frames, and the viewfinder draws
/// them back into the same space.
private struct FilmLook {
    // Colour stocks.
    var contrast: Float = 0.14
    var lift: Float = 0.006
    var saturation: Float = 1.0
    /// Positive warms the frame (red up, blue down), negative cools it.
    var warmth: Float = 0
    var shadowTone = SIMD3<Float>(0, 0, 0)
    var highlightTone = SIMD3<Float>(0, 0, 0)

    // Black-and-white stocks.
    var monochrome = false
    var monoMix = SIMD3<Float>(0.30, 0.59, 0.11)
    var monoContrast: Float = 0.18
    var monoTint = SIMD3<Float>(1.0, 1.0, 1.0)

    init(stock: Stock) {
        let id = stock.id.lowercased()
        if stock.monochrome {
            configureMonochrome(id)
            return
        }
        switch Self.family(of: id, slide: stock.type == .positive) {
        case .portra:
            contrast = 0.13; lift = 0.012; saturation = 0.96; warmth = 0.022
            shadowTone = SIMD3<Float>(0.004, 0.004, 0.006)
            highlightTone = SIMD3<Float>(0.012, 0.006, -0.008)
        case .portra800:
            contrast = 0.16; lift = 0.010; saturation = 0.98; warmth = 0.028
            shadowTone = SIMD3<Float>(0.004, 0.002, 0.008)
            highlightTone = SIMD3<Float>(0.012, 0.006, -0.008)
        case .portra800Push:
            contrast = 0.22; lift = 0.008; saturation = 1.0; warmth = 0.032
            shadowTone = SIMD3<Float>(0.006, 0.002, 0.008)
            highlightTone = SIMD3<Float>(0.014, 0.006, -0.008)
        case .gold:
            contrast = 0.17; lift = 0.009; saturation = 1.07; warmth = 0.045
            shadowTone = SIMD3<Float>(0.0, 0.004, 0.004)
            highlightTone = SIMD3<Float>(0.020, 0.012, -0.012)
        case .ultramax:
            contrast = 0.20; lift = 0.008; saturation = 1.14; warmth = 0.020
            shadowTone = SIMD3<Float>(-0.004, 0.0, 0.008)
            highlightTone = SIMD3<Float>(0.012, 0.006, -0.008)
        case .ektar:
            contrast = 0.22; lift = 0.006; saturation = 1.20; warmth = 0.0
            shadowTone = SIMD3<Float>(-0.004, -0.002, 0.012)
            highlightTone = SIMD3<Float>(0.012, 0.004, -0.008)
        case .fujiConsumer:
            contrast = 0.13; lift = 0.010; saturation = 0.95; warmth = 0.006
            shadowTone = SIMD3<Float>(0.0, 0.010, 0.006)
            highlightTone = SIMD3<Float>(0.012, 0.010, -0.008)
        case .fujiSuper:
            contrast = 0.16; lift = 0.009; saturation = 1.06; warmth = -0.005
            shadowTone = SIMD3<Float>(0.0, 0.012, 0.012)
            highlightTone = SIMD3<Float>(0.010, 0.008, -0.006)
        case .fujiPro:
            contrast = 0.11; lift = 0.013; saturation = 0.94; warmth = -0.010
            shadowTone = SIMD3<Float>(0.004, 0.008, 0.012)
            highlightTone = SIMD3<Float>(0.008, 0.008, -0.004)
        case .cinestill:
            contrast = 0.18; lift = 0.008; saturation = 1.02; warmth = -0.050
            shadowTone = SIMD3<Float>(0.0, 0.008, 0.028)
            highlightTone = SIMD3<Float>(0.028, 0.004, -0.018)
        case .cinema:
            contrast = 0.15; lift = 0.010; saturation = 0.98; warmth = -0.010
            shadowTone = SIMD3<Float>(0.0, 0.012, 0.014)
            highlightTone = SIMD3<Float>(0.014, 0.008, -0.010)
        case .slideNeutral:
            contrast = 0.24; lift = 0.004; saturation = 1.14; warmth = 0.0
            shadowTone = SIMD3<Float>(0.0, 0.004, 0.008)
            highlightTone = SIMD3<Float>(0.006, 0.004, -0.004)
        case .slideCool:
            contrast = 0.25; lift = 0.004; saturation = 1.12; warmth = -0.010
            shadowTone = SIMD3<Float>(0.0, 0.006, 0.014)
            highlightTone = SIMD3<Float>(0.008, 0.006, -0.006)
        case .slideVivid:
            contrast = 0.30; lift = 0.003; saturation = 1.30; warmth = 0.0
            shadowTone = SIMD3<Float>(0.0, 0.004, 0.010)
            highlightTone = SIMD3<Float>(0.008, 0.006, -0.006)
        case .slideWarm:
            contrast = 0.25; lift = 0.005; saturation = 1.10; warmth = 0.020
            shadowTone = SIMD3<Float>(0.004, 0.002, 0.004)
            highlightTone = SIMD3<Float>(0.015, 0.004, -0.010)
        case .slideSoft:
            contrast = 0.18; lift = 0.007; saturation = 1.06; warmth = 0.0
            shadowTone = SIMD3<Float>(0.002, 0.004, 0.006)
            highlightTone = SIMD3<Float>(0.006, 0.004, -0.004)
        case .general:
            contrast = 0.14; lift = 0.008; saturation = 1.0; warmth = 0.0
        }
    }

    private enum Family {
        case portra, portra800, portra800Push, gold, ultramax, ektar
        case fujiConsumer, fujiSuper, fujiPro, cinestill, cinema
        case slideNeutral, slideCool, slideVivid, slideWarm, slideSoft, general
    }

    private static func family(of id: String, slide: Bool) -> Family {
        if slide {
            if id.contains("velvia") { return .slideVivid }
            if id.contains("provia") { return .slideNeutral }
            if id.contains("astia") || id.contains("sensia") { return .slideSoft }
            if id.contains("kodachrome") { return .slideWarm }
            if id.contains("ektachrome") || id.contains("elite") || id.contains("chrome") {
                return .slideCool
            }
            return .slideNeutral
        }
        if id.contains("cinestill") { return .cinestill }
        if id.contains("vision") || id.contains("eterna") || id.contains("reala")
            || id.contains("250d") || id.contains("500t") || id.contains("200t")
            || id.contains("50d") || id.contains("double_x") {
            return .cinema
        }
        if id.contains("portra") {
            if id.contains("push") { return .portra800Push }
            if id.contains("800") { return .portra800 }
            return .portra
        }
        if id.contains("gold") || id.contains("royal_gold") { return .gold }
        if id.contains("ultramax") || id.contains("ultra_color") { return .ultramax }
        if id.contains("ektar") || id.contains("ektacolor") { return .ektar }
        if id.contains("pro_400h") || id.contains("pro_160") || id.contains("pro_800z")
            || id.contains("natura") || id.contains("npl_") {
            return .fujiPro
        }
        if id.contains("superia") || id.contains("xtra") || id.contains("nexia") {
            return .fujiSuper
        }
        if id.contains("c200") || id.contains("fujifilm_200") || id.contains("fujifilm_400")
            || id.contains("fujifilm_64") || id.contains("fujifilm_f_64")
            || id.contains("fujifilm_provia_400f") {
            return .fujiConsumer
        }
        if id.contains("supra") || id.contains("vericolor") || id.contains("verita")
            || id.contains("high_definition") || id.contains("pro_image")
            || id.contains("pro_100") || id.contains("pro_400") || id.contains("profoto")
            || id.contains("royal_supra") {
            return .cinema
        }
        return .general
    }

    private mutating func configureMonochrome(_ id: String) {
        monochrome = true
        lift = 0
        if id.contains("ortho") {
            monoMix = SIMD3<Float>(0.55, 0.40, 0.05); monoContrast = 0.20
        } else if id.contains("sfx") || id.contains("tri_x") || id.contains("double_x") {
            monoMix = SIMD3<Float>(0.42, 0.46, 0.12); monoContrast = 0.23
        } else if id.contains("pan_f") || id.contains("plus_x") {
            monoMix = SIMD3<Float>(0.32, 0.56, 0.12); monoContrast = 0.18
        } else if id.contains("tmax") {
            monoMix = SIMD3<Float>(0.28, 0.60, 0.12)
            monoContrast = id.contains("p3200") ? 0.25 : (id.contains("100") ? 0.17 : 0.19)
        } else if id.contains("delta") {
            monoContrast = id.contains("3200") ? 0.25 : (id.contains("100") ? 0.16 : 0.18)
        } else if id.contains("hp5") {
            monoMix = SIMD3<Float>(0.30, 0.58, 0.12); monoContrast = 0.22
            monoTint = SIMD3<Float>(1.01, 1.0, 0.985)
        } else if id.contains("fp4") {
            monoContrast = 0.15; monoTint = SIMD3<Float>(1.005, 1.0, 0.99)
        } else if id.contains("xp2") {
            monoContrast = 0.15
        } else if id.contains("neopan") || id.contains("acros") {
            monoContrast = 0.19
        } else {
            monoContrast = 0.18
        }
    }

    func grade(r: Float, g: Float, b: Float) -> (Float, Float, Float) {
        if monochrome {
            var v = r * monoMix.x + g * monoMix.y + b * monoMix.z
            v = v + (smooth(v) - v) * monoContrast
            v = min(max(v, 0), 1)
            return (min(v * monoTint.x, 1), min(v * monoTint.y, 1), min(v * monoTint.z, 1))
        }
        // 1) channel balance (warmth moves red against blue)
        var rr = min(max(r * (1 + warmth), 0), 1)
        var gg = min(max(g, 0), 1)
        var bb = min(max(b * (1 - warmth), 0), 1)
        // 2) black floor (negative stocks show a little density in the blacks)
        rr = lift + rr * (1 - lift)
        gg = lift + gg * (1 - lift)
        bb = lift + bb * (1 - lift)
        // 3) S-curve around mid grey, same shape as the mono curve
        rr = rr + (smooth(rr) - rr) * contrast
        gg = gg + (smooth(gg) - gg) * contrast
        bb = bb + (smooth(bb) - bb) * contrast
        // 4) saturation around luma
        let luma = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb
        rr = luma + (rr - luma) * saturation
        gg = luma + (gg - luma) * saturation
        bb = luma + (bb - luma) * saturation
        // 5) split toning: shadows and highlights pull in different directions
        let lum = min(max(0.2126 * rr + 0.7152 * gg + 0.0722 * bb, 0), 1)
        let shadow = (1 - lum) * (1 - lum)
        let highlight = lum * lum
        rr += shadow * shadowTone.x + highlight * highlightTone.x
        gg += shadow * shadowTone.y + highlight * highlightTone.y
        bb += shadow * shadowTone.z + highlight * highlightTone.z
        return (min(max(rr, 0), 1), min(max(gg, 0), 1), min(max(bb, 0), 1))
    }

    /// Smoothstep S-curve over 0...1; inputs outside are clamped first.
    private func smooth(_ v: Float) -> Float {
        let x = min(max(v, 0), 1)
        return x * x * (3 - 2 * x)
    }
}
