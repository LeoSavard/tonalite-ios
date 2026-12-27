// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The pipeline as a contract (docs/PEER.md, "The rule", item 5; the server's S-42, answered by P-44). The owner
// (2026-12-22): "Each new feature or process version change is systematically done for both platforms in parallel",
// a user getting "the exact same result on both platforms". So the server writes `contract/server/pipeline.json`
// from its constants (tonality-editor, `crates/worker/src/contract.rs`), copied here by `dev/peer --contract`, and
// this file holds the phone's own constants to it, each read from the file by its path: the process version and
// the versions each change of rendering took, and every constant that shapes a pixel the phone has too. The phone
// writes `contract/phone/pipeline.json` the same way, the same shape, only the keys it implements (a key left out
// is not checked); the server's test `contract::the_phones_pipeline_is_the_servers` holds that to its own. A
// process version bump or a new constant then lands with both files changed, or a test fails on one side.
// `TONALITE_CONTRACT_WRITE=1` writes the phone's file again, as for its timeline example (ContractTests.swift).
//
// Since 2026-12-26 (the server's S-70: its numerics are canonical, every constant in the file) the phone writes
// the ingest's, the levels', the camera's, the white balance's, the colour matrices', the tone curve's and the
// parity bounds too, each from the constant the code computes with, never retyped; a `Float` as its shortest
// decimal, as the server writes its `f32`s. What the server has and the phone doesn't (not written, not checked)
// is listed in docs/PARITY.md, "Constants held to the server".

@testable import ColorScience
@testable import Develop
import Foundation
@testable import RawDecode
@testable import Server
import Testing

/// The repository's `contract` folder, from this file's place in it.
private let contract = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("contract", isDirectory: true)

private func n(_ v: Double) -> JSONValue { .number(v) }
private func n(_ v: Int) -> JSONValue { .number(Double(v)) }
/// A single-precision constant as its shortest decimal, the text the code holds (`0.985`, not the double it widens
/// to), as the server's `f32_value` writes its own `f32`s: the two sides' texts compare equal.
private func n(_ v: Float) -> JSONValue { .number(Double(String(v)) ?? Double(v)) }
private func n(_ v: (Float, Float)) -> JSONValue { .array([n(v.0), n(v.1)]) }
private func n(_ v: [Double]) -> JSONValue { .array(v.map(n)) }
private func n(_ v: SIMD3<Double>) -> JSONValue { .array([n(v.x), n(v.y), n(v.z)]) }
/// A 3×3 matrix as nine numbers, row-major: the way the shaders' rows and the server's `m3` write it.
private func n(_ m: Matrix3) -> JSONValue { .array([m.rows.0, m.rows.1, m.rows.2].flatMap { [n($0.x), n($0.y), n($0.z)] }) }
private func n(_ c: Chromaticity) -> JSONValue { .array([n(c.x), n(c.y)]) }

/// The phone's pipeline, in the server's shape and under its keys (each the server constant's name in camelCase),
/// from the phone's own constants: only what the phone implements.
private func phonePipeline() -> JSONValue {
    .object([
        // The rendering an edit is made under, and the version each change of rendering took.
        "process": .object([
            "version": n(ServerEdit.processVersion),
            "cameraToneMap": n(ServerEdit.cameraToneMapVersion),
            "clarity": n(ServerEdit.clarityVersion),
        ]),
        "develop": .object([
            // The whole-frame maps' long edge (`MAP_LONG`): the local-contrast map's and the density map's.
            "mapLong": n(LocalMap.longEdge),
            // Texture and Clarity (LocalMap.swift).
            "localContrast": .object([
                "textureRadius": n(LocalMap.textureRadiusShare),
                "textureEps": n(LocalMap.textureEps),
                "clarityRadius": n(LocalMap.radiusShare),
                "clarityEps": n(LocalMap.eps),
                "clarityWideRadius": n(LocalMap.wideRadiusShare),
                "clarityWideEps": n(LocalMap.wideEps),
                "clarityGainMax": n(LocalMap.clarityGainMax),
                "clarityGainLinear": n(LocalMap.clarityGainLinear),
                "localLimit": n(LocalMap.limit),
                "clarityShadowRamp": n(LocalMap.clarityShadowRamp),
                "clarityHighlightRamp": n(LocalMap.clarityHighlightRamp),
                "clarityDevelopedRange": .array([n(LocalMap.clarityDevelopedRange.x), n(LocalMap.clarityDevelopedRange.y)]),
            ]),
            // Where black and white sit (Tone.swift; the translation's zero of Whites and Blacks, which is the
            // stock's default white too), and a new edit's tone pad (EditRecipe's defaults).
            "tone": .object([
                "baselineEv": n(CameraColor.standInBaselineEV),
                "defaultBlackEv": n(ServerEdit.blackZeroEV),
                "defaultWhiteEv": n(ServerEdit.whiteZeroEV),
                "cameraBlackEv": n(Tone.cameraBlackEV),
                "cameraWhiteEv": n(Tone.cameraWhiteEV),
                "newPerChannel": n(EditRecipe().perChannel),
                "newToWhite": n(EditRecipe().toWhite),
                "shoulderOrder": n(Tone.shoulderOrder),
            ]),
            "light": .object([
                "contrastScale": n(Tone.contrastScale),
                "lightSlopeRange": n(Tone.lightSlopeRange),
                "lightContrastGain": n(Tone.lightContrastGain),
            ]),
            "negative": .object(["negativeScale": n(Negative.scale)]),
            "defringe": .object([
                "fringeReach": n(Defringe.reach),
                "fringeEdgeStops": .array([n(Defringe.edgeStops.from), n(Defringe.edgeStops.to)]),
            ]),
            "mixer": .object([
                "primaryHueDegrees": n(Primaries.hueDegrees),
                "primaryStrength": n(Primaries.strength),
            ]),
            "film": .object([
                "filmInterlayer": n(Film.interlayerSpread),
                "halationMax": n(Film.halationMax),
                "halationMm": n(Film.halationMM),
                "halationGreen": n(Film.halationGreen),
                "grainStops": n(Grain.stops),
                "frameMicrons": n(Grain.frameMicrons),
            ]),
            "masks": .object([
                "maxMasks": n(MaskLayer.maxLayers),
                "maxEdge": n(MaskEdge.maxShare),
                "maskNames": .array(MaskLayer.modelNames.map { .string($0) }),
            ]),
            "haze": .object([
                "patch": n(HazeMap.patchShare),
                "refineRadius": n(HazeMap.refineShare),
                "refineEps": n(HazeMap.refineEps),
                "omega": n(HazeMap.omega),
            ]),
        ]),
        // The GPU ingest's constants (RawDecode's IngestConstants, the passes' one place for them). The worker's
        // `generation`, `metaRevision` and `cameraGeneration` are its caches': the phone has none, so writes none.
        "ingest": .object([
            "hiliteHeadroom": n(IngestConstants.hiliteHeadroom),
            "hilitePyramidWeights": .array(IngestConstants.hilitePyramidWeights.map(n)),
            "desaturation": n(IngestConstants.desaturation),
            "softWhite": n(IngestConstants.softWhite),
            "reduceLumaEdges": n(IngestConstants.reduceLumaEdges),
            "reduceSaturationEdges": n(IngestConstants.reduceSaturationEdges),
            "reduceGain": n(IngestConstants.reduceGain),
            "assembleAlphaGain": n(IngestConstants.assembleAlphaGain),
            "rcdEpsilon": n(IngestConstants.rcdEpsilon),
            "rcdLowPassEpsilon": n(IngestConstants.rcdLowPassEpsilon),
            "rcdClamp": n(IngestConstants.rcdClamp),
            "hotPixelRatio": n(IngestConstants.hotPixelRatio),
            "hotPixelFloor": n(IngestConstants.hotPixelFloor),
        ]),
        // Where a frame saturates and where the ingest clips (RawDecode's Levels.swift).
        "levels": .object([
            "bins": n(TopOfRange.bins),
            "floor": n(TopOfRange.floor),
            "share": n(TopOfRange.share),
            "relief": n(TopOfRange.relief),
            "declared": n(TopOfRange.declared),
            "shortOfDeclared": n(Levels.shortOfDeclared),
            "clipOfObserved": n(Levels.clipOfObserved),
            "clipCap": n(Levels.clipCap),
        ]),
        // A camera's photo: the stand-in baseline (CameraColor's; ImageDecoder reads the same), where its black and
        // white points open (Tone.swift), and the phone's capture at HLG's scale (RawDeveloper reads it from HLG).
        "camera": .object([
            "baselineEv": n(CameraColor.standInBaselineEV),
            "blackEv": n(Tone.cameraBlackEV),
            "whiteEv": n(Tone.cameraWhiteEV),
            "captureScale": n(HLG.captureScale),
        ]),
        // Temperature and tint ↔ chromaticity (ColorScience's WhiteBalance.swift): Krystek's locus, its normal, the
        // slider's scale, the range, and the inverse's search.
        "whiteBalance": .object([
            "planckianU": n(WhiteBalance.planckianU),
            "planckianV": n(WhiteBalance.planckianV),
            "normalFactors": .array([n(WhiteBalance.normalFactors.0), n(WhiteBalance.normalFactors.1)]),
            "tintScale": n(WhiteBalance.tintScale),
            "temperatureRange": .array([n(WhiteBalance.temperatureRange.lowerBound), n(WhiteBalance.temperatureRange.upperBound)]),
            "inverseScan": .array([n(WhiteBalance.inverseScan.from), n(WhiteBalance.inverseScan.to), n(WhiteBalance.inverseScan.step)]),
            "goldenIterations": n(WhiteBalance.goldenIterations),
        ]),
        // The tone curve's constants (Tone.swift) and the sRGB curve's (ColorScience's SRGB, which Tone reads).
        "tone": .object([
            "greyEncoded": n(Tone.greyEncoded),
            "headroomStops": n(Tone.headroomStops),
            "shoulderOrder": n(Tone.shoulderOrder),
            "blacksRange": n(Tone.blacksRange),
            "whitesRange": n(Tone.whitesRange),
            "lutSize": n(Tone.lutSize),
            "srgb": .object([
                "linearLimit": n(SRGB.linearLimit),
                "encodedLimit": n(SRGB.encodedLimit),
                "slope": n(SRGB.slope),
                "scale": n(SRGB.scale),
                "offset": n(SRGB.offset),
                "gamma": n(SRGB.gamma),
            ]),
        ]),
        // The colour matrices and the models on them (Colour.swift, ColorScience, CameraProfile.swift), each
        // row-major. `rec2020ToP3` and `rec2020ToSrgb` are `DisplayMatrices`' copies of the server's ten digits, the
        // ones the develop computes with; `xyzToRec2020` is derived from the primaries (`RGBColorSpace`), held
        // within the test's 1e-9 of the server's.
        "colour": .object([
            "luma2020": n(luma2020),
            "xyzToRec2020": n(RGBColorSpace.rec2020.fromXYZ),
            "rec2020ToP3": n(DisplayMatrices.rec2020ToP3),
            "rec2020ToSrgb": n(DisplayMatrices.rec2020ToSRGB),
            "bradford": n(ChromaticAdaptation.bradford),
            "d65": n(WhitePoint.d65),
            "d50": n(WhitePoint.d50),
            "prophoto": .array([CameraProfile.proPhoto.red, CameraProfile.proPhoto.green, CameraProfile.proPhoto.blue]
                .flatMap { [n($0.x), n($0.y)] }),
            "rec2020ToLms": n(OKLab.toLMS),
            "lmsToRec2020": n(OKLab.fromLMS),
            "lmsToLab": n(OKLab.lmsToLab),
            "labToLms": n(OKLab.labToLms),
            "jmhIn": n(JMh.inRows),
            "jmhOut": n(JMh.outRows),
            "jmhViewing": .object([
                "fl": n(JMh.fl), "fl4": n(JMh.fl4), "aw": n(JMh.aw), "nbb": n(JMh.nbb), "cz": n(JMh.cz), "nc": n(JMh.nc),
                "tk": n(JMh.tk),
            ]),
            "mixCentres": n(JMh.mixCentres),
            "rec2020ToAp1": n(ColourSteps.rec2020ToAP1),
            "ap1ToRec2020": n(ColourSteps.ap1ToRec2020),
            "gamutThreshold": n(ColourSteps.gcThreshold),
            "gamutLimit": n(ColourSteps.gcLimit),
            "gamutPower": n(ColourSteps.gcPower),
            "gamutGrow": n(ColourSteps.gamutGrow),
            "gamutSteps": n(ColourSteps.gamutSteps),
            "hueHoldEpsilon": n(ColourSteps.hueHoldEpsilon),
        ]),
        // The parity bounds and the measure's names (ColorScience's Parity and DeltaE: the harness is that
        // definition). The server's older names of the two bounds, `meanDeltaE2000` and `p99DeltaE2000`, are not
        // written: one name each here.
        "parity": .object([
            "meanLimit": n(Parity.meanLimit),
            "p99Limit": n(Parity.p99Limit),
            "lab": .string(Parity.lab),
            "deltaE": .string(DeltaE.definition),
            "p99Index": .string(Parity.p99IndexRule),
        ]),
    ])
}

/// A number as the message shows it: whole numbers without a point.
private func shown(_ v: JSONValue) -> String {
    switch v {
    case .number(let d): d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
    case .string(let s): "\"\(s)\""
    case .bool(let b): String(b)
    case .null: "null"
    case .array(let a): "[" + a.map(shown).joined(separator: ", ") + "]"
    case .object: "{…}"
    }
}

/// Every key of `want` is in `got` with the same value; each difference is written to `out` with its path and both
/// sides named ("develop.localContrast.clarityEps: the phone 0.2, the server 0.25"): a key `got` lacks, a number
/// that differs by more than 1e-9, an array of another length, anything else unequal. `got` may hold more.
private func held(_ want: JSONValue, _ got: JSONValue, at: String, sides: (String, String), out: inout [String]) {
    let (ours, theirs) = sides
    func path(_ k: String) -> String { at.isEmpty ? k : "\(at).\(k)" }
    switch (want, got) {
    case (.object(let w), .object(let g)):
        for (k, v) in w.sorted(by: { $0.key < $1.key }) {
            if let gv = g[k] { held(v, gv, at: path(k), sides: sides, out: &out) }
            else { out.append("\(path(k)): \(ours) has it, \(theirs) doesn't") }
        }
    case (.array(let w), .array(let g)):
        guard w.count == g.count else { out.append("\(at): \(ours) \(w.count) items, \(theirs) \(g.count)"); return }
        for (i, (a, b)) in zip(w, g).enumerated() { held(a, b, at: "\(at)[\(i)]", sides: sides, out: &out) }
    case (.number(let a), .number(let b)):
        if abs(a - b) > 1e-9 { out.append("\(at): \(ours) \(shown(want)), \(theirs) \(shown(got))") }
    default:
        if want != got { out.append("\(at): \(ours) \(shown(want)), \(theirs) \(shown(got))") }
    }
}

private func text(_ value: JSONValue) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self) + "\n"
}

/// The server's `contract/server/pipeline.json`, as `dev/peer --contract` copied it.
private func serversPipeline() throws -> JSONValue {
    let url = contract.appendingPathComponent("server/pipeline.json")
    return try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
}

/// Every constant the phone has is the server's number, by its path in the server's file; and the server has every
/// key the phone writes.
@Test func thePhonesConstantsAreTheServersPipeline() throws {
    let server = try serversPipeline()
    var out: [String] = []
    held(phonePipeline(), server, at: "", sides: ("the phone", "the server"), out: &out)
    #expect(out.isEmpty, """
        the phone's constants differ from the server's pipeline (contract/server/pipeline.json; docs/PEER.md, \
        "The rule", 5: a number changes on both sides in step, the owner's call which):
          \(out.joined(separator: "\n  "))
        """)
}

/// The versions the file names are the phone's, by name, so a bump on one side alone is seen whatever else moves.
@Test func theProcessVersionsAreTheServers() throws {
    let process = try #require(try serversPipeline()["process"])
    #expect(process["version"]?.number == Double(ServerEdit.processVersion),
            "process.version: the phone \(ServerEdit.processVersion), the server \(shown(process["version"] ?? .null))")
    #expect(process["clarity"]?.number == Double(ServerEdit.clarityVersion),
            "process.clarity: the phone \(ServerEdit.clarityVersion), the server \(shown(process["clarity"] ?? .null))")
    #expect(process["cameraToneMap"]?.number == Double(ServerEdit.cameraToneMapVersion),
            "process.cameraToneMap: the phone \(ServerEdit.cameraToneMapVersion), the server \(shown(process["cameraToneMap"] ?? .null))")
}

/// `contract/phone/pipeline.json` is the phone's constants as this test writes them: compared on every run,
/// written with `TONALITE_CONTRACT_WRITE=1` after a change that is meant (and said in docs/PEER.md). The server's
/// `contract::the_phones_pipeline_is_the_servers` reads it once `dev/peer --contract` has copied it there.
@Test func thePhonesPipelineIsItsExample() throws {
    let url = contract.appendingPathComponent("phone/pipeline.json")
    let now = try text(phonePipeline())
    if ProcessInfo.processInfo.environment["TONALITE_CONTRACT_WRITE"] == "1" {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try now.write(to: url, atomically: true, encoding: .utf8)
        return
    }
    let kept = try String(contentsOf: url, encoding: .utf8)
    #expect(kept == now, """
        the phone's pipeline changed: if meant, run this test with TONALITE_CONTRACT_WRITE=1, commit \
        contract/phone/pipeline.json and add a line to docs/PEER.md (the server's test reads it)
        """)
}
