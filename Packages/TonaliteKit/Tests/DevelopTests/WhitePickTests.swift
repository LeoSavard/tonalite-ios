// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The white balance eyedropper (WhitePick.swift): the square it reads, and the white it finds makes that colour grey.

import ColorScience
@testable import Develop
import Testing

@Suite("The white balance eyedropper")
struct WhitePickTests {
    /// Two calibrations, as a camera of the server's has.
    static let camera = CameraColor(asShotMul: [1.9, 1, 1.6], calibrations: [
        .init(temperatureK: 2856, xyzToCamera: [[0.98, -0.42, -0.05], [-0.54, 1.38, 0.17], [-0.06, 0.22, 0.61]]),
        .init(temperatureK: 6504, xyzToCamera: [[0.85, -0.29, -0.07], [-0.46, 1.27, 0.21], [-0.08, 0.17, 0.69]]),
    ])

    /// How far `c` is from grey, in ΔE2000, at middle grey's luminance.
    static func offGrey(_ c: SIMD3<Double>) -> Double {
        let toXYZ = RGBColorSpace.rec2020.toXYZ
        let at = c * (0.18 / (toXYZ * c).y)
        return DeltaE.ciede2000(Lab(xyz: toXYZ * at), Lab(xyz: toXYZ * SIMD3(repeating: 0.18)))
    }

    /// Half a step of the Tint slider, which holds whole numbers as the web's does: under what an eye tells apart (1).
    static let halfStep = 0.5

    @Test("What is picked comes out grey, with the camera and without, to the sliders' whole steps")
    func grey() throws {
        for camera in [Self.camera, nil] as [CameraColor?] {
            let asShot = camera?.asShot ?? WhitePoint.d65
            for c in [SIMD3(0.36, 0.33, 0.26), SIMD3(0.045, 0.033, 0.020), SIMD3(0.24, 0.33, 0.44), SIMD3(0.7, 0.7, 0.7)] {
                guard case .white(let w) = WhitePick.outcome([c, c * 1.1, c * 0.9], negative: nil, asShot: asShot, camera: camera) else {
                    Issue.record("nothing picked from \(c)")
                    continue
                }
                #expect(w.temperature == w.temperature.rounded() && w.tint == w.tint.rounded())
                let out = DevelopParameters.whiteBalance(asShot: asShot, target: w.chromaticity, camera: camera) * c
                #expect(Self.offGrey(out) < Self.halfStep, "\(c), \(camera == nil ? "no camera" : "the camera"): \(w), \(out)")
            }
        }
    }

    @Test("On a film negative the picked colour is grey once inverted")
    func negative() throws {
        let negative = Negative(base: [0.62, 0.34, 0.21], gamma: 0.6)
        let c = SIMD3(0.11, 0.05, 0.026), asShot = Self.camera.asShot
        guard case .white(let w) = WhitePick.outcome([c], negative: negative, asShot: asShot, camera: Self.camera) else {
            Issue.record("nothing picked")
            return
        }
        #expect(w.temperature > 2000 && w.temperature < 12000 && abs(w.tint) < 150, "\(w): held at a slider's end, it proves nothing")
        #expect(Self.offGrey(DevelopParameters.whiteBalance(asShot: asShot, target: w.chromaticity, camera: Self.camera) * negative.invert(c)) < Self.halfStep)
    }

    @Test("A spot with nothing to go by says why")
    func nothing() {
        #expect(WhitePick.outcome([], negative: nil, asShot: WhitePoint.d65, camera: nil) == .clipped)
        #expect(WhitePick.outcome([.zero, .zero], negative: nil, asShot: WhitePoint.d65, camera: nil) == .dark)
        #expect(WhitePick.outcome([SIMD3(0.2, 0.1, -0.01)], negative: nil, asShot: WhitePoint.d65, camera: nil) == .dark)
        #expect(WhitePick.isAtWhite(SIMD3(repeating: 1)) && !WhitePick.isAtWhite(SIMD3(repeating: 0.8)))
    }

    @Test("The square read is about nine points of the screen, held to 3 to 33 pixels, inside the photo")
    func patch() {
        func side(_ s: Double) -> Int { WhitePick.patch(at: SIMD2(0.5, 0.5), width: 2000, height: 1000, pixelsPerPoint: s).x.count }
        #expect(side(0.1) == 3 && side(1) == 9 && side(2) == 17 && side(50) == 33)
        let corner = WhitePick.patch(at: SIMD2(0, 1), width: 2000, height: 1000, pixelsPerPoint: 1)
        #expect(corner.x == 0..<5 && corner.y == 995..<1000)
    }
}
