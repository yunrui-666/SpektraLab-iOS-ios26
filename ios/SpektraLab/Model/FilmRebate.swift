//  FilmRebate.swift — the 1:1 archival film rebate library from
//  TRED-FilmCamera (13 styles) plus the gallery white frame and EXIF plaque.
//
//  The engine already draws a physical rebate when 片边 is on. This file adds
//  a second, post-process layer shaped after TRED's `FilmRebateStyle`: a black
//  border with sprocket holes, edge imprint, frame numbers and special cuts
//  (Hasselblad V-notch, Polaroid matte frame, contact-sheet strip…). It is
//  composited around the finished print at export time, and mirrored with a
//  light SwiftUI overlay while editing.

import CoreGraphics
import Foundation
import SwiftUI
import UIKit

enum FilmRebateStyle: String, CaseIterable, Identifiable, Sendable {
    case off
    case kodak35
    case fuji35
    case cinestill
    case ilford
    case hasselblad
    case mamiya
    case xpan
    case halfFrame
    case large4x5
    case darkroomFiled
    case polaroid
    case contactSheet

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "关闭黑边"
        case .kodak35: return "柯达 135 齿孔"
        case .fuji35: return "富士 135 齿孔"
        case .cinestill: return "电影卷 ECN-2"
        case .ilford: return "伊尔福黑白 135"
        case .hasselblad: return "哈苏 V 型缺口"
        case .mamiya: return "玛米亚 120 中画幅"
        case .xpan: return "XPan 双格齿孔"
        case .halfFrame: return "半格机 135"
        case .large4x5: return "4×5 大画幅散页"
        case .darkroomFiled: return "暗房手锉粗黑边"
        case .polaroid: return "拍立得哑光黑框"
        case .contactSheet: return "暗房印样条"
        }
    }

    var shortLabel: String {
        switch self {
        case .off: return "关"
        case .kodak35: return "柯达135"
        case .fuji35: return "富士135"
        case .cinestill: return "电影35"
        case .ilford: return "伊尔福"
        case .hasselblad: return "哈苏6×6"
        case .mamiya: return "120中幅"
        case .xpan: return "XPan"
        case .halfFrame: return "半格135"
        case .large4x5: return "4×5散页"
        case .darkroomFiled: return "手锉黑边"
        case .polaroid: return "拍立得黑"
        case .contactSheet: return "印样条"
        }
    }

    var detail: String {
        switch self {
        case .off: return "无黑边，完整画面输出"
        case .kodak35: return "35mm 齿孔、琥珀橙卷标与 DX 边码"
        case .fuji35: return "翠绿边码、135 齿孔与帧号"
        case .cinestill: return "BH 电影齿孔与 Keykode 红橙编号"
        case .ilford: return "黑白银盐 135 齿孔与洁白边码"
        case .hasselblad: return "哈苏 A12 后背双 V 型定位缺口"
        case .mamiya: return "无齿孔 120 黑边与三角帧号"
        case .xpan: return "65×24 超宽全景双排 35mm 齿孔"
        case .halfFrame: return "半格竖幅两侧齿孔与双半格编号"
        case .large4x5: return "四角压片卡扣凹口与片盒手感"
        case .darkroomFiled: return "手工锉削片夹的粗粝毛边"
        case .polaroid: return "Polaroid 600 宽下巴哑光黑框"
        case .contactSheet: return "暗房接触印样片条、卷号与红蜡笔角标"
        }
    }

    /// The ink colour used for the edge imprint and the editor preview.
    var ink: Color {
        switch self {
        case .off, .ilford: return Color(white: 0.94)
        case .kodak35, .polaroid, .contactSheet: return Color(red: 0.98, green: 0.70, blue: 0.26)
        case .fuji35: return Color(red: 0.30, green: 0.86, blue: 0.48)
        case .cinestill: return Color(red: 0.98, green: 0.42, blue: 0.24)
        case .hasselblad, .mamiya, .large4x5, .darkroomFiled: return Color(white: 0.86)
        case .xpan, .halfFrame: return Color(red: 0.96, green: 0.62, blue: 0.28)
        }
    }

    var isRebate: Bool { self != .off }
}

enum FilmRebateRenderer {
    private static func inkColor(_ style: FilmRebateStyle) -> UIColor {
        switch style {
        case .off, .ilford: return UIColor(white: 0.94, alpha: 1)
        case .kodak35, .polaroid, .contactSheet:
            return UIColor(red: 0.98, green: 0.70, blue: 0.26, alpha: 1)
        case .fuji35: return UIColor(red: 0.30, green: 0.86, blue: 0.48, alpha: 1)
        case .cinestill: return UIColor(red: 0.98, green: 0.42, blue: 0.24, alpha: 1)
        case .hasselblad, .mamiya, .large4x5, .darkroomFiled:
            return UIColor(white: 0.86, alpha: 1)
        case .xpan, .halfFrame: return UIColor(red: 0.96, green: 0.62, blue: 0.28, alpha: 1)
        }
    }

    /// Composite the selected rebate / white frame onto a finished print.
    /// Returns the input untouched when nothing is enabled.
    static func compose(image: CGImage, style: FilmRebateStyle,
                        whiteBorder: Bool, exifPlaque: Bool,
                        filmName: String, paperName: String,
                        shootingData: String, date: Date) -> CGImage {
        if !whiteBorder && !exifPlaque && style == .off { return image }

        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let unit = min(w, h)

        if whiteBorder || exifPlaque {
            return composeWhiteFrame(image: image, size: CGSize(width: w, height: h),
                                     unit: unit, filmName: filmName,
                                     paperName: paperName, shootingData: shootingData,
                                     date: date, plaque: exifPlaque)
        }
        return composeRebate(image: image, style: style, size: CGSize(width: w, height: h),
                             unit: unit, filmName: filmName, shootingData: shootingData,
                             date: date)
    }

    // MARK: - gallery white frame + EXIF plaque

    private static func composeWhiteFrame(image: CGImage, size: CGSize, unit: CGFloat,
                                          filmName: String, paperName: String,
                                          shootingData: String, date: Date,
                                          plaque: Bool) -> CGImage {
        let mx = max(24, unit * 0.065)
        let top = mx
        let bottom = plaque ? mx * 2.1 : mx
        let outW = size.width + mx * 2
        let outH = size.height + top + bottom
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outW, height: outH), format: format)
        let out = renderer.image { ctx in
            let cg = ctx.cgContext
            UIColor(white: 0.975, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
            UIImage(cgImage: image).draw(in: CGRect(x: mx, y: top, width: size.width, height: size.height))
            if plaque {
                let ink = UIColor(white: 0.16, alpha: 1)
                let soft = UIColor(white: 0.42, alpha: 1)
                let label = UIFont.systemFont(ofSize: max(9, mx * 0.24), weight: .semibold)
                let body = UIFont.monospacedSystemFont(ofSize: max(9, mx * 0.22), weight: .regular)
                let small = UIFont.systemFont(ofSize: max(8, mx * 0.19), weight: .medium)
                let left = mx
                var y = top + size.height + mx * 0.30
                let title = "\(filmName)  ·  \(paperName)"
                (title as NSString).draw(at: CGPoint(x: left, y: y),
                                         withAttributes: [.font: label, .foregroundColor: ink])
                y += label.lineHeight * 1.05
                let stamp = dateStampString(date)
                let meta = "\(shootingData.isEmpty ? "—" : shootingData)  ·  \(stamp)"
                (meta as NSString).draw(at: CGPoint(x: left, y: y),
                                        withAttributes: [.font: body, .foregroundColor: soft])
                let right = "ONE PHOTO · FILM LAB" as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: soft]
                let rsize = right.size(withAttributes: attrs)
                right.draw(at: CGPoint(x: outW - mx - rsize.width, y: y),
                           withAttributes: attrs)
            }
        }
        return out.cgImage ?? image
    }

    // MARK: - rebate border

    private static func composeRebate(image: CGImage, style: FilmRebateStyle,
                                      size: CGSize, unit: CGFloat, filmName: String,
                                      shootingData: String, date: Date) -> CGImage {
        var side = max(18, unit * 0.07)
        var top = side
        var bottom = side
        switch style {
        case .xpan:
            side = max(20, unit * 0.085); top = side; bottom = side
        case .hasselblad, .mamiya:
            side = max(16, unit * 0.055); top = side; bottom = side
        case .polaroid:
            side = max(18, unit * 0.065); top = side; bottom = max(24, unit * 0.21)
        case .contactSheet:
            side = max(18, unit * 0.07); top = side; bottom = max(24, unit * 0.11)
        case .large4x5:
            side = max(18, unit * 0.065); top = side; bottom = side
        case .darkroomFiled:
            side = max(16, unit * 0.05); top = side; bottom = side
        default:
            break
        }
        let outW = size.width + side * 2
        let outH = size.height + top + bottom
        let ink = inkColor(style)
        let bg: UIColor = style == .contactSheet
            ? UIColor(red: 0.10, green: 0.085, blue: 0.07, alpha: 1)
            : UIColor(white: 0.035, alpha: 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outW, height: outH), format: format)
        let out = renderer.image { ctx in
            let cg = ctx.cgContext
            bg.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
            let imageRect = CGRect(x: side, y: top, width: size.width, height: size.height)

            if style == .darkroomFiled {
                // Rough hand-filed carrier edge: a deterministic ragged mask
                // of black strips hugging the picture.
                UIImage(cgImage: image).draw(in: imageRect)
                UIColor(white: 0.03, alpha: 1).setFill()
                let steps = 40
                for i in 0..<steps {
                    let t = CGFloat(i) / CGFloat(steps)
                    let jitter = (sin(CGFloat(i) * 1.7) * 0.5 + sin(CGFloat(i) * 0.53) * 0.5)
                    let edge = max(2, side * 0.16 * (0.55 + 0.45 * jitter))
                    // left / right ragged strips
                    cg.fill(CGRect(x: imageRect.minX, y: imageRect.minY + t * imageRect.height,
                                    width: edge, height: imageRect.height / CGFloat(steps) + 1))
                    cg.fill(CGRect(x: imageRect.maxX - edge, y: imageRect.minY + t * imageRect.height,
                                    width: edge, height: imageRect.height / CGFloat(steps) + 1))
                    // top / bottom ragged strips
                    cg.fill(CGRect(x: imageRect.minX + t * imageRect.width, y: imageRect.minY,
                                    width: imageRect.width / CGFloat(steps) + 1, height: edge))
                    cg.fill(CGRect(x: imageRect.minX + t * imageRect.width, y: imageRect.maxY - edge,
                                    width: imageRect.width / CGFloat(steps) + 1, height: edge))
                }
            } else {
                UIImage(cgImage: image).draw(in: imageRect)
            }

            if style == .large4x5 {
                // Corner film-holder notches.
                UIColor(white: 0.86, alpha: 0.9).setFill()
                let notch = min(side * 0.55, 26)
                for corner in [CGPoint(x: imageRect.minX, y: imageRect.minY),
                               CGPoint(x: imageRect.maxX, y: imageRect.minY),
                               CGPoint(x: imageRect.minX, y: imageRect.maxY),
                               CGPoint(x: imageRect.maxX, y: imageRect.maxY)] {
                    let sx: CGFloat = corner.x == imageRect.maxX ? -1 : 1
                    let sy: CGFloat = corner.y == imageRect.maxY ? -1 : 1
                    let rect = CGRect(x: sx > 0 ? corner.x : corner.x - notch * 0.5,
                                      y: sy > 0 ? corner.y : corner.y - notch * 0.28,
                                      width: notch * 0.5, height: notch * 0.28)
                    UIBezierPath(roundedRect: rect, cornerRadius: 2).fill()
                }
            }

            if style == .hasselblad {
                // Two V notches on the left rebate (A12 back).
                UIColor(white: 0.9, alpha: 0.92).setFill()
                let cx = side * 0.5
                for cy in [imageRect.midY - imageRect.height * 0.22,
                           imageRect.midY + imageRect.height * 0.22] {
                    let path = UIBezierPath()
                    path.move(to: CGPoint(x: cx - side * 0.26, y: cy - side * 0.5))
                    path.addLine(to: CGPoint(x: cx + side * 0.26, y: cy))
                    path.addLine(to: CGPoint(x: cx - side * 0.26, y: cy + side * 0.5))
                    path.close()
                    path.fill()
                }
            }

            if style == .mamiya {
                UIColor(white: 0.88, alpha: 0.92).setFill()
                let path = UIBezierPath()
                path.move(to: CGPoint(x: imageRect.minX + side * 0.25, y: top * 0.16))
                path.addLine(to: CGPoint(x: imageRect.minX + side * 0.95, y: top * 0.5))
                path.addLine(to: CGPoint(x: imageRect.minX + side * 0.25, y: top * 0.84))
                path.close()
                path.fill()
            }

            // Sprocket holes on 35 mm-family styles.
            let perforated: Bool = {
                switch style {
                case .kodak35, .fuji35, .cinestill, .ilford, .xpan, .halfFrame: return true
                default: return false
                }
            }()
            if perforated {
                let holeColor = UIColor(white: 0.93, alpha: 0.95)
                holeColor.setFill()
                let bandH = min(top, bottom)
                let holeH = bandH * 0.50
                let holeW = holeH * 0.72
                let spacing = holeW * 1.75
                let count = max(4, Int(outW / spacing))
                let margin = (outW - spacing * CGFloat(count - 1) - holeW) / 2
                for i in 0..<count {
                    let x = margin + CGFloat(i) * spacing
                    UIBezierPath(roundedRect: CGRect(x: x, y: (top - holeH) / 2, width: holeW, height: holeH),
                                 cornerRadius: 2).fill()
                    UIBezierPath(roundedRect: CGRect(x: x, y: outH - bottom + (bottom - holeH) / 2,
                                                     width: holeW, height: holeH),
                                 cornerRadius: 2).fill()
                }
            }

            // Edge imprint text.
            let fontSize = max(9, min(side * 0.44, 42))
            let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
            let smallFont = UIFont.monospacedSystemFont(ofSize: max(8, fontSize * 0.72), weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            let smallAttrs: [NSAttributedString.Key: Any] = [.font: smallFont, .foregroundColor: ink]

            let brandText: String = {
                switch style {
                case .kodak35: return "KODAK 400  ▸ 135"
                case .fuji35: return "FUJI 400  ▸ 135"
                case .cinestill: return "CINESTILL 800T  ▸ ECN-2"
                case .ilford: return "ILFORD HP5 PLUS  ▸ 135"
                case .hasselblad: return "HASSELBLAD 6×6"
                case .mamiya: return "120  6×7"
                case .xpan: return "XPan  65×24"
                case .halfFrame: return "135 HALF"
                case .large4x5: return "4×5 SHEET"
                case .darkroomFiled: return filmName.uppercased()
                case .polaroid: return "ONE PHOTO  ·  POLAROID"
                case .contactSheet: return "\(filmName.uppercased())  ·  CONTACT"
                default: return filmName.uppercased()
                }
            }()

            let frameNo = String(format: "%02dA", 12 + Calendar.current.component(.day, from: date) % 20)

            // Bottom-left imprint (inside the band, after the sprockets).
            let textLeft = side * 0.35 + (perforated ? max(8, side * 0.15) : 0)
            let bottomY = outH - bottom + max(2, (bottom - font.lineHeight) / 2)
            if !perforated || bottom >= fontSize * 1.3 {
                (brandText as NSString).draw(at: CGPoint(x: textLeft, y: bottomY),
                                             withAttributes: attrs)
            } else {
                (brandText as NSString).draw(at: CGPoint(x: textLeft, y: outH - bottom * 0.72),
                                             withAttributes: smallAttrs)
            }

            if style != .polaroid {
                let rightText = "▸ \(frameNo)" as NSString
                let rsize = rightText.size(withAttributes: smallAttrs)
                rightText.draw(at: CGPoint(x: outW - textLeft - rsize.width, y: bottomY + fontSize * 0.16),
                               withAttributes: smallAttrs)
            } else {
                let line1 = filmName as NSString
                let style1: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: fontSize * 0.9, weight: .semibold),
                                                             .foregroundColor: ink]
                let s1 = line1.size(withAttributes: style1)
                line1.draw(at: CGPoint(x: (outW - s1.width) / 2, y: imageRect.maxY + bottom * 0.24),
                           withAttributes: style1)
                let line2 = dateStampString(date) as NSString
                let s2 = line2.size(withAttributes: smallAttrs)
                line2.draw(at: CGPoint(x: (outW - s2.width) / 2, y: imageRect.maxY + bottom * 0.55),
                           withAttributes: smallAttrs)
            }

            if style == .contactSheet {
                // Red grease-pencil selector mark.
                UIColor(red: 0.95, green: 0.22, blue: 0.18, alpha: 0.9).setStroke()
                let path = UIBezierPath(ovalIn: CGRect(x: outW - side * 1.5, y: outH - bottom * 0.78,
                                                       width: side * 0.9, height: bottom * 0.5))
                path.lineWidth = max(2, side * 0.11)
                path.stroke()
            }

            if style == .cinestill {
                let key = "K 12A  01  ▸" as NSString
                let size = key.size(withAttributes: smallAttrs)
                key.draw(at: CGPoint(x: (outW - size.width) / 2, y: top * 0.18),
                         withAttributes: smallAttrs)
            }
            _ = cg
        }
        return out.cgImage ?? image
    }

    static func dateStampString(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "'%02d %02d %02d",
                      (parts.year ?? 2000) % 100, parts.month ?? 1, parts.day ?? 1)
    }
}

/// Lightweight on-screen mirror of the export rebate, drawn over the editor
/// canvas so the framed look is visible before exporting.
struct FilmFramePreview: View {
    let style: FilmRebateStyle
    let whiteBorder: Bool
    let plaque: Bool
    let filmName: String

    var body: some View {
        GeometryReader { geo in
            let unit = min(geo.size.width, geo.size.height)
            let m = max(10, unit * 0.045)
            let band = max(8, unit * 0.032)
            if whiteBorder || plaque {
                ZStack(alignment: .bottomLeading) {
                    Rectangle()
                        .strokeBorder(Color(white: 0.97), lineWidth: m)
                    if plaque {
                        Text(filmName)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color(white: 0.16))
                            .padding(.leading, m + 4)
                            .padding(.bottom, m * 0.45)
                    }
                }
                .allowsHitTesting(false)
            } else if style != .off {
                ZStack(alignment: .bottomLeading) {
                    Rectangle()
                        .strokeBorder(Color(white: 0.04), lineWidth: band)
                    Text(style == .polaroid ? "ONE PHOTO · POLAROID" : style.label)
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(style.ink)
                        .padding(.leading, band * 0.5)
                        .padding(.bottom, max(2, band * 0.15))
                }
                .allowsHitTesting(false)
            }
        }
    }
}
