// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `client/develop.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/develop_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/negative.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Module 0 — a film negative (`tonality_color::params::Negative`): the scene's light from the film's density above
// its base, before anything else, so the stages after it treat it as any photo's light.
//
// ---- develop/wb.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Module 1 — white balance: diagonal Von Kries scaling in camera space.
//
// ---- develop/exposure.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Module 2 — exposure. No clamp: values above 1.0 are real scene range for the tone map to compress.
//
// ---- develop/gamut.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Module 3b — gamut compression. Implements the published formulas of the ACES Reference Gamut
// Compression (Academy Software Foundation, aces-core, Apache-2.0): distance from the achromatic axis is
// compressed beyond a threshold toward a limit, so saturated lights don't produce negative channels. The
// thresholds and limits were derived in ACEScg, so the working Rec.2020 colour is taken there for it and
// brought back.
//
// ---- common/transfer.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// sRGB transfer function (IEC 61966-2-1), shared by sRGB and Display P3 output.
//
// ---- common/color.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Rec.2020 luminance and OKLab (Björn Ottosson) on linear Rec.2020 (D65).
// Matrices are written as rows and applied with dot products, so there is no column-order ambiguity.
//
// ---- common/jmh.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// J, M, h from CAM16 (Li, Luo, Li, Xu, Melgosa, Brill, Cui, Hou, Color Research & Application 42(6), 2017) on linear
// Rec.2020 with white at 1, under a display's viewing conditions. `tonality_color::jmh` is the reference and computes
// these constants (its test `the_shader_has_these_constants` keeps them current).
//
// Matrices are written as rows and applied with dot products, so there is no column-order ambiguity.
//
// ---- develop/tone.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/light.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- uniforms/mask_layer.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- uniforms/mask_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/masks.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/mixer.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/look.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/mono.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Black and white (DESIGN.md §7, "Black and white"): the exposure a film type gets from a colour, read from the
// table `tonality_color::spectral::mono_lut` makes over the colour cube (each colour's spectrum, lit by D65, seen
// through the filter and the film's spectral sensitivity). A colour is scaled into the cube by its largest
// channel, which scales the exposure back: light is linear. r32float isn't filterable, so the eight corners are
// read and blended here.
//
// ---- develop/developer.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Black and white's developer (DESIGN.md §7, "Developers"; `tonality_color::developer`): adjacency, development
// and compensation, on the film's exposure before the tone map. Works in log exposure, stops from middle grey.
//
// ---- develop/grain.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/stock.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// A stock's curve (DESIGN.md §7, "Stocks"; `tonality_color::stock::Curve`, fitted to its file's points): through
// middle grey with slope 1, bent below its toe into the fog its deepest shadows flatten into, and over above its
// shoulder. On the film's exposure, after grain, before the tone map.
//
// ---- develop/film.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/slide.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Colour reversal film, spectrally (DESIGN.md §7, "Colour film"; module `film`): a stock rendered through its
// own file, from the two tables `tonality_color::slide` builds. One holds each colour's three layer
// responses over the colour cube (`exposure_lut`: the sheet's spectral sensitivities, under the scene's light,
// at the exposure a meter gives the stock's ISO speed); the other holds the slide's colour over the three
// layers' log H (`response_lut`: the characteristic curves, the dyes they call for, and the light table,
// in log2 — densities interpolate far better in log than linear values do). Neither table is filterable
// (rgba32float), so the eight corners are read and blended here, as `mono.wgsl` does.
//
// ---- develop/process.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/grading.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- guided/common.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// The guided filter's guide value (He, Sun and Tang, "Guided Image Filtering", ECCV 2010 / TPAMI 2013): one
// scalar per pixel, the luminance of the guide image. In the log domain the regularisation becomes relative
// to the level — a step from 0.01 to 0.02 counts as much as one from 0.5 to 1.0, as it does to the eye and as
// it does physically (both are a doubling of light) — which is what a photo in linear light wants.
//
// ---- develop/local.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- develop/haze.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Dehaze without depth (DESIGN.md §7, "Dehaze"), applied: Koschmieder's I = J·t + A·(1 − t) with the
// transmission t refined from the dark channel prior, and the amount as a change of the air's extinction — the
// transmission raised to a power e (t = e^(−βd), so t^e is e times the optical depth). e = 1 is the picture as
// it is; +100 takes e to 0, the haze the prior found removed; −100 takes it to 2, twice the haze. Rewritten so
// no division by t is left: I' = A + (I − A)·t^(e − 1).
//
// ---- develop/channels.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// The channels' tool on a RAW's photosites (DESIGN.md §7, "Channels"; `tonality_color::channels`): the camera's red,
// green and blue change places, white-balanced and exposed. `sites` (`Channels::site_uniform`) holds it as rows over
// the working colour, so it runs once haze, which is measured in the photo's own colours, is out of the way.
//
// ---- develop/output.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- client/develop.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_5 {
    metal::float4 inner[8];
};
struct type_6 {
    metal::float4 inner[4];
};
struct type_7 {
    metal::float4 inner[5];
};
struct DevelopParams {
    metal::packed_float3 wb_mul;
    float exposure;
    metal::float3x3 cam_to_work;
    metal::float3x3 work_to_disp;
    metal::float4 tone;
    float display_referred;
    float saturation;
    metal::float2 tone_mix;
    type_5 mixer;
    metal::float4 mono;
    metal::float4 grain;
    type_6 grade;
    metal::float4 grade_split;
    metal::float4 local;
    metal::float4 light;
    metal::float4 negative;
    metal::float4 developer;
    metal::float4 stock;
    metal::float4 shoulder;
    metal::float4 film;
    metal::float4 slide;
    metal::float4 slide_log_h;
    metal::float4 slide_tone;
    metal::float4 process;
    metal::float4 process_dark;
    metal::float4 process_light;
    metal::float4 pipeline;
    type_7 sites;
};
struct type_8 {
    float inner[8];
};
struct MaskLayer {
    metal::float4 gain;
    metal::float4 tone;
    metal::float4 tone_map;
    metal::float4 flags;
    type_5 mixer;
    metal::float4 uniformity;
};
struct type_12 {
    MaskLayer inner[8];
};
struct MaskParams {
    metal::float4 frame;
    uint count;
    uint _pad0_;
    uint _pad1_;
    uint _pad2_;
    type_12 layers;
};
struct MaskMix {
    metal::packed_float3 gain;
    float ev;
    float contrast;
    float saturation;
    char _pad4[8];
    metal::float4 tone;
    type_5 mixer;
    type_8 curves;
    type_5 pull;
};
constant metal::float3 GC_THRESHOLD = metal::float3(0.815, 0.803, 0.88);
constant metal::float3 GC_LIMIT = metal::float3(1.147, 1.264, 1.312);
constant metal::float3x3 REC2020_TO_AP1_ = metal::float3x3(metal::float3(0.974895, 0.0021795628, 0.00479724), metal::float3(0.019599108, 0.9955355, 0.024532016), metal::float3(0.0055059134, 0.0022849683, 0.97067076));
constant metal::float3x3 AP1_TO_REC2020_ = metal::float3x3(metal::float3(1.0258248, -0.0022343695, -0.0050133513), metal::float3(-0.020053191, 1.0045865, -0.025290072), metal::float3(-0.005771557, -0.0023521325, 1.0303035));
constant metal::float3 LUMA_2020_ = metal::float3(0.2627002, 0.67799807, 0.059301715);
constant metal::float3 R2020_TO_LMS_0_ = metal::float3(0.61668843, 0.36015907, 0.023043294);
constant metal::float3 R2020_TO_LMS_1_ = metal::float3(0.2651402, 0.6358565, 0.099030234);
constant metal::float3 R2020_TO_LMS_2_ = metal::float3(0.100150645, 0.20400432, 0.6963247);
constant metal::float3 LMS_TO_R2020_0_ = metal::float3(2.1401403, -1.2463559, 0.10643172);
constant metal::float3 LMS_TO_R2020_1_ = metal::float3(-0.88483244, 2.1631727, -0.2783616);
constant metal::float3 LMS_TO_R2020_2_ = metal::float3(-0.04857906, -0.4544909, 1.5023563);
constant metal::float3 JMH_IN_0_ = metal::float3(43.709755, 50.98783, 5.302414);
constant metal::float3 JMH_IN_1_ = metal::float3(15.44439, 76.90091, 7.6547003);
constant metal::float3 JMH_IN_2_ = metal::float3(1.0631899, 5.4973545, 93.43945);
constant metal::float3 JMH_OUT_0_ = metal::float3(0.029877756, -0.019804712, -0.000073043);
constant metal::float3 JMH_OUT_1_ = metal::float3(-0.006001806, 0.017058695, -0.001056889);
constant metal::float3 JMH_OUT_2_ = metal::float3(0.000013146, -0.000778274, 0.010765129);
constant type_8 JMH_MIX_CENTRES = type_8 {{0.401029, 0.913919, 1.745626, 2.468817, 3.425141, 4.601849, 5.237861, 5.839686}};
constant metal::float2 JMH_MIX_GUARD = metal::float2(3.0, 12.0);
constant type_8 MIX_CENTERS = type_8 {{0.436, 0.96, 1.745, 2.443, 3.403, 4.538, 5.149, 5.76}};
constant float SLIDE_LOG10_ = 0.30103;
constant metal::float3 GUIDED_LUMA = metal::float3(0.2627, 0.678, 0.0593);
constant metal::float2 CLARITY_DEVELOPED_RANGE = metal::float2(-6.0, 2.47);
constant bool HDR = false;

metal::float4 negative_invert(
    metal::float4 src,
    metal::float4 n
) {
    if (n.w <= 0.0) {
        return src;
    }
    metal::float3 t_2 = metal::max(src.xyz, n.xyz * 0.000001);
    return metal::float4(metal::max(metal::pow(n.xyz / t_2, metal::float3(n.w)) - metal::float3(1.0), metal::float3(0.0)) * 0.0018, 0.0);
}

metal::float3 white_balance(
    metal::float3 c,
    metal::float3 mul
) {
    return c * mul;
}

metal::float3 exposure(
    metal::float3 c_1,
    float gain
) {
    return c_1 * gain;
}

float gc_curve(
    float d,
    float lim,
    float thr
) {
    if (d < thr) {
        return d;
    }
    float scl = (lim - thr) / metal::pow(metal::pow((1.0 - thr) / (lim - thr), -1.2) - 1.0, 0.8333333);
    float nd = (d - thr) / scl;
    return thr + ((scl * nd) / metal::pow(1.0 + metal::pow(nd, 1.2), 0.8333333));
}

metal::float3 gamut_compress_in(
    metal::float3 c_2
) {
    float ach = metal::max(c_2.x, metal::max(c_2.y, c_2.z));
    if (ach <= 0.0) {
        return metal::float3(0.0);
    }
    metal::float3 d_5 = (metal::float3(ach) - c_2) / metal::float3(ach);
    float _e17 = gc_curve(d_5.x, 1.147, 0.815);
    float _e21 = gc_curve(d_5.y, 1.264, 0.803);
    float _e25 = gc_curve(d_5.z, 1.312, 0.88);
    metal::float3 cd = metal::float3(_e17, _e21, _e25);
    return metal::float3(ach) - (cd * ach);
}

metal::float3 gamut_compress(
    metal::float3 c_3
) {
    metal::float3 _e4 = gamut_compress_in(REC2020_TO_AP1_ * c_3);
    return AP1_TO_REC2020_ * _e4;
}

float srgb_encode1_(
    float x
) {
    float v_4 = metal::clamp(x, 0.0, 1.0);
    if (v_4 <= 0.0031308) {
        return 12.92 * v_4;
    }
    return (1.055 * metal::pow(v_4, 0.41666666)) - 0.055;
}

float srgb_decode1_(
    float x_1
) {
    float v_5 = metal::clamp(x_1, 0.0, 1.0);
    if (v_5 <= 0.04045) {
        return v_5 / 12.92;
    }
    return metal::pow((v_5 + 0.055) / 1.055, 2.4);
}

float cbrt_signed(
    float x_2
) {
    return metal::sign(x_2) * metal::pow(metal::abs(x_2), 0.33333334);
}

metal::float3 rec2020_to_oklab(
    metal::float3 c_4
) {
    float _e3 = cbrt_signed(metal::dot(R2020_TO_LMS_0_, c_4));
    float _e6 = cbrt_signed(metal::dot(R2020_TO_LMS_1_, c_4));
    float _e9 = cbrt_signed(metal::dot(R2020_TO_LMS_2_, c_4));
    return metal::float3(((0.21045426 * _e3) + (0.7936178 * _e6)) - (0.004072047 * _e9), ((1.9779985 * _e3) - (2.4285922 * _e6)) + (0.4505937 * _e9), ((0.025904037 * _e3) + (0.78277177 * _e6)) - (0.80867577 * _e9));
}

metal::float3 oklab_to_rec2020_(
    metal::float3 lab
) {
    float l_2 = (lab.x + (0.39633778 * lab.y)) + (0.21580376 * lab.z);
    float m_2 = (lab.x - (0.105561346 * lab.y)) - (0.06385417 * lab.z);
    float s_2 = (lab.x - (0.08948418 * lab.y)) - (1.2914855 * lab.z);
    metal::float3 lms = metal::float3((l_2 * l_2) * l_2, (m_2 * m_2) * m_2, (s_2 * s_2) * s_2);
    return metal::float3(metal::dot(LMS_TO_R2020_0_, lms), metal::dot(LMS_TO_R2020_1_, lms), metal::dot(LMS_TO_R2020_2_, lms));
}

float jmh_adapt(
    float x_3
) {
    float t_3 = metal::pow((0.46415907 * metal::abs(x_3)) / 100.0, 0.42);
    return (((metal::sign(x_3) * 400.0) * t_3) / (t_3 + 27.13)) + 0.1;
}

float jmh_unadapt(
    float y
) {
    float v_6 = y - 0.1;
    float a_1 = metal::min(metal::abs(v_6), 399.999);
    return (metal::sign(v_6) * 215.44339) * metal::pow((27.13 * a_1) / (400.0 - a_1), 2.3809524);
}

metal::float3 rec2020_to_jmh(
    metal::float3 c_5
) {
    float _e3 = jmh_adapt(metal::dot(JMH_IN_0_, c_5));
    float _e6 = jmh_adapt(metal::dot(JMH_IN_1_, c_5));
    float _e9 = jmh_adapt(metal::dot(JMH_IN_2_, c_5));
    metal::float3 ra = metal::float3(_e3, _e6, _e9);
    float a_2 = (ra.x - ((12.0 * ra.y) / 11.0)) + (ra.z / 11.0);
    float b_2 = ((ra.x + ra.y) - (2.0 * ra.z)) / 9.0;
    float h_18 = metal::atan2(b_2, a_2);
    float big_a = ((((2.0 * ra.x) + ra.y) + (ra.z / 20.0)) - 0.305) * 1.000304;
    float j = 100.0 * metal::pow(metal::max(big_a / 31.739315, 0.0), 1.137056);
    float e_t = 0.25 * (metal::cos(h_18 + 2.0) + 3.8);
    float t_4 = ((3462.5908 * e_t) * metal::sqrt((a_2 * a_2) + (b_2 * b_2))) / ((ra.x + ra.y) + (1.05 * ra.z));
    float chroma_1 = (metal::pow(metal::max(t_4, 0.0), 0.9) * metal::sqrt(j / 100.0)) * 0.8952179;
    return metal::float3(j, chroma_1 * 0.8254043, h_18);
}

metal::float3 jmh_to_rec2020_(
    metal::float3 jmh
) {
    float a = 0.0;
    float b = 0.0;
    float j_1 = jmh.x;
    if (j_1 <= 0.0) {
        return metal::float3(0.0);
    }
    float chroma_2 = metal::max(jmh.y, 0.0) / 0.8254043;
    float t_5 = metal::pow(chroma_2 / (metal::sqrt(j_1 / 100.0) * 0.8952179), 1.1111112);
    float big_a_1 = 31.739315 * metal::pow(j_1 / 100.0, 0.87946415);
    float p2_ = (big_a_1 / 1.000304) + 0.305;
    if (t_5 > 0.0) {
        float e_t_1 = 0.25 * (metal::cos(jmh.z + 2.0) + 3.8);
        float p1_ = (3462.5908 * e_t_1) / t_5;
        float s_3 = metal::sin(jmh.z);
        float co = metal::cos(jmh.z);
        if (metal::abs(s_3) >= metal::abs(co)) {
            b = ((p2_ * 3.05) * 0.32786885) / ((((p1_ / s_3) + (0.47826084 * (co / s_3))) - 0.019244475) + 4.7148967);
            float _e68 = b;
            a = (_e68 * co) / s_3;
        } else {
            a = ((p2_ * 3.05) * 0.32786885) / (((p1_ / co) + 0.47826084) - (-4.695652 * (s_3 / co)));
            float _e83 = a;
            b = (_e83 * s_3) / co;
        }
    }
    float _e88 = a;
    float _e92 = b;
    float _e100 = a;
    float _e104 = b;
    float _e112 = a;
    float _e116 = b;
    metal::float3 ra_1 = metal::float3((((460.0 * p2_) + (451.0 * _e88)) + (288.0 * _e92)) / 1403.0, (((460.0 * p2_) - (891.0 * _e100)) - (261.0 * _e104)) / 1403.0, (((460.0 * p2_) - (220.0 * _e112)) - (6300.0 * _e116)) / 1403.0);
    float _e124 = jmh_unadapt(ra_1.x);
    float _e126 = jmh_unadapt(ra_1.y);
    float _e128 = jmh_unadapt(ra_1.z);
    metal::float3 rgb_1 = metal::float3(_e124, _e126, _e128);
    return metal::float3(metal::dot(JMH_OUT_0_, rgb_1), metal::dot(JMH_OUT_1_, rgb_1), metal::dot(JMH_OUT_2_, rgb_1));
}

float tone_top(
    float h
) {
    if (h <= 1.0) {
        return 1.0;
    }
    return (1.055 * metal::pow(h, 0.41666666)) - 0.055;
}

float tone_encode(
    float x_4,
    float h_1
) {
    float v_7 = metal::clamp(x_4, 0.0, metal::max(h_1, 1.0));
    if (v_7 <= 0.0031308) {
        return 12.92 * v_7;
    }
    return (1.055 * metal::pow(v_7, 0.41666666)) - 0.055;
}

float tone_decode(
    float e,
    float h_2
) {
    if (h_2 <= 1.0) {
        float _e4 = srgb_decode1_(e);
        return _e4;
    }
    float v_8 = metal::max(e, 0.0);
    if (v_8 <= 0.04045) {
        return v_8 / 12.92;
    }
    return metal::pow((v_8 + 0.055) / 1.055, 2.4);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

float lut_sample(
    metal::texture1d<float, metal::access::sample> lut,
    float v
) {
    uint last = lut.get_width() - 1u;
    float f = metal::clamp(v, 0.0, 1.0) * static_cast<float>(last);
    uint i0_ = metal::min(naga_f2u32(metal::floor(f)), last);
    uint i1_ = metal::min(i0_ + 1u, last);
    metal::float4 _e17 = lut.read(metal::min(uint(i0_), lut.get_width() - 1));
    metal::float4 _e20 = lut.read(metal::min(uint(i1_), lut.get_width() - 1));
    return metal::mix(_e17.x, _e20.x, f - metal::floor(f));
}

float user_curve(
    metal::texture1d<float, metal::access::sample> lut_1,
    float v_1,
    float h_3
) {
    bool local_1 = {};
    if (v_1 > 1.0) {
        local_1 = h_3 > 1.0;
    } else {
        local_1 = false;
    }
    bool _e10 = local_1;
    if (_e10) {
        metal::float4 _e15 = lut_1.read(metal::min(uint(lut_1.get_width() - 1u), lut_1.get_width() - 1));
        return _e15.x + (v_1 - 1.0);
    }
    float _e20 = lut_sample(lut_1, v_1);
    return _e20;
}

float logistic(
    float x_5,
    float k,
    float p
) {
    return 1.0 / (1.0 + metal::exp(-(k) * (x_5 - p)));
}

float tone_display_curve_in(
    metal::float3 c_6,
    metal::float4 tone,
    float h_4
) {
    float e_1 = {};
    bool local_2 = {};
    float y_1 = metal::max(metal::dot(c_6, LUMA_2020_), 0.0);
    e_1 = (y_1 > 0.0031308) ? ((1.055 * metal::pow(y_1, 0.41666666)) - 0.055) : (12.92 * y_1);
    float knee = tone.w;
    float _e20 = tone_top(h_4);
    float _e21 = e_1;
    if (_e21 > knee) {
        local_2 = h_4 > 1.0;
    } else {
        local_2 = false;
    }
    bool _e28 = local_2;
    if (_e28) {
        float _e30 = e_1;
        e_1 = (knee < _e20) ? (knee + ((_e20 - knee) * (1.0 - metal::exp((knee - _e30) / (_e20 - knee))))) : _e20;
    } else {
        float _e41 = e_1;
        if (_e41 > knee) {
            float _e45 = e_1;
            e_1 = (knee < 1.0) ? (knee + ((1.0 - knee) * (1.0 - metal::exp((knee - _e45) / (1.0 - knee))))) : 1.0;
        }
    }
    float in_lo = metal::max(-(tone.x), 0.0) * 0.1;
    float out_lo = metal::max(tone.x, 0.0) * 0.1;
    float in_hi = 1.0 - (metal::max(tone.y, 0.0) * 0.2);
    float out_hi = 1.0 + (metal::min(tone.y, 0.0) * 0.2);
    if (h_4 > 1.0) {
        float _e86 = e_1;
        float x_9 = (_e86 - in_lo) / (in_hi - in_lo);
        if (x_9 > 1.0) {
            return metal::min(out_hi + ((x_9 - 1.0) * (in_hi - in_lo)), _e20);
        }
    }
    float _e99 = e_1;
    e_1 = out_lo + ((out_hi - out_lo) * metal::clamp((_e99 - in_lo) / (in_hi - in_lo), 0.0, 1.0));
    float _e108 = e_1;
    return _e108;
}

float straight_stops(
    float u,
    float white_ev,
    float order,
    float room
) {
    float w_2 = metal::max(white_ev, 0.000001);
    if (w_2 <= room) {
        return u;
    }
    float n_3 = metal::max(order, 1.000001);
    float k_1 = metal::clamp(((n_3 * room) - w_2) / (n_3 - 1.0), 0.0, room);
    if (u <= k_1) {
        return u;
    }
    if (u >= w_2) {
        return room;
    }
    float t_6 = (u - k_1) / (w_2 - k_1);
    return k_1 + ((room - k_1) * (1.0 - metal::pow(1.0 - t_6, n_3)));
}

float tone_curve_stops(
    float u_1,
    metal::float4 tone_1,
    float h_5
) {
    bool local_3 = {};
    if (u_1 >= 0.0) {
        local_3 = h_5 > 1.0;
    } else {
        local_3 = false;
    }
    bool _e10 = local_3;
    if (_e10) {
        float more = metal::log2(h_5);
        float _e17 = straight_stops(u_1, tone_1.y + more, 3.0, 2.473931 + more);
        float _e21 = tone_encode(0.18 * metal::exp2(_e17), h_5);
        return _e21;
    }
    if (u_1 >= 0.0) {
        float _e27 = straight_stops(u_1, tone_1.y, 3.0, 2.473931);
        float _e31 = srgb_encode1_(0.18 * metal::exp2(_e27));
        return _e31;
    }
    float x_10 = metal::clamp((u_1 - tone_1.x) / (tone_1.y - tone_1.x), 0.0, 1.0);
    float _e44 = logistic(0.0, tone_1.z, tone_1.w);
    float _e48 = logistic(1.0, tone_1.z, tone_1.w);
    float _e51 = logistic(x_10, tone_1.z, tone_1.w);
    return (_e51 - _e44) / (_e48 - _e44);
}

float tone_map_curve_in(
    metal::float3 c_7,
    metal::float4 tone_2,
    float h_6
) {
    float y_2 = metal::dot(c_7, LUMA_2020_);
    if (y_2 <= 0.0000000001) {
        return 0.0;
    }
    float _e11 = tone_curve_stops(metal::log2(y_2 / 0.18), tone_2, h_6);
    return _e11;
}

metal::float3 tone_apply(
    metal::float3 c_8,
    float e_2,
    bool developed,
    float h_7
) {
    float _e4 = tone_decode(e_2, h_7);
    float y_3 = metal::dot(c_8, LUMA_2020_);
    if (y_3 <= 0.0000000001) {
        return developed ? metal::float3(_e4) : metal::float3(0.0);
    }
    return c_8 * (_e4 / y_3);
}

metal::float3 tone_channels_in(
    metal::float3 c_9,
    metal::float4 tone_3,
    float h_8
) {
    float lowest = 0.18 * metal::exp2(tone_3.x - 4.0);
    metal::float3 x_11 = metal::log2(metal::max(c_9, metal::float3(lowest)) / metal::float3(0.18));
    float _e16 = tone_curve_stops(x_11.x, tone_3, h_8);
    float _e18 = tone_curve_stops(x_11.y, tone_3, h_8);
    float _e20 = tone_curve_stops(x_11.z, tone_3, h_8);
    return metal::float3(_e16, _e18, _e20);
}

metal::float3 hue_hold(
    metal::float3 c_10,
    metal::float3 o
) {
    float hi_1 = metal::max(c_10.x, metal::max(c_10.y, c_10.z));
    float lo_1 = metal::min(c_10.x, metal::min(c_10.y, c_10.z));
    if ((hi_1 - lo_1) < 0.0000001) {
        return o;
    }
    float ohi = metal::max(o.x, metal::max(o.y, o.z));
    float olo = metal::min(o.x, metal::min(o.y, o.z));
    return metal::float3(olo) + (((ohi - olo) * (c_10 - metal::float3(lo_1))) / metal::float3(hi_1 - lo_1));
}

metal::float3 tone_to_white(
    metal::float3 c_11,
    float amount
) {
    if (amount <= 0.0) {
        return c_11;
    }
    metal::float3 _e4 = rec2020_to_jmh(c_11);
    float up = metal::smoothstep(0.62, 0.98, _e4.x / 100.0);
    if (up <= 0.0) {
        return c_11;
    }
    metal::float3 _e21 = jmh_to_rec2020_(metal::float3(_e4.x, _e4.y * (1.0 - (amount * up)), _e4.z));
    return _e21;
}

float light_ramp(
    float t
) {
    float x_12 = metal::clamp(t / 1.0, 0.0, 1.0);
    return ((((1.0 * x_12) * x_12) * x_12) * (1.0 - (0.5 * x_12))) + metal::max(t - 1.0, 0.0);
}

metal::float3 light_apply(
    metal::float3 c_12,
    metal::float4 light,
    float detail
) {
    bool local_4 = {};
    bool local_5 = {};
    if (light.x == 0.0) {
        local_4 = light.y == 0.0;
    } else {
        local_4 = false;
    }
    bool _e12 = local_4;
    if (_e12) {
        local_5 = light.z == 0.0;
    } else {
        local_5 = false;
    }
    bool _e19 = local_5;
    if (_e19) {
        return c_12;
    }
    float y_4 = metal::dot(c_12, LUMA_2020_);
    if (y_4 <= 0.0000000001) {
        return c_12;
    }
    float u_5 = metal::log2(y_4 / 0.18);
    float b_3 = u_5 - (light.w * detail);
    float _e36 = light_ramp(b_3 - 0.5);
    float _e43 = light_ramp(-(u_5) - 0.5);
    float v_9 = (1.0 + light.z) * ((u_5 + (light.x * _e36)) + (light.y * _e43));
    return c_12 * metal::exp2(v_9 - u_5);
}

MaskMix mask_start(
    metal::float4 tone_4,
    type_5 mixer,
    float saturation
) {
    MaskMix m = {};
    m.gain = metal::float3(1.0);
    m.tone = tone_4;
    m.mixer = mixer;
    m.saturation = saturation;
    MaskMix _e10 = m;
    return _e10;
}

void mask_add(
    thread MaskMix& m_1,
    MaskLayer l,
    uint i,
    float weight,
    metal::float4 tone_5
) {
    float w = {};
    uint b_1 = 0u;
    w = metal::clamp(weight, 0.0, 1.0);
    if (l.tone.w > 0.5) {
        float _e13 = w;
        w = 1.0 - _e13;
    }
    float _e16 = w;
    w = _e16 * l.tone.z;
    float _e20 = w;
    if (_e20 <= 0.0) {
        return;
    }
    metal::float3 _e24 = m_1.gain;
    float _e27 = w;
    m_1.gain = _e24 * metal::pow(l.gain.xyz, metal::float3(_e27));
    float _e32 = m_1.ev;
    float _e33 = w;
    m_1.ev = _e32 + (_e33 * l.gain.w);
    float _e39 = m_1.contrast;
    float _e40 = w;
    m_1.contrast = _e39 + (_e40 * l.tone.x);
    float _e46 = m_1.saturation;
    float _e47 = w;
    m_1.saturation = _e46 + (_e47 * l.tone.y);
    if (l.flags.z > 0.5) {
        metal::float4 _e57 = m_1.tone;
        float _e58 = w;
        m_1.tone = _e57 + (_e58 * (l.tone_map - tone_5));
    }
    if (l.flags.y > 0.5) {
        bool loop_init = true;
        while(true) {
            if (!loop_init) {
                uint _e83 = b_1;
                b_1 = _e83 + 1u;
            }
            loop_init = false;
            uint _e69 = b_1;
            if (_e69 < 8u) {
            } else {
                break;
            }
            {
                uint _e73 = b_1;
                metal::float4 _e75 = m_1.mixer.inner[metal::min(unsigned(_e73), 7u)];
                float _e76 = w;
                uint _e78 = b_1;
                m_1.mixer.inner[metal::min(unsigned(_e73), 7u)] = _e75 + (_e76 * l.mixer.inner[metal::min(unsigned(_e78), 7u)]);
            }
        }
    }
    if (l.flags.x > 0.5) {
        float _e91 = w;
        m_1.curves.inner[metal::min(unsigned(i), 7u)] = _e91;
    }
    if ((l.uniformity.x + l.uniformity.y) > 0.0) {
        float _e101 = w;
        m_1.pull.inner[metal::min(unsigned(i), 7u)] = metal::float4(_e101 * l.uniformity.xy, l.uniformity.zw);
        return;
    } else {
        return;
    }
}

metal::float3 mask_uniformity(
    metal::float3 c_13,
    type_5 pull,
    uint count
) {
    metal::float3 lab_1 = {};
    bool moved = false;
    uint i_1 = 0u;
    float chroma = {};
    float h_9 = {};
    float d_1 = {};
    metal::float3 _e3 = rec2020_to_oklab(c_13);
    lab_1 = _e3;
    float _e6 = lab_1.x;
    if (_e6 <= 0.0001) {
        return c_13;
    }
    bool loop_init_1 = true;
    while(true) {
        if (!loop_init_1) {
            uint _e78 = i_1;
            i_1 = _e78 + 1u;
        }
        loop_init_1 = false;
        uint _e13 = i_1;
        if (_e13 < metal::min(count, 8u)) {
        } else {
            break;
        }
        {
            uint _e17 = i_1;
            metal::float4 p_5 = pull.inner[metal::min(unsigned(_e17), 7u)];
            if ((pull.inner[metal::min(unsigned(_e17), 7u)].x + pull.inner[metal::min(unsigned(_e17), 7u)].y) <= 0.0) {
                continue;
            }
            metal::float3 _e24 = lab_1;
            chroma = metal::length(_e24.yz);
            float _e29 = lab_1.z;
            float _e31 = lab_1.y;
            h_9 = metal::atan2(_e29, _e31);
            float _e35 = h_9;
            d_1 = pull.inner[metal::min(unsigned(_e17), 7u)].z - _e35;
            float _e38 = d_1;
            float _e39 = d_1;
            d_1 = _e38 - (6.2831855 * metal::floor((_e39 + 3.1415927) / 6.2831855));
            float _e48 = h_9;
            float _e50 = d_1;
            h_9 = _e48 + (pull.inner[metal::min(unsigned(_e17), 7u)].x * _e50);
            float _e53 = chroma;
            float _e55 = lab_1.x;
            float s_4 = _e53 / _e55;
            float _e63 = lab_1.x;
            chroma = (s_4 + (pull.inner[metal::min(unsigned(_e17), 7u)].y * (pull.inner[metal::min(unsigned(_e17), 7u)].w - s_4))) * _e63;
            float _e66 = lab_1.x;
            float _e67 = chroma;
            float _e68 = h_9;
            float _e71 = chroma;
            float _e72 = h_9;
            lab_1 = metal::float3(_e66, _e67 * metal::cos(_e68), _e71 * metal::sin(_e72));
            moved = true;
        }
    }
    metal::float3 _e80 = lab_1;
    metal::float3 _e81 = oklab_to_rec2020_(_e80);
    bool _e82 = moved;
    return _e82 ? _e81 : c_13;
}

float layer_curve_at(
    metal::texture2d<float, metal::access::sample> curves,
    uint row,
    float v_2
) {
    uint last_1 = metal::uint2(curves.get_width(), curves.get_height()).x - 1u;
    if (v_2 > 1.0) {
        uint clamped_lod_e11 = metal::min(uint(0), curves.get_num_mip_levels() - 1);
        metal::float4 _e11 = curves.read(metal::min(metal::uint2(metal::uint2(last_1, row)), metal::uint2(curves.get_width(clamped_lod_e11), curves.get_height(clamped_lod_e11)) - 1), clamped_lod_e11);
        return _e11.x + (v_2 - 1.0);
    }
    float f_1 = metal::clamp(v_2, 0.0, 1.0) * static_cast<float>(last_1);
    uint i0_1 = metal::min(naga_f2u32(metal::floor(f_1)), last_1);
    uint i1_1 = metal::min(i0_1 + 1u, last_1);
    uint clamped_lod_e29 = metal::min(uint(0), curves.get_num_mip_levels() - 1);
    metal::float4 _e29 = curves.read(metal::min(metal::uint2(metal::uint2(i0_1, row)), metal::uint2(curves.get_width(clamped_lod_e29), curves.get_height(clamped_lod_e29)) - 1), clamped_lod_e29);
    uint clamped_lod_e33 = metal::min(uint(0), curves.get_num_mip_levels() - 1);
    metal::float4 _e33 = curves.read(metal::min(metal::uint2(metal::uint2(i1_1, row)), metal::uint2(curves.get_width(clamped_lod_e33), curves.get_height(clamped_lod_e33)) - 1), clamped_lod_e33);
    return metal::mix(_e29.x, _e33.x, f_1 - metal::floor(f_1));
}

float layer_curves(
    float e_3,
    metal::texture2d<float, metal::access::sample> curves_1,
    type_8 weights,
    uint count_1
) {
    float out = {};
    uint i_2 = 0u;
    out = e_3;
    bool loop_init_2 = true;
    while(true) {
        if (!loop_init_2) {
            uint _e24 = i_2;
            i_2 = _e24 + 1u;
        }
        loop_init_2 = false;
        uint _e7 = i_2;
        if (_e7 < metal::min(count_1, 8u)) {
        } else {
            break;
        }
        {
            uint _e11 = i_2;
            if (weights.inner[metal::min(unsigned(_e11), 7u)] > 0.0) {
                float _e15 = out;
                uint _e16 = i_2;
                uint _e18 = i_2;
                float _e19 = layer_curve_at(curves_1, _e18, e_3);
                out = _e15 + (weights.inner[metal::min(unsigned(_e16), 7u)] * (_e19 - e_3));
            }
        }
    }
    float _e26 = out;
    return _e26;
}

metal::float3 mask_contrast(
    metal::float3 c_14,
    float amount_1,
    float h_10
) {
    bool local_6 = {};
    float o_1 = {};
    if (amount_1 == 0.0) {
        return c_14;
    }
    float y_5 = metal::dot(c_14, LUMA_2020_);
    if (y_5 <= 0.0000000001) {
        return c_14;
    }
    if (h_10 > 1.0) {
        local_6 = y_5 >= 1.0;
    } else {
        local_6 = false;
    }
    bool _e16 = local_6;
    if (_e16) {
        return c_14;
    }
    float _e17 = srgb_encode1_(y_5);
    float g = metal::exp2(amount_1);
    if (_e17 < 0.46135613) {
        o_1 = 0.46135613 * metal::pow(_e17 / 0.46135613, g);
    } else {
        o_1 = 1.0 - (0.5386439 * metal::pow((1.0 - _e17) / 0.5386439, g));
    }
    float _e36 = o_1;
    float _e37 = srgb_decode1_(_e36);
    return c_14 * (_e37 / y_5);
}

metal::float3 mask_saturation(
    metal::float3 c_15,
    float amount_2
) {
    if (amount_2 == 0.0) {
        return c_15;
    }
    metal::float3 _e4 = rec2020_to_oklab(c_15);
    metal::float3 _e13 = oklab_to_rec2020_(metal::float3(_e4.x, _e4.yz * metal::max(1.0 + amount_2, 0.0)));
    return _e13;
}

metal::float3 color_mixer(
    metal::float3 c_16,
    type_5 mixer_1
) {
    float h_11 = {};
    metal::float3 adj = metal::float3(0.0);
    uint i_3 = 0u;
    float c1_ = {};
    float hh = {};
    bool local_7 = {};
    metal::float3 _e2 = rec2020_to_oklab(c_16);
    float chroma_3 = metal::length(_e2.yz);
    if (chroma_3 < 0.00001) {
        return c_16;
    }
    h_11 = metal::atan2(_e2.z, _e2.y);
    float _e11 = h_11;
    if (_e11 < 0.0) {
        float _e14 = h_11;
        h_11 = _e14 + 6.2831855;
    }
    bool loop_init_3 = true;
    while(true) {
        if (!loop_init_3) {
            uint _e79 = i_3;
            i_3 = _e79 + 1u;
        }
        loop_init_3 = false;
        uint _e23 = i_3;
        if (_e23 < 8u) {
        } else {
            break;
        }
        {
            uint _e26 = i_3;
            uint j_2 = (_e26 + 1u) % 8u;
            uint _e31 = i_3;
            float c0_ = MIX_CENTERS.inner[metal::min(unsigned(_e31), 7u)];
            c1_ = MIX_CENTERS.inner[metal::min(unsigned(j_2), 7u)];
            float _e35 = h_11;
            hh = _e35;
            if (j_2 == 0u) {
                float _e39 = c1_;
                c1_ = _e39 + 6.2831855;
                float _e42 = hh;
                if (_e42 < c0_) {
                    float _e44 = hh;
                    hh = _e44 + 6.2831855;
                }
            }
            float _e47 = hh;
            if (_e47 >= c0_) {
                float _e51 = hh;
                float _e52 = c1_;
                local_7 = _e51 < _e52;
            } else {
                local_7 = false;
            }
            bool _e55 = local_7;
            if (_e55) {
                float _e56 = hh;
                float _e58 = c1_;
                float t_7 = (_e56 - c0_) / (_e58 - c0_);
                float w0_ = 0.5 + (0.5 * metal::cos(3.1415927 * t_7));
                uint _e68 = i_3;
                adj = (w0_ * mixer_1.inner[metal::min(unsigned(_e68), 7u)].xyz) + ((1.0 - w0_) * mixer_1.inner[metal::min(unsigned(j_2), 7u)].xyz);
                break;
            }
        }
    }
    float neutral_guard = metal::smoothstep(0.02, 0.08, chroma_3);
    float _e84 = h_11;
    float _e86 = adj.x;
    float hue = _e84 + (_e86 * neutral_guard);
    float _e90 = adj.y;
    float new_chroma = chroma_3 * metal::max(1.0 + (_e90 * neutral_guard), 0.0);
    float _e99 = adj.z;
    float lightness = _e2.x + (_e99 * neutral_guard);
    metal::float3 _e107 = oklab_to_rec2020_(metal::float3(lightness, new_chroma * metal::cos(hue), new_chroma * metal::sin(hue)));
    return _e107;
}

metal::float3 scene_look(
    metal::float3 c_17,
    type_5 mixer_2,
    bool bands_on,
    float vibrance
) {
    float h_12 = {};
    float j2_ = {};
    float m2_ = {};
    float h2_ = {};
    metal::float3 adj_1 = metal::float3(0.0);
    uint i_4 = 0u;
    float c1_1 = {};
    float hh_1 = {};
    bool local_8 = {};
    metal::float3 _e4 = rec2020_to_jmh(c_17);
    if (_e4.y < 0.0001) {
        return c_17;
    }
    h_12 = _e4.z;
    float _e10 = h_12;
    if (_e10 < 0.0) {
        float _e13 = h_12;
        h_12 = _e13 + 6.2831855;
    }
    j2_ = _e4.x;
    m2_ = _e4.y;
    float _e20 = h_12;
    h2_ = _e20;
    if (bands_on) {
        bool loop_init_4 = true;
        while(true) {
            if (!loop_init_4) {
                uint _e84 = i_4;
                i_4 = _e84 + 1u;
            }
            loop_init_4 = false;
            uint _e28 = i_4;
            if (_e28 < 8u) {
            } else {
                break;
            }
            {
                uint _e31 = i_4;
                uint k_2 = (_e31 + 1u) % 8u;
                uint _e36 = i_4;
                float c0_1 = JMH_MIX_CENTRES.inner[metal::min(unsigned(_e36), 7u)];
                c1_1 = JMH_MIX_CENTRES.inner[metal::min(unsigned(k_2), 7u)];
                float _e40 = h_12;
                hh_1 = _e40;
                if (k_2 == 0u) {
                    float _e44 = c1_1;
                    c1_1 = _e44 + 6.2831855;
                    float _e47 = hh_1;
                    if (_e47 < c0_1) {
                        float _e49 = hh_1;
                        hh_1 = _e49 + 6.2831855;
                    }
                }
                float _e52 = hh_1;
                if (_e52 >= c0_1) {
                    float _e56 = hh_1;
                    float _e57 = c1_1;
                    local_8 = _e56 < _e57;
                } else {
                    local_8 = false;
                }
                bool _e60 = local_8;
                if (_e60) {
                    float _e61 = hh_1;
                    float _e63 = c1_1;
                    float t_8 = (_e61 - c0_1) / (_e63 - c0_1);
                    float w0_1 = 0.5 + (0.5 * metal::cos(3.1415927 * t_8));
                    uint _e73 = i_4;
                    adj_1 = (w0_1 * mixer_2.inner[metal::min(unsigned(_e73), 7u)].xyz) + ((1.0 - w0_1) * mixer_2.inner[metal::min(unsigned(k_2), 7u)].xyz);
                    break;
                }
            }
        }
        float guard = metal::smoothstep(3.0, 12.0, _e4.y);
        float _e90 = h_12;
        float _e92 = adj_1.x;
        h2_ = _e90 + (_e92 * guard);
        float _e97 = adj_1.y;
        m2_ = _e4.y * metal::max(1.0 + (_e97 * guard), 0.0);
        float _e106 = adj_1.z;
        j2_ = metal::max(_e4.x + ((_e106 * 100.0) * guard), 0.0);
    }
    if (vibrance != 0.0) {
        float _e115 = m2_;
        float weak = 1.0 - metal::smoothstep(0.0, 40.0, _e115);
        float _e121 = m2_;
        m2_ = _e121 * metal::max(1.0 + ((0.6 * vibrance) * weak), 0.0);
    }
    float _e130 = j2_;
    float _e131 = m2_;
    float _e132 = h2_;
    metal::float3 _e134 = jmh_to_rec2020_(metal::float3(_e130, _e131, _e132));
    return _e134;
}

metal::uint3 naga_f2u32(metal::float3 value) {
    return static_cast<metal::uint3>(metal::clamp(value, 0.0, 4294967000.0));
}

float mono_exposure(
    metal::float3 c_18,
    metal::texture3d<float, metal::access::sample> table,
    float side
) {
    metal::float3 rgb_2 = metal::max(c_18, metal::float3(0.0));
    float m_3 = metal::max(metal::max(rgb_2.x, rgb_2.y), rgb_2.z);
    if (m_3 <= 0.0000000001) {
        return 0.0;
    }
    uint last_2 = naga_f2u32(side) - 1u;
    metal::float3 p_6 = metal::clamp(rgb_2 / metal::float3(m_3), metal::float3(0.0), metal::float3(1.0)) * static_cast<float>(last_2);
    metal::uint3 i0_2 = metal::min(naga_f2u32(metal::floor(p_6)), metal::uint3(last_2));
    metal::uint3 i1_2 = metal::min(i0_2 + metal::uint3(1u), metal::uint3(last_2));
    metal::float3 f_2 = p_6 - metal::floor(p_6);
    uint clamped_lod_e42 = metal::min(uint(0), table.get_num_mip_levels() - 1);
    metal::float4 _e42 = table.read(metal::min(metal::uint3(metal::uint3(i0_2.x, i0_2.y, i0_2.z)), metal::uint3(table.get_width(clamped_lod_e42), table.get_height(clamped_lod_e42), table.get_depth(clamped_lod_e42)) - 1), clamped_lod_e42);
    uint clamped_lod_e49 = metal::min(uint(0), table.get_num_mip_levels() - 1);
    metal::float4 _e49 = table.read(metal::min(metal::uint3(metal::uint3(i1_2.x, i0_2.y, i0_2.z)), metal::uint3(table.get_width(clamped_lod_e49), table.get_height(clamped_lod_e49), table.get_depth(clamped_lod_e49)) - 1), clamped_lod_e49);
    float c00_ = metal::mix(_e42.x, _e49.x, f_2.x);
    uint clamped_lod_e58 = metal::min(uint(0), table.get_num_mip_levels() - 1);
    metal::float4 _e58 = table.read(metal::min(metal::uint3(metal::uint3(i0_2.x, i1_2.y, i0_2.z)), metal::uint3(table.get_width(clamped_lod_e58), table.get_height(clamped_lod_e58), table.get_depth(clamped_lod_e58)) - 1), clamped_lod_e58);
    uint clamped_lod_e65 = metal::min(uint(0), table.get_num_mip_levels() - 1);
    metal::float4 _e65 = table.read(metal::min(metal::uint3(metal::uint3(i1_2.x, i1_2.y, i0_2.z)), metal::uint3(table.get_width(clamped_lod_e65), table.get_height(clamped_lod_e65), table.get_depth(clamped_lod_e65)) - 1), clamped_lod_e65);
    float c10_ = metal::mix(_e58.x, _e65.x, f_2.x);
    uint clamped_lod_e74 = metal::min(uint(0), table.get_num_mip_levels() - 1);
    metal::float4 _e74 = table.read(metal::min(metal::uint3(metal::uint3(i0_2.x, i0_2.y, i1_2.z)), metal::uint3(table.get_width(clamped_lod_e74), table.get_height(clamped_lod_e74), table.get_depth(clamped_lod_e74)) - 1), clamped_lod_e74);
    uint clamped_lod_e81 = metal::min(uint(0), table.get_num_mip_levels() - 1);
    metal::float4 _e81 = table.read(metal::min(metal::uint3(metal::uint3(i1_2.x, i0_2.y, i1_2.z)), metal::uint3(table.get_width(clamped_lod_e81), table.get_height(clamped_lod_e81), table.get_depth(clamped_lod_e81)) - 1), clamped_lod_e81);
    float c01_ = metal::mix(_e74.x, _e81.x, f_2.x);
    uint clamped_lod_e90 = metal::min(uint(0), table.get_num_mip_levels() - 1);
    metal::float4 _e90 = table.read(metal::min(metal::uint3(metal::uint3(i0_2.x, i1_2.y, i1_2.z)), metal::uint3(table.get_width(clamped_lod_e90), table.get_height(clamped_lod_e90), table.get_depth(clamped_lod_e90)) - 1), clamped_lod_e90);
    uint clamped_lod_e97 = metal::min(uint(0), table.get_num_mip_levels() - 1);
    metal::float4 _e97 = table.read(metal::min(metal::uint3(metal::uint3(i1_2.x, i1_2.y, i1_2.z)), metal::uint3(table.get_width(clamped_lod_e97), table.get_height(clamped_lod_e97), table.get_depth(clamped_lod_e97)) - 1), clamped_lod_e97);
    float c11_ = metal::mix(_e90.x, _e97.x, f_2.x);
    return m_3 * metal::mix(metal::mix(c00_, c10_, f_2.y), metal::mix(c01_, c11_, f_2.y), f_2.z);
}

float dev_softplus(
    float u_2
) {
    return (u_2 > 0.0) ? (u_2 + metal::log(1.0 + metal::exp(-(u_2)))) : metal::log(1.0 + metal::exp(u_2));
}

float developer_apply(
    float e_4,
    float local_9,
    float adjacency,
    metal::float4 d_2
) {
    bool local_10 = {};
    bool local_11 = {};
    bool local_12 = {};
    float x_6 = {};
    if (!((e_4 <= 0.0000000001))) {
        if (adjacency == 0.0) {
            local_11 = d_2.z == 1.0;
        } else {
            local_11 = false;
        }
        bool _e17 = local_11;
        if (_e17) {
            local_12 = d_2.w == 0.0;
        } else {
            local_12 = false;
        }
        bool _e24 = local_12;
        local_10 = _e24;
    } else {
        local_10 = true;
    }
    bool _e26 = local_10;
    if (_e26) {
        return e_4;
    }
    x_6 = metal::log2(e_4 / 0.18);
    float _e31 = x_6;
    float _e32 = x_6;
    x_6 = _e31 + (adjacency * (_e32 - local_9));
    float _e36 = x_6;
    float _e40 = x_6;
    float _e43 = dev_softplus(_e40 - -2.5);
    x_6 = _e36 + ((d_2.z - 1.0) * _e43);
    float _e46 = x_6;
    float _e48 = x_6;
    float _e51 = dev_softplus(_e48 - 1.5);
    x_6 = _e46 - (d_2.w * _e51);
    float _e54 = x_6;
    return 0.18 * metal::exp2(_e54);
}

metal::uint2 grain_hash(
    metal::uint2 v_3
) {
    metal::uint2 h_13 = {};
    h_13 = (v_3 * 1664525u) + metal::uint2(1013904223u);
    uint _e8 = h_13.x;
    uint _e10 = h_13.y;
    h_13.x = _e8 + (_e10 * 1664525u);
    uint _e15 = h_13.y;
    uint _e17 = h_13.x;
    h_13.y = _e15 + (_e17 * 1664525u);
    metal::uint2 _e21 = h_13;
    metal::uint2 _e22 = h_13;
    h_13 = _e21 ^ (_e22 >> metal::uint2(16u));
    uint _e28 = h_13.x;
    uint _e30 = h_13.y;
    h_13.x = _e28 + (_e30 * 1664525u);
    uint _e35 = h_13.y;
    uint _e37 = h_13.x;
    h_13.y = _e35 + (_e37 * 1664525u);
    metal::uint2 _e41 = h_13;
    metal::uint2 _e42 = h_13;
    h_13 = _e41 ^ (_e42 >> metal::uint2(16u));
    metal::uint2 _e47 = h_13;
    return _e47;
}

float grain_node(
    metal::int2 i_5,
    uint octave
) {
    metal::uint2 _e8 = grain_hash(as_type<metal::uint2>(i_5) + metal::uint2(octave * 2654435769u, 0u));
    float sum = ((static_cast<float>(_e8.x & 65535u) + static_cast<float>(_e8.x >> 16u)) + static_cast<float>(_e8.y & 65535u)) + static_cast<float>(_e8.y >> 16u);
    return ((sum * 0.000015259022) - 2.0) * 1.7320508;
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

float grain_octave(
    metal::int2 p_1,
    float spacing,
    uint octave_1
) {
    metal::float2 q_1 = static_cast<metal::float2>(p_1) * (1.0 / spacing);
    metal::int2 i_9 = naga_f2i32(metal::floor(q_1));
    metal::float2 f_3 = q_1 - metal::floor(q_1);
    metal::float2 s_5 = (f_3 * f_3) * (metal::float2(3.0) - (2.0 * f_3));
    float _e18 = grain_node(i_9, octave_1);
    float _e23 = grain_node(as_type<metal::int2>(as_type<metal::uint2>(i_9) + as_type<metal::uint2>(metal::int2(1, 0))), octave_1);
    float _e30 = grain_node(as_type<metal::int2>(as_type<metal::uint2>(i_9) + as_type<metal::uint2>(metal::int2(0, 1))), octave_1);
    float _e35 = grain_node(as_type<metal::int2>(as_type<metal::uint2>(i_9) + as_type<metal::uint2>(metal::int2(1, 1))), octave_1);
    float v_10 = metal::mix(metal::mix(_e18, _e23, s_5.x), metal::mix(_e30, _e35, s_5.x), s_5.y);
    float w_3 = (((1.0 - s_5.x) * (1.0 - s_5.x)) + (s_5.x * s_5.x)) * (((1.0 - s_5.y) * (1.0 - s_5.y)) + (s_5.y * s_5.y));
    return v_10 * metal::rsqrt(w_3);
}

float grain_noise_layer(
    metal::int2 p_2,
    float size,
    uint layer
) {
    float half_ = 0.5 * size;
    float _e9 = grain_octave(p_2, metal::max(size, 1.0), 2u * layer);
    float clumps = _e9 * metal::min(size, 1.0);
    float _e19 = grain_octave(p_2, metal::max(half_, 1.0), (2u * layer) + 1u);
    float grains = _e19 * metal::min(half_, 1.0);
    return (clumps + (0.5 * grains)) * 0.8944272;
}

float grain_noise(
    metal::int2 p_3,
    float size_1
) {
    float _e3 = grain_noise_layer(p_3, size_1, 0u);
    return _e3;
}

metal::float3 grain_apply(
    metal::float3 c_19,
    float n_1,
    float stops,
    float stain,
    metal::float4 tone_6,
    bool developed_1
) {
    float sigma = {};
    float y_6 = metal::max(metal::dot(c_19, LUMA_2020_), 0.0);
    if (developed_1) {
        float _e11 = srgb_encode1_(y_6);
        sigma = ((stops * 4.0) * _e11) * (1.0 - _e11);
    } else {
        float t_9 = metal::clamp((metal::log2(metal::max(y_6, 0.0000000001) / 0.18) - tone_6.x) / (tone_6.y - tone_6.x), 0.0, 1.0);
        sigma = (stops * metal::sqrt((0.2 + t_9) / 1.2)) * (1.0 - (stain * t_9));
    }
    float _e42 = sigma;
    float _e44 = sigma;
    float _e47 = sigma;
    return c_19 * metal::exp2((_e42 * n_1) - (((0.5 * _e44) * _e47) * 0.6931472));
}

metal::float3 grain_apply_layers(
    metal::float3 c_20,
    metal::float3 n_2,
    float stops_1,
    float stain_1,
    metal::float4 tone_7
) {
    metal::float3 t_10 = metal::clamp((metal::log2(metal::max(c_20, metal::float3(0.0000000001)) / metal::float3(0.18)) - metal::float3(tone_7.x)) / metal::float3(tone_7.y - tone_7.x), metal::float3(0.0), metal::float3(1.0));
    metal::float3 sigma_1 = (stops_1 * metal::sqrt((metal::float3(0.2) + t_10) / metal::float3(1.2))) * (metal::float3(1.0) - (stain_1 * t_10));
    return c_20 * metal::exp2((sigma_1 * n_2) - (((0.5 * sigma_1) * sigma_1) * 0.6931472));
}

float stock_softplus(
    float u_3
) {
    return (u_3 > 0.0) ? (u_3 + metal::log(1.0 + metal::exp(-(u_3)))) : metal::log(1.0 + metal::exp(u_3));
}

float stock_sigmoid(
    float u_4
) {
    return 1.0 / (1.0 + metal::exp(-(u_4)));
}

float stock_shape(
    float x_7,
    metal::float4 s,
    metal::float4 h_14
) {
    float _e8 = stock_softplus((x_7 - s.y) / s.z);
    float _e17 = stock_softplus((x_7 - h_14.x) / h_14.y);
    return (s.z * _e8) - ((s.w * h_14.y) * _e17);
}

float stock_print(
    float e_5,
    metal::float4 s_1,
    metal::float4 h_15
) {
    float x_13 = metal::log2(metal::max(e_5, 0.0000000001) / 0.18);
    float _e12 = stock_sigmoid(-(s_1.y) / s_1.z);
    float _e18 = stock_sigmoid(-(h_15.x) / h_15.y);
    float slope = _e12 - (s_1.w * _e18);
    float _e21 = stock_shape(x_13, s_1, h_15);
    float _e23 = stock_shape(0.0, s_1, h_15);
    return 0.18 * metal::exp2((_e21 - _e23) / slope);
}

metal::float3 film_curve_in(
    metal::float3 c_21,
    metal::float4 tone_8,
    float spread,
    float h_16
) {
    float lowest_1 = 0.18 * metal::exp2(tone_8.x - 4.0);
    metal::float3 x_14 = metal::log2(metal::max(c_21, metal::float3(lowest_1)) / metal::float3(0.18));
    metal::float3 xs = x_14 + (spread * (x_14 - metal::float3(((x_14.x + x_14.y) + x_14.z) / 3.0)));
    float _e28 = tone_curve_stops(xs.x, tone_8, h_16);
    float _e30 = tone_curve_stops(xs.y, tone_8, h_16);
    float _e32 = tone_curve_stops(xs.z, tone_8, h_16);
    return metal::float3(_e28, _e30, _e32);
}

metal::float3 film_halation(
    metal::float3 c_22,
    float halo,
    float share
) {
    metal::float3 into = share * metal::float3(1.0, 0.15, 0.0);
    return (c_22 + (into * halo)) / (metal::float3(1.0) + into);
}

metal::float3 slide_sample(
    metal::texture3d<float, metal::access::sample> table_1,
    float side_1,
    metal::float3 p_4
) {
    uint last_3 = naga_f2u32(side_1) - 1u;
    metal::float3 q_2 = metal::clamp(p_4, metal::float3(0.0), metal::float3(side_1 - 1.0));
    metal::uint3 i0_3 = metal::min(naga_f2u32(metal::floor(q_2)), metal::uint3(last_3));
    metal::uint3 i1_3 = metal::min(i0_3 + metal::uint3(1u), metal::uint3(last_3));
    metal::float3 f_4 = q_2 - metal::floor(q_2);
    uint clamped_lod_e28 = metal::min(uint(0), table_1.get_num_mip_levels() - 1);
    metal::float4 _e28 = table_1.read(metal::min(metal::uint3(metal::uint3(i0_3.x, i0_3.y, i0_3.z)), metal::uint3(table_1.get_width(clamped_lod_e28), table_1.get_height(clamped_lod_e28), table_1.get_depth(clamped_lod_e28)) - 1), clamped_lod_e28);
    uint clamped_lod_e35 = metal::min(uint(0), table_1.get_num_mip_levels() - 1);
    metal::float4 _e35 = table_1.read(metal::min(metal::uint3(metal::uint3(i1_3.x, i0_3.y, i0_3.z)), metal::uint3(table_1.get_width(clamped_lod_e35), table_1.get_height(clamped_lod_e35), table_1.get_depth(clamped_lod_e35)) - 1), clamped_lod_e35);
    metal::float3 c00_1 = metal::mix(_e28.xyz, _e35.xyz, f_4.x);
    uint clamped_lod_e44 = metal::min(uint(0), table_1.get_num_mip_levels() - 1);
    metal::float4 _e44 = table_1.read(metal::min(metal::uint3(metal::uint3(i0_3.x, i1_3.y, i0_3.z)), metal::uint3(table_1.get_width(clamped_lod_e44), table_1.get_height(clamped_lod_e44), table_1.get_depth(clamped_lod_e44)) - 1), clamped_lod_e44);
    uint clamped_lod_e51 = metal::min(uint(0), table_1.get_num_mip_levels() - 1);
    metal::float4 _e51 = table_1.read(metal::min(metal::uint3(metal::uint3(i1_3.x, i1_3.y, i0_3.z)), metal::uint3(table_1.get_width(clamped_lod_e51), table_1.get_height(clamped_lod_e51), table_1.get_depth(clamped_lod_e51)) - 1), clamped_lod_e51);
    metal::float3 c10_1 = metal::mix(_e44.xyz, _e51.xyz, f_4.x);
    uint clamped_lod_e60 = metal::min(uint(0), table_1.get_num_mip_levels() - 1);
    metal::float4 _e60 = table_1.read(metal::min(metal::uint3(metal::uint3(i0_3.x, i0_3.y, i1_3.z)), metal::uint3(table_1.get_width(clamped_lod_e60), table_1.get_height(clamped_lod_e60), table_1.get_depth(clamped_lod_e60)) - 1), clamped_lod_e60);
    uint clamped_lod_e67 = metal::min(uint(0), table_1.get_num_mip_levels() - 1);
    metal::float4 _e67 = table_1.read(metal::min(metal::uint3(metal::uint3(i1_3.x, i0_3.y, i1_3.z)), metal::uint3(table_1.get_width(clamped_lod_e67), table_1.get_height(clamped_lod_e67), table_1.get_depth(clamped_lod_e67)) - 1), clamped_lod_e67);
    metal::float3 c01_1 = metal::mix(_e60.xyz, _e67.xyz, f_4.x);
    uint clamped_lod_e76 = metal::min(uint(0), table_1.get_num_mip_levels() - 1);
    metal::float4 _e76 = table_1.read(metal::min(metal::uint3(metal::uint3(i0_3.x, i1_3.y, i1_3.z)), metal::uint3(table_1.get_width(clamped_lod_e76), table_1.get_height(clamped_lod_e76), table_1.get_depth(clamped_lod_e76)) - 1), clamped_lod_e76);
    uint clamped_lod_e83 = metal::min(uint(0), table_1.get_num_mip_levels() - 1);
    metal::float4 _e83 = table_1.read(metal::min(metal::uint3(metal::uint3(i1_3.x, i1_3.y, i1_3.z)), metal::uint3(table_1.get_width(clamped_lod_e83), table_1.get_height(clamped_lod_e83), table_1.get_depth(clamped_lod_e83)) - 1), clamped_lod_e83);
    metal::float3 c11_1 = metal::mix(_e76.xyz, _e83.xyz, f_4.x);
    return metal::mix(metal::mix(c00_1, c10_1, f_4.y), metal::mix(c01_1, c11_1, f_4.y), f_4.z);
}

metal::float3 slide_colour(
    metal::float3 c_23,
    metal::texture3d<float, metal::access::sample> exposures,
    metal::texture3d<float, metal::access::sample> responses,
    metal::float4 slide,
    metal::float4 log_h
) {
    metal::float3 q = metal::float3(0.0);
    metal::float3 rgb_3 = metal::max(c_23, metal::float3(0.0));
    float m_4 = metal::max(metal::max(rgb_3.x, rgb_3.y), rgb_3.z);
    if (m_4 > 0.0000000001) {
        metal::float3 _e30 = slide_sample(exposures, slide.y, metal::clamp(rgb_3 / metal::float3(m_4), metal::float3(0.0), metal::float3(1.0)) * (slide.y - 1.0));
        q = m_4 * _e30;
    }
    metal::float3 _e33 = q;
    metal::float3 t_11 = log_h.xyz + ((metal::log2(metal::max(_e33, metal::float3(0.000000000000000000000000000001))) * SLIDE_LOG10_) * log_h.w);
    metal::float3 _e48 = slide_sample(responses, slide.z, t_11 * (slide.z - 1.0));
    return metal::exp2(_e48);
}

metal::float3 process_tones(
    metal::float3 c_24,
    metal::float4 process,
    metal::float4 dark,
    metal::float4 light_1
) {
    float y_7 = metal::clamp(metal::dot(c_24, LUMA_2020_), 0.0, 1.0);
    if (process.x < 1.5) {
        float wanted = metal::mix(dark.w, light_1.w, y_7);
        float d_6 = -(metal::log2(metal::max(wanted, 0.000001) / light_1.w)) / (process.z * 3.321928);
        return light_1.xyz * metal::exp2((-(d_6) * dark.xyz) * 3.321928);
    }
    return metal::mix(dark.xyz, light_1.xyz, y_7);
}

metal::float3 grade_weights(
    float l_1,
    metal::float4 split
) {
    float m_5 = metal::clamp(split.y, 0.05, 0.95);
    float s_6 = metal::pow(metal::clamp(1.0 - (l_1 / m_5), 0.0, 1.0), split.z);
    float h_19 = metal::pow(metal::clamp((l_1 - m_5) / (1.0 - m_5), 0.0, 1.0), split.z);
    return metal::float3(s_6, (1.0 - s_6) - h_19, h_19);
}

metal::float3 color_grade(
    metal::float3 c_25,
    type_6 wheels,
    metal::float4 split_1
) {
    metal::float3 lab_2 = {};
    metal::float3 _e3 = rec2020_to_oklab(c_25);
    lab_2 = _e3;
    float _e6 = lab_2.x;
    metal::float3 _e10 = grade_weights(metal::clamp(_e6, 0.0, 1.0), split_1);
    metal::float3 shift = (((_e10.x * wheels.inner[0].xyz) + (_e10.y * wheels.inner[1].xyz)) + (_e10.z * wheels.inner[2].xyz)) + wheels.inner[3].xyz;
    float _e30 = lab_2.x;
    lab_2.x = metal::max(_e30 + shift.z, 0.0);
    float _e36 = lab_2.x;
    float _e38 = lab_2.y;
    float _e42 = lab_2.z;
    lab_2 = metal::float3(_e36, _e38 + shift.x, _e42 + shift.y);
    metal::float3 _e46 = lab_2;
    metal::float3 _e47 = oklab_to_rec2020_(_e46);
    return _e47;
}

float guided_guide(
    metal::float3 rgb,
    uint log_mode
) {
    float y_8 = metal::max(metal::dot(rgb, GUIDED_LUMA), 0.0);
    if (log_mode == 1u) {
        return metal::log2(metal::max(y_8, 0.00024414063));
    }
    return y_8;
}

float clarity_midtones(
    float level,
    metal::float2 range
) {
    float shadows = metal::smoothstep(range.x, range.x + 2.5, level);
    float highlights = 1.0 - metal::smoothstep(range.y - 1.5, range.y, level);
    return shadows * highlights;
}

metal::float3 local_contrast(
    metal::float3 c_26,
    metal::float3 source,
    metal::float4 coef,
    metal::float4 wide,
    metal::float4 amount_3,
    metal::float2 range_1
) {
    float delta = {};
    float _e7 = guided_guide(source, 1u);
    float fine_base = (coef.x * _e7) + coef.y;
    float mid_base = (coef.z * _e7) + coef.w;
    if (amount_3.z > 1.5) {
        float wide_base = (wide.x * _e7) + wide.y;
        float band = (amount_3.y > 0.0) ? (fine_base - wide_base) : (fine_base - mid_base);
        float _e31 = guided_guide(c_26, 1u);
        float level_1 = (_e31 - -2.473931) - (_e7 - wide_base);
        float _e40 = clarity_midtones(level_1, range_1);
        delta = (amount_3.x * (_e7 - fine_base)) + ((amount_3.y * _e40) * band);
    } else {
        delta = (amount_3.x * (_e7 - fine_base)) + (amount_3.y * (fine_base - mid_base));
    }
    float _e51 = delta;
    float limited = 1.5 * metal::tanh(_e51 / 1.5);
    return c_26 * metal::exp2(limited);
}

float local_detail(
    metal::float3 source_1,
    metal::float4 coef_1
) {
    float _e3 = guided_guide(source_1, 1u);
    float _e6 = guided_guide(source_1, 1u);
    float delta_1 = _e3 - ((coef_1.z * _e6) + coef_1.w);
    return 1.5 * metal::tanh(delta_1 / 1.5);
}

float haze_bound(
    metal::float3 c_27,
    metal::float3 air
) {
    metal::float3 n_4 = c_27 / metal::max(air, metal::float3(0.000001));
    return 1.0 - metal::min(n_4.x, metal::min(n_4.y, n_4.z));
}

metal::float3 haze_apply(
    metal::float3 c_28,
    metal::float3 air_1,
    float t_1,
    float amount_4
) {
    float e_7 = 1.0 - amount_4;
    float _e6 = haze_bound(c_28, air_1);
    float gain_1 = metal::pow(metal::max(metal::max(t_1, _e6), 0.1), e_7 - 1.0);
    return metal::max(air_1 + ((c_28 - air_1) * gain_1), metal::float3(0.0));
}

metal::float3 site_channels(
    metal::float3 c_29,
    type_7 sites
) {
    metal::float4 v_11 = metal::float4(c_29, 1.0);
    return metal::float3(metal::dot(sites.inner[0], v_11), metal::dot(sites.inner[1], v_11), metal::dot(sites.inner[2], v_11));
}

float site_alpha(
    metal::float3 c_30,
    type_7 sites_1
) {
    float v_12 = metal::clamp(metal::dot(sites_1.inner[3], metal::float4(c_30, 1.0)), 0.0, 1.0);
    if (v_12 <= 0.0031308) {
        return 12.92 * v_12;
    }
    return metal::min((1.055 * metal::pow(v_12, 0.41666666)) - 0.055, 1.0);
}

float soft_clip1_(
    float x_8,
    float ceiling
) {
    return metal::clamp(x_8, 0.0, ceiling);
}

bool display_fits(
    metal::float3 d_3,
    float ceiling_1
) {
    bool local_13 = {};
    if (metal::all(d_3 >= metal::float3(-0.0001))) {
        local_13 = metal::all(d_3 <= metal::float3(ceiling_1 + 0.0001));
    } else {
        local_13 = false;
    }
    bool _e14 = local_13;
    return _e14;
}

metal::float3 display_at(
    metal::float3 jmh_1,
    metal::float3x3 work_to_disp
) {
    metal::float3 _e2 = jmh_to_rec2020_(jmh_1);
    return work_to_disp * _e2;
}

metal::float3 gamut_map_jmh(
    metal::float3 c_31,
    metal::float3x3 work_to_disp_1,
    float amount_5,
    float ceiling_2
) {
    float hi = {};
    int i_6 = 0;
    float lo = 0.0;
    int i_7 = 0;
    float r2_ = {};
    metal::float3 _e4 = rec2020_to_jmh(c_31);
    if (_e4.y <= 0.0001) {
        return work_to_disp_1 * c_31;
    }
    metal::float3 _e13 = display_at(metal::float3(_e4.x, 0.0, _e4.z), work_to_disp_1);
    bool _e14 = display_fits(_e13, ceiling_2);
    if (!(_e14)) {
        return _e13;
    }
    hi = metal::max(_e4.y * 2.0, 1.0);
    bool loop_init_5 = true;
    while(true) {
        if (!loop_init_5) {
            int _e38 = i_6;
            i_6 = as_type<int>(as_type<uint>(_e38) + as_type<uint>(1));
        }
        loop_init_5 = false;
        int _e24 = i_6;
        if (_e24 < 6) {
        } else {
            break;
        }
        {
            float _e28 = hi;
            metal::float3 _e31 = display_at(metal::float3(_e4.x, _e28, _e4.z), work_to_disp_1);
            bool _e32 = display_fits(_e31, ceiling_2);
            if (!(_e32)) {
                break;
            }
            float _e34 = hi;
            hi = _e34 * 2.0;
        }
    }
    bool loop_init_6 = true;
    while(true) {
        if (!loop_init_6) {
            int _e58 = i_7;
            i_7 = as_type<int>(as_type<uint>(_e58) + as_type<uint>(1));
        }
        loop_init_6 = false;
        int _e44 = i_7;
        if (_e44 < 14) {
        } else {
            break;
        }
        {
            float _e47 = lo;
            float _e48 = hi;
            float mid = 0.5 * (_e47 + _e48);
            metal::float3 _e55 = display_at(metal::float3(_e4.x, mid, _e4.z), work_to_disp_1);
            bool _e56 = display_fits(_e55, ceiling_2);
            if (_e56) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
    }
    float _e60 = lo;
    float edge = metal::max(_e60, 0.000001);
    float r = _e4.y / edge;
    float k_3 = 1.0 - (0.25 * metal::min(amount_5, 1.0));
    r2_ = r;
    if (r > k_3) {
        r2_ = k_3 + ((1.0 - k_3) * metal::tanh(metal::min((r - k_3) / (1.0 - k_3), 10.0)));
    }
    float _e85 = r2_;
    metal::float3 _e89 = display_at(metal::float3(_e4.x, _e85 * edge, _e4.z), work_to_disp_1);
    return _e89;
}

metal::float3 output_to(
    metal::float3 c_32,
    metal::float3x3 work_to_disp_2,
    bool display_referred,
    float gamut,
    float ceiling_3
) {
    metal::float3 d_4 = {};
    d_4 = work_to_disp_2 * c_32;
    if (display_referred) {
        metal::float3 _e7 = d_4;
        return metal::clamp(_e7, metal::float3(0.0), metal::float3(ceiling_3));
    }
    if (gamut > 0.0) {
        metal::float3 _e14 = gamut_map_jmh(c_32, work_to_disp_2, gamut, ceiling_3);
        d_4 = _e14;
    }
    float _e16 = d_4.x;
    float _e17 = soft_clip1_(_e16, ceiling_3);
    float _e19 = d_4.y;
    float _e20 = soft_clip1_(_e19, ceiling_3);
    float _e22 = d_4.z;
    float _e23 = soft_clip1_(_e22, ceiling_3);
    return metal::float3(_e17, _e20, _e23);
}

metal::float3 output_transform(
    metal::float3 c_33,
    metal::float3x3 work_to_disp_3,
    bool display_referred_1,
    float gamut_1,
    float h_17
) {
    if (h_17 <= 1.0) {
        metal::float3 _e8 = output_to(c_33, work_to_disp_3, display_referred_1, gamut_1, 1.0);
        return _e8;
    }
    metal::float3 _e9 = output_to(c_33, work_to_disp_3, display_referred_1, gamut_1, h_17);
    return _e9;
}

metal::float4 map_texel(
    int layer_1,
    metal::float2 at,
    metal::float2 frame,
    metal::texture2d_array<float, metal::access::sample> maps
) {
    float k_4 = metal::max(metal::ceil(metal::max(frame.x, frame.y) / 1024.0), 1.0);
    metal::int2 size_2 = static_cast<metal::int2>(metal::uint2(maps.get_width(), maps.get_height()));
    metal::float2 f_5 = (at / metal::float2(k_4)) - metal::float2(0.5);
    metal::int2 base = naga_f2i32(metal::floor(f_5));
    metal::float2 t_12 = f_5 - metal::floor(f_5);
    metal::int2 last_4 = as_type<metal::int2>(as_type<metal::uint2>(size_2) - as_type<metal::uint2>(metal::int2(1)));
    uint clamped_lod_e31 = metal::min(uint(0), maps.get_num_mip_levels() - 1);
    metal::float4 c00_2 = maps.read(metal::min(metal::uint2(metal::clamp(base, metal::int2(0), last_4)), metal::uint2(maps.get_width(clamped_lod_e31), maps.get_height(clamped_lod_e31)) - 1), metal::min(uint(layer_1), maps.get_array_size() - 1), clamped_lod_e31);
    uint clamped_lod_e41 = metal::min(uint(0), maps.get_num_mip_levels() - 1);
    metal::float4 c10_2 = maps.read(metal::min(metal::uint2(metal::clamp(as_type<metal::int2>(as_type<metal::uint2>(base) + as_type<metal::uint2>(metal::int2(1, 0))), metal::int2(0), last_4)), metal::uint2(maps.get_width(clamped_lod_e41), maps.get_height(clamped_lod_e41)) - 1), metal::min(uint(layer_1), maps.get_array_size() - 1), clamped_lod_e41);
    uint clamped_lod_e51 = metal::min(uint(0), maps.get_num_mip_levels() - 1);
    metal::float4 c01_2 = maps.read(metal::min(metal::uint2(metal::clamp(as_type<metal::int2>(as_type<metal::uint2>(base) + as_type<metal::uint2>(metal::int2(0, 1))), metal::int2(0), last_4)), metal::uint2(maps.get_width(clamped_lod_e51), maps.get_height(clamped_lod_e51)) - 1), metal::min(uint(layer_1), maps.get_array_size() - 1), clamped_lod_e51);
    uint clamped_lod_e61 = metal::min(uint(0), maps.get_num_mip_levels() - 1);
    metal::float4 c11_2 = maps.read(metal::min(metal::uint2(metal::clamp(as_type<metal::int2>(as_type<metal::uint2>(base) + as_type<metal::uint2>(metal::int2(1, 1))), metal::int2(0), last_4)), metal::uint2(maps.get_width(clamped_lod_e61), maps.get_height(clamped_lod_e61)) - 1), metal::min(uint(layer_1), maps.get_array_size() - 1), clamped_lod_e61);
    return metal::mix(metal::mix(c00_2, c10_2, t_12.x), metal::mix(c01_2, c11_2, t_12.x), t_12.y);
}

type_8 mask_weights(
    metal::float2 pixel,
    metal::texture2d<float, metal::access::sample> source_tex,
    constant MaskParams& M,
    metal::sampler mask_sampler,
    metal::texture2d<float, metal::access::sample> mask0_,
    metal::texture2d<float, metal::access::sample> mask1_,
    metal::texture2d<float, metal::access::sample> mask2_,
    metal::texture2d<float, metal::access::sample> mask3_,
    metal::texture2d<float, metal::access::sample> mask4_,
    metal::texture2d<float, metal::access::sample> mask5_,
    metal::texture2d<float, metal::access::sample> mask6_,
    metal::texture2d<float, metal::access::sample> mask7_
) {
    type_8 w_1 = type_8 {{0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0}};
    uint _e13 = M.count;
    if (_e13 == 0u) {
        type_8 _e16 = w_1;
        return _e16;
    }
    metal::float4 _e22 = M.frame;
    float _e27 = M.frame.z;
    metal::float2 size_3 = (_e27 > 0.0) ? _e22.zw : static_cast<metal::float2>(metal::uint2(source_tex.get_width(), source_tex.get_height()));
    metal::float4 _e33 = M.frame;
    metal::float2 uv = (pixel + _e33.xy) / size_3;
    metal::float4 _e41 = mask0_.sample(mask_sampler, uv, metal::level(0.0));
    w_1.inner[0] = _e41.x;
    metal::float4 _e47 = mask1_.sample(mask_sampler, uv, metal::level(0.0));
    w_1.inner[1] = _e47.x;
    metal::float4 _e53 = mask2_.sample(mask_sampler, uv, metal::level(0.0));
    w_1.inner[2] = _e53.x;
    metal::float4 _e59 = mask3_.sample(mask_sampler, uv, metal::level(0.0));
    w_1.inner[3] = _e59.x;
    metal::float4 _e65 = mask4_.sample(mask_sampler, uv, metal::level(0.0));
    w_1.inner[4] = _e65.x;
    metal::float4 _e71 = mask5_.sample(mask_sampler, uv, metal::level(0.0));
    w_1.inner[5] = _e71.x;
    metal::float4 _e77 = mask6_.sample(mask_sampler, uv, metal::level(0.0));
    w_1.inner[6] = _e77.x;
    metal::float4 _e83 = mask7_.sample(mask_sampler, uv, metal::level(0.0));
    w_1.inner[7] = _e83.x;
    type_8 _e85 = w_1;
    return _e85;
}

metal::float4 develop_1(
    metal::int2 pixel_1,
    constant DevelopParams& P,
    metal::texture2d<float, metal::access::sample> source_tex,
    metal::texture1d<float, metal::access::sample> tone_lut,
    metal::texture3d<float, metal::access::sample> mono_lut,
    metal::texture2d_array<float, metal::access::sample> maps,
    metal::texture2d<float, metal::access::sample> density_map,
    metal::texture3d<float, metal::access::sample> slide_exposures,
    metal::texture3d<float, metal::access::sample> slide_responses,
    constant MaskParams& M,
    metal::sampler mask_sampler,
    metal::texture2d<float, metal::access::sample> mask0_,
    metal::texture2d<float, metal::access::sample> mask1_,
    metal::texture2d<float, metal::access::sample> mask2_,
    metal::texture2d<float, metal::access::sample> mask3_,
    metal::texture2d<float, metal::access::sample> mask4_,
    metal::texture2d<float, metal::access::sample> mask5_,
    metal::texture2d<float, metal::access::sample> mask6_,
    metal::texture2d<float, metal::access::sample> mask7_,
    metal::texture2d<float, metal::access::sample> layer_curves_tex
) {
    float hdr = 1.0;
    MaskMix local_14 = {};
    uint i_8 = 0u;
    metal::float3 c_34 = {};
    float detail_1 = 0.0;
    bool local_15 = {};
    bool local_16 = {};
    float alpha = 1.0;
    float around = 0.0;
    float adjacency_1 = 0.0;
    bool local_17 = {};
    bool local_18 = {};
    bool local_19 = {};
    bool local_20 = {};
    bool local_21 = {};
    float e_6 = {};
    metal::float3 ef = metal::float3(0.0);
    bool local_22 = {};
    uint clamped_lod_e3 = metal::min(uint(0), source_tex.get_num_mip_levels() - 1);
    metal::float4 _e3 = source_tex.read(metal::min(metal::uint2(pixel_1), metal::uint2(source_tex.get_width(clamped_lod_e3), source_tex.get_height(clamped_lod_e3)) - 1), clamped_lod_e3);
    metal::float4 _e6 = P.negative;
    metal::float4 _e7 = negative_invert(_e3, _e6);
    float _e10 = P.display_referred;
    bool developed_2 = _e10 > 0.5;
    metal::float4 _e17 = P.tone;
    type_5 _e20 = P.mixer;
    float _e23 = P.saturation;
    MaskMix _e24 = mask_start(_e17, _e20, _e23);
    local_14 = _e24;
    type_8 _e30 = mask_weights(static_cast<metal::float2>(pixel_1) + metal::float2(0.5), source_tex, M, mask_sampler, mask0_, mask1_, mask2_, mask3_, mask4_, mask5_, mask6_, mask7_);
    bool loop_init_7 = true;
    while(true) {
        if (!loop_init_7) {
            uint _e52 = i_8;
            i_8 = _e52 + 1u;
        }
        loop_init_7 = false;
        uint _e33 = i_8;
        uint _e36 = M.count;
        if (_e33 < metal::min(_e36, 8u)) {
        } else {
            break;
        }
        {
            uint _e42 = i_8;
            MaskLayer _e44 = M.layers.inner[metal::min(unsigned(_e42), 7u)];
            uint _e45 = i_8;
            uint _e46 = i_8;
            metal::float4 _e50 = P.tone;
            mask_add(local_14, _e44, _e45, _e30.inner[metal::min(unsigned(_e46), 7u)], _e50);
        }
    }
    metal::float3 _e57 = P.wb_mul;
    metal::float3 _e59 = local_14.gain;
    metal::float3 _e61 = white_balance(_e7.xyz, _e57 * _e59);
    c_34 = _e61;
    metal::float3 _e63 = c_34;
    float _e66 = P.exposure;
    float _e68 = local_14.ev;
    metal::float3 _e71 = exposure(_e63, _e66 * metal::exp2(_e68));
    c_34 = _e71;
    metal::float3x3 _e74 = P.cam_to_work;
    metal::float3 _e75 = c_34;
    c_34 = _e74 * _e75;
    metal::float4 _e82 = M.frame;
    float _e87 = M.frame.z;
    metal::float2 frame_1 = (_e87 > 0.0) ? _e82.zw : static_cast<metal::float2>(metal::uint2(source_tex.get_width(), source_tex.get_height()));
    metal::float4 _e93 = M.frame;
    metal::int2 at_1 = as_type<metal::int2>(as_type<metal::uint2>(pixel_1) + as_type<metal::uint2>(naga_f2i32(_e93.xy)));
    float _e102 = P.local.z;
    if (_e102 > 0.5) {
        local_15 = metal::uint2(maps.get_width(), maps.get_height()).x > 1u;
    } else {
        local_15 = false;
    }
    bool _e113 = local_15;
    if (_e113) {
        metal::float4 _e119 = map_texel(0, static_cast<metal::float2>(at_1) + metal::float2(0.5), frame_1, maps);
        metal::float4 _e125 = map_texel(3, static_cast<metal::float2>(at_1) + metal::float2(0.5), frame_1, maps);
        metal::float4 _e128 = P.tone;
        metal::float2 range_2 = developed_2 ? CLARITY_DEVELOPED_RANGE : _e128.xy;
        metal::float3 _e132 = c_34;
        metal::float4 _e136 = P.local;
        metal::float3 _e137 = local_contrast(_e132, _e7.xyz, _e119, _e125, _e136, range_2);
        c_34 = _e137;
        float _e139 = local_detail(_e7.xyz, _e119);
        detail_1 = _e139;
    }
    float _e143 = P.local.w;
    if (_e143 != 0.0) {
        local_16 = metal::uint2(maps.get_width(), maps.get_height()).x > 1u;
    } else {
        local_16 = false;
    }
    bool _e154 = local_16;
    if (_e154) {
        metal::float4 _e160 = map_texel(1, static_cast<metal::float2>(at_1) + metal::float2(0.5), frame_1, maps);
        metal::float2 ab = _e160.xy;
        float _e165 = guided_guide(_e7.xyz, 1u);
        float t_13 = metal::clamp((ab.x * _e165) + ab.y, 0.0, 1.0);
        uint clamped_lod_e177 = metal::min(uint(0), maps.get_num_mip_levels() - 1);
        metal::float4 _e177 = maps.read(metal::min(metal::uint2(metal::int2(0)), metal::uint2(maps.get_width(clamped_lod_e177), maps.get_height(clamped_lod_e177)) - 1), metal::min(uint(2), maps.get_array_size() - 1), clamped_lod_e177);
        float _e181 = P.exposure;
        float _e184 = local_14.ev;
        metal::float3 air_2 = (_e177.xyz * _e181) * metal::exp2(_e184);
        metal::float3 _e187 = c_34;
        float _e191 = P.local.w;
        metal::float3 _e192 = haze_apply(_e187, air_2, t_13, _e191);
        c_34 = _e192;
    }
    float _e199 = P.sites.inner[4].x;
    if (_e199 > 0.5) {
        metal::float3 _e202 = c_34;
        type_7 _e205 = P.sites;
        float _e206 = site_alpha(_e202, _e205);
        alpha = _e206;
        metal::float3 _e207 = c_34;
        type_7 _e210 = P.sites;
        metal::float3 _e211 = site_channels(_e207, _e210);
        c_34 = _e211;
    }
    metal::float3 _e212 = c_34;
    metal::float4 _e215 = P.light;
    float _e216 = detail_1;
    metal::float3 _e217 = light_apply(_e212, _e215, _e216);
    c_34 = _e217;
    float _e221 = P.mono.x;
    if (_e221 > 0.5) {
        metal::float3 _e224 = c_34;
        float _e229 = P.mono.y;
        float _e230 = mono_exposure(_e224, mono_lut, _e229);
        float _e234 = P.mono.z;
        if (_e234 > 0.5) {
            return metal::float4(metal::float3(metal::log2(metal::max(_e230, 0.000001) / 0.18)), 1.0);
        }
        metal::float2 map = static_cast<metal::float2>(metal::uint2(density_map.get_width(), density_map.get_height()));
        float _e255 = P.developer.x;
        if (_e255 != 0.0) {
            local_17 = map.x > 1.0;
        } else {
            local_17 = false;
        }
        bool _e264 = local_17;
        if (_e264) {
            float k_5 = metal::max(metal::ceil(metal::max(frame_1.x, frame_1.y) / 1024.0), 1.0);
            metal::float4 _e283 = density_map.sample(mask_sampler, ((static_cast<metal::float2>(at_1) + metal::float2(0.5)) / metal::float2(k_5)) / map, metal::level(0.0));
            around = _e283.x;
            float _e288 = P.developer.x;
            adjacency_1 = _e288;
        }
        float _e289 = around;
        float _e290 = adjacency_1;
        metal::float4 _e293 = P.developer;
        float _e294 = developer_apply(_e230, _e289, _e290, _e293);
        c_34 = metal::float3(_e294);
    }
    if (!(developed_2)) {
        float _e302 = P.mono.x;
        local_18 = _e302 < 0.5;
    } else {
        local_18 = false;
    }
    bool _e306 = local_18;
    if (_e306) {
        float _e312 = P.pipeline.y;
        if (!((_e312 > 0.5))) {
            float _e321 = P.pipeline.z;
            local_20 = _e321 != 0.0;
        } else {
            local_20 = true;
        }
        bool _e325 = local_20;
        local_19 = _e325;
    } else {
        local_19 = false;
    }
    bool _e327 = local_19;
    if (_e327) {
        metal::float3 _e328 = c_34;
        type_5 _e330 = local_14.mixer;
        float _e334 = P.pipeline.y;
        float _e340 = P.pipeline.z;
        metal::float3 _e341 = scene_look(_e328, _e330, _e334 > 0.5, _e340);
        c_34 = _e341;
    }
    float _e345 = P.mono.x;
    if (_e345 < 0.5) {
        float _e353 = P.film.z;
        local_21 = _e353 > 0.0;
    } else {
        local_21 = false;
    }
    bool _e357 = local_21;
    if (_e357) {
        float _e361 = P.mono.z;
        if (_e361 > 0.5) {
            float _e365 = c_34.x;
            return metal::float4(metal::float3(metal::max(_e365, 0.0)), 1.0);
        }
        metal::float2 map_1 = static_cast<metal::float2>(metal::uint2(density_map.get_width(), density_map.get_height()));
        if (map_1.x > 1.0) {
            float k_6 = metal::max(metal::ceil(metal::max(frame_1.x, frame_1.y) / 1024.0), 1.0);
            metal::float3 _e385 = c_34;
            metal::float4 _e396 = density_map.sample(mask_sampler, ((static_cast<metal::float2>(at_1) + metal::float2(0.5)) / metal::float2(k_6)) / map_1, metal::level(0.0));
            float _e401 = P.film.z;
            metal::float3 _e402 = film_halation(_e385, _e396.x, _e401);
            c_34 = _e402;
        }
    }
    float _e406 = P.grain.x;
    if (_e406 > 0.0) {
        float _e412 = P.grain.y;
        float size_4 = _e412 * metal::max(frame_1.x, frame_1.y);
        float _e420 = P.grain.w;
        if (_e420 > 0.5) {
            float _e424 = grain_noise_layer(at_1, size_4, 1u);
            float _e426 = grain_noise_layer(at_1, size_4, 2u);
            float _e428 = grain_noise_layer(at_1, size_4, 3u);
            metal::float3 n_5 = metal::float3(_e424, _e426, _e428);
            metal::float3 _e430 = c_34;
            float _e434 = P.grain.x;
            float _e438 = P.grain.z;
            metal::float4 _e441 = P.tone;
            metal::float3 _e442 = grain_apply_layers(_e430, n_5, _e434, _e438, _e441);
            c_34 = _e442;
        } else {
            metal::float3 _e443 = c_34;
            float _e444 = grain_noise(at_1, size_4);
            float _e448 = P.grain.x;
            float _e452 = P.grain.z;
            metal::float4 _e455 = P.tone;
            metal::float3 _e456 = grain_apply(_e443, _e444, _e448, _e452, _e455, developed_2);
            c_34 = _e456;
        }
    }
    float _e460 = P.stock.x;
    if (_e460 > 0.5) {
        float _e464 = c_34.x;
        metal::float4 _e467 = P.stock;
        metal::float4 _e470 = P.shoulder;
        float _e471 = stock_print(_e464, _e467, _e470);
        c_34 = metal::float3(_e471);
    }
    metal::float3 scene = c_34;
    float _e478 = P.film.x;
    bool film = _e478 > 0.0;
    if (developed_2) {
        metal::float3 _e484 = c_34;
        metal::float4 _e486 = local_14.tone;
        float _e487 = hdr;
        float _e488 = tone_display_curve_in(_e484, _e486, _e487);
        e_6 = _e488;
    } else {
        metal::float3 _e489 = c_34;
        metal::float3 _e490 = gamut_compress(_e489);
        c_34 = _e490;
        metal::float3 _e491 = c_34;
        metal::float4 _e493 = local_14.tone;
        float _e494 = hdr;
        float _e495 = tone_map_curve_in(_e491, _e493, _e494);
        e_6 = _e495;
        if (film) {
            metal::float3 _e496 = c_34;
            metal::float4 _e498 = local_14.tone;
            float _e502 = P.film.y;
            float _e503 = hdr;
            metal::float3 _e504 = film_curve_in(_e496, _e498, _e502, _e503);
            ef = _e504;
        }
    }
    float _e506 = e_6;
    float _e507 = hdr;
    float _e508 = user_curve(tone_lut, _e506, _e507);
    type_8 _e511 = local_14.curves;
    uint _e514 = M.count;
    float _e515 = layer_curves(_e508, layer_curves_tex, _e511, _e514);
    e_6 = _e515;
    metal::float3 before_tone = c_34;
    metal::float3 _e517 = c_34;
    float _e518 = e_6;
    float _e519 = hdr;
    metal::float3 _e520 = tone_apply(_e517, _e518, developed_2, _e519);
    c_34 = _e520;
    float _e524 = P.tone_mix.x;
    if (_e524 > 0.0) {
        metal::float4 _e528 = local_14.tone;
        float _e529 = hdr;
        metal::float3 _e530 = tone_channels_in(before_tone, _e528, _e529);
        float _e533 = hdr;
        float _e534 = user_curve(tone_lut, _e530.x, _e533);
        type_8 _e537 = local_14.curves;
        uint _e540 = M.count;
        float _e541 = layer_curves(_e534, layer_curves_tex, _e537, _e540);
        float _e542 = hdr;
        float _e543 = tone_decode(_e541, _e542);
        float _e546 = hdr;
        float _e547 = user_curve(tone_lut, _e530.y, _e546);
        type_8 _e550 = local_14.curves;
        uint _e553 = M.count;
        float _e554 = layer_curves(_e547, layer_curves_tex, _e550, _e553);
        float _e555 = hdr;
        float _e556 = tone_decode(_e554, _e555);
        float _e559 = hdr;
        float _e560 = user_curve(tone_lut, _e530.z, _e559);
        type_8 _e563 = local_14.curves;
        uint _e566 = M.count;
        float _e567 = layer_curves(_e560, layer_curves_tex, _e563, _e566);
        float _e568 = hdr;
        float _e569 = tone_decode(_e567, _e568);
        metal::float3 o_2 = metal::float3(_e543, _e556, _e569);
        metal::float3 _e571 = c_34;
        metal::float3 _e572 = hue_hold(before_tone, o_2);
        float _e576 = P.tone_mix.x;
        c_34 = metal::mix(_e571, _e572, _e576);
    }
    metal::float3 _e578 = c_34;
    float _e582 = P.tone_mix.y;
    metal::float3 _e583 = tone_to_white(_e578, _e582);
    c_34 = _e583;
    if (film) {
        float _e586 = ef.x;
        float _e587 = hdr;
        float _e588 = user_curve(tone_lut, _e586, _e587);
        type_8 _e591 = local_14.curves;
        uint _e594 = M.count;
        float _e595 = layer_curves(_e588, layer_curves_tex, _e591, _e594);
        float _e598 = ef.y;
        float _e599 = hdr;
        float _e600 = user_curve(tone_lut, _e598, _e599);
        type_8 _e603 = local_14.curves;
        uint _e606 = M.count;
        float _e607 = layer_curves(_e600, layer_curves_tex, _e603, _e606);
        float _e610 = ef.z;
        float _e611 = hdr;
        float _e612 = user_curve(tone_lut, _e610, _e611);
        type_8 _e615 = local_14.curves;
        uint _e618 = M.count;
        float _e619 = layer_curves(_e612, layer_curves_tex, _e615, _e618);
        metal::float3 user = metal::float3(_e595, _e607, _e619);
        metal::float3 _e621 = c_34;
        float _e623 = hdr;
        float _e624 = tone_decode(user.x, _e623);
        float _e626 = hdr;
        float _e627 = tone_decode(user.y, _e626);
        float _e629 = hdr;
        float _e630 = tone_decode(user.z, _e629);
        float _e635 = P.film.x;
        c_34 = metal::mix(_e621, metal::float3(_e624, _e627, _e630), _e635);
    }
    float _e640 = P.slide.x;
    if (_e640 > 0.0) {
        metal::float4 _e647 = P.slide;
        metal::float4 _e650 = P.slide_log_h;
        metal::float3 _e651 = slide_colour(scene, slide_exposures, slide_responses, _e647, _e650);
        metal::float4 _e655 = P.slide_tone;
        float _e656 = hdr;
        float _e657 = tone_display_curve_in(_e651, _e655, _e656);
        float _e658 = hdr;
        float _e659 = user_curve(tone_lut, _e657, _e658);
        type_8 _e662 = local_14.curves;
        uint _e665 = M.count;
        float _e666 = layer_curves(_e659, layer_curves_tex, _e662, _e665);
        metal::float3 _e667 = c_34;
        float _e669 = hdr;
        metal::float3 _e670 = tone_apply(_e651, _e666, true, _e669);
        float _e674 = P.slide.x;
        c_34 = metal::mix(_e667, _e670, _e674);
    }
    metal::float3 _e676 = c_34;
    float _e678 = local_14.contrast;
    float _e679 = hdr;
    metal::float3 _e680 = mask_contrast(_e676, _e678, _e679);
    float _e682 = local_14.saturation;
    metal::float3 _e683 = mask_saturation(_e680, _e682);
    c_34 = _e683;
    float _e687 = P.pipeline.y;
    if (_e687 < 0.5) {
        metal::float3 _e690 = c_34;
        type_5 _e692 = local_14.mixer;
        metal::float3 _e693 = color_mixer(_e690, _e692);
        c_34 = _e693;
    }
    if (developed_2) {
        float _e699 = P.pipeline.z;
        local_22 = _e699 != 0.0;
    } else {
        local_22 = false;
    }
    bool _e703 = local_22;
    if (_e703) {
        metal::float3 _e704 = c_34;
        type_5 _e706 = local_14.mixer;
        float _e711 = P.pipeline.z;
        metal::float3 _e712 = scene_look(_e704, _e706, false, _e711);
        c_34 = _e712;
    }
    float _e716 = P.grade_split.x;
    if (_e716 > 0.5) {
        metal::float3 _e719 = c_34;
        type_6 _e722 = P.grade;
        metal::float4 _e725 = P.grade_split;
        metal::float3 _e726 = color_grade(_e719, _e722, _e725);
        c_34 = _e726;
    }
    metal::float3 _e727 = c_34;
    type_5 _e729 = local_14.pull;
    uint _e732 = M.count;
    metal::float3 _e733 = mask_uniformity(_e727, _e729, _e732);
    c_34 = _e733;
    float _e737 = P.process.x;
    if (_e737 > 0.5) {
        metal::float3 _e740 = c_34;
        metal::float4 _e743 = P.process;
        metal::float4 _e746 = P.process_dark;
        metal::float4 _e749 = P.process_light;
        metal::float3 _e750 = process_tones(_e740, _e743, _e746, _e749);
        c_34 = _e750;
    }
    metal::float3 _e751 = c_34;
    metal::float3x3 _e754 = P.work_to_disp;
    float _e758 = P.pipeline.x;
    float _e759 = hdr;
    metal::float3 _e760 = output_transform(_e751, _e754, developed_2, _e758, _e759);
    c_34 = _e760;
    metal::float3 _e761 = c_34;
    float _e762 = alpha;
    return metal::float4(_e761, _e762);
}

struct developInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void develop(
  metal::uint3 id [[thread_position_in_grid]]
, constant DevelopParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> source_tex [[texture(0)]]
, metal::texture1d<float, metal::access::sample> tone_lut [[texture(1)]]
, metal::texture3d<float, metal::access::sample> mono_lut [[texture(2)]]
, metal::texture2d_array<float, metal::access::sample> maps [[texture(3)]]
, metal::texture2d<float, metal::access::sample> density_map [[texture(4)]]
, metal::texture3d<float, metal::access::sample> slide_exposures [[texture(5)]]
, metal::texture3d<float, metal::access::sample> slide_responses [[texture(6)]]
, constant MaskParams& M [[buffer(1)]]
, metal::sampler mask_sampler [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> mask0_ [[texture(7)]]
, metal::texture2d<float, metal::access::sample> mask1_ [[texture(8)]]
, metal::texture2d<float, metal::access::sample> mask2_ [[texture(9)]]
, metal::texture2d<float, metal::access::sample> mask3_ [[texture(10)]]
, metal::texture2d<float, metal::access::sample> mask4_ [[texture(11)]]
, metal::texture2d<float, metal::access::sample> mask5_ [[texture(12)]]
, metal::texture2d<float, metal::access::sample> mask6_ [[texture(13)]]
, metal::texture2d<float, metal::access::sample> mask7_ [[texture(14)]]
, metal::texture2d<float, metal::access::sample> layer_curves_tex [[texture(15)]]
, metal::texture2d<float, metal::access::write> developed_tex [[texture(16)]]
) {
    bool local = {};
    metal::uint2 size_5 = metal::uint2(developed_tex.get_width(), developed_tex.get_height());
    if (!((id.x >= size_5.x))) {
        local = id.y >= size_5.y;
    } else {
        local = true;
    }
    bool _e13 = local;
    if (_e13) {
        return;
    }
    metal::float4 _e19 = develop_1(static_cast<metal::int2>(id.xy), P, source_tex, tone_lut, mono_lut, maps, density_map, slide_exposures, slide_responses, M, mask_sampler, mask0_, mask1_, mask2_, mask3_, mask4_, mask5_, mask6_, mask7_, layer_curves_tex);
    developed_tex.write(_e19, metal::uint2(static_cast<metal::int2>(id.xy)));
    return;
}
