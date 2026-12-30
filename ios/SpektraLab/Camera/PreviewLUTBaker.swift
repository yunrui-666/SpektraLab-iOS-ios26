//  PreviewLUTBaker.swift — the viewfinder's film look, baked by the real engine.
//
//  The darkroom's print is produced by the physical engine (measured film and
//  paper profiles, exposure solving, the full spectral pipeline). A hand-tuned
//  approximation can only guess at those curves, so the camera asks the
//  engine itself instead: a 17×17×17 colour cube is laid out as a tiled patch
//  chart, developed through the same open → solve → render path a photograph
//  takes, and read back as a 3D LUT. The viewfinder then shows the engine's
//  own film-and-paper response at 30 fps. This is the same technique the
//  Android build's `LutBaker` uses.
//
//  The chart's patch colours are display-referred sRGB (the same space the
//  camera preview and the developed print are in). They are converted to the
//  engine's input space — linear ProPhoto RGB — before they are handed over,
//  exactly as `ImageDecoder` converts a photograph.

import CoreGraphics
import Foundation

enum PreviewLUTBaker {
    /// Cube edge length: 17³ = 4913 patches, on a 72×72 grid of 11×11 px
    /// patches inside an 800×800 chart (72 × 11 = 792, padded to 800).
    static let dimension = 17
    static let grid = 72
    static let patch = 11
    static let chartDimension = 800

    /// Bump when the chart layout, input conversion or bake parameters change,
    /// so stale cubes on disk are not reused.
    static let cacheVersion = "v1"

    // MARK: - the colour chart

    /// The chart as tightly packed float32 RGB in the engine's input space
    /// (linear ProPhoto RGB), top row first.
    ///
    /// Ordering matches the Metal 3D texture the renderer uploads: r fastest,
    /// then g, then b — so cube index `((b·17 + g)·17 + r)` is patch
    /// `idx = (b·17 + g)·17 + r`.
    static func chartPixels() -> (data: [Float], width: Int, height: Int) {
        let dim = chartDimension
        let offset = (dim - grid * patch) / 2
        let neutral = linearProPhoto(r: 118.0 / 255.0, g: 118.0 / 255.0, b: 118.0 / 255.0)
        var data = [Float](repeating: 0, count: dim * dim * 3)
        // Neutral 18 % grey ground keeps the engine's exposure solving centred.
        for i in stride(from: 0, to: data.count, by: 3) {
            data[i] = neutral.0
            data[i + 1] = neutral.1
            data[i + 2] = neutral.2
        }

        let maxIdx = Float(dimension - 1)
        var idx = 0
        for b in 0..<dimension {
            let fb = Double(Float(b) / maxIdx)
            for g in 0..<dimension {
                let fg = Double(Float(g) / maxIdx)
                for r in 0..<dimension {
                    let fr = Double(Float(r) / maxIdx)
                    let rgb = linearProPhoto(r: fr, g: fg, b: fb)
                    let gx = idx % grid
                    let gy = idx / grid
                    let x0 = offset + gx * patch
                    let y0 = offset + gy * patch
                    for py in 0..<patch {
                        let row = (y0 + py) * dim
                        for px in 0..<patch {
                            let p = (row + x0 + px) * 3
                            data[p] = rgb.0
                            data[p + 1] = rgb.1
                            data[p + 2] = rgb.2
                        }
                    }
                    idx += 1
                }
            }
        }
        return (data, dim, dim)
    }

    /// sRGB component → linear light.
    private static func srgbToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// Display sRGB → linear ProPhoto RGB (D50), the engine's input space.
    ///
    /// Product of the standard sRGB→XYZ(D65) matrix, the Bradford D65→D50
    /// adaptation and XYZ(D50)→ProPhoto; white maps to (1, 1, 1) and greys
    /// stay neutral.
    private static func linearProPhoto(r: Double, g: Double, b: Double) -> (Float, Float, Float) {
        let lr = srgbToLinear(r)
        let lg = srgbToLinear(g)
        let lb = srgbToLinear(b)
        let pr = 0.5293458 * lr + 0.3300728 * lg + 0.1405813 * lb
        let pg = 0.0983744 * lr + 0.8734610 * lg + 0.0281647 * lb
        let pb = 0.0168832 * lr + 0.1176725 * lg + 0.8654443 * lb
        return (Float(pr), Float(pg), Float(pb))
    }

    // MARK: - reading the developed chart back

    /// Sample the centre of every patch of a developed chart into an
    /// interleaved RGBA half-float 17³ cube (r fastest, then g, then b),
    /// ready for `CameraPreviewRenderer.updateLUT(cube:size:)`.
    static func extractCube(from cgImage: CGImage) -> [Float16]? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn = pixels.withUnsafeMutableBufferPointer { buffer -> Bool in
            guard let base = buffer.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        let dim = dimension
        let scaleX = Float(w) / Float(chartDimension)
        let scaleY = Float(h) / Float(chartDimension)
        let offset = Float(chartDimension - grid * patch) / 2

        var cube = [Float16](repeating: 0, count: dim * dim * dim * 4)
        var out = 0
        var idx = 0
        for _ in 0..<(dim * dim * dim) {
            let gx = idx % grid
            let gy = idx / grid
            let cx = Int((offset + Float(gx * patch) + Float(patch) * 0.5) * scaleX)
                .clamped(to: 0...(w - 1))
            let cy = Int((offset + Float(gy * patch) + Float(patch) * 0.5) * scaleY)
                .clamped(to: 0...(h - 1))
            // Average the clean 5×5 interior so sub-pixel jitter and rounding
            // in the 16-bit render do not leak into the cube.
            let x0 = max(cx - 2, 0), x1 = min(cx + 2, w - 1)
            let y0 = max(cy - 2, 0), y1 = min(cy + 2, h - 1)
            var sumR = 0, sumG = 0, sumB = 0, count = 0
            for py in y0...y1 {
                let row = py * w
                for px in x0...x1 {
                    let p = (row + px) * 4
                    sumR += Int(pixels[p])
                    sumG += Int(pixels[p + 1])
                    sumB += Int(pixels[p + 2])
                    count += 1
                }
            }
            let n = max(count, 1)
            let half = n / 2
            cube[out] = Float16(Float((sumR + half) / n) / 255.0)
            cube[out + 1] = Float16(Float((sumG + half) / n) / 255.0)
            cube[out + 2] = Float16(Float((sumB + half) / n) / 255.0)
            cube[out + 3] = 1
            out += 4
            idx += 1
        }
        return isPlausible(cube) ? cube : nil
    }

    /// A cheap sanity check on a freshly baked cube: neutral greys go in, so
    /// neutral greys must come out (a film print can tint them slightly, but
    /// not turn them red or green) and get lighter monotonically. If the
    /// chart was read flipped or the render came back empty, the diagonal is
    /// scrambled and the bake is rejected in favour of the analytic table.
    static func isPlausible(_ cube: [Float16]) -> Bool {
        let dim = dimension
        let probes = [0, dim / 4, dim / 2, (3 * dim) / 4, dim - 1]
        var previousLuma: Float = -1
        for v in probes {
            let p = ((v * dim + v) * dim + v) * 4
            let r = Float(cube[p])
            let g = Float(cube[p + 1])
            let b = Float(cube[p + 2])
            if max(abs(r - g), max(abs(g - b), abs(r - b))) > 0.18 {
                return false
            }
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if luma < previousLuma - 0.04 {
                return false
            }
            previousLuma = luma
        }
        return true
    }

    // MARK: - disk cache

    private static var cacheDirectory: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory,
                                                  in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("OnePhotoPreviewLUT", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func fileURL(film: String, paper: String) -> URL? {
        let name = "\(cacheVersion)-\(film)-\(paper).cube"
        return cacheDirectory?.appendingPathComponent(name)
    }

    static func loadCachedCube(film: String, paper: String) -> [Float16]? {
        guard let url = fileURL(film: film, paper: paper),
              let data = try? Data(contentsOf: url) else { return nil }
        let count = dimension * dimension * dimension * 4
        guard data.count == count * MemoryLayout<Float16>.size else { return nil }
        let cube: [Float16]? = data.withUnsafeBytes { raw in
            let typed = raw.bindMemory(to: Float16.self)
            guard let base = typed.baseAddress else { return nil }
            return Array(UnsafeBufferPointer(start: base, count: count))
        }
        guard let cube, isPlausible(cube) else { return nil }
        return cube
    }

    static func storeCachedCube(_ cube: [Float16], film: String, paper: String) {
        guard let url = fileURL(film: film, paper: paper) else { return }
        let data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: url, options: .atomic)
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
