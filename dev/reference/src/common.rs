// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! What the cases share: reading arguments, and colours as the vectors hold them.

use tonality_color::mat::{M3, V3};

/// The value after `--name` in `args`, if it is there.
pub fn option<'a>(args: &'a [String], name: &str) -> Option<&'a str> {
    args.iter()
        .position(|a| a == name)
        .and_then(|i| args.get(i + 1))
        .map(String::as_str)
}

/// A colour as the vectors hold it: single precision, which is what a texture gives the phone and is shorter to
/// write. A case computes from the rounded inputs (`wide`), so both sides start from the same numbers.
pub fn narrow(c: V3) -> [f32; 3] {
    c.map(|v| v as f32)
}

pub fn wide(c: [f32; 3]) -> V3 {
    c.map(|v| v as f64)
}

/// A single-precision number as JSON writes it shortest: the double nearest its own shortest decimal (0.18, not
/// 0.18000000715255737), which reads back to the same single.
pub fn short(v: f32) -> f64 {
    v.to_string().parse().expect("a float's own text")
}

/// Colours for the vectors, each number at its shortest.
pub fn colours(c: &[[f32; 3]]) -> Vec<[f64; 3]> {
    c.iter().map(|c| c.map(short)).collect()
}

/// A `mat3x3f` uniform (three columns, each padded to four floats) as a matrix in rows.
pub fn uniform_matrix(a: &[[f32; 4]; 3]) -> M3 {
    std::array::from_fn(|r| std::array::from_fn(|c| a[c][r] as f64))
}

/// HSV (hue in 0…6) to RGB, the DNG specification's and `tonality_color::dcp::apply`'s form.
pub fn hsv_to_rgb(h: f64, s: f64, v: f64) -> V3 {
    let h = h.rem_euclid(6.0);
    let i = h.floor();
    let f = h - i;
    let (p, q, t) = (v * (1.0 - s), v * (1.0 - s * f), v * (1.0 - s * (1.0 - f)));
    match i as i32 {
        0 => [v, t, p],
        1 => [q, v, p],
        2 => [p, v, t],
        3 => [p, q, v],
        4 => [t, p, v],
        _ => [v, p, q],
    }
}

/// The GPU a vector was made on, written into it. The kept ingest proxies were made on one GPU and came out
/// 0.02 ΔE2000 apart on another (docs/TESTING.md, "The RAW decode"), so a vector says which adapter rendered it and
/// how that adapter stores a half float, measured rather than assumed: the server's NVIDIA under Vulkan and its
/// software renderer both cut toward zero, as the reference Mac's AMD does (the server's PEER.md, S-38), so the
/// vendor is no guide.
#[cfg(feature = "gpu")]
pub mod gpu {
    use serde_json::{Value, json};
    use tonality_engine::Gpu;
    use tonality_engine::ingest::Ingest;

    /// The value the probe stores: 1 + ¾ of a half float's step at 1 (2⁻¹⁰), exact in single precision, and the
    /// mean of four of it is itself, so the box filter changes nothing and only the store to `rgba16float` rounds.
    const PROBE: f32 = 1.0 + 3.0 * (1.0 / 4096.0);

    /// `adapter`, `halfProbe` and, where the probe or `TONALITE_HALF_ROUNDING` says, `halfRounding`:
    /// "towardZero" (the probe came back 1) or "nearest" (1 + 2⁻¹⁰). Anything else leaves it out, the raw value
    /// in `halfProbe` for whoever reads the vector.
    pub fn describe(gpu: &Gpu, ingest: &Ingest) -> Result<Value, String> {
        let a = &gpu.adapter_info;
        let mut v = json!({
            "adapter": {
                "name": a.name,
                "vendor": a.vendor,
                "device": a.device,
                "backend": a.backend.to_str(),
                "driver": a.driver,
                "driverInfo": a.driver_info,
            },
        });
        let probe = half_probe(gpu, ingest)?;
        v["halfProbe"] = json!(probe);
        let measured = if probe == 1.0 {
            Some("towardZero")
        } else if probe == 1.0 + 1.0 / 1024.0 {
            Some("nearest")
        } else {
            None
        };
        let rounding = match std::env::var("TONALITE_HALF_ROUNDING") {
            Ok(s) if s == "towardZero" || s == "nearest" => Some(s),
            Ok(s) => return Err(format!("TONALITE_HALF_ROUNDING={s}: towardZero or nearest")),
            Err(_) => measured.map(str::to_string),
        };
        if let Some(r) = rounding {
            v["halfRounding"] = json!(r);
        }
        Ok(v)
    }

    /// A 2 × 2 picture of `PROBE` through the engine's own reduction to one pixel (`Ingest::downsample_and_read`:
    /// `ingest/downsample.wgsl`, which stores to `rgba16float`), read back: the half float this GPU made of it.
    fn half_probe(gpu: &Gpu, ingest: &Ingest) -> Result<f32, String> {
        use wgpu::util::DeviceExt;
        let data: Vec<u8> = std::iter::repeat_n(PROBE, 16).flat_map(f32::to_le_bytes).collect();
        let tex = gpu.device.create_texture_with_data(
            &gpu.queue,
            &wgpu::TextureDescriptor {
                label: Some("half probe"),
                size: wgpu::Extent3d { width: 2, height: 2, depth_or_array_layers: 1 },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba32Float,
                usage: wgpu::TextureUsages::TEXTURE_BINDING,
                view_formats: &[],
            },
            wgpu::util::TextureDataOrder::LayerMajor,
            &data,
        );
        let out = ingest.downsample_and_read(gpu, tex, 1).map_err(|e| e.to_string())?;
        if out.width != 1 || out.height != 1 {
            return Err(format!("the half probe came back {} × {}", out.width, out.height));
        }
        Ok(out.data[0])
    }
}
