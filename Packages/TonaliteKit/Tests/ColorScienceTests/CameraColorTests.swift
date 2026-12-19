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
