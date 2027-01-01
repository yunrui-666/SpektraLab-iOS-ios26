//  FolioCache.swift — shared, thread-safe caches for the photo-book studio.
//
//  1. FolioImageCache decodes photo bitmaps off the main thread with ImageIO
//     downsampling (much cheaper than decoding the full JPEG and redrawing).
//  2. FolioRenderCache keeps rendered page bitmaps keyed by the book's content
//     signature, so unchanged pages are never re-rendered, and pages can be
//     rendered in the background ahead of the reader.

import Foundation
import ImageIO
import UIKit

// MARK: - box for crossing concurrency domains

/// Wraps a UIKit object so it can be handed back from a background render.
struct FolioBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

// MARK: - photo bitmaps

final class FolioImageCache: @unchecked Sendable {
    static let shared = FolioImageCache()

    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 80
        cache.totalCostLimit = 140 * 1024 * 1024
    }

    private var imagesDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("folio", isDirectory: true)
            .appendingPathComponent("images", isDirectory: true)
    }

    /// The stored copy of an image at most `edge` px on its long side.
    func image(_ image: String, edge: CGFloat) -> UIImage? {
        let key = "\(image)@\(Int(edge))" as NSString
        if let c = cache.object(forKey: key) { return c }
        guard let ui = load(image, edge: edge) else { return nil }
        let cost = Int(max(1, ui.size.width) * max(1, ui.size.height) * 4)
        cache.setObject(ui, forKey: key, cost: cost)
        return ui
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private func load(_ image: String, edge: CGFloat) -> UIImage? {
        let url: URL
        if image.hasPrefix("sample_") {
            let name = String(image.dropFirst("sample_".count))
            guard FolioSamples.names.contains(name),
                  let u = Bundle.main.url(forResource: name, withExtension: "jpg") else { return nil }
            url = u
        } else {
            url = imagesDir.appendingPathComponent("\(image).jpg")
        }
        return Self.downsample(url: url, maxEdge: edge)
    }

    /// Decodes only a thumbnail of `maxEdge` px via ImageIO — fast and low memory.
    static func downsample(url: URL, maxEdge: CGFloat) -> UIImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(16, Int(maxEdge)),
        ]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }
}

// MARK: - rendered pages

final class FolioRenderCache: @unchecked Sendable {
    static let shared = FolioRenderCache()

    private let cache = NSCache<NSString, UIImage>()
    private let sigLock = NSLock()
    private var sigMemo: [String: String] = [:]

    private init() {
        cache.countLimit = 120
        cache.totalCostLimit = 110 * 1024 * 1024
    }

    /// FNV-1a over the book's JSON (with the edit timestamp zeroed): every field
    /// that affects how a page draws is part of the signature.
    func removeAll() {
        cache.removeAllObjects()
    }

    static func signature(_ book: PhotoBook) -> String {
        var b = book
        b.edited = Date(timeIntervalSince1970: 0)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(b) else { return book.id }
        var h: UInt64 = 0xcbf29ce484222325
        for byte in data {
            h ^= UInt64(byte)
            h = h &* 0x100000001b3
        }
        return "r1-\(String(h, radix: 16))-\(data.count)"
    }

    private func key(_ sig: String, _ index: Int, _ width: CGFloat) -> String {
        "\(sig)|\(index)|\(Int(width.rounded()))"
    }

    func cached(book: PhotoBook, index: Int, width: CGFloat, signature: String? = nil) -> UIImage? {
        let sig = signature ?? Self.signature(book)
        return cache.object(forKey: key(sig, index, width) as NSString)
    }

    /// Rendered page `index` (0 = cover) at `width` points; safe off the main thread.
    func image(book: PhotoBook, index: Int, width: CGFloat, signature: String? = nil) -> UIImage {
        let sig = signature ?? Self.signature(book)
        let k = key(sig, index, width) as NSString
        if let c = cache.object(forKey: k) { return c }
        let img = FolioArt(book: book).render(index: index, width: width)
        let cost = Int(max(1, img.size.width) * max(1, img.size.height) * 4)
        cache.setObject(img, forKey: k, cost: cost)
        return img
    }

    /// Renders any missing pages in the background so page turns stay smooth.
    func prewarm(book: PhotoBook, indexes: [Int], width: CGFloat) {
        let sig = Self.signature(book)
        for i in indexes where i >= 0 && i <= book.pages.count {
            if cache.object(forKey: key(sig, i, width) as NSString) == nil {
                _ = image(book: book, index: i, width: width, signature: sig)
            }
        }
    }
}
