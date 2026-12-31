//  BinderyArt.swift — how the bindery studio draws: frame cards, collage
//  boards, and photo-book pages, in CoreGraphics.
//
//  Everything is measured in shares of the output width, so the preview and
//  the saved file are the same drawing at two scales — the Android suite's
//  rule. Colour helpers take 0xRRGGBB integers; randomness is seeded so a
//  drawing is the same drawing every time.

import Foundation
import CoreGraphics
import UIKit

// MARK: - data carried across the studio

/// One photograph handed to the bindery: an already-rendered print (long edge
/// capped at 2400 px) plus the lettering the templates may print with it.
/// UIImage is immutable here and thread-safe, so the Sendable promise is
/// unchecked rather than SDK-dependent.
struct BinderySource: Identifiable, Equatable, @unchecked Sendable {
    let id: UUID
    let image: UIImage
    let film: String
    let paper: String
    let date: Date

    var cgImage: CGImage? { image.cgImage }
}

struct BinderyFrameJob: Sendable {
    let frame: BinderyFrameSpec
    let source: BinderySource
    let exif: Bool
    let width: CGFloat
}

struct BinderyCollageJob: Sendable {
    let layout: BinderyCollageLayout
    let paper: BinderyPaperOption
    let ground: BinderyGroundOption
    let hand: BinderyHandOption
    let ink: UInt32
    let caption: String
    let sources: [BinderySource]
    let width: CGFloat
}

struct BinderyBookJob: Sendable {
    let edition: BinderyEdition
    let title: String
    let dates: Bool
    let sources: [BinderySource]
    let width: CGFloat
}

struct BinderyBookPage: Sendable, Equatable {
    /// nil on the cover.
    let leaf: String?
    let photoStart: Int
    let photoCount: Int
}

// MARK: - the renderer

enum BinderyArt {

    // ---- colour & text helpers ------------------------------------------------

    static func rgba(_ v: UInt32, _ alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255,
                green: CGFloat((v >> 8) & 0xff) / 255,
                blue: CGFloat(v & 0xff) / 255,
                alpha: alpha)
    }

    static func uiColor(_ v: UInt32, _ alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xff) / 255,
                green: CGFloat((v >> 8) & 0xff) / 255,
                blue: CGFloat(v & 0xff) / 255,
                alpha: alpha)
    }

    static func luma(_ v: UInt32) -> CGFloat {
        0.3 * CGFloat((v >> 16) & 0xff) + 0.59 * CGFloat((v >> 8) & 0xff) + 0.11 * CGFloat(v & 0xff)
    }

    static func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> UInt32 {
        func ch(_ v: UInt32, _ shift: UInt32) -> CGFloat { CGFloat((v >> shift) & 0xff) }
        func back(_ r: CGFloat, _ g: CGFloat, _ bl: CGFloat) -> UInt32 {
            (UInt32(r.rounded()) << 16) | (UInt32(g.rounded()) << 8) | UInt32(bl.rounded())
        }
        return back(ch(a, 16) + (ch(b, 16) - ch(a, 16)) * t,
                    ch(a, 8) + (ch(b, 8) - ch(a, 8)) * t,
                    ch(a, 0) + (ch(b, 0) - ch(a, 0)) * t)
    }

    struct SeededRandom {
        private var seed: UInt32

        init(_ seed: UInt32) { self.seed = seed == 0 ? 1 : seed }

        mutating func next() -> Float {
            seed = 1664525 &* seed &+ 1013904223
            return Float(seed >> 8) / Float(UInt32.max >> 8)
        }

        mutating func unit() -> CGFloat { CGFloat(next()) }

        mutating func range(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * unit() }
    }

    static func mono(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func serif(_ size: CGFloat, _ weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let designed = base.fontDescriptor.withDesign(.serif) else { return base }
        if italic {
            if let italicDescriptor = designed.withSymbolicTraits(.traitItalic) {
                return UIFont(descriptor: italicDescriptor, size: size)
            }
        }
        return UIFont(descriptor: designed, size: size)
    }

    static func handFont(_ hand: BinderyHandOption, _ size: CGFloat) -> UIFont {
        switch hand.id {
        case "chalk":
            return UIFont(name: "MarkerFelt-Wide", size: size)
                ?? UIFont.systemFont(ofSize: size, weight: .bold)
        case "marker":
            let base = UIFont.systemFont(ofSize: size, weight: .bold)
            if let d = base.fontDescriptor.withDesign(.rounded) {
                return UIFont(descriptor: d, size: size)
            }
            return base
        case "script":
            return UIFont(name: "SnellRoundhand", size: size)
                ?? serif(size, .semibold, italic: true)
        case "type":
            return mono(size, .semibold)
        case "serif":
            return serif(size, .semibold, italic: true)
        default:
            return UIFont.systemFont(ofSize: size, weight: .semibold)
        }
    }

    @discardableResult
    static func drawText(_ ctx: CGContext, _ text: String, in rect: CGRect,
                         font: UIFont, color: UInt32, alpha: CGFloat = 1,
                         kern: CGFloat = 0, align: NSTextAlignment = .left,
                         lineSpacing: CGFloat = 0) {
        guard !text.isEmpty else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = align
        para.lineSpacing = lineSpacing
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: rgba(color, alpha),
            .kern: kern,
            .paragraphStyle: para,
        ]
        ctx.saveGState()
        text.draw(in: rect.integral, withAttributes: attrs)
        ctx.restoreGState()
    }

    /// Words with a soft light round them, as writing on a dark board.
    static func drawGlowingText(_ ctx: CGContext, _ text: String, in rect: CGRect,
                                font: UIFont, color: UInt32, align: NSTextAlignment = .center) {
        guard !text.isEmpty else { return }
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: rect.height * 0.42, color: rgba(0xffffff, 0.35))
        _ = drawText(ctx, text, in: rect, font: font, color: color, align: align)
        ctx.setShadow(offset: .zero, blur: rect.height * 0.12, color: rgba(0xffffff, 0.30))
        _ = drawText(ctx, text, in: rect, font: font, color: color, align: align)
        ctx.restoreGState()
        _ = drawText(ctx, text, in: rect, font: font, color: color, align: align)
    }

    // ---- geometry helpers -------------------------------------------------------

    static func drawCover(_ ctx: CGContext, _ image: CGImage, in rect: CGRect) {
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        guard iw > 0, ih > 0 else { return }
        let k = max(rect.width / iw, rect.height / ih)
        let dw = iw * k, dh = ih * k
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: rect.midX - dw / 2, y: rect.midY - dh / 2, width: dw, height: dh))
        ctx.restoreGState()
    }

    static func stroke(_ ctx: CGContext, _ path: CGPath, _ color: CGColor, _ width: CGFloat) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: max(0, radius), cornerHeight: max(0, radius), transform: nil)
    }

    static func linePath(_ from: CGPoint, _ to: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: from)
        path.addLine(to: to)
        return path
    }

    /// The plate aperture, ported from the Android studio: rect / dome / oval /
    /// arch / leaf / corner.
    static func aperture(_ die: String, _ r: CGRect) -> CGPath {
        let d = min(r.width, r.height)
        let path = CGMutablePath()
        switch die {
        case "oval":
            path.addEllipse(in: r)
        case "dome":
            path.addPath(rounded(r, d * 0.064))
        case "leaf":
            // two opposite corners rounded, the other two square
            let k = d * 0.32
            path.move(to: CGPoint(x: r.minX + k, y: r.minY))
            path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - k))
            path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY),
                        tangent2End: CGPoint(x: r.maxX - k, y: r.maxY), radius: k)
            path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            path.addLine(to: CGPoint(x: r.minX, y: r.minY + k))
            path.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY),
                        tangent2End: CGPoint(x: r.minX + k, y: r.minY), radius: k)
            path.closeSubpath()
        case "arch":
            path.move(to: CGPoint(x: r.minX, y: r.maxY))
            path.addLine(to: CGPoint(x: r.minX, y: r.minY + d * 0.41))
            path.addCurve(to: CGPoint(x: r.maxX, y: r.minY + d * 0.41),
                          control1: CGPoint(x: r.minX, y: r.minY - d * 0.133),
                          control2: CGPoint(x: r.maxX, y: r.minY - d * 0.133))
            path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            path.closeSubpath()
        case "corner":
            let c = d * 0.078
            path.move(to: CGPoint(x: r.minX + c, y: r.minY))
            path.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
            path.addLine(to: CGPoint(x: r.maxX, y: r.minY + c))
            path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
            path.addLine(to: CGPoint(x: r.maxX - c, y: r.maxY))
            path.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
            path.addLine(to: CGPoint(x: r.minX, y: r.maxY - c))
            path.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
            path.closeSubpath()
        default:
            path.addRect(r)
        }
        return path
    }

    /// The twin strokes a plate prints around its aperture.
    static func apertureStrokes(_ ctx: CGContext, _ die: String, _ r: CGRect, _ w: CGFloat, _ ink: UInt32) {
        stroke(ctx, aperture(die, r.insetBy(dx: -w * 0.009, dy: -w * 0.009)), rgba(ink, 0.39), w * 0.0032)
        stroke(ctx, aperture(die, r), rgba(ink, 0.47), w * 0.0012)
    }

    /// A hand-torn edge: the sides shaken a little, the same each time.
    static func decklePath(_ r: CGRect, _ amp: CGFloat) -> CGPath {
        let path = CGMutablePath()
        var rng = SeededRandom(7)
        var j: CGFloat = 0
        func side(_ p0: CGPoint, _ p1: CGPoint, _ nx: CGFloat, _ ny: CGFloat, _ first: Bool) {
            let n = 64
            for i in 0...n {
                let t = CGFloat(i) / CGFloat(n)
                j = j * 0.55 + (CGFloat(rng.next()) - 0.5) * 2 * amp * 0.9
                let x = p0.x + (p1.x - p0.x) * t + nx * j
                let y = p0.y + (p1.y - p0.y) * t + ny * j
                if first && i == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
        }
        side(CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), 0, 1, true)
        side(CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), 1, 0, false)
        side(CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), 0, 1, false)
        side(CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY), 1, 0, false)
        path.closeSubpath()
        return path
    }

    // ---- surfaces -----------------------------------------------------------------

    static func grain(_ ctx: CGContext, _ rect: CGRect, strength: CGFloat, seed: UInt32 = 11) {
        var rng = SeededRandom(seed)
        let area = rect.width * rect.height
        guard area > 1 else { return }
        let count = min(9000, Int(area / 700))
        ctx.saveGState()
        ctx.clip(to: rect)
        for _ in 0..<count {
            let x = rng.range(rect.minX, rect.maxX)
            let y = rng.range(rect.minY, rect.maxY)
            let light = rng.next() > 0.5
            let a = 0.05 * strength * (0.4 + rng.unit())
            ctx.setFillColor(light ? rgba(0xffffff, a) : rgba(0x000000, a))
            ctx.fill(CGRect(x: x, y: y, width: 1.3, height: 1.3))
        }
        ctx.restoreGState()
    }

    static func fibre(_ ctx: CGContext, _ rect: CGRect, strength: CGFloat, seed: UInt32 = 23) {
        var rng = SeededRandom(seed)
        ctx.saveGState()
        ctx.clip(to: rect)
        for _ in 0..<90 {
            let x = rng.range(rect.minX, rect.maxX)
            let y = rng.range(rect.minY, rect.maxY)
            let a = rng.range(0, .pi * 2)
            let l = rect.width * rng.range(0.004, 0.016)
            let dark = rng.next() > 0.5
            ctx.setStrokeColor(dark ? rgba(0x000000, 0.10 * strength) : rgba(0xffffff, 0.13 * strength))
            ctx.setLineWidth(0.9)
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addQuadCurve(to: CGPoint(x: x + cos(a) * l, y: y + sin(a) * l),
                             control: CGPoint(x: x + cos(a) * l * 0.5 + rng.range(-3, 3),
                                              y: y + sin(a) * l * 0.5))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    static func linen(_ ctx: CGContext, _ rect: CGRect, strength: CGFloat) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let step = max(3, rect.width / 320)
        var y = rect.minY
        while y < rect.maxY {
            ctx.setFillColor(rgba(0x000000, 0.045 * strength))
            ctx.fill(CGRect(x: rect.minX, y: y, width: rect.width, height: step * 0.34))
            y += step
        }
        var x = rect.minX
        while x < rect.maxX {
            ctx.setFillColor(rgba(0xffffff, 0.05 * strength))
            ctx.fill(CGRect(x: x, y: rect.minY, width: step * 0.34, height: rect.height))
            x += step
        }
        ctx.restoreGState()
        grain(ctx, rect, strength: strength * 0.7, seed: 31)
    }

    static func surface(_ ctx: CGContext, _ rect: CGRect, _ s: BinderySurface, strength: CGFloat) {
        switch s {
        case .gloss: break
        case .matte: grain(ctx, rect, strength: strength * 0.8)
        case .grain: grain(ctx, rect, strength: strength)
        case .fibre: fibre(ctx, rect, strength: strength)
        case .linen: linen(ctx, rect, strength: strength)
        }
    }

    // ---- source helpers -------------------------------------------------------------

    static func downscale(_ image: CGImage, maxLongEdge: CGFloat) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let m = max(w, h)
        guard m > maxLongEdge, maxLongEdge > 0 else { return image }
        let k = maxLongEdge / m
        let nw = max(1, Int(w * k)), nh = max(1, Int(h * k))
        guard let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(nw), height: CGFloat(nh)))
        return ctx.makeImage() ?? image
    }

    static func dateText(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy.MM.dd"
        return df.string(from: date)
    }

    static func monthText(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy.MM"
        return df.string(from: date)
    }

    static func shootingData() -> String { "1/125  F2.8  ISO 400" }

    static func renderer(_ width: CGFloat, _ height: CGFloat, opaque: Bool = false,
                         _ body: @escaping (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            .image { context in
                body(context.cgContext)
            }
    }

    // MARK: - 照片边框

    static func renderFrame(_ job: BinderyFrameJob) -> UIImage {
        let w = job.width
        guard let photo = job.source.cgImage else {
            return renderer(w, w, opaque: true) { _ in }
        }
        switch job.frame.id {
        case "galleryBlack":
            return frameGallery(job, w: w, photo: photo, dark: true)
        case "plaque":
            return framePlaque(job, w: w, photo: photo)
        case "filmstrip":
            return frameFilmstrip(job, w: w, photo: photo)
        case "instant":
            return frameInstant(job, w: w, photo: photo)
        case "postcard":
            return framePostcard(job, w: w, photo: photo)
        case "deckle":
            return frameDeckle(job, w: w, photo: photo)
        default:
            return frameGallery(job, w: w, photo: photo, dark: false)
        }
    }

    private static func frameGallery(_ job: BinderyFrameJob, w: CGFloat, photo: CGImage, dark: Bool) -> UIImage {
        let h = w * 1.18
        let bg: UInt32 = dark ? 0x101012 : 0xfbfaf7
        let ink: UInt32 = dark ? 0xe9e4d8 : 0x1c1c1e
        let window = CGRect(x: w * 0.09, y: h * 0.075, width: w * 0.82, height: h * 0.72)
        return renderer(w, h, opaque: true) { ctx in
            ctx.setFillColor(rgba(bg, 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            drawCover(ctx, photo, in: window)
            stroke(ctx, CGPath(rect: window, transform: nil), rgba(ink, dark ? 0.40 : 0.35), w * 0.0012)
            let name = job.source.film.uppercased()
            drawText(ctx, name, in: CGRect(x: w * 0.09, y: h * 0.815, width: w * 0.52, height: h * 0.045),
                     font: mono(w * 0.024, .medium), color: ink, alpha: 0.85,
                     kern: w * 0.0028, align: .left)
            drawText(ctx, dateText(job.source.date),
                     in: CGRect(x: w * 0.52, y: h * 0.82, width: w * 0.39, height: h * 0.04),
                     font: mono(w * 0.020), color: ink, alpha: 0.5,
                     kern: w * 0.0016, align: .right)
            if job.exif {
                drawText(ctx, "\(name) · \(shootingData())",
                         in: CGRect(x: w * 0.09, y: h * 0.88, width: w * 0.82, height: h * 0.035),
                         font: mono(w * 0.015), color: ink, alpha: 0.42,
                         kern: w * 0.0012, align: .center)
            }
            stroke(ctx, linePath(CGPoint(x: w * 0.09, y: h * 0.945), CGPoint(x: w * 0.91, y: h * 0.945)),
                   rgba(ink, 0.18), w * 0.0010)
        }
    }

    private static func framePlaque(_ job: BinderyFrameJob, w: CGFloat, photo: CGImage) -> UIImage {
        let h = w * 1.30
        let mat = CGRect(x: w * 0.10, y: h * 0.08, width: w * 0.80, height: h * 0.70)
        let window = CGRect(x: w * 0.145, y: h * 0.115, width: w * 0.71, height: h * 0.525)
        let plaque = CGRect(x: w * 0.27, y: h * 0.845, width: w * 0.46, height: h * 0.085)
        return renderer(w, h, opaque: true) { ctx in
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: [rgba(0x3d3d44, 1), rgba(0x232327, 1)] as CFArray,
                                      locations: [0, 1])!
            ctx.drawRadialGradient(gradient,
                                   startCenter: CGPoint(x: w * 0.5, y: h * 0.30), startRadius: 0,
                                   endCenter: CGPoint(x: w * 0.5, y: h * 0.30), endRadius: w * 0.85,
                                   options: [.drawsAfterEndLocation])
            grain(ctx, CGRect(x: 0, y: 0, width: w, height: h), strength: 0.9, seed: 41)
            // the mat, with a soft drop shadow
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: w * 0.014), blur: w * 0.035, color: rgba(0x000000, 0.45))
            ctx.addPath(rounded(mat, w * 0.004))
            ctx.setFillColor(rgba(0xf4f1ea, 1))
            ctx.fillPath()
            ctx.restoreGState()
            drawCover(ctx, photo, in: window)
            stroke(ctx, CGPath(rect: window, transform: nil), rgba(0x000000, 0.22), w * 0.0022)
            // the brass plaque
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: w * 0.006), blur: w * 0.016, color: rgba(0x000000, 0.45))
            ctx.addPath(rounded(plaque, w * 0.008))
            let brass = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [rgba(0xd6c287, 1), rgba(0xa89152, 1)] as CFArray,
                                   locations: [0, 1])!
            ctx.addPath(rounded(plaque, w * 0.008))
            ctx.clip()
            ctx.drawLinearGradient(brass,
                                   start: CGPoint(x: plaque.minX, y: plaque.minY),
                                   end: CGPoint(x: plaque.minX, y: plaque.maxY), options: [])
            ctx.restoreGState()
            drawText(ctx, job.source.film.uppercased(),
                     in: CGRect(x: plaque.minX, y: plaque.minY + plaque.height * 0.12,
                                width: plaque.width, height: plaque.height * 0.46),
                     font: serif(w * 0.023, .semibold), color: 0x35290f, align: .center)
            drawText(ctx, "\(shootingData()) · \(dateText(job.source.date))",
                     in: CGRect(x: plaque.minX, y: plaque.minY + plaque.height * 0.55,
                                width: plaque.width, height: plaque.height * 0.36),
                     font: mono(w * 0.013), color: 0x35290f, alpha: 0.75, align: .center)
        }
    }

    private static func frameFilmstrip(_ job: BinderyFrameJob, w: CGFloat, photo: CGImage) -> UIImage {
        let h = w * 1.34
        let window = CGRect(x: w * 0.07, y: h * 0.135, width: w * 0.86, height: h * 0.755)
        return renderer(w, h, opaque: true) { ctx in
            ctx.setFillColor(rgba(0x151311, 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            grain(ctx, CGRect(x: 0, y: 0, width: w, height: h), strength: 1.1, seed: 17)
            drawCover(ctx, photo, in: window)
            stroke(ctx, CGPath(rect: window, transform: nil), rgba(0xd98a3a, 0.28), w * 0.0014)
            // sprocket holes, top and bottom bands
            let holeW = w * 0.042, holeH = h * 0.024, pitch = w * 0.075
            var x = w * 0.035
            while x + holeW < w - w * 0.02 {
                for bandTop in [h * 0.022, h * 0.928] {
                    ctx.setFillColor(rgba(0x060607, 1))
                    ctx.fill(CGRect(x: x, y: bandTop, width: holeW, height: holeH).insetBy(dx: 0, dy: holeH * 0.08))
                }
                x += pitch
            }
            let orange: UInt32 = 0xd98a3a
            drawText(ctx, "ONE PHOTO 400",
                     in: CGRect(x: w * 0.07, y: h * 0.045, width: w * 0.4, height: h * 0.045),
                     font: mono(w * 0.017, .medium), color: orange, alpha: 0.9,
                     kern: w * 0.002, align: .left)
            drawText(ctx, "▸ 12   12A",
                     in: CGRect(x: w * 0.5, y: h * 0.045, width: w * 0.43, height: h * 0.045),
                     font: mono(w * 0.017, .medium), color: orange, alpha: 0.9,
                     kern: w * 0.002, align: .right)
            drawText(ctx, "SAFETY FILM · 35MM",
                     in: CGRect(x: w * 0.07, y: h * 0.925, width: w * 0.4, height: h * 0.045),
                     font: mono(w * 0.017, .medium), color: orange, alpha: 0.9,
                     kern: w * 0.002, align: .left)
            drawText(ctx, dateText(job.source.date),
                     in: CGRect(x: w * 0.5, y: h * 0.925, width: w * 0.43, height: h * 0.045),
                     font: mono(w * 0.017, .medium), color: orange, alpha: 0.9,
                     kern: w * 0.002, align: .right)
            if job.exif {
                drawText(ctx, "\(job.source.film.uppercased()) · \(shootingData())",
                         in: CGRect(x: w * 0.07, y: h * 0.965, width: w * 0.86, height: h * 0.028),
                         font: mono(w * 0.012), color: orange, alpha: 0.55,
                         kern: w * 0.0014, align: .center)
            }
        }
    }

    private static func frameInstant(_ job: BinderyFrameJob, w: CGFloat, photo: CGImage) -> UIImage {
        let h = w * 1.24
        let card = CGRect(x: w * 0.05, y: h * 0.035, width: w * 0.90, height: h * 0.93)
        let window = CGRect(x: w * 0.105, y: h * 0.085, width: w * 0.79, height: h * 0.60)
        return renderer(w, h, opaque: true) { ctx in
            ctx.setFillColor(rgba(0xffffff, 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: w * 0.014), blur: w * 0.035, color: rgba(0x000000, 0.32))
            ctx.addPath(rounded(card, w * 0.006))
            ctx.setFillColor(rgba(0xf7f6f1, 1))
            ctx.fillPath()
            ctx.restoreGState()
            drawCover(ctx, photo, in: window)
            stroke(ctx, CGPath(rect: window, transform: nil), rgba(0x000000, 0.12), w * 0.002)
            drawText(ctx, job.source.film.uppercased(),
                     in: CGRect(x: window.minX, y: window.maxY + h * 0.028,
                                width: w * 0.42, height: h * 0.04),
                     font: mono(w * 0.018), color: 0x3a3833, alpha: 0.62,
                     kern: w * 0.0018, align: .left)
            drawText(ctx, dateText(job.source.date),
                     in: CGRect(x: w * 0.46, y: window.maxY + h * 0.024,
                                width: window.maxX - w * 0.46, height: h * 0.05),
                     font: handFont(BinderyHandCatalog.by(id: "script"), w * 0.026),
                     color: 0x3a3833, alpha: 0.55, align: .right)
            if job.exif {
                drawText(ctx, shootingData(),
                         in: CGRect(x: window.minX, y: card.maxY - h * 0.055,
                                    width: window.width, height: h * 0.032),
                         font: mono(w * 0.014), color: 0x3a3833, alpha: 0.35,
                         kern: w * 0.0014, align: .center)
            }
        }
    }

    private static func framePostcard(_ job: BinderyFrameJob, w: CGFloat, photo: CGImage) -> UIImage {
        let h = w * 1.22
        let card = CGRect(x: w * 0.055, y: h * 0.045, width: w * 0.89, height: h * 0.91)
        let window = CGRect(x: w * 0.105, y: h * 0.09, width: w * 0.79, height: h * 0.52)
        return renderer(w, h, opaque: true) { ctx in
            ctx.setFillColor(rgba(0xffffff, 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: w * 0.010), blur: w * 0.026, color: rgba(0x000000, 0.24))
            ctx.setFillColor(rgba(0xf2ecdd, 1))
            ctx.fill(card)
            ctx.restoreGState()
            surface(ctx, card, .fibre, strength: 1)
            drawCover(ctx, photo, in: window)
            stroke(ctx, CGPath(rect: window, transform: nil), rgba(0x000000, 0.16), w * 0.0018)
            // the address side: ruled lines and a stamp box
            let lineInk = rgba(0x8a7f66, 0.55)
            for i in 1...3 {
                let y = h * (0.665 + CGFloat(i) * 0.052)
                ctx.setStrokeColor(lineInk)
                ctx.setLineWidth(w * 0.0012)
                ctx.move(to: CGPoint(x: w * 0.105, y: y))
                ctx.addLine(to: CGPoint(x: w * 0.60, y: y))
                ctx.strokePath()
            }
            let stamp = CGRect(x: w * 0.715, y: h * 0.645, width: w * 0.155, height: h * 0.135)
            ctx.setStrokeColor(rgba(0x8a7f66, 0.75))
            ctx.setLineWidth(w * 0.0016)
            ctx.setLineDash(phase: 0, lengths: [w * 0.008, w * 0.006])
            ctx.addRect(stamp)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            drawText(ctx, "POST",
                     in: CGRect(x: stamp.minX, y: stamp.minY + stamp.height * 0.14,
                                width: stamp.width, height: stamp.height * 0.36),
                     font: mono(w * 0.014, .medium), color: 0x6e6552, alpha: 0.8,
                     kern: w * 0.003, align: .center)
            drawText(ctx, "CARD",
                     in: CGRect(x: stamp.minX, y: stamp.minY + stamp.height * 0.50,
                                width: stamp.width, height: stamp.height * 0.36),
                     font: mono(w * 0.014, .medium), color: 0x6e6552, alpha: 0.8,
                     kern: w * 0.003, align: .center)
            drawText(ctx, job.source.film.uppercased(),
                     in: CGRect(x: w * 0.105, y: h * 0.845, width: w * 0.5, height: h * 0.04),
                     font: mono(w * 0.017, .medium), color: 0x3a352c, alpha: 0.75,
                     kern: w * 0.002, align: .left)
            drawText(ctx, "\(dateText(job.source.date))\(job.exif ? " · \(shootingData())" : "")",
                     in: CGRect(x: w * 0.55, y: h * 0.848, width: w * 0.345, height: h * 0.04),
                     font: mono(w * 0.014), color: 0x3a352c, alpha: 0.5,
                     kern: w * 0.0014, align: .right)
        }
    }

    private static func frameDeckle(_ job: BinderyFrameJob, w: CGFloat, photo: CGImage) -> UIImage {
        let h = w * 1.18
        let card = CGRect(x: w * 0.03, y: h * 0.03, width: w * 0.94, height: h * 0.94)
        let window = CGRect(x: w * 0.09, y: h * 0.09, width: w * 0.82, height: h * 0.70)
        return renderer(w, h, opaque: true) { ctx in
            ctx.setFillColor(rgba(0xf6f3ec, 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: w * 0.010), blur: w * 0.026, color: rgba(0x000000, 0.22))
            ctx.addPath(decklePath(card, w * 0.012))
            ctx.setFillColor(rgba(0xf4f0e6, 1))
            ctx.fillPath()
            ctx.restoreGState()
            surface(ctx, card, .fibre, strength: 1)
            drawCover(ctx, photo, in: window)
            drawText(ctx, "\(job.source.film.uppercased()) · \(dateText(job.source.date))",
                     in: CGRect(x: w * 0.09, y: h * 0.83, width: w * 0.82, height: h * 0.04),
                     font: mono(w * 0.017), color: 0x3a3833, alpha: 0.55,
                     kern: w * 0.002, align: .center)
            if job.exif {
                drawText(ctx, shootingData(),
                         in: CGRect(x: w * 0.09, y: h * 0.875, width: w * 0.82, height: h * 0.032),
                         font: mono(w * 0.013), color: 0x3a3833, alpha: 0.35,
                         kern: w * 0.0014, align: .center)
            }
        }
    }

    // MARK: - 拼图

    static func renderCollage(_ job: BinderyCollageJob) -> UIImage {
        let w = job.width
        let h = w * 1.25
        let layout = job.layout.clamped()
        let sources = Array(job.sources.prefix(layout.slots.count))
        return renderer(w, h, opaque: true) { ctx in
            drawGround(ctx, w, h, job.ground, sources)
            for (index, source) in sources.enumerated() {
                guard let photo = source.cgImage, index < layout.slots.count else { continue }
                drawPrint(ctx, w, job.paper, photo, slot: layout.slots[index],
                          tilt: layout.tilts.indices.contains(index) ? layout.tilts[index] : 0,
                          frameNumber: index + 1, month: monthText(source.date))
            }
            drawCaption(ctx, w, h, job)
        }
    }

    /// The board: a pool of light high in the middle falling to dark corners,
    /// and a fine grain.
    private static func drawGround(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat,
                                   _ ground: BinderyGroundOption, _ sources: [BinderySource]) {
        var light = ground.light
        var dark = ground.dark
        if ground.id == "auto" {
            var r: UInt32 = 0, g: UInt32 = 0, b: UInt32 = 0, n: UInt32 = 0
            for source in sources.prefix(4) {
                guard let img = source.cgImage else { continue }
                let px = averageColor(img)
                r += px.0; g += px.1; b += px.2; n += 1
            }
            guard n > 0 else {
                light = 0x4a4b4e; dark = 0x18181a
                return finishGround(ctx, w, h, light, dark)
            }
            let avg: UInt32 = ((r / n) << 16) | ((g / n) << 8) | (b / n)
            light = lift(avg, 1.25)
            dark = scaleDown(avg, 0.30)
        }
        finishGround(ctx, w, h, light, dark)
    }

    private static func finishGround(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat,
                                     _ light: UInt32, _ dark: UInt32) {
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [rgba(light, 1),
                                           rgba(mix(light, dark, 0.55), 1),
                                           rgba(dark, 1)] as CFArray,
                                  locations: [0, 0.55, 1])!
        ctx.drawRadialGradient(gradient,
                               startCenter: CGPoint(x: w * 0.5, y: h * 0.40), startRadius: 0,
                               endCenter: CGPoint(x: w * 0.5, y: h * 0.40), endRadius: max(w, h) * 0.78,
                               options: [.drawsAfterEndLocation])
        let foot = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [rgba(0x000000, 0), rgba(0x000000, 0.25)] as CFArray,
                              locations: [0, 1])!
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: h * 0.55, width: w, height: h * 0.45))
        ctx.drawLinearGradient(foot,
                               start: CGPoint(x: 0, y: h * 0.55), end: CGPoint(x: 0, y: h),
                               options: [])
        ctx.restoreGState()
        grain(ctx, CGRect(x: 0, y: 0, width: w, height: h), strength: 0.55, seed: 3)
    }

    private static func averageColor(_ image: CGImage) -> (UInt32, UInt32, UInt32) {
        let small = downscale(image, maxLongEdge: 24)
        let w = small.width, h = small.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(small, in: CGRect(x: 0, y: 0, width: w, height: h))
        var r: UInt64 = 0, g: UInt64 = 0, b: UInt64 = 0
        for i in stride(from: 0, to: pixels.count, by: 16) {
            r += UInt64(pixels[i]); g += UInt64(pixels[i + 1]); b += UInt64(pixels[i + 2])
        }
        let n = UInt64(pixels.count / 16)
        guard n > 0 else { return (0x44, 0x45, 0x48) }
        return (UInt32(r / n), UInt32(g / n), UInt32(b / n))
    }

    private static func lift(_ v: UInt32, _ k: CGFloat) -> UInt32 {
        func ch(_ s: UInt32) -> CGFloat { CGFloat((v >> s) & 0xff) }
        func back(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UInt32 {
            let m: CGFloat = max(r, max(g, b)) / 255
            let capped = min(0.62, m * k)
            let scale = m > 0 ? capped / m : 0
            return (UInt32(min(255, ch(16) * scale).rounded()) << 16)
                | (UInt32(min(255, ch(8) * scale).rounded()) << 8)
                | UInt32(min(255, ch(0) * scale).rounded())
        }
        return back(ch(16), ch(8), ch(0))
    }

    private static func scaleDown(_ v: UInt32, _ k: CGFloat) -> UInt32 {
        let r = CGFloat((v >> 16) & 0xff) * k
        let g = CGFloat((v >> 8) & 0xff) * k
        let b = CGFloat(v & 0xff) * k
        return (UInt32(r.rounded()) << 16) | (UInt32(g.rounded()) << 8) | UInt32(b.rounded())
    }

    /// One print drawn about its slot: shadow, card, photo, the card's own marks.
    private static func drawPrint(_ ctx: CGContext, _ w: CGFloat, _ paper: BinderyPaperOption,
                                  _ photo: CGImage, slot: CGRect, tilt: Double,
                                  frameNumber: Int, month: String) {
        let winW = slot.width * w
        let winH = slot.height * w
        let center = CGPoint(x: (slot.midX) * w, y: (slot.midY) * w)
        let isFilm = paper.id == "film"
        let isBare = paper.id == "bare"

        var cardW = winW * (1 + 2 * paper.side)
        var cardH = winH + winW * (paper.top + paper.bottom)
        if isFilm {
            if winH > winW {
                cardW = winW * 1.30
                cardH = winH + winW * 0.09
            } else {
                cardW = winW * 1.09
                cardH = winH * 1.30
            }
        }
        if isBare {
            cardW = winW * 1.02
            cardH = winH * 1.02
        }
        let card = CGRect(x: -cardW / 2, y: -cardH / 2, width: cardW, height: cardH)
        let window = CGRect(x: -winW / 2, y: -winH / 2, width: winW, height: winH)

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: CGFloat(tilt) * .pi / 180)

        let cardPath: CGPath
        if isBare {
            cardPath = rounded(window, w * 0.012)
        } else if paper.id == "deckle" {
            cardPath = decklePath(card, w * 0.008)
        } else {
            cardPath = rounded(card, paper.id == "mount" ? cardW * 0.035 : cardW * 0.008)
        }

        // shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: w * 0.016), blur: w * 0.035, color: rgba(0x000000, 0.42))
        ctx.addPath(cardPath)
        ctx.setFillColor(rgba(paper.color, isBare ? 0 : 1))
        ctx.fillPath()
        ctx.restoreGState()

        if !isBare {
            ctx.addPath(cardPath)
            ctx.setFillColor(rgba(paper.color, 1))
            ctx.fillPath()
            ctx.saveGState()
            ctx.addPath(cardPath)
            ctx.clip()
            surface(ctx, card, paper.surface, strength: 1)
            // light falls from above
            let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [rgba(0xffffff, 0.10), rgba(0xffffff, 0), rgba(0x000000, 0.10)] as CFArray,
                                   locations: [0, 0.45, 1])!
            ctx.drawLinearGradient(sheen,
                                   start: CGPoint(x: 0, y: card.minY), end: CGPoint(x: 0, y: card.maxY),
                                   options: [])
            ctx.restoreGState()
        }

        if isFilm {
            drawFilmHoles(ctx, w, window, card, portrait: winH > winW)
        }

        // the photo in its window
        let windowPath: CGPath
        if isBare {
            windowPath = rounded(window, w * 0.012)
        } else if paper.id == "mount" {
            windowPath = rounded(window, w * 0.02)
        } else {
            windowPath = CGPath(rect: window, transform: nil)
        }
        ctx.saveGState()
        ctx.addPath(windowPath)
        ctx.clip()
        drawCover(ctx, photo, in: window)
        ctx.restoreGState()
        if !isBare && !isFilm {
            stroke(ctx, windowPath, rgba(0x000000, 0.16), w * 0.0025)
        }

        drawPaperMarks(ctx, w, paper, card, window, frameNumber: frameNumber, month: month, portrait: winH > winW)
        ctx.restoreGState()
    }

    private static func drawFilmHoles(_ ctx: CGContext, _ w: CGFloat,
                                      _ window: CGRect, _ card: CGRect, portrait: Bool) {
        ctx.saveGState()
        ctx.setFillColor(rgba(0x060607, 1))
        if portrait {
            let band = window.minX - card.minX
            let hw = band * 0.30, hh = band * 0.22
            var y = card.minY + hh
            while y < card.maxY - hh {
                for x in [card.minX + band * 0.42, card.maxX - band * 0.42] {
                    ctx.addPath(rounded(CGRect(x: x - hw / 2, y: y - hh / 2, width: hw, height: hh), hh * 0.28))
                    ctx.fillPath()
                }
                y += hh * 2.6
            }
        } else {
            let band = window.minY - card.minY
            let hw = band * 0.22, hh = band * 0.30
            var x = card.minX + hw
            while x < card.maxX - hw {
                for y in [card.minY + band * 0.42, card.maxY - band * 0.42] {
                    ctx.addPath(rounded(CGRect(x: x - hw / 2, y: y - hh / 2, width: hw, height: hh), hw * 0.28))
                    ctx.fillPath()
                }
                x += hw * 2.6
            }
        }
        ctx.restoreGState()
    }

    private static func drawPaperMarks(_ ctx: CGContext, _ w: CGFloat, _ paper: BinderyPaperOption,
                                       _ card: CGRect, _ window: CGRect,
                                       frameNumber: Int, month: String, portrait: Bool) {
        let ink: UInt32 = luma(paper.color) > 0.5 ? 0x3a3833 : 0xe6e1d6
        let cw = card.width
        switch paper.id {
        case "card":
            drawText(ctx, "ONE PHOTO  ·  \(month)",
                     in: CGRect(x: card.minX, y: card.minY + (window.minY - card.minY) * 0.42,
                                width: cw, height: cw * 0.05),
                     font: mono(cw * 0.030), color: ink, alpha: 0.75,
                     kern: cw * 0.004, align: .center)
        case "mount":
            drawText(ctx, String(format: "· %02d", frameNumber),
                     in: CGRect(x: card.minX, y: card.maxY - (card.maxY - window.maxY) * 0.62,
                                width: cw, height: cw * 0.04),
                     font: mono(cw * 0.024, .medium), color: ink, alpha: 0.55,
                     kern: cw * 0.006, align: .center)
        case "instant":
            drawText(ctx, month,
                     in: CGRect(x: window.minX, y: card.maxY - (card.maxY - window.maxY) * 0.72,
                                width: window.width, height: cw * 0.045),
                     font: serif(cw * 0.028), color: ink, alpha: 0.5, align: .right)
        case "postcard":
            let lineInk = rgba(ink, 0.4)
            for i in 1...3 {
                let y = window.maxY + (card.maxY - window.maxY) * CGFloat(i) / 4.2
                ctx.setStrokeColor(lineInk)
                ctx.setLineWidth(cw * 0.0016)
                ctx.move(to: CGPoint(x: card.minX + cw * 0.07, y: y))
                ctx.addLine(to: CGPoint(x: card.maxX - cw * 0.30, y: y))
                ctx.strokePath()
            }
            let stamp = CGRect(x: card.maxX - cw * 0.22, y: window.maxY + cw * 0.045,
                               width: cw * 0.15, height: cw * 0.155)
            ctx.setStrokeColor(rgba(ink, 0.5))
            ctx.setLineWidth(cw * 0.002)
            ctx.setLineDash(phase: 0, lengths: [cw * 0.01, cw * 0.006])
            ctx.addRect(stamp)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            drawText(ctx, "POST\nCARD",
                     in: CGRect(x: stamp.minX, y: stamp.minY + stamp.height * 0.10,
                                width: stamp.width, height: stamp.height * 0.9),
                     font: mono(cw * 0.020, .medium), color: ink, alpha: 0.6,
                     kern: cw * 0.004, align: .center, lineSpacing: cw * 0.006)
        case "film":
            let orange: UInt32 = 0xd98a3a
            let texts = ["PHOTO 400", "▸ \(frameNumber % 37)", "\(frameNumber % 37)A"]
            let positions: [CGFloat] = [0.18, 0.52, 0.82]
            if portrait {
                let size = (card.maxX - window.maxX) * 0.20
                for (t, at) in zip(texts, positions) {
                    ctx.saveGState()
                    let x = window.maxX + (card.maxX - window.maxX) * 0.5
                    let y = window.minY + window.height * at
                    ctx.translateBy(x: x, y: y)
                    ctx.rotate(by: .pi / 2)
                    drawText(ctx, t, in: CGRect(x: -cw * 0.2, y: -size * 0.6, width: cw * 0.4, height: size * 1.4),
                             font: mono(size, .medium), color: orange, alpha: 0.9, kern: size * 0.1, align: .center)
                    ctx.restoreGState()
                }
            } else {
                let size = (card.maxY - window.maxY) * 0.20
                for (t, at) in zip(texts, positions) {
                    drawText(ctx, t,
                             in: CGRect(x: window.minX + window.width * at - cw * 0.15,
                                        y: window.maxY + (card.maxY - window.maxY) * 0.28,
                                        width: cw * 0.30, height: size * 1.6),
                             font: mono(size, .medium), color: orange, alpha: 0.9,
                             kern: size * 0.1, align: .center)
                }
            }
        default:
            break
        }
    }

    private static func drawCaption(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat,
                                    _ job: BinderyCollageJob) {
        let text = job.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let size = w * 0.055
        let font = handFont(job.hand, size)
        let rect = CGRect(x: w * 0.06, y: h * 0.885, width: w * 0.88, height: h * 0.10)
        let dark = luma(job.ink) > 0.5
        if dark {
            drawGlowingText(ctx, text, in: rect, font: font, color: job.ink)
        } else {
            _ = drawText(ctx, text, in: rect, font: font, color: job.ink, align: .center)
        }
    }

    // MARK: - 照片书

    /// Ported from the Android studio's leaf recipes: photo boxes in shares of
    /// the page, with a fallback when the count doesn't match the recipe.
    static func leafBoxes(_ kind: String, count: Int, right: Bool) -> [CGRect] {
        func f(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: w, height: h)
        }
        if count <= 0 { return [] }
        let cap = BinderyEditionCatalog.capacity(of: kind)
        if count != cap {
            switch count {
            case 1: return leafBoxes("window", count: 1, right: right)
            case 2: return leafBoxes("stack", count: 2, right: right)
            case 3: return leafBoxes("hero", count: 3, right: right)
            default:
                let field = CGRect(x: 0.072, y: 0.083, width: 0.856, height: 0.762)
                let gap = 0.016
                let rows = Int(ceil(Double(count) / 2.0))
                let cw = (field.width - gap) / 2
                let ch = (field.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
                return (0..<count).map { i in
                    let r = i / 2, c = i % 2
                    return CGRect(x: field.minX + CGFloat(c) * (cw + gap),
                                  y: field.minY + CGFloat(r) * (ch + gap),
                                  width: cw, height: ch)
                }
            }
        }
        switch kind {
        case "roundel": return [f(0.158, 0.201, 0.684, 0.513)]
        case "folding": return (0..<3).map { f(0.107 + CGFloat($0) * 0.268, 0.139, 0.25, 0.62) }
        case "scroll": return [f(right ? 0.258 : 0.198, 0.061, 0.544, 0.779)]
        case "panorama": return [f(0, 0.327, 1.0, 0.428)]
        case "ribbon": return [f(0.065, 0.086, 0.39, 0.327), f(0.065, 0.433, 0.39, 0.327),
                               f(0.482, 0.086, 0.453, 0.674)]
        case "letter": return [f(0.129, 0.19, 0.742, 0.453)]
        case "pair": return [f(0.076, 0.122, 0.413, 0.452), f(0.512, 0.362, 0.413, 0.452)]
        case "memento": return [f(0.109, 0.073, 0.501, 0.308), f(0.275, 0.45, 0.613, 0.36)]
        case "bleed": return [f(0, 0, 1.0, 0.837)]
        case "horizon": return [f(0, 0.204, 1.0, 0.51)]
        case "float": return [f(0.207, 0.211, 0.586, 0.48)]
        case "portrait": return [f(0.14, 0.085, 0.72, 0.746)]
        case "cinema": return [f(0, 0.322, 1.0, 0.314)]
        case "column": return [f(right ? 0.23 : 0, 0.05, 0.77, 0.78)]
        case "island": return [f(right ? 0.372 : 0.09, 0.304, 0.538, 0.32)]
        case "diptych": return [f(0.06, 0.155, 0.431, 0.594), f(0.509, 0.155, 0.431, 0.594)]
        case "sequence": return (0..<3).map { f(0.073, 0.063 + CGFloat($0) * 0.266, 0.854, 0.253) }
        case "uneven": return [f(0.062, 0.062, 0.876, 0.497),
                               f(right ? 0.432 : 0.062, 0.578, 0.506, 0.265)]
        case "slant": return [f(0.105, 0.076, 0.599, 0.358), f(0.309, 0.473, 0.599, 0.358)]
        case "negative": return [f(0, 0.086, 0.483, 0.479), f(0.517, 0.36, 0.483, 0.479)]
        case "stack": return [f(0.106, 0.078, 0.788, 0.369), f(0.106, 0.463, 0.788, 0.369)]
        case "hero": return [f(0.071, 0.066, 0.858, 0.487), f(0.071, 0.567, 0.42, 0.279),
                             f(0.509, 0.567, 0.42, 0.279)]
        case "proof": return (0..<6).map { f(0.067 + CGFloat($0 % 2) * 0.444,
                                             0.073 + CGFloat($0 / 2) * 0.262, 0.422, 0.236) }
        case "cluster": return (0..<4).map { f(0.087 + CGFloat($0 % 2) * 0.425,
                                               0.113 + CGFloat($0 / 2) * 0.369, 0.402, 0.341) }
        case "mosaic": return [f(0.05, 0.051, 0.55, 0.482), f(0.615, 0.051, 0.335, 0.235),
                               f(0.615, 0.298, 0.335, 0.235), f(0.05, 0.546, 0.355, 0.302),
                               f(0.42, 0.546, 0.53, 0.302)]
        default: return [f(0.099, 0.171, 0.802, 0.609)]
        }
    }

    static func planBook(_ edition: BinderyEdition, photoCount: Int) -> [BinderyBookPage] {
        var pages: [BinderyBookPage] = [BinderyBookPage(leaf: nil, photoStart: 0, photoCount: 0)]
        var cursor = 0
        var pi = 0
        while cursor < photoCount {
            let leaf = edition.leaf(pi)
            let cap = BinderyEditionCatalog.capacity(of: leaf)
            let n = max(1, min(cap, photoCount - cursor))
            pages.append(BinderyBookPage(leaf: leaf, photoStart: cursor, photoCount: n))
            cursor += n
            pi += 1
        }
        return pages
    }

    static func bookPageCount(_ job: BinderyBookJob) -> Int {
        planBook(job.edition, photoCount: job.sources.count).count
    }

    /// Page aspect 1 : 1.414. Page 0 is the cover; each later page carries one
    /// leaf recipe's photos, plate marks and caption.
    static func renderBookPage(_ job: BinderyBookJob, page: Int) -> UIImage {
        let w = job.width
        let h = w * 1.414
        let pages = planBook(job.edition, photoCount: job.sources.count)
        let edition = job.edition
        if page <= 0 || page >= pages.count {
            return renderCover(job, w: w, h: h)
        }
        let spec = pages[page]
        let leaf = spec.leaf ?? "window"
        var boxes = leafBoxes(leaf, count: spec.photoCount,
                              right: page % 2 == 0)
        // heading pages set their photos lower, like a chapter opening
        if edition.heading {
            let field = CGRect(x: 0.05, y: 0.115, width: 0.90, height: 0.72)
            boxes = boxes.map { box in
                CGRect(x: field.minX + box.minX * field.width,
                       y: field.minY + box.minY * field.height,
                       width: box.width * field.width,
                       height: box.height * field.height)
            }
        }
        return renderer(w, h, opaque: true) { ctx in
            ctx.setFillColor(rgba(edition.paper, 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            grain(ctx, CGRect(x: 0, y: 0, width: w, height: h), strength: 0.5, seed: UInt32(page) * 7 + 5)
            drawSpine(ctx, w, h, edition)
            drawPlateMark(ctx, w, h, edition, page: page)
            var slot = 0
            for box in boxes {
                let rect = CGRect(x: box.minX * w, y: box.minY * h, width: box.width * w, height: box.height * h)
                let index = spec.photoStart + slot
                slot += 1
                guard index < job.sources.count, let photo = job.sources[index].cgImage else { continue }
                drawCover(ctx, photo, in: rect)
                apertureStrokes(ctx, edition.die, rect, w, edition.ink)
            }
            // caption band
            let leafLabel = leaf.uppercased()
            drawText(ctx, leafLabel,
                     in: CGRect(x: w * 0.055, y: h * 0.915, width: w * 0.45, height: h * 0.03),
                     font: mono(w * 0.015, .medium), color: edition.ink, alpha: 0.5,
                     kern: w * 0.0022, align: .left)
            drawText(ctx, String(format: "· %02d ·", page),
                     in: CGRect(x: w * 0.35, y: h * 0.955, width: w * 0.30, height: h * 0.028),
                     font: mono(w * 0.014), color: edition.ink, alpha: 0.45,
                     kern: w * 0.002, align: .center)
            if job.dates, job.sources.indices.contains(spec.photoStart) {
                let date = dateText(job.sources[spec.photoStart].date)
                drawText(ctx, date,
                         in: CGRect(x: w * 0.50, y: h * 0.915, width: w * 0.445, height: h * 0.03),
                         font: mono(w * 0.014), color: edition.ink, alpha: 0.45,
                         kern: w * 0.0016, align: .right)
            }
        }
    }

    private static func renderCover(_ job: BinderyBookJob, w: CGFloat, h: CGFloat) -> UIImage {
        let edition = job.edition
        let title = job.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return renderer(w, h, opaque: true) { ctx in
            ctx.setFillColor(rgba(edition.cover, 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            grain(ctx, CGRect(x: 0, y: 0, width: w, height: h), strength: 0.6, seed: 9)
            // the double rule
            stroke(ctx, CGPath(rect: CGRect(x: w * 0.055, y: h * 0.045, width: w * 0.89, height: h * 0.91), transform: nil),
                   rgba(edition.ink, 0.35), w * 0.0014)
            stroke(ctx, CGPath(rect: CGRect(x: w * 0.063, y: h * 0.053, width: w * 0.874, height: h * 0.894), transform: nil),
                   rgba(edition.ink, 0.16), w * 0.0010)
            // sample window with the book's first photograph
            if let first = job.sources.first?.cgImage {
                let window = CGRect(x: w * 0.26, y: h * 0.155, width: w * 0.48, height: h * 0.30)
                ctx.saveGState()
                ctx.addPath(aperture(edition.die, window))
                ctx.clip()
                drawCover(ctx, first, in: window)
                ctx.restoreGState()
                apertureStrokes(ctx, edition.die, window, w, edition.ink)
            }
            drawText(ctx, "· \(edition.section) ·",
                     in: CGRect(x: w * 0.12, y: h * 0.545, width: w * 0.76, height: h * 0.035),
                     font: mono(w * 0.018, .medium), color: edition.ink, alpha: 0.65,
                     kern: w * 0.006, align: .center)
            drawText(ctx, title.isEmpty ? edition.title : title,
                     in: CGRect(x: w * 0.10, y: h * 0.595, width: w * 0.80, height: h * 0.135),
                     font: serif(w * 0.058, .semibold), color: edition.ink, align: .center,
                     lineSpacing: w * 0.010)
            drawText(ctx, String(format: "EDITION NO. %02d", edition.number),
                     in: CGRect(x: w * 0.20, y: h * 0.775, width: w * 0.60, height: h * 0.03),
                     font: mono(w * 0.016), color: edition.ink, alpha: 0.5,
                     kern: w * 0.004, align: .center)
            drawText(ctx, "ONE PHOTO PRESS · MMXXVII",
                     in: CGRect(x: w * 0.15, y: h * 0.905, width: w * 0.70, height: h * 0.028),
                     font: mono(w * 0.013), color: edition.ink, alpha: 0.42,
                     kern: w * 0.003, align: .center)
        }
    }

    private static func drawSpine(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat, _ edition: BinderyEdition) {
        let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [rgba(0x000000, 0.10), rgba(0x000000, 0)] as CFArray,
                               locations: [0, 1])!
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: w * 0.035, height: h))
        ctx.drawLinearGradient(shade,
                               start: CGPoint(x: 0, y: 0), end: CGPoint(x: w * 0.035, y: 0),
                               options: [])
        ctx.restoreGState()
    }

    /// The edition's plate mark: quiet printing in the outer margins.
    private static func drawPlateMark(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat,
                                      _ edition: BinderyEdition, page: Int) {
        var rng = SeededRandom(UInt32(edition.number) * 311 &+ UInt32(page) * 57)
        let colors = edition.colors
        func c(_ i: Int, _ a: CGFloat) -> CGColor { rgba(colors[i % colors.count], a) }
        switch edition.mark {
        case "silver":
            // rim + registration ticks down the left margin
            let rim = CGRect(x: w * 0.028, y: h * 0.055, width: w * 0.02, height: h * 0.86)
            stroke(ctx, CGPath(rect: rim, transform: nil), c(3, 0.5), w * 0.0014)
            for i in 0..<9 {
                let y = rim.minY + rim.height * CGFloat(i) / 8
                ctx.setStrokeColor(c(1, 0.5))
                ctx.setLineWidth(w * (i % 4 == 0 ? 0.003 : 0.0012))
                ctx.move(to: CGPoint(x: rim.minX - w * 0.006, y: y))
                ctx.addLine(to: CGPoint(x: rim.minX + w * 0.006, y: y))
                ctx.strokePath()
            }
        case "banks":
            // wavy lines along the foot margin
            for k in 0..<6 {
                let baseY = h * 0.945 + CGFloat(k) * h * 0.006
                let path = CGMutablePath()
                var first = true
                for i in 0...48 {
                    let t = Double(i) / 48
                    let x = w * (0.055 + t * 0.89)
                    let waveA = sin(t * 9 + Double(k) * 0.42)
                    let waveB = sin(t * 17 - Double(k) * 0.61) * 0.21
                    let y = baseY + CGFloat(waveA + waveB) * h * 0.006
                    if first { path.move(to: CGPoint(x: x, y: y)); first = false }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                stroke(ctx, path, c(2 + k % 2, k % 3 == 0 ? 0.42 : 0.22), w * 0.0012)
            }
        case "orbit":
            // quiet concentric ellipses in the outer corner
            let anchor = CGPoint(x: w * 0.075, y: h * 0.10)
            for i in 0..<6 {
                let d = w * (0.05 + CGFloat(i) * 0.028)
                stroke(ctx, CGPath(ellipseIn: CGRect(x: anchor.x - d / 2, y: anchor.y - d / 2,
                                                     width: d, height: d * 1.32), transform: nil),
                       c(2 + i % 3, i % 2 == 0 ? 0.60 : 0.32), w * (i % 3 == 0 ? 0.0035 : 0.0015))
            }
            ctx.setFillColor(c(4, 0.7))
            for i in 0..<11 {
                let d = w * (i % 5 == 0 ? 0.006 : 0.0022)
                ctx.fill(CGRect(x: anchor.x - d / 2, y: anchor.y + CGFloat(i) * h * 0.008 - d / 2,
                                width: d, height: d))
            }
        default:
            // faint scratches, like dust on the plate
            for _ in 0..<40 {
                let x = rng.range(w * 0.045, w * 0.095)
                let y = rng.range(h * 0.10, h * 0.85)
                let l = rng.range(w * 0.004, w * 0.014)
                stroke(ctx, linePath(CGPoint(x: x, y: y), CGPoint(x: x + l, y: y + l * 0.3)),
                       c(2 + Int(rng.unit() * 3), 0.16 + rng.unit() * 0.14), w * 0.0013)
            }
        }
    }
}
