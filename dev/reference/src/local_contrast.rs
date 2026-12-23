// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! Texture and Clarity (the server's DESIGN.md §7, "Local contrast"), for the phone's `Develop/LocalMap.swift` to be
//! held to: Clarity as the server's process version 14 calibrates it (`CLARITY_VERSION`, its S-28) and as an edit from
//! before keeps it.
//!
//! The per-pixel change is a shader on the server (`shaders/develop/local.wgsl`, `local_contrast`), which
//! `tonality_color::params::local_contrast_stops` mirrors on the CPU (the server holds the two within 0.002 stop,
//! `local_contrast_is_its_mirror`); the uniform is `Presence::uniform`. Both are called here, over a grid of the
//! source's log luminance, the exposed pixel's, the map's coefficients and the picture's black and white, at Texture
//! and Clarity settings on both sides of version 14: the vectors hold each sample's change in stops (`stops`) and each
//! setting's uniform (`local`).
//!
//! With `--gpu` (a build with the `gpu` feature; `dev/reference-vectors` builds it so) the map is made too, by the
//! server's own passes on this machine's GPU (`DevelopPass::map_source` and `local_map`): a frame of formulas, uploaded
//! as the half-precision texture the server develops from (the vectors hold its pixels as that texture holds them),
//! and the map's two layers read back — the texture band's and the edge-preserving band's (a, b), then Clarity's wide
//! band's (`map`).
//!
//!   tonalite-reference local-contrast [--gpu] [--name <name>] <out.json>

use serde_json::{Value, json};
use tonality_color::params::{Presence, local_contrast_stops};

use crate::common::option;

/// Texture, Clarity and the process version of each setting.
const SETTINGS: [(f64, f64, u32); 10] = [
    (0.0, 30.0, 14),
    (0.0, 100.0, 14),
    (0.0, -50.0, 14),
    (0.0, -100.0, 14),
    (20.0, 30.0, 14),
    (-40.0, 70.0, 14),
    (60.0, 0.0, 14),
    (0.0, 60.0, 13),
    (60.0, -40.0, 13),
    (0.0, 10.0, 14),
];

pub fn run(args: &[String]) -> Result<(String, Value), String> {
    let name = option(args, "--name").unwrap_or("grid").to_string();
    let settings: Vec<Value> = SETTINGS
        .iter()
        .map(|&(texture, clarity, version)| {
            let local = Presence::uniform(Some(&Presence { texture, clarity, dehaze: 0.0 }), version);
            json!({ "texture": texture, "clarity": clarity, "processVersion": version, "local": local })
        })
        .collect();
    // The map's coefficients at a texel: the texture band's (a, b), the edge-preserving band's, then the wide band's.
    let coefficients: [([f64; 4], [f64; 2]); 4] = [
        ([0.95, -0.1, 0.85, -0.4], [0.75, -0.8]),
        ([1.0, 0.0, 1.0, 0.0], [1.0, 0.0]),
        ([0.6, -1.2, 0.3, -2.9], [0.2, -3.6]),
        ([0.99, 0.02, 0.9, 0.3], [0.5, 1.1]),
    ];
    // Black and white in stops from grey: a RAW's at the cameras' points, one with Blacks and Whites moved, and a
    // developed file's (`CLARITY_DEVELOPED_RANGE`).
    let ranges = [[-5.8, 4.65], [-4.0, 2.5], tonality_color::params::CLARITY_DEVELOPED_RANGE];
    let mut samples = Vec::new();
    for (coef, wide) in coefficients {
        for range in ranges {
            for step in 0..=13 {
                let l = -11.0 + step as f64;
                // The exposed pixel: under, at and over its source.
                for gain in [-1.5, 0.585, 2.0] {
                    let exposed = l + gain;
                    let stops: Vec<f64> = SETTINGS
                        .iter()
                        .map(|&(texture, clarity, version)| {
                            let local = Presence::uniform(Some(&Presence { texture, clarity, dehaze: 0.0 }), version);
                            local_contrast_stops(l, exposed, coef, wide, local, range)
                        })
                        .collect();
                    samples.push(json!({
                        "l": l, "exposed": exposed, "coef": coef, "wide": wide, "range": range, "stops": stops,
                    }));
                }
            }
        }
    }
    let mut body = json!({
        "about": "Texture and Clarity's change in stops (`local_contrast_stops`) under each setting's uniform \
                  (`Presence::uniform`), over the source's log luminance l, the exposed pixel's, the map's \
                  coefficients (coef: the texture band's a, b, the edge-preserving band's; wide: the wide band's) and \
                  black and white (range)",
        "settings": settings,
        "samples": samples,
    });
    if args.iter().any(|a| a == "--gpu") {
        body.as_object_mut().unwrap().insert("map".into(), gpu::map()?);
    }
    Ok((name, body))
}

#[cfg(not(feature = "gpu"))]
mod gpu {
    use serde_json::Value;

    pub fn map() -> Result<Value, String> {
        Err("--gpu needs the harness built with its `gpu` feature".into())
    }
}

#[cfg(feature = "gpu")]
mod gpu {
    use serde_json::{Value, json};
    use tonality_engine::{DevelopPass, Gpu, RgbaF32};

    use crate::common::short;

    fn e<E: std::fmt::Display>(x: E) -> String {
        x.to_string()
    }

    /// The frame: 120 × 72, a bright left part and a dark right one four stops apart, a broad swell of two stops, a
    /// finer ripple, and a checker of a fifth of a stop; tinted, so the guide's weights matter. At this size the map
    /// is the frame itself (one texel a pixel) and the bands' windows are 1, 3 and 4 texels.
    const WIDTH: u32 = 120;
    const HEIGHT: u32 = 72;

    fn frame() -> RgbaF32 {
        let mut data = Vec::with_capacity((WIDTH * HEIGHT * 4) as usize);
        for y in 0..HEIGHT {
            for x in 0..WIDTH {
                let (fx, fy) = (x as f64, y as f64);
                let side = if x < 66 { 1.6 } else { -2.4 };
                let swell = 2.0 * (fx / 22.0).sin() * (fy / 14.0).cos();
                let ripple = 0.6 * (fx / 4.0 + fy / 6.0).sin();
                let checker = if (x / 2 + y / 2) % 2 == 0 { 0.1 } else { -0.1 };
                let level = 0.18 * 2f64.powf(side + swell + ripple + checker);
                let tint = [1.0 + 0.2 * (fy / 18.0).sin(), 1.0, 1.0 - 0.25 * (fx / 30.0).cos()];
                data.extend(tint.map(|t| (level * t) as f32));
                data.push(1.0);
            }
        }
        RgbaF32 { width: WIDTH, height: HEIGHT, data }
    }

    /// One layer of a 2D array texture of RGBA32F, read back.
    fn layer(gpu: &Gpu, tex: &wgpu::Texture, z: u32) -> Result<RgbaF32, String> {
        let (w, h) = (tex.width(), tex.height());
        let plain = gpu.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("map layer"),
            size: wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba32Float,
            usage: wgpu::TextureUsages::COPY_SRC | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });
        let mut enc = gpu.device.create_command_encoder(&Default::default());
        enc.copy_texture_to_texture(
            wgpu::TexelCopyTextureInfo {
                texture: tex,
                mip_level: 0,
                origin: wgpu::Origin3d { x: 0, y: 0, z },
                aspect: wgpu::TextureAspect::All,
            },
            plain.as_image_copy(),
            wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
        );
        gpu.queue.submit([enc.finish()]);
        tonality_engine::read_rgba32(gpu, &plain).map_err(e)
    }

    pub fn map() -> Result<Value, String> {
        let gpu = Gpu::new_headless().map_err(e)?;
        let pass = DevelopPass::new(&gpu).map_err(e)?;
        let source = frame();
        let tex = tonality_engine::upload_rgba16(&gpu, &source);
        let small = pass.map_source(&gpu, &tex);
        let map = pass.local_map(&gpu, &small, [WIDTH, HEIGHT]);
        let (bands, wide) = (layer(&gpu, &map, 0)?, layer(&gpu, &map, 1)?);
        // The pixels as the half-precision texture holds them: what the map was made from.
        let pixels: Vec<f64> = source
            .data
            .chunks(4)
            .flat_map(|c| (0..3).map(|k| short(half::f16::from_f32(c[k]).to_f32())).collect::<Vec<_>>())
            .collect();
        Ok(json!({
            "width": WIDTH,
            "height": HEIGHT,
            "mapWidth": bands.width,
            "mapHeight": bands.height,
            "pixels": pixels,
            "bands": bands.data.iter().map(|&v| short(v)).collect::<Vec<_>>(),
            "wide": wide.data.chunks(4).flat_map(|c| [short(c[0]), short(c[1])]).collect::<Vec<_>>(),
        }))
    }
}
