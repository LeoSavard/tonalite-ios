// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! A DNG's (or a DCP file's) camera colour and camera profile, for a case that wants a real file's.
//!
//! The server reads them in `crates/raw/src/linear_dng.rs` (`color`, `dcp_profile`), a crate that builds LibRaw.
//! So that this harness builds from `tonality_color` alone, the walk of the file's first IFD is written here, from
//! the TIFF 6.0 and DNG specifications; what is made of the tags is composed as the server composes it, with the
//! server's own `camera::dng_xyz_to_camera` and `camera::illuminant_temperature`.

use std::collections::HashMap;

use tonality_color::camera::{self, Calibration, CameraColor};
use tonality_color::dcp::{HsvTable, Profile};
use tonality_color::mat::M3;

struct Field {
    values: Vec<f64>,
    text: String,
}

type Tags = HashMap<u16, Field>;

/// The first IFD's fields, each as numbers (a rational as its quotient) and as text.
fn first_ifd(d: &[u8]) -> Option<Tags> {
    let le = match d.get(0..2)? {
        b"II" => true,
        b"MM" => false,
        _ => return None,
    };
    let u16_at = |o: usize| -> Option<u16> {
        let b: [u8; 2] = d.get(o..o + 2)?.try_into().ok()?;
        Some(if le { u16::from_le_bytes(b) } else { u16::from_be_bytes(b) })
    };
    let u32_at = |o: usize| -> Option<u32> {
        let b: [u8; 4] = d.get(o..o + 4)?.try_into().ok()?;
        Some(if le { u32::from_le_bytes(b) } else { u32::from_be_bytes(b) })
    };
    // 42 for a DNG; a DCP file is the same structure with "RC" in its place.
    if !matches!(u16_at(2)?, 42 | 0x4352) {
        return None;
    }
    let ifd = u32_at(4)? as usize;
    let mut tags = Tags::new();
    for i in 0..u16_at(ifd)? as usize {
        let e = ifd + 2 + i * 12;
        let (tag, kind, count) = (u16_at(e)?, u16_at(e + 2)?, u32_at(e + 4)? as usize);
        let size = match kind {
            1 | 2 | 6 | 7 => 1,
            3 | 8 => 2,
            4 | 9 | 11 => 4,
            5 | 10 | 12 => 8,
            _ => continue,
        };
        let at = if size * count <= 4 { e + 8 } else { u32_at(e + 8)? as usize };
        let Some(bytes) = d.get(at..at + size * count) else { continue };
        let mut values = Vec::with_capacity(count);
        for k in 0..count {
            let o = at + k * size;
            values.push(match kind {
                1 | 2 | 7 => d[o] as f64,
                6 => d[o] as i8 as f64,
                3 => u16_at(o)? as f64,
                8 => u16_at(o)? as i16 as f64,
                4 => u32_at(o)? as f64,
                9 => u32_at(o)? as i32 as f64,
                5 => u32_at(o)? as f64 / u32_at(o + 4)? as f64,
                10 => u32_at(o)? as i32 as f64 / u32_at(o + 4)? as i32 as f64,
                11 => f32::from_bits(u32_at(o)?) as f64,
                _ => f64::from_bits((u32_at(o)? as u64) | ((u32_at(o + 4)? as u64) << 32)),
            });
        }
        let text = if matches!(kind, 1 | 2) {
            String::from_utf8_lossy(bytes).trim_end_matches('\0').to_string()
        } else {
            String::new()
        };
        tags.insert(tag, Field { values, text });
    }
    Some(tags)
}

fn matrix(tags: &Tags, tag: u16) -> Option<M3> {
    let v = &tags.get(&tag)?.values;
    (v.len() >= 9).then(|| [[v[0], v[1], v[2]], [v[3], v[4], v[5]], [v[6], v[7], v[8]]])
}

fn first(tags: &Tags, tag: u16) -> Option<f64> {
    tags.get(&tag)?.values.first().copied()
}

/// The camera's colour and, inside it, the profile the file carries (`None` where it has none): `linear_dng.rs`'s
/// `color` and `dcp_profile`.
pub fn camera(path: &str) -> Result<CameraColor, String> {
    let d = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    let ifd0 = first_ifd(&d).ok_or(format!("{path}: not a DNG or a DCP file"))?;
    let analog_balance = ifd0
        .get(&50727)
        .filter(|f| f.values.len() == 3)
        .map(|f| [f.values[0], f.values[1], f.values[2]]);
    let compose = |m: &M3, cc: u16| camera::dng_xyz_to_camera(m, matrix(&ifd0, cc).as_ref(), analog_balance);
    let temperature = |tag: u16| first(&ifd0, tag).and_then(|code| camera::illuminant_temperature(code as u16));
    let mut calibrations = vec![];
    for (m, cc, i) in [(50721, 50723, 50778), (50722, 50724, 50779)] {
        if let (Some(m), Some(t)) = (matrix(&ifd0, m), temperature(i)) {
            calibrations.push(Calibration { temperature_k: t, xyz_to_camera: compose(&m, cc) });
        }
    }
    if calibrations.is_empty()
        && let Some(m) = matrix(&ifd0, 50721)
    {
        calibrations.push(Calibration { temperature_k: 6504.0, xyz_to_camera: compose(&m, 50723) });
    }
    let neutral = ifd0
        .get(&50728)
        .map(|f| f.values.clone())
        .filter(|v| v.len() == 3 && v.iter().all(|&x| x > 0.0));
    let mut forward = vec![];
    for (m, i) in [(50964, 50778), (50965, 50779)] {
        if let Some(m) = matrix(&ifd0, m) {
            forward.push((temperature(i).unwrap_or(6504.0), m));
        }
    }
    let table = |dims: u16, data: u16, encoding: u16| -> Option<HsvTable> {
        let d = &ifd0.get(&dims)?.values;
        let dims = match d.as_slice() {
            [h, s] => [*h as u32, *s as u32, 1],
            [h, s, v, ..] => [*h as u32, *s as u32, *v as u32],
            _ => return None,
        };
        let t = HsvTable {
            dims,
            data: ifd0.get(&data)?.values.iter().map(|&v| v as f32).collect(),
            srgb: first(&ifd0, encoding) == Some(1.0),
        };
        t.is_valid().then_some(t)
    };
    let mut hue_sat = vec![];
    for (data, i) in [(50938, 50778), (50939, 50779)] {
        if let Some(t) = table(50937, data, 51107) {
            hue_sat.push((temperature(i).unwrap_or(6504.0), t));
        }
    }
    let look = table(50981, 50982, 51108);
    let profile = (!forward.is_empty() || !hue_sat.is_empty() || look.is_some()).then(|| {
        Box::new(Profile {
            name: ifd0
                .get(&50936)
                .map(|f| f.text.clone())
                .filter(|t| !t.is_empty())
                .unwrap_or_else(|| "Embedded profile".into()),
            forward,
            hue_sat,
            look,
        })
    });
    Ok(CameraColor {
        as_shot_mul: neutral.map_or([1.0, 1.0, 1.0], |n| [n[1] / n[0], 1.0, n[1] / n[2]]),
        calibrations,
        baseline_exposure: first(&ifd0, 50730).filter(|v| v.is_finite() && v.abs() <= 8.0),
        profile,
    })
}
