// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The whole develop step (Develop/Develop.swift; tonality-editor, shaders/client/develop.wgsl and everything it
// requires) held to the server's own develop pass, run on a GPU, by ΔE2000 (docs/TESTING.md, "The whole develop"): the
// owner's ask of 2026-12-22 that the two pipelines agree on every step, and that a user have the same result on both.
// Each edit comes as the server's `EditParams` JSON and is read through the phone's own translation (`ServerEdit`,
// Server/EditTranslation.swift), so the translation is held too. Plain Swift: these run on Linux too.

import ColorScience
@testable import Develop
import Foundation
import Server
import Testing

struct DevelopReferenceTests {
    /// A vectors file of the `develop` case (dev/reference/src/develop.rs).
    struct Vectors: Decodable {
        let name: String
        let group: String
        let adapter: Adapter
        let output: String
        /// The group's camera: the one whose matrix is Rec. 2020's and white D65 (described in words, `color` nil), or,
        /// for the `balance` group, a camera of a real one's shape, written as the server's `CameraColor`.
        let camera: Camera
        /// The camera RGB of each sample as the half-precision texture held it: the working image itself where the
        /// camera's matrix is Rec. 2020's and its white D65; the `balance` group's camera's RGB, which the phone's
        /// decoder would take through `CameraColor.proxyMatrix`.
        let samples: [[Double]]
        /// Texture and Clarity's map: sample i reads entry i mod n, the texture band's (a, b), the edge-preserving
        /// band's and the wide band's.
        let models: [[Double]]
        /// Dehaze's transmission model at sample i (entry i mod n) and the airlight, white-balanced, before exposure.
        let hazeModels: [[Double]]
        let air: [Double]
        /// The density map at sample i (entry i mod n), as the half-precision texture held it.
        let around: [Double]
        /// Mask layer k's weight at sample i (`weights[k][i mod n]`), as the half-precision texture held it.
        let weights: [[Double]]
        let edits: [Edit]

        struct Adapter: Decodable {
            let name: String
            let backend: String
        }

        struct Camera: Decodable {
            let asShotMul: [Double]?
            let calibrations: [CameraColor.Calibration]?
            let baselineExposure: Double?
            /// The white the server's packer resolves an as-shot edit at, in its own units.
            let asShotTemperatureK: Double?
            let asShotTint: Double?

            /// The camera where the file carries one.
            var color: CameraColor? {
                guard let asShotMul, let calibrations else { return nil }
                return CameraColor(asShotMul: asShotMul, calibrations: calibrations, baselineExposure: baselineExposure)
            }
        }

        struct Edit: Decodable {
            let label: String
            /// `raw` or `developed`.
            let source: String
            /// The server's edit, as its JSON: read through the phone's translation.
            let edit: ServerEdit
            /// The frame the sample row is the first row of (grain is drawn on it).
            let frame: [Int]
            /// Whether the pass was given the maps and the layers' textures: not under a grain edit's frame, which
            /// would scale their reading (`map_texel`), so a developer's adjacency is read nowhere there.
            let maps: Bool
            /// The black-and-white stock given to the server's packer, by id; the phone's fixture of the same file.
            let stock: String?
            /// Each sample through the server's develop pass: display-linear Display P3, clamped, in half precision.
            let gpu: [[Double]]
            /// The pass's alpha at each sample, where the edit has the channels' tool: the picture's opacity.
            let opacity: [Double]?
            /// The server's CPU mirror of a stage, where it has one.
            let cpu: CPU?

            struct CPU: Decodable {
                /// `params::light_stops`: each sample's luminance in stops from grey under the edit's exposure, and the
                /// stops the light stage renders it at; null for a sample with no light.
                let lightStops: [[Double]?]
            }

            var isRAW: Bool { source == "raw" }
        }
    }

    static let files = ReferenceVectors.files(case: "develop")
    static let groups = ["tone", "light", "colour", "film", "mono", "developed", "channels", "balance"]

    @Test("The vectors kept in the repository are found")
    func found() {
        for group in Self.groups {
            #expect(Self.files.contains { $0.lastPathComponent == "develop-\(group).json" }, "\(group)")
        }
    }

    /// Against the server's shader itself: the same within half precision's rounding of its output (a step of 2⁻¹¹
    /// relative), worth up to about 0.065 ΔE2000 on the brighter greys, as the slide case measured; so 0.1 for every
    /// sample, a fifth of the owner's 0.5, and 0.02 for an edit's mean. A sample over the limit is explained here,
    /// never hidden by raising it.
    static let limit = 0.1
    static let meanLimit = 0.02

    /// An edit the two sides render apart by design, held to what was measured and explained here, never raised in
    /// silence. `masks-white`: a layer's own white balance is the server's multipliers in camera RGB (`mask_gains`,
    /// here Rec. 2020's) and the phone's a diagonal in Bradford's cone space over the global one (`MaskParameters`):
    /// the same on neutrals, apart on saturated colours, most on pure Rec. 2020 blue (0.233 at [0, 0, 1.44]; mean
    /// 0.025 over the 528 samples, 15 over 0.1), under the owner's 0.5 mean; which model the phone keeps is the owner's
    /// to decide (docs/TESTING.md, "The whole develop").
    static let explained: [String: (max: Double, mean: Double)] = ["masks-white": (0.3, 0.05)]
    /// The channels' tool: the server makes it in a pass of its own after the develop's, so its picture is rounded to half
    /// precision twice where the phone's is worked out at once: two steps apart on a grey instead of one (the worst,
    /// 0.130 at [0.509, 0.509, 0.509]: 0.5083 for 0.5093 in blue; the largest mean 0.022, 2026-12-24).
    static let channels = (max: 0.15, mean: 0.025)

    /// The phone's develop of one sample under an edit, given what the server's pass was given of the whole frame.
    /// `working`: the matrix the phone's decoder makes the working image with from the camera RGB the vectors hold
    /// (`CameraColor.proxyMatrix`), where the file's camera isn't the working space itself.
    static func develop(
        _ v: Vectors, _ i: Int, _ p: DevelopParameters, masks: MaskParameters?, edit: Vectors.Edit, working: Matrix3? = nil
    ) -> (colour: RGB, opacity: Double) {
        var input = ReferenceVectors.colour(v.samples[i])
        if let working { input = working * input }
        let place = FramePlace(x: Int32(i), y: 0, longEdge: Double(edit.frame[0]))
        // The channels on the finished picture, and their background, come after the develop (and a LUT).
        func finished(_ d: (colour: RGB, opacity: Double)) -> (colour: RGB, opacity: Double) {
            // The develop ends in Display P3, as the vectors are.
            return p.finish?.apply(d.colour, opacity: d.opacity, p) ?? d
        }
        guard edit.maps else { return finished(Develop.develop(input, p, at: place)) }
        // The maps are read against the source as the pass reads it: a negative, inverted.
        let plain = Develop.invert(input, p.negative)
        let m = v.models[i % v.models.count]
        let h = v.hazeModels[i % v.hazeModels.count]
        let mix = masks.map { $0.mix(v.weights.map { $0[i % $0.count] }) }
        let out = Develop.develop(
            input, p, detail: LocalMap.detail(plain, a: m[2], b: m[3]), local: SIMD4(m[0], m[1], m[2], m[3]),
            wide: SIMD2(m[4], m[5]), haze: (model: SIMD2(h[0], h[1]), air: ReferenceVectors.colour(v.air)),
            at: place, around: v.around[i % v.around.count], masks: mix)
        // What the pass wrote: the display's linear light, which the phone's output stage carried back to Rec. 2020.
        return finished(out)
    }

    /// The vectors' camera where the file describes it in words: its matrix is Rec. 2020's, its white D65.
    static let camera: CameraColor = {
        let m = RGBColorSpace.rec2020.fromXYZ
        return CameraColor(asShotMul: [1, 1, 1], calibrations: [
            .init(temperatureK: 6504, xyzToCamera: (0..<3).map { r in (0..<3).map { m[r, $0] } }),
        ])
    }()

    /// The phone's parameters for an edit: the server's JSON through the translation, then `DevelopParameters` as
    /// the app makes them for a photo the phone's own decoder (or a server's proxy) made at the camera's as-shot white
    /// (`DecodedImage.asShot`, `.camera`, `.balance`), on an SDR screen. With the file's camera, the matrix its working
    /// image is made with (`working`), as `ImageDecoder.working` makes it.
    static func parameters(_ v: Vectors, _ edit: Vectors.Edit, stock: StockModel?) throws
        -> (DevelopParameters, MaskParameters?, working: Matrix3?) {
        let recipe = edit.edit.recipe
        #expect(edit.edit.missing.isEmpty, "\(edit.label): the phone renders all of it")
        let given = try edit.stock.map { id in try #require(stock.flatMap { $0.id == id ? $0 : nil }, "the stock \(id)") }
        let camera = v.camera.color ?? Self.camera
        let asShot = v.camera.color == nil ? WhitePoint.d65 : camera.asShot
        if let t = v.camera.asShotTemperatureK, let tint = v.camera.asShotTint {
            // The phone finds the camera's white as the server's packer does.
            let own = WhiteBalance(asShot)
            #expect(abs(own.temperature - t) < 0.5 && abs(own.tint - tint) < 0.05, "\(v.name): as shot \(own), the server's \(t) K, \(tint)")
        }
        let p = DevelopParameters(
            recipe, asShot: asShot, headroom: 1, isRAW: edit.isRAW, stock: given, sensor: camera, balance: camera, opaque: false)
        let masks = recipe.masks.isEmpty
            ? nil : MaskParameters(recipe, global: p, asShot: asShot, headroom: 1, isRAW: edit.isRAW)
        return (p, masks, v.camera.color?.proxyMatrix(developed: !edit.isRAW))
    }

    @Test("Each sample under each edit is what the server's own develop pass renders", arguments: files)
    func againstTheServersPass(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        #expect(v.output == "display-p3-linear" && v.samples.count > 400 && !v.edits.isEmpty)
        let stock = try StockFile.parsed(StockFixture.synthetic).model
        var all: (got: [RGB], want: [RGB]) = ([], [])
        for edit in v.edits {
            let (p, masks, working) = try Self.parameters(v, edit, stock: stock)
            let both = v.samples.indices.map { Self.develop(v, $0, p, masks: masks, edit: edit, working: working) }
            let got = both.map(\.colour)
            if let opacity = edit.opacity {
                let worst = zip(both, opacity).map { abs($0.opacity - $1) }.max() ?? 0
                print("develop, \(v.name), \(edit.label), opacity: worst \(worst)")
                #expect(worst < 1e-3, "\(edit.label): opacity \(worst) apart")
            }
            let want = edit.gpu.map(ReferenceVectors.colour)
            let d = ReferenceVectors.Difference(got, want, in: .displayP3)
            let (limit, meanLimit) = Self.explained[edit.label] ?? (v.group == "channels" ? Self.channels : (Self.limit, Self.meanLimit))
            print("develop, \(v.name), \(edit.label): \(d)")
            if d.max >= Self.limit {
                // The samples over the limit, to explain: which they are, what each side made of them.
                let over = v.samples.indices.filter { ReferenceVectors.deltaE(got[$0], want[$0], in: .displayP3) >= Self.limit }
                print("  \(over.count) over \(Self.limit): \(over.prefix(40).map(String.init).joined(separator: " "))")
                for i in over.prefix(12) {
                    print("  sample \(i) \(v.samples[i]) → \(got[i]) against \(want[i])")
                }
            }
            #expect(d.max < limit, "\(v.name), \(edit.label): \(d); sample \(v.samples[d.worst]) → \(got[d.worst]) against \(want[d.worst])")
            #expect(d.mean < meanLimit, "\(v.name), \(edit.label): \(d)")
            all.got += got
            all.want += want
        }
        print("develop, \(v.name), every edit, the server's GPU (\(v.adapter.name), \(v.adapter.backend)): \(ReferenceVectors.Difference(all.got, all.want, in: .displayP3))")
    }

    /// The server's CPU mirror of the light stage, `params::light_stops`, against the phone's `Tone.lightStops` from
    /// the same edit through the translation: the same formula in double precision, from the server's
    /// single-precision uniform, so rounding alone.
    @Test("The light stage is the server's CPU mirror of it", arguments: files)
    func lightStops(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        var checked = 0
        var worst = 0.0
        for edit in v.edits {
            guard let cpu = edit.cpu else { continue }
            let p = DevelopParameters(edit.edit.recipe, asShot: WhitePoint.d65, headroom: 1, isRAW: edit.isRAW)
            for pair in cpu.lightStops {
                guard let pair, pair.count == 2 else { continue }
                let got = Tone.lightStops(pair[0], h: p.lightH, s: p.lightS, k: p.lightK)
                worst = max(worst, abs(got - pair[1]))
                checked += 1
            }
        }
        if checked > 0 {
            print("develop, \(v.name), light_stops: \(checked) values, worst \(worst) stop")
            #expect(worst < 1e-5, "\(v.name): worst \(worst) stop")
        }
    }

    /// The vectors do exercise the controls: every edit moves the picture from its source's default rendering (the
    /// tone group's `default`, the developed group's own, the balance group's own camera's as-shot rendering) by a mean
    /// ΔE2000 over 0.05 (`gamut-50` moves only what lies beyond the display: 0.099); and a developed file's film
    /// rendering and negative, a RAW's alone, leave it as the default renders it, on the server as on the phone.
    @Test("The edits move the picture, and what is a RAW's leaves a developed file alone", arguments: files)
    func theEditsMatter(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        let tone = try ReferenceVectors.read(
            Vectors.self, try #require(Self.files.first { $0.lastPathComponent == "develop-tone.json" }))
        let own = ["developed": "developed-default", "balance": "balance-as-shot"]
        let base = own[v.group] ?? "default"
        let edits = own[v.group] != nil ? v.edits : tone.edits
        let plain = try #require(edits.first { $0.label == base }).gpu.map(ReferenceVectors.colour)
        for edit in v.edits where edit.label != base {
            let d = ReferenceVectors.Difference(edit.gpu.map(ReferenceVectors.colour), plain, in: .displayP3)
            if edit.label == "developed-film-negative" {
                #expect(d.max < 1e-6, "\(edit.label): \(d)")
            } else {
                #expect(d.mean > 0.05, "\(edit.label) renders as the default: \(d)")
            }
        }
    }
}
