// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//! The reference harness: runs Tonalité's own code (tonality-editor's crates, linked from `dev/reference-server`) on fixed inputs
//! and writes what it gives, as JSON vectors. The phone's Swift runs the same inputs in its tests and is held to
//! these outputs by ΔE2000 (`Packages/TonaliteKit/Tests/DevelopTests/ReferenceVectors.swift`; docs/TESTING.md,
//! "Against the server's own code"). Run through `dev/reference-vectors`, which pins the server's commit.
//!
//! One module a case. A case reads its own arguments, calls the server's functions and returns a JSON object;
//! `main` adds what every vectors file carries (`case`, `name`, `server`) and writes it. To add a case: a module
//! with `pub fn run(args: &[String]) -> Result<(String, serde_json::Value), String>` (the vectors' name and body),
//! a line in `main`'s match, a line in `dev/reference-vectors`, and a Swift test that reads the file.
//!
//!   tonalite-reference camera-profile [--file <dng>] [--camera <json> --profile <json>] [--name <name>]
//!                                     [--grid small|dense] <out.json>
//!   tonalite-reference slide [--stock synthetic|slow|fast] [--side <n>] [--model <json> --profile <bin>]
//!                            [--name <name>] <out.json>
//!   tonalite-reference ingest --made bayer|shifted|xtrans | --mosaic <file.mosaic> [--long-edge <n>]
//!                             [--name <name>] <out.json>
//!   tonalite-reference local-contrast [--gpu] [--name <name>] <out.json>
//!   tonalite-reference develop --group tone|light|colour|film|mono|developed|channels|balance [--name <name>] --gpu <out.json>
//!   tonalite-reference pack [--name <name>] <out.json>

mod camera_profile;
mod common;
mod develop;
mod dng;
mod ingest;
mod local_contrast;
mod pack;
mod slide;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some((out, rest)) = args.split_last() else { usage() };
    let Some((case, rest)) = rest.split_first() else { usage() };
    let made = match case.as_str() {
        "camera-profile" => camera_profile::run(rest),
        "slide" => slide::run(rest),
        "ingest" => ingest::run(rest, out),
        "local-contrast" => local_contrast::run(rest),
        "develop" => develop::run(rest),
        "pack" => pack::run(rest),
        _ => usage(),
    };
    let (name, body) = made.unwrap_or_else(|e| {
        eprintln!("tonalite-reference {case}: {e}");
        std::process::exit(1)
    });
    let mut file = serde_json::json!({
        "case": case,
        "name": name,
        "server": {
            "repository": "https://github.com/LeoSavard/tonality-editor",
            // The commit `dev/reference-vectors` checked out before building this, which it says here.
            "commit": std::env::var("TONALITE_REFERENCE_COMMIT").unwrap_or_else(|_| "unknown".into()),
        },
    });
    file.as_object_mut()
        .unwrap()
        .extend(body.as_object().cloned().unwrap_or_default());
    let text = serde_json::to_string(&file).expect("vectors serialise");
    std::fs::write(out, text + "\n").unwrap_or_else(|e| {
        eprintln!("tonalite-reference: {out}: {e}");
        std::process::exit(1)
    });
    eprintln!("tonalite-reference {case}: wrote {out}");
}

fn usage() -> ! {
    eprintln!("usage: tonalite-reference <case> [options] <out.json>   (cases: camera-profile, slide, ingest, local-contrast, develop, pack; see src/main.rs)");
    std::process::exit(2)
}
