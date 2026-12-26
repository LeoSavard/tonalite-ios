// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! The whole develop pass (the server's `shaders/client/develop.wgsl` with everything it requires), for the phone's
//! `Develop.apply` to be held to: the owner's ask of 2026-12-22 that the two pipelines agree in ΔE on every step, kept
//! as a test rather than measured once (docs/DESIGN.md, "Checked against the server's shaders (2026-12-08)").
//!
//! No Rust function computes the pass: it is the shader, so this case needs the harness built with its `gpu` feature
//! and renders through `tonality_engine::DevelopPass` on this machine's GPU (`--gpu`, as the slide case does), one
//! pixel a sample, a row of them. A fixed set of linear Rec. 2020 colours (`samples`: black, a grey ramp over fifteen
//! stops, eighteen hues at three strengths over nine stops, some beyond Display P3, a few with a negative channel) is
//! the camera RGB of a camera whose matrix is Rec. 2020's (so camera RGB is the working image the phone develops),
//! uploaded as the half-precision texture the pass reads; the vectors hold it as that texture holds it.
//!
//! Each edit is the server's own `EditParams` at process version 14, written into the vectors as its JSON (the phone's
//! test reads it through its own translation, `ServerEdit` → `EditRecipe`), packed by the server's `pack_with` and
//! rendered with Display P3 out: what the vectors hold for each sample is the pass's output, display-linear Display P3,
//! clamped to it, in half precision (the pass writes RGBA16F). Between them the edits move every control the phone
//! renders, in groups (`--group`, one file each): the tone map, the pad and the output; white balance, the light
//! controls, Texture, Clarity and Dehaze; the mixer, Vibrance, Saturation, the primaries, colour grading and mask
//! layers; film rendering, negatives and grain; black and white, its filters, lights, developers, processes and a
//! stock; a developed file's rendering of all of it; the channels' tool on the
//! photosites and on the finished picture, over a colour and over nothing (`opacity`, the pass's alpha); and the
//! global white balance alone (`balance`), on the one group whose camera is a real one's shape: the camera-profile
//! case's synthetic camera (two calibrations, as-shot multipliers that aren't 1, a baseline exposure; its profile
//! left out), so that the phone's white balance is measured as a camera's and not as the identity's. The samples are
//! that camera's RGB there, and the file carries the camera (`camera`: the server's `CameraColor` JSON) for the
//! phone to make its working image from, as its decoder would.
//!
//! What the pass reads of the whole frame is given, the same to both sides, in place of maps made from a real picture:
//! Texture and Clarity's map holds `MODELS` in turn (sample i reads entry i mod n; the first is the identity, a = 1,
//! b = 0: no detail), Dehaze's map `HAZE_MODELS` with one airlight, the density map (a developer's adjacency, colour
//! film's halation) `AROUND`, and a mask layer's texture its weights `WEIGHTS`. Grain is drawn at the sample's column
//! of a frame `GRAIN_FRAME` pixels across (`MaskParams::frame`, as a tile of it), so its two octaves are larger than a
//! pixel; the pass then reads its maps one texel per ceil(4000 / 1024) pixels (`map_texel`), so a grain edit is given
//! none (`maps` false), and a developer's adjacency under grain is read nowhere on either side. The server's one CPU mirror of a stage of the pass, `params::light_stops`, is written beside the GPU's result
//! where the light controls move (`cpu.lightStops`); the rest of the pass has none, and the GPU is the vector.
//!
//!   tonalite-reference develop --group tone|light|colour|film|mono|developed|channels|balance [--name <name>] --gpu <out.json>

use serde_json::Value;

use crate::common::option;

pub const GROUPS: [&str; 8] = ["tone", "light", "colour", "film", "mono", "developed", "channels", "balance"];

pub fn run(args: &[String]) -> Result<(String, Value), String> {
    let group = option(args, "--group").unwrap_or("tone");
    if !GROUPS.contains(&group) {
        return Err(format!("--group {group}: one of {}", GROUPS.join(", ")));
    }
    if !args.iter().any(|a| a == "--gpu") {
        return Err("develop needs --gpu: no Rust function computes the whole pass, only the shader".into());
    }
    let name = option(args, "--name").unwrap_or(group).to_string();
    gpu::render(group).map(|body| (name, body))
}

#[cfg(not(feature = "gpu"))]
mod gpu {
    pub fn render(_: &str) -> Result<serde_json::Value, String> {
        Err("--gpu needs the harness built with its `gpu` feature".into())
    }
}

#[cfg(feature = "gpu")]
mod gpu {
    use serde_json::{Value, json};
    use tonality_color::camera::{self, Calibration, CameraColor};
    use tonality_color::channels::{Backdrop, Channel, ChannelStage, Channels};
    use tonality_color::mat;
    use tonality_color::params::{
        ColorGrading, DevelopParams, EditParams, Exposure, Film, GradeWheel, Grain, MaskAdjustment, Mixer, MixerBand,
        Monochrome, Negative, PROCESS_VERSION, Presence, Primaries, Provided, Tone, WhiteBalance, WhiteBalanceMode,
        light_stops,
    };
    use tonality_color::stock::StockFile;
    use tonality_color::{DisplaySpace, SourceKind};
    use tonality_engine::{DevelopPass, Gpu, Masks, RgbaF32};
    use wgpu::util::DeviceExt;

    use crate::common::{colours, hsv_to_rgb, short, uniform_matrix};

    fn e<E: std::fmt::Display>(x: E) -> String {
        x.to_string()
    }

    /// Texture and Clarity's map at sample i: entry i mod n, each the texture band's (a, b), the edge-preserving
    /// band's and the wide band's. The identity first (no detail: Highlights below zero then reads the pixel itself),
    /// then the local-contrast case's models.
    const MODELS: [[f32; 6]; 4] = [
        [1.0, 0.0, 1.0, 0.0, 1.0, 0.0],
        [0.95, -0.1, 0.85, -0.4, 0.75, -0.8],
        [0.6, -1.2, 0.3, -2.9, 0.2, -3.6],
        [0.99, 0.02, 0.9, 0.3, 0.5, 1.1],
    ];
    /// Dehaze's transmission model at sample i (t = a·log₂Y + b, clamped), and the airlight: white-balanced, before
    /// exposure, as the haze map holds it.
    const HAZE_MODELS: [[f32; 2]; 4] = [[0.08, 0.6], [0.0, 0.5], [0.15, 0.95], [-0.05, 0.3]];
    const AIR: [f32; 3] = [0.8, 0.85, 0.95];
    /// The density map at sample i: black and white's log exposure around the pixel, in stops from grey, or colour
    /// film's red light around it, linear; held in half precision.
    const AROUND: [f32; 5] = [0.05, 0.3, 0.7, 1.2, 2.0];
    /// Each mask layer's weight at sample i (layer k reads cycle k), held in half precision.
    const WEIGHTS: [&[f32]; 2] = [&[0.0, 0.15, 0.35, 0.5, 0.65, 0.85, 1.0], &[1.0, 0.8, 0.6, 0.4, 0.2, 0.0]];
    /// The frame grain is drawn on, pixels across: the sample row is its first row.
    const GRAIN_FRAME: u32 = 4000;

    /// The scene colours: black; a grey ramp from twelve stops under grey to three over, by half stops; eighteen hues
    /// at three strengths over nine stops (middle grey −5 to +3), the strongest beyond Display P3; a few more beyond
    /// it; and colours with a negative channel, which the ingest's fill can leave and the pass clamps where it must.
    fn samples() -> Vec<[f32; 3]> {
        let mut out = vec![[0.0; 3]];
        for k in -24..=6 {
            out.push([(0.18 * 2f64.powf(k as f64 / 2.0)) as f32; 3]);
        }
        for h in 0..18 {
            for s in [0.3, 0.7, 1.0] {
                for j in -5..=3 {
                    out.push(hsv_to_rgb(h as f64 / 3.0, s, 0.18 * 2f64.powi(j)).map(|v| v as f32));
                }
            }
        }
        for c in [[0.0, 0.4, 0.0], [0.0, 0.0, 0.3], [0.8, 0.0, 0.02], [0.02, 0.9, 0.6]] {
            out.push(c);
        }
        for c in [
            [0.3, -0.02, 0.1], [-0.05, 0.2, 0.4], [0.5, 0.3, -0.1], [-0.01, -0.01, 0.2], [1.6, -0.3, 0.05],
            [-0.2, -0.3, -0.1],
        ] {
            out.push(c);
        }
        out
    }

    /// One edit of a group: its label, whether the source is a developed file, the server's edit, and what the
    /// render is given beside it (the frame grain is drawn on; the black-and-white stock the edit names).
    struct Spec {
        label: &'static str,
        developed: bool,
        edit: EditParams,
        frame: Option<u32>,
        stock: bool,
    }

    fn raw(label: &'static str, edit: EditParams) -> Spec {
        Spec { label, developed: false, edit, frame: None, stock: false }
    }

    fn developed(label: &'static str, edit: EditParams) -> Spec {
        Spec { label, developed: true, edit, frame: None, stock: false }
    }

    fn base() -> EditParams {
        let mut e = EditParams::default();
        e.process_version = PROCESS_VERSION;
        e
    }

    fn custom_white(temperature_k: f64, tint: f64) -> WhiteBalance {
        WhiteBalance { mode: WhiteBalanceMode::Custom, temperature_k, tint }
    }

    fn band(hue: f64, saturation: f64, luminance: f64) -> MixerBand {
        MixerBand { hue, saturation, luminance }
    }

    fn mixer(scene: bool) -> Mixer {
        Mixer {
            red: band(40.0, 30.0, 0.0),
            orange: band(0.0, 0.0, -40.0),
            yellow: band(-60.0, 0.0, 0.0),
            green: band(0.0, 80.0, 0.0),
            aqua: band(0.0, 0.0, 50.0),
            blue: band(50.0, -50.0, 0.0),
            purple: band(0.0, 100.0, 0.0),
            magenta: band(-100.0, 0.0, -100.0),
            scene,
        }
    }

    fn wheel(hue: f64, saturation: f64, luminance: f64) -> GradeWheel {
        GradeWheel { hue, saturation, luminance }
    }

    fn grading() -> ColorGrading {
        ColorGrading {
            shadows: wheel(220.0, 50.0, 0.0),
            midtones: wheel(40.0, 30.0, 10.0),
            highlights: wheel(60.0, 40.0, 0.0),
            global: wheel(300.0, 10.0, -10.0),
            blending: 70.0,
            balance: 20.0,
        }
    }

    fn mono(film: &str, filter: &str) -> Monochrome {
        Monochrome { film: film.into(), filter: filter.into(), ..Default::default() }
    }

    fn grain(amount: f64, size: f64, layered: bool) -> Grain {
        Grain { amount, size, layered }
    }

    /// Blacks and Whites as the sliders read, into the stored points (the web's `edit-view.ts`).
    fn tone(blacks: f64, whites: f64) -> Tone {
        Tone { black_ev: -8.0 - blacks / 100.0 * 3.0, white_ev: 3.63 - whites / 100.0 * 2.0, ..Default::default() }
    }

    fn s_curve() -> Vec<[f64; 2]> {
        vec![[0.0, 0.0], [0.25, 0.18], [0.75, 0.85], [1.0, 1.0]]
    }

    fn lift_curve() -> Vec<[f64; 2]> {
        vec![[0.0, 0.1], [0.5, 0.55], [1.0, 0.9]]
    }

    /// The edits of a group, each moving controls the others leave alone. `as_shot` is the group's camera's white,
    /// as `pack_with` resolves it for an edit at as-shot, for the white balance edits that move from it.
    fn specs(group: &str, as_shot: (f64, f64)) -> Vec<Spec> {
        match group {
            "tone" => vec![
                raw("default", base()),
                raw("exposure+1.5", EditParams { exposure: Exposure { ev: 1.5 }, ..base() }),
                raw("exposure-2", EditParams { exposure: Exposure { ev: -2.0 }, ..base() }),
                raw("blacks+60-whites-50", EditParams { tone: tone(60.0, -50.0), ..base() }),
                raw("blacks-100-whites+100", EditParams { tone: tone(-100.0, 100.0), ..base() }),
                raw("curve-s", EditParams { tone: Tone { curve: s_curve(), ..Default::default() }, ..base() }),
                raw("curve-lift", EditParams { tone: Tone { curve: lift_curve(), ..Default::default() }, ..base() }),
                raw("pad-0-clip", EditParams {
                    tone: Tone { per_channel: 0.0, to_white: 0.0, gamut_map: 0.0, ..Default::default() },
                    ..base()
                }),
                raw("pad-100", EditParams {
                    tone: Tone { per_channel: 100.0, to_white: 100.0, gamut_map: 100.0, ..Default::default() },
                    ..base()
                }),
                raw("gamut-50", EditParams { tone: Tone { gamut_map: 50.0, ..Default::default() }, ..base() }),
            ],
            "light" => vec![
                raw("white-balance-3200", EditParams { white_balance: custom_white(3200.0, 0.0), ..base() }),
                raw("white-balance-7500-tint+40", EditParams { white_balance: custom_white(7500.0, 40.0), ..base() }),
                raw("tint-60", EditParams { white_balance: custom_white(5500.0, -60.0), ..base() }),
                raw("highlights-100", EditParams { tone: Tone { highlights: -100.0, ..Default::default() }, ..base() }),
                raw("highlights-50-shadows+70", EditParams {
                    tone: Tone { highlights: -50.0, shadows: 70.0, ..Default::default() },
                    ..base()
                }),
                raw("highlights+60-shadows-60", EditParams {
                    tone: Tone { highlights: 60.0, shadows: -60.0, ..Default::default() },
                    ..base()
                }),
                raw("contrast+100", EditParams { tone: Tone { contrast: 2.0, ..Default::default() }, ..base() }),
                raw("contrast-70-shadows+100", EditParams {
                    tone: Tone { contrast: 0.3, shadows: 100.0, ..Default::default() },
                    ..base()
                }),
                raw("texture+60-clarity+40", EditParams {
                    presence: Some(Presence { texture: 60.0, clarity: 40.0, dehaze: 0.0 }),
                    ..base()
                }),
                raw("texture-80-clarity-100", EditParams {
                    presence: Some(Presence { texture: -80.0, clarity: -100.0, dehaze: 0.0 }),
                    ..base()
                }),
                raw("clarity+100", EditParams {
                    presence: Some(Presence { texture: 0.0, clarity: 100.0, dehaze: 0.0 }),
                    ..base()
                }),
                // An edit saved before process version 14 keeps the Clarity it was made with.
                raw("clarity+60-v13", EditParams {
                    process_version: 13,
                    presence: Some(Presence { texture: 0.0, clarity: 60.0, dehaze: 0.0 }),
                    ..base()
                }),
                raw("dehaze+70", EditParams {
                    presence: Some(Presence { texture: 0.0, clarity: 0.0, dehaze: 70.0 }),
                    ..base()
                }),
                raw("dehaze-60", EditParams {
                    presence: Some(Presence { texture: 0.0, clarity: 0.0, dehaze: -60.0 }),
                    ..base()
                }),
            ],
            "colour" => vec![
                raw("mixer-scene", EditParams { mixer: mixer(true), ..base() }),
                raw("mixer-oklab", EditParams { mixer: mixer(false), ..base() }),
                raw("vibrance+70", EditParams { vibrance: 70.0, ..base() }),
                raw("vibrance-60", EditParams { vibrance: -60.0, ..base() }),
                raw("saturation+60", EditParams { saturation: 60.0, ..base() }),
                raw("saturation-80", EditParams { saturation: -80.0, ..base() }),
                raw("primaries", EditParams {
                    primaries: Some(Primaries {
                        red_hue: 50.0,
                        red_saturation: -40.0,
                        green_hue: -30.0,
                        green_saturation: 60.0,
                        blue_hue: 20.0,
                        blue_saturation: -20.0,
                    }),
                    ..base()
                }),
                raw("grading", EditParams { color_grading: Some(grading()), ..base() }),
                raw("grading-balance-50-blend-0", EditParams {
                    color_grading: Some(ColorGrading {
                        shadows: wheel(30.0, 80.0, -30.0),
                        midtones: wheel(150.0, 20.0, 0.0),
                        highlights: wheel(265.0, 100.0, 40.0),
                        global: wheel(0.0, 0.0, 0.0),
                        blending: 0.0,
                        balance: -50.0,
                    }),
                    ..base()
                }),
                // Two brush layers: one with the light and the tone map's points, one inverted with a curve and a
                // mixer band at part of its amount.
                raw("masks-light", EditParams {
                    masks: vec![
                        MaskAdjustment {
                            mask: "brush".into(),
                            exposure: 1.0,
                            contrast: 40.0,
                            saturation: -30.0,
                            whites: 30.0,
                            blacks: -20.0,
                            ..Default::default()
                        },
                        MaskAdjustment {
                            mask: "brush".into(),
                            invert: true,
                            amount: 60.0,
                            exposure: -0.7,
                            saturation: 50.0,
                            curve: s_curve(),
                            mixer: Mixer { blue: band(0.0, 60.0, -30.0), ..Default::default() },
                            ..Default::default()
                        },
                    ],
                    ..base()
                }),
                // A layer's own white: temperature and tint alone, so the two sides' way of moving it is seen apart.
                raw("masks-white", EditParams {
                    masks: vec![MaskAdjustment {
                        mask: "brush".into(),
                        temperature: 60.0,
                        tint: -40.0,
                        ..Default::default()
                    }],
                    ..base()
                }),
            ],
            "film" => vec![
                raw("negative", EditParams {
                    negative: Some(Negative { base: [0.85, 0.6, 0.45], gamma: 0.65 }),
                    ..base()
                }),
                raw("film-100", EditParams { film: Some(Film::default()), ..base() }),
                raw("film-60-interlayer-100", EditParams {
                    film: Some(Film { amount: 60.0, interlayer: 100.0, ..Default::default() }),
                    ..base()
                }),
                raw("film-halation-80", EditParams {
                    film: Some(Film { halation: 80.0, ..Default::default() }),
                    ..base()
                }),
                Spec { frame: Some(GRAIN_FRAME), ..raw("grain-80", EditParams { grain: Some(grain(80.0, 50.0, false)), ..base() }) },
                Spec {
                    frame: Some(GRAIN_FRAME),
                    ..raw("grain-100-size-100-layered-film", EditParams {
                        film: Some(Film::default()),
                        grain: Some(grain(100.0, 100.0, true)),
                        ..base()
                    })
                },
            ],
            "mono" => vec![
                raw("mono-panchromatic", EditParams { monochrome: Some(mono("panchromatic", "none")), ..base() }),
                raw("mono-orthochromatic-yellow", EditParams {
                    monochrome: Some(mono("orthochromatic", "yellow")),
                    ..base()
                }),
                raw("mono-blue-sensitive-tungsten", EditParams {
                    monochrome: Some(Monochrome { light: "tungsten".into(), ..mono("blue-sensitive", "none") }),
                    ..base()
                }),
                raw("mono-extended-green-white-balance", EditParams {
                    white_balance: custom_white(4000.0, 0.0),
                    monochrome: Some(Monochrome {
                        light: "white-balance".into(),
                        ..mono("panchromatic-extended", "green")
                    }),
                    ..base()
                }),
                raw("mono-fine-grain-n-1", EditParams {
                    monochrome: Some(Monochrome {
                        developer: "fine-grain".into(),
                        development: -1.0,
                        ..mono("panchromatic", "orange")
                    }),
                    ..base()
                }),
                raw("mono-acutance-n+2", EditParams {
                    monochrome: Some(Monochrome {
                        developer: "acutance".into(),
                        development: 2.0,
                        ..mono("panchromatic", "none")
                    }),
                    ..base()
                }),
                Spec {
                    frame: Some(GRAIN_FRAME),
                    ..raw("mono-compensating-grain", EditParams {
                        monochrome: Some(Monochrome { developer: "compensating".into(), ..mono("panchromatic", "red") }),
                        grain: Some(grain(60.0, 50.0, false)),
                        ..base()
                    })
                },
                Spec {
                    frame: Some(GRAIN_FRAME),
                    ..raw("mono-staining-grain", EditParams {
                        monochrome: Some(Monochrome { developer: "staining".into(), ..mono("panchromatic", "none") }),
                        grain: Some(grain(60.0, 50.0, false)),
                        ..base()
                    })
                },
                raw("mono-cyanotype", EditParams {
                    monochrome: Some(Monochrome { process: "cyanotype".into(), ..mono("panchromatic", "none") }),
                    ..base()
                }),
                raw("mono-tintype", EditParams {
                    monochrome: Some(Monochrome { process: "tintype".into(), ..mono("blue-sensitive", "none") }),
                    ..base()
                }),
                // The server's synthetic stock, given to the packer as an install's file would be.
                Spec {
                    stock: true,
                    ..raw("mono-stock", EditParams {
                        monochrome: Some(mono(SYNTHETIC_STOCK_ID, "red")),
                        tone: tone(20.0, 0.0),
                        ..base()
                    })
                },
            ],
            "developed" => vec![
                developed("developed-default", base()),
                developed("developed-exposure+1.2", EditParams { exposure: Exposure { ev: 1.2 }, ..base() }),
                developed("developed-exposure-1-blacks+50-whites-40", EditParams {
                    exposure: Exposure { ev: -1.0 },
                    tone: tone(50.0, -40.0),
                    ..base()
                }),
                developed("developed-light", EditParams {
                    tone: Tone { highlights: -50.0, shadows: 50.0, contrast: 1.4, ..Default::default() },
                    ..base()
                }),
                developed("developed-curve", EditParams {
                    tone: Tone { curve: s_curve(), ..Default::default() },
                    ..base()
                }),
                developed("developed-mixer-vibrance-saturation", EditParams {
                    mixer: mixer(true),
                    vibrance: 50.0,
                    saturation: 30.0,
                    ..base()
                }),
                developed("developed-white-balance-grading", EditParams {
                    white_balance: custom_white(4500.0, 20.0),
                    color_grading: Some(grading()),
                    ..base()
                }),
                Spec {
                    frame: Some(GRAIN_FRAME),
                    ..developed("developed-mono-grain", EditParams {
                        monochrome: Some(mono("panchromatic", "none")),
                        grain: Some(grain(70.0, 50.0, false)),
                        ..base()
                    })
                },
                developed("developed-texture-clarity", EditParams {
                    presence: Some(Presence { texture: 50.0, clarity: 80.0, dehaze: 0.0 }),
                    ..base()
                }),
                // Film rendering and a negative are a RAW's: a developed file is a picture already, and both are to
                // leave it alone.
                developed("developed-film-negative", EditParams {
                    film: Some(Film::default()),
                    negative: Some(Negative { base: [0.85, 0.6, 0.45], gamma: 0.65 }),
                    ..base()
                }),
            ],
            "channels" => {
                let swapped = Channels { red: Channel::Blue, blue: Channel::Red, ..Default::default() };
                let sites = Channels { stage: ChannelStage::Photosites, ..swapped.clone() };
                let blue = Backdrop { hue: 250.0, saturation: 70.0, luminance: 40.0 };
                let on = |c: Channels| EditParams { channels: Some(c), ..base() };
                vec![
                    raw("channels-picture", on(swapped.clone())),
                    raw("channels-picture-green-off", on(Channels { off: vec![Channel::Green], ..swapped.clone() })),
                    raw("channels-picture-alpha-red-clear", on(Channels {
                        alpha: Channel::Red,
                        red: Channel::Alpha,
                        fill: false,
                        ..Default::default()
                    })),
                    raw("channels-picture-alpha-green-blue-behind", on(Channels {
                        alpha: Channel::Green,
                        green: Channel::Alpha,
                        background: blue,
                        ..Default::default()
                    })),
                    raw("channels-sites", on(sites.clone())),
                    raw("channels-sites-white-balance-dehaze-mono", EditParams {
                        white_balance: custom_white(3600.0, 15.0),
                        presence: Some(Presence { texture: 20.0, clarity: 30.0, dehaze: 50.0 }),
                        monochrome: Some(mono("panchromatic", "none")),
                        ..on(sites.clone())
                    }),
                    raw("channels-sites-alpha-green-clear", EditParams {
                        white_balance: custom_white(7000.0, -10.0),
                        ..on(Channels { alpha: Channel::Green, green: Channel::Alpha, fill: false, ..sites.clone() })
                    }),
                    // A developed file has no photosites: its finished picture's channels change places.
                    developed("developed-channels-sites", on(Channels { background: blue, ..sites })),
                ]
            }
            // The global white balance alone, from the camera's own white: the temperature 1500 K either way, the
            // tint 20 either way, and both at once. The as-shot edit is the group's base, the camera's own rendering.
            "balance" => {
                let (t, tint) = as_shot;
                let white = |dt: f64, dtint: f64| EditParams { white_balance: custom_white(t + dt, tint + dtint), ..base() };
                vec![
                    raw("balance-as-shot", base()),
                    raw("balance-temperature-1500", white(-1500.0, 0.0)),
                    raw("balance-temperature+1500", white(1500.0, 0.0)),
                    raw("balance-tint+20", white(0.0, 20.0)),
                    raw("balance-tint-20", white(0.0, -20.0)),
                    raw("balance-temperature+1500-tint-20", white(1500.0, -20.0)),
                ]
            }
            _ => vec![],
        }
    }

    /// The id of the server's synthetic black-and-white stock (`crates/color/testdata/synthetic-stock.json`), which the
    /// phone's tests keep as it is.
    const SYNTHETIC_STOCK_ID: &str = "tonality-synthetic";

    fn synthetic_stock() -> Result<tonality_color::stock::StockModel, String> {
        let path = "../reference-server/crates/color/testdata/synthetic-stock.json";
        let here = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(path);
        let bytes = std::fs::read(&here).map_err(|e| format!("{}: {e}", here.display()))?;
        let file = StockFile::parse(&bytes).map_err(|e| format!("{e:?}"))?;
        if file.id != SYNTHETIC_STOCK_ID {
            return Err(format!("the synthetic stock is {}, not {SYNTHETIC_STOCK_ID}", file.id));
        }
        file.model().ok_or("the synthetic stock is not black and white".into())
    }

    /// A single-precision number as the half-precision texture holds it.
    fn held(v: f32) -> f32 {
        half::f16::from_f32(v).to_f32()
    }

    /// A texture of RGBA32F texels, `layers` deep, bindable and copied from (the pass copies the maps into its array).
    fn f32_texture(gpu: &Gpu, label: &str, width: u32, layers: u32, data: &[f32]) -> wgpu::Texture {
        gpu.device.create_texture_with_data(
            &gpu.queue,
            &wgpu::TextureDescriptor {
                label: Some(label),
                size: wgpu::Extent3d { width, height: 1, depth_or_array_layers: layers },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba32Float,
                usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_SRC,
                view_formats: &[],
            },
            wgpu::util::TextureDataOrder::LayerMajor,
            bytemuck::cast_slice(data),
        )
    }

    /// A row of RGBA16F texels, each `f(i)` in every channel.
    fn row16(gpu: &Gpu, width: u32, f: impl Fn(usize) -> f32) -> wgpu::Texture {
        let data = (0..width as usize).flat_map(|i| [f(i), f(i), f(i), 1.0]).collect();
        tonality_engine::upload_rgba16(gpu, &RgbaF32 { width, height: 1, data })
    }

    pub fn render(group: &str) -> Result<Value, String> {
        // A camera whose matrix is Rec. 2020's: its neutral is D65, its multipliers 1, no baseline to add; so the
        // samples are the working image itself. The `balance` group's camera is the camera-profile case's synthetic
        // one without its profile: two calibrations, multipliers that aren't 1, a baseline of its own; the samples are
        // its camera RGB, and the phone makes its working image of them as its decoder does (`proxyMatrix`).
        let camera = if group == "balance" {
            CameraColor { profile: None, ..crate::camera_profile::synthetic() }
        } else {
            CameraColor {
                as_shot_mul: [1.0; 3],
                calibrations: vec![Calibration { temperature_k: 6504.0, xyz_to_camera: mat::XYZ_TO_REC2020 }],
                baseline_exposure: Some(0.0),
                profile: None,
            }
        };
        // The camera's own white as the packer resolves it for an edit at as-shot (`camera::resolve` at `as_shot_xy`).
        let as_shot_xy = camera.as_shot_xy();
        let as_shot = camera::resolve(&camera, as_shot_xy);
        let samples: Vec<[f32; 3]> = samples().iter().map(|c| c.map(held)).collect();
        let width = samples.len() as u32;
        let gpu = Gpu::new_headless().map_err(e)?;
        let pass = DevelopPass::new(&gpu).map_err(e)?;
        let source = RgbaF32 {
            width,
            height: 1,
            data: samples.iter().flat_map(|c| [c[0], c[1], c[2], 1.0]).collect(),
        };
        let tex = tonality_engine::upload_rgba16(&gpu, &source);
        // The whole-frame maps, the same for every edit: read only where the edit asks.
        let n = width as usize;
        let local: Vec<f32> = (0..2)
            .flat_map(|layer| {
                (0..n).flat_map(move |i| {
                    let m = MODELS[i % MODELS.len()];
                    if layer == 0 { [m[0], m[1], m[2], m[3]] } else { [m[4], m[5], 0.0, 0.0] }
                })
            })
            .collect();
        let local_tex = f32_texture(&gpu, "local map", width, 2, &local);
        let haze: Vec<f32> = (0..n)
            .flat_map(|i| {
                let m = HAZE_MODELS[i % HAZE_MODELS.len()];
                [m[0], m[1], 0.0, 0.0]
            })
            .collect();
        let haze_tex = f32_texture(&gpu, "haze map", width, 1, &haze);
        let air_tex = f32_texture(&gpu, "airlight", 1, 1, &[AIR[0], AIR[1], AIR[2], 0.0]);
        let density_tex = row16(&gpu, width, |i| AROUND[i % AROUND.len()]);
        let weight_tex: Vec<wgpu::Texture> =
            WEIGHTS.iter().map(|w| row16(&gpu, width, |i| w[i % w.len()])).collect();
        let stock = synthetic_stock()?;

        let mut edits = vec![];
        for spec in specs(group, (as_shot.temperature_k, as_shot.tint)) {
            let source_kind = if spec.developed { SourceKind::Developed } else { SourceKind::Raw };
            let provided = Provided { stock: spec.stock.then(|| stock.clone()), ..Default::default() };
            let packed =
                tonality_color::params::pack_with(&spec.edit, &camera, source_kind, DisplaySpace::DisplayP3, &provided);
            if spec.stock && packed.uniform.len() == std::mem::size_of::<DevelopParams>() {
                let p: DevelopParams = bytemuck::pod_read_unaligned(&packed.uniform);
                if p.stock[0] < 0.5 {
                    return Err(format!("{}: the packer didn't take the stock", spec.label));
                }
            }
            let mut params = packed.masks;
            // A grain edit's frame: the pass would read the maps and a layer's texture at the frame's scale (one
            // texel per ceil(4000 / 1024) pixels, `map_texel`; a texture over the frame's width), so it has none.
            let maps = spec.frame.is_none();
            if let Some(f) = spec.frame {
                params.frame = [0.0, 0.0, f as f32, 1.0];
            }
            let textures: Vec<Option<&wgpu::Texture>> =
                (0..spec.edit.masks.len()).map(|i| weight_tex.get(i).filter(|_| maps)).collect();
            let masks = Masks {
                params,
                textures,
                curves: &packed.mask_curves,
                mono: &packed.mono_lut,
                local: Some(&local_tex).filter(|_| maps),
                haze: Some((&haze_tex, &air_tex)).filter(|_| maps),
                density: Some(&density_tex).filter(|_| maps),
                channels: packed.channels.as_deref(),
                ..Masks::none()
            };
            let out = pass.render(&gpu, &tex, &packed.uniform, &packed.lut, &masks).map_err(e)?;
            let img = tonality_engine::read_rgba16(&gpu, &out).map_err(e)?;
            let rendered: Vec<[f32; 3]> = img.data.chunks(4).map(|c| [c[0], c[1], c[2]]).collect();
            let p: DevelopParams = bytemuck::pod_read_unaligned(&packed.uniform);
            let cam_to_work = uniform_matrix(&p.cam_to_work);
            let mut edit = json!({
                "label": spec.label,
                "source": if spec.developed { "developed" } else { "raw" },
                "edit": serde_json::to_value(&spec.edit).map_err(e)?,
                "frame": [spec.frame.unwrap_or(width), 1],
                "maps": maps,
                "resolved": {
                    "temperatureK": packed.temperature_k,
                    "tint": packed.tint,
                    "wbMul": p.wb_mul.map(short),
                    "camToWork": cam_to_work.map(|r| r.map(|v| short(v as f32))),
                },
                "gpu": colours(&rendered),
            });
            if spec.edit.channels.is_some() {
                edit["opacity"] = json!(img.data.chunks(4).map(|c| short(c[3])).collect::<Vec<_>>());
            }
            if spec.stock {
                edit["stock"] = json!(SYNTHETIC_STOCK_ID);
            }
            // The server's CPU mirror of the light stage, where the light controls move and the light at the stage is
            // the sample's (as shot: the camera's matrix is the identity): the stops each sample's luminance renders
            // at, from its luminance in stops from grey under the edit's exposure.
            let light = p.light;
            if (light[0] != 0.0 || light[1] != 0.0 || light[2] != 0.0)
                && spec.edit.white_balance.mode == WhiteBalanceMode::AsShot
            {
                let luma = [0.2627, 0.6780, 0.0593];
                let stops: Vec<Value> = samples
                    .iter()
                    .map(|c| {
                        let y: f64 = (0..3).map(|k| c[k] as f64 * luma[k]).sum::<f64>() * p.exposure as f64;
                        if y <= 1e-10 {
                            Value::Null
                        } else {
                            let u = (y / 0.18).log2();
                            json!([((u * 1e9).round() / 1e9), ((light_stops(u, light) * 1e9).round() / 1e9)])
                        }
                    })
                    .collect();
                edit["cpu"] = json!({ "lightStops": stops });
            }
            edits.push(edit);
        }
        let info = &gpu.adapter_info;
        Ok(json!({
            "about": "The server's whole develop pass (client/develop.wgsl) on the GPU, one pixel a sample, under \
                      edits that move every control the phone renders; Display P3 out, display-linear, clamped, in \
                      half precision. The maps the pass reads are given: sample i reads models[i mod n] of \
                      Texture and Clarity's map (a, b of the texture band, the edge-preserving band, the wide band), \
                      hazeModels[i mod n] and the airlight, around[i mod n] of the density map, and a layer k's weight \
                      weights[k][i mod n], where `maps` is true; grain is drawn at column i of the first row of a frame `frame` \
                      across, and an edit with such a frame is given no maps.",
            "code": [
                "shaders/client/develop.wgsl", "shaders/develop/*.wgsl", "crates/color/src/params/pack.rs",
                "crates/engine/src/develop.rs",
            ],
            "adapter": {
                "name": info.name,
                "backend": format!("{:?}", info.backend),
                "driver": info.driver,
                "driverInfo": info.driver_info,
            },
            "group": group,
            "camera": if group == "balance" {
                // The camera itself, as the server's `CameraColor` writes it, with the white it implies.
                let mut c = serde_json::to_value(&camera).map_err(e)?;
                c["asShot"] = json!(as_shot_xy);
                c["asShotTemperatureK"] = json!(as_shot.temperature_k);
                c["asShotTint"] = json!(as_shot.tint);
                c["about"] = json!("the camera-profile case's synthetic camera, its profile left out");
                c
            } else {
                json!({ "asShot": mat::D65, "matrix": "Rec. 2020 (XYZ_TO_REC2020)", "baselineExposure": 0.0 })
            },
            "output": "display-p3-linear",
            "processVersion": PROCESS_VERSION,
            "width": width,
            "samples": colours(&samples),
            "models": MODELS.iter().map(|m| m.map(short)).collect::<Vec<_>>(),
            "hazeModels": HAZE_MODELS.iter().map(|m| m.map(short)).collect::<Vec<_>>(),
            "air": AIR.map(short),
            "around": AROUND.map(|v| short(held(v))),
            "weights": WEIGHTS.iter().map(|w| w.iter().map(|v| short(held(*v))).collect::<Vec<_>>()).collect::<Vec<_>>(),
            "edits": edits,
        }))
    }
}
