// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's bracket and burst (docs/PHOTO-MODE.md, "Brackets and bursts"): how many frames, how far apart, and
// how a frame of a bracket is exposed against the shot's own exposure. The camera (Capture's StillCamera) and the
// simulator's stand-in (TestChart) both take theirs from here. Plain Swift, tested on Linux.

import Foundation

public enum Bracketing {
    /// A bracket's frames, in the order taken, in stops from the shot's own exposure: that exposure first (the
    /// moment the shutter was pressed, with nothing to wait for), then two stops under and two over.
    ///
    /// Three frames two stops apart. The sensor's frames are 12 bits: twelve stops from white to one level at
    /// most, fewer to its noise. Two stops under holds highlights four times brighter than the shot clips at; two
    /// over has four times the light in the shadows, their noise halved: four stops more in all. Two stops is also
    /// what the merge is tested at: neighbours still expose most of the picture well together, so each frame's
    /// real step is measured on thousands of places and a thing that moved is told from noise. Frames three stops
    /// apart share less; five frames take twice as long to take, by hand.
    public static let steps: [Double] = [0, -2, 2]

    /// A burst's frames. Eight of one exposure have 1/√8 of one's noise, a stop and a half; sixteen would gain
    /// half a stop more for twice the time (over half a second at 30 frames a second, for a hand to move in),
    /// twice the files (26 MB a frame) and twice the merge.
    public static let burstFrames = 8

    /// What the camera can do for one frame.
    public struct Limits: Sendable, Equatable {
        public var iso: ClosedRange<Double>
        /// The shortest exposure, seconds.
        public var shortest: Double
        /// The longest exposure a frame may have without the stream slowing further than it already may: the
        /// camera's own exposure goes no longer either.
        public var longest: Double

        public init(iso: ClosedRange<Double>, shortest: Double, longest: Double) {
            (self.iso, self.shortest, self.longest) = (iso, shortest, longest)
        }
    }

    /// The exposure `stops` from `seconds` at `iso`, keeping the most light it can:
    ///
    /// - Darker: the ISO lowered first, as far as it goes, then the shutter shortened. A lower ISO lets the same
    ///   light in and clips two stops later: the highlights are held with nothing lost in the shadows. A shorter
    ///   shutter holds them by letting less in.
    /// - Brighter: the shutter lengthened first, as far as a frame may be (`Limits.longest`; never shorter than it
    ///   was), then the ISO raised. A longer shutter is more light, which is what the shadows lack; a higher ISO
    ///   alone is the same light read with a little less noise.
    ///
    /// Where the camera's limits stop it short, what it reaches: the frame's own metadata says what it got, and
    /// the merge measures the step.
    public static func exposure(seconds: Double, iso: Double, stops: Double, limits: Limits) -> (seconds: Double, iso: Double) {
        let times = pow(2, stops)
        guard seconds > 0, iso > 0, times.isFinite, times != 1 else { return (seconds, iso) }
        func clampISO(_ i: Double) -> Double { min(max(i, limits.iso.lowerBound), limits.iso.upperBound) }
        if times < 1 {
            let i = min(iso, clampISO(iso * times))
            let s = max(min(seconds, limits.shortest), seconds * times * iso / i)
            return (s, i)
        }
        let s = max(seconds, min(seconds * times, limits.longest))
        let i = max(iso, clampISO(iso * times * seconds / s))
        return (s, i)
    }

    /// Whether a frame's own metadata shows the exposure asked for: its time and its ISO each within a sixth of a
    /// stop (an ISO is written as a whole number, and the sensor's times are whole lines).
    public static func shows(seconds: Double?, iso: Double?, asked: (seconds: Double, iso: Double)) -> Bool {
        guard let seconds, let iso, seconds > 0, iso > 0 else { return false }
        return abs(log2(seconds / asked.seconds)) < 1.0 / 6 && abs(log2(iso / asked.iso)) < 1.0 / 6
    }
}
