//  FolioCatalog.swift — the photo-book editions, leaf recipes and cover plate
//  marks, ported 1:1 from the Android folio studio (FolioCatalog.kt): the 44
//  editions come from the bundled editions.json, the 27 leaf recipes carry
//  the original layout boxes, and FolioPlate draws the foil/emboss cover art
//  around the aperture.

import Foundation
import UIKit
import CoreGraphics

// MARK: - colour helpers

/// 0xAARRGGBB → UIColor.
func folioColor(_ argb: UInt32, _ alpha: CGFloat = 1) -> UIColor {
    let a = CGFloat((argb >> 24) & 0xff) / 255
    let r = CGFloat((argb >> 16) & 0xff) / 255
    let g = CGFloat((argb >> 8) & 0xff) / 255
    let b = CGFloat(argb & 0xff) / 255
    return UIColor(red: r, green: g, blue: b, alpha: a * alpha)
}

func folioRGBA(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> UIColor {
    UIColor(red: r, green: g, blue: b, alpha: a)
}

private func plateAlpha(_ color: UInt32, _ a: CGFloat) -> UIColor {
    folioColor((color & 0x00ffffff) | 0xff000000, a)
}

// MARK: - edition

struct FolioEdition: Identifiable, Equatable {
    let id: String
    let number: Int
    let title: String
    let example: String
    let section: String
    let image: String
    let cover: UInt32
    let ink: UInt32
    let paper: UInt32
    let leaves: [String]
    let font: String
    let align: String
    let binding: BookBinding
    let tracking: CGFloat
    let die: String
    let mark: String
    let colors: [UInt32]
    let m: [CGFloat]

    func leaf(_ i: Int) -> String {
        leaves.isEmpty ? "window" : leaves[((i % leaves.count) + leaves.count) % leaves.count]
    }

    /// The gate (aperture) and label (type area) of the cover, in page shares.
    func plate(_ w: CGFloat, _ h: CGFloat) -> (gate: CGRect, label: CGRect) {
        let heading = m[0] >= 0.197 && m[2] < 0.22
        let x = w * min(max(m[3], 0.087), 0.252)
        let right = w * (1 - min(max(m[1], 0.074), 0.23))
        let y = h * (heading ? 0.242 : min(max(m[0], 0.096), 0.177))
        let bottom = h * (heading ? min(0.874, 1 - m[2] * 0.77) : min(0.762, 1 - m[2]))
        let gate = CGRect(x: x, y: y, width: right - x, height: bottom - y)
        let labelTop = heading ? 0.078 * h : bottom + 0.042 * h
        let labelBottom = (heading ? 0.199 : 0.899) * h
        let label = CGRect(x: x, y: labelTop, width: right - x, height: labelBottom - labelTop)
        return (gate, label)
    }

    /// A specimen book of this edition (cover + five pages on sample photos).
    func specimen() -> PhotoBook {
        var b = PhotoBook(title: title, cover: BookPhoto(image: "sample_\(image)", id: "cover_\(id)"),
                          id: "specimen_\(id)")
        b.installEdition(self, reflow: false)
        let items = FolioCatalog.items
        for ix in 0..<5 {
            let cap = LeafRecipe.capacity(leaf(ix))
            var photos: [BookPhoto] = []
            for j in 0..<cap {
                let item = items[(number + ix * 3 + j) % max(1, items.count)]
                photos.append(BookPhoto(image: "sample_\(item.image)", id: "ph_\(id)_\(ix)_\(j)"))
            }
            var p = BookPage(layout: .edition, photos: photos, id: "page_\(id)_\(ix)")
            p.autoLeaf = nil
            b.pages.append(p)
        }
        return b
    }
}

// MARK: - catalog

enum FolioCatalog {
    static let sections: [(id: String, title: String)] = [
        ("voyage", "旅行"), ("east", "东方"), ("earth", "自然"), ("keepsake", "纪念"),
        ("quiet", "日常"), ("gallery", "画册"), ("urban", "城市"), ("graphic", "实验"),
    ]

    static let items: [FolioEdition] = loadItems()
    private static let mapped: [String: FolioEdition] = {
        var d: [String: FolioEdition] = [:]
        for e in items { d[e.id.lowercased()] = e }
        return d
    }()

    static func get(_ id: String?) -> FolioEdition? {
        guard let id = id else { return nil }
        return mapped[id.lowercased()]
    }

    static func sectionTitle(_ id: String) -> String {
        sections.first(where: { $0.id == id })?.title ?? id
    }

    private static func loadItems() -> [FolioEdition] {
        guard let url = Bundle.main.url(forResource: "editions", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var out: [FolioEdition] = []
        out.reserveCapacity(arr.count)
        for d in arr {
            guard let id = d["id"] as? String, let number = d["number"] as? Int,
                  let title = d["title"] as? String, let example = d["example"] as? String,
                  let section = d["section"] as? String, let image = d["image"] as? String,
                  let cover = d["cover"] as? Int, let ink = d["ink"] as? Int, let paper = d["paper"] as? Int,
                  let leaves = d["leaves"] as? [String], let font = d["font"] as? String,
                  let align = d["align"] as? String, let binding = d["binding"] as? String,
                  let tracking = d["tracking"] as? Double,
                  let plate = d["plate"] as? [Any],
                  plate.count >= 4,
                  let die = plate[0] as? String, let mark = plate[1] as? String,
                  let colorNums = plate[2] as? [Int], let margins = plate[3] as? [Double] else { continue }
            out.append(FolioEdition(
                id: id, number: number, title: title, example: example, section: section,
                image: image,
                cover: UInt32(truncatingIfNeeded: cover) | 0xff000000,
                ink: UInt32(truncatingIfNeeded: ink) | 0xff000000,
                paper: UInt32(truncatingIfNeeded: paper) | 0xff000000,
                leaves: leaves, font: font, align: align,
                binding: BookBinding.ofRaw(binding), tracking: CGFloat(tracking),
                die: die, mark: mark,
                colors: colorNums.map { UInt32(truncatingIfNeeded: $0) | 0xff000000 },
                m: margins.map { CGFloat($0) }))
        }
        return out
    }
}

// MARK: - leaf recipes

enum LeafRecipe {
    static let all: [String] = [
        "bleed", "window", "horizon", "float", "portrait", "cinema", "column",
        "island", "diptych", "sequence", "uneven", "slant", "negative", "stack",
        "hero", "proof", "cluster", "mosaic", "roundel", "folding", "scroll",
        "panorama", "ribbon", "letter", "pair", "memento",
    ]

    static let titles: [String: String] = [
        "bleed": "满版出血", "window": "单窗留白", "horizon": "地平线", "float": "悬浮",
        "portrait": "肖像", "cinema": "电影宽幅", "column": "竖栏", "island": "孤岛",
        "diptych": "双联", "sequence": "序列", "uneven": "错落", "slant": "斜置",
        "negative": "负空间", "stack": "叠放", "hero": "主图三连", "proof": "六格印样",
        "cluster": "四格簇", "mosaic": "马赛克", "roundel": "圆章", "folding": "折页三联",
        "scroll": "卷轴", "panorama": "全景", "ribbon": "缎带", "letter": "信笺",
        "pair": "双影", "memento": "纪念",
    ]

    static func title(_ k: String) -> String { titles[k] ?? k }

    static func capacity(_ k: String) -> Int {
        switch k {
        case "pair", "memento", "diptych", "uneven", "slant", "negative", "stack": return 2
        case "folding", "ribbon", "sequence", "hero": return 3
        case "cluster": return 4
        case "mosaic": return 5
        case "proof": return 6
        default: return 1
        }
    }

    static func boxes(_ k: String, count: Int, right: Bool, caption: Bool) -> [CGRect] {
        if count <= 0 { return [] }
        if count != capacity(k) {
            switch count {
            case 1: return boxes("window", count: 1, right: right, caption: caption)
            case 2: return boxes("stack", count: 2, right: right, caption: caption)
            case 3: return boxes("hero", count: 3, right: right, caption: caption)
            default:
                return PageLayout.grid.frames(count, CGRect(x: 0.072, y: 0.083, width: 0.856, height: 0.762), 0.016)
            }
        }
        func f(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: w, height: h)
        }
        switch k {
        case "roundel": return [f(0.158, 0.201, 0.684, 0.513)]
        case "folding": return (0..<3).map { f(0.107 + CGFloat($0) * 0.268, 0.139, 0.25, 0.62) }
        case "scroll": return [f(right ? 0.258 : 0.198, 0.061, 0.544, 0.779)]
        case "panorama": return [f(0.0, 0.327, 1.0, 0.428)]
        case "ribbon": return [f(0.065, 0.086, 0.39, 0.327), f(0.065, 0.433, 0.39, 0.327),
                               f(0.482, 0.086, 0.453, 0.674)]
        case "letter": return [f(0.129, 0.19, 0.742, 0.453)]
        case "pair": return [f(0.076, 0.122, 0.413, 0.452), f(0.512, 0.362, 0.413, 0.452)]
        case "memento": return [f(0.109, 0.073, 0.501, 0.308), f(0.275, 0.45, 0.613, 0.36)]
        case "bleed": return [f(0.0, 0.0, 1.0, caption ? 0.837 : 1.0)]
        case "horizon": return [f(0.0, 0.204, 1.0, 0.51)]
        case "float": return [f(0.207, 0.211, 0.586, 0.48)]
        case "portrait": return [f(0.14, 0.085, 0.72, 0.746)]
        case "cinema": return [f(0.0, 0.322, 1.0, 0.314)]
        case "column": return [f(right ? 0.23 : 0.0, 0.05, 0.77, 0.78)]
        case "island": return [f(right ? 0.372 : 0.09, 0.304, 0.538, 0.32)]
        case "diptych": return [f(0.06, 0.155, 0.431, 0.594), f(0.509, 0.155, 0.431, 0.594)]
        case "sequence": return (0..<3).map { f(0.073, 0.063 + CGFloat($0) * 0.266, 0.854, 0.253) }
        case "uneven": return [f(0.062, 0.062, 0.876, 0.497),
                               f(right ? 0.432 : 0.062, 0.578, 0.506, 0.265)]
        case "slant": return [f(0.105, 0.076, 0.599, 0.358), f(0.309, 0.473, 0.599, 0.358)]
        case "negative": return [f(0.0, 0.086, 0.483, 0.479), f(0.517, 0.36, 0.483, 0.479)]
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
}

// MARK: - cover plate marks (FolioPlate)

enum FolioPlate {
    static func aperture(_ die: String, _ r: CGRect) -> CGPath {
        let d = min(r.width, r.height)
        switch die {
        case "oval":
            return CGPath(ellipseIn: r, transform: nil)
        case "dome":
            return CGPath(roundedRect: r, cornerWidth: d * 0.064, cornerHeight: d * 0.064, transform: nil)
        case "leaf":
            // TL and BR rounded, TR and BL square.
            let p = CGMutablePath()
            let c = d * 0.32
            p.move(to: CGPoint(x: r.minX + c, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
            p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
            p.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
            p.closeSubpath()
            return p
        case "arch":
            let p = CGMutablePath()
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + d * 0.41))
            p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + d * 0.41),
                       control1: CGPoint(x: r.minX, y: r.minY - d * 0.133),
                       control2: CGPoint(x: r.maxX, y: r.minY - d * 0.133))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.closeSubpath()
            return p
        case "corner":
            let c = d * 0.078
            let p = CGMutablePath()
            p.move(to: CGPoint(x: r.minX + c, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY + c))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
            p.addLine(to: CGPoint(x: r.maxX - c, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY - c))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
            p.closeSubpath()
            return p
        default:
            return CGPath(rect: r, transform: nil)
        }
    }

    static func apertureLines(_ ctx: CGContext, _ t: FolioEdition, _ r: CGRect, _ w: CGFloat, _ ink: UInt32) {
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(plateAlpha(ink, 0.39).cgColor)
        ctx.setLineWidth(w * 0.0032)
        ctx.addPath(aperture(t.die, r.insetBy(dx: -w * 0.009, dy: -w * 0.009)))
        ctx.strokePath()
        ctx.setStrokeColor(plateAlpha(ink, 0.47).cgColor)
        ctx.setLineWidth(w * 0.0012)
        ctx.addPath(aperture(t.die, r))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func clipOut(_ ctx: CGContext, _ path: CGPath, big: CGRect) {
        ctx.addRect(big)
        ctx.addPath(path)
        ctx.clip(using: .evenOdd)
    }

    private static func fillPath(_ ctx: CGContext, _ path: CGPath, _ color: UIColor) {
        ctx.addPath(path)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
    }

    private static func strokePath(_ ctx: CGContext, _ path: CGPath, _ color: UIColor, _ width: CGFloat) {
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    private static func fillRect(_ ctx: CGContext, _ r: CGRect, _ color: UIColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fill(r)
    }

    private static func strokeRect(_ ctx: CGContext, _ r: CGRect, _ color: UIColor, _ width: CGFloat) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.stroke(r)
    }

    private static func fillOval(_ ctx: CGContext, _ r: CGRect, _ color: UIColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: r)
    }

    private static func strokeOval(_ ctx: CGContext, _ r: CGRect, _ color: UIColor, _ width: CGFloat) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.strokeEllipse(in: r)
    }

    /// The cover's foil/print marks, clipped away from the aperture.
    static func print(_ ctx: CGContext, _ t: FolioEdition, _ r: CGRect, _ w: CGFloat, _ h: CGFloat) {
        let heading = r.minY < h * 0.20
        let field = CGRect(x: w * 0.025, y: heading ? h * 0.023 : r.minY - w * 0.016,
                           width: w * 0.95, height: (heading ? r.maxY + w * 0.018 : h * 0.91) - (heading ? h * 0.023 : r.minY - w * 0.016))
        ctx.saveGState()
        ctx.clip(to: field)
        clipOut(ctx, aperture(t.die, r.insetBy(dx: -w * 0.014, dy: -w * 0.014)),
                big: CGRect(x: -w, y: -h, width: w * 3, height: h * 3))
        let left = t.m[3] > t.m[1]
        let anchor = w * (left ? 0.069 : 0.931)
        let cp = t.colors
        func ink(_ i: Int, _ a: CGFloat) -> UIColor { plateAlpha(cp[i % cp.count], a) }
        func line(_ pts: [(CGFloat, CGFloat)], _ i: Int, _ a: CGFloat, _ s: CGFloat) {
            let p = CGMutablePath()
            for (j, pt) in pts.enumerated() {
                if j == 0 { p.move(to: CGPoint(x: pt.0, y: pt.1)) }
                else { p.addLine(to: CGPoint(x: pt.0, y: pt.1)) }
            }
            strokePath(ctx, p, ink(i, a), w * s)
        }
        switch t.mark {
        case "banks":
            for n in 0..<11 {
                let y = heading ? r.minY - h * 0.009 + CGFloat(n) * h * 0.012 : r.maxY + CGFloat(n) * h * 0.008
                var pts: [(CGFloat, CGFloat)] = []
                for i in 0...48 {
                    let q = CGFloat(i) / 48
                    let wave = sin(q * 9 - CGFloat(n) * 0.39) + sin(q * 15 + CGFloat(n) * 0.21) * 0.21
                    pts.append((w * q, y + wave * h * 0.016))
                }
                line(pts, 2 + n % 2, 0.42, n % 4 == 0 ? 0.003 : 0.0014)
            }
            fillRect(ctx, CGRect(x: anchor - w * 0.015, y: r.midY + h * 0.16, width: w * 0.03, height: w * 0.034), ink(4, 0.9))
        case "grid", "poster":
            let x = left ? w * 0.031 : r.maxX
            let avail = left ? r.minX - w * 0.032 : w * 0.968 - r.maxX
            for i in 0..<7 {
                let l = x + avail * 0.18
                let y = r.minY + r.height * CGFloat(i) / 7
                let rw = avail * (0.44 + 0.18 * CGFloat(i % 3))
                let rh = r.height * (i % 3 == 1 ? 0.109 : 0.064)
                let col = ink(2 + (i + 1) % 3, i % 2 == 0 ? 0.89 : 0.52)
                if t.mark == "grid" {
                    fillRect(ctx, CGRect(x: l, y: y, width: rw, height: rh), col)
                } else {
                    let p = CGMutablePath()
                    p.move(to: CGPoint(x: l, y: y + rh))
                    p.addLine(to: CGPoint(x: l + rw / 2, y: y))
                    p.addLine(to: CGPoint(x: l + rw, y: y + rh / 2))
                    p.closeSubpath()
                    fillPath(ctx, p, col)
                }
            }
            line([(x + avail * 0.09, field.minY), (x + avail * 0.09, field.maxY)], 1, 0.48, 0.0023)
        case "silver", "contact":
            let rim = r.insetBy(dx: -w * 0.027, dy: -w * 0.027)
            strokeRect(ctx, rim, ink(3, 0.52), w * 0.0014)
            for i in 0..<9 {
                let y = rim.minY + rim.height * CGFloat(i) / 8
                line([(rim.minX - w * 0.008, y), (rim.minX + w * 0.009, y)], 1, 0.54, i % 4 == 0 ? 0.0032 : 0.0012)
                if t.mark == "contact" {
                    fillRect(ctx, CGRect(x: rim.maxX + w * 0.011, y: y - w * 0.007,
                                         width: w * 0.018, height: w * 0.013), ink(4, i % 3 == 0 ? 0.66 : 0.26))
                }
            }
        case "engrave", "orbit":
            let orbit = t.mark == "orbit"
            let count = orbit ? 9 : 6
            for i in 0..<count {
                let d = w * (0.09 + CGFloat(i) * 0.035)
                let x = anchor + (orbit ? CGFloat(i % 3 - 1) * w * 0.018 : 0)
                let y = r.minY + r.height * (orbit ? 0.52 : 0.25)
                let hh = d * (orbit ? 1.0 : 1.32)
                strokeOval(ctx, CGRect(x: x - d / 2, y: y - d / 2, width: d, height: hh),
                           ink(2 + i % 3, i % 2 == 0 ? 0.75 : 0.41), w * (i % 3 == 0 ? 0.0039 : 0.0016))
            }
            for i in 0..<11 {
                let cy = r.minY + r.height * (CGFloat(i) + 0.5) / 11
                let rad = w * (i % 5 == 0 ? 0.006 : 0.002)
                fillOval(ctx, CGRect(x: anchor - rad, y: cy - rad, width: rad * 2, height: rad * 2), ink(4, 0.77))
            }
        case "stem":
            for i in 0..<4 {
                let y = r.minY + r.height * CGFloat(i) / 4
                let x = i % 2 == 0 ? anchor : w - anchor
                let bend: CGFloat = x < w / 2 ? 1 : -1
                let p = CGMutablePath()
                p.move(to: CGPoint(x: x, y: y + r.height * 0.26))
                p.addCurve(to: CGPoint(x: x + bend * w * 0.041, y: y - r.height * 0.012),
                           control1: CGPoint(x: x + bend * w * 0.056, y: y + r.height * 0.16),
                           control2: CGPoint(x: x - bend * w * 0.032, y: y + r.height * 0.042))
                strokePath(ctx, p, ink(2, 0.82), w * 0.0022)
                for j in 0..<7 {
                    let side = CGFloat((j % 2) * 2 - 1)
                    let ly = y + r.height * CGFloat(j) * 0.032
                    ctx.saveGState()
                    ctx.translateBy(x: x + side * w * 0.017, y: ly)
                    ctx.rotate(by: side * 40.1 * .pi / 180)
                    fillOval(ctx, CGRect(x: -w * 0.008, y: -w * 0.011, width: w * 0.016, height: w * 0.04),
                             ink(2 + j % 3, j % 3 == 0 ? 0.64 : 0.37))
                    ctx.restoreGState()
                }
            }
        default:
            // "wash": a soft seeded drift of ovals
            var seed = Int(((t.m[0] + t.m[1]) * 1000).rounded())
            func rand() -> CGFloat {
                seed = 1664525 &* seed &+ 1013904223
                return CGFloat((UInt32(bitPattern: Int32(truncatingIfNeeded: seed)) >> 8)) / 16777216
            }
            for i in 0..<134 {
                let x = field.minX + rand() * field.width
                let y = field.minY + rand() * field.height
                let d = w * (0.017 + rand() * 0.071)
                ctx.saveGState()
                ctx.translateBy(x: x, y: y)
                ctx.rotate(by: (rand() * 1.2 - 0.6) * 57.29578 * .pi / 180)
                fillOval(ctx, CGRect(x: -d / 2, y: -d * 0.08, width: d, height: d * 0.16),
                         ink(2 + i % 3, 0.065 + rand() * 0.24))
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
    }

    /// The secondary embossed print details around the aperture.
    static func pressDetail(_ ctx: CGContext, _ t: FolioEdition, _ r: CGRect, _ caption: CGRect, _ w: CGFloat, _ h: CGFloat) {
        let field = CGRect(x: w * 0.036, y: h * 0.033, width: w * 0.928, height: h * 0.889)
        ctx.saveGState()
        ctx.clip(to: field)
        clipOut(ctx, aperture(t.die, r.insetBy(dx: -w * 0.022, dy: -w * 0.017)),
                big: CGRect(x: -w, y: -h, width: w * 3, height: h * 3))
        clipOut(ctx, CGPath(rect: caption.insetBy(dx: -w * 0.016, dy: -w * 0.015), transform: nil),
                big: CGRect(x: -w, y: -h, width: w * 3, height: h * 3))
        let left = r.minX > w - r.maxX
        let x = (left ? field.minX + r.minX : field.maxX + r.maxX) * 0.5
        let width = max(w * 0.036, left ? r.minX - field.minX : field.maxX - r.maxX)
        let sign: CGFloat = left ? 1 : -1
        var seed = t.number * 311 + 57
        func rand() -> CGFloat {
            seed = 1664525 &* seed &+ 1013904223
            return CGFloat((UInt32(bitPattern: Int32(truncatingIfNeeded: seed)) >> 9) & 0x7fff) / 32768
        }
        let cp = t.colors
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        func col(_ i: Int, _ a: CGFloat) -> UIColor { plateAlpha(cp[i % cp.count], a) }
        func stroke(_ p: CGPath, _ i: Int, _ a: CGFloat, _ g: CGFloat) {
            strokePath(ctx, p, col(i, a), max(0.28, w * g))
        }
        func line(_ a: CGFloat, _ b: CGFloat, _ ex: CGFloat, _ ey: CGFloat, _ i: Int, _ alpha: CGFloat, _ g: CGFloat) {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: a, y: b))
            p.addLine(to: CGPoint(x: ex, y: ey))
            stroke(p, i, alpha, g)
        }
        switch t.mark {
        case "banks", "silver":
            let top = r.minY > h * 0.18
            let y = top ? r.minY - w * 0.028 : r.maxY + w * 0.027
            for k in 0..<6 {
                let p = CGMutablePath()
                for i in 0...48 {
                    let j = CGFloat(i) / 48
                    let curve = sin(j * 9 + CGFloat(k) * 0.42 + CGFloat(t.number % 4) * 0.47) + sin(j * 17 - CGFloat(k) * 0.61) * 0.21
                    let xx = w * (0.05 + j * 0.90)
                    let yy = y + (top ? -1 : 1) * w * (0.012 * CGFloat(k) + 0.018 * curve)
                    if i == 0 { p.move(to: CGPoint(x: xx, y: yy)) } else { p.addLine(to: CGPoint(x: xx, y: yy)) }
                }
                stroke(p, 2 + k % 2, k % 3 == 0 ? 0.46 : 0.24, 0.0011)
            }
        case "grid":
            let n = t.number == 44 ? 7 : 4
            for i in 0..<n {
                let y = r.minY + r.height * CGFloat(i) / CGFloat(n)
                let l = x - sign * width * (0.38 - rand() * 0.25)
                fillRect(ctx, CGRect(x: l, y: y, width: width * (0.34 + rand() * 0.63),
                                     height: r.height * (0.026 + rand() * 0.052)),
                         col(2 + i % 3, (t.number == 44 ? 0.40 : 0.23) + rand() * 0.22))
                line(x - width * 0.47, y, x + width * 0.48, y, 1, 0.25, 0.00075)
            }
        case "poster":
            for i in 0..<9 {
                let y = r.minY + CGFloat(i) * r.height / 9
                let p = CGMutablePath()
                p.move(to: CGPoint(x: x - sign * width * 0.34, y: y + 0.015 * w))
                p.addLine(to: CGPoint(x: x + sign * width * 0.25, y: y - 0.021 * w))
                p.addLine(to: CGPoint(x: x + sign * width * 0.42, y: y + 0.021 * w))
                p.closeSubpath()
                stroke(p, 2 + i % 3, 0.29 + 0.06 * CGFloat(i % 3), 0.001)
            }
        case "contact":
            for i in 0..<19 {
                let xx = r.minX + CGFloat(i) * r.width / 18
                let y = r.maxY + w * 0.026
                line(xx, y, xx, y + w * (i % 3 == 0 ? 0.026 : 0.012), i % 3 == 0 ? 4 : 2, 0.43, 0.0013)
            }
        case "engrave":
            if t.number == 39 {
                for j in 0..<4 {
                    let y = r.minY + h * 0.055 + CGFloat(j) * r.height * 0.23
                    for k in 0..<4 {
                        let rad = w * (0.012 + CGFloat(k) * 0.009)
                        let p = CGMutablePath()
                        for i in 0...8 {
                            let a = CGFloat(i) * .pi / 4 + CGFloat(k) * 0.12
                            let xx = x + cos(a) * rad
                            let yy = y + sin(a) * rad
                            if i == 0 { p.move(to: CGPoint(x: xx, y: yy)) } else { p.addLine(to: CGPoint(x: xx, y: yy)) }
                        }
                        stroke(p, k % 2 == 0 ? 2 : 4, 0.33, 0.0015)
                    }
                    line(x, y + w * 0.038, x, y + w * 0.12, 3, 0.55, 0.0013)
                }
            } else {
                for i in 0..<7 {
                    let y = r.minY + r.height * (0.10 + 0.10 * CGFloat(i))
                    let p = CGMutablePath()
                    p.move(to: CGPoint(x: x - sign * width * 0.27, y: y))
                    p.addCurve(to: CGPoint(x: x + sign * width * 0.44, y: y + w * 0.042),
                               control1: CGPoint(x: x + sign * width * 0.21, y: y + w * 0.018),
                               control2: CGPoint(x: x - sign * width * 0.15, y: y + w * 0.076))
                    stroke(p, 2 + i % 3, t.number == 43 ? 0.58 : 0.39, 0.0013)
                }
            }
        case "orbit":
            let n = t.number == 41 ? 88 : 26
            for i in 0..<n {
                let xx = x + (rand() - 0.5) * width
                let y = r.minY + r.height * rand()
                let d = w * (0.0016 + rand() * 0.010)
                let c = col(i % 3 + 2, 0.31 + rand() * 0.39)
                if t.number == 41 {
                    ctx.saveGState()
                    ctx.translateBy(x: xx, y: y)
                    ctx.rotate(by: (rand() - 0.5) * 80.2 * .pi / 180)
                    fillRect(ctx, CGRect(x: -d / 2, y: -d / 2, width: d, height: d * (0.6 + rand())), c)
                    ctx.restoreGState()
                } else {
                    fillOval(ctx, CGRect(x: xx - d / 2, y: y - d / 2, width: d, height: d), c)
                }
            }
        case "stem":
            for j in 0..<3 {
                let y = r.minY + r.height * (0.11 + CGFloat(j) * 0.27)
                let p = CGMutablePath()
                p.move(to: CGPoint(x: x - sign * width * 0.33, y: y + r.height * 0.24))
                p.addQuadCurve(to: CGPoint(x: x + sign * width * 0.36, y: y),
                               control: CGPoint(x: x + sign * width * 0.39, y: y + r.height * 0.08))
                stroke(p, t.number == 38 ? 1 : 3, 0.51, 0.0012)
                for i in 0..<7 {
                    let f = CGFloat(i) / 7
                    let q: CGFloat = i % 2 == 0 ? 1 : -1
                    line(x + sign * width * (0.30 - 0.64 * f * f), y + f * r.height * 0.24,
                         x + q * width * (0.16 + 0.19 * f), y + f * r.height * 0.24 - w * (0.012 + 0.02 * f),
                         t.number == 38 ? 1 : 2, 0.37, 0.001)
                }
            }
        default:
            for i in 0..<46 {
                let xx = x + (rand() - 0.5) * width
                let y = r.minY + rand() * r.height
                let length = w * (0.006 + rand() * 0.028)
                line(xx, y, xx + length, y + length * 0.33, i % 3 + 2, 0.11 + rand() * 0.14, 0.0013)
            }
        }
        ctx.restoreGState()
    }
}
