// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! The pack case: what the server packs of an edit into the develop kernel's uniforms (`DevelopParams`, 688 bytes
//! since the Channels step's `sites`, and `MaskParams`, 1,696 bytes; S-44, S-68), for the phone's
//! `Develop/DevelopPack.swift` to be held to byte for byte. The channels' pass over the finished picture
//! (`ChannelParams`, 192 bytes; `client/channels.wgsl`, not among the phone's kernels) is written beside them where
//! the server packs it, for the record.
//!
//! The server's code run here: `params::pack_with` (crates/color/src/params/pack.rs) on each edit, with the camera
//! of formulas the camera-profile case uses, the synthetic black-and-white stock (crates/color/testdata) and the
//! synthetic colour stock's model (the slide case's, at side 17) provided, on a RAW or a developed file, for
//! Display P3. The vectors hold each edit as the server writes it (`EditParams` serialised: every field, so the phone
//! reads the server's own form), the source kind and the two uniforms' bytes in hex.
//!
//! The edits cover the tone and light, colour (white balance, saturation, vibrance, primaries, grading), the mixer
//! on the scene and after the tones, film with halation and grain per layer, a colour stock, black and white with a
//! film type and with a stock (developers, development, the alternative processes), a negative and presence, Clarity
//! before process version 14, mask layers of every kind the phone renders (and ones it doesn't, counted at no
//! weight), a developed file and the file's camera profile; the channels' tool on the photosites (alone and under
//! Primaries), on the finished picture with a background, and asked of a developed file.

use serde_json::{Value, json};
use tonality_color::params::{EditParams, Provided, pack_with};
use tonality_color::slide::stand_in_standards;
use tonality_color::stock::StockFile;
use tonality_color::{DisplaySpace, SourceKind};

use crate::common::option;

pub fn run(args: &[String]) -> Result<(String, Value), String> {
    let name = option(args, "--name").unwrap_or("edits").to_string();
    let camera = crate::camera_profile::synthetic();
    let profile = camera.profile.as_deref().ok_or("the synthetic camera carries no profile")?.clone();
    let mut plain = camera.clone();
    plain.profile = None;
    // The synthetic black-and-white stock, as the server's own tests read it.
    let stock_path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../reference-server/crates/color/testdata/synthetic-stock.json");
    let stock_bytes = std::fs::read(&stock_path).map_err(|e| format!("{}: {e}", stock_path.display()))?;
    let stock_file = StockFile::parse(&stock_bytes).map_err(|e| format!("{e:?}"))?;
    let stock = stock_file.model().ok_or("the synthetic stock has no black-and-white model")?;
    // The synthetic colour stock's model at the slide case's default side, so the phone builds the same from the
    // kept slide vectors.
    let (slide_id, slide_name, slide) = crate::slide::synthetic("synthetic")?;
    let (meter, reference) = stand_in_standards();
    let slide_profile = slide.profile_sized(&meter, &reference, 17);
    let slide_model = slide.model(&slide_id, &slide_name, &slide_profile);
    let with = Provided {
        model_masks: false,
        stock: Some(stock.clone()),
        slide: Some(slide_model.clone()),
        headroom: 0.0,
        opaque: false,
    };
    let mut out = vec![];
    for (label, source, edit) in edits(&stock.id, &slide_model.id) {
        let edit: EditParams =
            serde_json::from_value(edit.clone()).map_err(|e| format!("{label}: {e}"))?;
        let kind = match source {
            "raw" => SourceKind::Raw,
            _ => SourceKind::Developed,
        };
        let packed = pack_with(&edit, &camera, kind, DisplaySpace::DisplayP3, &with);
        out.push(json!({
            "name": label,
            "source": source,
            "edit": serde_json::to_value(&edit).map_err(|e| e.to_string())?,
            "params": hex(&packed.uniform),
            "masks": hex(bytemuck::bytes_of(&packed.masks)),
            "maskCount": packed.masks.count,
            "monoLut": !packed.mono_lut.is_empty(),
            "slideExposure": !packed.slide_exposure.is_empty(),
            "profilePass": packed.profile.is_some(),
            "channels": packed.channels.as_deref().map(hex),
        }));
    }
    Ok((
        name,
        json!({
            "code": ["crates/color/src/params/pack.rs", "crates/color/src/params.rs", "crates/color/src/camera.rs"],
            "display": "display-p3",
            "camera": plain,
            "profile": crate::camera_profile::written(&profile),
            "stock": stock.id,
            "slide": slide_model.id,
            "slideSide": slide_model.side,
            "edits": out,
        }),
    ))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// The edits, each with a name and its source kind, in the server's JSON form. Every one states its process version:
/// one left out is read as 11, before the cameras' points, which the phone never renders.
fn edits(stock: &str, slide: &str) -> Vec<(&'static str, &'static str, Value)> {
    let base = |more: Value| {
        let mut v = json!({ "processVersion": 14 });
        v.as_object_mut().unwrap().extend(more.as_object().cloned().unwrap_or_default());
        v
    };
    let mixer = json!({
        "red": { "hue": 20, "saturation": 30, "luminance": -10 },
        "orange": { "hue": -15, "saturation": 0, "luminance": 25 },
        "green": { "hue": 0, "saturation": -40, "luminance": 0 },
        "blue": { "hue": 60, "saturation": 15, "luminance": -30 },
        "magenta": { "hue": -100, "saturation": 100, "luminance": 100 }
    });
    let masks = json!([
        {
            "mask": "brush", "exposure": 1.2, "contrast": 30, "saturation": -20, "temperature": 25, "tint": -10,
            "whites": 20, "blacks": -15, "amount": 80,
            "curve": [[0, 0], [0.25, 0.2], [0.75, 0.85], [1, 1]],
            "mixer": { "red": { "hue": 10, "saturation": 20, "luminance": 0 } },
            "strokes": [{ "radius": 0.1, "feather": 0.5, "flow": 1, "points": [[0.3, 0.3], [0.6, 0.6]] }]
        },
        {
            "mask": "gradient", "invert": true, "exposure": -0.8, "whites": -30,
            "gradient": { "kind": "linear", "from": [0.5, 0.2], "to": [0.5, 0.7] }
        },
        {
            "mask": "color", "saturation": 35, "contrast": -25, "amount": 60,
            "color": { "hue": 200, "width": 50, "saturation": [10, 70], "feather": 12, "uniformityHue": 40, "uniformitySaturation": 65 }
        },
        {
            "mask": "gradient", "exposure": 0.5, "temperature": -60, "tint": 40,
            "gradient": { "kind": "radial", "centre": [0.4, 0.5], "axes": [0.3, 0.2], "angle": 20, "feather": 60 }
        },
        { "mask": "subject", "exposure": 1 },
        {
            "mask": "color", "exposure": 0.7,
            "color": { "hue": 30, "width": 40, "saturation": [8, 60], "feather": 10, "within": "skin" }
        },
        { "mask": "brush", "exposure": 7, "temperature": 100, "tint": -100, "blacks": 100, "whites": 100, "amount": 100, "invert": true },
        { "mask": "color", "exposure": -0.3, "color": { "hue": 400, "uniformityHue": 20 } }
    ]);
    vec![
        ("defaults", "raw", base(json!({}))),
        (
            "tone and light",
            "raw",
            base(json!({
                "exposure": { "ev": 0.7 },
                "tone": {
                    "blackEv": -7.1, "whiteEv": 4.03, "contrast": 1.35, "highlights": -40, "shadows": 25,
                    "curve": [[0, 0], [0.3, 0.25], [1, 1]], "perChannel": 60, "toWhite": 30, "gamutMap": 80
                }
            })),
        ),
        (
            "colour",
            "raw",
            base(json!({
                "whiteBalance": { "mode": "custom", "temperatureK": 4200, "tint": 12 },
                "saturation": 20, "vibrance": -15,
                "primaries": { "redHue": 30, "greenSaturation": -20, "blueHue": -10 },
                "colorGrading": {
                    "shadows": { "hue": 210, "saturation": 30, "luminance": -10 },
                    "midtones": { "hue": 45, "saturation": 15, "luminance": 0 },
                    "highlights": { "hue": 330, "saturation": 50, "luminance": 20 },
                    "global": { "hue": 90, "saturation": 5, "luminance": 5 },
                    "blending": 70, "balance": 20
                }
            })),
        ),
        (
            "mixer on the scene",
            "raw",
            base(json!({ "mixer": { "red": mixer["red"], "orange": mixer["orange"], "green": mixer["green"], "blue": mixer["blue"], "magenta": mixer["magenta"], "scene": true } })),
        ),
        ("mixer after the tones", "raw", base(json!({ "mixer": mixer }))),
        (
            "film",
            "raw",
            base(json!({
                "exposure": { "ev": -0.5 },
                "film": { "amount": 80, "interlayer": 60, "halation": 35 },
                "grain": { "amount": 55, "size": 30, "layered": true }
            })),
        ),
        (
            "film, a colour stock",
            "raw",
            base(json!({
                "tone": { "blackEv": -8.6, "whiteEv": 3.23, "contrast": 1.1 },
                "film": { "stock": slide, "light": "daylight", "amount": 70, "halation": 20 },
                "grain": { "amount": 30, "size": 50, "layered": true }
            })),
        ),
        (
            "black and white",
            "raw",
            base(json!({
                "monochrome": { "film": "orthochromatic", "filter": "yellow", "light": "tungsten", "developer": "acutance", "development": 1 },
                "grain": { "amount": 60, "size": 70 },
                "film": { "amount": 100, "halation": 50 }
            })),
        ),
        (
            "black and white, a stock",
            "raw",
            base(json!({
                "tone": { "blackEv": -7.4, "whiteEv": 3.63 },
                "monochrome": { "film": stock, "filter": "red", "light": "daylight", "developer": "staining", "development": -1, "process": "cyanotype" },
                "grain": { "amount": 40, "size": 50 }
            })),
        ),
        (
            "tintype",
            "raw",
            base(json!({
                "monochrome": { "film": "panchromatic", "filter": "none", "light": "white-balance", "developer": "compensating", "development": 0.5, "process": "tintype" },
                "grain": { "amount": 0, "size": 50 }
            })),
        ),
        (
            "negative and presence",
            "raw",
            base(json!({
                "negative": { "base": [0.8, 0.6, 0.5], "gamma": 0.7 },
                "presence": { "texture": 30, "clarity": -20, "dehaze": 15 }
            })),
        ),
        (
            "clarity before 14",
            "raw",
            json!({ "processVersion": 13, "presence": { "texture": 10, "clarity": 40, "dehaze": -10 } }),
        ),
        (
            "highlights below zero",
            "raw",
            base(json!({ "tone": { "highlights": -60, "shadows": -30, "contrast": 0.3 }, "presence": { "dehaze": 25 } })),
        ),
        ("masks", "raw", base(json!({ "exposure": { "ev": 0.3 }, "tone": { "blackEv": -7.7, "whiteEv": 3.83 }, "masks": masks }))),
        (
            "masks on a stock",
            "raw",
            base(json!({
                "monochrome": { "film": stock, "filter": "none", "light": "daylight", "developer": "standard", "development": 0 },
                "masks": [
                    { "mask": "brush", "blacks": 40, "whites": -20, "exposure": 0.4 },
                    { "mask": "brush", "contrast": 50 }
                ]
            })),
        ),
        (
            "developed",
            "developed",
            base(json!({
                "exposure": { "ev": 1.5 },
                "tone": { "blackEv": -7.4, "whiteEv": 4.23, "contrast": 1.2, "highlights": 20, "perChannel": 60, "gamutMap": 80 },
                "negative": { "base": [0.8, 0.6, 0.5], "gamma": 0.7 },
                "film": { "amount": 80, "halation": 30 },
                "grain": { "amount": 50, "size": 50, "layered": true },
                "mixer": { "red": mixer["red"], "scene": true },
                "masks": masks
            })),
        ),
        (
            "black and white, developed",
            "developed",
            base(json!({
                "monochrome": { "film": stock, "filter": "yellow", "light": "daylight", "developer": "fine-grain", "development": 2, "process": "cyanotype" },
                "grain": { "amount": 40, "size": 50 },
                "masks": [{ "mask": "brush", "blacks": 40, "exposure": 0.4 }]
            })),
        ),
        (
            "the file's profile",
            "raw",
            base(json!({
                "cameraProfile": "file",
                "whiteBalance": { "mode": "custom", "temperatureK": 3800, "tint": -5 },
                "exposure": { "ev": 0.4 },
                "primaries": { "redSaturation": 25 }
            })),
        ),
        (
            "channels on the photosites",
            "raw",
            base(json!({
                "exposure": { "ev": 0.5 },
                "whiteBalance": { "mode": "custom", "temperatureK": 4800, "tint": 8 },
                "channels": { "red": "blue", "blue": "red", "stage": "photosites" }
            })),
        ),
        (
            "channels on the photosites, under primaries",
            "raw",
            base(json!({
                "primaries": { "redHue": 30, "greenSaturation": -20, "blueHue": -10 },
                "channels": { "alpha": "red", "red": "alpha", "off": ["green"], "stage": "photosites", "fill": false }
            })),
        ),
        (
            "channels on the picture, a background",
            "raw",
            base(json!({
                "channels": {
                    "green": "red", "red": "green", "off": ["alpha"],
                    "background": { "hue": 200, "saturation": 60, "luminance": 40 }
                }
            })),
        ),
        (
            "channels asked of a developed file's photosites",
            "developed",
            base(json!({ "exposure": { "ev": 0.3 }, "channels": { "red": "blue", "blue": "red", "stage": "photosites" } })),
        ),
    ]
}
