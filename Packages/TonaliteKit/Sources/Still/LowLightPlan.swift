// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's low light (docs/PHOTO-MODE.md, "Low light"): how long each frame is, at what ISO, how many, and when
// to stop, from the hand as the gyroscope read it just before the press, the lens and the light. The target is the
// owner's own: 4 s by the telephoto at ISO 400 with the phone on a rest. What a merge gathers goes by a frame's time
// times the root of how many (docs/MERGES.md, "Against the owner's long exposures"), so a frame is as long as the hand
// allows. The camera (Capture's StillCamera) and the simulator's stand-in (TestChart) take theirs from here, and what
// was decided is written in the shot's notes. Plain Swift, tested on Linux.

import Foundation

public enum LowLightPlan {
    /// The frame times there are, longest first.
    public static let times: [Double] = [1, 1.0 / 2, 1.0 / 4, 1.0 / 8, 1.0 / 15]

    /// By hand a telephoto's frame is this long at most, and another lens's by the root of how much shorter it is:
    /// the main lens 1/2 s, the ultra wide and the front 1/2 s too.
    public static let telephotoSeconds = 0.25
    public static let telephoto35 = 100.0

    /// How long before the press the hand is read.
    public static let listens = 1.0

    /// A phone that turns no faster than this (radians a second, root mean square over `listens`) is on a rest, if a
    /// frame of 1 s would stay within `Shake.most` too. Two of the owner's traces: set down, 0.002 (0.005 at most in
    /// nine seconds of ten); held as still as a hand can, 0.011 to 0.027.
    public static let restRate = 0.007

    /// By hand, a frame's time is the longest whose picture moved no further than this while the hand was read
    /// (sensels, root mean square, the stabiliser at work). More than the merge's `Shake.most`: at the lens's own
    /// time a steady hand gives 2.6 (1.5 to 3.3), and the merge leaves the worst frames out; a hand twice as
    /// unsteady gives 7.8 there and 3.3 at 1/15 s.
    public static let handAllows = 4.0

    /// Frames at most, and their times together at most: 16 of 1/4 s, 8 of 1/2 s, 4 of 1 s.
    public static let frames = 16
    public static let seconds = 4.0
    /// From the first frame's start the shooting ends after this long, whatever is in.
    public static let longest = 4.5
    /// Enough: a frame's seconds times the root of the steady frames. The owner's 4 × 1 s.
    public static let enough = 2.0

    /// The hand just before the press.
    public struct Hand: Sendable, Equatable {
        /// How fast the phone turned, radians a second (root mean square about x and y), over `seconds`.
        public var rate: Double
        public var seconds: Double
        /// How far a frame of each of `times` would have moved its picture, sensels; nil for one the samples do not cover.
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

    /// The hand from the gyroscope's samples up to `press`; nil with under a quarter of a second of them.
    public static func hand(_ samples: [Shake.Sample], before press: Double, focal: Double, leaves: Double = Shake.stabiliserLeaves) -> Hand? {
        let heard = samples.filter { $0.t <= press && $0.t >= press - listens && $0.x.isFinite && $0.y.isFinite }
        guard heard.count >= 10, let first = heard.first, let last = heard.last, last.t - first.t >= 0.25, focal > 0 else { return nil }
        let rate = (heard.reduce(0) { $0 + $1.x * $1.x + $1.y * $1.y } / Double(heard.count)).squareRoot()
        // Frames end to end back from the last sample, as many as were heard (one of 1 s reaches a little before).
        let blur = times.map { t -> Double? in
            var (sum, n) = (0.0, 0)
            for k in 0..<max(Int((listens / t).rounded()), 1) {
                guard let b = Shake.blur(samples, from: last.t - Double(k + 1) * t, to: last.t - Double(k) * t, focal: focal, leaves: leaves) else { break }
                sum += b * b
                n += 1
            }
            return n > 0 ? (sum / Double(n)).squareRoot() : nil
        }
        return Hand(rate: rate, seconds: last.t - first.t, blur: blur, focal: focal, leaves: leaves)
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
        if let hand {
            if hand.rate <= restRate, hand.moved(1) <= Shake.most {
                (t, atRest) = (1, true)
                why.append(String(format: "at rest (%.4f rad/s, under %.3f): frames of 1 s", hand.rate, restRate))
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
        // As bright as the camera's own exposure, and never brighter: the light sets the ISO, and at the lowest ISO
        // the time.
        let light = max(own.seconds * own.iso, 1e-9)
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
    public static func notes(hand: Hand?, choice: Choice, shakes: [Double?], stop: Stop, first: Double, all: Double, passed: Int = 0) -> [String] {
        var out: [String] = []
        if let hand {
            let would = zip(times, hand.blur).map { t, b in label(t) + " " + (b.map { String(format: "%.1f", $0) } ?? "?") }.joined(separator: ", ")
            out.append(String(format: "low light: the hand turned %.4f rad/s over the %.2f s before the shutter; a frame would move the picture, sensels: %@ (focal length %.0f sensels, the stabiliser taken to leave %.2f)",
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
                   + (passed > 0 ? ", \(passed) frames of another exposure let go" : ""))
        return out
    }

    /// The steadiest frame, the shot's own until it is merged; the first where a shake is not known.
    public static func reference(_ shakes: [Double?]) -> Int {
        let known = shakes.compactMap { $0 }
        guard known.count == shakes.count, let least = known.min() else { return 0 }
        return known.firstIndex(of: least) ?? 0
    }

    /// A time as the screen writes it.
    public static func label(_ seconds: Double) -> String {
        seconds >= 0.95 ? String(format: "%.0f s", seconds) : String(format: "1/%.0f s", 1 / max(seconds, 1e-9))
    }
}
