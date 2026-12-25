// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo of Tonalité's own camera opens at the exposure it states, any other camera's at the stand-in.

import ColorScience
import Foundation
import RawDecode
import Still
import Testing

@Test func aPhotoOfOurOwnCameraOpensAsItsPreviewShowedIt() throws {
    var dng = MosaicDNG(width: 64, height: 48, sensels: [UInt16](repeating: 1000, count: 64 * 48), pattern: [2, 1, 1, 0],
                        black: 256, white: 4095, cameraToXYZ: [0.6, 0.3, 0.05, 0.25, 0.7, 0.05, 0.02, 0.1, 0.97])
    dng.baselineExposure = 3.387
    let own = try DNGFile.unpack(try dng.data())
    #expect(abs((own.camera.baselineExposure ?? 0) - 3.387) < 1e-5)
    // And through what the editor opens every RAW with, which puts the colour together again.
    #expect(try RawFile.unpack(try dng.data()).camera.baselineExposure == own.camera.baselineExposure)
    #expect(RawFile.camera(try dng.data())?.baselineExposure == own.camera.baselineExposure)
    // Its picture is that much over the stand-in's.
    var plain = own.camera
    plain.baselineExposure = nil
    let (a, b) = (own.camera.proxyMatrix(developed: false), plain.proxyMatrix(developed: false))
    #expect(abs((a * SIMD3(1, 1, 1)).y / (b * SIMD3(1, 1, 1)).y - pow(2, 3.387 - CameraColor.standInBaselineEV)) < 1e-6)
    dng.software = "Another app"
    #expect(try DNGFile.unpack(try dng.data()).camera.baselineExposure == nil)
    #expect(DNGFile.ownExposure(try dng.data()) == nil)
}
