// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import ColorScience

@Suite("Camera colour")
struct CameraColorTests {
    /// Adobe's coefficients for the Nikon D850 as tonality-editor's own test holds them (crates/color/src/camera.rs).
    static let d850 = CameraColor(
        asShotMul: [2.0996, 1, 1.4453],
        calibrations: [CameraColor.Calibration(temperatureK: 6504, xyzToCamera: [
            [1.0405, -0.3755, -0.1270], [-0.5461, 1.3787, 0.1793], [-0.1040, 0.2015, 0.6785],
        ])])

    @Test("A developed file's proxy matrix is its colour space's conversion to Rec. 2020")
    func developed() {
        let m = CameraColor.developed(.sRGB).proxyMatrix(developed: true)
        #expect(m.maxDifference(to: RGBColorSpace.sRGB.conversion(to: .rec2020)) < 1e-6)
        #expect(CameraColor.developed(.sRGB).asShot.x.isClose(to: WhitePoint.d65.x))
        #expect(CameraColor.developed(.sRGB).asShot.y.isClose(to: WhitePoint.d65.y))
    }

    @Test("The as-shot white resolves to its own multipliers, and camera white comes out white")
    func asShot() {
        let camera = Self.d850
        let white = camera.asShot
        let r = camera.resolved(white: white)
        #expect(r.temperature > 4000 && r.temperature < 7000)
        #expect(r.mul.x.isClose(to: 2.0996, within: 1e-4))
        #expect(r.mul.z.isClose(to: 1.4453, within: 1e-4))
        let out = r.camToRec2020 * SIMD3(1, 1, 1)
        #expect(out.x.isClose(to: 1) && out.y.isClose(to: 1) && out.z.isClose(to: 1))
        // The proxy's camera-native grey (the as-shot white divided out) is grey in the working image, at the
        // server's baseline exposure.
        let grey = camera.proxyMatrix(developed: false) * SIMD3(0.18 / 2.0996, 0.18, 0.18 / 1.4453)
        let expected = 0.18 * pow(2, CameraColor.standInBaselineEV)
        #expect(grey.x.isClose(to: expected, within: 1e-4) && grey.y.isClose(to: expected, within: 1e-4) && grey.z.isClose(to: expected, within: 1e-4))
    }

    @Test("Two calibrations interpolate by inverse temperature and clamp beyond them")
    func interpolation() {
        var camera = Self.d850
        let a = camera.calibrations[0]
        var b = a
        b.temperatureK = 2856
        b.xyzToCamera[0][0] = 2.0
        camera.calibrations = [a, b]
        #expect(camera.xyzToCamera(at: 2000)[0, 0].isClose(to: 2.0))
        #expect(camera.xyzToCamera(at: 10000)[0, 0].isClose(to: 1.0405))
        let mid = 2 / (1 / 2856.0 + 1 / 6504.0)
        #expect(camera.xyzToCamera(at: mid)[0, 0].isClose(to: (2.0 + 1.0405) / 2, within: 1e-6))
    }

    /// The D850 with a second calibration under tungsten (2856 K), of formulas: a camera of a real one's shape, whose
    /// neutral differs from light to light.
    static let twoLights: CameraColor = {
        var camera = d850
        var warm = camera.calibrations[0]
        warm.temperatureK = 2856
        for r in 0..<3 { for k in 0..<3 { warm.xyzToCamera[r][k] *= [1.25, 1.0, 0.7][r] } }
        camera.calibrations = [warm, camera.calibrations[0]]
        return camera
    }()

    @Test("Rebalancing to the white the image was developed at is the identity")
    func rebalanceIdentity() {
        let camera = Self.twoLights
        let shot = camera.asShot
        #expect(camera.rebalance(from: shot, to: shot).maxDifference(to: .identity) < 1e-12)
        #expect(camera.rebalance(from: WhitePoint.d50, to: WhitePoint.d50).maxDifference(to: .identity) < 1e-12)
    }

    @Test("Rebalancing takes the as-shot development to the server's at the chosen white, by hand; the baseline cancels")
    func rebalanceIsTheServers() {
        // Shot under D65: the multipliers those that make D65 grey, so the as-shot white is D65.
        var camera = Self.twoLights
        let atD65 = camera.resolved(white: WhitePoint.d65).mul
        camera.asShotMul = [atD65.x, atD65.y, atD65.z]
        #expect(abs(camera.asShot.x - WhitePoint.d65.x) < 1e-9 && abs(camera.asShot.y - WhitePoint.d65.y) < 1e-9)
        let target = WhiteBalance(temperature: 4000, tint: 0).chromaticity
        // The server's rendering at the target, by hand from camera.rs's `resolve` and pack.rs: the matrix at the
        // target's temperature, the camera's neutral under it, the multipliers, the inverse, Bradford to D65,
        // Rec. 2020, the rows normalised so the white is white; the shader multiplies by `mul`, then by the matrix.
        let cm = camera.xyzToCamera(at: WhiteBalance(target).temperature)
        let n = cm * target.xyz()
        let mul = SIMD3(n.y / n.x, 1, n.y / n.z)
        var m = RGBColorSpace.rec2020.fromXYZ * ChromaticAdaptation.matrix(from: target, to: WhitePoint.d65)
            * cm.inverse * Matrix3(diagonal: SIMD3(repeating: 1) / mul)
        let w = m * SIMD3(1, 1, 1)
        m = Matrix3(rows: m.rows.0 / w.x, m.rows.1 / w.y, m.rows.2 / w.z)
        for baseline in [nil, 0.0, 4.13] as [Double?] {
            camera.baselineExposure = baseline
            let gain = pow(2, baseline ?? CameraColor.standInBaselineEV)
            let rebalance = camera.rebalance(from: camera.asShot, to: target)
            for c in [SIMD3(0.2, 0.3, 0.1), SIMD3(0.05, 0.04, 0.09), SIMD3(1.2, 0.9, 0.7)] {
                // The working image the phone's decoder makes (the baseline in it), rebalanced.
                let phone = rebalance * (camera.proxyMatrix(developed: false) * c)
                // The server: `mul`, exposure (the baseline), the matrix.
                let server = m * (gain * SIMD3(mul.x * c.x, c.y, mul.z * c.z))
                #expect(phone.distance(to: server) < 1e-9 * gain, "baseline \(String(describing: baseline)): \(phone) against \(server)")
            }
        }
        // Not the identity, nor a diagonal: the camera's own colours move.
        #expect(camera.rebalance(from: camera.asShot, to: target).maxDifference(to: .identity) > 0.05)
    }

    @Test("The white that neutralises a colour of the image is the one the camera's model makes it grey under")
    func neutralisingWhite() {
        let camera = Self.twoLights
        let asShot = camera.asShot
        // The camera's own white, as the proxy shows it, is grey: the as-shot white back.
        let shown = camera.proxyMatrix(developed: false) * (camera.xyzToCamera(at: camera.resolved(white: asShot).temperature) * asShot.xyz())
        #expect(abs(shown.x - shown.y) < 1e-9 * shown.y && abs(shown.z - shown.y) < 1e-9 * shown.y, "\(shown)")
        let back = camera.white(neutralising: shown, developedAt: asShot)
        #expect(abs(back.x - asShot.x) < 1e-9 && abs(back.y - asShot.y) < 1e-9)
        // Any colour: rendered at the white picked for it, it is grey; the baseline (in the proxy) changes nothing.
        for c in [SIMD3(0.2, 0.3, 0.1), SIMD3(0.05, 0.04, 0.09), SIMD3(1.2, 0.9, 0.7)] {
            for baseline in [nil, 2.5] as [Double?] {
                var cam = camera
                cam.baselineExposure = baseline
                let mean = cam.proxyMatrix(developed: false) * c
                let white = cam.white(neutralising: mean, developedAt: asShot)
                let out = cam.rebalance(from: asShot, to: white) * mean
                #expect(abs(out.x - out.y) < 1e-9 * out.y && abs(out.z - out.y) < 1e-9 * out.y, "\(c) \(String(describing: baseline)): \(out)")
            }
        }
        // A colour with no direction: the as-shot white.
        let none = camera.white(neutralising: SIMD3(repeating: 0), developedAt: asShot)
        #expect(none.x == asShot.x && none.y == asShot.y)
    }

    @Test("The server's JSON reads")
    func json() throws {
        let data = Data("""
        {"asShotMul":[2.0,1.0,1.5],"calibrations":[{"temperatureK":6504.0,"xyzToCamera":[[1,0,0],[0,1,0],[0,0,1]]}],"baselineExposure":4.13}
        """.utf8)
        let camera = try JSONDecoder().decode(CameraColor.self, from: data)
        #expect(camera.asShotMul == [2, 1, 1.5])
        #expect(camera.baselineExposure == 4.13)
        #expect(camera.calibrations.count == 1)
    }
}

private extension Double {
    func isClose(to other: Double, within tolerance: Double = 1e-9) -> Bool { abs(self - other) <= tolerance }
}
