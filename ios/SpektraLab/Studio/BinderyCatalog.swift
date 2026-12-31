//  BinderyCatalog.swift — the catalogue behind the bindery studio: frame
//  cards, collage papers / grounds / hands, and photo-book editions.
//
//  Layout numbers are shares of the output width, carried over from the
//  Android suite's catalogues (FolioCatalog / CollageArt), so a preview and
//  the saved file are the same drawing at two scales. Colours are 0xRRGGBB
//  integers rather than UIColors so a whole job can cross an actor boundary
//  without ceremony.

import Foundation
import CoreGraphics
import UIKit

// MARK: - 照片边框

struct BinderyFrameSpec: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

enum BinderyFrameCatalog {
    static let all: [BinderyFrameSpec] = [
        BinderyFrameSpec(id: "galleryWhite", name: "画廊白"),
        BinderyFrameSpec(id: "galleryBlack", name: "画廊黑"),
        BinderyFrameSpec(id: "plaque", name: "墙铭牌"),
        BinderyFrameSpec(id: "filmstrip", name: "135 底片条"),
        BinderyFrameSpec(id: "instant", name: "拍立得"),
        BinderyFrameSpec(id: "postcard", name: "明信片"),
        BinderyFrameSpec(id: "deckle", name: "毛边相纸"),
    ]

    static func by(id: String) -> BinderyFrameSpec {
        all.first { $0.id == id } ?? all[0]
    }
}

// MARK: - 拼图

enum BinderySurface: String, Sendable {
    case gloss, matte, linen, fibre, grain

    var label: String {
        switch self {
        case .gloss: return "光面"
        case .matte: return "亚光"
        case .linen: return "亚麻"
        case .fibre: return "纸纹"
        case .grain: return "颗粒"
        }
    }
}

struct BinderyPaperOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    /// margins as shares of the print's own width: top, side, bottom.
    let top: CGFloat
    let side: CGFloat
    let bottom: CGFloat
    /// the print's own window aspect (height / width), or nil for "photo's own".
    let window: CGFloat?
    let color: UInt32
    let surface: BinderySurface
}

enum BinderyPaperCatalog {
    static let all: [BinderyPaperOption] = [
        BinderyPaperOption(id: "card", name: "白卡", top: 0.15, side: 0.09, bottom: 0.19,
                           window: nil, color: 0xf1ede4, surface: .linen),
        BinderyPaperOption(id: "thin", name: "细边", top: 0.035, side: 0.035, bottom: 0.035,
                           window: nil, color: 0xfbfaf7, surface: .matte),
        BinderyPaperOption(id: "instant", name: "拍立得", top: 0.06, side: 0.06, bottom: 0.24,
                           window: nil, color: 0xf7f6f1, surface: .matte),
        BinderyPaperOption(id: "film", name: "135 底片", top: 0, side: 0, bottom: 0,
                           window: nil, color: 0x151311, surface: .gloss),
        BinderyPaperOption(id: "mount", name: "幻灯片", top: 0.13, side: 0.13, bottom: 0.13,
                           window: nil, color: 0xdcd8cf, surface: .matte),
        BinderyPaperOption(id: "postcard", name: "明信片", top: 0.055, side: 0.055, bottom: 0.28,
                           window: nil, color: 0xf2ecdd, surface: .fibre),
        BinderyPaperOption(id: "deckle", name: "毛边相纸", top: 0.065, side: 0.065, bottom: 0.065,
                           window: nil, color: 0xf4f0e6, surface: .fibre),
        BinderyPaperOption(id: "bare", name: "无边", top: 0, side: 0, bottom: 0,
                           window: nil, color: 0x000000, surface: .gloss),
    ]

    static func by(id: String) -> BinderyPaperOption {
        all.first { $0.id == id } ?? all[0]
    }
}

struct BinderyGroundOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let light: UInt32
    let dark: UInt32
}

enum BinderyGroundCatalog {
    static let all: [BinderyGroundOption] = [
        BinderyGroundOption(id: "auto", name: "照片色", light: 0, dark: 0),
        BinderyGroundOption(id: "graphite", name: "石墨", light: 0x6b6d6e, dark: 0x1d1e1f),
        BinderyGroundOption(id: "warm", name: "暖棕", light: 0xa06a45, dark: 0x2a211c),
        BinderyGroundOption(id: "mist", name: "雾蓝", light: 0x7f939c, dark: 0x2b3337),
        BinderyGroundOption(id: "olive", name: "橄榄", light: 0x7b7a5c, dark: 0x24241b),
        BinderyGroundOption(id: "night", name: "夜", light: 0x2e2e32, dark: 0x060607),
        BinderyGroundOption(id: "cream", name: "米白", light: 0xf1ece2, dark: 0xc9c1b2),
    ]

    static func by(id: String) -> BinderyGroundOption {
        all.first { $0.id == id } ?? all[0]
    }
}

struct BinderyHandOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

enum BinderyHandCatalog {
    static let all: [BinderyHandOption] = [
        BinderyHandOption(id: "chalk", name: "粉笔"),
        BinderyHandOption(id: "marker", name: "马克笔"),
        BinderyHandOption(id: "script", name: "手写"),
        BinderyHandOption(id: "type", name: "打字机"),
        BinderyHandOption(id: "serif", name: "衬线"),
    ]

    static func by(id: String) -> BinderyHandOption {
        all.first { $0.id == id } ?? all[0]
    }

    static let inks: [UInt32] = [
        0xf5f2ea, 0x1c1c1e, 0xffd60a, 0xe0623a, 0x6fa8dc, 0xb5d99c, 0xe9a3b5,
    ]
}

/// A collage board layout: one slot rectangle per photo, shares of the board,
/// plus each print's small tilt in degrees (fixed, so the drawing is stable).
struct BinderyCollageLayout: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let slots: [CGRect]
    let tilts: [Double]

    func clamped() -> BinderyCollageLayout {
        BinderyCollageLayout(id: id, name: name,
                             slots: Array(slots.prefix(BinderyCollageLayout.maxPhotos)),
                             tilts: Array(tilts.prefix(BinderyCollageLayout.maxPhotos)))
    }

    static let maxPhotos = 8

    static let all: [BinderyCollageLayout] = [
        BinderyCollageLayout(id: "single", name: "独版", count: 1,
                             slots: [.init(x: 0.16, y: 0.10, width: 0.68, height: 0.76)],
                             tilts: [-1.4]),
        BinderyCollageLayout(id: "stack2", name: "双联 · 上下", count: 2,
                             slots: [.init(x: 0.14, y: 0.06, width: 0.58, height: 0.42),
                                     .init(x: 0.24, y: 0.50, width: 0.54, height: 0.42)],
                             tilts: [-2.2, 2.6]),
        BinderyCollageLayout(id: "side2", name: "双联 · 左右", count: 2,
                             slots: [.init(x: 0.07, y: 0.12, width: 0.40, height: 0.68),
                                     .init(x: 0.52, y: 0.16, width: 0.40, height: 0.64)],
                             tilts: [1.8, -2.4]),
        BinderyCollageLayout(id: "row3", name: "三联横排", count: 3,
                             slots: [.init(x: 0.06, y: 0.10, width: 0.28, height: 0.66),
                                     .init(x: 0.36, y: 0.16, width: 0.28, height: 0.62),
                                     .init(x: 0.66, y: 0.09, width: 0.28, height: 0.68)],
                             tilts: [-1.6, 0.8, 2.2]),
        BinderyCollageLayout(id: "oneBigTwo", name: "一大二小", count: 3,
                             slots: [.init(x: 0.08, y: 0.07, width: 0.48, height: 0.78),
                                     .init(x: 0.60, y: 0.12, width: 0.33, height: 0.35),
                                     .init(x: 0.60, y: 0.52, width: 0.33, height: 0.35)],
                             tilts: [-0.9, 2.8, -2.6]),
        BinderyCollageLayout(id: "grid4", name: "四宫格", count: 4,
                             slots: [.init(x: 0.07, y: 0.07, width: 0.41, height: 0.40),
                                     .init(x: 0.52, y: 0.10, width: 0.41, height: 0.40),
                                     .init(x: 0.09, y: 0.52, width: 0.41, height: 0.40),
                                     .init(x: 0.54, y: 0.55, width: 0.41, height: 0.40)],
                             tilts: [-1.2, 1.6, 2.0, -2.2]),
        BinderyCollageLayout(id: "mosaic5", name: "五图马赛克", count: 5,
                             slots: [.init(x: 0.05, y: 0.05, width: 0.55, height: 0.46),
                                     .init(x: 0.63, y: 0.05, width: 0.32, height: 0.21),
                                     .init(x: 0.63, y: 0.30, width: 0.32, height: 0.21),
                                     .init(x: 0.05, y: 0.55, width: 0.34, height: 0.30),
                                     .init(x: 0.42, y: 0.55, width: 0.53, height: 0.30)],
                             tilts: [-0.8, 1.9, -2.4, 2.1, 0.6]),
        BinderyCollageLayout(id: "grid6", name: "六宫格", count: 6,
                             slots: [.init(x: 0.06, y: 0.06, width: 0.42, height: 0.27),
                                     .init(x: 0.52, y: 0.06, width: 0.42, height: 0.27),
                                     .init(x: 0.06, y: 0.37, width: 0.42, height: 0.27),
                                     .init(x: 0.52, y: 0.37, width: 0.42, height: 0.27),
                                     .init(x: 0.06, y: 0.68, width: 0.42, height: 0.27),
                                     .init(x: 0.52, y: 0.68, width: 0.42, height: 0.27)],
                             tilts: [-1.0, 1.0, 1.4, -1.6, 0.8, -0.8]),
    ]

    static func by(id: String) -> BinderyCollageLayout {
        all.first { $0.id == id } ?? all[0]
    }
}

private extension BinderyCollageLayout {
    init(id: String, name: String, count: Int,
         slots: [CGRect], tilts: [Double]) {
        self.init(id: id, name: name,
                  slots: Array(slots.prefix(count)),
                  tilts: Array(tilts.prefix(count)))
    }
}

// MARK: - 照片书

struct BinderyEdition: Identifiable, Equatable, Sendable {
    let id: String
    let number: Int
    let title: String
    let section: String
    let cover: UInt32
    let ink: UInt32
    let paper: UInt32
    let colors: [UInt32]
    /// aperture die: rect / dome / oval / arch / leaf / corner
    let die: String
    /// plate mark: none / silver / banks / orbit
    let mark: String
    let heading: Bool
    let leaves: [String]

    func leaf(_ page: Int) -> String {
        leaves.isEmpty ? "window" : leaves[page % leaves.count]
    }
}

enum BinderyEditionCatalog {
    /// one leaf recipe per page, ported from the Android studio's 27 recipes.
    static let allLeaves: [String] = [
        "bleed", "window", "horizon", "float", "portrait", "cinema", "column",
        "island", "diptych", "sequence", "uneven", "slant", "negative", "stack",
        "hero", "proof", "cluster", "mosaic", "roundel", "folding", "scroll",
        "panorama", "ribbon", "letter", "pair", "memento",
    ]

    static func capacity(of leaf: String) -> Int {
        switch leaf {
        case "pair", "memento", "diptych", "uneven", "slant", "negative", "stack": return 2
        case "folding", "ribbon", "sequence", "hero": return 3
        case "cluster": return 4
        case "mosaic": return 5
        case "proof": return 6
        default: return 1
        }
    }

    private struct SectionSeed {
        let section: String
        let titles: [String]
        let palettes: [[UInt32]]   // [cover, ink, paper, c0, c1, c2, c3, c4]
        let dies: [String]
        let marks: [String]
        let headings: [Bool]
    }

    private static let sections: [SectionSeed] = [
        SectionSeed(section: "旅行", titles: ["环球三周", "海岸线", "夜车"],
                    palettes: [[0x1d3a5f, 0xf5f2ea, 0xfbfaf7, 0x2f4a6d, 0x9aa7b8, 0x1d3a5f, 0xb48a5c, 0x6e2a2e],
                               [0x274046, 0xf1ece2, 0xf4f0e6, 0x3f5640, 0x7f939c, 0x274046, 0xa06a45, 0x2a211c],
                               [0x14131a, 0xe9e4d8, 0x151311, 0x1c1c1e, 0x6b6d6e, 0x14131a, 0xd98a3a, 0x2b3337]],
                    dies: ["rect", "arch", "dome"], marks: ["silver", "banks", "none"],
                    headings: [false, true, false]),
        SectionSeed(section: "东方", titles: ["纸灯笼", "墨与雪", "南方的庭院"],
                    palettes: [[0x8c2f31, 0xf5f2ea, 0xf6f1e6, 0x8c2f31, 0x2b2b2d, 0xb48a5c, 0x6e2a2e, 0x3a3530],
                               [0x17171a, 0xf1ece2, 0xfbfaf7, 0x1c1c1e, 0x6b6d6e, 0x17171a, 0xe0623a, 0x9a9a96],
                               [0x35514a, 0xf5f2ea, 0xf4f0e6, 0x3f5640, 0x7b7a5c, 0x35514a, 0xb48a5c, 0x2a211c]],
                    dies: ["dome", "rect", "leaf"], marks: ["banks", "none", "silver"],
                    headings: [false, true, false]),
        SectionSeed(section: "自然", titles: ["苔原", "季风", "河的源头"],
                    palettes: [[0x3f5640, 0xf5f2ea, 0xfbfaf7, 0x3f5640, 0x7b7a5c, 0x9a9a96, 0xa06a45, 0x2a211c],
                               [0x2b3a44, 0xf1ece2, 0xf4f0e6, 0x2f4a6d, 0x7f939c, 0x2b3a44, 0xb48a5c, 0x6e2a2e],
                               [0x24241b, 0xe9e4d8, 0xf6f1e6, 0x7b7a5c, 0x3f5640, 0x24241b, 0xa06a45, 0x9a9a96]],
                    dies: ["leaf", "oval", "rect"], marks: ["none", "orbit", "silver"],
                    headings: [true, false, false]),
        SectionSeed(section: "纪念", titles: ["外婆的相册", "旧居", "二十岁"],
                    palettes: [[0x6e2a2e, 0xf5f2ea, 0xf1ede4, 0x6e2a2e, 0xb48a5c, 0xe9c9c4, 0x9a9a96, 0x2b2b2d],
                               [0xb48a5c, 0x2b2b2d, 0xf6f1e6, 0xa06a45, 0x6e2a2e, 0xb48a5c, 0x2a211c, 0x1c1c1e],
                               [0xe9c9c4, 0x1c1c1e, 0xfbfaf7, 0xe9c9c4, 0x6e2a2e, 0xb48a5c, 0x9a9a96, 0x2b2b2d]],
                    dies: ["dome", "corner", "oval"], marks: ["banks", "silver", "none"],
                    headings: [true, false, true]),
        SectionSeed(section: "日常", titles: ["窗边的下午", "菜市场", "慢车"],
                    palettes: [[0xf1ece2, 0x1c1c1e, 0xfbfaf7, 0xb48a5c, 0x9a9a96, 0xf1ece2, 0x3f5640, 0x6e2a2e],
                               [0x2f4a6d, 0xf5f2ea, 0xf4f0e6, 0x7f939c, 0x2f4a6d, 0x9aa7b8, 0xa06a45, 0x2a211c],
                               [0x3a3530, 0xf1ece2, 0xf6f1e6, 0x6b6d6e, 0x3a3530, 0x9a9a96, 0xb48a5c, 0x1c1c1e]],
                    dies: ["rect", "dome", "arch"], marks: ["none", "banks", "silver"],
                    headings: [false, true, false]),
        SectionSeed(section: "画册", titles: ["银盐", "一次画册", "光的工作"],
                    palettes: [[0x111114, 0xe9e4d8, 0x151311, 0x1c1c1e, 0x6b6d6e, 0x111114, 0xd98a3a, 0x2b3337],
                               [0xfbfaf7, 0x1c1c1e, 0xfbfaf7, 0x1c1c1e, 0x9a9a96, 0xfbfaf7, 0x2b2b2d, 0x6e2a2e],
                               [0x1d1e1f, 0xf5f2ea, 0xf4f0e6, 0x6b6d6e, 0x1d1e1f, 0x9a9a96, 0xb48a5c, 0x2f4a6d]],
                    dies: ["rect", "corner", "rect"], marks: ["silver", "none", "orbit"],
                    headings: [false, false, true]),
        SectionSeed(section: "城市", titles: ["十字路口", "霓虹与雨", "天台"],
                    palettes: [[0x2b2b2d, 0xf5f2ea, 0xf4f0e6, 0x2b2b2d, 0x6b6d6e, 0xffd60a, 0x2f4a6d, 0xe0623a],
                               [0x10131a, 0xe9e4d8, 0x151311, 0x2f4a6d, 0xe0623a, 0x10131a, 0xffd60a, 0x9a9a96],
                               [0x7f939c, 0xf5f2ea, 0xfbfaf7, 0x7f939c, 0x2f4a6d, 0x9aa7b8, 0x2b2b2d, 0xb48a5c]],
                    dies: ["dome", "rect", "arch"], marks: ["orbit", "banks", "none"],
                    headings: [true, false, false]),
        SectionSeed(section: "实验", titles: ["负空间", "二重奏", "拆散的时间"],
                    palettes: [[0xfbfaf7, 0x1c1c1e, 0xfbfaf7, 0xe0623a, 0x1c1c1e, 0xfbfaf7, 0xffd60a, 0x9a9a96],
                               [0x151311, 0xd98a3a, 0x151311, 0xd98a3a, 0xf5f2ea, 0x151311, 0xe0623a, 0x6b6d6e],
                               [0x2a211c, 0xf5f2ea, 0xf1ede4, 0xa06a45, 0x2a211c, 0xb48a5c, 0x6e2a2e, 0x9a9a96]],
                    dies: ["leaf", "oval", "corner"], marks: ["none", "silver", "orbit"],
                    headings: [true, false, true]),
    ]

    /// 24 editions: eight sections, three palettes each — a compact cousin of
    /// the upstream 44-edition catalogue.
    static let all: [BinderyEdition] = {
        var out: [BinderyEdition] = []
        for (si, seed) in sections.enumerated() {
            for variant in 0..<3 {
                let number = si * 3 + variant + 1
                let palette = seed.palettes[variant]
                var leaves: [String] = []
                for page in 0..<8 {
                    leaves.append(allLeaves[(si * 5 + variant * 3 + page * 7) % allLeaves.count])
                }
                out.append(BinderyEdition(
                    id: String(format: "%@-%d", seed.section, variant + 1),
                    number: number,
                    title: seed.titles[variant],
                    section: seed.section,
                    cover: palette[0],
                    ink: palette[1],
                    paper: palette[2],
                    colors: Array(palette[3...]),
                    die: seed.dies[variant],
                    mark: seed.marks[variant],
                    heading: seed.headings[variant],
                    leaves: leaves))
            }
        }
        return out
    }()

    static func by(id: String) -> BinderyEdition {
        all.first { $0.id == id } ?? all[0]
    }
}
