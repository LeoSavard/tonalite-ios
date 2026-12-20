// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The camera profile (CameraProfile.swift): Tonalité's own tests (tonality-editor, crates/color/src/dcp.rs),
// translated; what the phone adds to them (the server's JSON, the working image in the camera's place); and the
// server's own code's outputs, which the phone's are held to by ΔE2000 (ReferenceVectors.swift; docs/TESTING.md,
// "Against the server's own code"). Plain Swift: these run on Linux too.

import ColorScience
@testable import Develop
import Foundation
import Testing

@Suite("Camera profile")
struct CameraProfileTests {
    private func identity(_ dims: [Int]) -> HSVTable {
        HSVTable(dims: dims, data: (0..<(dims[0] * dims[1] * dims[2])).flatMap { _ in [Float(0), 1, 1] })
    }

    private func close(_ a: RGB, _ b: RGB, _ tolerance: Double = 1e-9) -> Bool {
        let d = a - b
        return max(abs(d.x), abs(d.y), abs(d.z)) < tolerance
    }

    private func hsv(_ c: RGB) -> (h: Double, s: Double, v: Double) {
        let mx = max(c.x, c.y, c.z), mn = min(c.x, c.y, c.z)
        return ((c.y - c.z) / (mx - mn) * 60, (mx - mn) / mx, mx)
    }

    /// A camera with two calibrations and a profile with everything a real one has, made of formulas.
    private static let camera = CameraColor(
        asShotMul: [1.9, 1, 1.6],
        calibrations: [
            .init(temperatureK: 2856, xyzToCamera: [[1.34, -0.59, -0.10], [-0.83, 1.98, -0.19], [0.06, -0.16, 1.13]]),
            .init(temperatureK: 6504, xyzToCamera: [[0.93, -0.23, -0.14], [-0.70, 1.66, 0.00], [0.03, -0.18, 0.74]]),
        ],
        baselineExposure: 0.4)

    private static func forward(_ k: Double) -> Matrix3 {
        Matrix3(rows: SIMD3(0.62 + k, 0.21, 0.1342 - k), SIMD3(0.27, 0.70 - k, 0.03 + k), SIMD3(0.03, 0.11 + k, 0.6849 - k))
    }

    private static func table(_ dims: [Int], shift: Float, saturation: Float) -> HSVTable {
        HSVTable(dims: dims, data: (0..<(dims[0] * dims[1] * dims[2])).flatMap { _ in [shift, saturation, 1] })
    }

    private static let profile = CameraProfile(
        name: "Test",
        forward: [.init(temperatureK: 2856, matrix: forward(0.015)), .init(temperatureK: 6504, matrix: forward(0))],
        hueSat: [
            .init(temperatureK: 2856, table: table([12, 6, 1], shift: 10, saturation: 1.2)),
            .init(temperatureK: 6504, table: table([12, 6, 1], shift: -6, saturation: 0.9)),
        ],
        look: table([6, 4, 3], shift: 4, saturation: 1.1))

    private func recipe(profile: Bool = true) -> EditRecipe {
        var r = EditRecipe()
        if profile { r.cameraProfile = EditRecipe.fileProfile }
        return r
    }

    @Test("An identity table changes nothing, and a neutral stays neutral into ProPhoto")
    func identityTable() {
        let t = identity([90, 30, 1])
        for c in [RGB(0.5, 0.2, 0.1), RGB(0.1, 0.4, 0.3), RGB(0.2, 0.2, 0.2), RGB(0.9, 0.05, 0.6)] {
            #expect(close(t.apply(c), c))
        }
        #expect(close(CameraProfile.rec2020ToProPhoto * RGB(1, 1, 1), RGB(1, 1, 1), 1e-6))
    }

    @Test("A table shifts hue and scales saturation, wherever the colour falls between its divisions")
    func shiftsAndScales() {
        let t = Self.table([6, 5, 1], shift: 30, saturation: 0.5)
        let c = RGB(0.6, 0.3, 0.2)
        let (before, after) = (hsv(c), hsv(t.apply(c)))
        #expect(abs(after.h - before.h - 30) < 1e-6)
        #expect(abs(after.s - before.s * 0.5) < 1e-9)
        #expect(abs(after.v - before.v) < 1e-9)
    }

    @Test("Value divisions are read along the value, linearly or as sRGB encodes it, and held past 1")
    func valueDivisions() {
        // The value scale is 1 at the first division and 2 at the last, whatever the hue and saturation.
        var t = HSVTable(dims: [3, 2, 2], data: [], srgb: false)
        t.data = (0..<2).flatMap { v in (0..<6).flatMap { _ in [Float(0), 1, Float(1 + v)] } }
        #expect(t.isValid)
        let c = RGB(0.25, 0.1, 0.05)
        #expect(close(t.apply(c), c * 1.25))
        t.srgb = true
        #expect(close(t.apply(c), c * (1 + HSVTable.srgbEncode(0.25))))
        #expect(close(t.apply(c * 8), c * 16))
    }

    @Test("Black, and a colour with a negative channel, pass untouched")
    func untouched() {
        let t = Self.table([6, 5, 1], shift: 30, saturation: 0.5)
        for c in [RGB.zero, RGB(0.4, -0.01, 0.2), RGB(-0.1, -0.2, -0.3)] { #expect(t.apply(c) == c) }
    }

    @Test("A table needs a hue division, two of saturation, one of value, and all its entries")
    func validity() {
        #expect(identity([1, 2, 1]).isValid)
        #expect(!identity([1, 1, 1]).isValid)
        #expect(!HSVTable(dims: [2, 2, 1], data: [0, 1, 1]).isValid)
        #expect(!HSVTable(dims: [2, 2], data: []).isValid)
    }

    @Test("The server's profile reads from its JSON and writes back the same")
    func json() throws {
        let text = """
            {"name":"Camera Standard","forward":[[2856.0,[[0.6,0.2,0.1],[0.3,0.7,0.0],[0.0,0.1,0.7]]],[6504.0,[[0.7,0.1,0.1],[0.3,0.7,0.0],[0.0,0.1,0.7]]]],
             "hueSat":[[2856.0,{"dims":[1,2,1],"data":[0,1,1,5,1.5,1]}],[6504.0,{"dims":[1,2,1],"data":[0,1,1,-5,0.5,1],"srgb":false}]],
             "look":{"dims":[1,2,2],"data":[0,1,1,0,1,1,0,1,1,0,1,1],"srgb":true}}
            """
        let p = try JSONDecoder().decode(CameraProfile.self, from: Data(text.utf8))
        #expect(p.name == "Camera Standard")
        #expect(p.forward.map(\.temperatureK) == [2856, 6504])
        #expect(p.forward[1].matrix[0, 0] == 0.7 && p.forward[0].matrix[2, 1] == 0.1)
        #expect(p.hueSat[0].table == HSVTable(dims: [1, 2, 1], data: [0, 1, 1, 5, 1.5, 1]))
        #expect(p.look?.srgb == true && p.look?.dims == [1, 2, 2])
        #expect(try JSONDecoder().decode(CameraProfile.self, from: JSONEncoder().encode(p)) == p)
        // A profile of matrices alone, and one the server sends with nothing but its name.
        let bare = try JSONDecoder().decode(CameraProfile.self, from: Data(#"{"name":"Apple Standard","forward":[],"hueSat":[],"look":null}"#.utf8))
        #expect(bare.forward.isEmpty && bare.hueSat.isEmpty && bare.look == nil)
        #expect(try JSONDecoder().decode(CameraProfile.self, from: Data(#"{"name":"x"}"#.utf8)) == CameraProfile(name: "x"))
    }

    @Test("Two calibrations are mixed by inverse temperature, and held at each end")
    func byTemperature() throws {
        let p = Self.profile
        #expect(p.forward(at: 2856) == Self.forward(0.015))
        #expect(p.forward(at: 1500) == Self.forward(0.015))
        #expect(p.forward(at: 6504) == Self.forward(0))
        #expect(p.forward(at: 9000) == Self.forward(0))
        // Halfway in inverse temperature.
        let middle = 1 / ((1 / 2856.0 + 1 / 6504.0) / 2)
        #expect(try #require(p.forward(at: middle)).maxDifference(to: Self.forward(0.0075)) < 1e-12)
        let map = try #require(p.hueSat(at: middle))
        #expect(abs(map.data[0] - 2) < 1e-5 && abs(map.data[1] - 1.05) < 1e-5)
        #expect(p.hueSat(at: 2856) == p.hueSat[0].table)
        // In either order in the file.
        var swapped = p
        swapped.forward.reverse()
        #expect(swapped.forward(at: 2856) == Self.forward(0.015))
        // One calibration is itself at any temperature; none is nothing.
        #expect(CameraProfile(name: "one", forward: [p.forward[1]]).forward(at: 3000) == Self.forward(0))
        #expect(CameraProfile(name: "none").forward(at: 3000) == nil)
        #expect(CameraProfile(name: "none").hueSat(at: 3000) == nil)
        // Maps of different divisions aren't mixed: the lower temperature's; a map that isn't valid is no map.
        var odd = p
        odd.hueSat[1].table = Self.table([6, 6, 1], shift: 0, saturation: 1)
        #expect(odd.hueSat(at: middle) == p.hueSat[0].table)
        odd.hueSat = [.init(temperatureK: 5000, table: HSVTable(dims: [6, 1, 1], data: []))]
        #expect(odd.hueSat(at: 5000) == nil)
    }

    @Test("An edit renders with the profile only when it asks, on a RAW, with the camera at hand")
    func whenAsked() {
        let source = CameraProfileSource(camera: Self.camera, profile: Self.profile)
        let asShot = Self.camera.asShot
        let plain = DevelopParameters(recipe(profile: false), asShot: asShot, headroom: 1, isRAW: true, camera: source)
        #expect(plain.profile == nil)
        #expect(plain.whiteBalance == DevelopParameters(EditRecipe(), asShot: asShot, headroom: 1, isRAW: true).whiteBalance)
        let without = DevelopParameters(recipe(), asShot: asShot, headroom: 1, isRAW: true)
        #expect(without.profile == nil && without.whiteBalance == plain.whiteBalance)
        let file = DevelopParameters(recipe(), asShot: asShot, headroom: 1, isRAW: false, camera: source)
        #expect(file.profile == nil && file.whiteBalance == DevelopParameters(EditRecipe(), asShot: asShot, headroom: 1, isRAW: false).whiteBalance)
        let with = DevelopParameters(recipe(), asShot: asShot, headroom: 1, isRAW: true, camera: source)
        #expect(with.profile != nil && with.whiteBalance != plain.whiteBalance)
        // A profile of forward matrices alone has no pass: its matrix is the white balance.
        var matrices = source
        matrices.profile.hueSat = []
        matrices.profile.look = nil
        let forward = DevelopParameters(recipe(), asShot: asShot, headroom: 1, isRAW: true, camera: matrices)
        #expect(forward.profile == nil && forward.whiteBalance == with.whiteBalance)
        // A profile of tables alone keeps the camera's own matrix, as the server packs it.
        var tables = source
        tables.profile.forward = []
        let kept = DevelopParameters(recipe(), asShot: asShot, headroom: 1, isRAW: true, camera: tables)
        #expect(kept.profile != nil && kept.whiteBalance.maxDifference(to: plain.whiteBalance) < 1e-9)
    }

    @Test("A neutral stays neutral through the profile, at the white it is balanced for")
    func neutral() {
        let source = CameraProfileSource(camera: Self.camera, profile: Self.profile)
        let proxy = Self.camera.proxyMatrix(developed: false)
        let baseline = pow(2, 0.4)
        for white in [nil, WhiteBalance(temperature: 3200, tint: 10), WhiteBalance(temperature: 7000, tint: -5)] {
            var r = recipe()
            r.whiteBalance = white
            let p = DevelopParameters(r, asShot: Self.camera.asShot, headroom: 1, isRAW: true, camera: source)
            let mul = Self.camera.resolved(white: white?.chromaticity ?? Self.camera.asShot).mul
            for v in [0.01, 0.18, 0.9] {
                // What the camera records of a grey under that white, as the working image holds it.
                let working = proxy * (RGB(repeating: v) / mul)
                let passed = p.profile?.apply(working) ?? working
                #expect(close(p.whiteBalance * passed, RGB(repeating: v * baseline), 1e-9))
            }
        }
    }

    @Test("The LookTable is read at the person's exposure over the file's own baseline")
    func lookExposure() {
        var camera = Self.camera
        let source = { CameraProfileSource(camera: camera, profile: Self.profile) }
        var r = recipe()
        r.exposure = 1.5
        let stated = DevelopParameters(r, asShot: camera.asShot, headroom: 1, isRAW: true, camera: source())
        #expect(abs((stated.profile?.lookExposure ?? 0) - pow(2, 1.9)) < 1e-12)
        // A file that states none: the person's exposure alone, not the develop's stand-in.
        camera.baselineExposure = nil
        let standIn = DevelopParameters(r, asShot: camera.asShot, headroom: 1, isRAW: true, camera: source())
        #expect(abs((standIn.profile?.lookExposure ?? 0) - pow(2, 1.5)) < 1e-12)
    }

    @Test("A mask layer's white moves over the profile's as over the camera's")
    func maskLayers() {
        let source = CameraProfileSource(camera: Self.camera, profile: Self.profile)
        var r = recipe()
        var layer = MaskLayer.new(.linear)
        layer.temperature = 40
        layer.tint = -20
        r.masks = [layer]
        let asShot = Self.camera.asShot
        let with = DevelopParameters(r, asShot: asShot, headroom: 1, isRAW: true, camera: source)
        var plainRecipe = r
        plainRecipe.cameraProfile = nil
        let plain = DevelopParameters(plainRecipe, asShot: asShot, headroom: 1, isRAW: true)
        let a = MaskParameters(r, global: with, asShot: asShot, headroom: 1, isRAW: true)
        let b = MaskParameters(plainRecipe, global: plain, asShot: asShot, headroom: 1, isRAW: true)
        #expect(a.layers[0]?.cone == b.layers[0]?.cone)
        #expect(a.layers[0]?.cone != RGB(1, 1, 1))
    }
}

/// The phone's camera profile against the server's own code, on the reference harness's vectors.
@Suite("Camera profile, against the server")
struct CameraProfileReferenceTests {
    /// A vectors file of the `camera-profile` case (dev/reference/src/camera_profile.rs).
    struct Vectors: Decodable {
        let name: String
        let camera: CameraColor
        let profile: CameraProfile
        /// Camera-native linear RGB, as the server's proxy holds it.
        let samples: [[Double]]
        let edits: [Edit]

        struct Edit: Decodable {
            let name: String
            let whiteBalance: White?
            let exposureEv: Double
            let resolved: Resolved
            /// Each sample through the server's profile pass, its multipliers and its matrix: linear Rec. 2020,
            /// before the exposure.
            let work: [[Double]]

            struct White: Decodable {
                let temperatureK: Double
                let tint: Double
            }

            struct Resolved: Decodable {
                let temperatureK: Double
                let tint: Double
                let wbMul: [Double]
                let camToWork: [[Double]]
                let lookExposure: Double?
            }
        }
    }

    static let files = ReferenceVectors.files(case: "camera-profile")

    private func close(_ a: RGB, _ b: RGB, _ tolerance: Double) -> Bool {
        let d = a - b
        return max(abs(d.x), abs(d.y), abs(d.z)) < tolerance
    }

    @Test("The vectors kept in the repository are found")
    func found() {
        #expect(Self.files.contains { $0.lastPathComponent == "camera-profile-synthetic.json" })
    }

    /// The owner's aim: max ΔE2000 under 0.5. Both sides are double precision on the same numbers (the server's
    /// uniform is single precision), so what is left is rounding: held a hundred times tighter, so a slip in a
    /// matrix or a table's reading shows.
    static let limit = 0.005

    @Test("Each sample under each edit is the server's colour", arguments: files)
    func againstTheServer(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        let source = CameraProfileSource(camera: v.camera, profile: v.profile)
        let asShot = v.camera.asShot
        let proxy = v.camera.proxyMatrix(developed: false)
        let baseline = pow(2, v.camera.baselineExposure ?? CameraColor.standInBaselineEV)
        #expect(!v.samples.isEmpty && !v.edits.isEmpty)
        for edit in v.edits {
            var r = EditRecipe()
            r.cameraProfile = EditRecipe.fileProfile
            r.whiteBalance = edit.whiteBalance.map { WhiteBalance(temperature: $0.temperatureK, tint: $0.tint) }
            r.exposure = edit.exposureEv
            let p = DevelopParameters(r, asShot: asShot, headroom: 1, isRAW: true, camera: source)
            // The server's own white, multipliers and matrix, for a difference to be found where it starts.
            let resolved = v.camera.resolved(white: r.whiteBalance?.chromaticity ?? asShot)
            #expect(abs(resolved.temperature - edit.resolved.temperatureK) < 0.05, "\(v.name), \(edit.name): temperature")
            #expect(abs(resolved.tint - edit.resolved.tint) < 0.01, "\(v.name), \(edit.name): tint")
            #expect(close(resolved.mul, ReferenceVectors.colour(edit.resolved.wbMul), 1e-5), "\(v.name), \(edit.name): multipliers")
            if let e = edit.resolved.lookExposure {
                #expect(abs((p.profile?.lookExposure ?? 0) - e) < 1e-6 * e, "\(v.name), \(edit.name): look exposure")
            }
            // The phone's working image of each sample, as `ImageDecoder` makes of a proxy; through the pass and the
            // white balance; the baseline the working image carries taken out again, as `work` is before exposure.
            var scene: [RGB] = [], want: [RGB] = [], untabled: [RGB] = []
            var shown: [RGB] = [], shownWant: [RGB] = []
            // The rest of the develop, the same for both: the edit's own, from white-balanced Rec. 2020.
            var rest = p
            rest.profile = nil
            rest.whiteBalance = Matrix3(diagonal: SIMD3(repeating: baseline))
            for (i, sample) in v.samples.enumerated() {
                let working = proxy * ReferenceVectors.colour(sample)
                let server = ReferenceVectors.colour(edit.work[i])
                scene.append(p.whiteBalance * (p.profile?.apply(working) ?? working) / baseline)
                untabled.append(p.whiteBalance * working / baseline)
                want.append(server)
                shown.append(Develop.apply(working, p))
                shownWant.append(Develop.apply(server, rest))
            }
            // On the scene's light (1 is the sensor's clip), and as the photo is shown, through the develop.
            let onScene = ReferenceVectors.Difference(scene, want)
            let asShown = ReferenceVectors.Difference(shown, shownWant)
            print("camera profile, \(v.name), \(edit.name): scene \(onScene); developed \(asShown)")
            #expect(onScene.max < Self.limit, "\(v.name), \(edit.name), scene: \(onScene); sample \(v.samples[onScene.worst])")
            // The vectors do test the tables: without the pass, the phone is far from them.
            #expect(ReferenceVectors.Difference(untabled, want).max > 2, "\(v.name), \(edit.name): the tables move nothing")
            #expect(asShown.max < Self.limit, "\(v.name), \(edit.name), developed: \(asShown); sample \(v.samples[asShown.worst])")
        }
    }
}
