//  PrintStudio.swift — the two printed artefacts of the darkroom: a 35mm
//  contact sheet of the selected negatives and a 4:5 recipe poster.

import Foundation
import UIKit

enum PrintStudio {

    private static let paper = UIColor(red: 0.965, green: 0.945, blue: 0.905, alpha: 1)
    private static let ink = UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1)
    private static let accent = UIColor(red: 0.80, green: 0.24, blue: 0.20, alpha: 1)
    private static let filmBase = UIColor(red: 0.055, green: 0.052, blue: 0.055, alpha: 1)

    private static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight)
    }

    private static func mono(_ size: CGFloat, _ weight: UIFont.Weight = .medium) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    // MARK: - contact sheet

    /// A black film-base sheet: one strip per row with sprocket holes, each
    /// frame numbered and labelled with its film. Frames are drawn with a
    /// slight burnt-orange edge like a real contact print.
    static func contactSheet(photos: [UIImage], films: [String], title: String) -> UIImage {
        let count = max(photos.count, 1)
        let cols = min(count, 5)
        let rows = Int(ceil(Double(count) / Double(cols)))
        let cellW: CGFloat = 300
        let cellH: CGFloat = 200
        let gap: CGFloat = 16
        let margin: CGFloat = 44
        let header: CGFloat = 104
        let caption: CGFloat = 30
        let stripTop: CGFloat = 16
        let stripBottom: CGFloat = 16
        let stripHeight = stripTop + cellH + caption + stripBottom
        let width = margin * 2 + CGFloat(cols) * cellW + CGFloat(cols - 1) * gap
        let height = header + margin + CGFloat(rows) * stripHeight + CGFloat(rows - 1) * 25 + margin

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            let cg = ctx.cgContext
            filmBase.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: font(34, .heavy), .foregroundColor: paper, .kern: 3,
            ]
            (title as NSString).draw(at: CGPoint(x: margin, y: margin - 12), withAttributes: titleAttrs)
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: mono(15, .medium),
                .foregroundColor: UIColor(white: 0.55, alpha: 1),
                .kern: 1.2,
            ]
            let sub = String(format: "35MM CONTACT SHEET · %d EXPOSURES", photos.count)
            (sub as NSString).draw(at: CGPoint(x: margin, y: margin + 34), withAttributes: subAttrs)

            let holeColor = UIColor(red: 0.16, green: 0.15, blue: 0.15, alpha: 1)
            for row in 0..<rows {
                let y0 = header + margin + CGFloat(row) * (stripHeight + 25)
                let stripRect = CGRect(x: margin - 14, y: y0, width: width - margin * 2 + 28, height: stripHeight)
                UIColor(red: 0.10, green: 0.09, blue: 0.085, alpha: 1).setFill()
                UIBezierPath(roundedRect: stripRect, cornerRadius: 8).fill()
                // sprocket holes on both edges of the strip
                let holeCount = max(Int(stripRect.width / 42), 6)
                let holeW: CGFloat = 20, holeH: CGFloat = 12
                for i in 0..<holeCount {
                    let x = stripRect.minX + 12 + CGFloat(i) * (stripRect.width - 24 - holeW) / CGFloat(max(holeCount - 1, 1))
                    holeColor.setFill()
                    UIBezierPath(roundedRect: CGRect(x: x, y: y0 + 6, width: holeW, height: holeH),
                                 cornerRadius: 3).fill()
                    UIBezierPath(roundedRect: CGRect(x: x, y: y0 + stripHeight - 6 - holeH, width: holeW, height: holeH),
                                 cornerRadius: 3).fill()
                }
                for col in 0..<cols {
                    let index = row * cols + col
                    guard index < photos.count else { break }
                    let x = margin + CGFloat(col) * (cellW + gap)
                    let rect = CGRect(x: x, y: y0 + stripTop, width: cellW, height: cellH)
                    drawAspectFill(photos[index], in: rect, corner: 4, cg: cg)
                    // burnt-orange frame line
                    UIColor(red: 0.78, green: 0.36, blue: 0.16, alpha: 0.55).setStroke()
                    let border = UIBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5))
                    border.lineWidth = 1
                    border.stroke()
                    let label = String(format: "%02d  %@", index + 1,
                                       index < films.count ? films[index] : "")
                    let labelAttrs: [NSAttributedString.Key: Any] = [
                        .font: mono(14, .semibold),
                        .foregroundColor: UIColor(red: 0.93, green: 0.60, blue: 0.30, alpha: 0.95),
                        .kern: 0.6,
                    ]
                    (label as NSString).draw(at: CGPoint(x: x + 2, y: rect.maxY + 6), withAttributes: labelAttrs)
                }
            }
        }
    }

    // MARK: - recipe poster

    /// A 4:5 share poster: the print, the film and paper, the recipe numbers.
    static func recipePoster(photo: UIImage, filmName: String, paperName: String,
                             styleName: String?, lines: [(String, String)],
                             date: Date) -> UIImage {
        let width: CGFloat = 1080
        let height: CGFloat = 1350
        let margin: CGFloat = 64
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            let cg = ctx.cgContext
            paper.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: width, height: height))

            // top brand line
            let brandAttrs: [NSAttributedString.Key: Any] = [
                .font: mono(20, .bold), .foregroundColor: accent, .kern: 3,
            ]
            ("ONE PHOTO · FILM RECIPE" as NSString).draw(at: CGPoint(x: margin, y: 46), withAttributes: brandAttrs)

            // photo, centred, inside a 4:3-ish window with a thin ink rule
            let photoRect = CGRect(x: margin, y: 108, width: width - margin * 2, height: 690)
            UIColor(white: 0.86, alpha: 1).setFill()
            cg.fill(photoRect)
            drawAspectFit(photo, in: photoRect)
            ink.withAlphaComponent(0.9).setStroke()
            let frame = UIBezierPath(rect: photoRect)
            frame.lineWidth = 2
            frame.stroke()

            // film name
            let filmAttrs: [NSAttributedString.Key: Any] = [
                .font: font(64, .heavy), .foregroundColor: ink,
            ]
            let filmText = filmName as NSString
            filmText.draw(at: CGPoint(x: margin, y: 826), withAttributes: filmAttrs)
            var y: CGFloat = 908
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: font(26, .medium), .foregroundColor: ink.withAlphaComponent(0.62),
            ]
            var sub = "\(paperName)"
            if let styleName, !styleName.isEmpty { sub += " · 特调 \(styleName)" }
            (sub as NSString).draw(at: CGPoint(x: margin, y: y), withAttributes: subAttrs)
            y += 52

            ink.withAlphaComponent(0.18).setFill()
            cg.fill(CGRect(x: margin, y: y, width: width - margin * 2, height: 2))
            y += 22

            // recipe lines in two columns
            let colW = (width - margin * 2) / 2
            let keyAttrs: [NSAttributedString.Key: Any] = [
                .font: mono(20, .medium), .foregroundColor: ink.withAlphaComponent(0.50),
            ]
            let valAttrs: [NSAttributedString.Key: Any] = [
                .font: mono(24, .semibold), .foregroundColor: ink,
            ]
            for (i, line) in lines.enumerated() {
                let col = i % 2
                let row = i / 2
                let x = margin + CGFloat(col) * colW
                let ly = y + CGFloat(row) * 62
                guard ly < height - 110 else { break }
                (line.0 as NSString).draw(at: CGPoint(x: x, y: ly), withAttributes: keyAttrs)
                (line.1 as NSString).draw(at: CGPoint(x: x, y: ly + 24), withAttributes: valAttrs)
            }

            // footer
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyy.MM.dd"
            let footerAttrs: [NSAttributedString.Key: Any] = [
                .font: mono(19, .medium), .foregroundColor: ink.withAlphaComponent(0.46),
            ]
            let left = ("ONE PHOTO — 胶片冲洗配方" as NSString)
            left.draw(at: CGPoint(x: margin, y: height - 72), withAttributes: footerAttrs)
            let right = (stamp.string(from: date) as NSString)
            let rw = right.size(withAttributes: footerAttrs).width
            right.draw(at: CGPoint(x: width - margin - rw, y: height - 72), withAttributes: footerAttrs)
        }
    }

    // MARK: - drawing helpers

    private static func drawAspectFill(_ image: UIImage, in rect: CGRect, corner: CGFloat, cg: CGContext) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        let path = UIBezierPath(roundedRect: rect, cornerRadius: corner)
        path.addClip()
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let w = image.size.width * scale
        let h = image.size.height * scale
        image.draw(in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
    }

    private static func drawAspectFit(_ image: UIImage, in rect: CGRect) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let w = image.size.width * scale
        let h = image.size.height * scale
        image.draw(in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
    }
}
