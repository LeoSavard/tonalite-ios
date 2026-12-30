// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A made-up shot, for where there is no camera (the simulator's stand-in, dev/crawl, tests): each camera's frame a
// chart of colour patches over a grey ramp, mosaicked as the phone's sensor is (BGGR, 12-bit, black 256), its camera
// RGB linear sRGB; the depth a slope from near at the bottom to far at the top. The ultra wide's chart is the main
// one seen from further away, the telephoto's from closer, so that the three frames hold the same scene. A bracket's
// frames are the chart at each exposure, clipped at the sensor's white; a burst's, the chart eight times, each frame
// a pixel or two off the others with its own noise, as a hand and a sensor give them.

import Foundation

public enum TestChart {
    /// Linear sRGB → XYZ (D65), row-major: the chart's camera matrix.
    public static let cameraToXYZ: [Float] = [0.4124, 0.3576, 0.1805, 0.2126, 0.7152, 0.0722, 0.0193, 0.1192, 0.9505]

    /// The scene, linear sRGB, at `u`, `v` (0 to 1 across and down the main camera's frame; outside it too).
    static func scene(_ u: Double, _ v: Double) -> (Double, Double, Double) {
        let patches: [(Double, Double, Double)] = [
            (0.40, 0.20, 0.14), (0.75, 0.55, 0.45), (0.18, 0.30, 0.55), (0.20, 0.30, 0.10), (0.35, 0.35, 0.65), (0.20, 0.70, 0.62),
            (0.85, 0.35, 0.05), (0.10, 0.15, 0.55), (0.75, 0.15, 0.20), (0.15, 0.05, 0.25), (0.50, 0.75, 0.05), (0.90, 0.60, 0.02),
        ]
        // Around the chart: a dim room, lighter towards the top.
        guard (0.1...0.9).contains(u), (0.1...0.9).contains(v) else {
            let g = 0.04 + 0.06 * max(0, min(1, 1 - v))
            return (g, g * 0.95, g * 0.85)
        }
        let x = (u - 0.1) / 0.8, y = (v - 0.1) / 0.8
        if y > 0.75 {
            // A grey ramp, black to white.
            let g = pow(x, 2.2)
            return (g, g, g)
        }
        let col = min(5, Int(x * 6)), row = min(1, Int(y / 0.75 * 2))
        // A thin dark border round each patch.
        let fx = x * 6 - Double(col), fy = y / 0.75 * 2 - Double(row)
        if fx < 0.04 || fx > 0.96 || fy < 0.04 || fy > 0.96 { return (0.02, 0.02, 0.02) }
        return patches[row * 6 + col]
    }

    /// The made-up sensor's noise, its white at 1: σ² = gain·v + read.
    public static let noise: (gain: Double, read: Double) = (2e-4, 1e-6)

    /// The chart's own exposure: what `frame` states, and what a bracket is taken about.
    public static let exposure: (seconds: Double, iso: Double) = (1.0 / 60, 100)

    /// One camera's frame: `zoom` 1 is the main camera's view, 0.5 the ultra wide's (twice as wide), 3 the telephoto's.
    /// `light` times the chart's own light, clipped at the sensor's white (a bracket's frame); moved by `shift`
    /// pixels; with `seed`, the sensor's noise, each seed its own.
    public static func frame(camera: String, width: Int, height: Int, zoom: Double, time: Double, light: Double = 1,
                             shift: (x: Double, y: Double) = (0, 0), seed: UInt64? = nil) -> ShotWriter.Frame {
        let black: Float = 256, white: Float = 4095, gain: Float = 1
        let pattern: [UInt8] = [2, 1, 1, 0]
        var sensels = [UInt16](repeating: 0, count: width * height)
        // Xorshift, and Box and Muller's normal deviates.
        var state = (seed ?? 0) &* 0x9E37_79B9_7F4A_7C15 | 1
        func uniform() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state % 1_000_000) / 1_000_000 + 5e-7
        }
        for y in 0..<height {
            for x in 0..<width {
                let u = 0.5 + ((Double(x) + shift.x) / Double(width) - 0.5) / zoom
                let v = 0.5 + ((Double(y) + shift.y) / Double(height) - 0.5) / zoom
                let (r, g, b) = scene(u, v)
                var value: Double
                switch pattern[(y % 2) * 2 + x % 2] {
                case 0: value = r
                case 1: value = g
                default: value = b
                }
                value *= light
                if seed != nil {
                    value += (noise.gain * value + noise.read).squareRoot() * (-2 * log(uniform())).squareRoot() * cos(2 * Double.pi * uniform())
                }
                sensels[y * width + x] = UInt16(max(0, min(Double(white), Double(black) + value * Double(white - black))).rounded())
            }
        }
        let packed = Btp2.pack(sensels, width: width, height: height)
        var cam = Shot.Camera(name: camera, file: "", width: width, height: height, time: time)
        cam.exposureSeconds = exposure.seconds
        cam.iso = exposure.iso
        let f = Double(width) * zoom * 0.8
        cam.intrinsics = [f, 0, Double(width) / 2, 0, f, Double(height) / 2, 0, 0, 1]
        return ShotWriter.Frame(camera: cam, packed: Data(packed), bytesPerRow: width * 3 / 2, pattern: pattern,
                                black: black, white: white, cameraToXYZ: cameraToXYZ, gain: gain)
    }

    /// The chart's depth: 1 m at the bottom of the frame to 3 m at its top, the chart itself flat at 2 m.
    public static func depth(width: Int = 64, height: Int = 48, time: Double) -> ShotWriter.Depth {
        var metres = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let u = Double(x) / Double(width), v = Double(y) / Double(height)
                let onChart = (0.1...0.9).contains(u) && (0.1...0.9).contains(v)
                metres[y * width + x] = onChart ? 2 : Float(3 - 2 * v)
            }
        }
        var d = ShotWriter.Depth(map: DepthMap(width: width, height: height, metres: metres), time: time)
        let f = Double(width) * 0.8
        d.intrinsics = [f, 0, Double(width) / 2, 0, f, Double(height) / 2, 0, 0, 1]
        d.referenceWidth = width
        d.referenceHeight = height
        return d
    }

    /// A bracket or a burst of the chart, as the camera takes one: each frame a DNG, and `shot.json`. Its frames are
    /// those `Bracketing.Plan` asks for, within a made-up camera's limits; a burst's are each a pixel or two off the
    /// first.
    /// `progress` has the frames taken and written so far, and how many there will be. `depth`: the chart's depth, after
    /// the last frame. `lens`: the one it is taken with.
    ///
    /// Low light's are those `LowLightPlan` asks of a phone on a rest, four frames, each a pixel or two off the first;
    /// `pause` seconds pass before each, for a screen to show how far along it is, and `stopped` ends it early.
    @discardableResult
    public static func series(_ kind: Shot.Series, into folder: URL, date: Date, depth: Bool = false, lens: String = "main", width: Int = 1024, height: Int = 768,
                              timeZone: TimeZone = .current, pause: Double = 0,
                              progress: (_ taken: Int, _ written: Int, _ of: Int) -> Void = { _, _, _ in }, stopped: () -> Bool = { false }) throws -> Shot {
        let limits = Bracketing.Limits(iso: 25...6400, shortest: 1.0 / 8000, longest: 1.0 / 15)
        let moves: [(x: Double, y: Double)] = [(0, 0), (1.3, -0.6), (-0.8, 1.7), (2.1, 0.9), (-1.6, -1.2), (0.4, 2.2), (-2.3, 0.3), (1.1, -1.9)]
        if kind == .lowLight {
            let zoom: Double = lens == "ultraWide" ? 0.5 : lens == "telephoto" ? 3 : 1
            let film: Double = lens == "ultraWide" ? 13 : lens == "telephoto" ? 100 : lens == "front" ? 20 : 24
            let hand = LowLightPlan.Hand(rate: 0.002, seconds: LowLightPlan.listens, blur: LowLightPlan.times.map { 0.6 * $0 }, focal: Double(width) * zoom)
            // The made-up camera's own exposure in the dark, for the plan; the frames are the chart at its own brightness.
            let choice = LowLightPlan.choose(hand: hand, focal35: film, own: (1.0 / 15, 6400), limits: Bracketing.Limits(iso: 25...6400, shortest: 1.0 / 8000, longest: 1))
            var writer = try ShotWriter.Series(kind, into: folder, date: date, orientation: 1, model: "Simulator", timeZone: timeZone)
            var shakes: [Double?] = [], why: LowLightPlan.Stop?
            progress(0, 0, choice.frames)
            while why == nil {
                if pause > 0 { Thread.sleep(forTimeInterval: pause) }
                let k = shakes.count
                if !stopped() {
                    var f = frame(camera: lens, width: width, height: height, zoom: zoom, time: Double(k) * choice.seconds,
                                  shift: moves[k % moves.count], seed: UInt64(k + 1))
                    (f.camera.exposureSeconds, f.camera.iso) = (choice.seconds, choice.iso)
                    progress(k + 1, k, choice.frames)
                    try writer.add(f)
                    shakes.append(0.3 + 0.1 * Double(k % 3))
                    progress(k + 1, k + 1, choice.frames)
                }
                why = LowLightPlan.stop(shakes: shakes, choice: choice, ended: Double(shakes.count) * choice.seconds, elapsed: Double(shakes.count) * choice.seconds, tapped: stopped(), silent: 0)
            }
            guard !shakes.isEmpty else { throw MosaicDNG.Failure.shape("Low light was stopped before its first frame.") }
            return try writer.finish(reference: LowLightPlan.reference(shakes), notes: ["a made-up low light series: no camera here"]
                                     + LowLightPlan.notes(hand: hand, choice: choice, shakes: shakes, stop: why ?? .frames, first: 0, all: Double(shakes.count) * choice.seconds))
        }
        var writer = try ShotWriter.Series(kind, into: folder, date: date, orientation: 1, model: "Simulator", timeZone: timeZone,
                                           depthToCome: depth)
        func taken(_ k: Int, seconds: Double, iso: Double) -> ShotWriter.Frame {
            // What that exposure lets in, against the chart's own.
            var f = frame(camera: lens, width: width, height: height, zoom: lens == "ultraWide" ? 0.5 : lens == "telephoto" ? 3 : 1, time: Double(k) / 30,
                          light: seconds * iso / (exposure.seconds * exposure.iso),
                          shift: kind == .burst ? moves[k % moves.count] : (0, 0), seed: UInt64(k + 1))
            (f.camera.exposureSeconds, f.camera.iso) = (seconds, iso)
            return f
        }
        let first = taken(0, seconds: exposure.seconds, iso: exposure.iso)
        // The made-up camera gives every frame the same gain, as a real one does those whose exposure is set.
        var plan = Bracketing.Plan(kind, seconds: exposure.seconds, iso: exposure.iso, recorded: first.recorded ?? 1, seen: Bracketing.Seen(first),
                                   limits: limits, focal: first.camera.intrinsics?.first ?? Double(width), byHand: kind == .bracket)
        var k = 0
        func add(_ f: ShotWriter.Frame, step: Double?) throws {
            progress(k + 1, k, plan.count)
            try writer.add(f, step: step)
            k += 1
            progress(k, k, plan.count)
        }
        for n in 0..<plan.own {
            try add(n == 0 ? first : taken(n, seconds: exposure.seconds, iso: exposure.iso), step: kind == .bracket ? 0 : nil)
        }
        while let ask = plan.next() {
            for n in 0..<ask.frames {
                let f = taken(k, seconds: ask.seconds, iso: ask.iso)
                if n == 0 { plan.came(recorded: f.recorded, seen: Bracketing.Seen(f)) }
                try add(f, step: ask.stops)
            }
        }
        return try writer.finish(depth: depth ? Self.depth(time: Double(k) / 30 + 0.6) : nil, notes: ["a made-up \(kind.rawValue): no camera here"])
    }

    /// A whole shot: the main camera's frame, the depth, and with `threeCameras` the ultra wide's and telephoto's.
    @discardableResult
    public static func shot(into folder: URL, date: Date, threeCameras: Bool, depth: Bool, lens: String = "main", width: Int = 1024,
                            height: Int = 768, timeZone: TimeZone = .current) throws -> Shot {
        var frames = [frame(camera: lens, width: width, height: height, zoom: lens == "ultraWide" ? 0.5 : lens == "telephoto" ? 3 : 1, time: 0)]
        if threeCameras {
            frames.append(frame(camera: "ultraWide", width: width, height: height, zoom: 0.5, time: 0))
            frames.append(frame(camera: "telephoto", width: width, height: height, zoom: 3, time: 0))
        }
        return try ShotWriter.write(frames, depth: depth ? Self.depth(time: 0) : nil, into: folder, date: date, orientation: 1,
                                    together: .synchronised, notes: ["a made-up shot: no camera here"], model: "Simulator",
                                    timeZone: timeZone)
    }
}
