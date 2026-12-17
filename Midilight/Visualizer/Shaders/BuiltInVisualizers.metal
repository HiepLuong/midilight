#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct ColorVertexOut {
    float4 position [[position]];
    float4 color;
};

struct PointVertexOut {
    float4 position [[position]];
    float4 color;
    float pointSize [[point_size]];
};

struct BokehVertexOut {
    float4 position [[position]];
    float2 localUV;
    float4 color;
};

struct VisualizerFrameUniforms {
    float time;
    float deltaTime;
    float2 resolution;

    float rmsEnergy;
    float bassEnergy;
    float midEnergy;
    float trebleEnergy;

    float onsetImpulse;
    float sustainAmount;
    float pitchCentroid;
    float crossfadeAlpha;

    float4 primaryColor;
    float4 secondaryColor;
    float4 accentColor;

    float feedbackDecay;
    float motionSpeed;
    float audioSensitivity;
    float midiSensitivity;

    float sustainGlow;
    uint lookaheadNoteCount;
    uint presetIndex;
    uint isPlaying;
};

struct LookaheadNoteGPU {
    float startTimeOffset;
    float duration;
    float midiPitch;
    float velocity;
    float isBlackKey;
    float pad0;
    float pad1;
    float pad2;
};

constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);

inline float2 toMetalTexUV(float2 uv) {
    return float2(uv.x, 1.0 - uv.y);
}

inline float sampleSpectrum(texture2d<float> audioTex, float x) {
    return audioTex.sample(linearClamp, float2(clamp(x, 0.0, 1.0), 0.25)).r;
}

inline float sampleWaveform(texture2d<float> audioTex, float x) {
    return audioTex.sample(linearClamp, float2(clamp(x, 0.0, 1.0), 0.75)).r;
}

inline float sampleKeyEnergy(texture2d<float> midiTex, float keyNorm) {
    return midiTex.sample(linearClamp, float2(clamp(keyNorm, 0.0, 1.0), 0.5)).r;
}

inline float hash11(float p) {
    p = fract(p * 0.1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

inline float noise2D(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

inline float fbm(float2 p) {
    float value = 0.0;
    float amp = 0.5;
    float2x2 rot = float2x2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 5; i++) {
        value += amp * noise2D(p);
        p = rot * p * 2.03 + float2(1.7, 9.2);
        amp *= 0.5;
    }
    return value;
}

inline float noise3D(float3 p) {
    float3 i = floor(p);
    float3 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n000 = hash21(i.xy + float2(i.z * 17.0, i.z * 31.0));
    float n100 = hash21(i.xy + float2(1.0, 0.0) + float2(i.z * 17.0, i.z * 31.0));
    float n010 = hash21(i.xy + float2(0.0, 1.0) + float2(i.z * 17.0, i.z * 31.0));
    float n110 = hash21(i.xy + float2(1.0, 1.0) + float2(i.z * 17.0, i.z * 31.0));
    float n001 = hash21(i.xy + float2((i.z + 1.0) * 17.0, (i.z + 1.0) * 31.0));
    float n101 = hash21(i.xy + float2(1.0, 0.0) + float2((i.z + 1.0) * 17.0, (i.z + 1.0) * 31.0));
    float n011 = hash21(i.xy + float2(0.0, 1.0) + float2((i.z + 1.0) * 17.0, (i.z + 1.0) * 31.0));
    float n111 = hash21(i.xy + float2(1.0, 1.0) + float2((i.z + 1.0) * 17.0, (i.z + 1.0) * 31.0));
    float nx00 = mix(n000, n100, f.x);
    float nx10 = mix(n010, n110, f.x);
    float nx01 = mix(n001, n101, f.x);
    float nx11 = mix(n011, n111, f.x);
    float nxy0 = mix(nx00, nx10, f.y);
    float nxy1 = mix(nx01, nx11, f.y);
    return mix(nxy0, nxy1, f.z);
}

inline float fbm3D(float3 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 4; i++) {
        v += a * noise3D(p);
        p = p * 2.04 + float3(1.7, 9.2, 4.3);
        a *= 0.5;
    }
    return v;
}

inline float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

inline float4 project3D(float3 p, float aspect, float fovY) {
    float f = 1.0 / tan(fovY * 0.5);
    float nearZ = 0.1;
    float farZ = 100.0;
    float z = max(0.05, p.z);
    float4 clip;
    clip.x = (p.x * f / max(0.2, aspect));
    clip.y = (p.y * f);
    clip.z = (z * (farZ) / (farZ - nearZ)) - (farZ * nearZ / (farZ - nearZ));
    clip.w = z;
    return clip;
}

inline float3 rotY(float3 p, float a) {
    float c = cos(a), s = sin(a);
    return float3(c * p.x + s * p.z, p.y, -s * p.x + c * p.z);
}

inline float3 rotX(float3 p, float a) {
    float c = cos(a), s = sin(a);
    return float3(p.x, c * p.y - s * p.z, s * p.y + c * p.z);
}

inline float pianoKeyCenterX(int pitch) {
    const float whiteWidth = 1.0 / 52.0;
    int p = clamp(pitch, 21, 108);
    int rel = p - 21;
    int octaves = rel / 12;
    int step = rel % 12;
    float whiteIndexInOctave[12] = {
        0.5, 1.0, 1.5, 2.5, 3.0, 3.5, 4.0, 4.5, 5.5, 6.0, 6.5, 7.0
    };
    float whitePos = float(octaves * 7) + whiteIndexInOctave[step];
    return whitePos * whiteWidth;
}

inline bool isBlackPitch(int pitch) {
    int m = pitch % 12;
    return (m == 1 || m == 3 || m == 6 || m == 8 || m == 10);
}

// MARK: - Fullscreen Triangle Vertex Shader

vertex VertexOut vs_fullscreen(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    VertexOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = pos[vid] * 0.5 + 0.5;
    return out;
}

// MARK: - Shared Primitive Fragment Shaders

fragment float4 fs_colored_line(ColorVertexOut in [[stage_in]]) {
    return in.color;
}

fragment float4 fs_soft_point(PointVertexOut in [[stage_in]], float2 pointCoord [[point_coord]]) {
    float2 d = pointCoord - 0.5;
    float distSq = dot(d, d);
    if (distSq > 0.25) discard_fragment();
    float core = exp(-distSq * 18.0);
    float alpha = smoothstep(0.25, 0.04, distSq) * in.color.a;
    return float4(in.color.rgb * (0.65 + 0.75 * core), alpha);
}

fragment float4 fs_bokeh_quad(BokehVertexOut in [[stage_in]]) {
    float r = length(in.localUV);
    if (r > 1.0) discard_fragment();
    // Realistic soft out-of-focus camera bokeh disk with subtle bright rim + smooth edge
    float disk = smoothstep(1.0, 0.52, r);
    float core = exp(-r * r * 1.8) * 0.55;
    float alpha = clamp(disk * 0.85 + core * 0.35, 0.0, 1.0) * in.color.a;
    return float4(in.color.rgb * alpha, alpha);
}

// MARK: - 1. Piano Cascade (Kept & Refined)

fragment float4 fs_piano_cascade(
    VertexOut in [[stage_in]],
    constant VisualizerFrameUniforms &u [[buffer(0)]],
    const device LookaheadNoteGPU *notes [[buffer(1)]],
    texture2d<float> audioTex [[texture(0)]],
    texture2d<float> midiTex [[texture(1)]],
    texture2d<float> prevTex [[texture(2)]]
) {
    float2 uv = in.uv;
    float aspect = u.resolution.x / max(1.0, u.resolution.y);
    float keyboardTop = 0.155;
    float ledBarHeight = 0.011;
    float ledBarTop = keyboardTop + ledBarHeight;

    float3 pri = u.primaryColor.rgb;
    float3 sec = u.secondaryColor.rgb;
    float3 acc = u.accentColor.rgb;

    float3 col = mix(float3(0.010, 0.012, 0.020), float3(0.003, 0.004, 0.008), uv.y);

    float localKeyE = sampleKeyEnergy(midiTex, uv.x) * u.midiSensitivity;
    float neighborKeyE = (
        sampleKeyEnergy(midiTex, uv.x - 0.012) +
        sampleKeyEnergy(midiTex, uv.x + 0.012) +
        sampleKeyEnergy(midiTex, uv.x - 0.025) * 0.5 +
        sampleKeyEnergy(midiTex, uv.x + 0.025) * 0.5
    ) * 0.35 * u.midiSensitivity;
    float ledBloomAtX = clamp(localKeyE + neighborKeyE, 0.0, 1.8);

    if (uv.y >= keyboardTop) {
        float aboveLED = max(0.0, uv.y - ledBarTop);

        float whiteIdxF = uv.x * 52.0;
        float cDist = abs(fract((whiteIdxF - 2.0) / 7.0) - 0.5);
        float guide = smoothstep(0.496, 0.5, cDist);
        col += float3(0.045, 0.055, 0.085) * guide * (1.0 - uv.y * 0.65) * 0.35;

        float barHalo = exp(-aboveLED * 18.0) * (0.10 + ledBloomAtX * 0.65 + u.sustainAmount * u.sustainGlow * 0.16);
        col += mix(pri, acc, clamp(ledBloomAtX * 0.45, 0.0, 0.85)) * barHalo;

        const float lookaheadWindow = 3.0;
        float spanY = 1.0 - ledBarTop;
        uint count = min(u.lookaheadNoteCount, 512u);

        for (uint i = 0; i < count; i++) {
            LookaheadNoteGPU n = notes[i];
            int pitch = int(round(n.midiPitch));
            if (pitch < 21 || pitch > 108) continue;

            float cx = pianoKeyCenterX(pitch);
            bool isBlack = (n.isBlackKey > 0.5);
            float halfW = isBlack ? (0.19 / 52.0) : (0.25 / 52.0);
            float dx = abs(uv.x - cx);
            float vel = clamp(n.velocity * u.midiSensitivity, 0.30, 1.45);
            float3 baseCol = isBlack ? mix(sec, pri, 0.20) : mix(pri, sec, cx * 0.55);

            // A. Falling thin neon light strip (guarded tightly to the strip bounds)
            float yBottom = ledBarTop + (n.startTimeOffset / lookaheadWindow) * spanY;
            float yTop = ledBarTop + ((n.startTimeOffset + max(n.duration, 0.04)) / lookaheadWindow) * spanY;
            if (dx <= halfW * 8.5 && uv.y >= yBottom - 0.06 && uv.y <= yTop + 0.04) {
                float visBottom = max(ledBarTop, yBottom);
                float visTop = max(visBottom + 0.004, yTop);
                float barCenterY = 0.5 * (visBottom + visTop);
                float barHalfH = 0.5 * (visTop - visBottom);

                float2 pBox = float2((uv.x - cx) * aspect, uv.y - barCenterY);
                float2 bBox = float2(halfW * aspect, barHalfH);
                float cornerR = min(halfW * aspect * 0.95, barHalfH * 0.95);
                float dBox = sdRoundBox(pBox, bBox, cornerR);

                float body = smoothstep(0.0018, -0.0006, dBox);
                float filament = smoothstep(0.0003, -halfW * aspect * 0.72, dBox);
                float softHalo = exp(-max(0.0, dBox) * 72.0) * 0.30 * vel;
                float tipGlow = exp(-max(0.0, uv.y - visBottom) * 14.0);
                float3 stripCol = mix(baseCol * 0.9, float3(0.98, 0.99, 1.0), filament * (0.62 + 0.38 * tipGlow));

                col += stripCol * body * (0.80 + 0.35 * vel);
                col += mix(baseCol, acc, 0.25) * softHalo;
            }

            // B. Unclipped vivid sparkles & impact light (completely decoupled from strip yTop/dx bounds!)
            if (n.startTimeOffset <= 0.03 && (n.startTimeOffset + n.duration) >= -0.45 && dx < 0.095 && aboveLED < 0.44) {
                float hitAge = clamp(-n.startTimeOffset, 0.0, 2.5);
                float releaseFade = smoothstep(-0.45, 0.02, n.startTimeOffset + n.duration);
                float impactPulse = exp(-hitAge * 4.0) * releaseFade;

                // Brilliant LED flare at exact impact point
                float ledFlare = exp(-aboveLED * 46.0) * exp(-dx * dx / (halfW * halfW * 16.0));
                col += mix(baseCol, float3(1.0, 0.98, 0.90), 0.78) * ledFlare * (0.90 + 1.15 * impactPulse) * vel * releaseFade;

                // Upward volumetric light shaft
                float shaft = exp(-aboveLED * 9.0) * exp(-dx * dx / (halfW * halfW * 6.5));
                col += mix(baseCol, acc, 0.40) * shaft * 0.32 * vel * releaseFade;

                // 14 lively, smoothly-fading rising sparkle embers with turbulent curl sway
                float tSpark = u.time * u.motionSpeed;
                for (int s = 0; s < 14; s++) {
                    float fs = float(s);
                    float seed = float(pitch) * 19.31 + fs * 11.73;
                    float speedVar = 0.85 + 0.95 * fract(seed * 0.61);
                    float cycle = fract(hitAge * speedVar + fract(seed * 0.37));
                    // Smooth bell envelope so sparkles always fade in & out organically (zero abrupt pops)
                    float life = pow(sin(cycle * M_PI_F), 1.35) * releaseFade;
                    float launchAngle = (fract(seed * 2.17) - 0.5) * 0.068;
                    float curlSway = sin(tSpark * (4.6 + fs * 0.72) + seed) * 0.014 * cycle
                                   + cos(tSpark * (3.1 + fs * 0.45) - seed * 1.3) * 0.006 * cycle;
                    float sparkX = cx + launchAngle * pow(cycle, 0.75) + curlSway;
                    float sparkY = ledBarTop + 0.004 + pow(cycle, 0.82) * (0.22 + 0.14 * vel + 0.06 * u.sustainAmount);

                    float2 sd = float2((uv.x - sparkX) * aspect, uv.y - sparkY);
                    float sDist = length(sd);
                    float twinkle = 0.45 + 0.55 * sin(tSpark * 22.0 + seed * 6.1);
                    float coreDot = exp(-sDist * 400.0) * 1.50 + exp(-sDist * 105.0) * 0.34;
                    float starGlint = exp(-abs(sd.x) * 440.0) * exp(-abs(sd.y) * 65.0)
                                    + exp(-abs(sd.y) * 440.0) * exp(-abs(sd.x) * 65.0);

                    float3 sparkCol = mix(mix(baseCol, acc, 0.72), float3(1.0, 0.99, 0.96), 0.55);
                    col += sparkCol * (coreDot + starGlint * 0.58) * life * twinkle * vel;
                }
            }
        }

        if (uv.y <= ledBarTop + 0.006) {
            float barCenter = keyboardTop + ledBarHeight * 0.5;
            float dyBar = abs(uv.y - barCenter);
            float barCore = smoothstep(ledBarHeight * 0.52, ledBarHeight * 0.12, dyBar);
            float barGlow = exp(-dyBar * 240.0);

            float3 ambientLED = mix(pri, sec, uv.x) * (0.28 + 0.18 * u.sustainAmount);
            float3 activeLED = mix(mix(pri, acc, 0.55), float3(1.0, 0.98, 0.94), clamp(localKeyE * 0.85, 0.0, 0.9));
            float3 ledColor = mix(ambientLED, activeLED, clamp(ledBloomAtX * 0.9, 0.0, 1.0));

            col = mix(col, ledColor * (0.95 + ledBloomAtX * 0.85), barCore);
            col += ledColor * barGlow * (0.35 + ledBloomAtX * 0.65);
        }
    } else {
        float ky = uv.y / keyboardTop;
        float whitePos = uv.x * 52.0;
        int whiteIdx = clamp(int(floor(whitePos)), 0, 51);
        float wf = fract(whitePos);

        int oct = (whiteIdx + 5) / 7;
        int deg = (whiteIdx + 5) % 7;
        int degToSemi[7] = { 0, 2, 4, 5, 7, 9, 11 };
        int whitePitch = (oct + 1) * 12 + degToSemi[deg];
        float whiteKeyNorm = float(clamp(whitePitch - 21, 0, 87)) / 87.0;
        float whiteEnergy = sampleKeyEnergy(midiTex, whiteKeyNorm) * u.midiSensitivity;

        float gapMask = smoothstep(0.0, 0.055, wf) * smoothstep(1.0, 0.945, wf);
        float frontBevel = smoothstep(0.0, 0.085, ky);
        // Realistic contact shadow cast downward from the LED keybed lip onto top of keys
        float keybedShadow = 1.0 - 0.32 * smoothstep(0.82, 1.0, ky);
        // Realistic side-wall depression shadow when this key is pressed down relative to neighbors
        float pressDip = clamp(whiteEnergy, 0.0, 1.0);
        float sideShadow = 1.0 - pressDip * 0.28 * (smoothstep(0.28, 0.0, wf) + smoothstep(0.72, 1.0, wf));
        float frontShadow = 1.0 - pressDip * 0.18 * (1.0 - frontBevel);

        float3 ivory = mix(float3(0.72, 0.75, 0.80), float3(0.95, 0.96, 0.99), frontBevel * (0.68 + 0.32 * ky));
        ivory *= (0.10 + 0.90 * gapMask) * keybedShadow * sideShadow * frontShadow;

        float ledWashOnKey = smoothstep(0.05, 1.0, ky);
        float3 litWhite = mix(ivory, mix(pri, acc, 0.35 + 0.35 * ledWashOnKey), clamp(whiteEnergy * (0.65 + 0.55 * ledWashOnKey), 0.0, 0.95));
        litWhite += mix(pri, acc, 0.5) * exp(-(1.0 - ky) * 8.0) * (0.08 + whiteEnergy * 0.55);
        col = litWhite;

        // Cast realistic directional drop shadow from raised black keys onto white keys below & beside
        for (int delta = -1; delta <= 1; delta += 2) {
            int candPitch = whitePitch + delta;
            if (candPitch >= 21 && candPitch <= 108 && isBlackPitch(candPitch)) {
                float bcx = pianoKeyCenterX(candPitch);
                float bHalfW = 0.295 / 52.0;
                // Offset shadow slightly down and right (studio overhead keylight)
                float sdx = abs((uv.x - 0.0018) - bcx);
                float inShadowX = smoothstep(bHalfW * 1.48, bHalfW * 0.85, sdx);
                float inShadowY = smoothstep(0.28, 0.42, ky);
                col *= (1.0 - 0.36 * inShadowX * inShadowY);

                if (ky > 0.37) {
                    float bdx = abs(uv.x - bcx);
                    if (bdx < bHalfW) {
                        float bNorm = float(candPitch - 21) / 87.0;
                        float bEnergy = sampleKeyEnergy(midiTex, bNorm) * u.midiSensitivity;
                        float bkY = (ky - 0.37) / 0.63;
                        float bkEdge = smoothstep(bHalfW, bHalfW * 0.72, bdx);
                        float bkFront = smoothstep(0.0, 0.14, bkY);
                        float3 ebony = mix(float3(0.028, 0.030, 0.040), float3(0.14, 0.15, 0.19), bkEdge * bkFront);
                        ebony += float3(0.055) * smoothstep(0.12, 0.26, bkY) * (1.0 - smoothstep(0.26, 0.55, bkY)) * bkEdge;
                        col = mix(ebony, mix(sec, acc, 0.45 + 0.3 * bkY), clamp(bEnergy * (0.7 + 0.6 * bkY), 0.0, 0.95));
                        col += mix(sec, acc, 0.5) * exp(-(1.0 - ky) * 9.0) * (0.06 + bEnergy * 0.5);
                    }
                }
            }
        }
    }

    return float4(col, 1.0);
}

// MARK: - 2. Spiral Dot Vortex (Mesh Grid Variant #6 — Seamless Full-Disk Golden-Green Spiral + Subtle Floor Dots)

vertex PointVertexOut vs_spiral_vortex(
    uint vid [[vertex_id]],
    constant VisualizerFrameUniforms &u [[buffer(0)]],
    texture2d<float> audioTex [[texture(0)]]
) {
    // 220 x 220 = 48,400 points arranged in concentric polar rings extending well past all viewport edges
    const uint rings = 220;
    const uint spokes = 220;
    uint ringIdx = vid / spokes;
    uint spokeIdx = vid % spokes;

    float rNorm = (float(ringIdx) + 0.5) / float(rings);
    float r = pow(rNorm, 1.05) * 9.5; // extends smoothly beyond viewport corners (no square cut-off!)
    float theta = (float(spokeIdx) / float(spokes)) * 2.0 * M_PI_F + float(ringIdx) * 0.015;

    float t = u.time * u.motionSpeed;
    // Continuous Archimedean spiral from center all the way past the screen boundaries
    float spiralPhase = r * 4.4 - theta - t * 1.1;
    float ridge = pow(max(0.0, 0.5 + 0.5 * cos(spiralPhase)), 3.0);
    float fineSpike = pow(hash21(float2(ringIdx, spokeIdx)), 3.2);

    float spec = sampleSpectrum(audioTex, clamp(r / 8.0, 0.0, 1.0)) * u.audioSensitivity;
    float h = ridge * (0.30 + spec * 1.05 + u.bassEnergy * 0.40) * (0.45 + 1.35 * fineSpike);

    float3 p = float3(cos(theta) * r, h - 0.75, sin(theta) * r);
    p = rotY(p, t * 0.06);
    p = rotX(p, -0.60);
    p.z += 5.4;

    float aspect = u.resolution.x / max(1.0, u.resolution.y);
    PointVertexOut out;
    out.position = project3D(p, aspect, 0.96);

    float depthScale = clamp(7.2 / max(0.9, p.z), 1.3, 9.0);
    // Keep subtle fine dots visible in the troughs between spiral arms
    out.pointSize = depthScale * (0.50 + ridge * 0.95 + fineSpike * 0.55);

    // Subtle dark olive-emerald dots in between spirals -> warm amber-gold ridges -> white-hot tips
    float3 floorCol = u.primaryColor.rgb * 0.65;
    float3 col = mix(floorCol, u.secondaryColor.rgb, smoothstep(0.10, 0.62, ridge));
    col = mix(col, u.accentColor.rgb, smoothstep(0.45, 0.95, h));

    float fog = exp(-max(0.0, p.z - 1.8) * 0.11);
    float edgeFade = smoothstep(9.5, 7.2, r);
    float alpha = clamp((0.24 + 0.76 * ridge) * fog * edgeFade, 0.0, 1.0);
    out.color = float4(col * (0.45 + 1.05 * ridge), alpha);
    return out;
}

// MARK: - 3. Emerald Wave Points (Mesh Grid Variant #5 — Dense Sweeping 3D Mint Ocean Waves)

vertex PointVertexOut vs_emerald_wave(
    uint vid [[vertex_id]],
    constant VisualizerFrameUniforms &u [[buffer(0)]],
    texture2d<float> audioTex [[texture(0)]]
) {
    // 220 x 220 = 48,400 ultra-dense 3D wave points with zoomed-out sweeping ocean perspective
    const uint N = 220;
    uint gx = vid % N;
    uint gz = vid / N;
    float2 g = (float2(gx, gz) / float(N - 1)) * 2.0 - 1.0;

    float t = u.time * u.motionSpeed;
    float2 worldXZ = g * float2(11.0, 11.0);

    float spec = sampleSpectrum(audioTex, clamp(abs(g.x) * 0.9, 0.0, 1.0)) * u.audioSensitivity;
    // Clear, unmistakable sweeping 3D ocean swells + curling diagonal wave crests
    float wave1 = sin(worldXZ.x * 0.55 + worldXZ.y * 0.42 - t * 1.05);
    float wave2 = cos(worldXZ.x * 0.32 - worldXZ.y * 0.62 + t * 0.75);
    float swell = (wave1 * 0.65 + wave2 * 0.45) * (0.85 + u.bassEnergy * 0.85 + spec * 0.65);

    // Prominent sweeping central S-crest like Screenshot 4
    float crestBand = exp(-pow(worldXZ.y * 0.28 - sin(worldXZ.x * 0.38 + t * 0.45) * 1.15, 2.0));
    float detail = (fbm(worldXZ * 0.36 + float2(t * 0.18, -t * 0.15)) - 0.45) * (1.2 + spec * 1.3);
    float h = swell + crestBand * (1.15 + u.rmsEnergy * 1.15) + detail;

    float3 p = float3(worldXZ.x, h - 1.05, worldXZ.y);
    p = rotY(p, -0.32 + sin(t * 0.07) * 0.10);
    p = rotX(p, 0.48);
    p.z += 9.2;

    float aspect = u.resolution.x / max(1.0, u.resolution.y);
    PointVertexOut out;
    out.position = project3D(p, aspect, 0.90);

    float distFade = exp(-max(0.0, p.z - 2.5) * 0.115);
    float crestGlow = smoothstep(-0.25, 1.45, h);
    out.pointSize = clamp((13.5 / max(1.5, p.z)) * (0.55 + crestGlow * 0.72), 1.3, 6.2);

    float3 col = mix(u.primaryColor.rgb * 0.40, u.secondaryColor.rgb, crestGlow);
    col = mix(col, u.accentColor.rgb, smoothstep(0.95, 1.85, h) * 0.85);
    out.color = float4(col, clamp((0.18 + 0.82 * crestGlow) * distFade, 0.0, 1.0));
    return out;
}

// MARK: - 6 & 7. Particle Dance Bokeh Swarm (Screenshots 5 & 6: Constellation Bokeh & Pastel Bokeh)

inline float3 bokehParticlePos(uint idx, float t, constant VisualizerFrameUniforms &u, texture2d<float> audioTex) {
    float f = float(idx);
    float s1 = hash11(f * 1.13 + 0.7);
    float s2 = hash11(f * 2.37 + 1.9);
    float s3 = hash11(f * 3.71 + 4.3);

    float spec = sampleSpectrum(audioTex, s1) * u.audioSensitivity;
    // Horizontal organic dancing swarm across center of frame (Spread ~4.5)
    float x = (s1 - 0.5) * 2.55 + sin(t * (0.45 + s2 * 0.6) + f) * (0.18 + spec * 0.16);
    float y = (s2 - 0.5) * 1.05 * (0.7 + 0.6 * cos(x * 1.4)) + cos(t * (0.55 + s3 * 0.5) + f * 1.3) * (0.14 + u.rmsEnergy * 0.18);
    float z = 2.6 + (s3 - 0.5) * 1.65 + sin(t * 0.35 + f * 0.7) * 0.25;
    return float3(x, y, z);
}

vertex BokehVertexOut vs_bokeh_quad(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    constant VisualizerFrameUniforms &u [[buffer(0)]],
    texture2d<float> audioTex [[texture(0)]],
    texture2d<float> midiTex [[texture(1)]]
) {
    float2 corners[6] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0), float2( 1.0,  1.0),
        float2(-1.0, -1.0), float2( 1.0,  1.0), float2(-1.0,  1.0)
    };
    float2 corner = corners[vid % 6];
    float t = u.time * u.motionSpeed;
    float3 center = bokehParticlePos(iid, t, u, audioTex);

    float s1 = hash11(float(iid) * 1.13 + 0.7);
    float s4 = hash11(float(iid) * 5.29 + 2.1);
    float spec = sampleSpectrum(audioTex, s1) * u.audioSensitivity;
    float keyE = sampleKeyEnergy(midiTex, s1) * u.midiSensitivity;

    float aspect = u.resolution.x / max(1.0, u.resolution.y);
    float4 clipCenter = project3D(center, aspect, 0.90);
    float2 ndcCenter = clipCenter.xy / clipCenter.w;

    float baseR = (0.022 + s4 * 0.055) * (0.85 + spec * 1.15 + keyE * 0.65 + u.rmsEnergy * 0.45);
    float2 offset = float2(corner.x * baseR / aspect, corner.y * baseR) * (2.6 / max(1.0, center.z));

    BokehVertexOut out;
    out.position = float4(ndcCenter + offset, 0.0, 1.0);
    out.localUV = corner;

    if (u.presetIndex == 0) {
        // Screenshot 5: Constellation Bokeh — luminous white orbs with slight warm/mint tint
        float alpha = clamp(0.28 + 0.42 * s4 + spec * 0.35, 0.15, 0.85);
        float3 col = mix(u.primaryColor.rgb, u.secondaryColor.rgb, 0.08 * (1.0 - s4));
        out.color = float4(col, alpha);
    } else {
        // Screenshot 6: Pastel Bokeh Dance — warm gold, rose, lavender, mint, baby blue
        float hue = fract(s4 * 1.7 + s1 * 0.5);
        float3 pCol;
        if (hue < 0.25)      pCol = float3(1.00, 0.92, 0.62); // warm champagne gold
        else if (hue < 0.50) pCol = float3(0.98, 0.74, 0.78); // soft rose peach
        else if (hue < 0.75) pCol = float3(0.80, 0.72, 0.96); // soft lavender
        else                 pCol = float3(0.68, 0.88, 0.96); // sky / mint pastel
        pCol = mix(pCol, u.primaryColor.rgb, 0.22);
        float alpha = clamp(0.22 + 0.36 * s4 + spec * 0.28, 0.12, 0.72);
        out.color = float4(pCol, alpha);
    }
    return out;
}

// MARK: - 7 & 8. Connected 3D Wave Fur Spheres (Screenshots 7 & 8: Rainbow & Pastel Connected Wave Mesh)

inline void evalFurSphereVertex(
    float uNorm,
    float vNorm,
    float t,
    constant VisualizerFrameUniforms &u,
    texture2d<float> audioTex,
    texture2d<float> midiTex,
    thread float3 &outPos,
    thread float3 &outCol
) {
    float phi = vNorm * M_PI_F;          // 0 (top pole) .. pi (bottom pole)
    float theta = uNorm * 2.0 * M_PI_F;  // 0 .. 2pi
    float3 dir = float3(sin(phi) * cos(theta), cos(phi), sin(phi) * sin(theta));

    // Sharply peaked, feathery multi-frequency connected 3D fur-wave tufts (Screenshots 7 & 8)
    float3 nc1 = dir * 4.4 + float3(t * 0.18, -t * 0.14, t * 0.16);
    float3 nc2 = dir * 14.5 + float3(-t * 0.22, t * 0.18, -t * 0.16);
    float3 nc3 = dir * 32.0 + float3(t * 0.12, t * 0.10, -t * 0.14);
    float largeWave = pow(1.0 - abs(fbm3D(nc1) * 2.0 - 1.0), 2.3);
    float fineFur   = pow(1.0 - abs(fbm3D(nc2) * 2.0 - 1.0), 2.9);
    float microTip  = pow(1.0 - abs(noise3D(nc3) * 2.0 - 1.0), 3.4);
    float waveH = clamp(largeWave * 0.45 + fineFur * 0.40 + microTip * 0.30, 0.0, 1.0);
    // Dramatic sharp jutting peaks + deep valleys
    float peaked = pow(waveH, 1.75);

    float latNorm = clamp(dir.y * 0.5 + 0.5, 0.0, 1.0);
    float spec = sampleSpectrum(audioTex, latNorm) * u.audioSensitivity;
    float keyE = sampleKeyEnergy(midiTex, latNorm) * u.midiSensitivity;

    // Sized so the entire spiky sphere always fits cleanly inside the window even at peak fortissimo
    float baseRadius = 0.39;
    float disp = (0.03 + 0.68 * peaked) * (0.72 + spec * 0.65 + keyE * 0.35 + u.rmsEnergy * 0.25);
    float3 posLocal = dir * (baseRadius + disp);

    float3 p = rotY(posLocal, t * 0.18);
    p = rotX(p, sin(t * 0.12) * 0.18);
    p.z += 3.05;
    outPos = p;

    // Refined Pastel Aurora palette — velvety peach-rose bottom (never blown-out white)
    // -> soft lavender-magenta -> twilight violet -> misty cyan -> pastel mint top
    float h = clamp(dir.y * 0.54 + 0.5 + (largeWave - 0.5) * 0.16, 0.0, 1.0);
    float3 crestCol;
    if (h < 0.28) {
        crestCol = mix(float3(0.86, 0.48, 0.54), float3(0.84, 0.44, 0.84), h / 0.28);
    } else if (h < 0.58) {
        crestCol = mix(float3(0.84, 0.44, 0.84), float3(0.52, 0.38, 0.90), (h - 0.28) / 0.30);
    } else if (h < 0.80) {
        crestCol = mix(float3(0.52, 0.38, 0.90), float3(0.64, 0.88, 0.94), (h - 0.58) / 0.22);
    } else {
        crestCol = mix(float3(0.64, 0.88, 0.94), float3(0.38, 0.92, 0.70), (h - 0.80) / 0.20);
    }
    // Gentle silver-white sheen only on upper/mid tips so the bottom stays rich & never washes out to white
    float sheenMask = smoothstep(0.58, 0.94, waveH) * smoothstep(0.18, 0.65, h);
    crestCol = mix(crestCol, float3(0.92, 0.94, 0.98), sheenMask * 0.28);

    // Deep pitch-black inner folds -> soft filmic-clamped pastel tips
    float ao = pow(smoothstep(0.12, 0.88, waveH), 1.45);
    float3 shaded = crestCol * (0.015 + 1.08 * ao);
    outCol = shaded / (1.0 + shaded * 0.22);
}

vertex ColorVertexOut vs_fur_sphere(
    uint vid [[vertex_id]],
    constant VisualizerFrameUniforms &u [[buffer(0)]],
    texture2d<float> audioTex [[texture(0)]],
    texture2d<float> midiTex [[texture(1)]]
) {
    // 260 x 180 ultra-high-detail connected triangulated 3D sphere mesh (280,800 triangle vertices)
    const uint segU = 260;
    const uint segV = 180;
    uint quadIdx = vid / 6;
    uint cornerIdx = vid % 6;
    uint iu = quadIdx % segU;
    uint iv = quadIdx / segU;

    uint2 triOffsets[6] = {
        uint2(0, 0), uint2(1, 0), uint2(1, 1),
        uint2(0, 0), uint2(1, 1), uint2(0, 1)
    };
    uint2 off = triOffsets[cornerIdx];
    float uNorm = float(iu + off.x) / float(segU);
    float vNorm = float(iv + off.y) / float(segV);

    float3 p;
    float3 col;
    evalFurSphereVertex(uNorm, vNorm, u.time * u.motionSpeed, u, audioTex, midiTex, p, col);

    float aspect = u.resolution.x / max(1.0, u.resolution.y);
    ColorVertexOut out;
    out.position = project3D(p, aspect, 0.84);
    // Feathery translucency: darker valleys stay softer/transparent while luminous peaks stand out crisply
    float luma = max(col.r, max(col.g, col.b));
    float alpha = clamp(0.16 + luma * 0.62, 0.14, 0.80);
    out.color = float4(col, alpha);
    return out;
}

// MARK: - 10. Studio Oscilloscope (Screenshot 9: Studio Tools Variant #5 — Warm Amber Beam)

fragment float4 fs_studio_oscilloscope(
    VertexOut in [[stage_in]],
    constant VisualizerFrameUniforms &u [[buffer(0)]],
    texture2d<float> audioTex [[texture(0)]],
    texture2d<float> midiTex [[texture(1)]],
    texture2d<float> prevTex [[texture(2)]]
) {
    float2 uv = in.uv;
    float3 col = float3(0.008, 0.009, 0.011);

    // Subtle studio graticule grid (no vertical grey hairline)
    float2 grid = abs(fract(uv * float2(12.0, 8.0)) - 0.5);
    float gLine = max(smoothstep(0.494, 0.5, grid.x), smoothstep(0.492, 0.5, grid.y));
    col += float3(0.040, 0.042, 0.048) * gLine;

    // Trigger-lock scan: find first rising zero-crossing in first 25% of waveform buffer
    float triggerOffset = 0.0;
    for (int i = 1; i < 64; i++) {
        float x0 = float(i - 1) / 256.0;
        float x1 = float(i) / 256.0;
        if (sampleWaveform(audioTex, x0) <= 0.0 && sampleWaveform(audioTex, x1) > 0.0) {
            triggerOffset = x1;
            break;
        }
    }

    // Smoothly sample waveform across [triggerOffset, triggerOffset + 0.72]
    float sx = clamp(triggerOffset + uv.x * 0.72, 0.0, 1.0);
    float w0 = sampleWaveform(audioTex, sx - 0.004);
    float w1 = sampleWaveform(audioTex, sx);
    float w2 = sampleWaveform(audioTex, sx + 0.004);
    float wave = (w0 * 0.25 + w1 * 0.5 + w2 * 0.25) * 0.36 * u.audioSensitivity;
    float slope = abs((w2 - w0) * 0.36 * u.audioSensitivity) / 0.008;

    float yWave = 0.5 + wave;
    // Perpendicular distance correction keeps line width uniform on steep slopes
    float dist = abs(uv.y - yWave) / sqrt(1.0 + slope * slope * 0.025);

    float core = exp(-dist * dist / 0.0000045);
    float glow = exp(-dist * 58.0) * 0.42;
    float wideBloom = exp(-dist * 14.0) * 0.12;

    float3 beamCol = u.primaryColor.rgb;
    float3 freshBeam = mix(beamCol, u.accentColor.rgb, 0.65) * core * 1.15
                     + beamCol * (glow + wideBloom);

    // Subtle CRT/studio phosphor persistence fade-out trail from previous frame (Y-flip corrected)
    float3 prev = prevTex.sample(linearClamp, toMetalTexUV(uv)).rgb;
    float decay = clamp(u.feedbackDecay, 0.0, 0.84);
    // Keep only the fading amber phosphor trace (subtract faint base grid before decaying)
    float3 prevPhosphor = max(float3(0.0), prev - float3(0.055, 0.058, 0.065)) * decay;

    return float4(col + max(freshBeam, prevPhosphor), 1.0);
}

// MARK: - 11. Radial Segmented Spectrum (Screenshot 10: Classic Spectrum Variant #8 — 53 Cyan/Pink LED Bars)

fragment float4 fs_radial_spectrum(
    VertexOut in [[stage_in]],
    constant VisualizerFrameUniforms &u [[buffer(0)]],
    texture2d<float> audioTex [[texture(0)]],
    texture2d<float> midiTex [[texture(1)]],
    texture2d<float> prevTex [[texture(2)]]
) {
    float2 uv = in.uv;
    float aspect = u.resolution.x / max(1.0, u.resolution.y);
    // Fit cleanly inside any window aspect ratio (never clips top/bottom/sides!)
    float fitScale = min(aspect, 1.0);
    float2 p = (uv - 0.5) * float2(aspect, 1.0) / max(0.25, fitScale);

    // Pure black background
    float3 col = float3(0.0);

    float r = length(p);
    float innerR = 0.145;
    float maxBarLen = 0.325; // innerR + maxBarLen = 0.47 < 0.50 -> always fits inside window with margin

    if (r >= innerR && r <= innerR + maxBarLen + 0.02) {
        float angle = atan2(p.y, p.x); // -pi .. pi
        float normAngle = fract((angle + M_PI_F * 0.5) / (2.0 * M_PI_F)); // 0 at bottom, clockwise

        // 53 crisp radial bars with clean angular gaps
        const float barCount = 53.0;
        float barPos = normAngle * barCount;
        float barIndex = floor(barPos);
        float barFrac = fract(barPos);
        float angMask = smoothstep(0.07, 0.15, barFrac) * smoothstep(0.93, 0.85, barFrac);

        // Sample 64-bin FFT mapped cleanly around the ring (boosted to fill space boldly)
        float freqNorm = barIndex / barCount;
        float spec = sampleSpectrum(audioTex, freqNorm) * u.audioSensitivity;
        float keyE = sampleKeyEnergy(midiTex, freqNorm) * u.midiSensitivity * 0.42;
        float barVal = clamp(pow(spec, 0.78) * 1.08 + keyE, 0.0, 1.0);

        // Slice each bar into 22 crisp concentric LED segments
        const float segCount = 22.0;
        float rNorm = (r - innerR) / maxBarLen;
        float segPos = rNorm * segCount;
        float segFrac = fract(segPos);
        float segMask = smoothstep(0.12, 0.22, segFrac) * smoothstep(0.88, 0.78, segFrac);

        float lit = step(rNorm, barVal + 0.02);
        // Soft fading ghost trail just past the tip
        float ghost = smoothstep(barVal + 0.10, barVal + 0.01, rNorm) * step(barVal + 0.02, rNorm) * 0.22;

        // Color gradient matching Screenshot 10: cyan on left/bottom -> white inner -> pastel magenta/pink on right/top
        float sideBlend = smoothstep(-0.35, 0.35, p.x);
        float3 leftCol = u.primaryColor.rgb;   // cyan #22D3EE
        float3 rightCol = u.secondaryColor.rgb; // pastel pink #F472B6
        float3 barCol = mix(leftCol, rightCol, sideBlend);
        // Bright icy white inner segments transitioning to vivid saturated tips
        barCol = mix(u.accentColor.rgb, barCol, smoothstep(0.05, 0.72, rNorm));

        float cell = angMask * segMask;
        col += barCol * cell * (lit * 0.98 + ghost);
    }

    return float4(col, 1.0);
}

// MARK: - Crossfade & Presentation Blit (Metal Y-Flip Corrected!)

fragment float4 fs_crossfade(
    VertexOut in [[stage_in]],
    constant VisualizerFrameUniforms &u [[buffer(0)]],
    texture2d<float> fromTex [[texture(0)]],
    texture2d<float> toTex [[texture(1)]]
) {
    float2 texUV = toMetalTexUV(in.uv);
    float4 a = fromTex.sample(linearClamp, texUV);
    float4 b = toTex.sample(linearClamp, texUV);
    float t = smoothstep(0.0, 1.0, clamp(u.crossfadeAlpha, 0.0, 1.0));
    return mix(a, b, t);
}

fragment float4 fs_blit(
    VertexOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]]
) {
    return srcTex.sample(linearClamp, toMetalTexUV(in.uv));
}
