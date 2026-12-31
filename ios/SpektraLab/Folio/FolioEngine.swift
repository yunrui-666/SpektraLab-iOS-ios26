//  FolioEngine.swift — the physical 3D photo-book engine, ported 1:1 from the
//  Android folio studio (PhotoBookEngine.kt): book proportions, binding physics,
//  gutter curve family, perspective camera + raycast, procedural mesh builder
//  (boards, spine, page blocks, turning leaf) and the studio light matrix.
//  Units are millimetres throughout.

import Foundation
import UIKit

// MARK: - surface optics

struct FolioSurfaceProps {
    var gx: Float
    var gy: Float
    var roughness: Float
    var grazing: Float
}

struct FolioFinish {
    var kind: Int
    var r: Float
    var g: Float
    var b: Float
    var detail: Float = 0
    var cutStock: PaperMaterial? = nil

    var props: FolioSurfaceProps {
        switch kind {
        case FolioEngine.kindLinen: return FolioEngine.coverProps(.cloth)
        case FolioEngine.kindBoard: return FolioEngine.coverProps(.paper)
        case FolioEngine.kindUncoated: return FolioEngine.paperProps(.matte)
        case FolioEngine.kindSatin: return FolioEngine.paperProps(.gloss)
        case FolioEngine.kindMounted: return FolioEngine.paperProps(.cotton)
        case FolioEngine.kindEdge: return FolioEngine.paperProps(cutStock ?? .matte)
        default: return FolioSurfaceProps(gx: 1, gy: 1, roughness: 0.81, grazing: 0.04)
        }
    }

    var cutCode: Float {
        switch cutStock {
        case .some(.gloss): return 1
        case .some(.cotton): return 2
        default: return 0
        }
    }
}

// MARK: - mesh container

struct FolioMeshPart {
    var indexStart: Int
    var indexCount: Int
    var finish: FolioFinish
    var artwork: CGImage?
    var castsShadow: Bool
}

final class FolioMeshBuilder {
    /// 12 floats per vertex: pos(4), normal(4), coords(4)
    private(set) var verts: [Float] = []
    private(set) var idxs: [UInt32] = []
    private(set) var vertexCount: Int = 0
    private(set) var indexCount: Int = 0
    private(set) var parts: [FolioMeshPart] = []

    func reset() {
        verts.removeAll(keepingCapacity: true)
        idxs.removeAll(keepingCapacity: true)
        vertexCount = 0
        indexCount = 0
        parts.removeAll(keepingCapacity: true)
    }

    func emitVertex(px: Float, py: Float, pz: Float,
                    nx: Float, ny: Float, nz: Float,
                    cx: Float, cy: Float, u: Float, v: Float) {
        verts.append(px); verts.append(py); verts.append(pz); verts.append(1)
        verts.append(nx); verts.append(ny); verts.append(nz); verts.append(0)
        verts.append(cx); verts.append(cy); verts.append(u); verts.append(v)
        vertexCount += 1
    }

    func surface(columns: Int, rows: Int, finish: FolioFinish, artwork: CGImage? = nil,
                 castsShadow: Bool = true, point: (Int, Int) -> Void) {
        let base = vertexCount
        let start = indexCount
        for row in 0...rows {
            for col in 0...columns { point(col, row) }
        }
        let w = columns + 1
        for row in 0..<rows {
            for col in 0..<columns {
                let a = UInt32(base + row * w + col)
                let aw = a + UInt32(w)
                idxs.append(a); idxs.append(aw); idxs.append(a + 1)
                idxs.append(a + 1); idxs.append(aw); idxs.append(aw + 1)
            }
        }
        indexCount = idxs.count
        parts.append(FolioMeshPart(indexStart: start, indexCount: indexCount - start,
                                   finish: finish, artwork: artwork, castsShadow: castsShadow))
    }
}

// MARK: - book form (physical parameters)

struct FolioBookForm {
    let binding: BookBinding
    let paper: PaperMaterial
    let totalLeaves: Int
    let board: Float
    let liner: Float
    let overhang: Float
    let caliper: Float
    let blockThickness: Float
    let blockBase: Float
    let closedTop: Float
    let minimumGutter: Float
    let maximumRootAngle: Float
    let stiffness: Float
    let readingCameraHeight: Float

    init(binding: BookBinding, paper: PaperMaterial, totalLeaves: Int) {
        self.binding = binding
        self.paper = paper
        self.totalLeaves = totalLeaves
        board = Float(binding.boardThickness)
        liner = binding == .booklet ? 0.11 : 0.31
        overhang = binding == .booklet ? 0.5 : 2.55
        caliper = Float(paper.thicknessMm)
        let minBlock: Float
        switch binding {
        case .cloth: minBlock = 8
        case .layflat: minBlock = 12
        case .booklet: minBlock = 2.2
        }
        blockThickness = min(26, max(minBlock, Float(max(1, totalLeaves)) * caliper))
        blockBase = FolioEngine.deskClearanceMM + board + liner + FolioEngine.pastedownClearanceMM
        closedTop = blockBase + blockThickness + 0.08 + board
        switch binding {
        case .cloth: minimumGutter = 8; maximumRootAngle = 1.0
        case .layflat: minimumGutter = 2.5; maximumRootAngle = 1.3
        case .booklet: minimumGutter = 6; maximumRootAngle = 0.9
        }
        stiffness = Float(paper.flexibility)
        readingCameraHeight = blockBase + blockThickness * 0.5
    }

    func blockHeight(_ sheets: Int) -> Float {
        let total = Float(max(1, totalLeaves))
        return blockThickness * Float(max(0, sheets)) / total
    }

    func restingFaceHeight(closed: Bool, rightSheets: Int) -> Float {
        closed ? closedTop : blockBase + blockHeight(rightSheets)
    }

    func gutterScale(_ h: Float) -> Float {
        max(minimumGutter, h / si(maximumRootAngle))
    }

    func rootAngle(_ height: Float, _ k: Float) -> Float {
        let target = min(height / max(k, 1e-4), si(1.5))
        var lo: Float = 0
        var hi: Float = 1.5
        for _ in 0..<14 {
            let mid = (lo + hi) * 0.5
            if si(mid) < target { lo = mid } else { hi = mid }
        }
        return (lo + hi) * 0.5
    }

    func excess(_ alpha: Float, _ k: Float) -> Float {
        var sum: Float = 0
        let n = 20
        let span = k * 6
        let ds = span / Float(n)
        for i in 0..<n {
            let s = (Float(i) + 0.5) * ds
            sum += 1 - cosf(alpha * expf(-s / k))
        }
        return sum * ds
    }

    func bend() -> Float {
        let p: Float = 0.12 + 0.42 * stiffness
        return binding == .layflat ? p * 0.35 : p
    }

    private func si(_ x: Float) -> Float {
        let x2 = x * x
        return x * (1 - x2 / 18 * (1 - x2 * 3 / 100 * (1 - x2 * 25 / 1176)))
    }
}

// MARK: - render state

final class FolioRenderState {
    var surface: Surface = .limestone
    var deskColor: UInt32? = nil
    var binding: BookBinding = .cloth
    var coverMaterial: CoverMaterial = .cloth
    var paperMaterial: PaperMaterial = .matte
    var coverColor: UInt32 = 0xfff7f0de
    var paperColor: UInt32 = 0xfff7f0de
    var insetTop: Float = 0
    var insetBottom: Float = 0
    var single: Bool = false
    var totalSheets: Int = 1
    var coverBitmap: CGImage? = nil
    var fromLeft: CGImage? = nil
    var fromRight: CGImage? = nil
    var fromClosed: Bool = false
    var fromLeftSheets: Int = 0
    var fromRightSheets: Int = 0
    var turning: Bool = false
    var toLeft: CGImage? = nil
    var toRight: CGImage? = nil
    var toClosed: Bool = false
    var toLeftSheets: Int = 0
    var toRightSheets: Int = 0
    var progress: Float = 0
    var direction: Int = 1
    var grab: Float = 0.73
    /// Camera elevation blend: 0 = reading (0.90 rad), 1 = overhead editing (1.54 rad).
    var flat: Float = 0

    /// Signature of everything that changes geometry (camera-only glides keep the mesh).
    func meshSignature() -> String {
        var s = "\(ObjectIdentifier(self).hashValue)|\(binding.rawValue)|\(coverMaterial.rawValue)|\(paperMaterial.rawValue)|"
        s += "\(surface.rawValue)|\(deskColor ?? 0)|\(coverColor)|\(paperColor)|\(totalSheets)|\(single)|"
        s += "\(fromClosed)|\(fromLeftSheets)|\(fromRightSheets)|\(turning)|\(toClosed)|\(toLeftSheets)|\(toRightSheets)|"
        s += "\(Int(progress * 2000))|\(direction)|\(Int(grab * 1000))|"
        s += "\(artKey(coverBitmap))|\(artKey(fromLeft))|\(artKey(fromRight))|\(artKey(toLeft))|\(artKey(toRight))"
        return s
    }

    private func artKey(_ img: CGImage?) -> String {
        guard let img = img else { return "-" }
        return "\(UInt(bitPattern: ObjectIdentifier(img).hashValue))x\(img.width)x\(img.height)"
    }
}

// MARK: - engine

enum FolioEngine {
    static let pageWidthMM: Float = 180
    static let pageHeightMM: Float = 240
    static let halfHeightMM: Float = 120
    static let deskClearanceMM: Float = 0.22
    static let pageCornerMM: Float = 2.5
    static let pastedownClearanceMM: Float = 0.05

    static let readingElevation: Float = 0.90
    static let overheadElevation: Float = 1.54

    static let kindDesk = 0
    static let kindLinen = 1
    static let kindBoard = 2
    static let kindUncoated = 3
    static let kindSatin = 4
    static let kindMounted = 5
    static let kindEdge = 6

    static func coverProps(_ m: CoverMaterial) -> FolioSurfaceProps {
        switch m {
        case .cloth: return FolioSurfaceProps(gx: 0.34, gy: 0.27, roughness: 0.64, grazing: 0.26)
        case .paper: return FolioSurfaceProps(gx: 0.21, gy: 0.18, roughness: 0.87, grazing: 0.052)
        }
    }

    static func paperProps(_ m: PaperMaterial) -> FolioSurfaceProps {
        switch m {
        case .matte: return FolioSurfaceProps(gx: 0.17, gy: 0.49, roughness: 0.83, grazing: 0.073)
        case .gloss: return FolioSurfaceProps(gx: 0.072, gy: 0.088, roughness: 0.41, grazing: 0.15)
        case .cotton: return FolioSurfaceProps(gx: 0.12, gy: 0.14, roughness: 0.91, grazing: 0.043)
        }
    }

    static func srgbDecode(_ v: Float) -> Float {
        let c = min(max(v, 0), 1)
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }

    static func srgbToLinear(_ r: Float, _ g: Float, _ b: Float) -> [Float] {
        [srgbDecode(r), srgbDecode(g), srgbDecode(b)]
    }

    static func argbToLinear(_ argb: UInt32) -> [Float] {
        srgbToLinear(Float((argb >> 16) & 0xff) / 255,
                     Float((argb >> 8) & 0xff) / 255,
                     Float(argb & 0xff) / 255)
    }

    static func paperWhiteLinear(_ m: PaperMaterial) -> [Float] {
        switch m {
        case .matte: return srgbToLinear(245 / 255, 241 / 255, 232 / 255)
        case .gloss: return srgbToLinear(244 / 255, 246 / 255, 249 / 255)
        case .cotton: return srgbToLinear(241 / 255, 238 / 255, 232 / 255)
        }
    }

    static func unit(_ v: Float) -> Float { v.isFinite ? min(max(v, 0), 1) : 0 }
    static func blend(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
    static func smoothstep(_ t: Float) -> Float { let x = unit(t); return x * x * (3 - 2 * x) }

    /// BookColor.desk.first — the lighter of the two desk gradient ends.
    static func deskFirst(_ argb: UInt32) -> [Float] {
        let r = Float((argb >> 16) & 0xff) / 255
        let g = Float((argb >> 8) & 0xff) / 255
        let b = Float(argb & 0xff) / 255
        return srgbToLinear(r * 0.86 + 0.14, g * 0.86 + 0.14, b * 0.86 + 0.14)
    }

    // MARK: camera

    static func lookAtColumnMajor(ex: Float, ey: Float, ez: Float,
                                  tx: Float, ty: Float, tz: Float) -> [Float] {
        var bx = ex - tx, by = ey - ty, bz = ez - tz
        let bl = max(sqrtf(bx * bx + by * by + bz * bz), 1e-6)
        bx /= bl; by /= bl; bz /= bl
        var rx = bz, rz = -bx
        let rl = max(sqrtf(rx * rx + rz * rz), 1e-6)
        rx /= rl; rz /= rl
        let ry: Float = 0
        let ux = by * rz - bz * ry
        let uy = bz * rx - bx * rz
        let uz = bx * ry - by * rx
        var out = [Float](repeating: 0, count: 16)
        out[0] = rx; out[1] = ux; out[2] = bx; out[3] = 0
        out[4] = ry; out[5] = uy; out[6] = by; out[7] = 0
        out[8] = rz; out[9] = uz; out[10] = bz; out[11] = 0
        out[12] = -(rx * ex + ry * ey + rz * ez)
        out[13] = -(ux * ex + uy * ey + uz * ez)
        out[14] = -(bx * ex + by * ey + bz * ez)
        out[15] = 1
        return out
    }

    static func mul4x4(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: 16)
        for col in 0..<4 {
            let b0 = b[col * 4], b1 = b[col * 4 + 1], b2 = b[col * 4 + 2], b3 = b[col * 4 + 3]
            for row in 0..<4 {
                out[col * 4 + row] = a[row] * b0 + a[4 + row] * b1 + a[8 + row] * b2 + a[12 + row] * b3
            }
        }
        return out
    }

    static func camera(rightPage: CGRect, viewW: Float, viewH: Float, surface: Float, flat: Float) -> FolioCamera {
        let k = max(0.01, Float(rightPage.width) / pageWidthMM)
        let h = max(1, viewH)
        let distance = min(max(h / (2 * k * tanf(0.3)), 250), 900)
        let fov = 2 * atanf(h / (2 * distance * k))
        let f = min(max(flat, 0), 1)
        let elevation = readingElevation + (overheadElevation - readingElevation) * f
        let ox = (Float(rightPage.midX) - viewW * 0.5) / k
        let oy = (Float(rightPage.midY) - viewH * 0.5) / k
        let pitch = min(max(elevation, 0.06), 1.54)
        return FolioCamera(targetX: pageWidthMM * 0.5 - ox,
                           targetY: surface + oy * cosf(pitch),
                           targetZ: -oy * sinf(pitch),
                           distance: distance,
                           elevation: elevation,
                           fov: fov)
    }

    /// Maps a touch on the tilted 3D book back onto the overhead 2D layout space.
    static func layoutPoint(x: Float, y: Float, rightPage: CGRect, viewW: Float, viewH: Float,
                            surface: Float, plane: Float, flat: Float) -> CGPoint {
        if flat >= 0.999 || viewW <= 1 || viewH <= 1 { return CGPoint(x: CGFloat(x), y: CGFloat(y)) }
        let cam = camera(rightPage: rightPage, viewW: viewW, viewH: viewH, surface: surface, flat: flat)
        let pitch = min(max(cam.elevation, 0.06), 1.54)
        let ex = cam.targetX
        let ey = cam.targetY + cam.distance * sinf(pitch)
        let ez = cam.targetZ + cam.distance * cosf(pitch)

        var bx = ex - cam.targetX, by = ey - cam.targetY, bz = ez - cam.targetZ
        let bl = max(sqrtf(bx * bx + by * by + bz * bz), 1e-6)
        bx /= bl; by /= bl; bz /= bl
        var rx = bz, rz = -bx
        let rl = max(sqrtf(rx * rx + rz * rz), 1e-6)
        rx /= rl; rz /= rl
        let ry: Float = 0
        let ux = by * rz - bz * ry
        let uy = bz * rx - bx * rz
        let uz = bx * ry - by * rx

        let half = tanf(cam.fov * 0.5)
        let aspect = viewW / viewH
        let ndcX = (x / viewW) * 2 - 1
        let ndcY = 1 - (y / viewH) * 2

        var rayX = -bx + rx * ndcX * half * aspect + ux * ndcY * half
        var rayY = -by + ry * ndcX * half * aspect + uy * ndcY * half
        var rayZ = -bz + rz * ndcX * half * aspect + uz * ndcY * half
        let rayL = max(sqrtf(rayX * rayX + rayY * rayY + rayZ * rayZ), 1e-6)
        rayX /= rayL; rayY /= rayL; rayZ /= rayL

        if rayY >= -1e-4 { return CGPoint(x: CGFloat(x), y: CGFloat(y)) }
        let t = (plane - ey) / rayY
        let hitX = ex + rayX * t
        let hitZ = ez + rayZ * t
        let k = Float(rightPage.width) / pageWidthMM
        return CGPoint(x: CGFloat(Float(rightPage.minX) + hitX * k),
                       y: CGFloat(Float(rightPage.midY) + hitZ * k))
    }

    // MARK: light

    static let lightDir: [Float] = {
        let x: Float = 0.46, y: Float = 0.82, z: Float = -0.34
        let l = sqrtf(x * x + y * y + z * z)
        return [x / l, y / l, z / l]
    }()

    /// Orthographic shadow projection (Metal depth range [0, 1]).
    static let lightMatrix: [Float] = {
        let view = lookAtColumnMajor(ex: lightDir[0] * 360, ey: lightDir[1] * 360, ez: lightDir[2] * 360,
                                     tx: 0, ty: 0, tz: 0)
        var proj = [Float](repeating: 0, count: 16)
        proj[0] = 1 / 308
        proj[5] = 1 / 308
        proj[10] = -1 / 650
        proj[14] = 0
        proj[15] = 1
        return mul4x4(proj, view)
    }()

    // MARK: geometry helpers

    private final class Curve {
        private var px: [Float]
        private var py: [Float]
        private var ang: [Float]
        private let step: Float
        let length: Float

        init(sx: Float, sy: Float, length: Float, steps: Int = 200, angle: (Float) -> Float) {
            self.length = length
            let st = length / Float(steps)
            self.step = st
            px = [Float](repeating: 0, count: steps + 1)
            py = [Float](repeating: 0, count: steps + 1)
            ang = [Float](repeating: 0, count: steps + 1)
            var x = sx
            var y = sy
            px[0] = x; py[0] = y; ang[0] = angle(0)
            for i in 0..<steps {
                let mid = angle((Float(i) + 0.5) * st)
                x += cosf(mid) * st
                y += sinf(mid) * st
                px[i + 1] = x; py[i + 1] = y; ang[i + 1] = angle(Float(i + 1) * st)
            }
        }

        /// (px, py, nx, ny, tx, ty)
        func at(_ s: Float) -> (px: Float, py: Float, nx: Float, ny: Float, tx: Float, ty: Float) {
            let maxIdx = px.count - 1
            let f = min(max(s / step, 0), Float(maxIdx))
            let i = min(maxIdx - 1, Int(f))
            let k = f - Float(i)
            let x = px[i] + (px[i + 1] - px[i]) * k
            let y = py[i] + (py[i + 1] - py[i]) * k
            let a = ang[i] + (ang[i + 1] - ang[i]) * k
            let tx = cosf(a)
            let ty = sinf(a)
            return (x, y, -ty, tx, tx, ty)
        }
    }

    private static func samples(_ a: Float, _ b: Float, _ step: Float,
                                _ r1Lo: Float, _ r1Hi: Float, _ r1Fine: Float,
                                _ r2Lo: Float, _ r2Hi: Float, _ r2Fine: Float) -> [Float] {
        var raw: [Float] = [a, b]
        let count = max(1, Int(ceilf((b - a) / step)))
        if count > 1 {
            for i in 1..<count { raw.append(a + (b - a) * Float(i) / Float(count)) }
        }
        func refine(_ lo0: Float, _ hi0: Float, _ fine: Float) {
            let lo = max(a, lo0)
            let hi = min(b, hi0)
            if hi <= lo { return }
            let n = max(1, Int(ceilf((hi - lo) / fine)))
            for i in 0...n { raw.append(lo + (hi - lo) * Float(i) / Float(n)) }
        }
        refine(r1Lo, r1Hi, r1Fine)
        refine(r2Lo, r2Hi, r2Fine)
        raw.sort()
        var out: [Float] = []
        for v in raw {
            if out.isEmpty || v - out[out.count - 1] > 0.02 { out.append(v) }
        }
        if let last = out.last, last != b { out[out.count - 1] = b }
        return out
    }

    private static func rounded(_ px: Float, _ py: Float, _ fore: Float, _ halfLength: Float, _ radius: Float) -> (Float, Float) {
        let cx = fore - radius
        let cz = halfLength - radius
        var vx = px - cx
        var vy = abs(py) - cz
        if vx <= 0 || vy <= 0 { return (px, py) }
        let len = hypotf(vx, vy)
        if len > radius { let k = radius / len; vx *= k; vy *= k }
        return (cx + vx, (py < 0 ? -1 : 1) * (cz + vy))
    }

    private struct Rim {
        var px: [Float]
        var py: [Float]
        var nx: [Float]
        var ny: [Float]
        var along: [Float]
    }

    private static func outline(_ fore: Float, _ halfLength: Float, _ radius: Float, _ ss: [Float], _ zs: [Float]) -> Rim {
        let head = ss.filter { $0 <= fore - radius }
        let foreZ = zs.filter { abs($0) <= halfLength - radius }
        let arc = 10
        var px: [Float] = [], py: [Float] = [], nx: [Float] = [], ny: [Float] = []
        px.reserveCapacity(head.count * 2 + foreZ.count + 18)
        py.reserveCapacity(head.count * 2 + foreZ.count + 18)
        nx.reserveCapacity(head.count * 2 + foreZ.count + 18)
        ny.reserveCapacity(head.count * 2 + foreZ.count + 18)
        for s in head { px.append(s); py.append(-halfLength); nx.append(0); ny.append(-1) }
        for i in 1..<arc {
            let a = Float.pi * 0.5 * Float(i) / Float(arc)
            let cnx = sinf(a), cny = -cosf(a)
            px.append(fore - radius + cnx * radius)
            py.append(-(halfLength - radius) + cny * radius)
            nx.append(cnx); ny.append(cny)
        }
        for z in foreZ { px.append(fore); py.append(z); nx.append(1); ny.append(0) }
        for i in 1..<arc {
            let a = Float.pi * 0.5 * Float(i) / Float(arc)
            let cnx = cosf(a), cny = sinf(a)
            px.append(fore - radius + cnx * radius)
            py.append((halfLength - radius) + cny * radius)
            nx.append(cnx); ny.append(cny)
        }
        if !head.isEmpty {
            for i in stride(from: head.count - 1, through: 0, by: -1) {
                px.append(head[i]); py.append(halfLength); nx.append(0); ny.append(1)
            }
        }
        var along: [Float] = []
        along.reserveCapacity(px.count)
        var total: Float = 0
        for i in 0..<px.count {
            if i > 0 { total += hypotf(px[i] - px[i - 1], py[i] - py[i - 1]) }
            along.append(total)
        }
        return Rim(px: px, py: py, nx: nx, ny: ny, along: along)
    }

    private static func appendSheet(_ mesh: FolioMeshBuilder, _ curve: Curve,
                                    _ halfLength: Float, _ thickness: Float, _ radius: Float,
                                    front: FolioFinish, back: FolioFinish, edge: FolioFinish,
                                    frontArtwork: CGImage? = nil, backArtwork: CGImage? = nil,
                                    fine: Bool = false, flat: Bool = false, centerBias: Float = 0) {
        let w = curve.length
        let half = thickness * 0.5
        let ss: [Float]
        if flat {
            ss = samples(0, w, 45, 0, 0, 10, w - radius, w, radius * 0.45)
        } else {
            ss = samples(0, w, fine ? 8 : 14, 0, 28, fine ? 2.5 : 4, w - radius, w, radius * 0.4)
        }
        let zs = samples(-halfLength, halfLength, flat ? 48 : 30,
                         -halfLength, -halfLength + radius, radius * 0.45,
                         halfLength - radius, halfLength, radius * 0.45)
        let shift = half * centerBias
        for face in [Float(1), Float(-1)] {
            let art = face > 0 ? frontArtwork : backArtwork
            let fin = face > 0 ? front : back
            mesh.surface(columns: ss.count - 1, rows: zs.count - 1, finish: fin, artwork: art) { c, row in
                let q = rounded(ss[c], zs[row], w, halfLength, radius)
                let cv = curve.at(q.0)
                let off = half * face + shift
                let ax = cv.px + cv.nx * off
                let ay = cv.py + cv.ny * off
                let u = q.0 / w
                let v = (q.1 + halfLength) / (2 * halfLength)
                mesh.emitVertex(px: ax, py: ay, pz: q.1,
                                nx: cv.nx * face, ny: cv.ny * face, nz: 0,
                                cx: q.0, cy: q.1, u: face > 0 ? u : 1 - u, v: v)
            }
        }
        let rim = outline(w, halfLength, radius, ss, zs)
        mesh.surface(columns: rim.px.count - 1, rows: 1, finish: edge) { c, row in
            let cv = curve.at(rim.px[c])
            let off = (row == 0 ? -half : half) + shift
            let ax = cv.px + cv.nx * off
            let ay = cv.py + cv.ny * off
            var ox = cv.tx * rim.nx[c]
            var oy = cv.ty * rim.nx[c]
            var oz = rim.ny[c]
            let ol = max(sqrtf(ox * ox + oy * oy + oz * oz), 1e-6)
            ox /= ol; oy /= ol; oz /= ol
            mesh.emitVertex(px: ax, py: ay, pz: rim.py[c],
                            nx: ox, ny: oy, nz: oz,
                            cx: rim.along[c], cy: row == 0 ? 0 : thickness, u: 0, v: 0)
        }
        mesh.surface(columns: 1, rows: 1, finish: edge) { c, row in
            let cv = curve.at(0)
            let off = (row == 0 ? -half : half) + shift
            mesh.emitVertex(px: cv.px + cv.nx * off, py: cv.py + cv.ny * off,
                            pz: c == 0 ? -halfLength : halfLength,
                            nx: -cv.tx, ny: -cv.ty, nz: 0,
                            cx: 0, cy: Float(row) * thickness, u: 0, v: 0)
        }
    }

    private static func appendBlock(_ mesh: FolioMeshBuilder, _ form: FolioBookForm, _ side: Float,
                                    _ height: Float, _ k: Float, _ squareBack: Float,
                                    top: FolioFinish, edge: FolioFinish, artwork: CGImage?) {
        if height <= 0.04 { return }
        let wPage = pageWidthMM
        let l = halfHeightMM
        let r = pageCornerMM
        let yb = form.blockBase
        let rowFrac: [Float] = [0, 0.5, 1]
        let layers: [Curve] = rowFrac.map { u in
            let rise = u * height * (1 - squareBack)
            let alpha = form.rootAngle(rise, k)
            let len = wPage + form.excess(alpha, k)
            return Curve(sx: 0, sy: yb + u * height * squareBack, length: len, steps: 120) { s in
                alpha * expf(-s / k)
            }
        }
        let topLayer = layers[layers.count - 1]
        let w = topLayer.length
        let ss = samples(0, w, 14, 0, max(12, k * 4), 2.5, w - r, w, r * 0.4)
        let zs = samples(-l, l, 30, -l, -l + r, r * 0.45, l - r, l, r * 0.45)
        let flip = side < 0
        mesh.surface(columns: ss.count - 1, rows: zs.count - 1, finish: top, artwork: artwork) { c, row in
            let q = rounded(ss[c], zs[row], w, l, r)
            let cv = topLayer.at(q.0)
            let u = q.0 / w
            let v = (q.1 + l) / (2 * l)
            mesh.emitVertex(px: cv.px * side, py: cv.py, pz: q.1,
                            nx: cv.nx * side, ny: cv.ny, nz: 0,
                            cx: q.0 * side, cy: q.1, u: flip ? 1 - u : u, v: v)
        }
        let rim = outline(w, l, r, ss, zs)
        mesh.surface(columns: rim.px.count - 1, rows: rowFrac.count - 1, finish: edge) { c, row in
            let layer = layers[row]
            let s = rim.px[c] * layer.length / w
            let cv = layer.at(s)
            var ox = cv.tx * rim.nx[c] * side
            var oy = cv.ty * rim.nx[c]
            var oz = rim.ny[c]
            let ol = max(sqrtf(ox * ox + oy * oy + oz * oz), 1e-6)
            ox /= ol; oy /= ol; oz /= ol
            mesh.emitVertex(px: cv.px * side, py: cv.py, pz: rim.py[c],
                            nx: ox, ny: oy, nz: oz,
                            cx: rim.along[c], cy: cv.py - yb, u: 0, v: 0)
        }
        if squareBack > 0.001 {
            mesh.surface(columns: 1, rows: 1, finish: edge) { c, row in
                let y = yb + Float(row) * height * squareBack
                mesh.emitVertex(px: 0, py: y, pz: c == 0 ? -l : l,
                                nx: -side, ny: 0, nz: 0,
                                cx: Float(c) * 2 * l, cy: y - yb, u: 0, v: 0)
            }
        }
    }

    private static func appendSpine(_ mesh: FolioMeshBuilder, _ desk: Float, _ height: Float,
                                    _ bulge: Float, _ halfLength: Float, _ finish: FolioFinish) {
        let steps = 10
        var px = [Float](repeating: 0, count: steps + 1)
        var py = [Float](repeating: 0, count: steps + 1)
        var nx = [Float](repeating: 0, count: steps + 1)
        var ny = [Float](repeating: 0, count: steps + 1)
        for i in 0...steps {
            let v = Float(i) / Float(steps)
            px[i] = -bulge * sinf(Float.pi * v)
            py[i] = desk + v * height
            let dx = -bulge * Float.pi * cosf(Float.pi * v)
            let dy = height
            let dl = hypotf(dx, dy)
            if dl > 1e-5 { nx[i] = -dy / dl; ny[i] = dx / dl } else { nx[i] = -1; ny[i] = 0 }
        }
        mesh.surface(columns: steps, rows: 1, finish: finish) { c, row in
            let z: Float = row == 0 ? -halfLength : halfLength
            mesh.emitVertex(px: px[c], py: py[c], pz: z,
                            nx: nx[c], ny: ny[c], nz: 0,
                            cx: z, cy: py[c] - desk, u: 0, v: 0)
        }
        for z in [-halfLength, halfLength] {
            let nz: Float = z > 0 ? 1 : -1
            mesh.surface(columns: steps, rows: 1, finish: finish) { c, row in
                let x: Float = row == 0 ? 0 : px[c]
                mesh.emitVertex(px: x, py: py[c], pz: z,
                                nx: 0, ny: 0, nz: nz,
                                cx: x, cy: py[c] - desk, u: 0, v: 0)
            }
        }
    }

    // MARK: build

    /// Builds the complete 3D photo-book mesh (desk + boards + spine + blocks + turning leaf).
    @discardableResult
    static func buildMesh(_ state: FolioRenderState, _ mesh: FolioMeshBuilder) -> FolioBookForm {
        mesh.reset()
        let totalLeaves = max(1, state.totalSheets)
        let form = FolioBookForm(binding: state.binding, paper: state.paperMaterial, totalLeaves: totalLeaves)
        let w = pageWidthMM
        let l = halfHeightMM
        let r = pageCornerMM
        let board = form.board
        let overhang = form.overhang
        let caliper = form.caliper
        let desk = deskClearanceMM
        let yb = form.blockBase

        let covLin = argbToLinear(state.coverColor)
        let cover = FolioFinish(kind: state.coverMaterial == .cloth ? kindLinen : kindBoard,
                                r: covLin[0], g: covLin[1], b: covLin[2])
        let paperKind: Int
        switch state.paperMaterial {
        case .matte: paperKind = kindUncoated
        case .gloss: paperKind = kindSatin
        case .cotton: paperKind = kindMounted
        }
        let pBase = argbToLinear(state.paperColor)
        let pWhite = paperWhiteLinear(state.paperMaterial)
        let uWhite = paperWhiteLinear(.matte)
        let paper = FolioFinish(kind: paperKind,
                                r: pBase[0] * pWhite[0] / uWhite[0],
                                g: pBase[1] * pWhite[1] / uWhite[1],
                                b: pBase[2] * pWhite[2] / uWhite[2])
        let endpaper = FolioFinish(kind: kindUncoated, r: 0.65, g: 0.66, b: 0.625)
        let blockEdge = FolioFinish(kind: kindEdge, r: paper.r * 0.93, g: paper.g * 0.92, b: paper.b * 0.89,
                                    detail: caliper, cutStock: state.paperMaterial)

        let tableRgb: [Float]
        if let dc = state.deskColor {
            tableRgb = deskFirst(dc)
        } else if state.surface == .limestone {
            tableRgb = [0.54, 0.515, 0.471]
        } else {
            tableRgb = argbToLinear(state.surface.light)
        }
        let deskFinish = FolioFinish(kind: kindDesk, r: tableRgb[0], g: tableRgb[1], b: tableRgb[2])
        mesh.surface(columns: 1, rows: 1, finish: deskFinish, artwork: nil, castsShadow: false) { x, z in
            let px = (Float(x) * 2 - 1) * 6000
            let pz = (Float(z) * 2 - 1) * 6000
            mesh.emitVertex(px: px, py: 0, pz: pz, nx: 0, ny: 1, nz: 0, cx: px, cy: pz, u: 0, v: 0)
        }

        // Resolve pose: pair == 0 means cover turn (closed <-> open first spread)
        let p = state.turning ? unit(state.progress) : 0
        let isTurning = state.turning && p > 0.0005 && p < 0.9995
        let effectiveClosed = state.turning && p >= 0.9995 ? state.toClosed : state.fromClosed
        let turningCover = (isTurning && (state.fromClosed || state.toClosed)) || (!isTurning && effectiveClosed)
        let phase: Float
        if !isTurning { phase = 0 } else if state.direction > 0 { phase = p } else { phase = 1 - p }
        let openAmount = turningCover ? phase : 1
        let opened = smoothstep(openAmount)

        // Back board and rear pastedown
        let boardW = w + overhang
        let boardH = l + overhang
        let boardR = r + overhang
        appendSheet(mesh, Curve(sx: 0, sy: desk + board * 0.5, length: boardW, steps: 8) { _ in 0 },
                    boardH, board, boardR, front: cover, back: cover, edge: cover, flat: true)
        let liner = form.liner
        appendSheet(mesh, Curve(sx: 0.6, sy: desk + board + 0.01 + liner * 0.5, length: w - 0.6, steps: 8) { _ in 0 },
                    l, liner, r, front: endpaper, back: endpaper, edge: endpaper, flat: true)

        // Spine
        let closedTop = form.closedTop
        let spineHeight = blend(closedTop - desk, board, opened)
        let bulge = blend(min(2.6, (closedTop - desk) * 0.2), 0, opened)
        appendSpine(mesh, desk, spineHeight, bulge, boardH, cover)

        // Front board
        let hingeY = desk + spineHeight - board * 0.5
        let coverAngle = Float.pi * openAmount
        let coverBmp: CGImage? = state.coverBitmap ?? (state.fromClosed ? state.fromRight : (state.toClosed ? state.toRight : nil))
        appendSheet(mesh, Curve(sx: 0, sy: hingeY, length: boardW, steps: 8) { _ in coverAngle },
                    boardH, board, boardR, front: cover, back: endpaper, edge: cover,
                    frontArtwork: coverBmp, backArtwork: nil, flat: true)

        if turningCover {
            let h = form.blockThickness
            let underRightBmp: CGImage?
            if !isTurning && effectiveClosed { underRightBmp = nil }
            else if state.direction > 0 { underRightBmp = state.toRight }
            else { underRightBmp = state.fromRight }
            appendBlock(mesh, form, 1, h, form.gutterScale(h), 1 - opened, top: paper, edge: blockEdge, artwork: underRightBmp)
        } else if !isTurning {
            let ended = state.turning && p >= 0.9995
            let curLeft = ended ? state.toLeft : state.fromLeft
            let curRight = ended ? state.toRight : state.fromRight
            let curLs = ended ? state.toLeftSheets : state.fromLeftSheets
            let curRs = ended ? state.toRightSheets : state.fromRightSheets
            let hRight = form.blockHeight(curRs)
            let hLeft = form.blockHeight(curLs)
            appendBlock(mesh, form, 1, hRight, form.gutterScale(hRight), 0, top: paper, edge: blockEdge, artwork: curRight)
            appendBlock(mesh, form, -1, hLeft, form.gutterScale(hLeft), 0, top: paper, edge: blockEdge, artwork: curLeft)
        } else {
            let aLeftBmp = state.direction > 0 ? state.fromLeft : state.toLeft
            let aRightBmp = state.direction > 0 ? state.fromRight : state.toRight
            let bLeftBmp = state.direction > 0 ? state.toLeft : state.fromLeft
            let bRightBmp = state.direction > 0 ? state.toRight : state.fromRight
            let aLs = state.direction > 0 ? state.fromLeftSheets : state.toLeftSheets
            let aRs = state.direction > 0 ? state.fromRightSheets : state.toRightSheets
            let bLs = state.direction > 0 ? state.toLeftSheets : state.fromLeftSheets
            let bRs = state.direction > 0 ? state.toRightSheets : state.fromRightSheets

            let rightBefore = form.blockHeight(aRs)
            let rightAfter = form.blockHeight(bRs)
            let leftBefore = form.blockHeight(aLs)
            let leftAfter = form.blockHeight(bLs)
            let leaf = min(caliper, max(0, rightBefore - rightAfter))
            let kRightStart = form.gutterScale(rightBefore)
            let kLeftEnd = form.gutterScale(leftAfter)
            let rightTransfer = smoothstep(phase / 0.48)
            let leftTransfer: Float
            if leftBefore <= 0.04 {
                leftTransfer = phase < 0.88 ? 0 : smoothstep((phase - 0.88) / 0.12)
            } else {
                leftTransfer = smoothstep((phase - 0.52) / 0.48)
            }
            let rightHeight = blend(max(0, rightBefore - leaf), rightAfter, rightTransfer)
            let leftHeight = blend(leftBefore, max(0, leftAfter - leaf), leftTransfer)

            let kRightBlock = form.gutterScale(rightHeight)
            let kLeftBlock = form.gutterScale(leftHeight)
            appendBlock(mesh, form, 1, rightHeight, kRightBlock, 0, top: paper, edge: blockEdge, artwork: bRightBmp)
            appendBlock(mesh, form, -1, leftHeight, kLeftBlock, 0, top: paper, edge: blockEdge, artwork: aLeftBmp)

            let alphaRight = form.rootAngle(rightBefore, kRightStart)
            let alphaLeft = form.rootAngle(leftAfter, kLeftEnd)
            let t = phase
            let theta = Float.pi * t
            let root = alphaRight + t * (Float.pi - alphaLeft - alphaRight)
            let k = blend(kRightStart, kLeftEnd, t)
            let forward: Float = state.direction >= 0 ? 1 : -1
            let trail = -forward * form.bend() * sinf(Float.pi * t)
            let lenRight = w + form.excess(alphaRight, kRightStart)
            let lenLeft = w + form.excess(alphaLeft, kLeftEnd)
            let len = blend(lenRight, lenLeft, t)
            let curve = Curve(sx: 0, sy: yb, length: len, steps: 120) { s in
                let u = s / len
                return theta + (root - theta) * expf(-s / k) + trail * powf(u, 1.6)
            }
            let bias = blend(-1, 1, smoothstep(t))
            let renderThickness = max(0.12, leaf) + 0.22 * sinf(Float.pi * t)
            appendSheet(mesh, curve, l, renderThickness, r, front: paper, back: paper, edge: blockEdge,
                        frontArtwork: aRightBmp, backArtwork: bLeftBmp, fine: true, centerBias: bias)
        }
        return form
    }
}

// MARK: - camera struct

struct FolioCamera {
    var targetX: Float
    var targetY: Float
    var targetZ: Float
    var distance: Float
    var elevation: Float
    var fov: Float

    /// Metal clip space: depth in [0, 1].
    func viewProj(aspect: Float) -> (mat: [Float], eye: [Float]) {
        let pitch = min(max(elevation, 0.06), 1.54)
        let radius = min(max(distance, 16), 2200)
        let ex = targetX
        let ey = targetY + radius * sinf(pitch)
        let ez = targetZ + radius * cosf(pitch)
        let view = FolioEngine.lookAtColumnMajor(ex: ex, ey: ey, ez: ez, tx: targetX, ty: targetY, tz: targetZ)
        let scale = 1 / tanf(min(max(fov, 0.12), 1.30) * 0.5)
        let near: Float = 40
        let far: Float = 3000
        var proj = [Float](repeating: 0, count: 16)
        proj[0] = scale / max(aspect, 0.01)
        proj[5] = scale
        proj[10] = -far / (far - near)
        proj[11] = -1
        proj[14] = -(far * near) / (far - near)
        return (FolioEngine.mul4x4(proj, view), [ex, ey, ez])
    }
}

// MARK: - 2D scene layout (frame of the open spread on screen)

enum FolioScene {
    static let ratio: CGFloat = 0.75

    static func pageFrame(_ w: CGFloat, _ h: CGFloat, closed: Bool) -> CGRect {
        let width = max(0, min(w * (closed ? 0.66 : 0.446), h * 0.55))
        let height = width / ratio
        let x = (w - (closed ? width : 0)) * 0.5
        let y = (h - height) * 0.5 - width * 0.024
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func frame(_ w: CGFloat, _ h: CGFloat, _ top: CGFloat, _ bottom: CGFloat,
                      closed: Bool = false, single: Bool = false) -> CGRect {
        let room = max(1, h - top - bottom)
        if !single { return pageFrame(w, room, closed: closed).offsetBy(dx: 0, dy: top) }
        let width = max(1, min(w * 0.80, room * 0.90 * ratio))
        let height = width / ratio
        let x = (w - width) * 0.5 + w * 0.02
        let y = top + (room - height) * 0.5 - height * 0.015
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func interpolatedRight(_ w: CGFloat, _ h: CGFloat, _ top: CGFloat, _ bottom: CGFloat,
                                  fromClosed: Bool, toClosed: Bool?, progress: CGFloat, single: Bool) -> CGRect {
        let start = frame(w, h, top, bottom, closed: fromClosed, single: single)
        guard let to = toClosed, fromClosed != to else { return start }
        let end = frame(w, h, top, bottom, closed: to, single: single)
        let p0 = min(max(progress, 0), 1)
        let m = p0 * p0 * (3 - 2 * p0)
        let x = start.minX + (end.minX - start.minX) * m
        let y = start.minY + (end.minY - start.minY) * m
        let rw = start.width + (end.width - start.width) * m
        let rh = start.height + (end.height - start.height) * m
        return CGRect(x: x, y: y, width: rw, height: rh)
    }
}

// MARK: - reading spreads

struct FolioReadingPages: Equatable {
    var left: Int?
    var right: Int?
    var closed: Bool
    var leftSheets: Int
    var rightSheets: Int

    static func spreads(_ indices: [Int]) -> [FolioReadingPages] {
        guard let firstIdx = indices.first else { return [] }
        if firstIdx != 0 {
            let totalSheets = (indices.count + 1) / 2
            var out: [FolioReadingPages] = []
            var i = 0
            while i < indices.count {
                let ls = i / 2
                out.append(FolioReadingPages(left: indices[i],
                                             right: i + 1 < indices.count ? indices[i + 1] : nil,
                                             closed: false, leftSheets: ls,
                                             rightSheets: max(0, totalSheets - ls)))
                i += 2
            }
            return out
        }
        let faces = Array(indices.dropFirst())
        let sheets = max(1, (faces.count + 1) / 2)
        let cover = FolioReadingPages(left: nil, right: 0, closed: true, leftSheets: 0, rightSheets: sheets)
        guard let first = faces.first else { return [cover] }
        var out: [FolioReadingPages] = [
            cover,
            FolioReadingPages(left: nil, right: first, closed: false, leftSheets: 0, rightSheets: sheets),
        ]
        var idx = 1
        while idx < faces.count {
            let ls = (idx + 1) / 2
            out.append(FolioReadingPages(left: faces[idx],
                                         right: idx + 1 < faces.count ? faces[idx + 1] : nil,
                                         closed: false, leftSheets: ls,
                                         rightSheets: max(0, sheets - ls)))
            idx += 2
        }
        return out
    }

    static func singlePages(_ pageCount: Int) -> [FolioReadingPages] {
        (0...max(0, pageCount)).map { i in
            if i == 0 {
                return FolioReadingPages(left: nil, right: 0, closed: true, leftSheets: 0, rightSheets: max(1, pageCount))
            }
            return FolioReadingPages(left: i >= 2 ? i - 1 : nil, right: i, closed: false,
                                     leftSheets: i - 1, rightSheets: max(1, pageCount - i + 1))
        }
    }
}
