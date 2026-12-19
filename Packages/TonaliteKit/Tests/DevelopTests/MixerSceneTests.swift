// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where a RAW's mixer acts (tonality-editor, shaders/client/develop.wgsl: the look stage with `Mixer::scene`, the
// OKLab mixer after the tones without it; pack.rs's `pipeline.y`).

import ColorScience
import Foundation
import Testing
@testable import Develop

struct MixerSceneTests {
    @Test func aRAWsMixerActsOnTheSceneOrAfterTheTones() {
        var r = EditRecipe()
        r.mixer.bands[3] = MixerBand(hue: 40, saturation: 30, luminance: 0)
        let green = RGB(0.05, 0.3, 0.05)
        let scene = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        r.mixerScene = false
        let after = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(scene.mixerScene && !after.mixerScene)
        let plain = Develop.apply(green, DevelopParameters(EditRecipe(), asShot: WhitePoint.d65, headroom: 1, isRAW: true))
        let a = Develop.apply(green, scene), b = Develop.apply(green, after)
        #expect(a.distance(to: plain) > 1e-3 && b.distance(to: plain) > 1e-3 && a.distance(to: b) > 1e-4)
        // A developed file's is after its tones whatever the recipe says.
        #expect(!DevelopParameters(EditRecipe(), asShot: WhitePoint.d65, headroom: 1, isRAW: false).mixerScene)
    }
}
