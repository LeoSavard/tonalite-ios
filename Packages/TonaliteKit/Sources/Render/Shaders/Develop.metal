// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop step, process 1: Tonalité's core rendering. Reference: Sources/Develop (Develop.swift, Tone.swift,
// Colour.swift), which describes each step; keep the two identical. Ported from Tonalité's WGSL (tonality-editor,
// shaders/develop/*.wgsl and shaders/common/*.wgsl, the owner's Apache-2.0 work). Every formula is written as the
// WGSL writes it (docs/PARITY.md, "Numerics"): the server's render is the reference, and a spelling of its own here
// is drift.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

struct DevelopUniforms {
    float4 wb[3];         // white balance, columns
    float4 toDisplay[3];  // Rec. 2020 → the display's space (Display P3 on screen), columns: the picture leaves in it
    float4 light;         // Highlights, Shadows, Contrast − 1, exposure gain
    float4 toe;           // black, white (stops from grey), steepness, pivot
    float4 shoulder;      // headroom over grey (stops), shoulder's white, headroom, encoded top
    float4 levels;        // developed: black, white (−1…1), knee; w: 1 for a RAW
    float4 look;          // per channel, to white, gamut map, saturation
    float4 flags;         // vibrance, mixer on, grading on, 1 when a RAW's mixer acts on the scene's light
    float4 gradeSplit;    // crossover, exponent
    float4 mixer[8];      // hue (radians), chroma − 1, lightness
    float4 grade[4];      // a, b, lightness: shadows, midtones, highlights, global
    float4 region;        // Highlights by region: how far, 0…1; the frame's pixels per map texel (x, y); 1 with a map
    float4 origin;        // where this image's first pixel sits in the map's frame, in pixels; unused ×2
    float4 film;          // film rendering: amount 0…1 (0 neutral), interlayer spread in log exposure, halation's share
                          // of the red layer's exposure (0 none), unused
    float4 mono;          // black and white: 1 when on, the table's side; unused ×2
    float4 developer;     // adjacency (read with a density map), reach, contrast above the speed point, compensation
    float4 grain;         // stops (0 none), size as a share of the frame's long edge, stain, 1 for a grain per dye layer
    float4 frame;         // where this image's first pixel sits in the whole frame (x, y), the frame's long edge
    float4 process;       // 1 cyanotype, 2 tintype (0 none); unused; a cyanotype's luminance absorbance; unused
    float4 processDark;   // a cyanotype's absorbance per channel, or a tintype's japan; w its luminance
    float4 processLight;  // the paper or the silver; w its luminance
    float4 density;       // the density map: the frame's pixels per texel (x, y), 1 with a map; unused
    float4 local;         // Texture's change in contrast (−1…1), Clarity's (before process version 14) or its gain on its
                          // band (from 14), 0 at rest / 1 before 14 / 2 from it, Dehaze (−1…1)
    float4 haze;          // 1 with a haze map; unused ×3
    float4 negative;      // a film negative's base (xyz) and 1/γ (w); all zero for a positive
    float4 stock;         // a stock's curve: 1 when on, the toe in stops from grey, its width, the shoulder's strength
    float4 stockShoulder; // the stock's shoulder in stops from grey, its width; unused ×2
    float4 primaries[3];  // Primaries, after the white balance and the layers' whites, columns
    float4 slide;         // a colour stock: the amount 0…1 (0 off), the exposure table's side, the response table's side
    float4 slideLogH;     // where a layer response of 1 lands in the response table (xyz), a decade of log H (w)
    float4 slideTone;     // the slide's grading: Blacks, Whites as a developed file's (−1…1); unused ×2
    float4 clarityRange;  // Clarity's midtone weight from process version 14: black and white in stops from grey; unused ×2
    float4 sites[5];      // the channels' tool on the photosites: red's, green's, blue's and alpha's rows over the working
                          // colour, each with a constant; then x 1 when on
    float4 toSRGB[3];     // the display's space → linear sRGB, columns, and back (`ChannelFinish.toSRGB`)
    float4 fromSRGB[3];
    float4 channelRows[4]; // the tool on the finished picture: the same four rows, over linear sRGB
    float4 channelBack;   // the background, sRGB-encoded; w 1, or 0 for no fill
    float4 channelFlags;  // 1 when the tool is on; 1 when the channels change places here; unused ×2
};

// The tone map's parameters at one pixel: the uniforms' own, moved by the mask layers there (`MaskMix`).
struct ToneShape {
    float4 toe;       // as DevelopUniforms
    float4 shoulder;
    float4 levels;
};

// One mask layer at full weight (`MaskLayerParameters`), 240 bytes.
struct MaskLayerUniforms {
    float4 cone;      // white balance as Bradford cone gains over the global one; w: stops
    float4 tone;      // contrast, saturation (−1…1), amount (0…1), 1 to invert
    float4 toe;       // the tone map's parameters less the global ones: black, white, steepness (a stock's), pivot
    float4 shoulder;  // unused, the shoulder's white, unused ×2
    float4 levels;    // a developed file's black, white and knee; unused
    float4 uniformity;// a colour range's pulls toward its centre: hue, saturation, the centre's hue, its saturation
    float4 flags;     // 1 with a curve of its own (its row of the layers' curves), 1 when it moves the mixer; unused ×2
    float4 mixer[8];  // added to the global mixer's bands: hue (radians), chroma, lightness
};

// The layers' uniforms: where this image sits in the frame the masks cover, how many layers, the cone space.
struct MaskUniforms {
    float4 frame;     // this image's first pixel in the frame (x, y), the frame's size (z, w)
    float4 count;     // layers; 1 when any moves the white balance; 1 when any has uniformity; unused
    float4 toCone[3]; // linear Rec. 2020 → Bradford cone responses, columns
    float4 fromCone[3];
};

// Each layer's weight on its own curve at one pixel (0 for a layer without one), and how many layers there are.
struct MaskCurves {
    float weight[8];
    uint count;
};

constant float3 kLuma = float3(0.2627002120f, 0.6779980715f, 0.0593017165f);
constant float kTau = 6.283185307f;
constant float kPi = 3.141592654f;
constant int kLutSize = 4096;
// The shoulder's order (`SHOULDER_ORDER`, tone.wgsl).
constant float kShoulderOrder = 3.0f;
// Where Highlights' and Shadows' ramps begin, in stops from grey, and how wide they are (light.wgsl).
constant float kLightRampFrom = 0.5f;
constant float kLightRampWidth = 1.0f;

static float3x3 mat(constant float4 *c) { return float3x3(c[0].xyz, c[1].xyz, c[2].xyz); }

// MARK: Transfer (common/transfer.wgsl, develop/tone.wgsl)

// `srgb_encode1`: clamped to white.
static float encode1(float x) {
    const float v = clamp(x, 0.0f, 1.0f);
    if (v <= 0.0031308f) { return 12.92f * v; }
    return 1.055f * pow(v, 1.0f / 2.4f) - 0.055f;
}

// `srgb_decode1`: clamped to white.
static float decode1(float x) {
    const float v = clamp(x, 0.0f, 1.0f);
    if (v <= 0.04045f) { return v / 12.92f; }
    return pow((v + 0.055f) / 1.055f, 2.4f);
}

// `tone_encode`: `encode1` up to the headroom `h` rather than white.
static float toneEncode(float x, float h) {
    const float v = clamp(x, 0.0f, max(h, 1.0f));
    if (v <= 0.0031308f) { return 12.92f * v; }
    return 1.055f * pow(v, 1.0f / 2.4f) - 0.055f;
}

// `tone_decode`: `decode1`, past white when there is headroom (`h` > 1).
static float toneDecode(float e, float h) {
    if (h <= 1.0f) { return decode1(e); }
    const float v = max(e, 0.0f);
    if (v <= 0.04045f) { return v / 12.92f; }
    return pow((v + 0.055f) / 1.055f, 2.4f);
}

// MARK: OKLab on linear Rec. 2020

static float3 toOKLab(float3 c) {
    const float3 l0 = float3(0.6166884418f, 0.3601590705f, 0.0230432935f);
    const float3 l1 = float3(0.2651401962f, 0.6358564847f, 0.0990302336f);
    const float3 l2 = float3(0.1001506451f, 0.2040043234f, 0.6963246774f);
    const float l = sign(dot(l0, c)) * pow(abs(dot(l0, c)), 1.0f / 3.0f);
    const float m = sign(dot(l1, c)) * pow(abs(dot(l1, c)), 1.0f / 3.0f);
    const float s = sign(dot(l2, c)) * pow(abs(dot(l2, c)), 1.0f / 3.0f);
    return float3(
        0.2104542553f * l + 0.7936177850f * m - 0.0040720468f * s,
        1.9779984951f * l - 2.4285922050f * m + 0.4505937099f * s,
        0.0259040371f * l + 0.7827717662f * m - 0.8086757660f * s);
}

static float3 fromOKLab(float3 lab) {
    const float l = lab.x + 0.3963377774f * lab.y + 0.2158037573f * lab.z;
    const float m = lab.x - 0.1055613458f * lab.y - 0.0638541728f * lab.z;
    const float s = lab.x - 0.0894841775f * lab.y - 1.2914855480f * lab.z;
    const float3 lms = float3(l * l * l, m * m * m, s * s * s);
    return float3(
        dot(float3(2.1401404110f, -1.2463559505f, 0.1064317259f), lms),
        dot(float3(-0.8848324528f, 2.1631727207f, -0.2783615921f), lms),
        dot(float3(-0.0485790580f, -0.4544909080f, 1.5023562946f), lms));
}

// MARK: J, M, h (CAM16)

constant float kFL = 0.464159067f;
constant float kFL4 = 0.825404267f;
constant float kAW = 31.739314277f;
constant float kNBB = 1.000304005f;
constant float kCZ = 1.137056021f;
constant float kNC = 0.900000000f;
constant float kTK = 0.895217885f;

static float jmhAdapt(float x) {
    const float t = pow(kFL * abs(x) / 100.0f, 0.42f);
    return sign(x) * 400.0f * t / (t + 27.13f) + 0.1f;
}

static float jmhUnadapt(float y) {
    const float v = y - 0.1f;
    const float a = min(abs(v), 399.999f);
    return sign(v) * (100.0f / kFL) * pow(27.13f * a / (400.0f - a), 1.0f / 0.42f);
}

static float3 toJMh(float3 c) {
    const float3 i = float3(
        dot(float3(43.709755436f, 50.987830805f, 5.302413761f), c),
        dot(float3(15.444390512f, 76.900909283f, 7.654700208f), c),
        dot(float3(1.063189878f, 5.497354400f, 93.439455725f), c));
    const float3 ra = float3(jmhAdapt(i.x), jmhAdapt(i.y), jmhAdapt(i.z));
    const float a = ra.x - 12.0f * ra.y / 11.0f + ra.z / 11.0f;
    const float b = (ra.x + ra.y - 2.0f * ra.z) / 9.0f;
    const float h = atan2(b, a);
    const float bigA = (2.0f * ra.x + ra.y + ra.z / 20.0f - 0.305f) * kNBB;
    const float j = 100.0f * pow(max(bigA / kAW, 0.0f), kCZ);
    const float et = 0.25f * (cos(h + 2.0f) + 3.8f);
    const float t = (50000.0f / 13.0f * kNC * kNBB * et * sqrt(a * a + b * b)) / (ra.x + ra.y + 21.0f / 20.0f * ra.z);
    const float chroma = pow(max(t, 0.0f), 0.9f) * sqrt(j / 100.0f) * kTK;
    return float3(j, chroma * kFL4, h);
}

static float3 fromJMh(float3 jmh) {
    const float j = jmh.x;
    if (j <= 0.0f) { return float3(0.0f); }
    const float chroma = max(jmh.y, 0.0f) / kFL4;
    const float t = pow(chroma / (sqrt(j / 100.0f) * kTK), 1.0f / 0.9f);
    const float bigA = kAW * pow(j / 100.0f, 1.0f / kCZ);
    const float p2 = bigA / kNBB + 0.305f;
    const float p3 = 21.0f / 20.0f;
    float a = 0.0f, b = 0.0f;
    if (t > 0.0f) {
        const float et = 0.25f * (cos(jmh.z + 2.0f) + 3.8f);
        const float p1 = 50000.0f / 13.0f * kNC * kNBB * et / t;
        const float s = sin(jmh.z), co = cos(jmh.z);
        if (abs(s) >= abs(co)) {
            b = p2 * (2.0f + p3) * (460.0f / 1403.0f)
                / (p1 / s + (2.0f + p3) * (220.0f / 1403.0f) * (co / s) - 27.0f / 1403.0f + p3 * (6300.0f / 1403.0f));
            a = b * co / s;
        } else {
            a = p2 * (2.0f + p3) * (460.0f / 1403.0f)
                / (p1 / co + (2.0f + p3) * (220.0f / 1403.0f) - (27.0f / 1403.0f - p3 * (6300.0f / 1403.0f)) * (s / co));
            b = a * s / co;
        }
    }
    const float3 ra = float3(
        (460.0f * p2 + 451.0f * a + 288.0f * b) / 1403.0f,
        (460.0f * p2 - 891.0f * a - 261.0f * b) / 1403.0f,
        (460.0f * p2 - 220.0f * a - 6300.0f * b) / 1403.0f);
    const float3 rgb = float3(jmhUnadapt(ra.x), jmhUnadapt(ra.y), jmhUnadapt(ra.z));
    return float3(
        dot(float3(0.029877755f, -0.019804712f, -0.000073043f), rgb),
        dot(float3(-0.006001806f, 0.017058695f, -0.001056889f), rgb),
        dot(float3(0.000013146f, -0.000778274f, 0.010765129f), rgb));
}

// MARK: Steps

static float gcCurve(float d, float lim, float thr) {
    if (d < thr) { return d; }
    const float scl = (lim - thr) / pow(pow((1.0f - thr) / (lim - thr), -1.2f) - 1.0f, 1.0f / 1.2f);
    const float nd = (d - thr) / scl;
    return thr + scl * nd / pow(1.0f + pow(nd, 1.2f), 1.0f / 1.2f);
}

static float3 gamutCompress(float3 c) {
    const float3x3 toAP1 = float3x3(
        float3(0.9748949779f, 0.0021795628f, 0.0047972397f),
        float3(0.0195991086f, 0.9955354689f, 0.0245320167f),
        float3(0.0055059135f, 0.0022849683f, 0.9706707437f));
    const float3x3 fromAP1 = float3x3(
        float3(1.0258247477f, -0.0022343695f, -0.0050133515f),
        float3(-0.0200531909f, 1.0045865019f, -0.0252900718f),
        float3(-0.0057715569f, -0.0023521324f, 1.0303034232f));
    const float3 ap = toAP1 * c;
    const float ach = max(ap.x, max(ap.y, ap.z));
    if (ach <= 0.0f) { return float3(0.0f); }
    const float3 d = (float3(ach) - ap) / ach;
    const float3 cd = float3(gcCurve(d.x, 1.147f, 0.815f), gcCurve(d.y, 1.264f, 0.803f), gcCurve(d.z, 1.312f, 0.880f));
    return fromAP1 * (float3(ach) - cd * ach);
}

static float3 bandBlend(float h, constant float *centres, thread const float4 *bands) {
    for (int i = 0; i < 8; i++) {
        const int j = (i + 1) % 8;
        const float c0 = centres[i];
        float c1 = centres[j];
        float hh = h;
        if (j == 0) {
            c1 += kTau;
            if (hh < c0) { hh += kTau; }
        }
        if (hh >= c0 && hh < c1) {
            const float t = (hh - c0) / (c1 - c0);
            const float w0 = 0.5f + 0.5f * cos(kPi * t);
            return w0 * bands[i].xyz + (1.0f - w0) * bands[j].xyz;
        }
    }
    return float3(0.0f);
}

constant float kOKLabCentres[8] = { 0.436f, 0.960f, 1.745f, 2.443f, 3.403f, 4.538f, 5.149f, 5.760f };
constant float kJMhCentres[8] = { 0.401029f, 0.913919f, 1.745626f, 2.468817f, 3.425141f, 4.601849f, 5.237861f, 5.839686f };

static float3 mixerOKLab(float3 c, thread const float4 *bands) {
    const float3 lab = toOKLab(c);
    const float chroma = length(lab.yz);
    if (chroma < 1e-5f) { return c; }
    float h = atan2(lab.z, lab.y);
    if (h < 0.0f) { h += kTau; }
    const float3 adj = bandBlend(h, kOKLabCentres, bands);
    const float g = smoothstep(0.02f, 0.08f, chroma);
    const float hue = h + adj.x * g;
    const float nc = chroma * max(1.0f + adj.y * g, 0.0f);
    return fromOKLab(float3(lab.x + adj.z * g, nc * cos(hue), nc * sin(hue)));
}

static float3 sceneLook(float3 c, thread const float4 *bands, bool bandsOn, float vibrance) {
    const float3 jmh = toJMh(c);
    if (jmh.y < 1e-4f) { return c; }
    float h = jmh.z;
    if (h < 0.0f) { h += kTau; }
    float j2 = jmh.x, m2 = jmh.y, h2 = h;
    if (bandsOn) {
        const float3 adj = bandBlend(h, kJMhCentres, bands);
        const float g = smoothstep(3.0f, 12.0f, jmh.y);
        h2 = h + adj.x * g;
        m2 = jmh.y * max(1.0f + adj.y * g, 0.0f);
        j2 = max(jmh.x + adj.z * 100.0f * g, 0.0f);
    }
    if (vibrance != 0.0f) {
        const float weak = 1.0f - smoothstep(0.0f, 40.0f, m2);
        m2 = m2 * max(1.0f + 0.6f * vibrance * weak, 0.0f);
    }
    return fromJMh(float3(j2, m2, h2));
}

static float3 toWhite(float3 c, float amount) {
    if (amount <= 0.0f) { return c; }
    const float3 jmh = toJMh(c);
    const float up = smoothstep(0.62f, 0.98f, jmh.x / 100.0f);
    if (up <= 0.0f) { return c; }
    return fromJMh(float3(jmh.x, jmh.y * (1.0f - amount * up), jmh.z));
}

static float3 saturate(float3 c, float amount) {
    if (amount == 0.0f) { return c; }
    const float3 lab = toOKLab(c);
    return fromOKLab(float3(lab.x, lab.yz * max(1.0f + amount, 0.0f)));
}

static float3 colorGrade(float3 c, constant DevelopUniforms &u) {
    float3 lab = toOKLab(c);
    const float l = clamp(lab.x, 0.0f, 1.0f);
    const float m = clamp(u.gradeSplit.x, 0.05f, 0.95f);
    const float s = pow(clamp(1.0f - l / m, 0.0f, 1.0f), u.gradeSplit.y);
    const float h = pow(clamp((l - m) / (1.0f - m), 0.0f, 1.0f), u.gradeSplit.y);
    const float3 shift = s * u.grade[0].xyz + (1.0f - s - h) * u.grade[1].xyz + h * u.grade[2].xyz + u.grade[3].xyz;
    lab.x = max(lab.x + shift.z, 0.0f);
    lab = float3(lab.x, lab.y + shift.x, lab.z + shift.y);
    return fromOKLab(lab);
}

static float3 hueHold(float3 c, float3 o) {
    const float hi = max(c.x, max(c.y, c.z));
    const float lo = min(c.x, min(c.y, c.z));
    if (hi - lo < 1e-7f) { return o; }
    const float ohi = max(o.x, max(o.y, o.z));
    const float olo = min(o.x, min(o.y, o.z));
    return float3(olo) + (ohi - olo) * (c - float3(lo)) / (hi - lo);
}

static bool fits(float3 d, float ceiling) {
    return all(d >= float3(-1e-4f)) && all(d <= float3(ceiling + 1e-4f));
}

static float3 gamutMapJMh(float3 c, float3x3 toDisplay, float amount, float ceiling) {
    const float3 jmh = toJMh(c);
    if (jmh.y <= 1e-4f) { return toDisplay * c; }
    const float3 grey = toDisplay * fromJMh(float3(jmh.x, 0.0f, jmh.z));
    if (!fits(grey, ceiling)) { return grey; }
    float hi = max(jmh.y * 2.0f, 1.0f);
    for (int i = 0; i < 6; i++) {
        if (!fits(toDisplay * fromJMh(float3(jmh.x, hi, jmh.z)), ceiling)) { break; }
        hi = hi * 2.0f;
    }
    float lo = 0.0f;
    for (int i = 0; i < 14; i++) {
        const float mid = 0.5f * (lo + hi);
        if (fits(toDisplay * fromJMh(float3(jmh.x, mid, jmh.z)), ceiling)) { lo = mid; } else { hi = mid; }
    }
    const float edge = max(lo, 1e-6f);
    const float r = jmh.y / edge;
    const float k = 1.0f - 0.25f * min(amount, 1.0f);
    float r2 = r;
    if (r > k) { r2 = k + (1.0f - k) * tanh(min((r - k) / (1.0f - k), 10.0f)); }
    return toDisplay * fromJMh(float3(jmh.x, r2 * edge, jmh.z));
}

// MARK: Tone

// `light_ramp`.
static float ramp(float t) {
    const float x = clamp(t / kLightRampWidth, 0.0f, 1.0f);
    return kLightRampWidth * x * x * x * (1.0f - 0.5f * x) + max(t - kLightRampWidth, 0.0f);
}

static float3 lightApply(float3 c, float4 light, float regional, float detail) {
    if (light.x == 0.0f && light.y == 0.0f && light.z == 0.0f) { return c; }
    const float y = dot(c, kLuma);
    if (y <= 1e-10f) { return c; }
    const float u = log2(y / 0.18f);
    const float b = u - regional * detail;
    const float v = (1.0f + light.z) * (u + light.x * ramp(b - kLightRampFrom) + light.y * ramp(-u - kLightRampFrom));
    return c * exp2(v - u);
}

// MARK: The local-contrast map (LocalMap.swift) and the haze map (Haze.swift)

// A map's linear models at `f` texels (0 the first texel's centre), bilinear, clamped at the edges.
static float4 mapModel(texture2d<float, access::read> map, float2 f) {
    const int2 last = int2(map.get_width(), map.get_height()) - 1;
    const int2 base = int2(floor(f));
    const float2 t = f - floor(f);
    const float4 c00 = map.read(uint2(clamp(base, int2(0), last)));
    const float4 c10 = map.read(uint2(clamp(base + int2(1, 0), int2(0), last)));
    const float4 c01 = map.read(uint2(clamp(base + int2(0, 1), int2(0), last)));
    const float4 c11 = map.read(uint2(clamp(base + int2(1, 1), int2(0), last)));
    return mix(mix(c00, c10, t.x), mix(c01, c11, t.x), t.y);
}

// The guide: the pixel's log₂ luminance, as decoded (`LocalMap.guide`).
static float mapGuide(float3 source) {
    return log2(max(dot(source, float3(0.2627f, 0.6780f, 0.0593f)), 0.000244140625f));
}

// The pixel's log luminance less the clarity band's base, bounded: the texture within a region, as the decode holds
// it (`LocalMap.detail`).
static float localDetail(float3 source, float2 model) {
    const float delta = mapGuide(source) - (model.x * mapGuide(source) + model.y);
    return 1.5f * tanh(delta / 1.5f);
}

// Clarity's midtone weight from process version 14 (`LocalMap.localContrastStops`): in over the first 2.5 stops
// above black, out over the last 1.5 below white, at surroundings `level` stops from grey.
static float clarityMidtones(float level, float2 range) {
    const float shadows = smoothstep(range.x, range.x + 2.5f, level);
    const float highlights = 1.0f - smoothstep(range.y - 1.5f, range.y, level);
    return shadows * highlights;
}

// Texture and Clarity: the bands between the pixel and its fine base, and between the fine base and the wide one,
// each raised or lowered, bounded, as a gain on the colour (`LocalMap.localContrast`). `model` is the map at the
// pixel: the texture band's (a, b), then the clarity band's; `wide` Clarity's wide band's (a, b), read from process
// version 14 on (`amount.z` 2); `amount` is `local`; `range` the picture's black and white in stops from grey.
static float3 localContrast(float3 c, float3 source, float4 model, float2 wide, float4 amount, float2 range) {
    const float l = mapGuide(source);
    const float fineBase = model.x * l + model.y;
    const float midBase = model.z * l + model.w;
    float delta;
    if (amount.z > 1.5f) {
        // Raised, the wide band, moderate edges and all; lowered, the edge-preserving one, so edges stay.
        const float wideBase = wide.x * l + wide.y;
        const float band = amount.y > 0.0f ? fineBase - wideBase : fineBase - midBase;
        // The surroundings' level: this pixel's exposed light less its own detail against the wide base.
        const float level = mapGuide(c) - log2(0.18f) - (l - wideBase);
        delta = amount.x * (l - fineBase) + amount.y * clarityMidtones(level, range) * band;
    } else {
        delta = amount.x * (l - fineBase) + amount.y * (fineBase - midBase);
    }
    return c * exp2(1.5f * tanh(delta / 1.5f));
}

// Dehaze (`HazeMap.apply`): I' = A + (I − A)·t^(e − 1), e = 1 − amount, t no lower than the pixel's own bound on its
// transmission nor than t₀ = 0.1.
static float hazeBound(float3 c, float3 air) {
    const float3 n = c / max(air, float3(1e-6f));
    return 1.0f - min(n.r, min(n.g, n.b));
}

static float3 hazeApply(float3 c, float3 air, float t, float amount) {
    const float e = 1.0f - amount;
    const float gain = pow(max(max(t, hazeBound(c, air)), 0.1f), e - 1.0f);
    return max(air + (c - air) * gain, float3(0.0f));
}

static float logistic(float x, float k, float p) { return 1.0f / (1.0f + exp(-k * (x - p))); }

// `straight_stops`.
static float straightStops(float u, float white, float order, float headroom) {
    const float w = max(white, 1e-6f);
    if (w <= headroom) { return u; }
    const float n = max(order, 1.000001f);
    const float k = clamp((n * headroom - w) / (n - 1.0f), 0.0f, headroom);
    if (u <= k) { return u; }
    if (u >= w) { return headroom; }
    const float t = (u - k) / (w - k);
    return k + (headroom - k) * (1.0f - pow(1.0f - t, n));
}

// `tone_curve_stops`: the shoulder's white and the headroom over grey arrive with the screen's extra stops added
// (`shoulder` y and x), and the encoding reaches the screen's headroom (`shoulder` z: 1 on an SDR screen, where
// `toneEncode` is `encode1`).
static float rawCurve(float u, thread const ToneShape &u_) {
    if (u >= 0.0f) {
        return toneEncode(0.18f * exp2(straightStops(u, u_.shoulder.y, kShoulderOrder, u_.shoulder.x)), u_.shoulder.z);
    }
    const float x = clamp((u - u_.toe.x) / (u_.toe.y - u_.toe.x), 0.0f, 1.0f);
    const float s0 = logistic(0.0f, u_.toe.z, u_.toe.w);
    const float s1 = logistic(1.0f, u_.toe.z, u_.toe.w);
    return (logistic(x, u_.toe.z, u_.toe.w) - s0) / (s1 - s0);
}

static float displayCurve(float3 c, thread const ToneShape &u) {
    const float y = max(dot(c, kLuma), 0.0f);
    // Not `encode1`, which clamps at white: exposure can take values past it, and the shoulder below is what
    // brings them back (`tone_display_curve_in`).
    float e = y <= 0.0031308f ? 12.92f * y : 1.055f * pow(y, 1.0f / 2.4f) - 0.055f;
    const float top = u.shoulder.w;
    const float knee = u.levels.z;
    if (e > knee) {
        e = knee < top ? knee + (top - knee) * (1.0f - exp((knee - e) / (top - knee))) : top;
    }
    const float inLo = max(-u.levels.x, 0.0f) * 0.1f;
    const float outLo = max(u.levels.x, 0.0f) * 0.1f;
    const float inHi = 1.0f - max(u.levels.y, 0.0f) * 0.2f;
    const float outHi = 1.0f + min(u.levels.y, 0.0f) * 0.2f;
    const float x = (e - inLo) / (inHi - inLo);
    if (x > 1.0f && u.shoulder.z > 1.0f) { return min(outHi + (x - 1.0f) * (inHi - inLo), top); }
    return outLo + (outHi - outLo) * clamp(x, 0.0f, 1.0f);
}

// `lut_sample`, and past 1 the continuation at slope 1 (`user_curve` on an HDR screen, `h` > 1; a layer's curve,
// `layer_curve_at`, continues whatever the screen: its callers pass `h` as 2).
static float curveSample(constant float *lut, float v, float h) {
    if (v > 1.0f && h > 1.0f) { return lut[kLutSize - 1] + (v - 1.0f); }
    const float f = clamp(v, 0.0f, 1.0f) * float(kLutSize - 1);
    const int i0 = min(int(floor(f)), kLutSize - 1);
    const int i1 = min(i0 + 1, kLutSize - 1);
    return mix(lut[i0], lut[i1], f - floor(f));
}

// The user's curve, then the mask layers' own on the value it gives, each by its weight (`MaskMix.curved`; the web's
// `layer_curves`): every layer's curve reads the same value, and adds what it moves it by. `layerCurves`: a row of
// `kLutSize` entries a layer.
static float curvesSample(constant float *lut, constant float *layerCurves, thread const MaskCurves &k, float v, float h) {
    const float e = curveSample(lut, v, h);
    float o = e;
    for (uint i = 0; i < k.count; i++) {
        if (k.weight[i] > 0.0f) { o += k.weight[i] * (curveSample(layerCurves + i * kLutSize, e, 2.0f) - e); }
    }
    return o;
}

// Halation (Tonalité's `film_halation`, shaders/develop/film.wgsl; `Develop.halation`): the halo back into the red
// layer and a little of the green at `share` of it, normalised so a flat field is left as it was.
static float3 filmHalation(float3 c, float halo, float share) {
    const float3 into = share * float3(1.0f, 0.15f, 0.0f);  // `Film.halationGreen`
    return (c + into * halo) / (1.0f + into);
}

// Film rendering (Tonalité's `film_curve_in`, shaders/develop/film.wgsl; `Develop.film`): each channel through the
// base curve and the curves on its own, after interlayer effects spread the channels apart in log exposure.
static float3 film(
    float3 c, constant DevelopUniforms &u, thread const ToneShape &t, constant float *lut, constant float *layerCurves,
    thread const MaskCurves &k, float h)
{
    // A channel at zero has no log: hold it four stops under the black point, where the curve is flat anyway.
    const float lowest = 0.18f * exp2(t.toe.x - 4.0f);
    const float3 x = log2(max(c, float3(lowest)) / 0.18f);
    const float3 s = x + u.film.y * (x - float3((x.x + x.y + x.z) / 3.0f));
    return float3(
        toneDecode(curvesSample(lut, layerCurves, k, rawCurve(s.x, t), h), h),
        toneDecode(curvesSample(lut, layerCurves, k, rawCurve(s.y, t), h), h),
        toneDecode(curvesSample(lut, layerCurves, k, rawCurve(s.z, t), h), h));
}

// MARK: Black and white (Sources/Develop: Spectral, Developer, Grain, Process)

// The exposure a film type gets from a colour, read from its table over the colour cube (`Spectral.exposure`): the
// colour scaled into the cube by its largest channel, which scales the exposure back; the eight corners blended.
static float monoAt(constant float *table, int n, int x, int y, int z) { return table[x + y * n + z * n * n]; }

static float monoExposure(float3 c, constant float *table, float side) {
    const float3 rgb = max(c, float3(0.0f));
    const float m = max(max(rgb.r, rgb.g), rgb.b);
    if (m <= 1e-10f) { return 0.0f; }
    const int n = int(side);
    const int last = n - 1;
    const float3 p = clamp(rgb / m, float3(0.0f), float3(1.0f)) * float(last);
    const int3 i0 = min(int3(floor(p)), int3(last));
    const int3 i1 = min(i0 + 1, int3(last));
    const float3 f = p - floor(p);
    const float c00 = mix(monoAt(table, n, i0.x, i0.y, i0.z), monoAt(table, n, i1.x, i0.y, i0.z), f.x);
    const float c10 = mix(monoAt(table, n, i0.x, i1.y, i0.z), monoAt(table, n, i1.x, i1.y, i0.z), f.x);
    const float c01 = mix(monoAt(table, n, i0.x, i0.y, i1.z), monoAt(table, n, i1.x, i0.y, i1.z), f.x);
    const float c11 = mix(monoAt(table, n, i0.x, i1.y, i1.z), monoAt(table, n, i1.x, i1.y, i1.z), f.x);
    return m * mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z);
}

// MARK: A colour stock

static float3 slideAt(constant float *table, int n, int x, int y, int z) {
    const int e = (x + y * n + z * n * n) * 4;
    return float3(table[e], table[e + 1], table[e + 2]);
}

// Trilinear blend of a table of `side`³ entries of four floats at `p`, in lattice units (`Slide.sample`; Tonalité's
// `slide_sample`, shaders/develop/slide.wgsl).
static float3 slideSample(constant float *table, float side, float3 p) {
    const int n = int(side);
    const int last = n - 1;
    const float3 q = clamp(p, float3(0.0f), float3(side - 1.0f));
    const int3 i0 = min(int3(floor(q)), int3(last));
    const int3 i1 = min(i0 + 1, int3(last));
    const float3 f = q - floor(q);
    const float3 c00 = mix(slideAt(table, n, i0.x, i0.y, i0.z), slideAt(table, n, i1.x, i0.y, i0.z), f.x);
    const float3 c10 = mix(slideAt(table, n, i0.x, i1.y, i0.z), slideAt(table, n, i1.x, i1.y, i0.z), f.x);
    const float3 c01 = mix(slideAt(table, n, i0.x, i0.y, i1.z), slideAt(table, n, i1.x, i0.y, i1.z), f.x);
    const float3 c11 = mix(slideAt(table, n, i0.x, i1.y, i1.z), slideAt(table, n, i1.x, i1.y, i1.z), f.x);
    return mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z);
}

// The slide's colour, linear Rec. 2020 on the display with the light table's white at 1, for the light `c` the film is
// exposed to (`Slide.colour`; Tonalité's `slide_colour`): its layer responses from the exposure table (per unit of the
// largest channel: light is linear), each layer's log H, the response table read there in log₂.
static float3 slideColour(float3 c, constant float *exposures, constant float *responses, float4 slide, float4 logH) {
    const float3 rgb = max(c, float3(0.0f));
    const float m = max(max(rgb.r, rgb.g), rgb.b);
    float3 q = float3(0.0f);
    if (m > 1e-10f) {
        q = m * slideSample(exposures, slide.y, clamp(rgb / m, float3(0.0f), float3(1.0f)) * (slide.y - 1.0f));
    }
    // Past either end of the table every curve is flat, which is what clamping to the domain gives.
    const float3 t = logH.xyz + log2(max(q, float3(1e-30f))) * 0.30102999566398f * logH.w;
    return exp2(slideSample(responses, slide.z, t * (slide.z - 1.0f)));
}

static float devSoftplus(float u) { return u > 0.0f ? u + log(1.0f + exp(-u)) : log(1.0f + exp(u)); }

// A stock's curve (`StockCurve.print`; Tonalité's shaders/develop/stock.wgsl): through middle grey with slope 1, bent
// below its toe into the fog its deepest shadows flatten into, and over above its shoulder. `s` is the uniforms'
// `stock`, `h` their `stockShoulder`.
static float stockSigmoid(float u) { return 1.0f / (1.0f + exp(-u)); }

static float stockShape(float x, float4 s, float4 h) {
    return s.z * devSoftplus((x - s.y) / s.z) - s.w * h.y * devSoftplus((x - h.x) / h.y);
}

static float stockPrint(float e, float4 s, float4 h) {
    const float x = log2(max(e, 1e-10f) / 0.18f);
    const float slope = stockSigmoid(-s.y / s.z) - s.w * stockSigmoid(-h.x / h.y);
    return 0.18f * exp2((stockShape(x, s, h) - stockShape(0.0f, s, h)) / slope);
}

// The film's exposure as the developer leaves it (`Developer.apply`).
static float developerApply(float e, float local, float adjacency, float4 d) {
    if (e <= 1e-10f || (adjacency == 0.0f && d.z == 1.0f && d.w == 0.0f)) { return e; }
    float x = log2(e / 0.18f);
    x = x + adjacency * (x - local);
    x = x + (d.z - 1.0f) * devSoftplus(x + 2.5f);
    x = x - d.w * devSoftplus(x - 1.5f);
    return 0.18f * exp2(x);
}

// pcg2d (Jarzynski and Olano, 2020): `GrainNoise.hash`.
static uint2 grainHash(uint2 v) {
    uint2 h = v * 1664525u + uint2(1013904223u);
    h.x += h.y * 1664525u;
    h.y += h.x * 1664525u;
    h = h ^ (h >> uint2(16u));
    h.x += h.y * 1664525u;
    h.y += h.x * 1664525u;
    h = h ^ (h >> uint2(16u));
    return h;
}

static float grainNode(int2 i, uint octave) {
    const uint2 h = grainHash(as_type<uint2>(i) + uint2(octave * 0x9e3779b9u, 0u));
    const float sum = float(h.x & 0xffffu) + float(h.x >> 16u) + float(h.y & 0xffffu) + float(h.y >> 16u);
    return (sum * (1.0f / 65535.0f) - 2.0f) * 1.7320508076f;
}

static float grainOctave(int2 p, float spacing, uint octave) {
    const float2 q = float2(p) * (1.0f / spacing);
    const int2 i = int2(floor(q));
    const float2 f = q - floor(q);
    const float2 s = f * f * (3.0f - 2.0f * f);
    const float v = mix(
        mix(grainNode(i, octave), grainNode(i + int2(1, 0), octave), s.x),
        mix(grainNode(i + int2(0, 1), octave), grainNode(i + int2(1, 1), octave), s.x),
        s.y);
    const float w = ((1.0f - s.x) * (1.0f - s.x) + s.x * s.x) * ((1.0f - s.y) * (1.0f - s.y) + s.y * s.y);
    return v * rsqrt(w);
}

// `layer` 0 is the one grain of black and white and the neutral rendering; 1–3 colour film's red, green and blue
// emulsions, each grained on its own (`GrainNoise.noise`).
static float grainNoise(int2 p, float size, uint layer = 0u) {
    const float halfSize = 0.5f * size;
    const float clumps = grainOctave(p, max(size, 1.0f), 2u * layer) * min(size, 1.0f);
    const float grains = grainOctave(p, max(halfSize, 1.0f), 2u * layer + 1u) * min(halfSize, 1.0f);
    return (clumps + 0.5f * grains) * 0.8944271910f;
}

// Colour film's grain (`GrainNoise.applyLayers`): each channel flickers by its own noise, by its own density.
static float3 grainApplyLayers(float3 c, float3 n, float stops, float stain, float black, float white) {
    const float3 t = clamp((log2(max(c, float3(1e-10f)) / 0.18f) - black) / (white - black), 0.0f, 1.0f);
    const float3 sigma = stops * sqrt((0.2f + t) / 1.2f) * (1.0f - stain * t);
    return c * exp2(sigma * n - 0.5f * sigma * sigma * 0.6931471806f);
}

static float3 grainApply(float3 c, float n, float stops, float stain, float black, float white, bool developed) {
    const float y = max(dot(c, kLuma), 0.0f);
    float sigma;
    if (developed) {
        const float e = encode1(y);
        sigma = stops * 4.0f * e * (1.0f - e);
    } else {
        const float t = clamp((log2(max(y, 1e-10f) / 0.18f) - black) / (white - black), 0.0f, 1.0f);
        sigma = stops * sqrt((0.2f + t) / 1.2f) * (1.0f - stain * t);
    }
    return c * exp2(sigma * n - 0.5f * sigma * sigma * 0.6931471806f);
}

// The picture's luminance as an alternative process's own tones (`ProcessTones.apply`).
static float3 processTones(float3 c, constant DevelopUniforms &u) {
    const float y = clamp(dot(c, kLuma), 0.0f, 1.0f);
    if (u.process.x < 1.5f) {
        const float wanted = mix(u.processDark.w, u.processLight.w, y);
        const float d = -log2(max(wanted, 1e-6f) / u.processLight.w) / (u.process.z * 3.3219280949f);
        return u.processLight.rgb * exp2(-d * u.processDark.rgb * 3.3219280949f);
    }
    return mix(u.processDark.rgb, u.processLight.rgb, y);
}

// `tone_apply`.
static float3 toneApply(float3 c, float e, bool developed, float h) {
    const float yOut = toneDecode(e, h);
    const float y = dot(c, kLuma);
    if (y <= 1e-10f) { return developed ? float3(yOut) : float3(0.0f); }
    return c * (yOut / y);
}

// MARK: The step

// What the mask layers add up to at one pixel (`MaskMix`).
struct MaskMix {
    float3 cone;
    float ev;
    float contrast;
    float saturation;
    ToneShape tone;
    uint pulls;
    float4 pull[8];
    MaskCurves curves;
    float4 mixer[8];  // what the layers add to the global mixer's bands
    bool mixes;       // a layer here moves the mixer
};

// Mask contrast (`MaskMix.contrast`): a power S-curve through middle grey on encoded luminance, hue kept.
static float3 maskContrast(float3 c, float amount, float headroom) {
    if (amount == 0.0f) { return c; }
    const float y = dot(c, kLuma);
    if (y <= 1e-10f) { return c; }
    if (headroom > 1.0f && y >= 1.0f) { return c; }
    const float e = encode1(y);
    const float g = exp2(amount);
    const float grey = 0.4613561295f;
    const float o = e < grey ? grey * pow(e / grey, g) : 1.0f - (1.0f - grey) * pow((1.0f - e) / (1.0f - grey), g);
    return c * (decode1(o) / y);
}

// Colour ranges' uniformity (`MaskMix.uniformity`): hue and saturation pulled toward each range's centre.
static float3 maskUniformity(float3 c, thread const MaskMix &m) {
    if (m.pulls == 0) { return c; }
    float3 lab = toOKLab(c);
    if (lab.x <= 1e-4f) { return c; }
    for (uint i = 0; i < m.pulls; i++) {
        const float4 p = m.pull[i];
        float chroma = length(lab.yz);
        float h = atan2(lab.z, lab.y);
        float d = p.z - h;
        d = d - kTau * floor((d + kPi) / kTau);
        h += p.x * d;
        const float s = chroma / lab.x;
        chroma = (s + p.y * (p.w - s)) * lab.x;
        lab = float3(lab.x, chroma * cos(h), chroma * sin(h));
    }
    return fromOKLab(lab);
}

// The channels' tool on the photosites (`ChannelSites`).
static float3 siteChannels(float3 c, constant DevelopUniforms &u) {
    const float4 v = float4(c, 1.0f);
    return float3(dot(u.sites[0], v), dot(u.sites[1], v), dot(u.sites[2], v));
}

// The opacity the photosites feeding alpha give (`site_alpha`): their light, encoded as a picture shows it.
static float siteAlpha(float3 c, constant DevelopUniforms &u) {
    const float v = clamp(dot(u.sites[3], float4(c, 1.0f)), 0.0f, 1.0f);
    if (v <= 0.0031308f) { return 12.92f * v; }
    return min(1.055f * pow(v, 1.0f / 2.4f) - 0.055f, 1.0f);
}

// The sRGB curve carried past 0 and 1, for colours outside sRGB and an HDR screen's.
static float encodeAny(float x) {
    const float v = abs(x);
    return v <= 0.0031308f ? 12.92f * x : sign(x) * (1.055f * pow(v, 1.0f / 2.4f) - 0.055f);
}

static float decodeAny(float x) {
    const float v = abs(x);
    return v <= 0.04045f ? x / 12.92f : sign(x) * pow((v + 0.055f) / 1.055f, 2.4f);
}

// The tool on the finished picture (in the display's space) and the background (`ChannelFinish.apply`); w the opacity.
static float4 finishChannels(float3 colour, float opacity, constant DevelopUniforms &u) {
    float3 c = colour;
    float a = clamp(opacity, 0.0f, 1.0f);
    if (u.channelFlags.y > 0.5f) {
        const float4 v = float4(mat(u.toSRGB) * c, 1.0f);
        c = mat(u.fromSRGB) * float3(dot(u.channelRows[0], v), dot(u.channelRows[1], v), dot(u.channelRows[2], v));
        a = clamp(encodeAny(dot(u.channelRows[3], v)), 0.0f, 1.0f);
    }
    if (u.channelBack.w > 0.5f) {
        if (a < 1.0f) {
            const float3 s = mat(u.toSRGB) * c;
            const float3 e = mix(u.channelBack.xyz, float3(encodeAny(s.x), encodeAny(s.y), encodeAny(s.z)), a);
            c = mat(u.fromSRGB) * float3(decodeAny(e.x), decodeAny(e.y), decodeAny(e.z));
        }
        a = 1.0f;
    }
    // Within the display, as the develop's own output is (the server's `flags.y`).
    return float4(clamp(c, 0.0f, u.shoulder.z), a);
}

// `input`: the pixel the develop renders, through the camera profile's pass where there is one; `plain`: the pixel as
// decoded, which the maps are read against.
static float3 develop(
    float3 input, float3 plain, constant DevelopUniforms &u, constant float *lut, constant float *monoTable, float detail, float4 model,
    float2 wideModel, float2 hazeModel, float3 air, int2 at, float around, thread const MaskMix &m, constant MaskUniforms &mu,
    constant float *layerCurves, constant float *slideExposures, constant float *slideResponses, thread float &opacity)
{
    const bool raw = u.levels.w > 0.5f;
    // The mixer's bands at this pixel: the global ones and what the layers add (`MaskMix.shape`).
    const bool mixerOn = u.flags.y > 0.5f || m.mixes;
    float4 bands[8];
    for (uint b = 0; b < 8; b++) { bands[b] = m.mixes ? u.mixer[b] + m.mixer[b] : u.mixer[b]; }
    const float vibrance = u.flags.x;
    const bool mono = u.mono.x > 0.5f;
    const ToneShape shape = m.tone;
    const float h = u.shoulder.z;
    const float gain = u.light.w * exp2(m.ev);
    float3 c = mat(u.wb) * input;
    if (mu.count.y > 0.5f) { c = mat(mu.fromCone) * (m.cone * (mat(mu.toCone) * c)); }
    c = mat(u.primaries) * c;
    c *= gain;
    // Texture and Clarity, on the scene's light: a gain from the source's own detail, so exposure and white balance
    // don't move the bands. Then Dehaze: the airlight scaled into this pixel's exposure, the transmission at this
    // pixel's own luminance.
    if (u.local.z > 0.5f && u.region.w > 0.5f) { c = localContrast(c, plain, model, wideModel, u.local, u.clarityRange.xy); }
    if (u.local.w != 0.0f && u.haze.x > 0.5f) {
        const float t = clamp(hazeModel.x * mapGuide(plain) + hazeModel.y, 0.0f, 1.0f);
        c = hazeApply(c, air * gain, t, u.local.w);
    }
    // The photosites' channels changed places: every tool after this one works on what they became.
    if (u.sites[4].x > 0.5f) {
        opacity = siteAlpha(c, u);
        c = siteChannels(c, u);
    }
    c = lightApply(c, u.light, u.region.x, detail);
    if (mono) {
        const float e = monoExposure(c, monoTable, u.mono.y);
        c = float3(developerApply(e, around, u.density.z > 0.5f ? u.developer.x : 0.0f, u.developer));
    }
    const bool mixerScene = u.flags.w > 0.5f;
    if (raw && !mono && ((mixerOn && mixerScene) || vibrance != 0.0f)) {
        c = sceneLook(c, bands, mixerOn && mixerScene, vibrance);
    }
    // Halation, colour film's (`Develop.halation`): the red layer's exposure around this place, from the map, as
    // light before the grain.
    if (!mono && u.film.z > 0.0f && u.density.z > 0.5f) { c = filmHalation(c, around, u.film.z); }
    if (u.grain.x > 0.0f && u.frame.z > 0.0f) {
        const float size = u.grain.y * u.frame.z;
        if (u.grain.w > 0.5f) {
            const float3 n = float3(grainNoise(at, size, 1u), grainNoise(at, size, 2u), grainNoise(at, size, 3u));
            c = grainApplyLayers(c, n, u.grain.x, u.grain.z, u.toe.x, u.toe.y);
        } else {
            c = grainApply(c, grainNoise(at, size), u.grain.x, u.grain.z, u.toe.x, u.toe.y, !raw);
        }
    }
    // A stock's curve: the shadows, grain and all, bent into its fog, the highlights over its shoulder.
    if (u.stock.x > 0.5f) { c = float3(stockPrint(c.r, u.stock, u.stockShoulder)); }
    // The light a colour stock is exposed to: the colour as it stands here, before the neutral path.
    const float3 scene = c;
    float e;
    if (raw) {
        c = gamutCompress(c);
        const float y = dot(c, kLuma);
        e = y <= 1e-10f ? 0.0f : rawCurve(log2(y / 0.18f), shape);
    } else {
        e = displayCurve(c, shape);
    }
    e = curvesSample(lut, layerCurves, m.curves, e, h);
    const float3 before = c;
    c = toneApply(c, e, !raw, h);
    if (u.look.x > 0.0f) {
        const float lowest = 0.18f * exp2(shape.toe.x - 4.0f);
        const float3 x = log2(max(before, float3(lowest)) / 0.18f);
        const float3 o = float3(
            toneDecode(curvesSample(lut, layerCurves, m.curves, rawCurve(x.x, shape), h), h),
            toneDecode(curvesSample(lut, layerCurves, m.curves, rawCurve(x.y, shape), h), h),
            toneDecode(curvesSample(lut, layerCurves, m.curves, rawCurve(x.z, shape), h), h));
        c = mix(c, hueHold(before, o), u.look.x);
    }
    c = toWhite(c, u.look.y);
    if (raw && u.film.x > 0.0f) { c = mix(c, film(before, u, shape, lut, layerCurves, m.curves, h), u.film.x); }
    // A colour stock's chain in place of the neutral rendering, graded as a developed file (the knee at white), mixed
    // in by its amount (`Develop.apply`).
    if (u.slide.x > 0.0f) {
        const float3 s = slideColour(scene, slideExposures, slideResponses, u.slide, u.slideLogH);
        const ToneShape slideTone = ToneShape{u.toe, u.shoulder, float4(u.slideTone.x, u.slideTone.y, 1.0f, 0.0f)};
        const float graded = curvesSample(lut, layerCurves, m.curves, displayCurve(s, slideTone), h);
        c = mix(c, toneApply(s, graded, true, h), u.slide.x);
    }
    c = saturate(maskContrast(c, m.contrast, u.shoulder.z), u.look.w + m.saturation);
    if (!mixerScene && mixerOn) { c = mixerOKLab(c, bands); }
    if (!raw && vibrance != 0.0f) { c = sceneLook(c, bands, false, vibrance); }
    if (u.flags.z > 0.5f) { c = colorGrade(c, u); }
    c = maskUniformity(c, m);
    if (u.process.x > 0.5f) { c = processTones(c, u); }

    // `output_to`: the picture leaves in the display's space, as the server's does; Present shows it as it is.
    const float3x3 toDisplay = mat(u.toDisplay);
    const float headroom = u.shoulder.z;
    float3 d = u.look.z > 0.0f ? gamutMapJMh(c, toDisplay, u.look.z, headroom) : toDisplay * c;
    return clamp(d, 0.0f, headroom);
}

// The density map at a point in its own texels (texel centres at whole numbers), blended from the four around it,
// clamped to the edge (`DensityMap.sample`).
static float densitySample(texture2d<float, access::read> m, float2 p) {
    const float2 last = float2(float(m.get_width() - 1), float(m.get_height() - 1));
    const float2 q = clamp(p, float2(0.0f), last);
    const uint2 i0 = uint2(floor(q));
    const uint2 i1 = min(i0 + 1, uint2(last));
    const float2 f = q - floor(q);
    const float top = mix(m.read(i0).r, m.read(uint2(i1.x, i0.y)).r, f.x);
    const float bottom = mix(m.read(uint2(i0.x, i1.y)).r, m.read(i1).r, f.x);
    return mix(top, bottom, f.y);
}

// Black and white's density map (`DensityMap`): the frame averaged down by `k` each way, developed to the film's log
// exposure over middle grey, without a pixel's surroundings; in colour, for halation, to the red layer's exposure.
kernel void density_exposure(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant DevelopUniforms &u [[buffer(0)]],
    constant float *monoTable [[buffer(1)]],
    constant uint &k [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const uint2 full = uint2(src.get_width(), src.get_height());
    float3 sum = float3(0.0f);
    float n = 0.0f;
    for (uint j = 0; j < k; j++) {
        for (uint i = 0; i < k; i++) {
            const uint2 p = gid * k + uint2(i, j);
            if (p.x < full.x && p.y < full.y) {
                sum += src.read(p).rgb;
                n += 1.0f;
            }
        }
    }
    float3 c = mat(u.primaries) * (mat(u.wb) * (sum / max(n, 1.0f))) * u.light.w;
    if (u.sites[4].x > 0.5f) { c = siteChannels(c, u); }
    c = lightApply(c, u.light, u.region.x, 0.0f);
    // Colour film's halation: the red layer's exposure, after the scene's look as the develop step has it there.
    if (u.mono.x < 0.5f) {
        const float vibrance = u.flags.x;
        const bool bandsOn = u.flags.y > 0.5f && u.flags.w > 0.5f;
        if (u.levels.w > 0.5f && (bandsOn || vibrance != 0.0f)) {
            float4 bands[8];
            for (uint b = 0; b < 8; b++) { bands[b] = u.mixer[b]; }
            c = sceneLook(c, bands, bandsOn, vibrance);
        }
        dst.write(float4(max(c.r, 0.0f)), gid);
        return;
    }
    const float e = monoExposure(c, monoTable, u.mono.y);
    dst.write(float4(log2(max(e, 1e-6f) / 0.18f)), gid);
}

// A Gaussian of `sigmaAxis.x` texels (at least 0.3) along one axis (`sigmaAxis.y`: 0 across, 1 down), three deviations
// each way, the edge texel repeated beyond the edge (`DensityMap.blur`).
kernel void density_blur(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float2 &sigmaAxis [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const int2 size = int2(dst.get_width(), dst.get_height());
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) { return; }
    const float sigma = max(sigmaAxis.x, 0.3f);
    const int reach = int(ceil(3.0f * sigma));
    const int2 dir = sigmaAxis.y > 0.5f ? int2(0, 1) : int2(1, 0);
    float acc = 0.0f;
    float total = 0.0f;
    for (int i = -reach; i <= reach; i++) {
        const float w = exp(-0.5f * float(i * i) / (sigma * sigma));
        acc += w * src.read(uint2(clamp(int2(gid) + dir * i, int2(0), size - 1))).r;
        total += w;
    }
    dst.write(float4(acc / total), gid);
}

// MARK: The look (a 3D LUT, after everything else)

// The LUT's uniforms (`LookUniforms`; Tonalité's `LookParams`): the display's linear colour (the develop's output)
// into the LUT's own primaries and back, its domain, the amount, its curve and its size.
struct LookUniforms {
    float4 toLut[3];   // columns
    float4 fromLut[3]; // columns
    float4 domainMin;  // xyz; w: the amount, 0…1
    float4 domainMax;  // xyz; w: 1 for γ 2.4 (Rec. 709), 0 for the sRGB curve
    float4 size;       // x: the table's size on a side; y: 1 when there is a LUT at all
};

static float3 lookEncode(float3 c, bool gamma24) {
    c = clamp(c, 0.0f, 1.0f);
    if (gamma24) { return pow(c, float3(1.0f / 2.4f)); }
    return float3(encode1(c.r), encode1(c.g), encode1(c.b));
}

static float3 lookDecode(float3 e, bool gamma24) {
    e = clamp(e, 0.0f, 1.0f);
    if (gamma24) { return pow(e, float3(2.4f)); }
    return float3(decode1(e.r), decode1(e.g), decode1(e.b));
}

// The table at `t` (its domain normalised to 0…1), by tetrahedral interpolation (Kasson, Nin, Plouffe and Hafner,
// 1995): the cube around the point is split along its grey diagonal into six tetrahedra, and the point is weighted
// over the four corners of the one it is in, so a grey stays on the table's greys (`CubeLut.sample`; tonality-editor,
// shaders/common/lut3d.wgsl).
static float3 lut3dTetrahedral(texture3d<float, access::read> table, uint n, float3 t) {
    const float3 p = clamp(t, 0.0f, 1.0f) * float(n - 1);
    const uint3 base = min(uint3(floor(p)), uint3(n - 2));
    const float3 f = p - float3(base);
    uint3 a, ab;
    float3 w; // fₐ, f_b, f_c
    if (f.r >= f.g && f.g >= f.b) {
        a = uint3(1, 0, 0); ab = uint3(1, 1, 0); w = f.rgb;
    } else if (f.r >= f.b && f.b >= f.g) {
        a = uint3(1, 0, 0); ab = uint3(1, 0, 1); w = f.rbg;
    } else if (f.g >= f.r && f.r >= f.b) {
        a = uint3(0, 1, 0); ab = uint3(1, 1, 0); w = f.grb;
    } else if (f.g >= f.b && f.b >= f.r) {
        a = uint3(0, 1, 0); ab = uint3(0, 1, 1); w = f.gbr;
    } else if (f.b >= f.r && f.r >= f.g) {
        a = uint3(0, 0, 1); ab = uint3(1, 0, 1); w = f.brg;
    } else {
        a = uint3(0, 0, 1); ab = uint3(0, 1, 1); w = f.bgr;
    }
    const float3 c0 = table.read(base).rgb, c1 = table.read(base + 1).rgb;
    const float3 ca = table.read(base + a).rgb, cab = table.read(base + ab).rgb;
    return (1.0f - w.x) * c0 + (w.x - w.y) * ca + (w.y - w.z) * cab + w.z * c1;
}

// The look on the develop's output (`LookLut.apply`; tonality-editor, shaders/client/look.wgsl): into the LUT's space
// and encoding, held to its gamut, through the table, mixed by the amount in that encoding, and back; what the gamut
// held back returns in proportion to what the LUT left, so an amount of 0 changes nothing.
static float3 applyLook(float3 c, constant LookUniforms &l, texture3d<float, access::read> table) {
    const bool gamma24 = l.domainMax.w > 0.5f;
    const float amount = l.domainMin.w;
    const float3x3 fromLut = mat(l.fromLut);
    const float3 inside = clamp(mat(l.toLut) * c, 0.0f, 1.0f);
    const float3 e = lookEncode(inside, gamma24);
    const float3 t = (e - l.domainMin.xyz) / (l.domainMax.xyz - l.domainMin.xyz);
    const float3 graded = lut3dTetrahedral(table, uint(l.size.x), t);
    const float3 held = c - fromLut * inside;
    return fromLut * lookDecode(mix(e, graded, amount), gamma24) + (1.0f - amount) * held;
}

// MARK: The camera profile (before everything else)

// The camera profile's pass (`CameraProfilePass`; tonality-editor, shaders/client/profile.wgsl), its uniforms
// (`ProfileUniforms`). The tables are one buffer of floats, the HueSatMap's then the LookTable's, each three floats an
// entry (hue shift in degrees, saturation scale, value scale), value slowest, then hue, saturation fastest.
struct ProfileUniforms {
    float4 toProPhoto[3];   // the working image → linear ProPhoto RGB, white-balanced, columns
    float4 fromProPhoto[3]; // and back, columns
    float4 hueSat;          // the HueSatMap's divisions: hue, saturation, value; w: 1 with one
    float4 look;            // the LookTable's, the same
    float4 flags;           // the LookTable's exposure; 1 when the HueSatMap's values are spaced as sRGB encodes, the
                            // same for the LookTable; where the LookTable starts in the tables, in floats
};

static float3 profileEntry(constant float *tables, uint start, int3 d, int hi, int si, int vi) {
    const uint o = start + uint(((vi * d.x + hi % d.x) * d.y + si) * 3);
    return float3(tables[o], tables[o + 1], tables[o + 2]);
}

// One table on a linear ProPhoto colour (`HSVTable.apply`; `apply_table` in profile.wgsl): its hue (0…6), saturation
// and value looked up with interpolation, hue wrapping round, then shifted and scaled. A colour with a negative
// channel passes untouched.
static float3 profileTable(float3 rgb, constant float *tables, uint start, float4 dims, bool srgb) {
    const float mx = max(rgb.r, max(rgb.g, rgb.b));
    const float mn = min(rgb.r, min(rgb.g, rgb.b));
    if (mx <= 0.0f || mn < 0.0f) { return rgb; }
    const float delta = mx - mn;
    const float s = delta / mx;
    float h = 0.0f;
    if (delta > 0.0f) {
        if (rgb.r == mx) {
            h = (rgb.g - rgb.b) / delta;
        } else if (rgb.g == mx) {
            h = 2.0f + (rgb.b - rgb.r) / delta;
        } else {
            h = 4.0f + (rgb.r - rgb.g) / delta;
        }
    }
    if (h < 0.0f) { h += 6.0f; }
    const int3 d = int3(dims.xyz);
    const float hf = h * float(d.x) / 6.0f;
    const float sf = s * float(d.y - 1);
    const float top = min(mx, 1.0f);
    const float vv = srgb ? (top <= 0.0031308f ? 12.92f * top : 1.055f * pow(top, 1.0f / 2.4f) - 0.055f) : top;
    const float vf = vv * float(max(d.z, 1) - 1);
    const int h0 = int(floor(hf));
    const int s0 = min(int(floor(sf)), d.y - 2);
    const int v0 = min(int(floor(vf)), max(d.z - 2, 0));
    const float th = hf - float(h0), ts = sf - float(s0);
    const float tv = d.z > 1 ? vf - float(v0) : 0.0f;
    float3 acc = float3(0.0f);
    for (int dv = 0; dv < 2; dv++) {
        const float wv = dv == 1 ? tv : 1.0f - tv;
        if (wv == 0.0f || (d.z == 1 && dv == 1)) { continue; }
        const int vi = min(v0 + dv, d.z - 1);
        acc += wv * mix(
            mix(profileEntry(tables, start, d, h0, s0, vi), profileEntry(tables, start, d, h0, s0 + 1, vi), ts),
            mix(profileEntry(tables, start, d, h0 + 1, s0, vi), profileEntry(tables, start, d, h0 + 1, s0 + 1, vi), ts),
            th);
    }
    float h2 = fmod(h + acc.x * 6.0f / 360.0f, 6.0f);
    if (h2 < 0.0f) { h2 += 6.0f; }
    // A hue a hair below zero rounds to a whole turn: it is zero.
    if (h2 >= 6.0f) { h2 -= 6.0f; }
    const float s2 = clamp(s * acc.y, 0.0f, 1.0f);
    const float v2 = mx * acc.z;
    // Back from HSV.
    const float i = floor(h2);
    const float f = h2 - i;
    const float p = v2 * (1.0f - s2), q = v2 * (1.0f - s2 * f), t = v2 * (1.0f - s2 * (1.0f - f));
    switch (int(i)) {
        case 0: return float3(v2, t, p);
        case 1: return float3(q, v2, p);
        case 2: return float3(p, v2, t);
        case 3: return float3(p, q, v2);
        case 4: return float3(t, p, v2);
        default: return float3(v2, p, q);
    }
}

// One pixel of the working image through the pass (`CameraProfilePass.apply`): the HueSatMap, then the LookTable at
// the exposure the profile is meant for, in ProPhoto.
static float3 profilePass(float3 c, constant ProfileUniforms &u, constant float *tables) {
    float3 pp = mat(u.toProPhoto) * c;
    if (u.hueSat.w > 0.5f) { pp = profileTable(pp, tables, 0, u.hueSat, u.flags.y > 0.5f); }
    if (u.look.w > 0.5f) {
        const float e = max(u.flags.x, 1e-6f);
        pp = profileTable(pp * e, tables, uint(u.flags.w), u.look, u.flags.z > 0.5f) / e;
    }
    return mat(u.fromProPhoto) * pp;
}

// A film negative, inverted (`Develop.invert`; the web's negative.wgsl): `negative` is the base and 1/γ, all zero
// for a positive.
static float3 negativeInvert(float3 c, float4 negative) {
    if (negative.w <= 0.0f) { return c; }
    const float3 b = negative.xyz;
    return max(pow(b / max(c, b * 1e-6f), float3(negative.w)) - 1.0f, 0.0f) * 0.0018f;
}

kernel void develop_image(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    texture2d<float, access::read> map [[texture(2)]],
    texture2d<float, access::read> density [[texture(3)]],
    texture2d<float, access::read> hazeMap [[texture(4)]],
    texture2d<float, access::read> airlight [[texture(5)]],
    texture2d_array<float, access::sample> masks [[texture(6)]],
    constant DevelopUniforms &u [[buffer(0)]],
    constant float *lut [[buffer(1)]],
    constant float *monoTable [[buffer(2)]],
    constant MaskUniforms &mu [[buffer(3)]],
    constant MaskLayerUniforms *layers [[buffer(4)]],
    texture3d<float, access::read> lookTable [[texture(7)]],
    texture2d<float, access::read> wideMap [[texture(8)]],
    constant LookUniforms &look [[buffer(5)]],
    constant float *layerCurves [[buffer(6)]],
    constant ProfileUniforms &profile [[buffer(7)]],
    constant float *profileTables [[buffer(8)]],
    constant float *slideExposures [[buffer(9)]],
    constant float *slideResponses [[buffer(10)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) {
        return;
    }
    // The camera profile's pass first, on the image as decoded (the server's order: the pass, then the develop). A
    // film negative is inverted before anything else of the develop, as the web's develop reads its source. The maps
    // are of the image as decoded: `source` is what they are read against, `input` what the develop renders.
    const float3 decoded = src.read(gid).rgb;
    const float3 source = negativeInvert(decoded, u.negative);
    float3 input = source;
    if (profile.hueSat.w + profile.look.w > 0.5f) {
        input = negativeInvert(profilePass(decoded, profile, profileTables), u.negative);
    }
    // Where this pixel is on the maps (`map_texel`): its centre over the frame's pixels per texel, less half a texel.
    const float2 onMap = (float2(gid) + u.origin.xy + 0.5f) / u.region.yz - 0.5f;
    float detail = 0.0f;
    float4 model = float4(0.0f);
    if (u.region.w > 0.5f) {
        model = mapModel(map, onMap);
        detail = localDetail(source, model.zw);
    }
    // Clarity's wide band, from process version 14 on.
    float2 wideModel = float2(0.0f);
    if (u.region.w > 0.5f && u.local.z > 1.5f) { wideModel = mapModel(wideMap, onMap).xy; }
    float2 hazeModel = float2(0.0f);
    float3 air = float3(0.0f);
    if (u.haze.x > 0.5f) {
        hazeModel = mapModel(hazeMap, onMap).xy;
        air = airlight.read(uint2(0, 0)).rgb;
    }
    const int2 at = int2(gid) + int2(u.frame.xy);
    float around = 0.0f;
    if (u.density.z > 0.5f) { around = densitySample(density, (float2(at) + 0.5f) / u.density.xy - 0.5f); }
    // The mask layers at this pixel, each weighted by its mask (`MaskParameters.mix`): masks cover the whole frame as
    // shown, read at this pixel's place in it through a linear filter.
    MaskMix m;
    m.cone = float3(1.0f);
    m.ev = 0.0f;
    m.contrast = 0.0f;
    m.saturation = 0.0f;
    m.tone = ToneShape{u.toe, u.shoulder, u.levels};
    m.pulls = 0;
    m.mixes = false;
    for (uint b = 0; b < 8; b++) {
        m.curves.weight[b] = 0.0f;
        m.mixer[b] = float4(0.0f);
    }
    const uint count = uint(mu.count.x);
    m.curves.count = min(count, 8u);
    if (count > 0) {
        constexpr sampler maskSampler(filter::linear, address::clamp_to_edge, coord::normalized);
        const float2 uv = (float2(gid) + mu.frame.xy + 0.5f) / mu.frame.zw;
        for (uint i = 0; i < min(count, 8u); i++) {
            constant MaskLayerUniforms &l = layers[i];
            float w = clamp(masks.sample(maskSampler, uv, i, level(0)).r, 0.0f, 1.0f);
            if (l.tone.w > 0.5f) { w = 1.0f - w; }
            w *= l.tone.z;
            if (w <= 0.0f) { continue; }
            m.cone *= pow(l.cone.xyz, float3(w));
            m.ev += w * l.cone.w;
            m.contrast += w * l.tone.x;
            m.saturation += w * l.tone.y;
            m.tone.toe += w * l.toe;
            m.tone.shoulder += w * l.shoulder;
            m.tone.levels += w * l.levels;
            if (l.uniformity.x + l.uniformity.y > 0.0f) {
                m.pull[m.pulls] = float4(w * l.uniformity.xy, l.uniformity.zw);
                m.pulls += 1;
            }
            if (l.flags.x > 0.5f) { m.curves.weight[i] = w; }
            if (l.flags.y > 0.5f) {
                for (uint b = 0; b < 8; b++) { m.mixer[b] += w * l.mixer[b]; }
                m.mixes = true;
            }
        }
    }
    float opacity = 1.0f;
    float3 out = develop(input, source, u, lut, monoTable, detail, model, wideModel, hazeModel, air, at, around, m, mu, layerCurves,
        slideExposures, slideResponses, opacity);
    if (look.size.y > 0.5f) { out = applyLook(out, look, lookTable); }
    dst.write(u.channelFlags.x > 0.5f ? finishChannels(out, opacity, u) : float4(out, 1.0f), gid);
}
