//  FolioModel.swift — the photo-book data model, ported from the Android
//  folio studio (Book.kt): bindings, paper and cover stocks, page layouts,
//  photo placement, text styles, the book itself with JSON persistence and
//  the on-disk store of books and photo copies.

import Foundation
import UIKit

// MARK: - enums

enum BookBinding: String, Codable, CaseIterable {
    case cloth, layflat, booklet

    var title: String {
        switch self {
        case .cloth: return "布面精装"
        case .layflat: return "厚页平摊"
        case .booklet: return "骑马钉小志"
        }
    }
    var paperThickness: CGFloat {
        switch self { case .cloth: return 0.18; case .layflat: return 1.02; case .booklet: return 0.12 }
    }
    var boardThickness: CGFloat {
        switch self { case .cloth: return 2.8; case .layflat: return 2.2; case .booklet: return 0.42 }
    }
    var flex: CGFloat {
        switch self { case .cloth: return 1.38; case .layflat: return 0.21; case .booklet: return 1.75 }
    }
    var gutterStrength: CGFloat {
        switch self { case .cloth: return 0.22; case .layflat: return 0.055; case .booklet: return 0.12 }
    }
    var settleTime: CGFloat {
        switch self { case .cloth: return 0.48; case .layflat: return 0.62; case .booklet: return 0.39 }
    }
    var isRigidCover: Bool { self != .booklet }
    func overhang(_ scale: CGFloat) -> CGFloat { scale * (self == .booklet ? 0.9 : 2.1) }

    static func ofRaw(_ s: String?) -> BookBinding {
        switch s?.lowercased() {
        case "layflat": return .layflat
        case "booklet": return .booklet
        default: return .cloth
        }
    }
}

enum BookStyle: String, Codable {
    case ivory, indigo, moss

    var title: String {
        switch self { case .ivory: return "米白画册"; case .indigo: return "蓝调笔记"; case .moss: return "苔绿档案" }
    }
    var paper: UInt32 {
        switch self {
        case .ivory: return 0xfff7f0de
        case .indigo: return 0xffe0e8fa
        case .moss: return 0xffe3ebd4
        }
    }
    var ink: UInt32 {
        switch self {
        case .ivory: return 0xff3d2e1f
        case .indigo: return 0xff293b70
        case .moss: return 0xff294229
        }
    }
    var mono: Bool { self == .indigo }
}

enum Surface: String, Codable, CaseIterable {
    case limestone, walnut, graphite

    var title: String {
        switch self { case .limestone: return "灰砂"; case .walnut: return "暖木"; case .graphite: return "炭灰" }
    }
    var light: UInt32 {
        switch self { case .limestone: return 0xffe0d9cc; case .walnut: return 0xffb38a61; case .graphite: return 0xff636e6e }
    }
    var dark: UInt32 {
        switch self { case .limestone: return 0xffa89c8a; case .walnut: return 0xff6e4a30; case .graphite: return 0xff333b3d }
    }
}

enum PaperMaterial: String, Codable, CaseIterable {
    case matte, gloss, cotton

    var title: String {
        switch self { case .matte: return "胶版纸"; case .gloss: return "缎面相纸"; case .cotton: return "厚卡哑光" }
    }
    var thicknessMm: CGFloat {
        switch self { case .matte: return 0.19; case .gloss: return 0.27; case .cotton: return 1.02 }
    }
    var flexibility: CGFloat {
        switch self { case .matte: return 0.96; case .gloss: return 0.68; case .cotton: return 0.16 }
    }
}

enum CoverMaterial: String, Codable, CaseIterable {
    case cloth, paper

    var title: String {
        switch self { case .cloth: return "亚麻布面"; case .paper: return "哑光纸板" }
    }
}

enum CoverLayout: String, Codable, CaseIterable {
    case template, text, full

    var title: String {
        switch self { case .template: return "跟随模板"; case .text: return "纯文字"; case .full: return "满版照片" }
    }
}

enum Finish: String, Codable { case square, rounded, whiteBorder }

enum PhotoEdge: String, Codable {
    case original, rounded, soft, pressed, wash

    var title: String {
        switch self {
        case .original: return "原样"; case .rounded: return "圆边"; case .soft: return "柔边"
        case .pressed: return "压印"; case .wash: return "晕染"
        }
    }
}

enum TextAlign: String, Codable { case left, center, right }
enum TextFont: String, Codable {
    case serif, sans, round, mono, hand
    var family: String {
        switch self {
        case .serif: return "serif"; case .sans: return "sans"; case .round: return "round"
        case .mono: return "mono"; case .hand: return "hand"
        }
    }
}
enum TextWeight: String, Codable {
    case light, regular, medium, bold
    var value: CGFloat {
        switch self { case .light: return 300; case .regular: return 400; case .medium: return 500; case .bold: return 700 }
    }
}
enum TextBack: String, Codable { case none, paper, ink }

enum PageLayout: String, Codable, CaseIterable {
    case grid, feature, band, matted, edition

    var title: String {
        switch self {
        case .grid: return "网格"; case .feature: return "主图"; case .band: return "横排"
        case .matted: return "留白"; case .edition: return "模板"
        }
    }

    func frames(_ count: Int, _ area: CGRect, _ gap: CGFloat) -> [CGRect] {
        if count <= 0 { return [] }
        switch self {
        case .grid, .matted, .edition:
            let columns = count == 1 ? 1 : (count <= 4 ? 2 : 3)
            let rows = (count + columns - 1) / columns
            let h = (area.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
            var out: [CGRect] = []
            for row in 0..<rows {
                let items = min(columns, count - row * columns)
                let w = (area.width - CGFloat(items - 1) * gap) / CGFloat(items)
                for col in 0..<items {
                    out.append(CGRect(x: area.minX + CGFloat(col) * (w + gap),
                                      y: area.minY + CGFloat(row) * (h + gap),
                                      width: w, height: h))
                }
            }
            return out
        case .feature:
            if count <= 1 { return [area] }
            let main = CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height * 0.61)
            let rest = CGRect(x: area.minX, y: main.maxY + gap, width: area.width, height: area.maxY - (main.maxY + gap))
            return [main] + PageLayout.grid.frames(count - 1, rest, gap)
        case .band:
            let rows = min(3, count)
            let h = (area.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
            var out: [CGRect] = []
            for row in 0..<rows {
                let items = count / rows + (row < count % rows ? 1 : 0)
                let w = (area.width - CGFloat(items - 1) * gap) / CGFloat(items)
                for col in 0..<items {
                    out.append(CGRect(x: area.minX + CGFloat(col) * (w + gap),
                                      y: area.minY + CGFloat(row) * (h + gap),
                                      width: w, height: h))
                }
            }
            return out
        }
    }
}

// MARK: - placement & text

struct Placement: Codable, Equatable {
    var scale: CGFloat = 1
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rotation: CGFloat = 0

    var isDefault: Bool { self == Placement() }
}

struct TextStyle: Codable {
    var placement: Placement = Placement()
    var color: UInt32? = nil
    var align: TextAlign = .left
    var bold: Bool = false
    var font: TextFont? = nil
    var size: CGFloat = 1
    var weight: TextWeight? = nil
    var italic: Bool = false
    var tracking: CGFloat = 0
    var leading: CGFloat = 1
    var back: TextBack = .none
}

struct TextBox: Codable, Identifiable {
    var text: String = ""
    var style: TextStyle = TextStyle(align: .center)
    var id: String = UUID().uuidString
}

// MARK: - photos & pages

struct BookPhoto: Codable, Identifiable {
    var image: String = UUID().uuidString
    var zoom: CGFloat = 1
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rotation: CGFloat = 0
    var placement: Placement = Placement()
    var finish: Finish = .square
    var opacity: CGFloat = 1
    var id: String = UUID().uuidString
    var edge: PhotoEdge = .original
    var edgeAmount: CGFloat = 0.56

    mutating func copyStyle(from o: BookPhoto) {
        zoom = o.zoom; x = o.x; y = o.y; rotation = o.rotation
        placement = o.placement; finish = o.finish; opacity = o.opacity
        edge = o.edge; edgeAmount = o.edgeAmount
    }
}

struct BookPage: Codable, Identifiable {
    var caption: String = ""
    var layout: PageLayout = .grid
    var paper: BookStyle? = nil
    var paperColor: UInt32? = nil
    var captionStyle: TextStyle = TextStyle()
    var photos: [BookPhoto] = []
    var id: String = UUID().uuidString
    var autoLeaf: String? = nil
    var texts: [TextBox] = []
    var material: PaperMaterial? = nil
}

// MARK: - book

struct PhotoBook: Codable, Identifiable {
    var title: String = "未命名照片书"
    var subtitle: String = ""
    var style: BookStyle = .ivory
    var cover: BookPhoto? = nil
    var pages: [BookPage] = []
    var edited: Date = Date()
    var id: String = UUID().uuidString

    var editionID: String? = nil
    var coverArtRevision: Int? = 2
    var showCoverMarks: Bool = true
    var showFooters: Bool = true
    var coverLayout: CoverLayout = .template
    var templateKind: String = "gallery"
    var coverTexts: [TextBox] = []
    var material: PaperMaterial = .matte
    var coverMaterial: CoverMaterial = .cloth
    var binding: BookBinding = .cloth
    var surface: Surface = .limestone
    var coverColor: UInt32? = nil
    var paperColor: UInt32? = nil
    var inkColor: UInt32? = nil
    var deskColor: UInt32? = nil
    var titleStyle: TextStyle = TextStyle()
    var subtitleStyle: TextStyle = TextStyle()

    var edition: FolioEdition? { FolioCatalog.get(editionID) }

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "未命名照片书" : t
    }

    var coverPaper: UInt32 {
        if let c = coverColor { return c }
        if let e = edition, e.colors.count > 0 { return e.colors[0] }
        return style.paper
    }

    var coverInk: UInt32 {
        if let c = coverColor { return Self.contrastInk(c) }
        if let e = edition, e.colors.count > 1 { return e.colors[1] }
        return style.ink
    }

    static func contrastInk(_ argb: UInt32) -> UInt32 {
        let r = CGFloat((argb >> 16) & 0xff) / 255
        let g = CGFloat((argb >> 8) & 0xff) / 255
        let b = CGFloat(argb & 0xff) / 255
        func lin(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        return lum < 0.18 ? 0xffffffff : 0xff000000
    }

    func paper(_ p: BookPage) -> UInt32 {
        if let c = p.paperColor { return c }
        if let pp = p.paper { return pp.paper }
        if let c = paperColor { return c }
        if let e = edition { return e.paper }
        return style.paper
    }

    func ink(_ p: BookPage) -> UInt32 {
        if let c = inkColor { return c }
        if let c = p.paperColor { return Self.contrastInk(c) }
        if p.paper == nil, let c = paperColor { return Self.contrastInk(c) }
        return (p.paper ?? style).ink
    }

    func material(_ p: BookPage) -> PaperMaterial { p.material ?? material }

    mutating func installEdition(_ t: FolioEdition, reflow: Bool = true) {
        editionID = t.id
        coverArtRevision = 2
        if reflow {
            for i in pages.indices {
                pages[i].layout = .edition
                pages[i].autoLeaf = nil
            }
        }
        binding = t.binding
        coverMaterial = binding == .cloth ? .cloth : .paper
        switch t.font.lowercased() {
        case "mono": titleStyle.font = .mono
        case "sans": titleStyle.font = .sans
        case "round": titleStyle.font = .round
        case "hand": titleStyle.font = .hand
        default: titleStyle.font = .serif
        }
        switch t.align.lowercased() {
        case "left": titleStyle.align = .left
        case "right": titleStyle.align = .right
        default: titleStyle.align = .center
        }
        titleStyle.tracking = t.tracking
    }
}

// MARK: - sample photos

enum FolioSamples {
    static let names: [String] = [
        "Coast", "Lake", "Ridge", "Road", "Room", "city",
        "cliff", "earthrise", "light", "shore", "surge", "tide",
    ]
}

// MARK: - store

/// The bookshelf on disk: books.json plus a copy of every photo at most 2600 px.
@MainActor
final class FolioStore {
    static let shared = FolioStore()

    let root: URL
    let imagesDir: URL
    private let indexURL: URL
    private(set) var books: [PhotoBook] = []
    private var cache: [String: UIImage] = [:]

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("folio", isDirectory: true)
        imagesDir = root.appendingPathComponent("images", isDirectory: true)
        indexURL = root.appendingPathComponent("books.json")
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([PhotoBook].self, from: data) else {
            books = []
            return
        }
        books = decoded
    }

    private func write() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        if let data = try? enc.encode(books) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    func save(_ book: PhotoBook) {
        var latest = book
        latest.edited = Date()
        var revised = [latest]
        revised.append(contentsOf: books.filter { $0.id != book.id })
        books = revised
        write()
    }

    func remove(_ id: String) {
        books.removeAll { $0.id == id }
        write()
        // clean up photo copies no book uses any more
        var used = Set<String>()
        for b in books {
            if let c = b.cover { used.insert(c.image) }
            for p in b.pages { for ph in p.photos { used.insert(ph.image) } }
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil) {
            for f in files {
                let stem = f.deletingPathExtension().lastPathComponent
                if !used.contains(stem), !stem.hasPrefix("asset-") {
                    try? FileManager.default.removeItem(at: f)
                }
            }
        }
    }

    func file(for image: String) -> URL {
        imagesDir.appendingPathComponent("\(image).jpg")
    }

    /// Copy a photo into the book's own store (at most 2600 px, JPEG).
    func importImage(_ ui: UIImage) -> BookPhoto? {
        let maxEdge: CGFloat = 2600
        let w = ui.size.width, h = ui.size.height
        let k = min(1, maxEdge / max(w, h))
        let size = CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            ui.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = resized.jpegData(compressionQuality: 0.92) else { return nil }
        let photo = BookPhoto()
        try? data.write(to: file(for: photo.image), options: .atomic)
        cache[photo.image] = resized
        return photo
    }

    /// A bundled sample photo as a book photo.
    func sample(_ name: String) -> BookPhoto {
        let key = "asset-\(name)"
        let dest = file(for: key)
        if !FileManager.default.fileExists(atPath: dest.path),
           let src = Bundle.main.url(forResource: name, withExtension: "jpg") {
            try? FileManager.default.copyItem(at: src, to: dest)
        }
        return BookPhoto(image: key)
    }

    /// The stored copy of an image at most `edge` px on its long side.
    func image(_ image: String, edge: CGFloat = 900) -> UIImage? {
        let key = "\(image)@\(Int(edge))"
        if let c = cache[key] { return c }
        var loaded: UIImage?
        if image.hasPrefix("sample_") {
            let name = String(image.dropFirst("sample_".count))
            if FolioSamples.names.contains(name) {
                loaded = UIImage(named: name) ?? loadBundled(name)
            }
        } else {
            let url = file(for: image)
            if let data = try? Data(contentsOf: url) {
                loaded = UIImage(data: data)
            }
        }
        guard var ui = loaded else { return nil }
        let w = ui.size.width, h = ui.size.height
        let k = edge / max(w, h)
        if k < 1 {
            let size = CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            ui = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                ui.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        cache[key] = ui
        return ui
    }

    private func loadBundled(_ name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "jpg"),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }
}
