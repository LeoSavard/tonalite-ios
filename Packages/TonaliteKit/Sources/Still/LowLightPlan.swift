// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's low light (docs/PHOTO-MODE.md, "Low light"): how long each frame is, at what ISO, how many, and when
// to stop, from the hand as the gyroscope read it just before the press, the lens and the light. The target is the
// owner's own: 4 s by the telephoto at ISO 400 with the phone on a rest. What a merge gathers goes by a frame's time
// times the root of how many (docs/MERGES.md, "Against the owner's long exposures"), so a frame is as long as the hand
// and what moves in the scene allow. The camera (Capture's StillCamera) and the simulator's stand-in (TestChart) take theirs from here, and what
// was decided is written in the shot's notes. Plain Swift, tested on Linux.

import Foundation

public enum LowLightPlan {
    /// The frame times there are, longest first.
    public static let times: [Double] = [1, 1.0 / 2, 1.0 / 4, 1.0 / 8, 1.0 / 15]

    /// By hand a telephoto's frame is this long at most, and another lens's by the root of how much shorter it is: 1/4 s for
    /// the main lens, the ultra wide and the front. Twice that until the owner's first shots by hand (2026-12-30): in 1/2 s
    /// the main lens's picture moved 2.4 sensels in the middle one of the frames and 3 to 7 in the worst, in 1/4 s 1.4 and 2.5,
    /// and sixteen of 1/4 s gather the light of eight of 1/2 s.
    public static let telephotoSeconds = 0.125
    public static let telephoto35 = 100.0

    /// How long the hand is read, and how long before the press that ends: a finger lands on the screen 0.2 s before the
    /// button answers, and jolts a phone on a rest (to 0.07 rad/s) from then until 0.3 s after. Read up to the press, the
    /// owner's three shots of 2026-12-30 on a rest were taken for a hand's: 0.010 to 0.013; up to the finger, 0.001 to 0.002.
    public static let listens = 1.0
    public static let finger = 0.25

    /// A phone that turns no faster than this (radians a second, `Hand.rate`) is on a rest, if a
    /// frame of 1 s would stay within `Shake.most` too. The owner's traces: set down, 0.001 to 0.002 (0.005 at most in
    /// nine seconds of ten); held as still as a hand can, 0.011 to 0.027.
    public static let restRate = 0.007

    /// By hand, a frame's time is the longest whose picture moved no further than this while the hand was read
    /// (sensels). More than the merge's `Shake.most`: the hand is steadier once it holds still than while it aims, and the
    /// merge leaves the worst frames out.
    public static let handAllows = 4.0

    /// On a rest the frames are no longer than the light asks: the shortest of 1/4, 1/2 and 1 s whose ISO is no higher than
    /// this. The light gathered is the same (4 s of it), and what moves in the scene is blurred less.
    public static let restISO = 800.0

    /// Frames at most, and their times together at most: 16 of 1/4 s, 8 of 1/2 s, 4 of 1 s.
    public static let frames = 16
    public static let seconds = 4.0
    /// From the first frame's start the shooting ends after this long, whatever is in.
    public static let longest = 4.5
    /// Enough: a frame's seconds times the root of the steady frames. The owner's 4 × 1 s.
    public static let enough = 2.0

    /// The hand just before the press.
    public struct Hand: Sendable, Equatable {
        /// How fast the phone turned, radians a second about x and y (the middle one of the readings), over `seconds`.
        public var rate: Double
        public var seconds: Double
        /// How far a frame of each of `times` would have moved its picture, sensels (the middle one of the frames that fit in
        /// what was heard, so that the end of an aim does not pass for the hand); nil for one the samples do not cover.
        public var blur: [Double?]
        /// The lens's focal length in sensels and the stabiliser's share they were worked out with.
        public var focal: Double
        public var leaves: Double

        public init(rate: Double, seconds: Double, blur: [Double?], focal: Double, leaves: Double = Shake.stabiliserLeaves) {
            (self.rate, self.seconds, self.blur, self.focal, self.leaves) = (rate, seconds, blur, focal, leaves)
        }

        /// A frame of `t` seconds: as read, or else from the rate (a turn at one speed spreads a path over its
        /// length by the root of 12).
        public func moved(_ t: Double) -> Double {
            if let i = LowLightPlan.times.firstIndex(where: { abs($0 - t) < 1e-9 }), let b = blur[i] { return b }
            return rate * t * focal * leaves / 12.0.squareRoot()
        }
    }

    /// The hand from the gyroscope's samples up to the finger that presses at `press`; nil with under a quarter of a second of them.
    public static func hand(_ samples: [Shake.Sample], before press: Double, focal: Double, leaves: Double = Shake.stabiliserLeaves) -> Hand? {
        let landed = press - finger
        let samples = samples.filter { $0.t <= landed }
        let heard = samples.filter { $0.t >= landed - listens && $0.x.isFinite && $0.y.isFinite }
        guard heard.count >= 10, let first = heard.first, let last = heard.last, last.t - first.t >= 0.25, focal > 0 else { return nil }
        let rate = middle(heard.map { ($0.x * $0.x + $0.y * $0.y).squareRoot() })
        // Frames end to end back from the last sample, as many as were heard (one of 1 s reaches a little before).
        let blur = times.map { t -> Double? in
            var all: [Double] = []
            for k in 0..<max(Int((listens / t).rounded()), 1) {
                guard let b = Shake.blur(samples, from: last.t - Double(k + 1) * t, to: last.t - Double(k) * t, focal: focal, leaves: leaves) else { break }
                all.append(b)
            }
            return all.isEmpty ? nil : middle(all)
        }
        return Hand(rate: rate, seconds: last.t - first.t, blur: blur, focal: focal, leaves: leaves)
    }

    /// The middle one of `v`, or between the middle two.
    private static func middle(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.isEmpty ? 0 : (s[(s.count - 1) / 2] + s[s.count / 2]) / 2
    }

    /// What is asked of the camera.
    public struct Choice: Sendable, Equatable {
        /// Each frame's time and ISO.
        public var seconds: Double
        public var iso: Double
        /// How many frames at most, and how many steady ones are enough.
        public var frames: Int
        public var wanted: Int
        public var atRest: Bool
        /// Why this time and this ISO, for the shot's notes.
        public var why: [String]
    }

    /// The longest frame by hand for a lens of `focal35` millimetres on 35 mm film: one of `times`.
    public static func byHand(focal35: Double) -> Double {
        let most = telephotoSeconds * (telephoto35 / max(focal35, 1)).squareRoot()
        return times.first { $0 <= most * 1.01 && $0 < 1 } ?? times[times.count - 1]
    }

    /// `hand`: nil where the gyroscope said nothing. `own`: the exposure the camera chose by itself, which sets how
    /// bright the frames are. `limits.longest`: the longest frame the camera gives. `seconds`, `iso`: set by hand.
    public static func choose(hand: Hand?, focal35: Double, own: (seconds: Double, iso: Double), limits: Bracketing.Limits,
                              seconds bySeconds: Double? = nil, iso byISO: Double? = nil) -> Choice {
        var why: [String] = []
        let cap = byHand(focal35: focal35)
        var (t, atRest) = (cap, false)
        // As bright as the camera's own exposure, and never brighter: the light sets the ISO, and at the lowest ISO
        // the time.
        let light = max(own.seconds * own.iso, 1e-9)
        if let hand {
            if hand.rate <= restRate, hand.moved(1) <= Shake.most {
                (t, atRest) = ([0.25, 0.5].first { light / $0 <= restISO } ?? 1, true)
                why.append(String(format: "at rest (%.4f rad/s, under %.3f): frames of %@, the shortest at ISO %.0f or under", hand.rate, restRate, label(t), restISO))
            } else {
                t = times.first { $0 <= cap && hand.moved($0) <= handAllows } ?? times[times.count - 1]
                why.append(String(format: "by hand: %@ moves the picture %.1f sensels (%.1f allowed, %@ at most for this lens)", label(t), hand.moved(t), handAllows, label(cap)))
            }
        } else {
            why.append("the hand was not read: \(label(cap)), this lens's time by hand")
        }
        if t > limits.longest {
            t = limits.longest
            why.append("the camera's longest frame is \(label(t))")
        }
        var iso = light / t
        if let bySeconds {
            t = min(max(bySeconds, limits.shortest), limits.longest)
            iso = light / t
            why = ["the shutter set by hand: \(label(t))"]
            atRest = false
        }
        if let byISO {
            iso = min(max(byISO, limits.iso.lowerBound), limits.iso.upperBound)
            why.append(String(format: "the ISO set by hand: %.0f", iso))
            if bySeconds == nil, light / iso < t {
                t = max(light / iso, limits.shortest)
                why.append("at that ISO the light gives \(label(t))")
            }
        } else if iso < limits.iso.lowerBound {
            iso = limits.iso.lowerBound
            if bySeconds == nil {
                t = min(t, max(light / iso, limits.shortest))
                why.append(String(format: "not that dark: at the lowest ISO, %.0f, the light gives %@", iso, label(t)))
            } else {
                why.append(String(format: "brighter than the camera's own: the lowest ISO is %.0f", iso))
            }
        } else if iso > limits.iso.upperBound {
            why.append(String(format: "darker than the camera's own by %.1f stops: the highest ISO is %.0f", log2(iso / limits.iso.upperBound), limits.iso.upperBound))
            iso = limits.iso.upperBound
        }
        let most = min(frames, max(Int((seconds / t).rounded()), 1))
        let wanted = min(most, max(Int(((enough / t) * (enough / t)).rounded(.up)), 1))
        return Choice(seconds: t, iso: iso, frames: most, wanted: wanted, atRest: atRest, why: why)
    }

    /// On a rest only the finger shakes the phone: a first frame it caught, moved further than a frame may beside a still
    /// one, is let go and another is taken for it, this many times at most.
    public static let letsGo = 2
    public static func lets(go shake: Double?, choice: Choice, taken: Int, gone: Int) -> Bool {
        choice.atRest && taken == 0 && gone < letsGo && (shake ?? 0) > Shake.most
    }

    /// Why the shooting ends.
    public enum Stop: String, Sendable {
        case enough = "enough still light"
        case frames = "the frames' limit"
        case time = "the time's limit"
        case tapped = "the shutter was tapped"
        case camera = "the camera stopped giving frames"
    }

    /// Whether to stop. `shakes`: each frame's so far (nil: not known). `ended`: when the last of them ended, and
    /// `elapsed`: now, both in seconds since the first frame's start. `silent`: seconds since the camera's last frame, of
    /// any exposure. The time's limit is for the next frame, by when it would end: one being exposed now, which ends
    /// within the limit, is waited for (four of 1 s would else be three).
    public static func stop(shakes: [Double?], choice: Choice, ended: Double, elapsed: Double, tapped: Bool, silent: Double) -> Stop? {
        if tapped { return .tapped }
        if shakes.count >= choice.frames { return .frames }
        let known = shakes.compactMap { $0 }
        // Enough steady ones; while a frame's shake is not known, only the limits end it.
        if known.count == shakes.count, !known.isEmpty, choice.wanted < choice.frames, Shake.enough(known, wanted: choice.wanted, limit: choice.frames) {
            return .enough
        }
        if !shakes.isEmpty, ended + choice.seconds > longest + 1e-6 || elapsed > longest + choice.seconds { return .time }
        if silent > ExposureByHand.patience(frameSeconds: choice.seconds) { return .camera }
        return nil
    }

    /// The shot's notes: the hand before the press, what was chosen and why, each frame's shake, why it stopped and
    /// how long it took. `first`: the first frame's start after the press, seconds; `all`: the press to the last
    /// frame's end.
    /// `gone`: the shakes of the first frames the finger jolted (`lets`).
    public static func notes(hand: Hand?, choice: Choice, shakes: [Double?], stop: Stop, first: Double, all: Double, passed: Int = 0, gone: [Double] = []) -> [String] {
        var out: [String] = []
        if let hand {
            let would = zip(times, hand.blur).map { t, b in label(t) + " " + (b.map { String(format: "%.1f", $0) } ?? "?") }.joined(separator: ", ")
            out.append(String(format: "low light: the hand turned %.4f rad/s over the %.2f s before the finger; a frame would move the picture, sensels: %@ (focal length %.0f sensels, %.2f of the turn taken to move the picture)",
                              hand.rate, hand.seconds, would, hand.focal, hand.leaves))
        } else {
            out.append("low light: the gyroscope said nothing before the shutter")
        }
        out.append(String(format: "low light: frames of %@ at ISO %.0f, %d at most, %d steady ones enough; ", label(choice.seconds), choice.iso, choice.frames, choice.wanted)
                   + choice.why.joined(separator: "; "))
        let said = shakes.map { $0.map { String(format: "%.1f", $0) } ?? "?" }.joined(separator: ", ")
        out.append("low light: each frame's shake, sensels: \(said) (a frame's time taken as the \(Shake.frameTimeIs.rawValue) of its exposure)")
        out.append(String(format: "low light: stopped at %d frames, %@; the first began %.2f s after the shutter, %.2f s in all",
                          shakes.count, stop.rawValue, first, all)
                   + (passed > 0 ? ", \(passed) frames of another exposure let go" : "")
                   + (gone.isEmpty ? "" : ", \(gone.count) jolted by the finger let go (" + gone.map { String(format: "%.1f", $0) }.joined(separator: ", ") + " sensels)"))
        return out
    }

    /// The shot's own frame until it is merged, the merge's reference (`Shake.kept`); the first where a shake is not known.
    public static func reference(_ shakes: [Double?]) -> Int {
        let known = shakes.compactMap { $0 }
        guard known.count == shakes.count else { return 0 }
        return Shake.kept(known)?.reference ?? 0
    }

    /// A time as the screen writes it.
    public static func label(_ seconds: Double) -> String {
        seconds >= 0.95 ? String(format: "%.0f s", seconds) : String(format: "1/%.0f s", 1 / max(seconds, 1e-9))
    }
}
