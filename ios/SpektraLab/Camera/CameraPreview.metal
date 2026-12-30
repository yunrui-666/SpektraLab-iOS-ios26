//  CameraPreview.metal — the live viewfinder.
//
//  Draws the camera's frame through the selected film's 3D LUT: one
//  full-screen triangle, aspect-fill sampling, optional front-camera mirror.
//  Compiled by Xcode into the app's default metallib (same lane as
//  Canvas.metal, separate from the engine's safe-math kernels).

#include <metal_stdlib>
using namespace metal;

/// Uniforms shared with `CameraPreviewRenderer`. Both sides keep this layout
/// byte for byte (32 bytes).
struct CameraPreviewUniforms {
    float2 uvScale;
    float2 padding;
    float mirror;
    float useLUT;
    float lutSize;
    float padding2;
};

struct CameraPreviewVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex CameraPreviewVertexOut cameraPreviewVertex(uint vertexID [[vertex_id]]) {
    // (-1,-1) (3,-1) (-1,3) — one triangle, twice the area, clipped.
    float2 positions[3] = {float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0)};
    float2 uv[3] = {float2(0.0, 1.0), float2(2.0, 1.0), float2(0.0, -1.0)};

    CameraPreviewVertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    out.uv = uv[vertexID];
    return out;
}

fragment float4 cameraPreviewFragment(CameraPreviewVertexOut in [[stage_in]],
                                      texture2d<float> camera [[texture(0)]],
                                      texture3d<float> lut [[texture(1)]],
                                      sampler camSampler [[sampler(0)]],
                                      sampler lutSampler [[sampler(1)]],
                                      constant CameraPreviewUniforms& u [[buffer(0)]]) {
    float2 raw = clamp(in.uv, 0.0, 1.0);
    if (u.mirror > 0.5) {
        raw.x = 1.0 - raw.x;
    }
    float2 uv = 0.5 + (raw - 0.5) * u.uvScale;
    float4 color = camera.sample(camSampler, uv);
    float3 rgb = color.rgb;
    if (u.useLUT > 0.5) {
        float3 c = clamp(rgb, 0.0, 1.0);
        // Texel centres, not edges: maps 0..1 onto the first..last entry.
        float3 coord = (c * (u.lutSize - 1.0) + 0.5) / u.lutSize;
        rgb = lut.sample(lutSampler, coord, level(0)).rgb;
    }
    return float4(rgb, 1.0);
}
