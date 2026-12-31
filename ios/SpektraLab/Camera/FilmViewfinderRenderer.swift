//  FilmViewfinderRenderer.swift — the live viewfinder's Metal side.
//
//  `FilmCameraController` hands each BGRA frame from `AVCaptureVideoDataOutput`
//  to `submit(pixelBuffer:)` on the capture queue. The renderer wraps it as a
//  Metal texture through `CVMetalTextureCache` and keeps only the newest one.
//  `draw(in:)` runs on the main thread at the display's cadence and draws the
//  newest frame through the selected film's 3D LUT (or straight through when
//  the preview is turned off, or left of the split-compare boundary). All
//  shared state sits behind `lock`.

import CoreGraphics
import CoreVideo
import Foundation
import Metal
import MetalKit
import SwiftUI

/// Layout must match `FilmViewfinderUniforms` in FilmViewfinder.metal: 32 bytes.
struct FilmViewfinderUniforms {
    var uvScale = SIMD2<Float>(1, 1)
    /// x: 1 when the frame is the sensor's landscape buffer and the shader
    /// has to rotate it 90° clockwise into portrait.
    var flags = SIMD2<Float>(0, 0)
    var mirror: Float = 0
    var useLUT: Float = 0
    var lutSize: Float = 32
    /// Display-space split boundary for original-vs-film compare; < 0 = off.
    var splitX: Float = -1
    /// White balance gains applied to the frame before the film look.
    var wbGains = SIMD3<Float>(1, 1, 1)
    /// Tilt-shift band blur strength (0 = off).
    var tilt: Float = 0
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
    private var lutTexture: MTLTexture?
    private var lutEnabled = true
    private var mirrored = false
    private var lutSize: Float = 32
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
    /// Width/height of the most recent frame in its upright (display)
    /// orientation, so a portrait buffer and a rotated landscape buffer both
    /// report the same thing.
    private var videoFrameAspect: CGFloat = 3.0 / 4.0

    let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?
    private let cameraSampler: MTLSamplerState?
    private let lutSampler: MTLSamplerState?
    private let textureCache: CVMetalTextureCache?
    /// A 1×1×1 3D texture bound when no LUT is installed, so the shader's
    /// texture(1) binding is always valid.
    private let placeholderLUT: MTLTexture?

    override init() {
        let device = MTLCreateSystemDefaultDevice()
        var queue: MTLCommandQueue?
        var pipeline: MTLRenderPipelineState?
        var cameraSampler: MTLSamplerState?
        var lutSampler: MTLSamplerState?
        var cache: CVMetalTextureCache?
        var placeholder: MTLTexture?

        if let device {
            queue = device.makeCommandQueue()
            if let library = try? device.makeDefaultLibrary(bundle: .main),
               let vertex = library.makeFunction(name: "filmViewfinderVertex"),
               let fragment = library.makeFunction(name: "filmViewfinderFragment") {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = vertex
                descriptor.fragmentFunction = fragment
                descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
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
        self.pipeline = pipeline
        self.cameraSampler = cameraSampler
        self.lutSampler = lutSampler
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

    /// Install (or clear) the film cube. `cube` is interleaved RGBA half
    /// floats, r fastest then g then b, `size` entries per axis.
    func updateLUT(cube: [Float16]?, size: Int) {
        guard let device, let cube, size > 0 else {
            lock.lock()
            lutTexture = nil
            lock.unlock()
            return
        }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return }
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
        lock.lock()
        lutTexture = texture
        lutSize = Float(size)
        lock.unlock()
    }

    func setLUTEnabled(_ enabled: Bool) {
        lock.lock()
        lutEnabled = enabled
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

    /// Set the white balance gains applied to the frame before the film look.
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

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let queue, let pipeline, let cameraSampler, let lutSampler,
              let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }

        lock.lock()
        let frame = self.frame
        let activeLUT = lutTexture ?? placeholderLUT
        let useLUT = lutEnabled && lutTexture != nil
        let mirror = mirrored
        let lutSize = self.lutSize
        let rotate90 = self.rotate90
        let splitX: Float = splitEnabled ? splitFraction : -1
        let gains = wbGains
        let tiltValue = tilt
        lock.unlock()

        if let frame, let activeLUT {
            var uniforms = FilmViewfinderUniforms()
            let viewWidth = Float(view.drawableSize.width)
            let viewHeight = Float(view.drawableSize.height)
            if viewWidth > 0, viewHeight > 0, frame.width > 0, frame.height > 0 {
                let viewAspect = viewWidth / viewHeight
                // Aspect of the frame as the person sees it (upright portrait).
                let displayAspect: Float = rotate90
                    ? Float(frame.height) / Float(frame.width)
                    : Float(frame.width) / Float(frame.height)
                if displayAspect > viewAspect {
                    // Frame is wider than the screen: crop the sides.
                    uniforms.uvScale = SIMD2<Float>(viewAspect / displayAspect, 1)
                } else {
                    // Frame is taller: crop top and bottom.
                    uniforms.uvScale = SIMD2<Float>(1, displayAspect / viewAspect)
                }
            }
            uniforms.flags = SIMD2<Float>(rotate90 ? 1 : 0, 0)
            uniforms.mirror = mirror ? 1 : 0
            uniforms.useLUT = useLUT ? 1 : 0
            uniforms.lutSize = lutSize
            uniforms.splitX = splitX
            uniforms.wbGains = gains
            uniforms.tilt = tiltValue

            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FilmViewfinderUniforms>.stride, index: 0)
            encoder.setFragmentTexture(frame.texture, index: 0)
            encoder.setFragmentTexture(activeLUT, index: 1)
            encoder.setFragmentSamplerState(cameraSampler, index: 0)
            encoder.setFragmentSamplerState(lutSampler, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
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
        view.preferredFramesPerSecond = 30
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
