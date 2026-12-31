//  FilmViewfinder.metal — the live viewfinder.
//
//  Draws the camera's frame through the selected film's 3D LUT: one
//  full-screen triangle, aspect-fill sampling, optional 90° rotation for the
//  sensor's native landscape buffers, optional front-camera mirror, and an
//  optional split-compare boundary (original on the left, film on the right).
//  Compiled by Xcode into the app's default metallib (same lane as
//  Canvas.metal, separate from the engine's safe-math kernels).

#include <metal_stdlib>
using namespace metal;

/// Uniforms shared with `FilmViewfinderRenderer`. Both sides keep this layout
/// byte for byte (32 bytes).
struct FilmViewfinderUniforms {
    float2 uvScale;
    /// x: 1 when the delivered frame is the sensor's landscape buffer and
    /// must be rotated 90° clockwise to stand upright in portrait; 0 when
    /// AVFoundation already handed us a portrait frame.
    float2 flags;
    float mirror;
    float useLUT;
    float lutSize;
    /// Split compare boundary in display-space x (0...1). Negative = off.
    float splitX;
    /// White balance gains (1,1,1 = the camera's neutral 6500 K).
    float3 wbGains;
};

struct FilmViewfinderVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex FilmViewfinderVertexOut filmViewfinderVertex(uint vertexID [[vertex_id]]) {
    // (-1,-1) (3,-1) (-1,3) — one triangle, twice the area, clipped.
    float2 positions[3] = {float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0)};
    float2 uv[3] = {float2(0.0, 1.0), float2(2.0, 1.0), float2(0.0, -1.0)};

    FilmViewfinderVertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    out.uv = uv[vertexID];
    return out;
}

fragment float4 filmViewfinderFragment(FilmViewfinderVertexOut in [[stage_in]],
                                       texture2d<float> camera [[texture(0)]],
                                       texture3d<float> lut [[texture(1)]],
                                       sampler camSampler [[sampler(0)]],
                                       sampler lutSampler [[sampler(1)]],
                                       constant FilmViewfinderUniforms& u [[buffer(0)]]) {
    // Everything below happens in upright display space (s right, t down):
    // aspect-fill crop first, then mirror, then map onto the sensor buffer.
    float2 st = clamp(in.uv, 0.0, 1.0);
    st = 0.5 + (st - 0.5) * u.uvScale;
    st = clamp(st, 0.0, 1.0);
    // Display-space x of this pixel (before mirroring the sample coordinate).
    float screenX = st.x;
    if (u.mirror > 0.5) {
        st.x = 1.0 - st.x;
    }
    float2 uv = st;
    if (u.flags.x > 0.5) {
        // Landscape sensor buffer -> portrait: rotate 90° clockwise.
        uv = float2(st.y, 1.0 - st.x);
    }
    float4 color = camera.sample(camSampler, uv);
    // White balance first (the colour temperature / tint dials), then the
    // film look on top of the balanced frame.
    float3 rgb = color.rgb * u.wbGains;
    bool splitOn = u.splitX >= 0.0;
    bool applyLook = u.useLUT > 0.5 && (!splitOn || screenX >= u.splitX);
    if (applyLook) {
        float3 c = clamp(rgb, 0.0, 1.0);
        // Texel centres, not edges: maps 0..1 onto the first..last entry.
        float3 coord = (c * (u.lutSize - 1.0) + 0.5) / u.lutSize;
        rgb = lut.sample(lutSampler, coord, level(0)).rgb;
    }
    return float4(rgb, 1.0);
}
