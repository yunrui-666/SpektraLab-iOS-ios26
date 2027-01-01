//  FilmViewfinder.metal — the live viewfinder.
//
//  A three-stage Metal pipeline that runs at display cadence and keeps the
//  camera frame close to what the darkroom's engine print looks like:
//
//    1. `vfStageFragment`  camera frame -> film cube (baked by SpektraEngine)
//       -> white balance -> style cube -> tilt-shift, matching the darkroom's
//       order (`engine print` then `PostGrade`: WB, style LUT, tilt).
//    2. `vfBloomDownFragment` + `vfBlurFragment`  highlight bloom at quarter
//       resolution, which the last pass turns into halation (red-orange
//       highlight bleed) and veiling glare (low-frequency lift).
//    3. `vfCompositeFragment`  adds halation, glare and a density-shaped
//       procedural grain, then clamps for the drawable.
//
//  Film cubes are sampled on a grid uniform in linear light (more samples in
//  the shadows); style cubes are sampled on a uniform sRGB grid, the same way
//  Core Image's colour cube sees them. Split compare (original | film) is
//  respected by the stage pass, and the bloom/grain layers are masked to the
//  film side.
//
//  Compiled by Xcode into the app's default metallib (same lane as
//  Canvas.metal, separate from the engine's safe-math kernels).

#include <metal_stdlib>
using namespace metal;

/// Uniforms shared with `FilmViewfinderRenderer`, laid out as float4 groups so
/// both sides agree byte for byte (80 bytes).
struct FilmViewfinderUniforms {
    /// xy: aspect-fill uv scale; z: 1 when the buffer must be rotated 90°
    /// into portrait; w: 1 for the front camera mirror.
    float4 uvScaleFlags;
    /// x: film cube active; y: film cube edge; z: style cube active;
    /// w: style cube edge.
    float4 look;
    /// xyz: white balance gains (1,1,1 = 6500 K neutral); w: tilt-shift.
    float4 wbTilt;
    /// x: grain strength; y: halation strength; z: glare strength;
    /// w: split-compare boundary (< 0 = off).
    float4 fx;
    /// x: per-frame grain seed; y: grain cell scale; zw unused.
    float4 misc;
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

static float3 vfSrgbDecode(float3 c) {
    float3 lo = c / 12.92;
    float3 hi = pow(max(c + 0.055, 0.055) / 1.055, 2.4);
    return mix(lo, hi, step(float3(0.04045), c));
}

/// Sample the camera at a display-space position (s right, t down).
static float4 vfSampleCamera(texture2d<float> camera,
                             sampler camSampler,
                             float2 display,
                             constant FilmViewfinderUniforms& u) {
    float2 st = clamp(display, 0.0, 1.0);
    st = 0.5 + (st - 0.5) * u.uvScaleFlags.xy;
    st = clamp(st, 0.0, 1.0);
    if (u.uvScaleFlags.w > 0.5) {
        st.x = 1.0 - st.x;
    }
    float2 uv = st;
    if (u.uvScaleFlags.z > 0.5) {
        // Landscape sensor buffer -> portrait: rotate 90° clockwise.
        uv = float2(st.y, 1.0 - st.x);
    }
    return camera.sample(camSampler, uv);
}

/// Film print cube: grid points are uniform in linear light, outputs are
/// display-referred sRGB.
static float3 vfFilmLook(texture3d<float> filmLUT,
                         sampler lutSampler,
                         float filmSize,
                         float3 c) {
    float3 lin = clamp(vfSrgbDecode(clamp(c, 0.0, 1.0)), 0.0, 1.0);
    float3 coord = (lin * (filmSize - 1.0) + 0.5) / filmSize;
    return filmLUT.sample(lutSampler, coord, level(0)).rgb;
}

/// Style cube: grid points are uniform in sRGB-encoded values, like Core
/// Image's colour cube.
static float3 vfStyleLook(texture3d<float> styleLUT,
                          sampler lutSampler,
                          float styleSize,
                          float3 c) {
    float3 v = clamp(c, 0.0, 1.0);
    float3 coord = (v * (styleSize - 1.0) + 0.5) / styleSize;
    return styleLUT.sample(lutSampler, coord, level(0)).rgb;
}

/// The whole look at one display position, in the darkroom's order:
/// film cube -> white balance -> style cube. On the original side of the
/// split-compare divider only the white balance applies.
static float3 vfGradeAt(float2 display,
                        texture2d<float> camera,
                        texture3d<float> filmLUT,
                        texture3d<float> styleLUT,
                        sampler camSampler,
                        sampler lutSampler,
                        constant FilmViewfinderUniforms& u) {
    float3 c = clamp(vfSampleCamera(camera, camSampler, display, u).rgb, 0.0, 1.0);
    if (u.fx.w >= 0.0) {
        float screenX = clamp(0.5 + (display.x - 0.5) * u.uvScaleFlags.x, 0.0, 1.0);
        if (screenX < u.fx.w) {
            return c * u.wbTilt.xyz;
        }
    }
    // White balance first on the camera frame, then the film cube, then the
    // style cube - the original viewfinder order, so the preview matches the
    // version before the v29 reorder (same result the darkroom prints).
    c = clamp(c * u.wbTilt.xyz, 0.0, 1.0);
    if (u.look.x > 0.5) {
        c = vfFilmLook(filmLUT, lutSampler, u.look.y, c);
    }
    if (u.look.z > 0.5) {
        c = vfStyleLook(styleLUT, lutSampler, u.look.w, c);
    }
    return c;
}

/// Stage pass: the look, written to the offscreen half-float texture.
fragment float4 vfStageFragment(FilmViewfinderVertexOut in [[stage_in]],
                                texture2d<float> camera [[texture(0)]],
                                texture3d<float> filmLUT [[texture(1)]],
                                texture3d<float> styleLUT [[texture(2)]],
                                sampler camSampler [[sampler(0)]],
                                sampler lutSampler [[sampler(1)]],
                                constant FilmViewfinderUniforms& u [[buffer(0)]]) {
    float2 display = clamp(in.uv, 0.0, 1.0);
    float3 rgb;
    if (u.wbTilt.w > 0.001) {
        // Horizontal band tilt-shift: sharp through the middle, blurred by
        // a ring of taps whose radius grows toward the top and bottom. Each
        // tap runs the full look chain, so the blur sits after the grade
        // exactly where the darkroom applies it.
        float d = abs(display.y - 0.5);
        float f = smoothstep(0.20, 0.42, d) * u.wbTilt.w;
        float r = 0.016 * f;
        const float2 offs[8] = {
            float2(1.0, 0.0), float2(0.7071, 0.7071), float2(0.0, 1.0), float2(-0.7071, 0.7071),
            float2(-1.0, 0.0), float2(-0.7071, -0.7071), float2(0.0, -1.0), float2(0.7071, -0.7071)
        };
        float3 sum = float3(0.0);
        for (int i = 0; i < 8; i++) {
            sum += vfGradeAt(display + offs[i] * r, camera, filmLUT, styleLUT,
                             camSampler, lutSampler, u);
        }
        float3 centre = vfGradeAt(display, camera, filmLUT, styleLUT,
                                  camSampler, lutSampler, u);
        rgb = mix(centre, sum / 8.0, clamp(f, 0.0, 1.0));
    } else {
        rgb = vfGradeAt(display, camera, filmLUT, styleLUT,
                        camSampler, lutSampler, u);
    }
    return float4(rgb, 1.0);
}

/// Highlight extraction + 4x downsample for the bloom chain.
fragment float4 vfBloomDownFragment(FilmViewfinderVertexOut in [[stage_in]],
                                    texture2d<float> stage [[texture(0)]],
                                    sampler texSampler [[sampler(0)]]) {
    float2 uv = clamp(in.uv, 0.0, 1.0);
    float2 ts = float2(1.0 / float(stage.get_width()), 1.0 / float(stage.get_height()));
    float3 c = float3(0.0);
    const float2 offs[4] = {
        float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0), float2(1.0, 1.0)
    };
    for (int i = 0; i < 4; i++) {
        c += stage.sample(texSampler, clamp(uv + offs[i] * ts, 0.0, 1.0)).rgb;
    }
    c *= 0.25;
    float l = max(c.r, max(c.g, c.b));
    float w = smoothstep(0.70, 0.97, l);
    return float4(max(c, 0.0) * w, 1.0);
}

/// Separable 9-tap gaussian; `dir` is the step in uv (xy) for the axis.
fragment float4 vfBlurFragment(FilmViewfinderVertexOut in [[stage_in]],
                               texture2d<float> src [[texture(0)]],
                               sampler texSampler [[sampler(0)]],
                               constant float4& dir [[buffer(0)]]) {
    float2 uv = clamp(in.uv, 0.0, 1.0);
    float3 sum = src.sample(texSampler, uv).rgb * 0.227027;
    const float w[4] = {0.1945946, 0.1216216, 0.054054, 0.016216};
    for (int i = 0; i < 4; i++) {
        float2 o = dir.xy * float(i + 1) * 1.5;
        sum += (src.sample(texSampler, clamp(uv + o, 0.0, 1.0)).rgb
              + src.sample(texSampler, clamp(uv - o, 0.0, 1.0)).rgb) * w[i];
    }
    return float4(sum, 1.0);
}

static float vfHash(float2 p) {
    float3 p3 = fract(float3(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

/// Final pass: halation, veiling glare, grain, clamp for the drawable.
fragment float4 vfCompositeFragment(FilmViewfinderVertexOut in [[stage_in]],
                                    texture2d<float> stage [[texture(0)]],
                                    texture2d<float> bloom [[texture(1)]],
                                    sampler texSampler [[sampler(0)]],
                                    constant FilmViewfinderUniforms& u [[buffer(0)]]) {
    float2 uv = clamp(in.uv, 0.0, 1.0);
    float3 c = stage.sample(texSampler, uv).rgb;
    float3 glow = max(bloom.sample(texSampler, uv).rgb, 0.0);
    float mask = 1.0;
    if (u.fx.w >= 0.0) {
        float screenX = clamp(0.5 + (uv.x - 0.5) * u.uvScaleFlags.x, 0.0, 1.0);
        mask = screenX >= u.fx.w ? 1.0 : 0.0;
    }
    if (mask > 0.5) {
        // Halation: highlights bleeding through the film base, red-orange.
        c += glow * float3(0.95, 0.30, 0.11) * (u.fx.y * 0.90);
        // Veiling glare: low-frequency additive lift over the whole frame.
        c += glow * (u.fx.z * 0.22);
        if (u.fx.x > 0.001 && u.look.x > 0.5) {
            // Grain only on the film path: a style look in the darkroom
            // skips the engine, so it has no grain either.
            float2 cell = in.position.xy * u.misc.y;
            float n1 = vfHash(floor(cell) + u.misc.x * 13.7);
            float n2 = vfHash(floor(cell * 2.0) + float2(19.3, 7.1) + u.misc.x * 5.3);
            float n = (n1 * 0.62 + n2 * 0.38) * 2.0 - 1.0;
            float lum = clamp(dot(c, float3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
            float density = 0.30 + 0.70 * (1.0 - abs(2.0 * lum - 1.0));
            float amp = u.fx.x * 0.052 * density;
            c += n * amp;
            c.r += (n1 - 0.5) * amp * 0.30;
            c.b -= (n1 - 0.5) * amp * 0.15;
        }
    }
    return float4(clamp(c, 0.0, 1.0), 1.0);
}
