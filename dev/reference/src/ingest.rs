// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! The ingest: a sensor's mosaic to the linear picture the develop takes, by the server's own GPU passes
//! (`tonality_engine::ingest::Ingest`: its clip level, normalisation, highlight reconstruction, RCD, the crop, and
//! the proxy's reduction and orientation), on this machine's GPU through wgpu. The phone's ingest
//! (Packages/TonaliteKit/Sources/RawDecode, and the Metal one) is held to what this writes.
//!
//!   tonalite-reference ingest --made bayer|shifted|xtrans [--name <name>] <out.json>
//!       a mosaic of formulas (below), written into the vectors with what the server makes of it
//!   tonalite-reference ingest --mosaic <file.mosaic> [--long-edge <n>] [--name <name>] <out.json>
//!       a mosaic from a file (the phone's unpacker writes one: `swift run raw-unpack`; so does the LibRaw oracle):
//!       the server's pictures go beside the vectors as `<out>.full.f16` and `<out>.proxy.f16`, RGBA half floats
//!
//! A `.mosaic` file, little-endian: "TNLMOSA1"; u32 width, height, period; i32 flip; i32 crop x, y, width, height
//! (width 0: none); f32 black × 4; f32 white; f32 as-shot multipliers × 3; u8 pattern × 36 (6 × 6, row-major); then
//! width × height u16 samples.

use crate::common::option;
use serde_json::json;

pub struct Mosaic {
    pub width: u32,
    pub height: u32,
    pub period: u32,
    pub flip: i32,
    pub crop: Option<[u32; 4]>,
    pub black: [f32; 4],
    pub white: f32,
    pub wb: [f32; 3],
    pub pattern: [[u8; 6]; 6],
    pub data: Vec<u16>,
}

const MAGIC: &[u8; 8] = b"TNLMOSA1";
const HEADER: usize = 8 + 16 + 16 + 16 + 4 + 12 + 36;

impl Mosaic {
    pub fn read(path: &str) -> Result<Mosaic, String> {
        let b = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
        if b.len() < HEADER || &b[..8] != MAGIC {
            return Err(format!("{path}: not a mosaic file"));
        }
        let u = |at: usize| u32::from_le_bytes(b[at..at + 4].try_into().unwrap());
        let f = |at: usize| f32::from_le_bytes(b[at..at + 4].try_into().unwrap());
        let (width, height, period, flip) = (u(8), u(12), u(16), u(20) as i32);
        let crop = [u(24), u(28), u(32), u(36)];
        let n = width as usize * height as usize;
        if b.len() != HEADER + n * 2 {
            return Err(format!("{path}: {} bytes for {width} × {height}", b.len()));
        }
        let mut pattern = [[0u8; 6]; 6];
        for i in 0..36 {
            pattern[i / 6][i % 6] = b[72 + i];
        }
        Ok(Mosaic {
            width,
            height,
            period,
            flip,
            crop: (crop[2] > 0).then_some(crop),
            black: [f(40), f(44), f(48), f(52)],
            white: f(56),
            wb: [f(60), f(64), f(68)],
            pattern,
            data: b[HEADER..].chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect(),
        })
    }

    fn json(&self, with_data: bool) -> serde_json::Value {
        let mut v = json!({
            "width": self.width, "height": self.height, "period": self.period, "flip": self.flip,
            "crop": self.crop, "black": self.black, "white": self.white, "wb": self.wb,
            "pattern": self.pattern.iter().flatten().copied().collect::<Vec<u8>>(),
        });
        if with_data {
            let bytes: Vec<u8> = self.data.iter().flat_map(|s| s.to_le_bytes()).collect();
            v["data"] = json!(base64(&bytes));
        }
        v
    }
}

/// A mosaic of formulas: a scene of slow gradients, a hard edge, fine stripes, a disc brighter than the sensor holds
/// (so the highlight reconstruction has work, one channel clipping before the others around its rim), a hot pixel and
/// a dark corner, seen through a filter array with its own black level for each colour.
fn made(kind: &str) -> Result<Mosaic, String> {
    let (width, height, period): (u32, u32, u32) = match kind {
        "bayer" => (96, 64, 2),
        "shifted" => (101, 67, 2),
        "xtrans" => (96, 72, 6),
        _ => return Err(format!("no made mosaic called {kind}")),
    };
    let mut pattern = [[0u8; 6]; 6];
    for (y, row) in pattern.iter_mut().enumerate() {
        for (x, c) in row.iter_mut().enumerate() {
            *c = match kind {
                // RGGB, the second green its own colour.
                "bayer" => [[0, 1], [3, 2]][y % 2][x % 2],
                // GBRG: the phase crop starts one row down.
                "shifted" => [[1, 2], [0, 3]][y % 2][x % 2],
                // The block phase the server's ingest looks for, moved one sensel right and two down.
                _ => {
                    let (x, y) = ((x + 5) % 6, (y + 4) % 6);
                    let (bx, by, i, j) = (x / 3, y / 3, x % 3, y % 3);
                    let (side, cap) = if (bx + by) % 2 == 0 { (2, 0) } else { (0, 2) };
                    match (i, j) {
                        (1, 1) => 1,
                        (1, _) => cap,
                        (_, 1) => side,
                        _ => 1,
                    }
                }
            };
        }
    }
    let black = [64.0f32, 64.5, 63.0, 65.25];
    let white = 4095.0f32;
    let wb = [1.9f32, 1.0, 1.45];
    let (w, h) = (width as f64, height as f64);
    let scene = |x: f64, y: f64| -> [f64; 3] {
        let (u, v) = (x / w, y / h);
        let mut c = [0.05 + 0.55 * u, 0.08 + 0.4 * v, 0.3 - 0.2 * u * v + 0.1 * v];
        // A hard edge, and stripes two sensels wide on its far side.
        if u > 0.62 {
            let stripe = if ((x / 2.0).floor() as i64) % 2 == 0 { 1.25 } else { 0.7 };
            c = [c[0] * 0.5 * stripe, c[1] * 1.1 * stripe, c[2] * 1.6 * stripe];
        }
        // The disc: far past the sensor's range at its centre, falling off so each channel clips at its own radius.
        let d = ((u - 0.3).powi(2) * (w / h).powi(2) + (v - 0.4).powi(2)).sqrt();
        let glow = 6.0 * (-(d / 0.12).powi(2)).exp();
        c = [c[0] + glow * 1.1, c[1] + glow, c[2] + glow * 0.8];
        // A dark corner, down to nothing.
        let shade = ((1.0 - u) * 4.0).min(1.0) * (v * 3.0).min(1.0);
        if u > 0.75 && v < 0.33 {
            c = c.map(|k| k * shade * 0.2);
        }
        c
    };
    let mut data = Vec::with_capacity((width * height) as usize);
    for y in 0..height {
        for x in 0..width {
            let c = pattern[(y % period) as usize][(x % period) as usize] as usize;
            let k = if c == 3 { 1 } else { c };
            let light = scene(x as f64 + 0.5, y as f64 + 0.5)[k] / wb[k] as f64;
            let sample = black[c] as f64 + light * (white - black[c]) as f64;
            data.push(sample.round().clamp(0.0, white as f64) as u16);
        }
    }
    // A hot pixel in a dark place, and one in the bright stripes.
    data[(height / 5 * width + width - 9) as usize] = 3000;
    data[(height * 3 / 4 * width + width * 4 / 5) as usize] = 3900;
    Ok(Mosaic {
        width,
        height,
        period,
        flip: if kind == "shifted" { 6 } else { 0 },
        crop: (kind == "shifted").then_some([5, 3, 88, 60]),
        black,
        white,
        wb,
        pattern,
        data,
    })
}

pub fn run(args: &[String], out: &str) -> Result<(String, serde_json::Value), String> {
    let kind = option(args, "--made");
    let file = option(args, "--mosaic");
    let m = match (kind, file) {
        (Some(k), None) => made(k)?,
        (None, Some(f)) => Mosaic::read(f)?,
        _ => return Err("give --made <kind> or --mosaic <file>".into()),
    };
    let long_edge: u32 = match option(args, "--long-edge") {
        Some(v) => v.parse().map_err(|_| "--long-edge takes a number".to_string())?,
        None if kind.is_some() => 40,
        None => 2560,
    };
    let name = option(args, "--name").or(kind).unwrap_or("mosaic").to_string();
    let (full, proxy, made_on) = gpu::develop(&m, long_edge)?;
    let mut body = json!({
        "mosaic": m.json(kind.is_some()),
        "longEdge": long_edge,
        "full": { "width": full.0, "height": full.1 },
        "proxy": { "width": proxy.0, "height": proxy.1 },
    });
    // The GPU that made them and how it stores a half float (`common::gpu::describe`): the Swift test emulates
    // that store (`Half.Storage`) from `halfRounding`.
    body.as_object_mut().unwrap().extend(made_on.as_object().cloned().unwrap_or_default());
    if kind.is_some() {
        body["full"]["data"] = json!(base64(&full.2));
        body["proxy"]["data"] = json!(base64(&proxy.2));
    } else {
        // Beside the vectors.
        let stem = out.strip_suffix(".json").unwrap_or(out);
        for (suffix, bytes) in [("full.f16", &full.2), ("proxy.f16", &proxy.2)] {
            let path = format!("{stem}.{suffix}");
            std::fs::write(&path, bytes).map_err(|e| format!("{path}: {e}"))?;
            body[suffix.split('.').next().unwrap()]["file"] =
                json!(std::path::Path::new(&path).file_name().unwrap().to_string_lossy());
        }
        body["mosaic"]["file"] = json!(file.unwrap());
    }
    Ok((name, body))
}

/// Bytes as base64 (RFC 4648, with padding).
fn base64(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let n = (chunk[0] as u32) << 16 | (*chunk.get(1).unwrap_or(&0) as u32) << 8 | *chunk.get(2).unwrap_or(&0) as u32;
        for k in 0..4 {
            if k <= chunk.len() {
                out.push(ALPHABET[(n >> (18 - 6 * k) & 63) as usize] as char);
            } else {
                out.push('=');
            }
        }
    }
    out
}

#[cfg(not(feature = "gpu"))]
mod gpu {
    pub fn develop(
        _: &super::Mosaic, _: u32,
    ) -> Result<((u32, u32, Vec<u8>), (u32, u32, Vec<u8>), serde_json::Value), String> {
        Err("the ingest runs on the GPU: build the harness with its `gpu` feature".into())
    }
}

#[cfg(feature = "gpu")]
mod gpu {
    use tonality_engine::ingest::Ingest;
    use tonality_engine::{Gpu, MosaicInput};

    type Picture = (u32, u32, Vec<u8>);

    /// What the server makes of the mosaic: the full-size demosaic (cropped, not oriented), and the proxy at
    /// `long_edge`, oriented as the worker's `decode_full` orients it. Both as RGBA half floats, rows top first;
    /// with them, the GPU that made them (`common::gpu::describe`).
    pub fn develop(m: &super::Mosaic, long_edge: u32) -> Result<(Picture, Picture, serde_json::Value), String> {
        fn e<E: std::fmt::Display>(x: E) -> String {
            x.to_string()
        }
        let gpu = Gpu::new_headless().map_err(e)?;
        let ingest = Ingest::new(&gpu).map_err(e)?;
        let input = MosaicInput {
            width: m.width,
            height: m.height,
            data: &m.data,
            black: m.black,
            white: m.white,
            pattern: m.pattern,
            period: m.period,
            crop: m.crop,
        };
        let tex = ingest.demosaic(&gpu, &input, m.wb, true).map_err(e)?;
        let full = tonality_engine::read_rgba16(&gpu, &tex).map_err(e)?;
        let proxy = ingest.proxy(&gpu, &input, m.wb, long_edge).map_err(e)?.oriented(m.flip);
        let made_on = crate::common::gpu::describe(&gpu, &ingest)?;
        Ok((
            (full.width, full.height, full.to_f16_bytes()),
            (proxy.width, proxy.height, proxy.to_f16_bytes()),
            made_on,
        ))
    }
}
