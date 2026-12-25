// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A bracket merged into one linear DNG (tonality-editor, crates/devtools/src/merge.rs: `hdr` and `merge_bracket`,
// the owner's Apache-2.0 work, translated; docs/MERGES.md). The reference is the median exposure; every frame is
// aligned to it on proxies, its exposure step measured against its neighbour a step nearer the reference, its
// noise measured, and it is merged in one streaming pass, samples that disagree with the reference beyond their noise
// left out.
//
// What differs from the server's, and why (docs/MERGES.md has the whole of it):
// - The photos are the editor's decode, not the camera's own mosaic: each states its white and where it stops
//   measuring (`Photo`), and the merge is linear Rec. 2020 as the panorama's.
// - The exposure steps are measured on the proxies, which are in memory anyway, where the server reads every frame
//   at full size once more for it.
// - Every frame is held against the reference frame (`HDR.Anchor`), the darker frames first, where the server holds
//   it against a first pass's mean: one full read of each frame, not three, and one in memory at a time.
// - What a frame states of the gain its values still want is counted in its exposure (`Photo.light`), and a step most
//   of the picture agrees on is believed whatever EXIF says. A frame is measured up to where it bends
//   (`HDR.linearTo`), and placed beside its homography (`HDR.moves`).
// - An alignment few matches agree on is not taken (the test the server keeps for a stack's neighbours), and a
//   frame is aligned at a half and a quarter of the proxies' size too, where more matches agree there.
// - The result is at most `maxPixels(budget:)`: the photos are read smaller, all alike, when they are larger.
// - The phone's own frames are merged twice over: demosaicked, as any photo's, then corrected by their own sensels
//   (Refine.swift).
// - A burst, frames of one exposure (`burstStops`), is merged by rules of its own, which the server has not: the
//   reference is the sharpest of its first three frames, each frame's step is measured against the reference itself,
//   and its noise is measured once, on the reference.
// Plain Swift, tested on Linux.

import Foundation
import Still

public enum Bracket {
    /// The merge's own memory for each pixel of its result, in bytes: the sums (24), what the frames are held
    /// against (6) and the frame being added (6).
    public static let bytesPerPixel = 36

    /// The largest result, in pixels, whose merge fits the memory a panorama of `budget` pixels takes (six bytes a
    /// pixel): 20 million at the phone's 120 million.
    public static func maxPixels(budget: Int) -> Int { max(1, budget * 6 / bytesPerPixel) }

    /// Photos whose stated exposures are all within this many stops of their median are a burst: frames of one
    /// exposure, merged for their noise (the camera's own varies a burst's exposure by nothing; a third of a stop
    /// leaves room for photos taken one by one with the exposure left to the camera).
    public static let burstStops = 1.0 / 3

    /// Of how many of a burst's first frames the sharpest is the reference: the moment the shutter was pressed, or
    /// just after (Hasinoff et al. 2016 choose among the first three for the same reason).
    public static let burstReferenceAmong = 3

    /// How a merge of frames in the camera's own colours, as the sensor lay, is written: upright, in Rec. 2020.
    struct Finish {
        /// What it is a merge of, for the notes.
        var name: String
        /// Camera RGB → linear Rec. 2020, row-major.
        var toRec2020: [Float]
        /// TIFF's orientation of the frames.
        var orientation: UInt16
        /// The value the editor's decode gives the white of the reference, by its place among the frames: the merge opens
        /// as bright.
        var white: (Int) -> Float
        /// The part of a frame the editor's decode shows (`Ingest.phase`), which the merge is written as, so that it is
        /// the size its frames open at: all of it for a pattern that begins on red, a sensel in for the phone's.
        var shown: (x: Int, y: Int, width: Int, height: Int)?
        /// What the reference sees, in depth, upright, for the merge to carry, and how it was come by; asked for once the
        /// picture is made.
        var depth: ((_ reference: Int, _ progress: (String, Double) -> Void) -> (map: DepthMap, note: String)?)?

        /// What is written of a picture `w` × `h`: a frame's own size, or one read smaller, whole.
        private func part(_ w: Int, _ h: Int) -> (x: Int, y: Int, width: Int, height: Int) {
            guard let shown, shown.x + shown.width <= w, shown.y + shown.height <= h else { return (0, 0, w, h) }
            return shown
        }

        /// The size upright of a picture `w` × `h`.
        func size(_ w: Int, _ h: Int) -> (width: Int, height: Int) {
            let p = part(w, h)
            return orientation >= 5 && orientation <= 8 ? (p.height, p.width) : (p.width, p.height)
        }

        /// The stored pixel shown at (`x`, `y`) of a picture stored `w` × `h`.
        @inline(__always)
        private func from(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> (x: Int, y: Int) {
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

        /// `picture`'s colour at its pixel `i`.
        @inline(__always)
        func colour(_ picture: UnsafeBufferPointer<UInt16>, _ values: UnsafeBufferPointer<Float>, _ i: Int) -> (Float, Float, Float) {
            let (r, g, b) = (values[Int(picture[i * 3])], values[Int(picture[i * 3 + 1])], values[Int(picture[i * 3 + 2])]), m = toRec2020
            return (m[0] * r + m[1] * g + m[2] * b, m[3] * r + m[4] * g + m[5] * b, m[6] * r + m[7] * g + m[8] * b)
        }

        /// The brightest value of `picture` (`w` × `h`) so.
        func peak(_ picture: [UInt16], _ w: Int, _ h: Int) -> Float {
            var rows = [Float](repeating: 0, count: h)
            picture.withUnsafeBufferPointer { p in Half.values.withUnsafeBufferPointer { values in rows.withUnsafeMutableBufferPointer { rows in
                Parallel.each(h) { y in
                    var most: Float = 0
                    for x in 0..<w {
                        let c = colour(p, values, y * w + x), v = max(c.0, c.1, c.2)
                        if v.isFinite, v > most { most = v }
                    }
                    rows[y] = most
                }
            } } }
            return rows.max() ?? 0
        }

        /// `count` upright rows from row `y`, each value times `k`.
        func rows(_ picture: [UInt16], _ w: Int, _ h: Int, _ y: Int, count: Int, times k: Float, into out: UnsafeMutableBufferPointer<Float>) {
            let across = size(w, h).width, p0 = part(w, h)
            picture.withUnsafeBufferPointer { p in Half.values.withUnsafeBufferPointer { values in
                Parallel.each(count) { r in
                    for x in 0..<across {
                        let s = from(x, y + r, p0.width, p0.height), c = colour(p, values, (s.y + p0.y) * w + s.x + p0.x), o = (r * across + x) * 3
                        (out[o], out[o + 1], out[o + 2]) = (c.0 * k, c.1 * k, c.2 * k)
                    }
                }
            } }
        }
    }

    /// A bracket merged.
    public struct Merged: Sendable {
        public var width: Int
        public var height: Int
        /// Whether the photos were of one exposure, and merged as a burst.
        public var burst = false
        /// Which of the photos is the reference.
        public var reference: Int
        /// What multiplies each photo's values (its white at 1) into the reference's radiance.
        public var scales: [Double]
        /// Whether each photo was aligned on its picture (the reference is; one that was not is taken as it is).
        public var aligned: [Bool]
        /// Pixels no sample was kept for: every frame saturated there (the darkest frame's value, saturated too), or
        /// the reference was and what the others measured had moved there since (the reference's value). And the
        /// largest scale from a frame into the reference's radiance.
        public var fell: Int
        public var darkest: Double
        /// Samples (a pixel of a frame) that measured the light, and those dropped as ghosts.
        public var measured: Int
        public var dropped: Int
        /// The brightest value, the reference's white at 1.
        public var peak: Float
        /// The DNG's BaselineExposure: what brings the reference's white back to where its own decode has it.
        public var baselineExposure: Float
        /// What the merge did, for the DNG's notes and the log.
        public var notes: [String]
    }

    /// Merges `photos` into a linear DNG at `url`. `budget` is the panorama's (`PhotoMerge.merge`): pixels of six
    /// bytes; the result is at most `maxPixels(budget:)`. `make`, `model` and `dateTime` (as EXIF writes it) are
    /// the DNG's. `progress` gets what is being done, a short sentence, and how far along.
    public static func merge(_ photos: [Photo], to url: URL, budget: Int = 120_000_000, make: String? = nil,
                             model: String = "Tonalite merge", dateTime: String? = nil,
                             progress: (String, Double) -> Void = { _, _ in }) throws -> Merged {
        try merge(photos, to: url, budget: budget, finish: nil, make: make, model: model, dateTime: dateTime, progress: progress)
    }

    /// The same; with `finish`, for photo mode's own series: the first photo is the shot's own, and the reference is it
    /// or the sharpest of those of its exposure that follow it.
    static func merge(_ photos: [Photo], to url: URL, budget: Int, finish: Finish?, make: String?, model: String, dateTime: String?,
                      progress: (String, Double) -> Void) throws -> Merged {
        let n = photos.count
        guard n >= 2 else { throw MergeFailure.tooFew("an HDR merge needs two photos") }
        progress("Reading the photos", 0)
        // What each frame let in, by its EXIF; where one doesn't say, by how bright each proxy is.
        let byExif = photos.allSatisfy { ($0.light ?? 0) > 0 }
        var light = photos.map { $0.light ?? 0 }
        if !byExif {
            for (i, photo) in photos.enumerated() {
                progress("Reading the photos", Double(i) / Double(n))
                let grey = try photo.proxy().grey
                light[i] = pow(2, Double(grey.data.reduce(0) { $0 + Double($1) } / Double(max(grey.data.count, 1))))
            }
        }
        let order = (0..<n).sorted { light[$0] != light[$1] ? light[$0] < light[$1] : $0 < $1 }
        var reference = finish == nil ? order[n / 2] : 0
        // One exposure for all, by what they state: a burst.
        let burst = byExif && light.allSatisfy { abs(log2($0 / light[reference])) <= burstStops }
        // A burst's reference is the sharpest of its first frames: a hand shakes each frame differently, and every
        // other frame is merged onto this one. Its proxy is kept; the others' were read to be looked at.
        var sharpest: Proxy?
        let first = burst ? n : finish == nil ? 0 : light.prefix { abs(log2($0 / light[0])) <= burstStops }.count
        let among = min(burstReferenceAmong, first)
        if among > 1 {
            var most = -Double.infinity
            for i in 0..<among {
                progress("Reading the photos", Double(i) / Double(n))
                let proxy = try photos[i].proxy()
                let detail = Bracket.detail(proxy.grey)
                if detail > most { (most, reference, sharpest) = (detail, i, proxy) }
            }
        }
        var notes = [burst ? "Burst merge of \(n) photos of one exposure, the reference \(photos[reference].name) (the sharpest of the first \(among))"
                     : finish != nil ? "\(finish!.name) merge of \(n) photos, the reference \(photos[reference].name) (" + (among > 1 ? "the sharpest of the first \(among))" : "the first)")
                     : "HDR merge of \(n) photos, the reference \(photos[reference].name) (the median exposure"
                       + (byExif ? ")" : ", by the pictures: a photo states no exposure)")]

        // Per frame: the homography from the reference on the proxies, the scale into the reference's radiance,
        // and the noise. Scales are measured as a chain, outward from the reference in both directions, each frame
        // against its neighbour a step nearer: far apart, too few pixels are well exposed in both.
        struct Placed {
            var h = Homography.identity
            var proxyWidth = 1
            var scale = 1.0
            var aligned = false
            var noise = HDR.standInNoise
            /// Not merged: nothing says where it lies.
            var out = false
            /// The share of its white at or above which it measured nothing: the photo's own, or where it bends.
            var nearWhite: Float = HDR.nearWhite
        }
        var plan = [Placed](repeating: Placed(), count: n)
        for i in 0..<n { plan[i].nearWhite = photos[i].nearWhite }
        var (pw, ph) = (1, 1)
        // The proxies live here only: they go before the frames come.
        do {
            let referenceProxy = try sharpest ?? photos[reference].proxy()
            sharpest = nil
            (pw, ph) = (referenceProxy.picture.w, referenceProxy.picture.h)
            plan[reference].proxyWidth = pw
            plan[reference].aligned = true
            let referencePyramid = Align.Pyramid(referenceProxy.grey)
            func proxyFrame(_ i: Int, _ picture: Decoded, _ h: Homography) -> HDR.Frame {
                HDR.Frame(picture: picture, unit: photos[i].unit, nearWhite: plan[i].nearWhite, clipSpace: photos[i].clipSpace,
                          scale: 1, gain: 0, read: 0, fromRef: h.betweenCentres)
            }
            let rp = order.firstIndex(of: reference)!
            var done = 0
            // A burst's frames are each measured against the reference itself: of one exposure, every frame
            // exposes well what the reference does, and a chain would only add its steps' errors up.
            let chains = burst ? [(0..<n).filter { $0 != reference }] : [Array(order[(rp + 1)...]), Array(order[..<rp].reversed())]
            for chain in chains {
                var neighbour = (i: reference, picture: referenceProxy.picture, h: Homography.identity, scale: 1.0)
                for i in chain {
                    progress("Aligning", Double(done) / Double(n - 1))
                    done += 1
                    let proxy = try photos[i].proxy()
                    plan[i].proxyWidth = proxy.picture.w
                    var note = photos[i].name + ": "
                    var found = Align.align(referencePyramid, Align.Pyramid(proxy.grey)), shared = false
                    // Far apart in exposure, much of one is white where the other shows something, and little matches:
                    // then both as far up as both measured, which look alike.
                    let apart = log2(light[reference] / light[i])
                    if byExif, abs(apart) > burstStops, !(found.map { Align.trusted($0.0) } ?? false) {
                        let top = Bracket.bothMeasured + Float(min(apart, 0))
                        let two = (referenceProxy.grey.under(top), proxy.grey.under(top - Float(apart)))
                        if let again = Align.align(Align.Pyramid(two.0), Align.Pyramid(two.1)), Align.trusted(again.0) { (found, shared) = (again, true) }
                    }
                    if let (a, reduced) = found, Align.trusted(a) {
                        plan[i].h = a.h
                        plan[i].aligned = true
                        note += String(format: "aligned, %d of %d matches agree (rms %.2f px%@)", a.inliers, a.matches, a.rms,
                                       (reduced > 1 ? ", on pictures \(reduced) times smaller" : "") + (shared ? ", on the light both measured" : ""))
                    } else if finish != nil, byExif, apart < -burstStops {
                        // A brighter frame counts for more than the reference in its shadows: pixels off, it blurs them.
                        plan[i].out = true
                        note += "left out: where it lies is not to be told"
                    } else if let (a, _) = found {
                        note += "taken as it is (only \(a.inliers) of \(a.matches) matches agree)"
                    } else {
                        note += "no alignment, taken as it is"
                    }
                    // How many times more light the neighbour recorded: EXIF's word first, then what the pictures say.
                    let guess = light[neighbour.i] / light[i]
                    // Up to where the brighter of the two is linear: what it read above is not a measurement.
                    if abs(log2(guess)) > burstStops, photos[i].linear, photos[neighbour.i].linear {
                        let brighter = light[i] > light[neighbour.i]
                        let two = (proxyFrame(neighbour.i, neighbour.picture, neighbour.h), proxyFrame(i, proxy.picture, plan[i].h))
                        if let to = brighter ? HDR.linearTo(two.1, two.0, w: pw, h: ph) : HDR.linearTo(two.0, two.1, w: pw, h: ph) {
                            let bends = brighter ? i : neighbour.i
                            plan[bends].nearWhite = min(plan[bends].nearWhite, to)
                            notes.append(String(format: "%@: bends from %.2f of its white, measured up to there", photos[bends].name, to))
                        }
                    }
                    let measured = HDR.measuredStep(proxyFrame(neighbour.i, neighbour.picture, neighbour.h),
                                                     proxyFrame(i, proxy.picture, plan[i].h), w: pw, h: ph)
                    // Half a stop from EXIF is not a bracket's rounding: a failed measurement, and EXIF it is, unless
                    // most of the picture says it. (The owner's first brackets, 2026-12-24: 0.6 and 1.5 stops from
                    // EXIF, which says nothing of the gain a camera gives each frame. Merged by EXIF, nine samples of
                    // ten were dropped as ghosts.) A rendered photo's values went through its camera's tone curve: its
                    // measured step stands further from EXIF.
                    let tolerance = photos[i].linear && photos[neighbour.i].linear ? 0.5 : 1.5
                    var step = guess
                    if let m = measured, !byExif || m.share > 0.5 || abs(log2(m.ratio) - log2(guess)) < tolerance { step = m.ratio }
                    if !(step.isFinite && step > 0) { step = 1 }
                    plan[i].scale = neighbour.scale * step
                    note += String(format: "; %+.2f EV from the %@ %@, %@, %+.2f EV from the reference",
                                   -log2(guess), burst ? "reference" : "frame before", byExif ? "by EXIF" : "by the pictures' brightness",
                                   measured.map { String(format: "%+.2f measured", -log2($0.ratio)) } ?? "not measured",
                                   -log2(plan[i].scale))
                    notes.append(note)
                    if !burst { neighbour = (i, proxy.picture, plan[i].h, plan[i].scale) }
                }
            }
        }

        // Every photo read alike: as large as it is, or all smaller by one factor that brings the result within
        // the budget.
        let full = try photos.map { try $0.size(Int.max) }
        let cap = maxPixels(budget: budget)
        let reduce = min(1, (Double(cap) / Double(max(full[reference].width * full[reference].height, 1))).squareRoot())
        let edges = full.map { max(64, Int((Double(max($0.width, $0.height)) * reduce).rounded())) }
        if reduce < 1 { notes[0] += String(format: ", read at %.0f %% of their size", reduce * 100) }

        // One frame in memory at a time: the reference first (its size is the result's, and it is what the others are
        // held against), then the darker ones, nearest first, which measured what the reference is saturated at, then
        // the brighter ones.
        let at = order.firstIndex(of: reference)!
        let sequence = ([reference] + (burst ? (0..<n).filter { $0 != reference } : order[..<at].reversed() + order[(at + 1)...]))
            .filter { !plan[$0].out }
        var accum: HDR.Accum?
        var anchor: HDR.Anchor?
        var fits = [(fromRef: Homography, moves: HDR.Moves?)](repeating: (.identity, nil), count: n)
        // The phone's own frames: the sensor's noise, one law for every ISO, from all their sensels. Measured on each
        // demosaicked picture alone it came out a third short, and five times in a bracket's darkest frame, most of which
        // is black: a fifth of the first real bracket was dropped as ghosts for being noisier than that. The phone's
        // camera also averages its frames over time while it is still, so two of them differ the less the closer they were
        // taken: what a pair differs by is no measure of it either.
        var law: (gain: Double, read: Double)?, isos = [Double](repeating: 100, count: n)
        let fromSensels = finish != nil && reduce == 1 && photos.allSatisfy { $0.mosaic != nil }
        if fromSensels {
            law = Mosaic.noise(try sequence.map { i in
                let m = try photos[i].mosaic!()
                isos[i] = m.iso
                return (m.iso, m.plain())
            })
        }
        for (k, i) in sequence.enumerated() {
            progress("Merging", Double(k) / Double(n))
            let picture = try photos[i].decoded(longEdge: edges[i])
            if accum == nil { accum = HDR.Accum(w: picture.w, h: picture.h) }
            // The phone's own by the sensor's law. Others by their picture; one exposure and one ISO: a burst's frames
            // share the noise measured on its reference.
            plan[i].noise = law.map { ($0.gain * isos[i], $0.read * isos[i] * isos[i]) }
                ?? (burst && k > 0 ? plan[reference].noise : picture.noise(unit: photos[i].unit))
            // Proxy → full: the homography carried to each frame's own pixels.
            let fromRef = plan[i].h.carried(from: Double(accum!.w) / Double(pw), to: Double(picture.w) / Double(plan[i].proxyWidth))
            let frame = HDR.Frame(picture: picture, unit: photos[i].unit, nearWhite: plan[i].nearWhite,
                                  clipSpace: photos[i].clipSpace, scale: plan[i].scale, gain: plan[i].noise.gain,
                                  read: plan[i].noise.read, fromRef: fromRef.betweenCentres)
            fits[i] = (fromRef.betweenCentres, nil)
            if k == 0 {
                accum!.add(frame)
                anchor = HDR.Anchor(frame)
            } else {
                let moves = HDR.moves(frame, anchor: anchor!)
                fits[i].moves = moves
                let l = moves.lengths
                let before = (accum!.measured, accum!.dropped)
                accum!.add(frame, anchor: &anchor!, moves: moves)
                notes.append(photos[i].name + String(format: ": moved %.2f px beside it, %.2f at most; %.1f %% dropped", l.middle, l.most,
                                                     100 * Double(accum!.dropped - before.1) / Double(max(accum!.measured - before.0, 1))))
                anchor!.measures(frame)
            }
        }
        anchor = nil
        guard var accum else { throw MergeFailure.unreadable(photos[reference].name) }
        let (w, h) = (accum.w, accum.h), (measured, dropped, fell) = (accum.measured, accum.dropped, accum.fell)
        // The phone's own: the picture alone from here, corrected by the frames' sensels, all in memory, two bytes each.
        var own: [UInt16] = []
        if finish != nil {
            own = accum.halves()
            accum = HDR.Accum(w: 0, h: 0)
            if fromSensels {
                let mosaics = try sequence.map { try photos[$0].mosaic!() }
                let law = law ?? (HDR.standInNoise.gain / 100, HDR.standInNoise.read / 10_000)
                notes.append(String(format: "the sensor's noise at ISO %.0f, its white at 1: %.3g v + %.3g", mosaics[0].iso,
                                    law.gain * mosaics[0].iso, law.read * mosaics[0].iso * mosaics[0].iso))
                var refine = Refine(w: w, h: h, picture: own, frames: zip(sequence, mosaics).map { i, m in
                    let g = m.iso * plan[i].scale
                    return Refine.Frame(mosaic: m, scale: Float(plan[i].scale), nearWhite: plan[i].nearWhite,
                                        noise: (Float(law.gain * g), Float(law.read * g * g)), fromRef: fits[i].fromRef, moves: fits[i].moves)
                }, reference: 0)
                own = []
                for k in 0..<Refine.rounds {
                    progress("Sharpening", Double(k) / Double(Refine.rounds))
                    refine.round()
                }
                own = refine.picture
                notes.append("corrected by the frames' sensels, their places by " + refine.moved.dropFirst()
                    .map { String(format: "%.2f", $0.middle) }.joined(separator: ", ") + " px more at the last")
            }
        }
        let peak = finish?.peak(own, w, h) ?? accum.peak
        let darkest = plan.map(\.scale).max() ?? 1

        // The file's white, 1.0, is the reference's white, or more when the merge holds more (`headroom`);
        // BaselineExposure brings the reference's white back to where its own decode has it, so the merge opens as
        // bright as its reference does in the editor.
        let white = max(finish?.white(reference) ?? photos[reference].white, 1e-6)
        let headroom = Bracket.headroom(peak: peak, white: white)
        let baseline = log2(white * headroom)
        if dropped > 0 {
            notes.append(String(format: "%d samples dropped as ghosts (%.2f %% of those that measured the light)", dropped,
                                100 * Double(dropped) / Double(max(measured, 1))))
        } else {
            notes.append("no sample dropped as a ghost")
        }
        if fell > 0 { notes.append("\(fell) pixels measured by no frame: saturated in every one, or in the reference and something else in the others") }
        notes.append(String(format: "peak %.1f × the reference's white (%+.1f EV)", peak, log2(max(peak, 1e-6))))
        if peak > headroom { notes.append(String(format: "kept up to %.0f × the reference's white", headroom)) }
        let (width, height) = finish?.size(w, h) ?? (w, h)
        notes.append("\(width) × \(height)")
        let depth = finish?.depth?(reference, progress)
        if let d = depth { notes.append("\(d.note), \(d.map.width) × \(d.map.height)") }

        let writer = try LinearDNGWriter(url: url, width: width, height: height, baselineExposure: baseline, orientation: 1,
                                         make: make, model: model, dateTime: dateTime, notes: notes.joined(separator: "; "),
                                         depth: depth?.map)
        let band = 64
        var rows = [Float](repeating: 0, count: width * 3 * band)
        var y = 0
        while y < height {
            let count = min(band, height - y)
            progress("Writing", Double(y) / Double(height))
            try rows.withUnsafeMutableBufferPointer { out in
                if let finish {
                    finish.rows(own, w, h, y, count: count, times: 1 / headroom, into: out)
                } else {
                    accum.rows(y, count: count, times: 1 / headroom, into: out)
                }
                for i in 0..<(count * width * 3) { out[i] = max(0, min(1, out[i])) }
                try writer.append(UnsafeBufferPointer(rebasing: out[0..<(count * width * 3)]), rows: count)
            }
            y += count
        }
        try writer.finish()
        progress("Writing", 1)
        return Merged(width: width, height: height, burst: burst, reference: reference, scales: plan.map(\.scale), aligned: plan.map(\.aligned),
                      fell: fell, darkest: darkest, measured: measured, dropped: dropped, peak: peak,
                      baselineExposure: baseline, notes: notes)
    }

    /// Up to where two frames are compared when one is mostly white: log₂ of the share of its white.
    static let bothMeasured: Float = -0.75

    /// How much fine detail a proxy holds: the mean square of its log luminance's Laplacian (4I less its four
    /// neighbours). Of a burst's frames, alike but for the hand's shake and their noise, the sharpest has the most.
    static func detail(_ g: Grey) -> Double {
        let (w, h) = (g.w, g.h)
        guard w > 2, h > 2 else { return 0 }
        var rows = [Double](repeating: 0, count: h)
        g.data.withUnsafeBufferPointer { d in
            rows.withUnsafeMutableBufferPointer { rows in
                Parallel.each(h - 2) { k in
                    let y = k + 1
                    var sum = 0.0
                    for x in 1..<(w - 1) {
                        let i = y * w + x
                        let l: Float = 4 * d[i] - d[i - 1] - d[i + 1] - d[i - w] - d[i + w]
                        sum += Double(l * l)
                    }
                    rows[y] = sum
                }
            }
        }
        return rows.reduce(0, +) / Double((w - 2) * (h - 2))
    }

    /// The share of a merge's file's white its brightest value is put at. The editor's decode (Core Image) takes a
    /// value from 90 % of a file's white for clipped and rebuilds it from the other two colours (docs/MERGES.md,
    /// "Clipped samples"): a merge's highlights are measurements, and stay under that.
    public static let peakShare: Float = 0.85

    /// What a merge's values are divided by for its file (1.0 the file's white): 1 while its brightest, `peak` (the
    /// reference's white at 1), is within `peakShare`; else what puts `peak` there. No more than leaves the file's
    /// BaselineExposure within the 8 stops a reader keeps (`white` is the decoded value of the reference's white);
    /// what is brighter still is clipped.
    public static func headroom(peak: Float, white: Float) -> Float {
        min(max(1, peak / peakShare), max(1, 256 / white))
    }

}
