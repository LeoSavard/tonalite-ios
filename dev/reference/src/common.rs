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
