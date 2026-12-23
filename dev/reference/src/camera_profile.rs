// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! The camera profile (DCP) case: what the server renders of a file's camera profile, for the phone's
//! `Develop/CameraProfile.swift` to be held to.
//!
//! The server's code run here, all from `tonality_color`:
//! - `params::pack` on an edit with `cameraProfile: "file"`: the white balance resolved (`camera::resolve`), the
//!   profile's forward matrix in the camera matrix's place, and the profile pass (`ProfilePass`: its uniform and
//!   its tables, the HueSatMap interpolated at the white balance's temperature by `dcp::Profile::hue_sat_at`);
//! - `dcp::apply` for each table, on linear ProPhoto RGB.
//!
//! The pass itself is a shader on the server (`shaders/client/profile.wgsl`), eleven lines around `dcp::apply`; it
//! is written out here on the CPU in double precision from the same uniform, as the server's own test holds its
//! shader to (`the_profile_pass_matches_the_cpu` in `crates/engine/src/develop.rs`), with the one thing the shader
//! adds to `dcp::apply`: a colour with a negative channel in ProPhoto passes untouched. Then develop's first steps
//! (`shaders/client/develop.wgsl`): the camera multipliers and the camera's matrix into linear Rec. 2020, before the
//! exposure. That colour, `work`, is what the vectors hold for each sample and edit.
//!
//! Inputs: camera-native linear RGB, as the server's proxy holds it. A cube across the camera's own range (many of
//! its corners no real colour, which is where the matrices and the untouched pass are tested), a grid over hue,
//! saturation and value in ProPhoto (where the tables are read) brought back to the camera under the as-shot
//! white, colours past ProPhoto's edge, and neutrals. None on the edge itself, where rounding decides (`samples`). Each under several white balances (the as-shot one, both calibrations' temperatures and
//! between and beyond them, with tints) and exposures (the LookTable is read at the exposure).

use serde_json::{Value, json};
use tonality_color::camera::{Calibration, CameraColor};
use tonality_color::dcp::{self, HsvTable, Profile};
use tonality_color::mat::{self, M3, V3};
use tonality_color::params::{
    EditParams, Exposure, FILE_PROFILE, ProfileParams, WhiteBalance, WhiteBalanceMode,
};
use tonality_color::{DevelopParams, DisplaySpace, SourceKind, cct, pack};

use crate::common::{colours, hsv_to_rgb, narrow, option, short, uniform_matrix, wide};

pub fn run(args: &[String]) -> Result<(String, Value), String> {
    let (mut camera, source) = source(args)?;
    let profile = camera
        .profile
        .take()
        .map(|p| *p)
        .ok_or("the file carries no camera profile")?;
    let name = option(args, "--name").unwrap_or(&source).to_string();
    let dense = match option(args, "--grid") {
        None | Some("small") => false,
        Some("dense") => true,
        Some(other) => return Err(format!("--grid {other}: small or dense")),
    };
    let edits = edits(&profile);
    let samples = samples(&camera, &profile, dense)?;
    let mut out = vec![];
    for (label, white, ev) in &edits {
        out.push(render(&camera, &profile, label, *white, *ev, &samples)?);
    }
    Ok((
        name,
        json!({
            "code": [
                "crates/color/src/dcp.rs", "crates/color/src/params/pack.rs", "crates/color/src/camera.rs",
                "shaders/client/profile.wgsl", "shaders/client/develop.wgsl",
            ],
            "camera": camera,
            "profile": written(&profile),
            "samples": colours(&samples),
            "edits": out,
        }),
    ))
}

/// The profile as the server's `camera-profile` route answers it (`dcp::Profile`'s own form), its tables' numbers
/// at their shortest.
pub(crate) fn written(p: &Profile) -> Value {
    let table = |t: &HsvTable| {
        json!({ "dims": t.dims, "data": t.data.iter().map(|v| short(*v)).collect::<Vec<_>>(), "srgb": t.srgb })
    };
    json!({
        "name": p.name,
        "forward": p.forward,
        "hueSat": p.hue_sat.iter().map(|(t, table_)| json!([t, table(table_)])).collect::<Vec<_>>(),
        "look": p.look.as_ref().map(table),
    })
}

/// The camera and its profile: a DNG's own (`--file`, read by `crate::dng`), the server's own answers for a photo
/// (`--camera`: its meta's `info.color`; `--profile`: its `camera-profile`), or the synthetic pair.
fn source(args: &[String]) -> Result<(CameraColor, String), String> {
    if let Some(path) = option(args, "--file") {
        return crate::dng::camera(path).map(|c| (c, "file".into()));
    }
    match (option(args, "--camera"), option(args, "--profile")) {
        (Some(camera), Some(profile)) => {
            let read = |p: &str| std::fs::read_to_string(p).map_err(|e| format!("{p}: {e}"));
            let mut c: CameraColor =
                serde_json::from_str(&read(camera)?).map_err(|e| format!("{camera}: {e}"))?;
            let p: Profile =
                serde_json::from_str(&read(profile)?).map_err(|e| format!("{profile}: {e}"))?;
            c.profile = Some(Box::new(p));
            Ok((c, "server".into()))
        }
        (None, None) => Ok((synthetic(), "synthetic".into())),
        _ => Err("--camera and --profile go together".into()),
    }
}

/// A camera and a profile made of formulas, so the vectors can be kept in the repository: no maker's data. The
/// profile has what a real one has: two forward matrices, a HueSatMap at each calibration (with value divisions),
/// and a LookTable whose value divisions are spaced as sRGB encodes.
pub(crate) fn synthetic() -> CameraColor {
    // White-balanced camera RGB → XYZ under D50; each row sums to D50's own X, Y, Z, so a neutral is white.
    let forward = |k: f64| -> M3 {
        [
            [0.62 + k, 0.21, 0.1342 - k],
            [0.27, 0.70 - k, 0.03 + k],
            [0.03, 0.11 + k, 0.6849 - k],
        ]
    };
    // The colour matrices, as a DNG states them (XYZ → camera at each calibration's light): a camera whose
    // white-balanced RGB is near the forward matrix's, but not it, as in a real file, and whose neutral under each
    // light is the multipliers' inverse.
    let calibration = |temperature_k: f64, neutral: V3, k: f64| {
        let white = if temperature_k == 6504.0 {
            mat::D65
        } else {
            cct::temp_tint_to_xy(temperature_k, 0.0)
        };
        let to_camera = mat::mul(
            &mat::diag(neutral),
            &mat::mul(&mat::inverse(&forward(k)), &mat::bradford(white, dcp::D50)),
        );
        Calibration {
            temperature_k,
            xyz_to_camera: to_camera,
        }
    };
    let tau = std::f64::consts::TAU;
    let table = |dims: [u32; 3], srgb: bool, f: &dyn Fn(f64, f64, f64) -> [f64; 3]| HsvTable {
        dims,
        data: (0..dims[2])
            .flat_map(|v| (0..dims[0]).flat_map(move |h| (0..dims[1]).map(move |s| (h, s, v))))
            .flat_map(|(h, s, v)| {
                // Hue as an angle, saturation and value as 0…1 along their divisions.
                let along = |i: u32, n: u32| if n > 1 { i as f64 / (n - 1) as f64 } else { 0.0 };
                f(
                    h as f64 / dims[0] as f64 * tau,
                    along(s, dims[1]),
                    along(v, dims[2]),
                )
            })
            .map(|x| x as f32)
            .collect(),
        srgb,
    };
    // A hue shift in degrees, a saturation scale and a value scale; the value scale is 1 at no saturation, as the
    // DNG specification requires, so a neutral keeps its level.
    let profile = Profile {
        name: "Synthetic".into(),
        forward: vec![(2856.0, forward(0.015)), (6504.0, forward(0.0))],
        hue_sat: vec![
            (
                2856.0,
                table([24, 6, 3], false, &|h, s, v| {
                    [
                        9.0 * (2.0 * h + 0.4).sin() * s,
                        1.0 + 0.18 * (h + 1.0).sin() * s.sqrt(),
                        1.0 + 0.08 * s * (h - 0.7).cos() * (1.0 - 0.3 * v),
                    ]
                }),
            ),
            (
                6504.0,
                table([24, 6, 3], false, &|h, s, v| {
                    [
                        6.0 * (3.0 * h - 0.9).cos() * (0.3 + 0.7 * s),
                        1.0 - 0.12 * (2.0 * h).cos() * s,
                        1.0 + 0.05 * s * (h + 2.1).sin() * (0.6 + 0.4 * v),
                    ]
                }),
            ),
        ],
        look: Some(table([18, 5, 6], true, &|h, s, v| {
            [
                5.0 * (h + 0.3).sin() * s,
                0.95 + 0.25 * s * (1.0 - v),
                1.0 + 0.06 * s * (2.0 * h + v).sin(),
            ]
        })),
    };
    CameraColor {
        as_shot_mul: [1.9, 1.0, 1.6],
        calibrations: vec![
            calibration(2856.0, [0.85, 1.0, 0.30], 0.035),
            calibration(6504.0, [0.50, 1.0, 0.65], 0.02),
        ],
        baseline_exposure: Some(0.4),
        profile: Some(Box::new(profile)),
    }
}

/// The edits each sample is rendered under: a name, the white balance (`None` is as shot) and the exposure.
fn edits(profile: &Profile) -> Vec<(String, Option<(f64, f64)>, f64)> {
    let mut temperatures: Vec<f64> = profile
        .forward
        .iter()
        .map(|f| f.0)
        .chain(profile.hue_sat.iter().map(|t| t.0))
        .collect();
    temperatures.sort_by(f64::total_cmp);
    temperatures.dedup();
    let (lo, hi) = (
        temperatures.first().copied().unwrap_or(2856.0),
        temperatures.last().copied().unwrap_or(6504.0),
    );
    let mut out = vec![("as shot".to_string(), None, 0.0)];
    // At the low calibration, between the two (by inverse temperature, and off the middle), at the high one's side
    // with a tint, and beyond it, where the weight is held at the high calibration's.
    let between = 1.0 / (0.65 / lo + 0.35 / hi);
    let near_hi = 1.0 / (0.2 / lo + 0.8 / hi);
    for (t, tint) in [
        (lo, 0.0),
        (between, 10.0),
        (near_hi, -8.0),
        (hi * 1.15, 15.0),
    ] {
        out.push((
            format!("{:.0} K, tint {tint:+.0}", t.round()),
            Some((t.round(), tint)),
            0.0,
        ));
    }
    out.push(("as shot, +1.5 EV".into(), None, 1.5));
    out.push(("as shot, −2 EV".into(), None, -2.0));
    out
}

fn edit(white: Option<(f64, f64)>, ev: f64) -> EditParams {
    EditParams {
        camera_profile: Some(FILE_PROFILE.into()),
        white_balance: match white {
            None => WhiteBalance::default(),
            Some((temperature_k, tint)) => WhiteBalance {
                mode: WhiteBalanceMode::Custom,
                temperature_k,
                tint,
            },
        },
        exposure: Exposure { ev },
        ..Default::default()
    }
}

/// What the server packs for an edit: develop's uniform, the profile pass's and its tables.
struct Pass {
    wb: V3,
    cam_to_work: M3,
    profile: Option<(ProfileParams, Option<HsvTable>, Option<HsvTable>)>,
    temperature_k: f64,
    tint: f64,
}

fn packed(camera: &CameraColor, profile: &Profile, white: Option<(f64, f64)>, ev: f64) -> Pass {
    let mut camera = camera.clone();
    camera.profile = Some(Box::new(profile.clone()));
    let p = pack(
        &edit(white, ev),
        &camera,
        SourceKind::Raw,
        DisplaySpace::DisplayP3,
    );
    let d: DevelopParams = bytemuck::pod_read_unaligned(&p.uniform);
    // A table back from the pass's layout (four floats an entry, the texture's order, which is the DNG's).
    let table = |dims: [u32; 4], data: &[f32]| {
        (dims[0] > 0).then(|| HsvTable {
            dims: [dims[0], dims[1], dims[2]],
            data: data.chunks(4).flat_map(|e| [e[0], e[1], e[2]]).collect(),
            srgb: dims[3] == 1,
        })
    };
    Pass {
        wb: d.wb_mul.map(|v| v as f64),
        cam_to_work: uniform_matrix(&d.cam_to_work),
        profile: p.profile.map(|pass| {
            let u: ProfileParams = bytemuck::pod_read_unaligned(&pass.uniform);
            (
                u,
                table(u.hue_sat, &pass.hue_sat),
                table(u.look, &pass.look),
            )
        }),
        temperature_k: p.temperature_k,
        tint: p.tint,
    }
}

/// `shaders/client/profile.wgsl`'s `apply_table`: `dcp::apply`, and a colour with a negative channel left as it is.
fn apply_table(t: &HsvTable, rgb: V3) -> V3 {
    if rgb.iter().any(|v| *v < 0.0) {
        return rgb;
    }
    dcp::apply(t, rgb)
}

/// `shaders/client/profile.wgsl`'s `main` for one colour: camera-native RGB in, camera-native RGB out.
fn profile_pass(u: &ProfileParams, hue_sat: Option<&HsvTable>, look: Option<&HsvTable>, c: V3) -> V3 {
    let wb: V3 = [u.wb[0] as f64, u.wb[1] as f64, u.wb[2] as f64];
    let (to, from) = (
        uniform_matrix(&u.to_prophoto),
        uniform_matrix(&u.from_prophoto),
    );
    let mut pp = mat::apply(&to, &[c[0] * wb[0], c[1] * wb[1], c[2] * wb[2]]);
    if let Some(t) = hue_sat {
        pp = apply_table(t, pp);
    }
    if let Some(t) = look {
        let e = (u.exposure[0] as f64).max(1e-6);
        pp = apply_table(t, pp.map(|v| v * e)).map(|v| v / e);
    }
    let back = mat::apply(&from, &pp);
    [back[0] / wb[0], back[1] / wb[1], back[2] / wb[2]]
}

fn render(
    camera: &CameraColor,
    profile: &Profile,
    label: &str,
    white: Option<(f64, f64)>,
    ev: f64,
    samples: &[[f32; 3]],
) -> Result<Value, String> {
    let pass = packed(camera, profile, white, ev);
    let work: Vec<[f32; 3]> = samples
        .iter()
        .map(|s| {
            let mut c = wide(*s);
            if let Some((u, hue_sat, look)) = &pass.profile {
                c = profile_pass(u, hue_sat.as_ref(), look.as_ref(), c);
            }
            // develop.wgsl: `white_balance`, then (after the exposure, a scalar left out here) `cam_to_work`.
            let balanced = [c[0] * pass.wb[0], c[1] * pass.wb[1], c[2] * pass.wb[2]];
            narrow(mat::apply(&pass.cam_to_work, &balanced))
        })
        .collect();
    if work.iter().flatten().any(|v| !v.is_finite()) {
        return Err(format!("{label}: a colour that is not finite"));
    }
    Ok(json!({
        "name": label,
        "whiteBalance": white.map(|(t, tint)| json!({ "temperatureK": t, "tint": tint })),
        "exposureEv": ev,
        // What the server resolved, for a phone that disagrees to see where: the white, the multipliers, develop's
        // matrix (the forward matrix's), and the exposure the LookTable is read at.
        "resolved": {
            "temperatureK": pass.temperature_k,
            "tint": pass.tint,
            "wbMul": pass.wb,
            "camToWork": pass.cam_to_work,
            "toProPhoto": pass.profile.as_ref().map(|(u, _, _)| uniform_matrix(&u.to_prophoto)),
            "lookExposure": pass.profile.as_ref().map(|(u, _, _)| u.exposure[0] as f64),
        },
        "work": colours(&work),
    }))
}

/// The inputs: camera-native linear RGB, rounded to single precision.
fn samples(camera: &CameraColor, profile: &Profile, dense: bool) -> Result<Vec<[f32; 3]>, String> {
    let mut out: Vec<V3> = vec![];
    // The camera's own cube.
    let levels: &[f64] = if dense {
        &[0.0, 0.02, 0.1, 0.3, 0.6, 1.0]
    } else {
        &[0.0, 0.1, 0.45, 1.0]
    };
    for r in levels {
        for g in levels {
            for b in levels {
                out.push([*r, *g, *b]);
            }
        }
    }
    // Hue, saturation and value in ProPhoto, where the tables are read, back to the camera under the as-shot white.
    // Hues off the tables' own divisions and off the primaries; values past 1, where the tables' last division holds.
    // The most saturated stop short of the gamut's own edge: a colour with a negative channel passes untouched, so
    // on the edge itself (a channel at zero) rounding decides whether the tables apply, on the server as anywhere
    // (a maker's profile read with these at saturation 1 gave ΔE up to 48 on 92 samples, every one of them there).
    let pass = packed(camera, profile, None, 0.0);
    let (u, _, _) = pass
        .profile
        .as_ref()
        .ok_or("the profile has no table: nothing for a pass to do")?;
    let from = uniform_matrix(&u.from_prophoto);
    let (hues, sats, values): (u32, &[f64], &[f64]) = if dense {
        (
            36,
            &[0.03, 0.1, 0.25, 0.4, 0.55, 0.7, 0.85, 0.98],
            &[0.004, 0.02, 0.08, 0.18, 0.35, 0.6, 1.0, 1.7],
        )
    } else {
        (12, &[0.1, 0.4, 0.7, 0.98], &[0.02, 0.18, 0.5, 1.0, 1.6])
    };
    for h in 0..hues {
        for s in sats {
            for v in values {
                let pp = hsv_to_rgb((h as f64 + 0.23) * 6.0 / hues as f64, *s, *v);
                let c = mat::apply(&from, &pp);
                // A sensor reads no negative light.
                out.push([0, 1, 2].map(|k| (c[k] / pass.wb[k]).max(0.0)));
            }
        }
    }
    // Past the gamut's edge, well clear of it: a channel below zero in ProPhoto, which the pass leaves untouched.
    for h in 0..hues.min(12) {
        for v in [0.05, 0.4, 1.2] {
            let pp = hsv_to_rgb((h as f64 + 0.61) * 6.0 / hues.min(12) as f64, 1.0, v).map(|c| c - 0.08 * v);
            let c = mat::apply(&from, &pp);
            out.push([0, 1, 2].map(|k| (c[k] / pass.wb[k]).max(0.0)));
        }
    }
    // Neutrals under the as-shot white, from deep shadow to past the clip.
    for v in [0.001, 0.01, 0.18, 0.5, 1.0, 2.0] {
        out.push([0, 1, 2].map(|k| v / pass.wb[k]));
    }
    Ok(out.into_iter().map(narrow).collect())
}
