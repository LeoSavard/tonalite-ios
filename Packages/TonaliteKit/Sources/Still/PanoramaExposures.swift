// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama whose directions are each exposed for what they see (docs/PANORAMA.md, "Each direction exposed on its
// own"): how much light a direction is given, from what the camera chose for it and what its neighbours were given, and
// how that light is split between the length of a frame, the ISO and the number of frames. Plain Swift, tested on Linux.
//
// The camera's own choice for each direction is what keeps a dark corner and a bright one both well exposed. Between
// two neighbours it is held to `apart`: what they share must be there in both, under white in the one given more light
// and over the noise in the one given less, for the merge to match them, to find what is between their exposures, and
// to go from one to the other without a step in the noise.

import Foundation

public struct PanoramaExposures: Sendable, Equatable {
    /// The most light a direction is given against a neighbour's, or the least: four times, two stops.
    public static let apart = 4.0

    /// A direction taken: where it looked, and the light its frames were given (seconds × ISO).
    struct Given: Sendable, Equatable {
        var rotation: Rotation
        var light: Double
    }

    private(set) var given: [Given] = []

    public init() {}

    public var isEmpty: Bool { given.isEmpty }

    /// A direction was taken, `light` seconds × ISO a frame.
    public mutating func add(_ rotation: Rotation, light: Double) {
        guard light > 0, light.isFinite else { return }
        given.append(Given(rotation: rotation, light: light))
    }

    /// The light for a direction the camera would give `metered`: that, but no further than `apart` from what each of
    /// its neighbours, the directions looking less than `reach` radians from it, was given. Neighbours too far from one
    /// another for both to be kept to: half way between the two limits.
    public func light(metered: Double, looking: Rotation, reach: Double) -> Double {
        let near = given.filter { PanoramaGuide.angle($0.rotation.forward, looking.forward) < reach }.map(\.light)
        guard let least = near.min(), let most = near.max() else { return metered }
        let (low, high) = (most / Self.apart, least * Self.apart)
        guard low <= high else { return (low * high).squareRoot() }
        return min(max(metered, low), high)
    }

    /// `light` (seconds × ISO) as frames for a hand held still: each no longer than a pixel of blur from that hand
    /// (`steady`, radians a second; `focal`, pixels), at the ISO that then asks for; where the ISO ends, longer, up to
    /// `loosest` pixels of blur; where the ISO begins, shorter. `own`: how long the camera's own frame was: what
    /// shorter ones hold less of, more of them make up, from `frames` up to `most` (`PanoramaSurvey.split`, for an
    /// exposure that need not be the camera's own).
    public static func split(light: Double, own: Double, limits: Bracketing.Limits, focal: Double, frames: Int,
                             steady: Double = 0.02, most: Int = Bracketing.burstFrames, loosest: Double = 4) -> PanoramaSurvey.Split {
        let blurLimit = 1 / max(steady * focal, 1e-9)
        let longest = max(limits.shortest, limits.longest)
        var seconds = min(max(blurLimit, limits.shortest), longest)
        var iso = light / seconds
        if iso > limits.iso.upperBound {
            iso = limits.iso.upperBound
            seconds = max(seconds, min(longest, blurLimit * max(loosest, 1), light / iso))
        } else if iso < limits.iso.lowerBound {
            iso = limits.iso.lowerBound
            seconds = max(limits.shortest, light / iso)
        }
        let wanted = (Double(frames) * own / seconds).rounded(.up)
        let burst = max(frames, wanted.isFinite ? Int(min(Double(most), wanted)) : frames)
        return PanoramaSurvey.Split(exposureSeconds: seconds, iso: iso, burst: burst, blurPixels: steady * seconds * focal, note: nil)
    }
}
