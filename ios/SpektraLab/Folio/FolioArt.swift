//  FolioArt.swift — how a photo-book page is drawn flat, ported from the
//  Android folio studio (BookArt.kt): edition covers with plate marks, the
//  five template covers, leaf-recipe pages, photo tiles with zoom / turn /
//  edges, shrink-to-fit text and section footers. The same drawing is used
//  for on-screen previews, the 3D book pages and exports.

import Foundation
import UIKit
import CoreGraphics

// MARK: - paper & cover surface textures

enum FolioMaterial {
    nonisolated(unsafe) private static let grain: CGImage? = makeNoise(side: 128, seed: 6047, fibres: true)
    nonisolated(unsafe) private static let weave: CGImage? = makeWeave(side: 48)

    private static func makeNoise(side: Int, seed start: Int64, fibres: Bool) -> CGImage? {
        var seed = start
        var px = [UInt8](repeating: 128, count: side * side * 4)
        for i in 0..<(side * side) {
            seed = 2862933555777941757 &* seed &+ 3037000493
            let n = Int((seed >> 32) & 0xff) - 128
            var v = 128 + n / 3
            if fibres {
                v += (i % 4 == 0 ? 5 : -2) + ((i / side) % 3 == 0 ? 4 : -2)
            }
            v = min(255, max(0, v))
            px[i * 4] = UInt8(v); px[i * 4 + 1] = UInt8(v); px[i * 4 + 2] = UInt8(v); px[i * 4 + 3] = 255
        }
        return imageFromRGBA(px, side)
    }

    private static func makeWeave(side: Int) -> CGImage? {
        var seed: Int64 = 9173
        var px = [UInt8](repeating: 128, count: side * side * 4)
        for i in 0..<(side * side) {
            let x = i % side, y = i / side
            seed = 2862933555777941757 &* seed &+ 3037000493
            let noise = Int((seed >> 33) & 0x1f) - 16
            let over = ((x / 4 + y / 4) % 2 == 0)
            let thread = over ? (y % 4) : (x % 4)
            let base = thread == 0 ? 94 : (thread == 3 ? 114 : 148)
            let v = UInt8(min(255, max(0, base + noise)))
            px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v; px[i * 4 + 3] = 255
        }
        return imageFromRGBA(px, side)
    }

    private static func imageFromRGBA(_ px: [UInt8], _ side: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func tiled(_ ctx: CGContext, _ rect: CGRect, tile: CGImage?, tileW: CGFloat, tileH: CGFloat,
                              strength: CGFloat, mode: CGBlendMode) {
        guard let tile = tile, tileW > 0, tileH > 0 else { return }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.setBlendMode(mode)
        ctx.setAlpha(min(1, max(0, strength)))
        ctx.interpolationQuality = .none
        var y = rect.minY
        while y < rect.maxY {
            var x = rect.minX
            while x < rect.maxX {
                ctx.draw(tile, in: CGRect(x: x, y: y, width: tileW, height: tileH))
                x += tileW
            }
            y += tileH
        }
        ctx.restoreGState()
    }

    /// Paper surface under print (subtle for exports).
    static func under(_ ctx: CGContext, _ rect: CGRect, _ m: PaperMaterial, _ g: CGFloat) {
        switch m {
        case .matte: tiled(ctx, rect, tile: grain, tileW: 160 * g, tileH: 160 * g, strength: 0.14, mode: .softLight)
        case .gloss: tiled(ctx, rect, tile: grain, tileW: 160 * g, tileH: 160 * g, strength: 0.05, mode: .softLight)
        case .cotton: tiled(ctx, rect, tile: grain, tileW: 260 * g, tileH: 260 * g, strength: 0.22, mode: .softLight)
        }
    }

    /// Cover covering under print.
    static func under(_ ctx: CGContext, _ rect: CGRect, _ m: CoverMaterial, _ g: CGFloat) {
        switch m {
        case .paper: tiled(ctx, rect, tile: grain, tileW: 160 * g, tileH: 160 * g, strength: 0.06, mode: .overlay)
        case .cloth: tiled(ctx, rect, tile: weave, tileW: 16 * g, tileH: 16 * g, strength: 0.10, mode: .overlay)
        }
    }
}

// MARK: - fonts

func folioFont(_ family: String, size: CGFloat, weight: CGFloat, italic: Bool) -> UIFont {
    let w: UIFont.Weight
    if weight >= 700 { w = .bold }
    else if weight >= 600 { w = .semibold }
    else if weight >= 500 { w = .medium }
    else if weight >= 400 { w = .regular }
    else { w = .light }
    var base: UIFont
    switch family {
    case "serif":
        base = UIFont.systemFont(ofSize: size, weight: w)
        if let d = base.fontDescriptor.withDesign(.serif) { base = UIFont(descriptor: d, size: size) }
    case "round":
        base = UIFont.systemFont(ofSize: size, weight: w)
        if let d = base.fontDescriptor.withDesign(.rounded) { base = UIFont(descriptor: d, size: size) }
    case "mono":
        base = UIFont.monospacedSystemFont(ofSize: size, weight: w)
    case "hand":
        base = UIFont(name: "Kaiti SC", size: size) ?? UIFont.systemFont(ofSize: size, weight: w)
    default:
        base = UIFont.systemFont(ofSize: size, weight: w)
    }
    if italic, let d = base.fontDescriptor.withSymbolicTraits([.traitItalic]) {
        base = UIFont(descriptor: d, size: size)
    }
    return base
}

// MARK: - page renderer

/// Flat page renderer. Not actor-isolated: pages are drawn on background
/// threads (thumbnails, pre-warm) as well as on the main thread.
final class FolioArt: @unchecked Sendable {
    let book: PhotoBook
    private let imageLoader: (String, CGFloat) -> UIImage?

    init(book: PhotoBook, image: @escaping (String, CGFloat) -> UIImage? = { FolioImageCache.shared.image($0, edge: $1) }) {
        self.book = book
        self.imageLoader = image
    }

    /// Renders page [index] (0: the cover) [width] points wide, 3:4 tall.
    func render(index: Int, width: CGFloat) -> UIImage {
        let w = max(2, width.rounded())
        let h = (w / 0.75).rounded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { rc in
            draw(rc.cgContext, index: index, w: w, h: h)
        }
    }

    /// Draws page [index] into [ctx] at [w]×[h].
    func draw(_ ctx: CGContext, index: Int, w: CGFloat, h: CGFloat) {
        let page: BookPage? = index == 0 ? nil : (index - 1 < book.pages.count ? book.pages[index - 1] : nil)
        let style: BookStyle = page?.paper ?? book.style
        let margin = w * 0.074
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(folioColor(page != nil ? book.paper(page!) : book.coverPaper).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let g = w / 440
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        if let page = page {
            FolioMaterial.under(ctx, all, book.material(page), g)
        } else {
            FolioMaterial.under(ctx, all, book.coverMaterial, g)
        }
        let photoEdge = CGFloat(max(1, Int((w * ((page?.photos.count ?? 1) > 4 ? 0.6 : 1.1)).rounded())))
        if let page = page {
            content(ctx, page: page, number: index, w: w, h: h, margin: margin, style: style, edge: photoEdge)
            boxes(ctx, page.texts, w: w, h: h, margin: margin, style: page.paper ?? book.style, ink: book.ink(page))
        } else {
            cover(ctx, w: w, h: h, margin: margin, style: style, edge: photoEdge)
            boxes(ctx, book.coverTexts, w: w, h: h, margin: margin, style: style, ink: book.coverInk)
        }
        ctx.restoreGState()
    }

    // MARK: cover

    private func cover(_ ctx: CGContext, w: CGFloat, h: CGFloat, margin: CGFloat, style: BookStyle, edge: CGFloat) {
        let ink = book.coverInk
        let placement = book.cover?.placement ?? Placement()
        switch book.coverLayout {
        case .text:
            let rule = max(0.4, w * 0.004)
            ctx.setFillColor(folioColor((ink & 0x00ffffff) | 0x8c000000).cgColor)
            ctx.fill(CGRect(x: margin, y: margin, width: w - 2 * margin, height: rule))
            ctx.fill(CGRect(x: margin, y: h - margin - rule, width: w - 2 * margin, height: rule))
            let th = coverTitle(nil, x: margin, y: 0, width: w - 2 * margin, w: w, h: h, style: style, ink: ink, size: 0.14)
            _ = coverTitle(ctx, x: margin, y: (h - th) / 2 - h * 0.03, width: w - 2 * margin, w: w, h: h, style: style, ink: ink, size: 0.14)
            return
        case .full:
            placed(ctx, placement, w, h, CGRect(x: 0, y: 0, width: w, height: h)) { r in
                coverPhoto(ctx, r, style: style, ink: ink, edge: edge)
            }
            let top = h * 0.62
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: [folioColor(0x00000000).cgColor, folioColor(0x28000000).cgColor, folioColor(0x88000000).cgColor] as CFArray,
                                     locations: [0, 0.45, 1]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: top, width: w, height: h - top))
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: h), options: [])
                ctx.restoreGState()
            }
            let th = coverTitle(nil, x: margin, y: 0, width: w - 2 * margin, w: w, h: h, style: style, ink: 0xffffffff)
            _ = coverTitle(ctx, x: margin, y: h - margin - th, width: w - 2 * margin, w: w, h: h, style: style, ink: 0xffffffff)
            return
        case .template:
            break
        }
        if let edition = book.edition {
            let (gate, label) = edition.plate(w, h)
            if book.showCoverMarks {
                FolioPlate.print(ctx, edition, gate, w, h)
                if (book.coverArtRevision ?? 1) >= 2 {
                    FolioPlate.pressDetail(ctx, edition, gate, label, w, h)
                }
            }
            let photo = book.cover
            placed(ctx, placement, w, h, gate) { r in
                ctx.saveGState()
                ctx.addPath(FolioPlate.aperture(edition.die, r))
                ctx.clip()
                if let photo = photo {
                    tile(ctx, photo, r, style: style, edge: edge)
                } else {
                    ctx.setFillColor(folioColor((ink & 0x00ffffff) | 0x0e000000).cgColor)
                    ctx.fill(r)
                }
                ctx.restoreGState()
                if book.showCoverMarks, photo == nil || photo!.edge == .original || photo!.edge == .rounded {
                    FolioPlate.apertureLines(ctx, edition, r, w, ink)
                }
            }
            let long = book.displayTitle.count > 10
            let sub = book.subtitle.isEmpty ? nil : makeText(book.subtitle, book.subtitleStyle, size: w * 0.028, heavy: false,
                                                             style: style, ink: ink, width: label.width, maxLines: 1)
            let gap: CGFloat = sub != nil ? sub!.size.height + h * 0.012 : 0
            var size = w * (long ? 0.076 : 0.105)
            var main = makeText(book.displayTitle, book.titleStyle, size: size, heavy: false, style: style, ink: ink,
                                width: label.width, maxLines: long ? 2 : 1)
            while main.size.height + gap > label.height && size > w * 0.026 {
                size *= 0.86
                main = makeText(book.displayTitle, book.titleStyle, size: size, heavy: false, style: style, ink: ink,
                                width: label.width, maxLines: long ? 2 : 1)
            }
            let y = label.midY - (main.size.height + gap) / 2
            drawText(ctx, main, style: book.titleStyle, ink: ink, x: label.minX, y: y, w: w, h: h)
            if let sub = sub {
                drawText(ctx, sub, style: book.subtitleStyle, ink: ink, x: label.minX,
                         y: y + main.size.height + h * 0.012, w: w, h: h)
            }
            if book.showCoverMarks {
                let num = String(format: "%02d", edition.number)
                let font = UIFont.monospacedSystemFont(ofSize: w * 0.017, weight: .regular)
                let attr = NSAttributedString(string: num, attributes: [
                    .font: font, .foregroundColor: folioColor((ink & 0x00ffffff) | 0xc1000000),
                ])
                let sz = attr.size()
                attr.draw(at: CGPoint(x: w * 0.914 - sz.width, y: h * 0.943 - sz.height / 2))
            }
            return
        }
        // template covers (non-edition books)
        switch book.templateKind {
        case "street":
            placed(ctx, placement, w, h, CGRect(x: 0, y: 0, width: w, height: h * 0.83)) { r in
                coverPhoto(ctx, r, style: style, ink: ink, edge: edge)
            }
            let top = h * 0.58
            let paper = book.coverPaper
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: [folioColor(paper & 0x00ffffff).cgColor,
                                              folioColor((paper & 0x00ffffff) | 0xeb000000).cgColor,
                                              folioColor(paper).cgColor] as CFArray,
                                     locations: [0, 0.5, 1]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: top, width: w, height: h - top))
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: h), options: [])
                ctx.restoreGState()
            }
            let th = coverTitle(nil, x: margin, y: 0, width: w - 2 * margin, w: w, h: h, style: style, ink: ink)
            _ = coverTitle(ctx, x: margin, y: h - margin - th, width: w - 2 * margin, w: w, h: h, style: style, ink: ink)
        case "field":
            let iw = w * 0.52, ih = iw * 0.97, pad = w * 0.015
            let th = coverTitle(nil, x: margin, y: 0, width: w - 2 * margin, w: w, h: h, style: style, ink: ink)
            let total = ih + 2 * pad + h * 0.075 + th
            let top = (h - total) / 2
            let frame = CGRect(x: (w - iw) / 2 - pad, y: top, width: iw + 2 * pad, height: ih + 2 * pad)
            placed(ctx, placement, w, h, frame) { r in
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: w * 0.016), blur: w * 0.018, color: folioColor(0x52000000).cgColor)
                ctx.setFillColor(folioColor(ink).cgColor)
                ctx.fill(r)
                ctx.restoreGState()
                coverPhoto(ctx, r.insetBy(dx: pad, dy: pad), style: style, ink: ink, edge: edge)
            }
            _ = coverTitle(ctx, x: margin, y: frame.maxY + h * 0.075, width: w - 2 * margin, w: w, h: h, style: style, ink: ink)
        case "postcard":
            let pad = w * 0.014
            let frame = CGRect(x: margin - pad, y: margin - pad, width: w - 2 * margin + 2 * pad, height: h * 0.52 + 2 * pad)
            placed(ctx, placement, w, h, frame) { r in
                ctx.saveGState()
                ctx.translateBy(x: r.midX, y: r.midY)
                ctx.rotate(by: -3 * .pi / 180)
                ctx.translateBy(x: -r.midX, y: -r.midY)
                ctx.setShadow(offset: CGSize(width: 0, height: w * 0.016), blur: w * 0.02, color: folioColor(0x42000000).cgColor)
                ctx.setFillColor(folioRGBA(0.97, 0.93, 0.83).cgColor)
                ctx.fill(r)
                ctx.restoreGState()
                coverPhoto(ctx, r.insetBy(dx: pad, dy: pad), style: style, ink: ink, edge: edge)
                ctx.restoreGState()
            }
            _ = coverTitle(ctx, x: margin, y: frame.maxY + h * 0.055, width: w - 2 * margin, w: w, h: h, style: style, ink: ink)
        case "contact":
            let th = coverTitle(ctx, x: margin, y: margin, width: w - 2 * margin, w: w, h: h, style: style, ink: ink)
            let y = margin + th + h * 0.042
            let width = w - 2 * margin
            placed(ctx, placement, w, h, CGRect(x: margin, y: y, width: width, height: h * 0.48)) { r in
                coverPhoto(ctx, r, style: style, ink: ink, edge: edge)
                sprockets(ctx, r.minX, r.minY, width, ink, top: true)
                sprockets(ctx, r.minX, r.maxY, width, ink, top: false)
            }
        default: // gallery
            var y = margin
            let rule = max(0.4, w * 0.006)
            ctx.setFillColor(folioColor(ink).cgColor)
            ctx.fill(CGRect(x: margin, y: y, width: w - 2 * margin, height: rule))
            y += rule + w * 0.028
            y += coverTitle(ctx, x: margin, y: y, width: w - 2 * margin, w: w, h: h, style: style, ink: ink) + w * 0.028
            placed(ctx, placement, w, h, CGRect(x: margin, y: y, width: w - 2 * margin, height: h * 0.55)) { r in
                coverPhoto(ctx, r, style: style, ink: ink, edge: edge)
            }
        }
    }

    @discardableResult
    private func coverTitle(_ ctx: CGContext?, x: CGFloat, y: CGFloat, width: CGFloat, w: CGFloat, h: CGFloat,
                            style: BookStyle, ink: UInt32, size: CGFloat = 0.105) -> CGFloat {
        let title = makeText(book.displayTitle, book.titleStyle, size: w * size, heavy: true, style: style, ink: ink,
                             width: width, maxLines: size > 0.12 ? 3 : 2)
        var height = title.size.height
        let sub = book.subtitle.isEmpty ? nil : makeText(book.subtitle, book.subtitleStyle, size: w * 0.038,
                                                         heavy: false, style: style, ink: ink, width: width, maxLines: 1)
        if let ctx = ctx {
            drawText(ctx, title, style: book.titleStyle, ink: ink, x: x, y: y, w: w, h: h)
            if let sub = sub {
                drawText(ctx, sub, style: book.subtitleStyle, ink: ink, x: x, y: y + height + w * 0.015, w: w, h: h)
            }
        }
        if let sub = sub { height += w * 0.015 + sub.size.height }
        return height
    }

    private func coverPhoto(_ ctx: CGContext, _ r: CGRect, style: BookStyle, ink: UInt32, edge: CGFloat) {
        if let photo = book.cover {
            tile(ctx, photo, r, style: style, edge: edge)
            return
        }
        ctx.setFillColor(folioColor((ink & 0x00ffffff) | 0x21000000).cgColor)
        ctx.fill(r)
        // empty frame mark: a little picture with a mountain
        let s = min(r.width, r.height) * 0.19
        let cx = r.midX, cy = r.midY
        ctx.saveGState()
        ctx.setStrokeColor(folioColor((ink & 0x00ffffff) | 0xc7000000).cgColor)
        ctx.setLineWidth(max(1, s * 0.05))
        ctx.setLineJoin(.round)
        ctx.addPath(CGPath(roundedRect: CGRect(x: cx - s, y: cy - s * 0.75, width: 2 * s, height: s * 1.5),
                           cornerWidth: s * 0.12, cornerHeight: s * 0.12, transform: nil))
        ctx.strokePath()
        let p = CGMutablePath()
        p.move(to: CGPoint(x: cx - s * 0.8, y: cy + s * 0.55))
        p.addLine(to: CGPoint(x: cx - s * 0.2, y: cy - s * 0.1))
        p.addLine(to: CGPoint(x: cx + s * 0.15, y: cy + s * 0.25))
        p.addLine(to: CGPoint(x: cx + s * 0.4, y: cy + s * 0.02))
        p.addLine(to: CGPoint(x: cx + s * 0.8, y: cy + s * 0.55))
        ctx.addPath(p)
        ctx.strokePath()
        ctx.strokeEllipse(in: CGRect(x: cx + s * 0.45 - s * 0.12, y: cy - s * 0.38 - s * 0.12, width: s * 0.24, height: s * 0.24))
        ctx.restoreGState()
    }

    private func sprockets(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ ink: UInt32, top: Bool) {
        let pad = width * 0.014
        let hh = width * 0.016 + 2 * pad
        let band = top ? CGRect(x: x, y: y, width: width, height: hh) : CGRect(x: x, y: y - hh, width: width, height: hh)
        ctx.setFillColor(folioColor(ink).cgColor)
        ctx.fill(band)
        let holeW = width * 0.041, gap = width * 0.044
        let total = 10 * holeW + 9 * gap
        var hx = x + (width - total) / 2
        ctx.setFillColor(folioColor(0xb3ffffff).cgColor)
        for _ in 0..<10 {
            ctx.addPath(CGPath(roundedRect: CGRect(x: hx, y: band.minY + pad, width: holeW, height: band.height - 2 * pad),
                               cornerWidth: width * 0.004, cornerHeight: width * 0.004, transform: nil))
            ctx.fillPath()
            hx += holeW + gap
        }
    }

    // MARK: pages

    private func content(_ ctx: CGContext, page: BookPage, number: Int, w: CGFloat, h: CGFloat, margin: CGFloat, style: BookStyle, edge: CGFloat) {
        let area = CGRect(x: margin, y: margin, width: w - 2 * margin, height: h * 0.79)
        let recipe = page.autoLeaf ?? book.edition?.leaf(number - 1) ?? "window"
        let right = number % 2 == 1
        var frames: [CGRect]
        if page.layout == .edition {
            frames = LeafRecipe.boxes(recipe, count: page.photos.count, right: right, caption: !page.caption.isEmpty)
                .map { CGRect(x: $0.minX * w, y: $0.minY * h, width: $0.width * w, height: $0.height * h) }
        } else {
            frames = page.layout.frames(page.photos.count, area, w * 0.017)
        }
        if page.layout == .matted {
            frames = zip(page.photos, frames).map { (ph, cell) in
                guard let img = imageLoader(ph.image, min(edge, 320)), img.size.width > 0, img.size.height > 0 else { return cell }
                let aspect = img.size.width / img.size.height
                let cellAspect = cell.width / max(1, cell.height)
                if aspect >= cellAspect {
                    let fh = cell.width / aspect
                    return CGRect(x: cell.minX, y: cell.midY - fh / 2, width: cell.width, height: fh)
                } else {
                    let fw = cell.height * aspect
                    return CGRect(x: cell.midX - fw / 2, y: cell.minY, width: fw, height: cell.height)
                }
            }
        }
        let ink = book.ink(page)
        let signature = page.layout == .edition && page.photos.count == LeafRecipe.capacity(recipe)
        for (photo, frame) in zip(page.photos, frames) {
            placed(ctx, photo.placement, w, h, frame) { r in
                if signature && (recipe == "letter" || recipe == "memento") {
                    let backing = r.insetBy(dx: -w * 0.019, dy: -w * 0.019)
                    ctx.saveGState()
                    ctx.setShadow(offset: CGSize(width: w * 0.002, height: -w * 0.004), blur: w * 0.013, color: folioColor(0x33000000).cgColor)
                    ctx.setFillColor(UIColor.white.cgColor)
                    ctx.fill(backing)
                    ctx.restoreGState()
                }
                ctx.saveGState()
                if signature && recipe == "roundel" {
                    ctx.addPath(FolioPlate.aperture("oval", r))
                    ctx.clip()
                }
                tile(ctx, photo, r, style: style, edge: edge)
                ctx.restoreGState()
                if signature && recipe == "scroll" && photo.edge != .soft && photo.edge != .wash {
                    ctx.saveGState()
                    ctx.setStrokeColor(folioColor((ink & 0x00ffffff) | 0x8c000000).cgColor)
                    ctx.setLineWidth(w * 0.0018)
                    ctx.stroke(r.insetBy(dx: -w * 0.013, dy: -w * 0.013))
                    ctx.restoreGState()
                }
            }
        }
        if recipe == "bleed" && page.layout == .edition && page.caption.isEmpty && !frames.isEmpty { return }
        if !page.caption.isEmpty {
            let cap = makeText(page.caption, page.captionStyle, size: w * 0.034, heavy: false, style: style, ink: ink,
                               width: w - 2 * margin, maxLines: 2)
            drawText(ctx, cap, style: page.captionStyle, ink: ink, x: margin, y: h * 0.876, w: w, h: h)
        }
        if !book.showFooters { return }
        let sec = book.edition?.section ?? "gallery"
        let digits = String(format: "%02d", number)
        if sec == "east" {
            let x = w * (right ? 0.91 : 0.09)
            let font = folioFont("serif", size: w * 0.031, weight: 400, italic: false)
            let attr = NSAttributedString(string: digits, attributes: [.font: font, .foregroundColor: folioColor(ink)])
            let sz = attr.size()
            attr.draw(at: CGPoint(x: x - sz.width / 2, y: h * 0.94 - sz.height))
            ctx.setFillColor(folioColor(0xffaa3528).cgColor)
            ctx.fill(CGRect(x: x - w * 0.007, y: h * 0.928, width: w * 0.014, height: h * 0.004))
            return
        }
        let y = h * 0.96
        let numFont = UIFont.monospacedSystemFont(ofSize: w * 0.026, weight: .regular)
        let numAttr = NSAttributedString(string: digits, attributes: [.font: numFont, .foregroundColor: folioColor(ink)])
        let numSz = numAttr.size()
        let x = right ? w - margin - numSz.width : margin
        numAttr.draw(at: CGPoint(x: x, y: y - numSz.height / 2))
        ctx.setFillColor(folioColor((ink & 0x00ffffff) | 0x96000000).cgColor)
        if sec == "earth" || sec == "quiet" {
            let line = right ? x - w * 0.087 : x + w * 0.064
            ctx.fill(CGRect(x: line, y: y, width: w * 0.064, height: w * 0.0017))
        } else {
            let titleFont = UIFont.systemFont(ofSize: w * 0.020, weight: .regular)
            let title = String(book.displayTitle.prefix(26))
            let tAttr = NSAttributedString(string: title, attributes: [
                .font: titleFont, .foregroundColor: folioColor((ink & 0x00ffffff) | 0xcc000000),
            ])
            let tSz = tAttr.size()
            tAttr.draw(at: CGPoint(x: right ? margin : w - margin - tSz.width, y: y - tSz.height / 2))
            if sec == "urban" || sec == "graphic" {
                ctx.fill(CGRect(x: margin, y: h * 0.935, width: w - 2 * margin, height: w * 0.002))
            }
        }
    }

    // MARK: photo tile

    /// `CGContext.draw(_:in:)` places the image with its origin at the rect's
    /// bottom-left, which lands upside-down in UIKit's y-down context (text is
    /// drawn by UIKit and stays upright). Flip vertically around the rect so
    /// photos sit the right way up.
    private func drawUpright(_ ctx: CGContext, _ cg: CGImage, in rect: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    private func tile(_ ctx: CGContext, _ photo: BookPhoto, _ r: CGRect, style: BookStyle, edge: CGFloat) {
        if photo.edge == .soft || photo.edge == .wash {
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            fmt.opaque = false
            let tmp = UIGraphicsImageRenderer(size: r.size, format: fmt).image { rc in
                let c = rc.cgContext
                c.translateBy(x: -r.minX, y: -r.minY)
                paintTile(c, photo, r, style: style, edge: edge)
                fadeEdges(c, photo, r)
            }
            ctx.saveGState()
            if photo.opacity < 0.999 { ctx.setAlpha(photo.opacity) }
            ctx.interpolationQuality = .high
            if let cg = tmp.cgImage { drawUpright(ctx, cg, in: r) }
            ctx.restoreGState()
            return
        }
        ctx.saveGState()
        if photo.opacity < 0.999 { ctx.setAlpha(photo.opacity) }
        paintTile(ctx, photo, r, style: style, edge: edge)
        ctx.restoreGState()
        if photo.edge == .pressed {
            let minEdge = min(r.width, r.height)
            let d = max(0.7, minEdge * (0.004 + 0.009 * photo.edgeAmount))
            ctx.saveGState()
            ctx.setLineWidth(d)
            ctx.setStrokeColor(folioColor(0x6c251b14).cgColor)
            ctx.move(to: CGPoint(x: r.minX, y: r.minY + d / 2)); ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY + d / 2))
            ctx.move(to: CGPoint(x: r.minX + d / 2, y: r.minY)); ctx.addLine(to: CGPoint(x: r.minX + d / 2, y: r.maxY))
            ctx.strokePath()
            ctx.setStrokeColor(folioColor(0xa8fff3d5).cgColor)
            ctx.move(to: CGPoint(x: r.minX, y: r.maxY - d / 2)); ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY - d / 2))
            ctx.move(to: CGPoint(x: r.maxX - d / 2, y: r.minY)); ctx.addLine(to: CGPoint(x: r.maxX - d / 2, y: r.maxY))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private func paintTile(_ ctx: CGContext, _ photo: BookPhoto, _ r: CGRect, style: BookStyle, edge: CGFloat) {
        let minEdge = min(r.width, r.height)
        let radius: CGFloat
        if photo.edge == .rounded { radius = minEdge * (0.018 + 0.16 * photo.edgeAmount) }
        else if photo.finish == .rounded { radius = minEdge * 0.08 }
        else { radius = 0 }
        ctx.saveGState()
        if radius > 0 {
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
        } else {
            ctx.clip(to: r)
        }
        ctx.setFillColor(folioColor((style.ink & 0x00ffffff) | 0x1a000000).cgColor)
        ctx.fill(r)
        if let img = imageLoader(photo.image, edge), let cg = img.cgImage {
            let sw = abs(photo.rotation) * .pi / 180
            let rw = r.width * abs(cos(sw)) + r.height * abs(sin(sw))
            let rh = r.width * abs(sin(sw)) + r.height * abs(cos(sw))
            let fit = max(rw / CGFloat(cg.width), rh / CGFloat(cg.height))
            let iw = CGFloat(cg.width) * fit * photo.zoom
            let ih = CGFloat(cg.height) * fit * photo.zoom
            let ox = photo.x * max(0, (iw - rw) / 2)
            let oy = photo.y * max(0, (ih - rh) / 2)
            ctx.saveGState()
            ctx.translateBy(x: r.midX, y: r.midY)
            ctx.rotate(by: photo.rotation * .pi / 180)
            ctx.interpolationQuality = .high
            drawUpright(ctx, cg, in: CGRect(x: ox - iw / 2, y: oy - ih / 2, width: iw, height: ih))
            ctx.restoreGState()
        }
        if photo.finish == .whiteBorder {
            let sw = minEdge * 0.035
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(sw)
            ctx.stroke(r.insetBy(dx: sw / 2, dy: sw / 2))
        }
        ctx.restoreGState()
    }

    /// Feathers the photo's alpha into the paper (destinationIn gradient bands + wash dots).
    private func fadeEdges(_ ctx: CGContext, _ photo: BookPhoto, _ r: CGRect) {
        let minEdge = min(r.width, r.height)
        let amount = minEdge * (photo.edge == .wash ? 0.035 + 0.105 * photo.edgeAmount : 0.008 + 0.095 * photo.edgeAmount)
        let radius: CGFloat
        if photo.edge == .rounded { radius = minEdge * (0.018 + 0.16 * photo.edgeAmount) }
        else if photo.finish == .rounded { radius = minEdge * 0.08 }
        else { radius = 0 }
        ctx.saveGState()
        if radius > 0 {
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
        } else {
            ctx.clip(to: r)
        }
        ctx.setBlendMode(.destinationIn)
        let bands: [(CGPoint, CGPoint)] = [
            (CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.minX + amount, y: r.midY)),
            (CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX - amount, y: r.midY)),
            (CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.midX, y: r.minY + amount)),
            (CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY - amount)),
        ]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.black.cgColor] as CFArray,
                                 locations: [0, 0.36, 1]) {
            // alpha 0 at the outer edge (start), full alpha inward: build with alpha colors
            if let alphaGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                          colors: [folioColor(0x00000000).cgColor, folioColor(0x62000000).cgColor, UIColor.black.cgColor] as CFArray,
                                          locations: [0, 0.36, 1]) {
                for (a, b) in bands {
                    ctx.drawLinearGradient(alphaGrad, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }
            _ = grad
        }
        if photo.edge == .wash {
            ctx.setBlendMode(.destinationOut)
            for i in 0..<44 {
                let phase = CGFloat(i) * 2.399961
                let t = (sin(phase) + 1) * 0.5
                let d = amount * (0.14 + 0.25 * CGFloat(i % 6) / 5)
                let x: CGFloat
                switch i % 4 {
                case 0: x = r.minX + d
                case 1: x = r.maxX - d
                default: x = r.minX + t * r.width
                }
                let y: CGFloat
                switch i % 4 {
                case 2: y = r.minY + d
                case 3: y = r.maxY - d
                default: y = r.minY + t * r.height
                }
                let rad = max(0.4, d * 0.29)
                ctx.setFillColor(UIColor.black.cgColor)
                ctx.fillEllipse(in: CGRect(x: x - rad, y: y - rad, width: rad * 2, height: rad * 2))
            }
        }
        ctx.restoreGState()
    }

    // MARK: free text boxes

    private func boxes(_ ctx: CGContext, _ list: [TextBox], w: CGFloat, h: CGFloat, margin: CGFloat, style: BookStyle, ink: UInt32) {
        for b in list where !b.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let l = makeText(b.text, b.style, size: w * 0.06, heavy: false, style: style, ink: ink,
                             width: w - 2 * margin, maxLines: 12)
            drawText(ctx, l, style: b.style, ink: ink, x: margin, y: h * 0.44 - l.size.height / 2, w: w, h: h)
        }
    }

    // MARK: text engine

    private func textColor(_ t: TextStyle, ink: UInt32) -> UInt32 {
        if let c = t.color { return c }
        switch t.back {
        case .none: return ink
        case .paper: return 0xff2b2622
        case .ink: return Self.contrast(ink)
        }
    }

    private static func contrast(_ under: UInt32) -> UInt32 {
        let r = CGFloat((under >> 16) & 0xff)
        let g = CGFloat((under >> 8) & 0xff)
        let b = CGFloat(under & 0xff)
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        return lum > 150 ? 0xff1d1b18 : 0xfffaf7f0
    }

    struct TextRun {
        let attr: NSAttributedString
        let size: CGSize
        let fontSize: CGFloat
    }

    private func makeText(_ s: String, _ t: TextStyle, size: CGFloat, heavy: Bool, style: BookStyle, ink: UInt32,
                          width: CGFloat, maxLines: Int) -> TextRun {
        let family = (t.font ?? (style.mono ? .mono : .serif)).family
        let weight = t.weight?.value ?? (t.bold ? 700 : (heavy ? 600 : 400))
        let color = folioColor(textColor(t, ink: ink))
        let para = NSMutableParagraphStyle()
        switch t.align {
        case .left: para.alignment = .left
        case .center: para.alignment = .center
        case .right: para.alignment = .right
        }
        para.lineBreakMode = .byTruncatingTail
        para.lineHeightMultiple = min(2.5, max(0.7, t.leading))
        let w = max(1, width)
        let baseSize = size * min(4, max(0.3, t.size))
        var k: CGFloat = 1
        while true {
            let font = folioFont(family, size: baseSize * k, weight: weight, italic: t.italic)
            let kern = t.tracking * baseSize * k
            let attr = NSAttributedString(string: s, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: para, .kern: kern,
            ])
            let bound = attr.boundingRect(with: CGSize(width: w, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            let lineH = font.lineHeight * min(2.5, max(0.7, t.leading))
            let lines = Int((bound.height / max(1, lineH)).rounded(.up))
            if lines <= maxLines || k <= 0.48 {
                let h = min(bound.height.rounded(.up), lineH * CGFloat(maxLines))
                return TextRun(attr: attr, size: CGSize(width: w, height: max(lineH, h)), fontSize: baseSize * k)
            }
            k -= 0.06
        }
    }

    private func drawText(_ ctx: CGContext, _ run: TextRun, style t: TextStyle, ink: UInt32, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        let r = CGRect(x: x, y: y, width: run.size.width, height: run.size.height)
        placed(ctx, t.placement, w, h, r) { rr in
            if t.back != .none {
                let pad = run.fontSize * 0.5
                let back = CGRect(x: rr.minX - pad, y: rr.minY - pad * 0.7, width: rr.width + 2 * pad, height: rr.height + pad * 1.4)
                let radius = t.back == .ink ? run.fontSize * 0.18 : run.fontSize * 0.08
                ctx.saveGState()
                if t.back == .paper {
                    ctx.setShadow(offset: CGSize(width: 0, height: run.fontSize * 0.12), blur: run.fontSize * 0.3,
                                  color: folioColor(0x38000000).cgColor)
                    ctx.setFillColor(folioColor(0xfffbf8f1).cgColor)
                } else {
                    ctx.setFillColor(folioColor(t.color.map { Self.contrast($0) } ?? ink).cgColor)
                }
                ctx.addPath(CGPath(roundedRect: back, cornerWidth: radius, cornerHeight: radius, transform: nil))
                ctx.fillPath()
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.translateBy(x: rr.minX, y: rr.minY)
            run.attr.draw(with: CGRect(origin: .zero, size: CGSize(width: rr.width, height: rr.height)),
                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            ctx.restoreGState()
        }
    }

    /// Draws [body] in [r] moved, turned and sized by [pl] (about the piece's centre, offsets a share of the page).
    private func placed(_ ctx: CGContext, _ pl: Placement, _ w: CGFloat, _ h: CGFloat, _ r: CGRect, body: (CGRect) -> Void) {
        if pl.isDefault { body(r); return }
        ctx.saveGState()
        ctx.translateBy(x: pl.x * w * 0.8, y: pl.y * h * 0.8)
        if pl.rotation != 0 {
            ctx.translateBy(x: r.midX, y: r.midY)
            ctx.rotate(by: pl.rotation * .pi / 180)
            ctx.translateBy(x: -r.midX, y: -r.midY)
        }
        if pl.scale != 1 {
            ctx.translateBy(x: r.midX, y: r.midY)
            ctx.scaleBy(x: pl.scale, y: pl.scale)
            ctx.translateBy(x: -r.midX, y: -r.midY)
        }
        body(r)
        ctx.restoreGState()
    }
}
