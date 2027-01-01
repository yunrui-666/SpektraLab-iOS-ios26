//  FilmViewfinderRenderer.swift — the live viewfinder's Metal side.
//
//  `FilmCameraController` hands each BGRA frame from `AVCaptureVideoDataOutput`
//  to `submit(pixelBuffer:)` on the capture queue. The renderer wraps it as a
//  Metal texture through `CVMetalTextureCache` and keeps only the newest one.
//  `draw(in:)` runs at the display's cadence (60 fps) and runs the three-stage
//  pipeline in FilmViewfinder.metal: camera -> film cube -> white balance ->
//  style cube -> tilt-shift (offscreen), a quarter-resolution bloom pass, and
//  a composite pass with halation, veiling glare and density-shaped grain.
//  All shared state sits behind `lock`; the offscreen textures are only used
//  inside `draw(in:)`.

import CoreGraphics
import CoreVideo
import Foundation
import Metal
import MetalKit
import SwiftUI

/// Layout must match `FilmViewfinderUniforms` in FilmViewfinder.metal:
/// five float4 groups, 80 bytes.
struct FilmViewfinderUniforms {
    var uvScaleFlags = SIMD4<Float>(1, 1, 0, 0)
    var look = SIMD4<Float>(0, 32, 0, 17)
    var wbTilt = SIMD4<Float>(1, 1, 1, 0)
    var fx = SIMD4<Float>(1, 1, 1, -1)
    var misc = SIMD4<Float>(0, 1, 0, 0)
}

final class FilmViewfinderRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    private struct ViewfinderFrame {
        let texture: MTLTexture
        /// Keeps the CoreVideo texture (and its pixel buffer) alive while the
        /// Metal texture is being read.
        let cvTexture: CVMetalTexture
        let width: Int
        let height: Int
    }

    private let lock = NSLock()
    private var frame: ViewfinderFrame?
    private var filmTexture: MTLTexture?
    private var styleTexture: MTLTexture?
    private var filmSize: Float = 32
    private var styleSize: Float = 17
    private var lookEnabled = true
    private var mirrored = false
    /// True while the delivered buffers are the sensor's native landscape
    /// frames (width > height); the shader rotates them 90° clockwise.
    private var rotate90 = true
    /// True while the split-compare divider is shown.
    private var splitEnabled = false
    /// Where the divider sits, 0...1 across the viewfinder.
    private var splitFraction: Float = 0.5
    /// White balance gains (colour temperature / tint dials).
    private var wbGains = SIMD3<Float>(1, 1, 1)
    /// Tilt-shift blur strength (0 = off).
    private var tilt: Float = 0
    /// Physical-layer approximations shown when a film cube is active.
    private var grainStrength: Float = 1
    private var halationStrength: Float = 1
    private var glareStrength: Float = 1
    /// Random offset for the grain, advanced once per drawn frame.
    private var frameSeed: Float = 0
    /// Width/height of the most recent frame in its upright (display)
    /// orientation, so a portrait buffer and a rotated landscape buffer both
    /// report the same thing.
    private var videoFrameAspect: CGFloat = 3.0 / 4.0

    /// Offscreen targets, recreated only when the drawable size changes.
    /// Touched on the main thread inside `draw(in:)` only.
    private struct Offscreen {
        var stage: MTLTexture?
        var bloomA: MTLTexture?
        var bloomB: MTLTexture?
        var width = 0
        var height = 0
    }
    private var offscreen = Offscreen()

    let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let stagePipeline: MTLRenderPipelineState?
    private let bloomDownPipeline: MTLRenderPipelineState?
    private let blurPipeline: MTLRenderPipelineState?
    private let compositePipeline: MTLRenderPipelineState?
    private let cameraSampler: MTLSamplerState?
    private let lutSampler: MTLSamplerState?
    private let texSampler: MTLSamplerState?
    private let textureCache: CVMetalTextureCache?
    /// A 1×1×1 3D texture bound when no cube is installed, so the shader's
    /// texture(1)/texture(2) bindings are always valid.
    private let placeholderLUT: MTLTexture?

    override init() {
        let device = MTLCreateSystemDefaultDevice()
        var queue: MTLCommandQueue?
        var stagePipeline: MTLRenderPipelineState?
        var bloomDownPipeline: MTLRenderPipelineState?
        var blurPipeline: MTLRenderPipelineState?
        var compositePipeline: MTLRenderPipelineState?
        var cameraSampler: MTLSamplerState?
        var lutSampler: MTLSamplerState?
        var texSampler: MTLSamplerState?
        var cache: CVMetalTextureCache?
        var placeholder: MTLTexture?

        if let device {
            queue = device.makeCommandQueue()

            let library = try? device.makeDefaultLibrary(bundle: .main)
            if let library {
                func pipeline(fragment: String, format: MTLPixelFormat) -> MTLRenderPipelineState? {
                    guard let vertexFunction = library.makeFunction(name: "filmViewfinderVertex"),
                          let fragmentFunction = library.makeFunction(name: fragment) else { return nil }
                    let descriptor = MTLRenderPipelineDescriptor()
                    descriptor.vertexFunction = vertexFunction
                    descriptor.fragmentFunction = fragmentFunction
                    descriptor.colorAttachments[0].pixelFormat = format
                    return try? device.makeRenderPipelineState(descriptor: descriptor)
                }
                stagePipeline = pipeline(fragment: "vfStageFragment", format: .rgba16Float)
                bloomDownPipeline = pipeline(fragment: "vfBloomDownFragment", format: .rgba16Float)
                blurPipeline = pipeline(fragment: "vfBlurFragment", format: .rgba16Float)
                compositePipeline = pipeline(fragment: "vfCompositeFragment", format: .bgra8Unorm)
            }

            let camDescriptor = MTLSamplerDescriptor()
            camDescriptor.minFilter = .linear
            camDescriptor.magFilter = .linear
            camDescriptor.sAddressMode = .clampToEdge
            camDescriptor.tAddressMode = .clampToEdge
            cameraSampler = device.makeSamplerState(descriptor: camDescriptor)

            let lutDescriptor = MTLSamplerDescriptor()
            lutDescriptor.minFilter = .linear
            lutDescriptor.magFilter = .linear
            lutDescriptor.sAddressMode = .clampToEdge
            lutDescriptor.tAddressMode = .clampToEdge
            lutDescriptor.rAddressMode = .clampToEdge
            lutSampler = device.makeSamplerState(descriptor: lutDescriptor)

            let texDescriptor = MTLSamplerDescriptor()
            texDescriptor.minFilter = .linear
            texDescriptor.magFilter = .linear
            texDescriptor.sAddressMode = .clampToEdge
            texDescriptor.tAddressMode = .clampToEdge
            texSampler = device.makeSamplerState(descriptor: texDescriptor)

            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)

            let placeholderDescriptor = MTLTextureDescriptor()
            placeholderDescriptor.textureType = .type3D
            placeholderDescriptor.pixelFormat = .rgba16Float
            placeholderDescriptor.width = 1
            placeholderDescriptor.height = 1
            placeholderDescriptor.depth = 1
            placeholderDescriptor.usage = [.shaderRead]
            placeholderDescriptor.storageMode = .shared
            if let texture = device.makeTexture(descriptor: placeholderDescriptor) {
                let ones: [Float16] = [1, 1, 1, 1]
                ones.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress {
                        texture.replace(region: MTLRegionMake3D(0, 0, 0, 1, 1, 1),
                                        mipmapLevel: 0,
                                        slice: 0,
                                        withBytes: base,
                                        bytesPerRow: 8,
                                        bytesPerImage: 8)
                    }
                }
                placeholder = texture
            }
        }

        self.device = device
        self.queue = queue
        self.stagePipeline = stagePipeline
        self.bloomDownPipeline = bloomDownPipeline
        self.blurPipeline = blurPipeline
        self.compositePipeline = compositePipeline
        self.cameraSampler = cameraSampler
        self.lutSampler = lutSampler
        self.texSampler = texSampler
        self.textureCache = cache
        self.placeholderLUT = placeholder
        super.init()
    }

    // MARK: - capture side

    /// Wrap the newest camera frame. Called on the capture queue; replaces
    /// whatever was there so the viewfinder never falls behind.
    func submit(pixelBuffer: CVPixelBuffer) {
        guard let cache = textureCache else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault,
                                                               cache,
                                                               pixelBuffer,
                                                               nil,
                                                               .bgra8Unorm,
                                                               width,
                                                               height,
                                                               0,
                                                               &cvTexture)
        guard status == kCVReturnSuccess,
              let cvTexture,
              let texture = CVMetalTextureGetTexture(cvTexture) else {
            return
        }
        lock.lock()
        frame = ViewfinderFrame(texture: texture, cvTexture: cvTexture,
                                width: width, height: height)
        if width > 0, height > 0 {
            rotate90 = width > height
            videoFrameAspect = rotate90
                ? CGFloat(height) / CGFloat(width)
                : CGFloat(width) / CGFloat(height)
        }
        lock.unlock()
    }

    /// Width/height of the frames being delivered in their upright portrait
    /// orientation. The controller uses it to map viewfinder taps onto the
    /// capture device's focus point.
    var videoAspect: CGFloat {
        lock.lock()
        defer { lock.unlock() }
        return videoFrameAspect
    }

    // MARK: - configuration

    /// Install (or clear) the film print cube. `cube` is interleaved RGBA half
    /// floats, r fastest then g then b, `size` entries per axis, sampled on a
    /// grid uniform in linear light.
    func updateFilmLUT(cube: [Float16]?, size: Int) {
        let texture = cube.flatMap { makeCubeTexture($0, size: size) }
        lock.lock()
        filmTexture = texture
        if let texture { filmSize = Float(texture.width) }
        lock.unlock()
    }

    /// Install (or clear) a style cube (uniform sRGB grid). While one is
    /// installed the film cube is bypassed, mirroring the darkroom where a
    /// style sets the film to 无效果.
    func updateStyleLUT(cube: [Float16]?, size: Int) {
        let texture = cube.flatMap { makeCubeTexture($0, size: size) }
        lock.lock()
        styleTexture = texture
        if let texture { styleSize = Float(texture.width) }
        lock.unlock()
    }

    private func makeCubeTexture(_ cube: [Float16], size: Int) -> MTLTexture? {
        guard let device, size > 0 else { return nil }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let bytesPerRow = size * MemoryLayout<Float16>.size * 4
        let bytesPerImage = bytesPerRow * size
        cube.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                texture.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size),
                                mipmapLevel: 0,
                                slice: 0,
                                withBytes: base,
                                bytesPerRow: bytesPerRow,
                                bytesPerImage: bytesPerImage)
            }
        }
        return texture
    }

    /// Master look switch: off shows the plain camera frame.
    func setLUTEnabled(_ enabled: Bool) {
        lock.lock()
        lookEnabled = enabled
        lock.unlock()
    }

    func setMirrored(_ value: Bool) {
        lock.lock()
        mirrored = value
        lock.unlock()
    }

    /// Toggle the original-vs-film split compare divider.
    func setSplitCompare(_ enabled: Bool) {
        lock.lock()
        splitEnabled = enabled
        lock.unlock()
    }

    /// Move the split-compare divider, 0...1 across the viewfinder.
    func setSplitFraction(_ value: Float) {
        lock.lock()
        splitFraction = min(max(value, 0.05), 0.95)
        lock.unlock()
    }

    /// Set the white balance gains applied after the film cube (the same
    /// place the darkroom's PostGrade applies them).
    func setWhiteBalanceGains(_ gains: SIMD3<Float>) {
        lock.lock()
        wbGains = gains
        lock.unlock()
    }

    /// Tilt-shift band blur strength, 0...1 (0 turns it off).
    func setTiltShift(_ value: Float) {
        lock.lock()
        tilt = min(max(value, 0), 1)
        lock.unlock()
    }

    /// Physical-layer strengths for the look currently in the film slot: the
    /// engine-baked film cubes use 1/1/1; an OpenDRT direct look sets its own
    /// grain and optical glow, with no halation.
    func setFilmFx(grain: Float, halation: Float, glare: Float) {
        lock.lock()
        grainStrength = min(max(grain, 0), 2)
        halationStrength = min(max(halation, 0), 2)
        glareStrength = min(max(glare, 0), 2)
        lock.unlock()
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let queue,
              let stagePipeline, let bloomDownPipeline, let blurPipeline, let compositePipeline,
              let cameraSampler, let lutSampler, let texSampler,
              let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = queue.makeCommandBuffer() else {
            return
        }

        let drawableWidth = Int(view.drawableSize.width.rounded())
        let drawableHeight = Int(view.drawableSize.height.rounded())
        guard drawableWidth > 0, drawableHeight > 0 else { return }
        ensureOffscreen(width: drawableWidth, height: drawableHeight)
        guard let stageTexture = offscreen.stage,
              let bloomA = offscreen.bloomA,
              let bloomB = offscreen.bloomB else { return }

        lock.lock()
        let currentFrame = frame
        let activeFilm = filmTexture ?? placeholderLUT
        let activeStyle = styleTexture ?? placeholderLUT
        let useFilm = lookEnabled && filmTexture != nil && styleTexture == nil
        let useStyle = lookEnabled && styleTexture != nil
        let mirror = mirrored
        let filmEdge = filmSize
        let styleEdge = styleSize
        let rotate = rotate90
        let splitX: Float = splitEnabled ? splitFraction : -1
        let gains = wbGains
        let tiltValue = tilt
        let grain = useFilm ? grainStrength : 0
        let halation = useFilm ? halationStrength : 0
        let glare = useFilm ? glareStrength : 0
        frameSeed += 1
        if frameSeed > 4096 { frameSeed = 1 }
        let seed = frameSeed
        lock.unlock()

        guard let frame = currentFrame, let activeFilm, let activeStyle else {
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
                encoder.endEncoding()
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            return
        }

        var uniforms = FilmViewfinderUniforms()
        let viewWidth = Float(drawableWidth)
        let viewHeight = Float(drawableHeight)
        if frame.width > 0, frame.height > 0 {
            let viewAspect = viewWidth / viewHeight
            // Aspect of the frame as the person sees it (upright portrait).
            let displayAspect: Float = rotate
                ? Float(frame.height) / Float(frame.width)
                : Float(frame.width) / Float(frame.height)
            let scale: SIMD2<Float>
            if displayAspect > viewAspect {
                // Frame is wider than the screen: crop the sides.
                scale = SIMD2<Float>(viewAspect / displayAspect, 1)
            } else {
                // Frame is taller: crop top and bottom.
                scale = SIMD2<Float>(1, displayAspect / viewAspect)
            }
            uniforms.uvScaleFlags = SIMD4<Float>(scale.x, scale.y, rotate ? 1 : 0, mirror ? 1 : 0)
        } else {
            uniforms.uvScaleFlags = SIMD4<Float>(1, 1, rotate ? 1 : 0, mirror ? 1 : 0)
        }
        uniforms.look = SIMD4<Float>(useFilm ? 1 : 0, filmEdge, useStyle ? 1 : 0, styleEdge)
        uniforms.wbTilt = SIMD4<Float>(gains.x, gains.y, gains.z, tiltValue)
        uniforms.fx = SIMD4<Float>(grain, halation, glare, splitX)
        uniforms.misc = SIMD4<Float>(seed, 720.0 / max(viewHeight, 1), 0, 0)
        let uniformLength = MemoryLayout<FilmViewfinderUniforms>.stride

        // 1. Stage: camera -> film cube -> WB -> style cube -> tilt.
        let stagePass = MTLRenderPassDescriptor()
        stagePass.colorAttachments[0].texture = stageTexture
        stagePass.colorAttachments[0].loadAction = .dontCare
        stagePass.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: stagePass) {
            encoder.setRenderPipelineState(stagePipeline)
            encoder.setFragmentBytes(&uniforms, length: uniformLength, index: 0)
            encoder.setFragmentTexture(frame.texture, index: 0)
            encoder.setFragmentTexture(activeFilm, index: 1)
            encoder.setFragmentTexture(activeStyle, index: 2)
            encoder.setFragmentSamplerState(cameraSampler, index: 0)
            encoder.setFragmentSamplerState(lutSampler, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        // 2. Bloom: highlight extraction + quarter-res downsample.
        let bloomPass = MTLRenderPassDescriptor()
        bloomPass.colorAttachments[0].texture = bloomA
        bloomPass.colorAttachments[0].loadAction = .dontCare
        bloomPass.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: bloomPass) {
            encoder.setRenderPipelineState(bloomDownPipeline)
            encoder.setFragmentTexture(stageTexture, index: 0)
            encoder.setFragmentSamplerState(texSampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        // 3. Horizontal blur: bloomA -> bloomB.
        var horizontal = SIMD4<Float>(1.0 / Float(bloomA.width), 0, 0, 0)
        let blurPassH = MTLRenderPassDescriptor()
        blurPassH.colorAttachments[0].texture = bloomB
        blurPassH.colorAttachments[0].loadAction = .dontCare
        blurPassH.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: blurPassH) {
            encoder.setRenderPipelineState(blurPipeline)
            encoder.setFragmentBytes(&horizontal, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentTexture(bloomA, index: 0)
            encoder.setFragmentSamplerState(texSampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        // 4. Vertical blur: bloomB -> bloomA.
        var vertical = SIMD4<Float>(0, 1.0 / Float(bloomB.height), 0, 0)
        let blurPassV = MTLRenderPassDescriptor()
        blurPassV.colorAttachments[0].texture = bloomA
        blurPassV.colorAttachments[0].loadAction = .dontCare
        blurPassV.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: blurPassV) {
            encoder.setRenderPipelineState(blurPipeline)
            encoder.setFragmentBytes(&vertical, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentTexture(bloomB, index: 0)
            encoder.setFragmentSamplerState(texSampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        // 5. Composite: stage + halation + glare + grain -> drawable.
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
            encoder.setRenderPipelineState(compositePipeline)
            encoder.setFragmentBytes(&uniforms, length: uniformLength, index: 0)
            encoder.setFragmentTexture(stageTexture, index: 0)
            encoder.setFragmentTexture(bloomA, index: 1)
            encoder.setFragmentSamplerState(texSampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func ensureOffscreen(width: Int, height: Int) {
        if offscreen.width == width, offscreen.height == height, offscreen.stage != nil {
            return
        }
        guard let device else { return }
        func make(_ w: Int, _ h: Int) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                                     width: max(w, 1),
                                                                     height: max(h, 1),
                                                                     mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        let bloomWidth = max(width / 4, 4)
        let bloomHeight = max(height / 4, 4)
        offscreen = Offscreen(stage: make(width, height),
                              bloomA: make(bloomWidth, bloomHeight),
                              bloomB: make(bloomWidth, bloomHeight),
                              width: width,
                              height: height)
    }
}

/// The live viewfinder: camera frames drawn through the selected film LUT.
struct FilmViewfinderView: UIViewRepresentable {
    let renderer: FilmViewfinderRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.delegate = renderer
        view.backgroundColor = .black
        view.isOpaque = true
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
