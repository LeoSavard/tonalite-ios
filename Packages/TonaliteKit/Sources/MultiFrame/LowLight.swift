// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A burst taken in little light, from its folder to one DNG (docs/MERGES.md, "Low light"): its frames merged on
// their mosaic (LowLightMerge.swift), the merge made a picture and its noise taken out by bands
// (LowLightBands.swift), written as every merge here is. Plain Swift, tested on Linux.

import Foundation
import RawDecode
import Still

public enum LowLight {
    /// How much is smoothed, and how much grain is given back.
    public struct Settings: Sendable, Equatable {
        /// How many times a band's noise its power must pass to count as the picture's.
        public var smoothing: Float
        /// The share of the noise taken off the light's finest band that is given back.
        public var grain: Float

        /// What each sensel of a 2 × 2 reads with no light, over the black its file states: taken off the merge.
        /// Levels of a file whose white is 4079 over its black; in the order the 2 × 2 is stored.
        public var dark: [Float] = [0, 0, 0, 0]

        public init(smoothing: Float, grain: Float) { (self.smoothing, self.grain) = (smoothing, grain) }

        /// Little smoothing, fine grain: what a merge is given unless told otherwise. Smoothing was 1 until the
        /// bursts made from the owner's long exposures (docs/MERGES.md, "Low light"); in a dark place the bar
        /// is up to twice as high (`LowLightBands.darkAt`). The grain is the finest band's alone, the
        /// merge's own finest noise as it is, and half as much again: nearer the long exposures' grain, and still even.
        public static let standard = Settings(smoothing: 1.25, grain: 1.5)
    }

    /// What a camera's sensels read with the lens covered, over the stated black of 16 (`Settings.dark`): measured on
    /// one iPhone 17 Pro, eight frames of 1/15 s and eight of 1/4 s by camera (docs/MERGES.md, "Low light"). The back
    /// cameras read a little under it, but for the last sensel of each 2 × 2, whatever its colour, which reads 0.42
    /// to 0.52 of a level over the three others: a tint in the darks if left in. The front camera's are even.
    public static func dark(camera: String) -> [Float] {
        switch camera {
        case "telephoto": [-0.40, -0.38, -0.38, 0.04]
        case "main": [-0.17, -0.28, -0.28, 0.23]
        case "ultraWide": [-0.12, -0.14, -0.14, 0.31]
        default: [0, 0, 0, 0]
        }
    }

    /// A burst merged.
    public struct Merged: Sendable {
        public var width: Int
        public var height: Int
        /// Which of the frames is the reference.
        public var reference: Int
        /// Whether each frame was merged (one of another exposure is left out), and whether its place beside the
        /// reference was found (one whose place was not is taken as it lies).
        public var used: [Bool]
        public var placed: [Bool]
        /// The share of its weight each frame gave (1 for the reference, 0 for one left out).
        public var gave: [Double]
        /// The share of the file's values that were under black after the noise reduction, and end at black.
        public var underBlack: Double
        /// The DNG's BaselineExposure: what brings the reference's white back to where its own decode has it.
        public var baselineExposure: Float
        public var notes: [String]
    }

    /// A frame of a burst: its name, what it recorded of the light (`Photo.light`; nil, not known), and its sensels.
    struct Frame {
        var name: String
        var light: Double?
        /// How far the hand moved its picture while it was exposed, sensels (`Shake.blur`; nil, not known).
        var shake: Double? = nil
        var read: () throws -> MosaicDNG
    }

    /// The merge before it is written: red, green and blue planes in the camera's own colours, as the sensor lies,
    /// levels above black (some under it).
    struct Picture {
        var w: Int
        var h: Int
        var rgb: [[Float]]
        /// The reference's own file, without its sensels: its white, colours, turn and gain.
        var like: MosaicDNG
        var reference: Int
        var used: [Bool]
        var placed: [Bool]
        var gave: [Double]
        var notes: [String]
    }

    /// Frames within this many stops of the first are of its exposure.
    static let oneExposure = 0.1

    /// The frames merged and cleaned.
    static func merge(_ frames: [Frame], settings: Settings = .standard, progress: (String, Double) -> Void = { _, _ in }) throws -> Picture {
        guard let first = frames.first else { throw MosaicDNG.Failure.shape("a merge needs a frame") }
        var notes: [String] = []
        // Frames of one exposure only: another's noise and blur are not this merge's.
        let used = frames.map { f in
            guard let a = first.light, let b = f.light, a > 0, b > 0 else { return true }
            return abs(log2(b / a)) <= oneExposure
        }
        let among = frames.indices.filter { used[$0] }.prefix(Bracket.burstReferenceAmong)
        progress("Reading the photos", 0)
        var (reference, sharpest) = (among.first ?? 0, -Double.infinity)
        // By the gyroscope where every frame has it: the first about as steady as the steadiest, and the frames much more
        // shaken than it left out; else the sharpest picture of the first few.
        var shaken = [Bool](repeating: false, count: frames.count)
        let of = frames.indices.filter { used[$0] }, shakes = of.compactMap { frames[$0].shake.flatMap { $0.isFinite ? $0 : nil } }
        // A frame that cannot be read, or is not a whole frame of the phone's, is left out and said: nothing a
        // burst holds stops its merge while one frame is sound.
        var unsound = [Bool](repeating: false, count: frames.count)
        func sound(_ i: Int) -> MosaicDNG? {
            guard !unsound[i], let d = try? frames[i].read(), d.pattern.count == 4, d.width >= 64, d.height >= 64, d.sensels.count >= d.width * d.height else {
                unsound[i] = true
                return nil
            }
            return d
        }
        var steadiest = shakes.count == of.count && of.count > 1
        if steadiest, let steady = Shake.kept(shakes) {
            reference = of[steady.reference]
            for (k, i) in of.enumerated() where !steady.kept[k] { shaken[i] = true }
        } else if among.count > 1 {
            for i in among {
                guard let d = sound(i) else { continue }
                let s = MosaicMerge.sharpness(d)
                if s > sharpest { (reference, sharpest) = (i, s) }
            }
        }
        var chosen = sound(reference)
        if chosen == nil {
            // The first sound one, then: shaken or not.
            steadiest = false
            for i in of where chosen == nil {
                chosen = sound(i)
                if chosen != nil { (reference, shaken[i]) = (i, false) }
            }
        }
        guard var like = chosen else { throw MosaicDNG.Failure.shape("none of the frames is a frame of the phone's") }
        chosen = nil
        var merge = MosaicMerge(reference: like)
        like.sensels = []
        for i in frames.indices where used[i] && unsound[i] { notes.append(frames[i].name + ": not a whole frame of the phone's, left out") }
        let count = frames.indices.filter { used[$0] && !shaken[$0] && !unsound[$0] }.count
        notes.append("Low light merge of \(count) photo\(count == 1 ? "" : "s") of one exposure, the reference \(frames[reference].name)"
            + (steadiest ? String(format: " (the first of the steadiest: %.1f px of shake while it was exposed)", frames[reference].shake ?? 0)
                : among.count > 1 ? " (the sharpest of the first \(among.count))" : ""))
        var placed = [Bool](repeating: true, count: frames.count), gave = [Double](repeating: 0, count: frames.count), done = 1
        gave[reference] = 1
        // The shaken last, the steadiest of them first: merged after all while too few of the others show the same.
        var merged = 1
        let turns = frames.indices.filter { !shaken[$0] } + frames.indices.filter { shaken[$0] }.sorted { (frames[$0].shake ?? 0) < (frames[$1].shake ?? 0) }
        for i in turns where i != reference {
            guard used[i] else {
                if let a = first.light, let b = frames[i].light { notes.append(frames[i].name + String(format: ": left out, another exposure (%+.1f EV)", log2(b / a))) }
                continue
            }
            if shaken[i], merged >= Shake.least {
                notes.append(frames[i].name + String(format: ": %.1f px of shake while it was exposed, left out", frames[i].shake ?? 0))
                continue
            }
            progress("Merging", min(1, Double(done) / Double(count)))
            if unsound[i] { continue }
            guard let d = sound(i) else {
                notes.append(frames[i].name + ": not a whole frame of the phone's, left out")
                continue
            }
            guard d.width == like.width, d.height == like.height, d.pattern == like.pattern, d.black == like.black, d.white == like.white else {
                notes.append(frames[i].name + ": not a frame like the reference, left out")
                continue
            }
            let added = merge.add(d)
            done += 1
            if added.other {
                (placed[i], gave[i]) = (added.place.found, 0)
                notes.append(frames[i].name + String(format: ": shows something else (%.0f times the reference's noise from it), left out", added.apart))
                continue
            }
            merged += 1
            (placed[i], gave[i]) = (added.place.found, 1 - added.lost)
            let moved = 2 * (added.place.dx * added.place.dx + added.place.dy * added.place.dy).squareRoot()
            notes.append(frames[i].name + (added.place.found ? String(format: ": %.1f px beside it", moved) : ": its place was not found, taken as it lies")
                + String(format: "; gave %.1f %% of its weight (%.1f %% of its samples dropped)", 100 * (1 - added.lost), 100 * added.dropped))
        }
        progress("Cleaning", 0)
        let (w, h, colours, summed) = (merge.w, merge.h, merge.colours, merge.count)
        var (mosaic, had) = merge.finish()
        notes.append(String(format: "each sensel had %.2f frames of %d in the mean", had.reduce(0.0) { $0 + Double($1) } / Double(max(had.count, 1)), summed))
        if summed == 1 { had = [] }
        if settings.dark.count == 4, settings.dark.contains(where: { $0 != 0 }) {
            let dark = settings.dark.map { $0 * (like.white - like.black) / 4079 }
            mosaic.withUnsafeMutableBufferPointer { m in
                Parallel.each(h) { y in for x in 0..<w { m[y * w + x] -= dark[(y & 1) * 2 + (x & 1)] } }
            }
            notes.append("its black by sensel: " + settings.dark.map { String(format: "%+.2f", $0) }.joined(separator: ", "))
        }
        // One frame's noise is measured on the reference's middle.
        var one: [[Float]] = []
        if summed > 1 {
            let m = LowLightBands.core(w, h)
            var part = [Float](repeating: 0, count: m.w * m.h)
            merge.reference.withUnsafeBufferPointer { r in for y in 0..<m.h { for x in 0..<m.w { part[y * m.w + x] = r[(y + m.y) * w + x + m.x] } } }
            one = LowLightBands.demosaic(part, m.w, m.h, colours: colours)
        }
        merge = MosaicMerge(reference: MosaicDNG(width: 2, height: 2, sensels: [0, 0, 0, 0], pattern: like.pattern, black: 0, white: 1, cameraToXYZ: like.cameraToXYZ))
        var rgb = LowLightBands.demosaic(mosaic, w, h, colours: colours)
        mosaic = []
        let report = LowLightBands.reduce(&rgb, w, h, smoothing: settings.smoothing, grain: settings.grain, frames: &had, count: summed, one: &one)
        notes.append(String(format: "noise reduction: smoothing %.2f, grain %.2f; the light is %.2f red, %.2f green, %.2f blue", settings.smoothing, settings.grain,
                            report.weights[0], report.weights[1], report.weights[2]))
        notes.append("its noise by band, levels of the sensor: " + report.noise[0].prefix(LowLightBands.lightLevels).map { String(format: "%.3f", $0) }.joined(separator: ", "))
        return Picture(w: w, h: h, rgb: rgb, like: like, reference: reference, used: used, placed: placed, gave: gave, notes: notes)
    }

    /// Merges the burst in `folder` (Shot.swift's `series`) into a linear DNG at `url`: upright, the size its frames
    /// open at, as bright as its reference opens. `make`, `model` and `dateTime` are the DNG's.
    public static func series(_ folder: URL, to url: URL, settings: Settings = .standard, make: String? = "Apple", model: String = "iPhone",
                              dateTime: String? = nil, progress: (String, Double) -> Void = { _, _ in }) throws -> Merged {
        let shot = try Shot.read(folder)
        guard let files = shot.frames, !files.isEmpty else { throw MosaicDNG.Failure.shape("not a series") }
        var settings = settings
        if settings.dark == [0, 0, 0, 0] { settings.dark = dark(camera: files[0].name) }
        // The hand's motion, where the burst has it beside it (`Shake.fileName`).
        let motion = (try? String(contentsOf: folder.appendingPathComponent(Shake.fileName), encoding: .utf8)).map(Shake.samples) ?? []
        let frames = files.map { f in
            let file = folder.appendingPathComponent(f.file)
            var (light, shake): (Double?, Double?)
            if let s = f.exposureSeconds, let iso = f.iso, s > 0, iso > 0 { light = s * iso }
            if !motion.isEmpty, let s = f.exposureSeconds, let focal = f.intrinsics?.first {
                let at = Shake.exposed(time: f.time, seconds: s)
                shake = Shake.blur(motion, from: at.from, to: at.to, focal: focal)
            }
            return Frame(name: f.file, light: light, shake: shake) { try MosaicDNG.read(file) }
        }
        return try write(try merge(frames, settings: settings, progress: progress), to: url, make: make, model: model, dateTime: dateTime, progress: progress)
    }

    /// The stored place shown at (`x`, `y`) of a picture stored `w` × `h` and turned as TIFF's `orientation` says.
    @inline(__always)
    static func stored(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ orientation: UInt16) -> (x: Int, y: Int) {
        switch orientation {
        case 2: (w - 1 - x, y)
        case 3: (w - 1 - x, h - 1 - y)
        case 4: (x, h - 1 - y)
        case 5: (y, x)
        case 6: (y, h - 1 - x)
        case 7: (w - 1 - y, h - 1 - x)
        case 8: (w - 1 - y, x)
        default: (x, y)
        }
    }

    /// Writes the merge: linear Rec. 2020, its white the reference's (or more, for a light brighter than the file's
    /// white may hold: `Bracket.headroom`). Values the noise reduction left under black end at black here: a linear
    /// DNG's values begin at 0, and after the noise reduction those under it are under by little (docs/MERGES.md).
    static func write(_ p: Picture, to url: URL, make: String?, model: String, dateTime: String?, progress: (String, Double) -> Void = { _, _ in }) throws -> Merged {
        let like = p.like, unit = 1 / max(like.white - like.black, 1)
        let m = MosaicDNG.multiply(MosaicDNG.inverse(LinearDNGWriter.rec2020ToXYZ), like.cameraToXYZ).map { $0 * unit }
        // The part of a frame the editor's decode shows, so that the merge is the size its frames open at.
        var part = (x: 0, y: 0, w: p.w, h: p.h)
        if let phase = try? Ingest.phase(width: like.width, height: like.height, pattern: RawMosaic.bayerPattern(like.pattern), period: 2),
           phase.x + phase.width <= p.w, phase.y + phase.height <= p.h {
            part = (phase.x, phase.y, phase.width, phase.height)
        }
        let turned = like.orientation >= 5 && like.orientation <= 8, (width, height) = turned ? (part.h, part.w) : (part.w, part.h)
        @inline(__always) func colour(_ i: Int, _ r: UnsafeBufferPointer<Float>, _ g: UnsafeBufferPointer<Float>, _ b: UnsafeBufferPointer<Float>) -> (Float, Float, Float) {
            (m[0] * r[i] + m[1] * g[i] + m[2] * b[i], m[3] * r[i] + m[4] * g[i] + m[5] * b[i], m[6] * r[i] + m[7] * g[i] + m[8] * b[i])
        }
        var notes = p.notes
        return try p.rgb[0].withUnsafeBufferPointer { r in try p.rgb[1].withUnsafeBufferPointer { g in try p.rgb[2].withUnsafeBufferPointer { b in
            var most = [Float](repeating: 0, count: p.h)
            most.withUnsafeMutableBufferPointer { most in
                Parallel.each(p.h) { y in for x in 0..<p.w { let c = colour(y * p.w + x, r, g, b); most[y] = max(most[y], c.0, c.1, c.2) } }
            }
            let peak = most.max() ?? 0, white = pow(2, like.baselineExposure), headroom = Bracket.headroom(peak: peak, white: white), baseline = log2(white * headroom)
            if peak > Bracket.peakShare { notes.append(String(format: "peak %.2f × the reference's white", peak)) }
            notes.append("\(width) × \(height)")
            let band = 64
            var rows = [Float](repeating: 0, count: width * 3 * band), under = [Int](repeating: 0, count: band), below = 0
            // The notes say how many values ended at black, which is known once all are written: counted first.
            for pass in 0..<2 {
                var writer: LinearDNGWriter?
                if pass == 1 {
                    notes.insert(String(format: "%.2f %% of the values were under black after it, and end at black", 100 * Double(below) / Double(max(width * height * 3, 1))), at: notes.count - 1)
                    writer = try LinearDNGWriter(url: url, width: width, height: height, baselineExposure: baseline, orientation: 1, make: make, model: model,
                                                 dateTime: dateTime, notes: notes.joined(separator: "; "))
                }
                var y = 0
                while y < height {
                    let count = min(band, height - y)
                    if pass == 1 { progress("Writing", Double(y) / Double(height)) }
                    try rows.withUnsafeMutableBufferPointer { out in
                        under.withUnsafeMutableBufferPointer { under in
                            Parallel.each(count) { k in
                                under[k] = 0
                                for x in 0..<width {
                                    let s = stored(x, y + k, part.w, part.h, like.orientation), c = colour((s.y + part.y) * p.w + s.x + part.x, r, g, b), o = (k * width + x) * 3
                                    if c.0 < 0 { under[k] += 1 }
                                    if c.1 < 0 { under[k] += 1 }
                                    if c.2 < 0 { under[k] += 1 }
                                    (out[o], out[o + 1], out[o + 2]) = (min(max(c.0 / headroom, 0), 1), min(max(c.1 / headroom, 0), 1), min(max(c.2 / headroom, 0), 1))
                                }
                            }
                        }
                        if pass == 0 { below += under[0..<count].reduce(0, +) }
                        try writer?.append(UnsafeBufferPointer(rebasing: out[0..<(count * width * 3)]), rows: count)
                    }
                    y += count
                }
                try writer?.finish()
            }
            progress("Writing", 1)
            return Merged(width: width, height: height, reference: p.reference, used: p.used, placed: p.placed, gave: p.gave,
                          underBlack: Double(below) / Double(max(width * height * 3, 1)), baselineExposure: baseline, notes: notes)
        } } }
    }
}
