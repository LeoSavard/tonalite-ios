// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! The colour film stock case (colour reversal, "slide"): what the server renders of a colour stock, for the phone's
//! `Develop/Slide.swift` to be held to.
//!
//! A stock reaches the develop pass as two tables. The server's code makes both here, from `tonality_color`:
//! - the model the packer takes (`slide::SlideModel`, what `GET …/stocks/{id}` answers as `slide`) and its profile
//!   (`slide::SlideProfile`, what `…/stocks/{id}/profile` answers): `Slide::model` and `Slide::profile_sized`;
//! - the layers' exposures over the colour cube for an edit's light: `SlideModel::exposure_lut` under
//!   `spectral::light`, as `params::pack_with` calls them.
//!
//! The profile is measured through two licensed standards (ISO 5-3's Status A, ISO 7589's sensitometric daylight)
//! that neither repository carries. Here it is measured through the server's own stand-ins for them
//! (`slide::stand_in_standards`: narrow bands and CIE D55), which are no standard: the vectors test the per-pixel
//! rendering from a model and a profile, which is all the phone does (it is sent both). A model and profile the
//! server sent (`--model`, `--profile`) can be used instead; their vectors are not to be kept in the repository.
//!
//! The per-pixel step is a shader on the server (`shaders/develop/slide.wgsl`, `slide_colour` and `slide_sample`),
//! twenty lines that read the two tables; no Rust function computes it, so it is written out here on the CPU, line
//! for line, in double precision from the tables' single-precision numbers. That colour (linear Rec. 2020 on the
//! display, the light table's white at 1) is what the vectors hold for each sample, light and exposure, with each
//! layer's place in the response table.
//!
//! The stocks: the server's own synthetic colour stock (`crates/color/testdata/synthetic-colour-stock.json`, which
//! describes no product) and two more made of formulas here (`Slide::from_parts`), a slow contrasty one and a fast
//! soft one, so the sensitivities, speeds, curves and dyes differ.
//!
//! With `--gpu` (a build with the `gpu` feature; `dev/reference-vectors` builds it so), each edit is also rendered by
//! the server's own develop pass on this machine's GPU (`tonality_engine::DevelopPass`, wgpu): the edit packed by
//! `params::pack_with` with the model provided, so the packer makes the exposures and the uniform; one pixel a
//! sample, its camera RGB chosen so that the light at the stage is the sample's; every tone at its default and the
//! display Rec. 2020, so what comes out is the slide itself (to half precision: the pass reads and writes RGBA16F).
//! Those colours go in the vectors beside the CPU's (`gpu`), and the Swift test holds the phone to them too: the shader
//! itself, not the harness's copy of it.
//!
//!   tonalite-reference slide [--stock synthetic|fast|slow] [--side <n>] [--model <json> --profile <bin>]
//!                            [--gpu] [--name <name>] <out.json>

use serde_json::{Value, json};
use tonality_color::slide::{Slide, SlideModel, SlideProfile, stand_in_standards};
use tonality_color::spectral::{self, GRID, SAMPLES};
use tonality_color::stock::StockFile;

use crate::common::{colours, hsv_to_rgb, option, short};

pub fn run(args: &[String]) -> Result<(String, Value), String> {
    let side: usize = option(args, "--side")
        .map(|s| s.parse().map_err(|e| format!("--side {s}: {e}")))
        .transpose()?
        .unwrap_or(17);
    let (model, profile, source) = match (option(args, "--model"), option(args, "--profile")) {
        (Some(m), Some(p)) => {
            let text = std::fs::read_to_string(m).map_err(|e| format!("{m}: {e}"))?;
            let v: Value = serde_json::from_str(&text).map_err(|e| format!("{m}: {e}"))?;
            // The stock's route answers the model as its `slide`; the model alone is read too.
            let v = v.get("slide").cloned().unwrap_or(v);
            let model: SlideModel = serde_json::from_value(v).map_err(|e| format!("{m}: {e}"))?;
            let bytes = std::fs::read(p).map_err(|e| format!("{p}: {e}"))?;
            let profile = SlideProfile::parse(&bytes).ok_or(format!("{p}: not a stock profile"))?;
            (model, profile, "server".to_string())
        }
        (None, None) => {
            let stock = option(args, "--stock").unwrap_or("synthetic");
            let (id, name, slide) = synthetic(stock)?;
            let (meter, reference) = stand_in_standards();
            let profile = slide.profile_sized(&meter, &reference, side);
            (slide.model(&id, &name, &profile), profile, stock.to_string())
        }
        _ => return Err("--model and --profile go together".into()),
    };
    if model.side != profile.side {
        return Err(format!("the model's side {} is not its profile's {}", model.side, profile.side));
    }
    let name = option(args, "--name").unwrap_or(&source).to_string();
    let samples = samples();
    let with_gpu = args.iter().any(|a| a == "--gpu");
    // The GPU `gpu` renders on, and how it stores a half float (`common::gpu::describe`), once for the file.
    let made_on = if with_gpu { Some(gpu::describe()?) } else { None };
    let mut out = vec![];
    for (label, light, temperature, ev) in edits() {
        let spd = spectral::light(light, temperature).ok_or(format!("no light {light}"))?;
        let exposures = model.exposure_lut(&spd).ok_or("the model's sensitivities are not whole")?;
        let mut rendered = vec![];
        for s in &samples {
            let scene = s.map(|v| v as f64 * 2f64.powf(ev));
            rendered.push(slide_colour(scene, &exposures, &profile).map(|v| v as f32));
        }
        let mut edit = json!({
            "label": label,
            "light": light,
            "temperature": temperature,
            "ev": ev,
            "colours": colours(&rendered),
        });
        if with_gpu {
            let (seen, rendered) = gpu::render(&model, &profile, light, temperature, ev, &samples)?;
            edit["gpuScene"] = json!(colours(&seen));
            edit["gpu"] = json!(colours(&rendered));
        }
        out.push(edit);
    }
    let mut body = json!({
        "code": [
            "crates/color/src/slide.rs", "crates/color/src/spectral.rs", "crates/color/src/params/pack.rs",
            "shaders/develop/slide.wgsl",
        ],
        "standards": if source == "server" { "the server's own (ISO 5-3 Status A, ISO 7589)" }
            else { "the server's stand-ins (slide::stand_in_standards): no standard" },
        "model": written(&model),
        "profile": base64(&profile.to_bytes()),
        "samples": colours(&samples),
        "edits": out,
    });
    if let Some(made_on) = made_on {
        body.as_object_mut().unwrap().extend(made_on.as_object().cloned().unwrap_or_default());
    }
    Ok((name, body))
}

/// The model as the stock's route answers it, its sensitivities' numbers at their shortest.
fn written(m: &SlideModel) -> Value {
    json!({
        "id": m.id,
        "name": m.name,
        "sensitivity": m.sensitivity.iter()
            .map(|s| s.iter().map(|v| short(*v as f32)).collect::<Vec<_>>())
            .collect::<Vec<_>>(),
        "iso": m.iso,
        "offsets": m.offsets,
        "scale": m.scale,
        "side": m.side,
    })
}

/// A stock of formulas: the server's synthetic file, or one of two made here.
pub(crate) fn synthetic(which: &str) -> Result<(String, String, Slide), String> {
    if which == "synthetic" {
        let path = "../reference-server/crates/color/testdata/synthetic-colour-stock.json";
        let here = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(path);
        let bytes = std::fs::read(&here).map_err(|e| format!("{}: {e}", here.display()))?;
        let file = StockFile::parse(&bytes).map_err(|e| format!("{e:?}"))?;
        let slide = Slide::from_stock(&file).ok_or("the synthetic stock is not colour")?;
        return Ok((file.id.clone(), file.name.clone(), slide));
    }
    // (iso, sensitivity centres nm, width nm, curve width in log H, curve centre, Dmax per layer, dye side absorption)
    let (iso, centres, width, slope, centre, dmax, side): (f64, [f64; 3], f64, f64, f64, [f64; 3], f64) =
        match which {
            "slow" => (50.0, [625.0, 540.0, 455.0], 30.0, 0.18, -1.0, [3.6, 3.7, 3.5], 0.12),
            "fast" => (400.0, [655.0, 550.0, 440.0], 45.0, 0.34, -1.9, [2.9, 3.0, 3.1], 0.25),
            _ => return Err(format!("--stock {which}: synthetic, slow or fast")),
        };
    let nm = |i: usize| 380.0 + 10.0 * i as f64;
    let gauss = |l: f64, c: f64, w: f64| (-((l - c) / w).powi(2)).exp();
    let sensitivity: [[f64; SAMPLES]; 3] = std::array::from_fn(|k| {
        std::array::from_fn(|i| {
            let log = 2.0 * gauss(nm(i), centres[k], width) - 1.0;
            if log <= -0.95 { 0.0 } else { 10f64.powf(log) }
        })
    });
    // Each curve falls from Dmax to 0.12 across its centre in log H, sampled every 0.05 from −3.5 to 1.0.
    let curves: [Vec<(f64, f64)>; 3] = std::array::from_fn(|k| {
        (0..=90)
            .map(|j| {
                let h = -3.5 + 0.05 * j as f64;
                let shift = [0.0, 0.04, -0.03][k];
                (h, 0.12 + (dmax[k] - 0.12) / (1.0 + ((h - centre - shift) / slope).exp()))
            })
            .collect()
    });
    // Cyan, magenta, yellow: a main band, a side band and a base.
    let dye_bands = [(650.0, 60.0, 450.0), (550.0, 45.0, 430.0), (445.0, 40.0, 520.0)];
    let dyes: [[f64; SAMPLES]; 3] = std::array::from_fn(|k| {
        let (c, w, s) = dye_bands[k];
        std::array::from_fn(|i| 0.02 + gauss(nm(i), c, w) + side * gauss(nm(i), s, 50.0))
    });
    Ok((
        format!("tonalite-synthetic-{which}"),
        format!("Synthetic {which} colour test stock (not a product)"),
        Slide::from_parts(curves, sensitivity, dyes, iso),
    ))
}

/// Scene colours (linear Rec. 2020, white-balanced, middle grey 0.18): black and a grey ramp from twelve stops
/// under grey to six over; a hue wheel at several saturations and levels; colours with a negative channel, which the
/// shader clamps to zero first. The shader has no step to avoid: every branch it takes meets the next continuously.
fn samples() -> Vec<[f32; 3]> {
    let mut out = vec![[0.0; 3]];
    for k in -24..=12 {
        let v = 0.18 * 2f64.powf(k as f64 / 2.0);
        out.push([v as f32; 3]);
    }
    for h in 0..12 {
        for s in [0.25, 0.5, 0.75, 0.95, 1.0] {
            for v in [0.03, 0.18, 0.6, 1.5] {
                out.push(hsv_to_rgb(h as f64 / 2.0 + 0.05, s, v).map(|x| x as f32));
            }
        }
    }
    for c in [
        [0.3, -0.02, 0.1], [-0.05, 0.2, 0.4], [0.5, 0.3, -0.1], [-0.01, -0.01, 0.2], [2.0, -0.3, 0.05],
        [-0.2, -0.3, -0.1],
    ] {
        out.push(c);
    }
    out
}

/// The edits: a name, the light (`spectral::light`'s id), the white balance's temperature (read for
/// `white-balance`) and the exposure in stops, which scales the scene's light.
fn edits() -> Vec<(&'static str, &'static str, f64, f64)> {
    vec![
        ("daylight", "daylight", 6504.0, 0.0),
        ("daylight-2ev", "daylight", 6504.0, -2.0),
        ("daylight+2ev", "daylight", 6504.0, 2.0),
        ("tungsten", "tungsten", 6504.0, 0.0),
        ("white-balance-3200", "white-balance", 3200.0, 0.0),
        ("white-balance-7500+1ev", "white-balance", 7500.0, 1.0),
    ]
}

/// `slide_sample` (shaders/develop/slide.wgsl): the trilinear blend of a table of `side`³ entries of four floats at
/// `p`, in lattice units, written out on the CPU.
fn sample(table: &[f32], side: usize, p: [f64; 3]) -> [f64; 3] {
    let last = side - 1;
    let q = p.map(|v| v.clamp(0.0, last as f64));
    let i0 = q.map(|v| (v.floor() as usize).min(last));
    let i1 = i0.map(|i| (i + 1).min(last));
    let f: [f64; 3] = std::array::from_fn(|k| q[k] - q[k].floor());
    let at = |x: usize, y: usize, z: usize| -> [f64; 3] {
        let e = (x + y * side + z * side * side) * 4;
        [table[e] as f64, table[e + 1] as f64, table[e + 2] as f64]
    };
    let mix = |a: [f64; 3], b: [f64; 3], t: f64| -> [f64; 3] { std::array::from_fn(|k| a[k] + (b[k] - a[k]) * t) };
    let c00 = mix(at(i0[0], i0[1], i0[2]), at(i1[0], i0[1], i0[2]), f[0]);
    let c10 = mix(at(i0[0], i1[1], i0[2]), at(i1[0], i1[1], i0[2]), f[0]);
    let c01 = mix(at(i0[0], i0[1], i1[2]), at(i1[0], i0[1], i1[2]), f[0]);
    let c11 = mix(at(i0[0], i1[1], i1[2]), at(i1[0], i1[1], i1[2]), f[0]);
    mix(mix(c00, c10, f[1]), mix(c01, c11, f[1]), f[2])
}

/// `slide_colour` (shaders/develop/slide.wgsl), written out on the CPU: the slide's colour for scene light `c`.
fn slide_colour(c: [f64; 3], exposures: &[f32], profile: &SlideProfile) -> [f64; 3] {
    const SLIDE_LOG10: f64 = 0.30102999566398;
    let rgb = c.map(|v| v.max(0.0));
    let m = rgb[0].max(rgb[1]).max(rgb[2]);
    let mut q = [0.0; 3];
    if m > 1e-10 {
        let p = rgb.map(|v| (v / m).clamp(0.0, 1.0) * (GRID as f64 - 1.0));
        q = sample(exposures, GRID, p).map(|v| v * m);
    }
    let t: [f64; 3] = std::array::from_fn(|k| {
        profile.offsets[k] as f64 + q[k].max(1e-30).log2() * SLIDE_LOG10 * profile.scale as f64
    });
    let side = profile.side as usize;
    let l = sample(&profile.response, side, t.map(|v| v * (side as f64 - 1.0)));
    l.map(f64::exp2)
}

/// Bytes as base64 (RFC 4648, with padding): the profile as its route answers it, in the vectors.
fn base64(bytes: &[u8]) -> String {
    const A: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
        let n = (b[0] as u32) << 16 | (b[1] as u32) << 8 | b[2] as u32;
        for k in 0..4 {
            if k <= chunk.len() {
                out.push(A[(n >> (18 - 6 * k) & 63) as usize] as char);
            } else {
                out.push('=');
            }
        }
    }
    out
}

#[cfg(not(feature = "gpu"))]
mod gpu {
    pub fn describe() -> Result<serde_json::Value, String> {
        Err("--gpu needs the harness built with its `gpu` feature".into())
    }

    pub fn render(
        _: &super::SlideModel, _: &super::SlideProfile, _: &str, _: f64, _: f64, _: &[[f32; 3]],
    ) -> Result<(Vec<[f32; 3]>, Vec<[f32; 3]>), String> {
        Err("--gpu needs the harness built with its `gpu` feature".into())
    }
}

#[cfg(feature = "gpu")]
mod gpu {
    use super::{SlideModel, SlideProfile};
    use tonality_color::camera::{Calibration, CameraColor};
    use tonality_color::mat;
    use tonality_color::params::{EditParams, Film, Provided, WhiteBalanceMode};
    use tonality_color::{DevelopParams, DisplaySpace, SourceKind};
    use tonality_engine::{DevelopPass, Gpu, Masks, RgbaF32};

    fn e<E: std::fmt::Display>(x: E) -> String {
        x.to_string()
    }

    /// The GPU `render` runs on, and how it stores a half float (`common::gpu::describe`).
    pub fn describe() -> Result<serde_json::Value, String> {
        let gpu = Gpu::new_headless().map_err(e)?;
        let ingest = tonality_engine::ingest::Ingest::new(&gpu).map_err(e)?;
        crate::common::gpu::describe(&gpu, &ingest)
    }

    /// The samples through the server's develop pass under one edit, on the GPU: the light the stage sees (the
    /// camera RGB as the half-precision texture holds it, carried forward by the uniform's own numbers), and the
    /// slide as it comes out.
    pub fn render(
        model: &SlideModel, profile: &SlideProfile, light: &str, temperature: f64, ev: f64, samples: &[[f32; 3]],
    ) -> Result<(Vec<[f32; 3]>, Vec<[f32; 3]>), String> {
        // A camera whose matrix is Rec. 2020's: its neutral is D65, its multipliers 1.
        let camera = CameraColor {
            as_shot_mul: [1.0; 3],
            calibrations: vec![Calibration { temperature_k: 6504.0, xyz_to_camera: mat::XYZ_TO_REC2020 }],
            baseline_exposure: Some(0.0),
            profile: None,
        };
        let mut edit = EditParams::default();
        edit.tone.gamut_map = 0.0;
        edit.mixer.scene = false;
        if light == "white-balance" {
            edit.white_balance.mode = WhiteBalanceMode::Custom;
            edit.white_balance.temperature_k = temperature;
            edit.white_balance.tint = 0.0;
        }
        edit.film = Some(Film {
            amount: 100.0,
            stock: model.id.clone(),
            light: light.into(),
            ..Default::default()
        });
        let packed = tonality_color::params::pack_with(
            &edit, &camera, SourceKind::Raw, DisplaySpace::Rec2020,
            &Provided { slide: Some(model.clone()), ..Default::default() },
        );
        if packed.slide_exposure.is_empty() {
            return Err("the packer didn't take the stock".into());
        }
        let p: DevelopParams = bytemuck::pod_read_unaligned(&packed.uniform);
        // Camera RGB that the pass's first steps (multipliers, exposure, matrix) carry to the sample's light.
        let to_work = crate::common::uniform_matrix(&p.cam_to_work);
        let back = mat::inverse(&to_work);
        let data: Vec<f32> = samples
            .iter()
            .flat_map(|s| {
                let scene = s.map(|v| v as f64 * 2f64.powf(ev));
                let cam = mat::apply(&back, &scene);
                let c: [f64; 3] = std::array::from_fn(|k| cam[k] / p.wb_mul[k] as f64 / p.exposure as f64);
                [c[0] as f32, c[1] as f32, c[2] as f32, 1.0]
            })
            .collect();
        let source = RgbaF32 { width: samples.len() as u32, height: 1, data };
        let seen: Vec<[f32; 3]> = source
            .data
            .chunks(4)
            .map(|c| {
                let held: [f64; 3] = std::array::from_fn(|k| half::f16::from_f32(c[k]).to_f64());
                let balanced: [f64; 3] = std::array::from_fn(|k| held[k] * p.wb_mul[k] as f64 * p.exposure as f64);
                mat::apply(&to_work, &balanced).map(|v| v as f32)
            })
            .collect();
        let gpu = Gpu::new_headless().map_err(e)?;
        let pass = DevelopPass::new(&gpu).map_err(e)?;
        let tex = tonality_engine::upload_rgba16(&gpu, &source);
        let masks = Masks {
            slide_exposure: &packed.slide_exposure,
            slide_response: &profile.response,
            ..Masks::none()
        };
        let out = pass.render(&gpu, &tex, &packed.uniform, &packed.lut, &masks).map_err(e)?;
        let img = tonality_engine::read_rgba16(&gpu, &out).map_err(e)?;
        Ok((seen, img.data.chunks(4).map(|c| [c[0], c[1], c[2]]).collect()))
    }
}
