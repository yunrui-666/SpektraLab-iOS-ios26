//  PreviewLUTBaker.swift — the viewfinder's film look, baked by the real engine.
//
//  The darkroom's print is produced by the physical engine (measured film and
//  paper profiles, exposure solving, the full spectral pipeline). A hand-tuned
//  approximation can only guess at those curves, so the camera asks the
//  engine itself instead: a 32×32×32 colour cube is laid out as a tiled patch
//  chart, developed through the same open → solve → render path a photograph
//  takes, and read back as a 3D LUT. The viewfinder then shows the engine's
//  own film-and-paper response at 60 fps. This is the same technique the
//  Android build's `LutBaker` uses.
//
//  The chart's patch colours are display-referred sRGB (the same space the
//  camera preview and the developed print are in). They are converted to the
//  engine's input space — linear ProPhoto RGB — before they are handed over,
//  exactly as `ImageDecoder` converts a photograph. The grid itself is uniform
//  in linear light, so the cube holds many more samples in the shadows; the
//  viewfinder undoes that encoding before sampling.

import CoreGraphics
import Foundation

enum PreviewLUTBaker {
    /// Cube edge length: 32³ = 32768 patches, on a 182×182 grid of 8×8 px
    /// patches inside a 1472×1472 chart (182 × 8 = 1456, padded to 1472).
    ///
    /// The grid is uniform in **linear light**: patch index `k` encodes the
    /// linear value `k / 31` as sRGB for the chart, so the cube spends many
    /// more samples on the shadows than a uniform sRGB grid would. The
    /// viewfinder decodes the camera frame back to linear before sampling it.
    static let dimension = 32
    static let grid = 182
    static let patch = 8
    static let chartDimension = 1472

    /// Bump when the chart layout, input conversion or bake parameters change,
    /// so stale cubes on disk are not reused.
    static let cacheVersion = "v2"

    // MARK: - the colour chart

    /// The chart as tightly packed float32 RGB in the engine's input space
    /// (linear ProPhoto RGB), top row first.
    ///
    /// Ordering matches the Metal 3D texture the renderer uploads: r fastest,
    /// then g, then b — so cube index `((b·32 + g)·32 + r)` is patch
    /// `idx = (b·32 + g)·32 + r`.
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
            let fb = Double(linearToSRGB(Float(b) / maxIdx))
            for g in 0..<dimension {
                let fg = Double(linearToSRGB(Float(g) / maxIdx))
                for r in 0..<dimension {
                    let fr = Double(linearToSRGB(Float(r) / maxIdx))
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

    /// Linear light → display sRGB, used to place the linear-light grid points
    /// on the chart.
    static func linearToSRGB(_ c: Float) -> Float {
        let v = min(max(c, 0), 1)
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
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
    /// interleaved RGBA half-float 32³ cube (r fastest, then g, then b),
    /// ready for `FilmViewfinderRenderer.updateFilmLUT(cube:size:)`.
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
            let cx = clampPixel(Int((offset + Float(gx * patch) + Float(patch) * 0.5) * scaleX), max: w - 1)
            let cy = clampPixel(Int((offset + Float(gy * patch) + Float(patch) * 0.5) * scaleY), max: h - 1)
            // Average the clean 3×3 interior so sub-pixel jitter and rounding
            // in the 16-bit render do not leak into the cube. The window stays
            // inside an 8 px patch even if the engine renders the chart
            // slightly downscaled.
            let x0 = max(cx - 1, 0), x1 = min(cx + 1, w - 1)
            let y0 = max(cy - 1, 0), y1 = min(cy + 1, h - 1)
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

    // MARK: - linear grid -> sRGB grid (for Core Image bakes)

    /// Re-sample a cube stored on the linear-light grid onto a uniform sRGB
    /// grid. The viewfinder samples the linear grid in Metal, but the Core
    /// Image bakes (Live Photo stills, bursts, video) take a cube in the
    /// sRGB-encoded domain, so they need the same film response resampled.
    static func srgbGridCube(fromLinearCube cube: [Float16], size n: Int) -> [Float16] {
        guard n >= 2, cube.count == n * n * n * 4 else { return cube }
        let maxIdx = Float(n - 1)
        var out = [Float16](repeating: 0, count: n * n * n * 4)

        func lookup(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
            let x = min(max(r, 0), 1) * maxIdx
            let y = min(max(g, 0), 1) * maxIdx
            let z = min(max(b, 0), 1) * maxIdx
            let x0 = Int(x), y0 = Int(y), z0 = Int(z)
            let x1 = min(x0 + 1, n - 1), y1 = min(y0 + 1, n - 1), z1 = min(z0 + 1, n - 1)
            let fx = x - Float(x0), fy = y - Float(y0), fz = z - Float(z0)
            func at(_ i: Int, _ j: Int, _ k: Int) -> (Float, Float, Float) {
                let p = ((k * n + j) * n + i) * 4
                return (Float(cube[p]), Float(cube[p + 1]), Float(cube[p + 2]))
            }
            var result = (Float(0), Float(0), Float(0))
            for k in 0..<2 {
                let wz = k == 0 ? 1 - fz : fz
                let zz = k == 0 ? z0 : z1
                for j in 0..<2 {
                    let wy = j == 0 ? 1 - fy : fy
                    let yy = j == 0 ? y0 : y1
                    let w = wy * wz
                    let c0 = at(x0, yy, zz)
                    let c1 = at(x1, yy, zz)
                    result.0 += (c0.0 * (1 - fx) + c1.0 * fx) * w
                    result.1 += (c0.1 * (1 - fx) + c1.1 * fx) * w
                    result.2 += (c0.2 * (1 - fx) + c1.2 * fx) * w
                }
            }
            return result
        }

        var outIndex = 0
        for bk in 0..<n {
            let fb = srgbToLinearFloat(Float(bk) / maxIdx)
            for gi in 0..<n {
                let fg = srgbToLinearFloat(Float(gi) / maxIdx)
                for ri in 0..<n {
                    let fr = srgbToLinearFloat(Float(ri) / maxIdx)
                    let v = lookup(fr, fg, fb)
                    out[outIndex] = Float16(min(max(v.0, 0), 1))
                    out[outIndex + 1] = Float16(min(max(v.1, 0), 1))
                    out[outIndex + 2] = Float16(min(max(v.2, 0), 1))
                    out[outIndex + 3] = 1
                    outIndex += 4
                }
            }
        }
        return out
    }

    static func srgbToLinearFloat(_ c: Float) -> Float {
        let v = min(max(c, 0), 1)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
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

private extension PreviewLUTBaker {
    static func clampPixel(_ value: Int, max upper: Int) -> Int {
        Swift.min(Swift.max(value, 0), upper)
    }
}
