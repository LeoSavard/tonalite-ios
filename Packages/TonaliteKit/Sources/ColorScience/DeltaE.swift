// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// CIEDE2000 colour difference, implemented from Sharma, Wu and Dalal (2005), "The CIEDE2000 Color-Difference
// Formula: Implementation Notes, Supplementary Test Data, and Mathematical Observations" (see NOTICE).

import Foundation

public enum DeltaE {
    /// What `ciede2000` is, as the parity contract names it (the server's `parity::DELTA_E`, held by
    /// PipelineContractTests as `parity.deltaE`): CIEDE2000 as Sharma, Wu and Dalal (2005) write it.
    public static let definition = "ciede2000-sharma2005"

    /// ΔE00 between two colours, with the parametric factors kL = kC = kH = 1 unless given.
    public static func ciede2000(_ c1: Lab, _ c2: Lab, kL: Double = 1, kC: Double = 1, kH: Double = 1) -> Double {
        let pow25to7 = 6_103_515_625.0  // 25^7
        let deg = Double.pi / 180

        let cStar1 = hypot(c1.a, c1.b)
        let cStar2 = hypot(c2.a, c2.b)
        let cBar7 = pow((cStar1 + cStar2) / 2, 7)
        let g = 0.5 * (1 - (cBar7 / (cBar7 + pow25to7)).squareRoot())

        let a1 = (1 + g) * c1.a
        let a2 = (1 + g) * c2.a
        let cp1 = hypot(a1, c1.b)
        let cp2 = hypot(a2, c2.b)

        func hue(_ b: Double, _ a: Double) -> Double {
            if a == 0 && b == 0 { return 0 }
            let h = atan2(b, a) / deg
            return h < 0 ? h + 360 : h
        }
        let hp1 = hue(c1.b, a1)
        let hp2 = hue(c2.b, a2)

        let dL = c2.l - c1.l
        let dC = cp2 - cp1
        let chromaProduct = cp1 * cp2
        var dh = 0.0
        if chromaProduct != 0 {
            dh = hp2 - hp1
            if dh > 180 { dh -= 360 } else if dh < -180 { dh += 360 }
        }
        let dH = 2 * chromaProduct.squareRoot() * sin(dh / 2 * deg)

        let lBar = (c1.l + c2.l) / 2
        let cBarP = (cp1 + cp2) / 2
        var hBar = hp1 + hp2
        if chromaProduct != 0 {
            if abs(hp1 - hp2) <= 180 {
                hBar /= 2
            } else {
                hBar = hBar < 360 ? (hBar + 360) / 2 : (hBar - 360) / 2
            }
        }

        let t = 1 - 0.17 * cos((hBar - 30) * deg) + 0.24 * cos(2 * hBar * deg)
            + 0.32 * cos((3 * hBar + 6) * deg) - 0.20 * cos((4 * hBar - 63) * deg)
        let dTheta = 30 * exp(-pow((hBar - 275) / 25, 2))
        let cBarP7 = pow(cBarP, 7)
        let rC = 2 * (cBarP7 / (cBarP7 + pow25to7)).squareRoot()
        let lOff = (lBar - 50) * (lBar - 50)
        let sL = 1 + 0.015 * lOff / (20 + lOff).squareRoot()
        let sC = 1 + 0.045 * cBarP
        let sH = 1 + 0.015 * cBarP * t
        let rT = -sin(2 * dTheta * deg) * rC

        let l = dL / (kL * sL)
        let c = dC / (kC * sC)
        let h = dH / (kH * sH)
        return (l * l + c * c + h * h + rT * c * h).squareRoot()
    }
}
