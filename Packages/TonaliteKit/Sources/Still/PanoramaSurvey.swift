// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The survey before a panorama (docs/PANORAMA.md, "The survey"): the person sweeps the camera over what the panorama
// will hold, the camera exposing and focusing by itself; each moment is kept as a sample (where it looked, how bright
// the sensor's own values were, how it was exposed, where the lens focused, how far things were). From the samples:
// one exposure for every frame (the brightest part of the scene just under the sensor's white, the most light a hand
// can hold still for; where the light is short, as much as the camera's own exposure of the scene, at the cost of a
// few pixels of blur), how many frames of it each direction needs for its shadows, one focus (half way, in what the
// lens moves by, between the nearest and the farthest things), and the part of the sphere that was looked at. With no
// survey, the camera's own exposure at the first frame is split the same way (`split`).
// Plain Swift, tested on Linux.
//
// From the published methods: exposing to the right and merging frames of one exposure (Hasinoff et al., "Burst
// photography for high dynamic range and low-light imaging on mobile cameras", SIGGRAPH Asia 2016, §3); the motion
// blur a turning camera gives, angle × focal length (Liba et al., "Handheld mobile photography in very low light",
// SIGGRAPH Asia 2019, §2); the focus that holds the nearest and the farthest equally, the harmonic mean of their
// distances; the parallax between frames, Hugin's manual, "Parallax".

import Foundation

public struct PanoramaSurvey: Sendable, Equatable {
    /// One moment of the sweep.
    public struct Sample: Sendable, Equatable, Codable {
        /// Seconds on the host clock.
        public var time: Double
        /// Where the camera looked, radians.
        public var yaw: Double
        public var pitch: Double
        /// The frame's exposure.
        public var exposureSeconds: Double
        public var iso: Double
        /// The sensor's values above black over its range (0 black, 1 white), on a grid of the frame: the level 99.9 %
        /// of them are under, the share at white, and the level 5 % are under.
        public var highlight: Double
        public var clipped: Double
        public var shadow: Double
        /// Where the autofocus held the lens (0 nearest to 1 farthest), when it was not moving.
        public var lensPosition: Double?
        /// The nearest and farthest tenth of what the LiDAR measured in the frame, metres.
        public var near: Double?
        public var far: Double?

        public init(time: Double, yaw: Double, pitch: Double, exposureSeconds: Double, iso: Double, highlight: Double,
                    clipped: Double, shadow: Double) {
            (self.time, self.yaw, self.pitch, self.exposureSeconds, self.iso) = (time, yaw, pitch, exposureSeconds, iso)
            (self.highlight, self.clipped, self.shadow) = (highlight, clipped, shadow)
        }
    }

    public private(set) var samples: [Sample] = []

    public init() {}

    public mutating func add(_ s: Sample) {
        guard s.exposureSeconds > 0, s.iso > 0, s.highlight.isFinite, s.shadow.isFinite else { return }
        samples.append(s)
    }

    /// A frame's sensels into what a sample keeps: every `step`-th block of the mosaic, each colour's sensels on their
    /// own (white is where any one clips).
    public static func levels(_ sensels: UnsafeBufferPointer<UInt16>, width: Int, height: Int, black: Float, white: Float,
                              step: Int = 8) -> (highlight: Double, clipped: Double, shadow: Double) {
        var histogram = [Int](repeating: 0, count: 1025)
        var count = 0, atWhite = 0
        let range = max(white - black, 1)
        let top = white - max(2, range * 0.004)
        var y = 0
        while y + 1 < height {
            var x = 0
            while x + 1 < width {
                for k in 0..<4 {
                    let v = Float(sensels[(y + k / 2) * width + x + k % 2])
                    if v >= top { atWhite += 1 }
                    histogram[Int(min(1, max(0, (v - black) / range)) * 1024)] += 1
                    count += 1
                }
                x += 2 * step
            }
            y += 2 * step
        }
        guard count > 0 else { return (0, 0, 0) }
        func level(_ share: Double) -> Double {
            var left = Int(Double(count) * share), i = 0
            while i < 1024, histogram[i] <= left { left -= histogram[i]; i += 1 }
            return Double(i) / 1024
        }
        return (level(0.999), Double(atWhite) / Double(count), level(0.05))
    }

    /// The sensor the plan assumes until a burst has been measured (BurstMerge's noise): its noise as DNG's
    /// NoiseProfile writes one, variance = `shot` · x + `read`, x from 0 (black) to 1 (white), at the lowest ISO; at
    /// an ISO k times that, k · `shot` and k² · `read`. About 6000 electrons at white and 2 of read noise: a phone's
    /// main sensor, binned.
    public struct Sensor: Sendable, Equatable {
        public var shot: Double
        public var read: Double

        public init(shot: Double = 1.0 / 6000, read: Double = 1.1e-7) { (self.shot, self.read) = (shot, read) }

        /// The signal over the noise at level `x` (0 to 1), at `gain` times the lowest ISO.
        func ratio(_ x: Double, gain: Double) -> Double {
            x / max(1e-12, (shot * gain * x + read * gain * gain).squareRoot())
        }
    }

    /// What the survey asks of the panorama.
    public struct Plan: Sendable, Equatable, Codable {
        /// Every frame's exposure.
        public var exposureSeconds: Double
        public var iso: Double
        /// Where the lens is held (0 nearest to 1 farthest); nil, where the autofocus leaves it at the first frame.
        public var lensPosition: Double?
        /// Frames of that exposure in each direction, merged into one.
        public var burst: Int
        /// The share of a frame its neighbours see too.
        public var overlap: Double
        /// The part of the sphere surveyed; nil, all of it.
        public var extent: PanoramaGuide.Extent?
        /// Stops between the scene's brightest and its shadows, as the survey saw them.
        public var sceneStops: Double
        /// The camera's own exposure of the scene as it was swept, seconds × ISO: its looks' exposures, their middle
        /// one. What the plan is not darker than for want of light; nil in a plan made before 2026-12-23.
        public var metered: Double?
        /// The blur a frame of this exposure gets from a hand held as still as the plan assumes, in pixels.
        public var blurPixels: Double
        /// Pixels the nearest things move against the farthest between neighbouring frames, when both distances
        /// were measured.
        public var parallaxPixels: Double?
        /// What the plan did and what to watch for, for the notes and the screen.
        public var notes: [String]
    }

    /// The plan.
    ///
    /// - `limits`: what the camera can do for a frame (Bracketing.Limits).
    /// - `focal`: the lens's focal length in pixels of its frame; `across` and `up`, its fields of view (radians).
    /// - `overlap`: the lens's own (the app's `PanoramaModel.overlap`).
    /// - `steady`: how fast a hand still turns when held still on a target, radians a second. Two hundredths: twice
    ///   what Wronski et al. measured between a burst's frames (0.89 pixels in a thirtieth of a second, "Handheld
    ///   multi-frame super-resolution", SIGGRAPH 2019, §4). The shutter waits for it (`gate`).
    /// - `most`: the most frames in a direction.
    /// - `pivot`: how far from the lens the phone turns about, metres (a wrist).
    /// - `loosest`: the pixels of blur a frame may have from that hand where the light is short.
    public func plan(limits: Bracketing.Limits, focal: Double, across: Double, up: Double, overlap: Double,
                     sensor: Sensor = Sensor(), steady: Double = 0.02, most: Int = Bracketing.burstFrames,
                     pivot: Double = 0.08, loosest: Double = 4) -> Plan? {
        guard !samples.isEmpty, focal > 0 else { return nil }
        var notes: [String] = []
        // The scene's light in each sample, per unit of exposure (seconds × ISO). A sample that clipped was brighter
        // than it read: taken as a stop over white, and said.
        var brightest = 0.0, darkest: [Double] = []
        var clippedSamples = 0
        for s in samples {
            let exposure = s.exposureSeconds * s.iso
            let over = s.clipped > 0.001
            if over { clippedSamples += 1 }
            brightest = max(brightest, (over ? 2 : max(s.highlight, 1.0 / 1024)) / exposure)
            darkest.append(max(s.shadow, 1.0 / 2048) / exposure)
        }
        darkest.sort()
        // The camera's own exposure of the scene: its looks', their middle one.
        let exposures = samples.map { $0.exposureSeconds * $0.iso }.sorted()
        let metered = exposures[exposures.count / 2]
        // The shadows: the darkest tenth of the samples' own shadows, their middle one.
        let shadows = darkest[min(darkest.count - 1, darkest.count / 20)]
        // White less a third of a stop: room for the thousandth above, and for what the sweep did not look at.
        let wanted = 0.8 / brightest
        // The longest a frame may be: one pixel of blur from the hand, and what the camera's frames allow.
        let blurLimit = 1 / (steady * focal)
        let longest = max(limits.shortest, min(limits.longest, blurLimit))
        var iso = limits.iso.lowerBound
        var seconds = wanted / iso
        if seconds > longest {
            seconds = longest
            iso = min(limits.iso.upperBound, wanted / seconds)
        } else if seconds < limits.shortest {
            seconds = limits.shortest
            notes.append("brighter than the shortest exposure holds: the brightest parts will clip")
        }
        // The light short even at the highest ISO: the frame lengthens, up to the camera's own exposure of the scene
        // and to `loosest` pixels of blur. A plan that stopped at one pixel held a dark room two stops under what the
        // camera itself gave it, at its highest ISO, and seven under what the plan wanted: too dark on the screen (the
        // owner, on the phone, 2026-12-23) and too dark for the merge to find a match in (112 in 15 frames). Frames that
        // are merged, and the matches that place them, need the light more than the last pixels of sharpness.
        let enough = min(wanted, metered)
        if iso >= limits.iso.upperBound, seconds * iso < enough * 0.99 {
            let longer = min(limits.longest, blurLimit * max(loosest, 1), enough / iso)
            if longer > seconds * 1.01 {
                seconds = longer
                notes.append(String(format: "little light: frames of %.1f pixels of blur in a hand held still, to be as bright as the camera's own",
                                    steady * seconds * focal))
            }
        }
        if clippedSamples > 0 {
            notes.append("\(clippedSamples) of \(samples.count) survey frames clipped: exposed a stop under what they read")
        }
        let got = seconds * iso
        let shadowLevel = shadows * got
        let sceneStops = log2(max(brightest / shadows, 1))
        // Frames for the shadows: their signal over their noise, times the square root of the frames, to 10.
        let gain = iso / limits.iso.lowerBound
        let ratio = sensor.ratio(shadowLevel, gain: gain)
        let burst = max(1, min(most, Int((pow(10 / max(ratio, 1e-6), 2)).rounded(.up))))
        // Said against the camera's own exposure, which is what the screen showed until now: against the sensor's
        // white ("7.1 stops darker than wanted", of a dark room) it said nothing a person could use.
        if got < enough * 0.9 {
            notes.append(String(format: "%.1f stops darker than %@: the light is short for a frame held by hand", log2(enough / got),
                                wanted < metered ? "the brightest parts allow" : "the camera's own exposure"))
        } else if got < metered / 1.4 {
            // Darker than the screen was during the sweep, on purpose: said, so that the screen's going dark is understood.
            notes.append(String(format: "%.1f stops under the camera's own exposure, to keep the brightest parts", log2(metered / got)))
        }
        if burst == most, ratio * Double(most).squareRoot() < 10 {
            notes.append(String(format: "the shadows stay noisy: %.0f stops of scene", sceneStops))
        }

        // Focus: half way, in what the lens moves by, between where it focused nearest and farthest. A lens moves
        // in proportion to the difference of the reciprocals of the distances (dioptres), so half way holds the
        // nearest and the farthest equally (the harmonic mean of their distances).
        let positions = samples.compactMap(\.lensPosition).sorted()
        var lensPosition: Double?
        if positions.count >= 3 {
            let nearest = positions[positions.count / 20], farthest = positions[positions.count - 1 - positions.count / 20]
            lensPosition = (nearest + farthest) / 2
            if farthest - nearest > 0.25 { notes.append("near and far things: one focus cannot hold both sharp") }
        }

        // What was looked at: the smallest arc of yaw that holds every sample, and their pitches, a frame around each.
        let extent = Self.extent(samples, across: across, up: up)

        // Parallax: the nearest things against the farthest between two neighbouring frames, the phone turning about
        // a point `pivot` from the lens (Hugin's manual, "Parallax").
        let nears = samples.compactMap(\.near).filter { $0 > 0 }.sorted(), fars = samples.compactMap(\.far).filter { $0 > 0 }.sorted()
        var parallax: Double?
        var planned = overlap
        if let near = nears.first.map({ _ in nears[nears.count / 20] }), let far = fars.last.map({ _ in fars[fars.count - 1 - fars.count / 20] }), far > near {
            let turn = across * (1 - overlap)
            let pixels = focal * 2 * pivot * sin(turn / 2) * (1 / near - 1 / far)
            parallax = pixels
            if pixels > 8 {
                // More shared between frames: more room for a seam to go around what moved.
                planned = min(0.5, max(overlap, overlap + 0.1))
                notes.append(String(format: "things %.1f m away move %.0f pixels between frames: turn the phone about its camera, not about yourself", near, pixels))
            }
        }
        return Plan(exposureSeconds: seconds, iso: iso, lensPosition: lensPosition, burst: burst, overlap: planned,
                    extent: extent, sceneStops: sceneStops, metered: metered, blurPixels: steady * seconds * focal,
                    parallaxPixels: parallax, notes: notes)
    }

    /// How far what the lens is focused on is, from where the lens is: 0 the nearest it focuses, `nearest` metres away. The reciprocal of
    /// the distance falls in a line to nothing at 0.86, the far end: three photos of the main lens with the LiDAR's distance beside
    /// them, its lens at 0.64, were 0.87 m from what this says is 0.9 (the owner's phone, 2027-01-02). Nil where it is far, or not said.
    public static func focused(lensPosition: Double, nearest: Double) -> Double? {
        guard nearest > 0, lensPosition.isFinite else { return nil }
        let dioptres = (1 - max(lensPosition, 0) / 0.86) / nearest
        return dioptres > 0.1 ? 1 / dioptres : nil
    }

    /// The share neighbouring frames need where the subject is `near` metres away and the rest far: `overlap`, the lens's own, and more
    /// the more the subject moves against what is behind it as the phone turns (the owner, 2027-01-02: "there should be more frames
    /// required to properly scan it. The focus distance could be used as a marker that a subject is close"), with how many pixels that is.
    public static func overlap(_ overlap: Double, near: Double, focal: Double, across: Double) -> (overlap: Double, pixels: Double) {
        let pixels = focal * 2 * 0.08 * sin(across * (1 - overlap) / 2) * max(1 / near - 0.2, 0)
        return (pixels > 40 ? min(0.55, max(overlap, overlap + 0.2)) : pixels > 8 ? min(0.5, max(overlap, overlap + 0.1)) : overlap, pixels)
    }

    /// The camera's own exposure, split again for a panorama taken with no survey.
    public struct Split: Sendable, Equatable {
        public var exposureSeconds: Double
        public var iso: Double
        /// Frames a direction.
        public var burst: Int
        /// The blur a frame of this exposure gets from a hand held as still as assumed, in pixels.
        public var blurPixels: Double
        /// What was done, for the panorama's notes; nil where the camera's own exposure stays as it is.
        public var note: String?
    }

    /// With no survey, the first frame held the exposure the camera had, and the camera by itself lengthens a frame
    /// before it raises the ISO: in a room, 1/15 s, which a hand held still blurs by four pixels (on a capture of
    /// 2026-12-23, read from its motion: 4.3 pixels for the middle frame and 15 for the worst; at 1/55 s, 1.3 and
    /// 4.2). So the same light (seconds × ISO) is split again as the survey's plan splits it: a frame no longer than
    /// a pixel of blur from that hand, the ISO raised for it; where the ISO ends, the frame as long as the light
    /// then asks, up to `loosest` pixels of blur and never longer than the camera's own. What a shorter frame holds
    /// less of is made up by more frames a direction, `frames` of the camera's own up to `most`: several short
    /// frames merged hold the light of one long one, each of them sharp (Hasinoff et al., §3), and at a shorter
    /// exposure the camera can give them faster, so a direction need take no longer.
    public static func split(seconds: Double, iso: Double, limits: Bracketing.Limits, focal: Double, frames: Int,
                             steady: Double = 0.02, most: Int = Bracketing.burstFrames, loosest: Double = 4) -> Split {
        let asItIs = Split(exposureSeconds: seconds, iso: iso, burst: frames, blurPixels: steady * seconds * focal, note: nil)
        guard seconds > 0, iso > 0, focal > 0, steady > 0 else { return asItIs }
        let blurLimit = 1 / (steady * focal)
        let light = seconds * iso
        var shorter = max(limits.shortest, blurLimit)
        var higher = light / shorter
        if higher > limits.iso.upperBound {
            higher = limits.iso.upperBound
            shorter = min(seconds, blurLimit * max(loosest, 1), max(shorter, light / higher))
        }
        // Nothing worth a change of the camera's own: within a twentieth.
        guard shorter < seconds / 1.05 else { return asItIs }
        let burst = max(frames, min(most, Int((Double(frames) * seconds / shorter).rounded(.up))))
        let blur = steady * shorter * focal
        var note = String(format: "the camera's own exposure split again: 1/%.0f s at ISO %.0f where it chose 1/%.0f s at ISO %.0f, %.1f pixels of blur in a hand held still where it was %.1f; %d frames a direction",
                          1 / shorter, higher, 1 / seconds, iso, blur, steady * seconds * focal, burst)
        if shorter * higher < light * 0.9 {
            note += String(format: "; %.1f stops darker than the camera's own exposure: the light is short for a frame held by hand", log2(light / (shorter * higher)))
        }
        return Split(exposureSeconds: shorter, iso: higher, burst: burst, blurPixels: blur, note: note)
    }

    /// How fast the phone may still turn for a frame of `seconds` to blur by `pixels` at most, radians a second: what
    /// the shutter waits for.
    public static func gate(seconds: Double, focal: Double, pixels: Double = 1) -> Double {
        pixels / max(seconds * focal, 1e-9)
    }

    /// The part of the sphere the samples looked at, a frame around each; nil when that is all of it, or nothing.
    static func extent(_ samples: [Sample], across: Double, up: Double) -> PanoramaGuide.Extent? {
        guard !samples.isEmpty else { return nil }
        let low = (samples.map(\.pitch).min() ?? 0) - up / 2, high = (samples.map(\.pitch).max() ?? 0) + up / 2
        // The largest gap between neighbouring yaws: the arc is the rest.
        let yaws = samples.map { remainder($0.yaw, 2 * .pi) }.sorted()
        var gap = 2 * Double.pi - (yaws.last! - yaws.first!), after = yaws.count - 1
        for i in 0..<(yaws.count - 1) where yaws[i + 1] - yaws[i] > gap { (gap, after) = (yaws[i + 1] - yaws[i], i) }
        let arc = 2 * Double.pi - gap
        let from = yaws[(after + 1) % yaws.count]
        let half = arc / 2 + across / 2
        let all = half >= .pi * 0.95
        if all, low <= -.pi / 2 + up / 2, high >= .pi / 2 - up / 2 { return nil }
        return PanoramaGuide.Extent(yaw: remainder(from + arc / 2, 2 * .pi), halfAcross: all ? .pi : half,
                                    low: max(low, -.pi / 2), high: min(high, .pi / 2))
    }
}
