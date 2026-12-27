// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop's spellings held to the server's (docs/PARITY.md, "Numerics"): the transfer functions' clamps
// (`srgb_encode1`, `srgb_decode1`, `tone_encode`, `tone_decode`), the user's curve past white, the headroom constant
// and the signed cube root.

import ColorScience
@testable import Develop
import Foundation
import Testing

@Suite("The develop's numerics are the server's")
struct NumericsTests {
    @Test("encode and decode clamp to white, as srgb_encode1 and srgb_decode1 do")
    func clampedTransfer() {
        // A value a hair over white encodes as white does, exactly: the clamp, not the curve, decides.
        #expect(Tone.encode(1 + 1e-6) == Tone.encode(1))
        #expect(Tone.encode(4) == Tone.encode(1))
        #expect(Tone.decode(1 + 1e-6) == Tone.decode(1))
        #expect(Tone.decode(1.5) == 1)
        #expect(Tone.encode(-0.1) == 0 && Tone.decode(-0.1) == 0)
        // Within the range, the IEC 61966-2-1 curve as before.
        #expect(abs(Tone.encode(0.18) - Tone.greyEncoded) < 1e-10)
        #expect(abs(Tone.decode(Tone.greyEncoded) - 0.18) < 1e-10)
        #expect(abs(Tone.encode(0.001) - 0.01292) < 1e-12)
    }

    @Test("With headroom, tone_encode reaches it and tone_decode passes white; at headroom 1 both are the clamped forms")
    func headroomTransfer() {
        #expect(Tone.encode(2, headroom: 4) == 1.055 * pow(2, 1 / 2.4) - 0.055)
        #expect(Tone.encode(5, headroom: 4) == Tone.encode(4, headroom: 4))
        #expect(Tone.encode(2, headroom: 1) == Tone.encode(1))
        #expect(Tone.decode(1.2, headroom: 1) == Tone.decode(1))
        #expect(Tone.decode(1.2, headroom: 4) == pow((1.2 + 0.055) / 1.055, 2.4))
        #expect(Tone.decode(-0.5, headroom: 4) == 0)
        // Round trips, as the HDR develop needs them.
        for h in [1.0, 2.5, 4] {
            #expect(abs(Tone.decode(Tone.encode(h, headroom: h), headroom: h) - h) < 1e-12)
        }
    }

    @Test("The user's curve continues past white on an HDR screen alone; a layer's whatever the screen")
    func curvePastWhite() {
        let lut = Tone.curveLUT([CurvePoint(0, 0), CurvePoint(1, 0.9)])
        #expect(Tone.sample(lut, 1.1, headroom: 1) == lut[lut.count - 1])
        #expect(abs(Tone.sample(lut, 1.1, headroom: 2) - (lut[lut.count - 1] + 0.1)) < 1e-12)
        #expect(abs(Tone.sample(lut, 1.1) - (lut[lut.count - 1] + 0.1)) < 1e-12)
        #expect(Tone.sample(lut, 0.5, headroom: 2) == Tone.sample(lut, 0.5))
    }

    @Test("HEADROOM_STOPS is the server's digits, and log2(1/0.18) as a Float")
    func headroomStops() {
        #expect(Tone.headroomStops == 2.47393118833241)
        #expect(Float(Tone.headroomStops) == Float(log2(1 / 0.18)))
        #expect(abs(Tone.headroomStops - log2(1 / 0.18)) < 1e-14)
    }

    @Test("The signed cube root is odd, and Foundation's cbrt to the last few digits")
    func signedCubeRoot() {
        for x in [1e-9, 0.001, 0.18, 0.5, 1, 27, 1000] {
            #expect(abs(cbrtSigned(x) - cbrt(x)) < 1e-15 * max(cbrt(x), 1))
            #expect(cbrtSigned(-x) == -cbrtSigned(x))
        }
        #expect(cbrtSigned(0) == 0)
    }

    @Test("The shoulder's order is held off 1 as straight_stops holds it")
    func straightStopsOrder() {
        // The straight segment, the shoulder, and the top: the same at order 3 and at an order below 1's guard.
        let w = 4.65, room = Tone.headroomStops
        #expect(Tone.straightStops(0.5, white: w, order: 3, headroom: room) == 0.5)
        #expect(Tone.straightStops(w, white: w, order: 3, headroom: room) == room)
        #expect(Tone.straightStops(2, white: w, order: 0.5, headroom: room) == Tone.straightStops(2, white: w, order: 1.000001, headroom: room))
    }
}
