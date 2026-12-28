// Draws the app icon with the same formula as NebulaOrb.metal, so the icon and the orb match.
// Usage: orb <light|dark|tinted> <size> > icon.ppm
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { float x, y, z; } V;
static float fr(float x) { return x - floorf(x); }
static float mixf(float a, float b, float t) { return a + (b - a) * t; }
static V mix3(V a, V b, float t) { V r = {mixf(a.x, b.x, t), mixf(a.y, b.y, t), mixf(a.z, b.z, t)}; return r; }
static float clampf(float x, float a, float b) { return x < a ? a : x > b ? b : x; }
static float smooth(float a, float b, float x) { float t = clampf((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); }

static float hash(float x, float y) {
    x = fr(x * 123.34f);
    y = fr(y * 456.21f);
    float d = x * (x + 45.32f) + y * (y + 45.32f);
    return fr((x + d) * (y + d));
}

static float noise(float x, float y) {
    float ix = floorf(x), iy = floorf(y), fx = x - ix, fy = y - iy;
    fx = fx * fx * (3 - 2 * fx);
    fy = fy * fy * (3 - 2 * fy);
    return mixf(mixf(hash(ix, iy), hash(ix + 1, iy), fx), mixf(hash(ix, iy + 1), hash(ix + 1, iy + 1), fx), fy);
}

static float dust(float x, float y) {
    float value = 0, amplitude = 0.5f;
    for (int i = 0; i < 5; i++) {
        value += amplitude * noise(x, y);
        float nx = 0.8f * x - 0.6f * y, ny = 0.6f * x + 0.8f * y;
        x = nx * 2.03f + 7.1f;
        y = ny * 2.03f + 7.1f;
        amplitude *= 0.5f;
    }
    return value;
}

int main(int count, char **arguments) {
    if (count < 3) return 1;
    int light = !strcmp(arguments[1], "light"), tinted = !strcmp(arguments[1], "tinted"), size = atoi(arguments[2]);
    const float time = 21.0f, energy = 0.35f, heat = 0.85f;
    const int samples = 3;
    printf("P6\n%d %d\n255\n", size, size);
    unsigned char *row = malloc(size * 3);
    for (int py = 0; py < size; py++) {
        for (int px = 0; px < size; px++) {
            V total = {0, 0, 0};
            for (int s = 0; s < samples * samples; s++) {
                float u = (px + (s % samples + 0.5f) / samples) / size, v = (py + (s / samples + 0.5f) / samples) / size;
                float x = (u * 2 - 1) * 1.12f, y = (v * 2 - 1) * 1.12f, radius = sqrtf(x * x + y * y), limit = 0.80f;
                float top = 1 - v;
                V back = light ? mix3((V){0.93f, 0.90f, 0.85f}, (V){0.99f, 0.98f, 0.96f}, top) : mix3((V){0.030f, 0.042f, 0.052f}, (V){0.075f, 0.098f, 0.118f}, top);
                float inside = clampf(radius / limit, 0, 1), depth = sqrtf(fmaxf(0, 1 - inside * inside));
                float sx = x / (0.55f + depth) + time * 0.045f, sy = y / (0.55f + depth) + time * 0.02f;
                float bend = dust(sx * 2.4f - time * 0.06f, sy * 2.4f - time * 0.06f) * (1.2f + energy);
                float swirl = dust(sx * 1.6f + bend, sy * 1.6f + bend);
                float lane = smooth(0.42f, 0.62f, dust(sx * 2.8f - time * 0.03f, sy * 2.8f + 4));
                V ink = {0.055f, 0.075f, 0.095f}, slate = {0.20f, 0.33f, 0.40f}, copper = {0.80f, 0.47f, 0.28f}, sand = {0.95f, 0.83f, 0.68f};
                float warmth = clampf(swirl * 1.15f - 0.18f + heat * 0.35f, 0, 1);
                V body = mix3(ink, slate, smooth(0.25f, 0.65f, swirl));
                body = mix3(body, copper, smooth(0.42f, 0.92f, warmth) * (0.75f + heat * 0.25f));
                body = mix3(body, sand, smooth(0.62f, 0.95f, swirl) * (0.45f + energy * 0.5f));
                float shade = mixf(1, 0.55f, lane), length = sqrtf((x * x + y * y) / (limit * limit) + (depth + 0.001f) * (depth + 0.001f));
                float lit = clampf((x / limit * -0.45f + y / limit * -0.6f + depth * 0.7f) / (length * 1.0259f), 0, 1);
                shade *= 0.55f + 0.95f * lit;
                float rim = powf(inside, 7) * (0.35f + energy * 0.5f);
                V edgeColor = mix3(slate, copper, 0.35f + heat * 0.5f);
                body = (V){body.x * shade + rim * edgeColor.x, body.y * shade + rim * edgeColor.y, body.z * shade + rim * edgeColor.z};
                float edge = 1 - smooth(limit - 0.008f, limit, radius), glow = (1 - smooth(limit, 1.25f, radius)) * 0.22f * (light ? 0.5f : 1);
                V color = mix3(mix3(back, copper, glow), body, edge);
                total.x += color.x; total.y += color.y; total.z += color.z;
            }
            float n = samples * samples, r = total.x / n, g = total.y / n, b = total.z / n;
            if (tinted) r = g = b = clampf(0.25f * r + 0.55f * g + 0.2f * b, 0, 1) * 1.35f;
            row[px * 3] = (unsigned char)(clampf(r, 0, 1) * 255 + 0.5f);
            row[px * 3 + 1] = (unsigned char)(clampf(g, 0, 1) * 255 + 0.5f);
            row[px * 3 + 2] = (unsigned char)(clampf(b, 0, 1) * 255 + 0.5f);
        }
        fwrite(row, 3, size, stdout);
    }
    free(row);
    return 0;
}
