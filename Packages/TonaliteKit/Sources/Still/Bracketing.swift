// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's bracket and burst (docs/PHOTO-MODE.md, "Brackets and bursts"): how many frames, and how
// each is exposed, from what the first of them shows. The camera (Capture's StillCamera) and the
// simulator's stand-in (TestChart) both take theirs from here. Plain Swift, tested on Linux.

import Foundation

public enum Bracketing {
    /// The frames a series begins with, at the shot's own exposure: the moment the shutter was pressed, and what the
    /// others are held against when they are merged, the sharpest of the three. Three, not one: a frame like the
    /// reference says the most about its edges.
    public static let ownFrames = 3

    /// A bracket's frames brighter than the shot's own, and by how many stops more light: the shadows' noise. On made-up
    /// brackets of a real scene, two of them after three of the shot's own were half a decibel better than three after
    /// one (docs/MERGES.md, "From the sensels").
    public static let brighterFrames = 2
    public static let brighterStops = 2.5

    /// How many stops darker than the frame before each darker frame of a bracket is, and how many there are at most:
    /// only while something is too bright for the darkest frame so far.
    public static let darkerStops = 2.0
    public static let darkerFrames = 2

    /// A burst's frames. Eight of one exposure have 1/√8 of one's noise, a stop and a half; sixteen would gain
    /// half a stop more for twice the time (over half a second at 30 frames a second, for a hand to move in),
    /// twice the files (26 MB a frame) and twice the merge.
    public static let burstFrames = 8

    /// The share of the sensor's white a burst's brighter frames bring the picture's brightest to: the sensor's
    /// values bend from 0.7 (docs/MERGES.md).
    public static let brightest = 0.65

    /// The share of the sensor's white from which a frame does not hold what it saw, and the share of its sensels that
    /// may be there before a darker frame is worth its time. An iPhone 17 Pro's sensels bend from 0.7 of white and
    /// some stop at 0.86.
    public static let lost = 0.8
    public static let lostShare = 5e-5

    /// By how many stops a frame of an exposure set records more than one the camera chose, for the same time and
    /// ISO, until one has shown it: it leaves less of its ISO to the DNG's BaselineExposure. In the owner's first two
    /// brackets 0.6 over, and 0.7 and 1.5 under.
    public static let setGives = 0.5

    /// What a frame's sensels show of how it is exposed.
    public struct Seen: Sendable, Equatable {
        /// The level 99.9 % of them are under, as a share of the sensor's white.
        public var bright: Double
        /// The share of them at `lost` or above.
        public var lost: Double

        public init(bright: Double, lost: Double) { (self.bright, self.lost) = (bright, lost) }

        /// From a frame as it came: one block of 2 × 2 of its sensels in sixteen.
        public init(_ f: ShotWriter.Frame) {
            var counts = [Int](repeating: 0, count: 4096), n = 0
            let (w, h, row) = (f.camera.width, f.camera.height, f.bytesPerRow)
            f.packed.withUnsafeBytes { bytes in
                guard bytes.count >= row * h else { return }
                for y in stride(from: 0, to: h - 1, by: 8) { for v in 0..<2 {
                    for i in stride(from: (y + v) * row, to: (y + v) * row + w / 2 * 3 - 2, by: 12) {
                        let low = Int(bytes[i + 2])
                        counts[Int(bytes[i]) << 4 | low & 0xF] += 1
                        counts[Int(bytes[i + 1]) << 4 | low >> 4] += 1
                        n += 2
                    }
                } }
            }
            let black = Double(f.black), range = max(Double(f.white) - black, 1), from = Int((black + Bracketing.lost * range).rounded(.up))
            var (over, k) = (0, 4095)
            while k > 0, over + counts[k] <= n / 1000 { over += counts[k]; k -= 1 }
            bright = n > 0 ? max(0, (Double(k) - black) / range) : 1
            lost = n > 0 && from < 4096 ? Double(counts[max(from, 0)...].reduce(0, +)) / Double(n) : 0
        }
    }

    /// A series as it is taken: how many frames at the shot's own exposure, then what to ask the camera for next, from
    /// what came. The stops are of the light the sensor recorded (`ShotWriter.Frame.recorded`), which is not what a
    /// frame's time and ISO say.
    public struct Plan: Sendable {
        /// Frames to ask for: how many, and at what exposure.
        public struct Ask: Sendable, Equatable {
            public var frames: Int
            public var seconds: Double
            public var iso: Double
            /// The stops from the shot's own time and ISO.
            public var stops: Double
        }

        public let kind: Shot.Series
        /// How many frames at the shot's own exposure, its first with them.
        public private(set) var own: Int
        /// How many frames there will be in all, as far as is known.
        public private(set) var count: Int

        private let seconds: Double
        private let iso: Double
        private let recorded: Double
        private let limits: Limits
        /// What a frame of an exposure set records beside what is asked, in stops.
        private var gives: Double
        /// Whether the darkest frame so far does not hold all it saw, and its stops.
        private var tooBright: Bool
        private var darkest = 0.0
        private var darker = 0
        private var brighter: Ask?
        private var asked: Ask?

        /// `seconds`, `iso`, `recorded` and `seen`: the first frame's. `focal`: the lens's focal length in the frame's
        /// pixels. `byHand`: its exposure was set by hand. `steady`: how fast a phone held still turns, radians a second
        /// (`PanoramaSurvey.split`'s).
        public init(_ kind: Shot.Series, seconds: Double, iso: Double, recorded: Double, seen: Seen, limits: Limits, focal: Double,
                    byHand: Bool, steady: Double = 0.02) {
            (self.kind, self.seconds, self.iso, self.recorded, self.limits) = (kind, seconds, iso, recorded, limits)
            gives = byHand ? 0 : Bracketing.setGives
            tooBright = kind == .bracket && seen.lost > Bracketing.lostShare
            // More light by the shutter alone: a higher ISO is the same light. No longer than the hand's shake allows,
            // a pixel in a burst; two for a bracket's shadows, whose edges the shot's own frames hold.
            let blur = (kind == .burst ? 1 : 2) / max(steady * focal, 1e-9)
            let longest = max(seconds, min(limits.longest, blur))
            let room = kind == .burst ? log2(Bracketing.brightest / max(seen.bright, 1e-3)) : Bracketing.brighterStops
            let stops = min(room - gives, log2(longest / seconds)), n = kind == .burst ? Bracketing.burstFrames - Bracketing.ownFrames : Bracketing.brighterFrames
            // Under a stop of more light, a change of exposure costs more frames than it is worth; and a burst at an
            // exposure set by hand is of that exposure.
            if stops + gives >= 1, stops > 0, !(kind == .burst && byHand) {
                own = Bracketing.ownFrames
                brighter = Ask(frames: n, seconds: seconds * pow(2, stops), iso: iso, stops: stops)
            } else {
                // The light is made up by more frames of the shot's own.
                own = Bracketing.burstFrames
            }
            // By hand a frame may be long: a bracket's are taken within half a second or so, and are two at least, to merge.
            if kind == .bracket { own = max(2, min(own, Int(0.4 / max(seconds, 1e-6)))) }
            count = own + (tooBright ? 1 : 0) + (brighter?.frames ?? 0)
        }

        /// What to ask for next; nil when the series is whole.
        public mutating func next() -> Ask? {
            if tooBright, darker < Bracketing.darkerFrames {
                let stops = darkest - Bracketing.darkerStops - gives
                let e = Bracketing.exposure(seconds: seconds, iso: iso, stops: stops, limits: limits)
                let reached = log2(e.seconds * e.iso / (seconds * iso))
                // Only if the camera can go darker than it has been.
                if reached + gives < darkest - 0.5 {
                    darker += 1
                    asked = Ask(frames: 1, seconds: e.seconds, iso: e.iso, stops: reached)
                    return asked
                }
                if darker == 0 { count -= 1 }
            }
            tooBright = false
            defer { brighter = nil }
            asked = brighter
            return brighter
        }

        /// The first frame of what was asked for last, as it came.
        public mutating func came(recorded r: Double?, seen: Seen) {
            guard let asked, asked.stops < 0 else { return }
            let stops = r.map { log2(max($0, 1e-12) / recorded) } ?? asked.stops
            gives = stops - asked.stops
            darkest = min(darkest, stops)
            tooBright = seen.lost > Bracketing.lostShare
            if tooBright, darker < Bracketing.darkerFrames { count += 1 }
        }
    }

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

    /// Whether a frame's own metadata shows the exposure asked for: its time within a sixth of a stop (the sensor's times are
    /// whole lines), its ISO within a quarter. The ISO is written as the nearest of the usual steps (…400, 500, 640…), and
    /// from 500 to 640 is more than a third of a stop: within a sixth, one asked at 565 was shown by no frame, low light refused
    /// them all, and the next press, asking a little more or less, worked (the owner's phone, 2026-12-31: "it's only refused to grab
    /// frames at the start […] after a single failure it starts working").
    public static func shows(seconds: Double?, iso: Double?, asked: (seconds: Double, iso: Double)) -> Bool {
        guard let seconds, let iso, seconds > 0, iso > 0 else { return false }
        return abs(log2(seconds / asked.seconds)) < 1.0 / 6 && abs(log2(iso / asked.iso)) < 0.25
    }
}
