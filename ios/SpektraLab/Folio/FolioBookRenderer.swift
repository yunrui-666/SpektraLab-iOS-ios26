//  FolioBookRenderer.swift — Metal implementation of the 3D photo-book renderer
//  (port of BookCurlGlView.kt / Book.metal): a 1536² shadow depth pass and a
//  4× MSAA PBR lighting pass with 32-tap Poisson PCF soft shadows, procedural
//  linen weave, paper fibre micro-relief, cut-edge tinting and gutter occlusion.

import Foundation
import Metal
import MetalKit
import SwiftUI
import UIKit
import simd

// MARK: - shaders (Metal Shading Language)

private let folioShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VIn {
    float4 pos [[attribute(0)]];
    float4 norm [[attribute(1)]];
    float4 coord [[attribute(2)]];
};

struct Uniforms {
    float4x4 camera;
    float4x4 light;
    float4 eye;
    float4 sun;
    float4 settings;
};

struct FragUniforms {
    float4 color;
    float4 params;
    float4 optics;
};

struct VOut {
    float4 position [[position]];
    float3 world;
    float3 norm;
    float4 coord;
    float3 lc;
};

constant float2 kDisk[16] = {
    float2(0.0, 0.0), float2(-0.39, 0.30), float2(0.24, -0.39), float2(0.45, 0.20),
    float2(-0.25, -0.47), float2(-0.77, -0.12), float2(0.12, 0.78), float2(0.66, -0.54),
    float2(-0.61, 0.66), float2(-0.18, -0.93), float2(0.88, 0.47), float2(0.44, 0.68),
    float2(-0.99, 0.15), float2(0.91, -0.10), float2(-0.42, -0.77), float2(-0.64, -0.43)
};

constexpr sampler kNearest(coord::normalized, filter::nearest, address::clamp_to_edge);

vertex VOut bookVS(VIn v [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    VOut o;
    o.position = u.camera * v.pos;
    o.world = v.pos.xyz;
    o.norm = v.norm.xyz;
    o.coord = v.coord;
    float4 lp = u.light * v.pos;
    o.lc = float3(lp.x * 0.5 + 0.5, 0.5 - lp.y * 0.5, lp.z);
    return o;
}

struct ShadowOut {
    float4 position [[position]];
};

vertex ShadowOut shadowVS(VIn v [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    ShadowOut o;
    o.position = u.light * v.pos;
    return o;
}

fragment float4 shadowFS(ShadowOut in [[stage_in]]) {
    return float4(in.position.z, 0.0, 0.0, 1.0);
}

// NOTE: `saturate` is a Metal built-in (metal_common) — do not redefine it,
// otherwise every call becomes ambiguous.

float3 srgbToLinear(float3 c) {
    float3 lo = c / 12.92;
    float3 hi = pow((c + 0.055) / 1.055, float3(2.4));
    return select(hi, lo, c <= float3(0.04045));
}

float3 linearToSrgb(float3 c) {
    c = clamp(c, 0.0, 1.0);
    float3 lo = c * 12.92;
    float3 hi = 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055;
    return select(hi, lo, c <= float3(0.0031308));
}

float2 visibility(float3 n, float3 world, float3 lc, float3 sun, float4 settings,
                  texture2d<float> shadowTex, float2 fragCoord) {
    if (world.x < -320.0 || world.x > 220.0 || world.z < -170.0 || world.z > 235.0) {
        return float2(1.0);
    }
    float2 uv = lc.xy;
    if (uv.x <= 0.01 || uv.y <= 0.01 || uv.x >= 0.99 || uv.y >= 0.99 || lc.z <= 0.0 || lc.z >= 1.0) {
        return float2(1.0);
    }
    float facing = saturate(dot(n, sun));
    if (facing <= 0.02) {
        return float2(0.0, 1.0);
    }
    float2 dx = dfdx(lc.xy);
    float2 dy = dfdy(lc.xy);
    float2 dz = float2(dfdx(lc.z), dfdy(lc.z));
    float det = dx.x * dy.y - dx.y * dy.x;
    float2 slope = abs(det) > 1e-8 ? float2(dy.y * dz.x - dx.y * dz.y, dx.x * dz.y - dy.x * dz.x) / det : float2(0.0);
    float slopeLimit = mix(0.55, 2.4, settings.z);
    slope = clamp(slope, float2(-slopeLimit), float2(slopeLimit)) * float2(1.6, 1.6);
    float texel = settings.x;
    float radius = settings.y;
    float bias = mix(0.0024, 0.00032, smoothstep(0.0, 0.42, facing));
    float receiverBias = texel * (abs(slope.x) + abs(slope.y)) * 0.78 + 0.00012;
    float z = lc.z - mix(bias, max(bias, receiverBias), settings.z);

    float ign = fract(52.9829189 * fract(dot(fragCoord, float2(0.06711056, 0.00583715))));
    float ang = ign * 6.2831853;
    float ca = cos(ang), sa = sin(ang);
    float2x2 rot = float2x2(float2(ca, -sa), float2(sa, ca));

    float d0 = shadowTex.sample(kNearest, uv).r;
    float blocker = 0.0;
    float weight = 0.0;
    for (int i = 0; i < 6; ++i) {
        float2 off = (rot * kDisk[i * 2 + 1]) * texel * (3.0 + 0.65 * radius);
        float d = shadowTex.sample(kNearest, uv + off).r;
        float gap = z + dot(slope, off) - d;
        float w = smoothstep(0.00020, 0.0018, gap);
        blocker += w * max(0.0, gap);
        weight += w;
    }
    if (weight < 0.001 && (z - d0) <= 0.00025) {
        return float2(1.0);
    }
    float depthGap = blocker / max(0.45, weight);
    float penumbra = 1.4 + radius * smoothstep(0.0, 0.30, depthGap);
    float lit = 0.0;
    for (int i = 0; i < 16; ++i) {
        float2 off = (rot * kDisk[i]) * texel * penumbra;
        float d = shadowTex.sample(kNearest, uv + off).r;
        float refZ = z + dot(slope, off);
        lit += (refZ <= d) ? 1.0 : 0.0;
    }
    lit *= 0.0625;
    float contactGate = smoothstep(0.06, 0.28, facing) * smoothstep(0.0006, 0.0022, depthGap);
    float contact = (1.0 - lit) * contactGate * (1.0 - smoothstep(0.003, 0.027, depthGap));
    float fade = smoothstep(0.01, 0.044, 0.5 - max(abs(uv.x - 0.5), abs(uv.y - 0.5)));
    return float2(mix(1.0, lit, fade), 1.0 - contact * fade);
}

float hash21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

float noise2(float2 p) {
    float2 i = floor(p), f = fract(p);
    f *= f * (3.0 - 2.0 * f);
    return mix(mix(hash21(i), hash21(i + float2(1.0, 0.0)), f.x),
               mix(hash21(i + float2(0.0, 1.0)), hash21(i + float2(1.0, 1.0)), f.x), f.y);
}

struct TextureDetail { float gain; float roughness; float anisotropy; float grazes; float2 slope; };

float resolved(float sampleSpan) { return 1.0 - smoothstep(0.20, 0.63, sampleSpan); }
float layerBell(float dist, float w) { float t = dist / w; return exp(-(t * t)); }

TextureDetail linen(float2 p, float2 footprint, float4 optics) {
    float2 spacing = optics.xy;
    float2 q = p / spacing;
    float2 coverage = float2(resolved(footprint.x / spacing.x), resolved(footprint.y / spacing.y));
    float2 warpJitter = float2(noise2(p * float2(4.6, 0.31)), noise2(p * float2(0.38, 4.9))) - 0.5;
    float2 pitch = q + warpJitter * 0.31;
    float2 crossYarn = fract(pitch) - 0.5;
    float2 identity = floor(pitch);
    float2 width = float2(0.288, 0.31) + 0.085 * (float2(noise2(p * float2(3.0, 0.70)), noise2(p * float2(0.66, 3.7))) - 0.5);
    float2 cyw = crossYarn / width;
    float2 yarn = exp(-(cyw * cyw));
    float crossing = cos((pitch.x - 0.5) * 3.14159265) * cos((pitch.y - 0.5) * 3.14159265);
    float above = 0.5 + 0.5 * crossing;
    float2 top = float2(mix(0.31, 0.98, above), mix(0.98, 0.31, above));
    float2 dye = float2(hash21(float2(identity.x, 11.0)), hash21(float2(29.0, identity.y))) - 0.5;
    float2 yarnSignal = (yarn - 0.47) * top * coverage;
    float lengthVar = (noise2(p * float2(0.16, 0.22)) - 0.5) * 0.086;
    float fuzz = (noise2(p * float2(18.0, 22.0)) - 0.5) * 0.15 * resolved(max(footprint.x, footprint.y) * 22.0);
    float lint = smoothstep(0.73, 0.95, noise2(p * float2(10.0, 1.7))) * resolved(footprint.x * 10.0);
    float2 ridgeSlope = -2.0 * crossYarn * yarn / (width * width) * top * coverage;
    TextureDetail m;
    m.gain = 1.0 + dot(yarnSignal, float2(0.53, 0.53) + dye * 0.17) + lengthVar + fuzz + lint * 0.032;
    m.roughness = clamp(optics.z - dot(yarnSignal, float2(0.17, 0.17)) + fuzz * 0.45, 0.48, 0.83);
    m.anisotropy = 0.72;
    m.grazes = optics.w;
    m.slope = ridgeSlope * 0.24;
    return m;
}

float3 grainGrad(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float2 du = 6.0 * f * (1.0 - f);
    float a = hash21(i), b = hash21(i + float2(1.0, 0.0)), c = hash21(i + float2(0.0, 1.0)), d = hash21(i + float2(1.0, 1.0));
    return float3(mix(mix(a, b, u.x), mix(c, d, u.x), u.y),
                  du.x * mix(b - a, d - c, u.y),
                  du.y * mix(c - a, d - b, u.x));
}

TextureDetail paperSurface(int kind, float2 p, float2 footprint, float4 optics) {
    float2 q = p / optics.xy;
    float scale = max(footprint.x / optics.x, footprint.y / optics.y);
    float visible = resolved(scale);
    float3 speck = grainGrad(q);
    TextureDetail m;
    m.gain = 1.0; m.roughness = optics.z; m.anisotropy = 0.0; m.grazes = optics.w; m.slope = float2(0.0);
    if (kind == 3) {
        float3 fibers = grainGrad(float2(q.x + 0.35 * q.y, q.y * 0.83));
        float3 trans = grainGrad(float2(p.y * 6.7 - p.x * 1.15, p.x * 2.8));
        float showLong = resolved(max(footprint.x / optics.x, footprint.y * 2.3));
        float showCross = resolved(max(footprint.y * 6.7, footprint.x * 2.8));
        float pulp = smoothstep(0.48, 0.91, fibers.x) - 0.32;
        m.gain += pulp * 0.17 * showLong + (trans.x - 0.5) * 0.10 * showCross;
        m.slope = fibers.yz * showLong * float2(0.37, 0.18) + trans.zy * showCross * 0.15;
        m.roughness += (fibers.x - 0.5) * showLong * 0.12;
        m.anisotropy = 0.10;
    } else if (kind == 4) {
        float3 pebbles = grainGrad(p * float2(5.0, 5.8));
        float pv = resolved(max(footprint.x, footprint.y) * 5.8);
        m.gain += (pebbles.x - 0.5) * 0.031 * pv + (speck.x - 0.5) * 0.028 * visible;
        m.slope = pebbles.yz * 0.085 * pv + speck.yz * 0.043 * visible;
        m.roughness += (pebbles.x - 0.5) * pv * 0.12;
    } else if (kind == 5) {
        float3 tooth = grainGrad(p * 4.6);
        float tv = resolved(max(footprint.x, footprint.y) * 4.6);
        m.gain += (tooth.x - 0.5) * 0.081 * tv + (speck.x - 0.5) * 0.10 * visible;
        m.slope = tooth.yz * 0.15 * tv + speck.yz * 0.16 * visible;
        m.roughness += (speck.x - 0.5) * visible * 0.10;
    } else {
        float3 pressed = grainGrad(p * float2(2.4, 4.1));
        float coarse = resolved(max(footprint.x, footprint.y) * 4.1);
        float pit = smoothstep(0.53, 0.92, speck.x);
        m.gain += (pressed.x - 0.5) * coarse * 0.126 - (pit - 0.24) * visible * 0.18;
        m.slope = speck.yz * visible * 0.23 + pressed.yz * coarse * 0.12;
        m.roughness += (pit - 0.25) * visible * 0.14;
    }
    return m;
}

float3 cutTint(float2 p, float2 footprint, float caliper, int stock) {
    if (caliper <= 0.0) return float3(1.0);
    float seen = resolved(footprint.y / caliper);
    float z = fract(p.y / caliper + 0.0002);
    float fibers = noise2(p * float2(7.5, 17.0));
    float gv = resolved(max(footprint.x * 7.5, footprint.y * 17.0));
    float edge = abs(z - 0.5) * 2.0;
    if (stock == 2) {
        float coat = smoothstep(0.48, 0.80, edge) * seen;
        float seam = (layerBell(z - 0.12, 0.036) + layerBell(z - 0.88, 0.036)) * seen;
        float3 core = float3(0.84, 0.807, 0.745) + (fibers - 0.5) * 0.12 * gv;
        return mix(mix(float3(0.93), core, seen), float3(1.05, 1.045, 1.02), coat) - seam * 0.115;
    }
    float parting = smoothstep(0.72, 1.0, edge) * seen;
    if (stock == 1) return float3(1.02, 1.03, 1.045) - parting * 0.16 + (fibers - 0.5) * 0.032 * gv;
    return float3(1.0, 0.984, 0.947) - parting * 0.11 + (fibers - 0.5) * 0.10 * gv;
}

float sheenLobe(float3 h, float3 n, float3 t, float3 b, TextureDetail m) {
    float axis = max(0.06, m.roughness * m.roughness);
    float ax = axis * (1.0 - 0.53 * m.anisotropy);
    float ay = axis * (1.0 + 0.70 * m.anisotropy);
    float3 local = float3(dot(t, h) / ax, dot(b, h) / ay, max(0.0, dot(n, h)));
    float d = max(0.04, dot(local, local));
    return 1.0 / (d * d * max(0.08, ax * ay * 3.14159265));
}

fragment float4 bookFS(VOut in [[stage_in]],
                       constant Uniforms &u [[buffer(1)]],
                       constant FragUniforms &m [[buffer(2)]],
                       texture2d<float> art [[texture(0)]],
                       texture2d<float> shadow [[texture(1)]]) {
    int kind = int(m.params.x + 0.5);
    float2 p = in.coord.xy;
    if (kind == 0) {
        float2 sh = visibility(float3(0.0, 1.0, 0.0), in.world, in.lc, u.sun.xyz, u.settings, shadow, in.position.xy);
        float2 wv = in.world.xz / 385.0;
        float broad = exp(-dot(wv, wv));
        float3 base = m.color.xyz * (0.70 + 0.32 * broad + (noise2(p * 0.077) - 0.5) * 0.018);
        float rake = u.settings.z;
        float ambient = 0.67 * (1.0 - rake * 0.08);
        float direct = (0.07 + mix(0.35, 0.64, rake) * saturate(u.sun.y)) * sh.x;
        float exposure = ambient * mix(0.58, 1.0, sh.y) + direct;
        return float4(linearToSrgb(base * exposure), 1.0);
    }

    float3 n = normalize(in.norm);
    float2 dx = dfdx(p);
    float2 dy = dfdy(p);
    float2 footprint = abs(dx) + abs(dy);
    float3 wx = dfdx(in.world);
    float3 wy = dfdy(in.world);
    float det = dx.x * dy.y - dx.y * dy.x;
    float3 rawT = abs(det) > 1e-9 ? (wx * dy.y - wy * dx.y) / det : float3(1.0, 0.0, 0.0);
    float3 rawB = abs(det) > 1e-9 ? (wy * dx.x - wx * dy.x) / det : float3(0.0, 0.0, 1.0);
    rawT -= n * dot(n, rawT);
    float3 tangentFallback = cross(abs(n.y) > 0.95 ? float3(0.0, 0.0, 1.0) : float3(0.0, 1.0, 0.0), n);
    float3 t = normalize(dot(rawT, rawT) > 1e-10 ? rawT : tangentFallback);
    float3 b = cross(n, t);
    b *= dot(b, rawB) < 0.0 ? -1.0 : 1.0;

    TextureDetail md;
    md.gain = 1.0; md.roughness = m.optics.z; md.anisotropy = 0.0; md.grazes = m.optics.w; md.slope = float2(0.0);
    if (kind == 1) md = linen(p, footprint, m.optics);
    else if (kind >= 2 && kind <= 5) md = paperSurface(kind, p, footprint, m.optics);

    float3 v = normalize(u.eye.xyz - in.world);
    float3 l = u.sun.xyz;
    float3 h = normalize(v + l);
    float2 sh = visibility(n, in.world, in.lc, u.sun.xyz, u.settings, shadow, in.position.xy);
    float3 base = m.color.xyz * md.gain;
    float ink = 0.0;
    if (m.params.z > 0.5) {
        float4 texel = art.sample(kNearest, in.coord.zw);
        float3 imgLin = srgbToLinear(texel.rgb);
        ink = texel.a;
        float carrier = (kind == 1 || kind == 2) ? 0.39 : (kind == 4 ? 0.015 : 0.095);
        base = mix(base, imgLin * (1.0 + (md.gain - 1.0) * carrier), ink);
    }
    if (kind == 6) base *= cutTint(p, footprint, m.params.y, int(m.params.w + 0.5));

    float textureRelief = 1.0 - ink * (kind == 4 ? 0.91 : (kind >= 3 ? 0.80 : 0.38));
    float3 ns = normalize(n - (t * md.slope.x + b * md.slope.y) * textureRelief);
    float facing = saturate(dot(ns, l));
    float ambient = 0.48 + 0.19 * saturate(0.52 + n.y * 0.48);
    float spineDistance = length(float2(in.world.x, max(0.0, in.world.y - 3.5)));
    float edgeOcclusion = 1.0 - 0.27 * exp(-spineDistance / 6.5) - 0.09 * exp(-spineDistance / 30.0);
    float rake = u.settings.z;
    ambient *= 1.0 - rake * 0.16;
    float direct = (0.07 + mix(0.35, 0.64, rake) * facing) * sh.x;
    float exposure = (ambient * mix(0.62, 1.0, sh.y) + direct) * edgeOcclusion;
    float side = 1.0 - saturate(abs(n.y));
    exposure *= 1.0 - (kind == 6 ? 0.24 : 0.14) * side;
    if (kind == 6) exposure *= 1.0 - 0.20 * exp(-max(0.0, p.y) / 0.9) * side;
    exposure = mix(exposure, mix(0.91, 1.0, min(1.0, exposure)), ink * sh.x * 0.64);

    float glancing = pow(1.0 - saturate(dot(v, ns)), 3.3);
    float spec = sheenLobe(h, ns, t, b, md) * (0.15 + glancing * 0.85) * max(0.08, facing);
    spec = spec / (1.0 + 0.9 * spec);
    float warpGrazing = (kind == 1) ? pow(saturate(1.0 - abs(dot(h, t))), 6.0) * glancing * 0.21 : 0.0;
    float reflectance = (spec + warpGrazing) * md.grazes * sh.x;
    float colorProtection = (kind == 4) ? 0.58 : 0.26;
    reflectance *= 1.0 - ink * colorProtection;
    return float4(linearToSrgb(base * exposure + reflectance), 1.0);
}
"""

// MARK: - renderer

private struct FolioUniforms {
    var camera: simd_float4x4
    var light: simd_float4x4
    var eye: SIMD4<Float>
    var sun: SIMD4<Float>
    var settings: SIMD4<Float>
}

private struct FolioFragUniforms {
    var color: SIMD4<Float>
    var params: SIMD4<Float>
    var optics: SIMD4<Float>
}

private func mat4(_ m: [Float]) -> simd_float4x4 {
    simd_float4x4(columns: (
        SIMD4<Float>(m[0], m[1], m[2], m[3]),
        SIMD4<Float>(m[4], m[5], m[6], m[7]),
        SIMD4<Float>(m[8], m[9], m[10], m[11]),
        SIMD4<Float>(m[12], m[13], m[14], m[15])
    ))
}

@MainActor
final class FolioBookRenderer: NSObject, @preconcurrency MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let texLoader: MTKTextureLoader
    private let shadowSize = 1536

    private var bookPipeline: MTLRenderPipelineState?
    private var shadowPipeline: MTLRenderPipelineState?
    private var shadowDepthState: MTLDepthStencilState?
    private var mainDepthState: MTLDepthStencilState?

    private var shadowColor: MTLTexture?
    private var shadowDepth: MTLTexture?
    private var whiteTex: MTLTexture?

    private let mesh = FolioMeshBuilder()
    /// Texture cache. Each entry retains its CGImage: keying by ObjectIdentifier
    /// alone let a freed page bitmap's address be reused by a different page,
    /// which showed the wrong artwork on a face.
    private var textures: [ObjectIdentifier: (cg: CGImage, tex: MTLTexture)] = [:]
    private var lastSig: String = ""

    // Double-buffered vertex/index buffers: page turns draw at 60 fps, so the
    // per-frame makeBuffer allocation was replaced by reused shared buffers.
    private let sync = FolioFrameSync()
    private var vb: [MTLBuffer?] = [nil, nil]
    private var ib: [MTLBuffer?] = [nil, nil]
    private var vbCap: [Int] = [0, 0]
    private var ibCap: [Int] = [0, 0]
    private var slot = 0
    private(set) var hasDrawn = false

    /// Human-readable reason when shader compilation or texture creation failed.
    static private(set) var lastError: String?
    private(set) var failure: String?

    /// Set by the studio; consumed on the next draw.
    var state: FolioRenderState?

    init?(device: MTLDevice) {
        guard let q = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = q
        self.texLoader = MTKTextureLoader(device: device)
        super.init()
        do {
            try buildPipelines()
            try buildTargets()
        } catch {
            let msg = "\(error)"
            failure = msg
            FolioBookRenderer.lastError = msg
            NSLog("FolioBookRenderer init failed: \(msg)")
            return nil
        }
    }

    private func buildPipelines() throws {
        let lib = try device.makeLibrary(source: folioShaderSource, options: nil)

        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float4; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float4; vd.attributes[1].offset = 16; vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float4; vd.attributes[2].offset = 32; vd.attributes[2].bufferIndex = 0
        vd.layouts[0].stride = 48
        vd.layouts[0].stepFunction = .perVertex

        let bd = MTLRenderPipelineDescriptor()
        bd.label = "FolioBook"
        bd.vertexFunction = lib.makeFunction(name: "bookVS")
        bd.fragmentFunction = lib.makeFunction(name: "bookFS")
        bd.vertexDescriptor = vd
        bd.colorAttachments[0].pixelFormat = .bgra8Unorm
        bd.depthAttachmentPixelFormat = .depth32Float
        bd.rasterSampleCount = 4
        bookPipeline = try device.makeRenderPipelineState(descriptor: bd)

        let sd = MTLRenderPipelineDescriptor()
        sd.label = "FolioShadow"
        sd.vertexFunction = lib.makeFunction(name: "shadowVS")
        sd.fragmentFunction = lib.makeFunction(name: "shadowFS")
        sd.vertexDescriptor = vd
        sd.colorAttachments[0].pixelFormat = .r32Float
        sd.depthAttachmentPixelFormat = .depth32Float
        sd.rasterSampleCount = 1
        shadowPipeline = try device.makeRenderPipelineState(descriptor: sd)

        let sds = MTLDepthStencilDescriptor()
        sds.depthCompareFunction = .lessEqual
        sds.isDepthWriteEnabled = true
        shadowDepthState = device.makeDepthStencilState(descriptor: sds)
        mainDepthState = device.makeDepthStencilState(descriptor: sds)
    }

    private func buildTargets() throws {
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: shadowSize, height: shadowSize, mipmapped: false)
        cd.usage = [.renderTarget, .shaderRead]
        cd.storageMode = .private
        guard let ct = device.makeTexture(descriptor: cd) else {
            throw NSError(domain: "Folio", code: 1, userInfo: [NSLocalizedDescriptionKey: "shadow colour texture"])
        }
        shadowColor = ct

        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: shadowSize, height: shadowSize, mipmapped: false)
        dd.usage = [.renderTarget]
        dd.storageMode = .private
        guard let dt = device.makeTexture(descriptor: dd) else {
            throw NSError(domain: "Folio", code: 2, userInfo: [NSLocalizedDescriptionKey: "shadow depth texture"])
        }
        shadowDepth = dt

        var px: [UInt8] = [255, 255, 255, 255]
        let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        wd.usage = [.shaderRead]
        if let wt = device.makeTexture(descriptor: wd) {
            wt.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
            whiteTex = wt
        }
    }

    private func texture(for cg: CGImage?) -> MTLTexture? {
        guard let cg = cg else { return whiteTex }
        let key = ObjectIdentifier(cg)
        if let hit = textures[key] { return hit.tex }
        let opts: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .origin: MTKTextureLoader.Origin.topLeft,
            .generateMipmaps: false,
        ]
        guard let t = try? texLoader.newTexture(cgImage: cg, options: opts) else { return whiteTex }
        if textures.count > 48 { textures.removeAll() }
        textures[key] = (cg, t)
        return t
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay()
    }

    func draw(in view: MTKView) {
        guard let state = state,
              let bookPipeline = bookPipeline,
              let shadowPipeline = shadowPipeline,
              let cb = queue.makeCommandBuffer() else { return }

        let w = Float(view.bounds.width)
        let h = Float(view.bounds.height)
        guard w > 1, h > 1 else { return }

        // clear colour = desk colour (matches the engine's glClearColor); set before fetching the pass
        let deskArgb = state.deskColor ?? state.surface.light
        view.clearColor = MTLClearColor(red: Double((deskArgb >> 16) & 0xff) / 255,
                                        green: Double((deskArgb >> 8) & 0xff) / 255,
                                        blue: Double(deskArgb & 0xff) / 255,
                                        alpha: 1)

        guard let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor else { return }

        // --- build mesh
        let form = FolioEngine.buildMesh(state, mesh)
        guard mesh.vertexCount > 0, mesh.indexCount > 0, !mesh.parts.isEmpty else { return }
        let vLen = mesh.vertexCount * 12 * MemoryLayout<Float>.stride
        let iLen = mesh.indexCount * MemoryLayout<UInt32>.stride

        sync.sem.wait()
        let s = slot
        slot = (slot + 1) % 2
        if vb[s] == nil || vbCap[s] < vLen {
            guard let b = device.makeBuffer(length: max(vLen, 512 * 1024), options: .storageModeShared) else {
                sync.sem.signal()
                return
            }
            vb[s] = b
            vbCap[s] = b.length
        }
        if ib[s] == nil || ibCap[s] < iLen {
            guard let b = device.makeBuffer(length: max(iLen, 512 * 1024), options: .storageModeShared) else {
                sync.sem.signal()
                return
            }
            ib[s] = b
            ibCap[s] = b.length
        }
        guard let vBuf = vb[s], let iBuf = ib[s] else { sync.sem.signal(); return }
        mesh.verts.withUnsafeBytes { raw in
            if let base = raw.baseAddress { vBuf.contents().copyMemory(from: base, byteCount: vLen) }
        }
        mesh.idxs.withUnsafeBytes { raw in
            if let base = raw.baseAddress { iBuf.contents().copyMemory(from: base, byteCount: iLen) }
        }

        // --- camera
        let p = state.turning ? FolioEngine.unit(state.progress) : 0
        let isTurning = state.turning && p > 0.0005 && p < 0.9995
        let effectiveClosed = (state.turning && p >= 0.9995) ? state.toClosed : state.fromClosed
        let rightRect: CGRect
        if isTurning {
            rightRect = FolioScene.interpolatedRight(CGFloat(w), CGFloat(h), CGFloat(state.insetTop), CGFloat(state.insetBottom),
                                                     fromClosed: state.fromClosed, toClosed: state.toClosed,
                                                     progress: CGFloat(p), single: state.single)
        } else {
            rightRect = FolioScene.frame(CGFloat(w), CGFloat(h), CGFloat(state.insetTop), CGFloat(state.insetBottom),
                                         closed: effectiveClosed, single: state.single)
        }
        let motion = p * p * (3 - 2 * p)
        let startH = form.restingFaceHeight(closed: state.fromClosed, rightSheets: state.fromRightSheets)
        let endH = state.turning ? form.restingFaceHeight(closed: state.toClosed, rightSheets: state.toRightSheets) : startH
        let pageH = startH + (endH - startH) * motion
        let flat = min(max(state.flat, 0), 1)
        let camSurfaceH = form.readingCameraHeight + (pageH - form.readingCameraHeight) * flat
        let cam = FolioEngine.camera(rightPage: rightRect, viewW: w, viewH: h, surface: camSurfaceH, flat: flat)
        let vp = cam.viewProj(aspect: w / max(1, h))

        var uniforms = FolioUniforms(
            camera: mat4(vp.mat),
            light: mat4(FolioEngine.lightMatrix),
            eye: SIMD4<Float>(vp.eye[0], vp.eye[1], vp.eye[2], 1),
            sun: SIMD4<Float>(FolioEngine.lightDir[0], FolioEngine.lightDir[1], FolioEngine.lightDir[2], 0),
            settings: SIMD4<Float>(1 / Float(shadowSize), 14, 0, 0)
        )

        // --- pass 1: shadow depth map
        if let shadowColor = shadowColor, let shadowDepth = shadowDepth {
            let sd = MTLRenderPassDescriptor()
            sd.colorAttachments[0].texture = shadowColor
            sd.colorAttachments[0].loadAction = .dontCare
            sd.colorAttachments[0].storeAction = .store
            sd.depthAttachment.texture = shadowDepth
            sd.depthAttachment.loadAction = .clear
            sd.depthAttachment.clearDepth = 1.0
            sd.depthAttachment.storeAction = .dontCare
            if let enc = cb.makeRenderCommandEncoder(descriptor: sd) {
                enc.setRenderPipelineState(shadowPipeline)
                enc.setDepthStencilState(shadowDepthState)
                enc.setCullMode(.none)
                enc.setVertexBuffer(vBuf, offset: 0, index: 0)
                enc.setVertexBytes(&uniforms, length: MemoryLayout<FolioUniforms>.stride, index: 1)
                for part in mesh.parts where part.castsShadow {
                    enc.drawIndexedPrimitives(type: .triangle,
                                              indexCount: part.indexCount,
                                              indexType: .uint32,
                                              indexBuffer: iBuf,
                                              indexBufferOffset: part.indexStart * 4)
                }
                enc.endEncoding()
            }
        }

        // --- pass 2: main PBR pass
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else {
            sync.sem.signal()
            return
        }
        enc.setRenderPipelineState(bookPipeline)
        enc.setDepthStencilState(mainDepthState)
        enc.setCullMode(.none)
        enc.setVertexBuffer(vBuf, offset: 0, index: 0)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<FolioUniforms>.stride, index: 1)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<FolioUniforms>.stride, index: 1)
        if let shadowColor = shadowColor {
            enc.setFragmentTexture(shadowColor, index: 1)
        }
        for part in mesh.parts {
            let fin = part.finish
            let pr = fin.props
            var fu = FolioFragUniforms(
                color: SIMD4<Float>(fin.r, fin.g, fin.b, 1),
                params: SIMD4<Float>(Float(fin.kind), fin.detail, part.artwork != nil ? 1 : 0, fin.cutCode),
                optics: SIMD4<Float>(pr.gx, pr.gy, pr.roughness, pr.grazing)
            )
            enc.setFragmentBytes(&fu, length: MemoryLayout<FolioFragUniforms>.stride, index: 2)
            enc.setFragmentTexture(texture(for: part.artwork), index: 0)
            enc.drawIndexedPrimitives(type: .triangle,
                                      indexCount: part.indexCount,
                                      indexType: .uint32,
                                      indexBuffer: iBuf,
                                      indexBufferOffset: part.indexStart * 4)
        }
        enc.endEncoding()

        hasDrawn = true
        let sem = sync
        cb.addCompletedHandler { _ in sem.sem.signal() }
        cb.present(drawable)
        cb.commit()
    }
}

/// Holds the in-flight frame semaphore so the Metal completion handler can
/// signal it without touching main-actor state.
private final class FolioFrameSync: @unchecked Sendable {
    let sem = DispatchSemaphore(value: 2)
}

// MARK: - stage (view + renderer pair)

@MainActor
final class FolioStage {
    let view: MTKView
    let renderer: FolioBookRenderer?
    private(set) var lastState: FolioRenderState?
    private var retryTask: Task<Void, Never>?

    init() {
        let dev = MTLCreateSystemDefaultDevice()
        let mtk = MTKView(frame: .zero, device: dev)
        var r: FolioBookRenderer?
        if let dev = dev { r = FolioBookRenderer(device: dev) }
        self.view = mtk
        self.renderer = r
        mtk.delegate = r
        mtk.colorPixelFormat = .bgra8Unorm
        mtk.depthStencilPixelFormat = .depth32Float
        mtk.sampleCount = 4
        mtk.isPaused = true
        mtk.enableSetNeedsDisplay = true
        mtk.framebufferOnly = true
        mtk.autoResizeDrawable = true
        mtk.isOpaque = true
        mtk.backgroundColor = UIColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1)
    }

    /// Set when the Metal renderer could not start; shown over the stage.
    var errorText: String? {
        if MTLCreateSystemDefaultDevice() == nil { return "此设备不支持 Metal" }
        if let f = renderer?.failure ?? FolioBookRenderer.lastError { return "渲染器初始化失败：\(f)" }
        if renderer == nil { return "渲染器初始化失败" }
        return nil
    }

    func present(_ state: FolioRenderState) {
        lastState = state
        renderer?.state = state
        view.setNeedsDisplay()
        // Only chase the first frame: once the view is laid out and has drawn,
        // extra retries just churn tasks during page turns.
        if view.bounds.width < 1 || view.window == nil || renderer?.hasDrawn == false {
            scheduleRetry()
        }
    }

    /// The first draw can be requested before the view has been laid out (bounds
    /// still zero, or not yet in a window); redraw a couple of times afterwards.
    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            for delay in [80, 220, 520] {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled { return }
                self?.view.setNeedsDisplay()
            }
        }
    }
}

// MARK: - SwiftUI canvas

struct FolioBookCanvas: UIViewRepresentable {
    let stage: FolioStage

    func makeUIView(context: Context) -> MTKView { stage.view }

    func updateUIView(_ uiView: MTKView, context: Context) {
        uiView.setNeedsDisplay()
    }
}
