#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// A sphere of slow dust and gas. `energy` (0...1) follows the voice, `heat` moves the colour from
// calm slate to warm copper while the agent works.

static float hash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = mix(hash(i), hash(i + float2(1, 0)), f.x);
    float b = mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x);
    return mix(a, b, f.y);
}

static float dust(float2 p) {
    float value = 0.0;
    float amplitude = 0.5;
    const float2x2 turn = float2x2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 5; i++) {
        value += amplitude * noise(p);
        p = turn * p * 2.03 + 7.1;
        amplitude *= 0.5;
    }
    return value;
}

[[ stitchable ]] half4 nebulaOrb(float2 position, half4 color, float2 size, float time, float energy, float heat, float isLight) {
    float2 p = (position / size) * 2.0 - 1.0;
    float radius = length(p);
    float limit = 0.80 + energy * 0.07 * (0.6 + 0.4 * sin(time * 5.0 + atan2(p.y, p.x) * 3.0));
    if (radius > 1.0) { return half4(0); }

    // Bend the flat noise over a sphere so the dust seems to turn.
    float inside = clamp(radius / limit, 0.0, 1.0);
    float depth = sqrt(max(0.0, 1.0 - inside * inside));
    float2 surface = p / (0.55 + depth) + float2(time * 0.045, time * 0.02);
    float swirl = dust(surface * 1.6 + dust(surface * 2.4 - time * 0.06) * (1.2 + energy));
    float lane = smoothstep(0.42, 0.62, dust(surface * 2.8 + float2(-time * 0.03, 4.0)));
    float star = smoothstep(0.985, 1.0, hash(floor((surface + 3.0) * 60.0)));

    float3 ink = mix(float3(0.055, 0.075, 0.095), float3(0.60, 0.55, 0.50), isLight);
    float3 slate = mix(float3(0.20, 0.33, 0.40), float3(0.46, 0.56, 0.60), isLight);
    float3 copper = float3(0.80, 0.47, 0.28);
    float3 sand = float3(0.95, 0.83, 0.68);

    float warmth = clamp(swirl * 1.15 - 0.18 + heat * 0.35, 0.0, 1.0);
    float3 body = mix(ink, slate, smoothstep(0.25, 0.65, swirl));
    body = mix(body, copper, smoothstep(0.42, 0.92, warmth) * (0.75 + heat * 0.25));
    body = mix(body, sand, smoothstep(0.62, 0.95, swirl) * (0.45 + energy * 0.5));
    body *= mix(1.0, 0.55, lane * (1.0 - isLight * 0.6));
    body += star * 0.5 * depth;

    // Light from the upper left, and a thin rim where the gas is seen edge-on.
    float light = clamp(dot(normalize(float3(p / limit, depth + 0.001)), normalize(float3(-0.45, -0.6, 0.7))), 0.0, 1.0);
    body *= 0.55 + 0.75 * light;
    float rim = pow(inside, 7.0) * (0.35 + energy * 0.5);
    body += rim * mix(slate, copper, 0.35 + heat * 0.5);

    float edge = 1.0 - smoothstep(limit - 0.015, limit, radius);
    float glow = (1.0 - smoothstep(limit, 1.0, radius)) * (0.10 + energy * 0.22) * (1.0 - edge);
    float3 rgb = body * edge + copper * glow;
    float alpha = edge + glow;
    return half4(half3(rgb), half(alpha));
}
