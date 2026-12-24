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
        var reference = order[n / 2]
        // One exposure for all, by what they state: a burst.
        let burst = byExif && light.allSatisfy { abs(log2($0 / light[reference])) <= burstStops }
        // A burst's reference is the sharpest of its first frames: a hand shakes each frame differently, and every
        // other frame is merged onto this one. Its proxy is kept; the others' were read to be looked at.
        var sharpest: Proxy?
        if burst {
            var most = -Double.infinity
            for i in 0..<min(burstReferenceAmong, n) {
                progress("Reading the photos", Double(i) / Double(n))
                let proxy = try photos[i].proxy()
                let detail = Bracket.detail(proxy.grey)
                if detail > most { (most, reference, sharpest) = (detail, i, proxy) }
            }
        }
        var notes = [burst ? "Burst merge of \(n) photos of one exposure, the reference \(photos[reference].name) (the sharpest of the first \(min(burstReferenceAmong, n)))"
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
                    let found = Align.align(referencePyramid, Align.Pyramid(proxy.grey))
                    if let (a, reduced) = found, Align.trusted(a) {
                        plan[i].h = a.h
                        plan[i].aligned = true
                        note += String(format: "aligned, %d of %d matches agree (rms %.2f px%@)", a.inliers, a.matches, a.rms,
                                       reduced > 1 ? ", on pictures \(reduced) times smaller" : "")
                    } else if let (a, _) = found {
                        note += "taken as it is (only \(a.inliers) of \(a.matches) matches agree)"
                    } else {
                        note += "no alignment, taken as it is"
                    }
                    // How many times more light the neighbour recorded: EXIF's word first, then what the pictures say.
                    let guess = light[neighbour.i] / light[i]
                    // Up to where the brighter of the two is linear: what it read above is not a measurement.
                    if !burst, photos[i].linear, photos[neighbour.i].linear {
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
        let sequence = [reference] + (burst ? (0..<n).filter { $0 != reference } : order[..<at].reversed() + order[(at + 1)...])
        var accum: HDR.Accum?
        var anchor: HDR.Anchor?
        for (k, i) in sequence.enumerated() {
            progress("Merging", Double(k) / Double(n))
            let picture = try photos[i].decoded(longEdge: edges[i])
            if accum == nil { accum = HDR.Accum(w: picture.w, h: picture.h) }
            // One exposure and one ISO: a burst's frames share the noise measured on its reference.
            plan[i].noise = burst && k > 0 ? plan[reference].noise : picture.noise(unit: photos[i].unit)
            // Proxy → full: the homography carried to each frame's own pixels.
            let fromRef = plan[i].h.carried(from: Double(accum!.w) / Double(pw), to: Double(picture.w) / Double(plan[i].proxyWidth))
            let frame = HDR.Frame(picture: picture, unit: photos[i].unit, nearWhite: plan[i].nearWhite,
                                  clipSpace: photos[i].clipSpace, scale: plan[i].scale, gain: plan[i].noise.gain,
                                  read: plan[i].noise.read, fromRef: fromRef.betweenCentres)
            if k == 0 {
                accum!.add(frame)
                anchor = HDR.Anchor(frame)
            } else {
                let moves = HDR.moves(frame, anchor: anchor!)
                let l = moves.lengths
                notes.append(photos[i].name + String(format: ": moved %.2f px beside it, %.2f at most", l.middle, l.most))
                accum!.add(frame, anchor: &anchor!, moves: moves)
                anchor!.measures(frame)
            }
        }
        anchor = nil
        guard let accum else { throw MergeFailure.unreadable(photos[reference].name) }
        let (w, h) = (accum.w, accum.h)
        let fell = accum.fell
        let peak = accum.peak
        let darkest = plan.map(\.scale).max() ?? 1

        // The file's white, 1.0, is the reference's white, or more when the merge holds more (`headroom`);
        // BaselineExposure brings the reference's white back to where its own decode has it, so the merge opens as
        // bright as its reference does in the editor.
        let white = max(photos[reference].white, 1e-6)
        let headroom = Bracket.headroom(peak: peak, white: white)
        let baseline = log2(white * headroom)
        if accum.dropped > 0 {
            notes.append(String(format: "%d samples dropped as ghosts (%.2f %% of those that measured the light)", accum.dropped,
                                100 * Double(accum.dropped) / Double(max(accum.measured, 1))))
        } else {
            notes.append("no sample dropped as a ghost")
        }
        if fell > 0 { notes.append("\(fell) pixels measured by no frame: saturated in every one, or in the reference and something else in the others") }
        notes.append(String(format: "peak %.1f × the reference's white (%+.1f EV)", peak, log2(max(peak, 1e-6))))
        if peak > headroom { notes.append(String(format: "kept up to %.0f × the reference's white", headroom)) }
        notes.append("\(w) × \(h)")

        let writer = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: baseline, orientation: 1,
                                         make: make, model: model, dateTime: dateTime, notes: notes.joined(separator: "; "))
        let band = 64
        var rows = [Float](repeating: 0, count: w * 3 * band)
        var y = 0
        while y < h {
            let count = min(band, h - y)
            progress("Writing", Double(y) / Double(h))
            try rows.withUnsafeMutableBufferPointer { out in
                accum.rows(y, count: count, times: 1 / headroom, into: out)
                for i in 0..<(count * w * 3) { out[i] = max(0, min(1, out[i])) }
                try writer.append(UnsafeBufferPointer(rebasing: out[0..<(count * w * 3)]), rows: count)
            }
            y += count
        }
        try writer.finish()
        progress("Writing", 1)
        return Merged(width: w, height: h, burst: burst, reference: reference, scales: plan.map(\.scale), aligned: plan.map(\.aligned),
                      fell: fell, darkest: darkest, measured: accum.measured, dropped: accum.dropped, peak: peak,
                      baselineExposure: baseline, notes: notes)
    }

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
