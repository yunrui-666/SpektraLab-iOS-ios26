//  GpuRetouch.swift — the 120 fps GPU retoucher with the eight-stop tone panel.
//
//  A small Metal pipeline drives the preview: one full-screen pass samples the
//  photo texture and applies the same tone / colour maths TRED's editor uses
//  (exposure, brilliance, brightness, contrast, highlights, shadows, whites,
//  blacks, plus warmth, tint, vibrance, saturation, fade, black & white and
//  grain). The MTKView asks the display for 120 frames per second, so every
//  slider tick is visible immediately without re-running the film engine.
//
//  Saving bakes the same shader offscreen at full resolution and files the
//  result on the wall as a new photograph.

import SwiftUI
import Metal
import MetalKit
import UIKit
import CoreGraphics
import QuartzCore
import Foundation

// MARK: - parameters

struct RetouchParams: Equatable, Sendable {
    var exposure: Float = 0
    var brilliance: Float = 0
    var brightness: Float = 0
    var contrast: Float = 0
    var highlights: Float = 0
    var shadows: Float = 0
    var whites: Float = 0
    var blacks: Float = 0
    var warmth: Float = 0
    var tint: Float = 0
    var vibrance: Float = 0
    var saturation: Float = 0
    var fade: Float = 0
    var bw: Float = 0
    var grain: Float = 0
    var colorDepth: Float = 0

    var isIdentity: Bool {
        self == RetouchParams()
    }
}

struct RetouchUniforms {
    var light1: SIMD4<Float>
    var light2: SIMD4<Float>
    var color1: SIMD4<Float>
    var color2: SIMD4<Float>
}

extension RetouchParams {
    var uniforms: RetouchUniforms {
        RetouchUniforms(
            light1: SIMD4<Float>(exposure, brilliance, brightness, contrast),
            light2: SIMD4<Float>(highlights, shadows, whites, blacks),
            color1: SIMD4<Float>(warmth, tint, vibrance, saturation),
            color2: SIMD4<Float>(colorDepth, bw, fade, grain)
        )
    }
}

enum RetouchTab: String, CaseIterable, Identifiable {
    case light = "光影"
    case color = "色彩"
    var id: String { rawValue }
}

enum RetouchParam: String, CaseIterable, Identifiable {
    case exposure, brilliance, brightness, contrast, highlights, shadows, whites, blacks
    case warmth, tint, vibrance, saturation, bw, fade, grain

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exposure: return "曝光"
        case .brilliance: return "光感"
        case .brightness: return "亮度"
        case .contrast: return "对比度"
        case .highlights: return "高光"
        case .shadows: return "阴影"
        case .whites: return "白色"
        case .blacks: return "黑色"
        case .warmth: return "色温"
        case .tint: return "色调"
        case .vibrance: return "自然饱和"
        case .saturation: return "饱和度"
        case .bw: return "黑白"
        case .fade: return "褪色"
        case .grain: return "颗粒"
        }
    }

    var symbol: String {
        switch self {
        case .exposure: return "sun.max"
        case .brilliance: return "sparkles"
        case .brightness: return "light.max"
        case .contrast: return "circle.lefthalf.filled"
        case .highlights: return "sun.haze"
        case .shadows: return "moon"
        case .whites: return "square.fill"
        case .blacks: return "square"
        case .warmth: return "thermometer.sun"
        case .tint: return "drop"
        case .vibrance: return "paintpalette"
        case .saturation: return "circle.hexagongrid"
        case .bw: return "circle.righthalf.filled"
        case .fade: return "wind"
        case .grain: return "aqi.medium"
        }
    }

    var tab: RetouchTab {
        switch self {
        case .exposure, .brilliance, .brightness, .contrast,
             .highlights, .shadows, .whites, .blacks:
            return .light
        default:
            return .color
        }
    }

    var range: ClosedRange<Float> { -1...1 }

    func value(in p: RetouchParams) -> Float {
        switch self {
        case .exposure: return p.exposure
        case .brilliance: return p.brilliance
        case .brightness: return p.brightness
        case .contrast: return p.contrast
        case .highlights: return p.highlights
        case .shadows: return p.shadows
        case .whites: return p.whites
        case .blacks: return p.blacks
        case .warmth: return p.warmth
        case .tint: return p.tint
        case .vibrance: return p.vibrance
        case .saturation: return p.saturation
        case .bw: return p.bw
        case .fade: return p.fade
        case .grain: return p.grain
        }
    }

    func set(_ v: Float, in p: inout RetouchParams) {
        let c = min(max(v, -1), 1)
        switch self {
        case .exposure: p.exposure = c
        case .brilliance: p.brilliance = c
        case .brightness: p.brightness = c
        case .contrast: p.contrast = c
        case .highlights: p.highlights = c
        case .shadows: p.shadows = c
        case .whites: p.whites = c
        case .blacks: p.blacks = c
        case .warmth: p.warmth = c
        case .tint: p.tint = c
        case .vibrance: p.vibrance = c
        case .saturation: p.saturation = c
        case .bw: p.bw = c
        case .fade: p.fade = c
        case .grain: p.grain = c
        }
    }
}

// MARK: - Metal

enum RetouchMetal {
    static let shaderSource = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct RetouchUniforms {
        float4 light1;
        float4 light2;
        float4 color1;
        float4 color2;
    };

    struct RetouchVOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex RetouchVOut retouchVertex(uint vid [[vertex_id]]) {
        float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        RetouchVOut o;
        o.position = float4(pos[vid], 0.0, 1.0);
        o.uv = float2((pos[vid].x + 1.0) * 0.5, 1.0 - (pos[vid].y + 1.0) * 0.5);
        return o;
    }

    fragment float4 retouchFragment(RetouchVOut in [[stage_in]],
                                    texture2d<float> src [[texture(0)]],
                                    constant RetouchUniforms &u [[buffer(0)]]) {
        constexpr sampler smp(coord::normalized, address::clamp_to_edge, filter::linear);
        float3 col = src.sample(smp, in.uv).rgb;

        float exposure = u.light1.x;
        float brilliance = u.light1.y;
        float brightness = u.light1.z;
        float contrast = u.light1.w;
        float highlights = u.light2.x;
        float shadows = u.light2.y;
        float whites = u.light2.z;
        float blacks = u.light2.w;
        float warmth = u.color1.x;
        float tint = u.color1.y;
        float vibrance = u.color1.z;
        float saturation = u.color1.w;
        float colorDepth = u.color2.x;
        float bw = u.color2.y;
        float fade = u.color2.z;
        float grain = u.color2.w;

        if (abs(exposure) > 0.001) {
            float expGain = exp2(exposure * 0.85);
            col *= expGain;
            float3 over = max(col - 0.85, float3(0.0));
            col = min(col, float3(0.85)) + over / (1.0 + over * 1.35);
        }
        if (abs(warmth) > 0.005 || abs(tint) > 0.005) {
            col *= float3(1.0 + warmth * 0.24 + tint * 0.08,
                          1.0 - tint * 0.16,
                          1.0 - warmth * 0.24 + tint * 0.08);
        }
        col = clamp(col, 0.0, 1.0);

        float luma0 = dot(col, float3(0.2126, 0.7152, 0.0722));
        float lumaT = luma0;
        if (abs(brilliance) > 0.005) {
            float midM = 4.0 * luma0 * (1.0 - luma0);
            float shM = (1.0 - luma0) * (1.0 - luma0);
            lumaT += brilliance * (0.24 * shM + 0.14 * midM);
        }
        if (abs(brightness) > 0.005) {
            float gamma = exp2(-brightness * 0.65);
            lumaT = pow(clamp(lumaT, 0.0001, 1.0), gamma);
        }
        if (abs(shadows) > 0.005) {
            float wSh = 1.0 - clamp(lumaT, 0.0, 1.0);
            lumaT += shadows * 0.34 * (wSh * wSh) * (0.18 + lumaT * 1.6);
        }
        if (abs(highlights) > 0.005) {
            float wHi = clamp(lumaT, 0.0, 1.0);
            lumaT += highlights * 0.30 * (wHi * wHi) * (1.15 - lumaT * 0.55);
        }
        if (abs(blacks) > 0.005) {
            float wBl = clamp((0.45 - lumaT) / 0.45, 0.0, 1.0);
            lumaT += blacks * 0.22 * wBl * wBl;
        }
        if (abs(whites) > 0.005) {
            float wWh = clamp((lumaT - 0.55) / 0.45, 0.0, 1.0);
            lumaT += whites * 0.22 * wWh * wWh;
        }
        lumaT = clamp(lumaT, 0.0, 1.0);
        if (abs(lumaT - luma0) > 0.0005) {
            if (luma0 > 0.002) {
                float ratio = clamp(lumaT / luma0, 0.25, 3.2);
                col = mix(col + (lumaT - luma0), col * ratio, 0.72);
            } else {
                col += (lumaT - luma0);
            }
        }
        if (abs(contrast) > 0.005) {
            col = (col - 0.5) * (1.0 + contrast * 0.65) + 0.5;
        }
        col = clamp(col, 0.0, 1.0);

        if (abs(colorDepth) > 0.005) {
            float l = dot(col, float3(0.2126, 0.7152, 0.0722));
            float chroma = max(col.r, max(col.g, col.b)) - min(col.r, min(col.g, col.b));
            col *= (1.0 - colorDepth * chroma * 0.22);
            float hiT = l * l * colorDepth * 0.045;
            float shT = (1.0 - l) * (1.0 - l) * colorDepth * 0.045;
            col += float3(hiT - shT * 0.5, hiT * 0.25, shT - hiT * 0.4);
            float l2 = dot(col, float3(0.2126, 0.7152, 0.0722));
            col = mix(float3(l2), col, 1.0 + colorDepth * 0.20);
        }
        if (abs(vibrance) > 0.005 || abs(saturation) > 0.005) {
            float l = dot(col, float3(0.2126, 0.7152, 0.0722));
            float mx = max(col.r, max(col.g, col.b));
            float mn = min(col.r, min(col.g, col.b));
            float satNow = (mx > 0.001) ? ((mx - mn) / mx) : 0.0;
            float skinProtect = (col.r > col.g && col.g > col.b && (col.r - col.b) > 0.05) ? 0.55 : 1.0;
            float vibAmt = vibrance * (1.0 - satNow * 0.75) * skinProtect * 0.85;
            float satGain = clamp(1.0 + saturation * 0.95 + vibAmt, 0.0, 2.4);
            col = mix(float3(l), col, satGain);
        }
        if (bw > 0.005) {
            float mono = clamp(dot(col, float3(0.31, 0.58, 0.11)), 0.0, 1.0);
            col = mix(col, float3(mono), bw);
        }
        if (fade > 0.005) {
            col = fade * 0.14 + col * (1.0 - fade * 0.16);
        }
        if (grain > 0.005) {
            float2 p = in.position.xy;
            float n = fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
            float l = dot(col, float3(0.2126, 0.7152, 0.0722));
            float env = clamp(0.35 + 2.2 * l * (1.0 - l), 0.25, 1.0);
            col += float3(n * grain * 0.11 * env);
        }
        return float4(clamp(col, 0.0, 1.0), 1.0);
    }
    """#

    static func pipeline(device: MTLDevice, format: MTLPixelFormat) -> MTLRenderPipelineState? {
        guard let library = try? device.makeLibrary(source: shaderSource, options: nil),
              let vertex = library.makeFunction(name: "retouchVertex"),
              let fragment = library.makeFunction(name: "retouchFragment") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = format
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    static func texture(cgImage: CGImage, device: MTLDevice) -> MTLTexture? {
        let loader = MTKTextureLoader(device: device)
        let options: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.shared.rawValue),
            .origin: MTKTextureLoader.Origin.topLeft,
        ]
        return try? loader.newTexture(cgImage: cgImage, options: options)
    }

    /// Render the edit offscreen at the image's full size and return it as a
    /// CGImage ready to be saved.
    static func bake(cgImage: CGImage, params: RetouchParams) -> CGImage? {
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0,
              let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let state = pipeline(device: device, format: .rgba8Unorm),
              let input = texture(cgImage: cgImage, device: device) else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                            width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        guard let output = device.makeTexture(descriptor: desc) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        guard let buffer = queue.makeCommandBuffer(),
              let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var u = params.uniforms
        enc.setRenderPipelineState(state)
        enc.setFragmentTexture(input, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<RetouchUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()

        let bytesPerRow = w * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * h)
        output.getBytes(&bytes, bytesPerRow: bytesPerRow,
                        from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: space, bitmapInfo: info,
                       provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }
}

// MARK: - preview renderer

/// A tiny lock-protected frame counter shared by the Metal renderer and the
/// SwiftUI status pill (reads on a 0.4 s timeline, so no @Published hop is
/// needed from the draw callback).
final class FpsCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func set(_ v: Int) {
        lock.lock()
        value = v
        lock.unlock()
    }

    var fps: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class RetouchRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let texture: MTLTexture
    private let lock = NSLock()
    private var params = RetouchParams()
    private var lastTick = CACurrentMediaTime()
    private var frames = 0
    private let fpsBox: FpsCounter

    init?(view: MTKView, image: CGImage, fpsBox: FpsCounter) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let state = RetouchMetal.pipeline(device: device, format: view.colorPixelFormat),
              let tex = RetouchMetal.texture(cgImage: image, device: device) else { return nil }
        commandQueue = queue
        pipeline = state
        texture = tex
        self.fpsBox = fpsBox
        super.init()
        view.device = device
        view.delegate = self
    }

    func update(_ p: RetouchParams) {
        lock.lock()
        params = p
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let buffer = commandQueue.makeCommandBuffer(),
              let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        lock.lock()
        var u = params.uniforms
        lock.unlock()
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(texture, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<RetouchUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        buffer.present(drawable)
        buffer.commit()

        frames += 1
        let now = CACurrentMediaTime()
        let elapsed = now - lastTick
        if elapsed >= 0.5 {
            let rate = Int((Double(frames) / elapsed).rounded())
            frames = 0
            lastTick = now
            fpsBox.set(rate)
        }
    }
}

struct RetouchPreview: UIViewRepresentable {
    let image: CGImage
    let params: RetouchParams
    let fpsBox: FpsCounter

    final class Coordinator {
        var renderer: RetouchRenderer?
        var imageID: ObjectIdentifier?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 120
        view.backgroundColor = .black
        view.isOpaque = true
        let renderer = RetouchRenderer(view: view, image: image, fpsBox: fpsBox)
        renderer?.update(params)
        context.coordinator.renderer = renderer
        context.coordinator.imageID = ObjectIdentifier(image)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        if context.coordinator.imageID != ObjectIdentifier(image),
           let renderer = RetouchRenderer(view: uiView, image: image, fpsBox: fpsBox) {
            context.coordinator.renderer = renderer
            context.coordinator.imageID = ObjectIdentifier(image)
        }
        context.coordinator.renderer?.update(params)
    }
}

// MARK: - the full-screen editor

struct GpuRetouchScreen: View {
    @ObservedObject var model: ViewModel
    let onClose: () -> Void

    @State private var params = RetouchParams()
    @State private var tab: RetouchTab = .light
    @State private var selected: RetouchParam = .exposure
    @State private var source: CGImage?
    @State private var loading = true
    @State private var saving = false
    @State private var fpsBox = FpsCounter()
    @State private var toast: String?

    private let amber = Color(red: 0.95, green: 0.74, blue: 0.32)

    private var visibleParams: [RetouchParam] {
        RetouchParam.allCases.filter { $0.tab == tab }
    }

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.035, blue: 0.04).ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 14)
                    .padding(.top, 4)

                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)

                bottomPanel
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            if saving {
                ZStack {
                    Color.black.opacity(0.55).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView().tint(amber)
                        Text("正在保存修图…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(22)
                    .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }

            if let toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .padding(.bottom, 190)
                }
                .allowsHitTesting(false)
                .task(id: toast) {
                    try? await Task.sleep(for: .seconds(2))
                    if self.toast == toast { self.toast = nil }
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .task { await loadSource() }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭修图")

            VStack(alignment: .leading, spacing: 1) {
                Text("GPU 修图")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                TimelineView(.periodic(from: .now, by: 0.4)) { _ in
                    let fps = fpsBox.fps
                    HStack(spacing: 5) {
                        Circle()
                            .fill(fps >= 90 ? Color.green : amber)
                            .frame(width: 6, height: 6)
                        Text(fps > 0 ? "\(fps) FPS · 8 档影调" : "8 档影调")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }

            Spacer()

            Button {
                withAnimation(.easeOut(duration: 0.15)) { params = RetouchParams() }
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(params.isIdentity ? 0.3 : 0.9))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(params.isIdentity)
            .accessibilityLabel("重置")

            Button {
                save()
            } label: {
                Text(saving ? "保存中" : "保存")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(amber, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(source == nil || saving)
            .opacity(source == nil ? 0.45 : 1)
            .accessibilityLabel("保存修图到照片墙")
        }
    }

    // MARK: preview

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black)
            if let source {
                RetouchPreview(image: source, params: params, fpsBox: fpsBox)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else if loading {
                VStack(spacing: 10) {
                    ProgressView().tint(amber)
                    Text("正在准备高质量底图…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
            } else {
                Text("当前没有可修图的照片")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .overlay(alignment: .topTrailing) {
            if source != nil {
                Text(tab == .light ? "影调 8 档" : "色彩")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.black.opacity(0.5), in: Capsule())
                    .padding(10)
            }
        }
    }

    // MARK: bottom panel

    private var bottomPanel: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                ForEach(RetouchTab.allCases) { item in
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) {
                            tab = item
                            if let first = RetouchParam.allCases.first(where: { $0.tab == item }) {
                                selected = first
                            }
                        }
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tab == item ? Color.black : Color.white.opacity(0.65))
                            .padding(.horizontal, 14)
                            .frame(height: 28)
                            .background(tab == item ? amber : Color.white.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text(selected.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Text(valueText)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(amber)
                    .frame(minWidth: 34, alignment: .trailing)
            }
            .padding(.top, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(visibleParams) { item in
                        paramChip(item)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 46)

            Slider(value: Binding(
                get: { Double(selected.value(in: params)) },
                set: { newValue in
                    var p = params
                    selected.set(Float(newValue), in: &p)
                    params = p
                }
            ), in: -1...1)
            .tint(amber)
            .padding(.horizontal, 4)

            HStack {
                Text("-100")
                Spacer()
                Button {
                    var p = params
                    selected.set(0, in: &p)
                    params = p
                } label: {
                    Text("回中")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                Text("+100")
            }
            .font(.system(size: 9, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.35))
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private func paramChip(_ item: RetouchParam) -> some View {
        let on = selected == item
        let adjusted = abs(item.value(in: params)) > 0.005
        return Button {
            selected = item
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(item.title)
                    .font(.system(size: 9, weight: on ? .bold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(on ? Color.black : (adjusted ? amber : Color.white.opacity(0.7)))
            .frame(width: 52, height: 42)
            .background(on ? amber : Color.white.opacity(adjusted ? 0.10 : 0.05),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(on ? Color.clear : Color.white.opacity(adjusted ? 0.28 : 0.08), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
    }

    private var valueText: String {
        let v = Int((selected.value(in: params) * 100).rounded())
        return v > 0 ? "+\(v)" : "\(v)"
    }

    // MARK: actions

    @MainActor
    private func loadSource() async {
        loading = true
        let image = await model.retouchBaseImage()
        source = image
        loading = false
    }

    private func save() {
        guard let source, !saving else { return }
        saving = true
        let p = params
        Task {
            let baked: CGImage? = await Task.detached(priority: .userInitiated) {
                RetouchMetal.bake(cgImage: source, params: p)
            }.value
            guard let baked else {
                saving = false
                toast = "保存失败"
                return
            }
            let ok = await model.addEditedPhoto(image: UIImage(cgImage: baked), name: "修图作品")
            saving = false
            if ok {
                onClose()
            } else {
                toast = "保存失败"
            }
        }
    }
}
