// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A focus stack joined into one linear DNG (tonality-editor, crates/devtools/src/merge.rs: `stack`, the owner's
// Apache-2.0 work, translated; docs/MERGES.md). Frames are aligned as a chain, each to its neighbour on proxies
// (neighbours differ least in focus), the homographies composed onto the middle frame and carried to full
// resolution. Two streaming passes: the first measures focus into a depth map, the second blends each frame by its
// share of it; the result is cropped to what every frame saw.
//
// What differs from the server's, and why (docs/MERGES.md has the whole of it):
// - The photos are the editor's decode (`Photo`), each as its own white balance has it, where the server gives
//   every frame the reference's.
// - Each frame's exposure is measured against its neighbour's, as a bracket's is, and taken out: a phone exposes
//   each photo of a stack on its own, where the server's stacks come from a camera held at one exposure.
// - Neighbours are aligned at a half and a quarter of the proxies' size too, where more matches agree there:
//   two photos focused far apart, as a phone's few are, show no corner alike at the proxies' own size.
// - A frame is never held as floats beside its warp: its focus is measured from its log luminance alone, and it is
//   warped straight onto the blend's padded canvas; the blend ends in its own sums' memory (Blend.swift).
// - The result is at most `maxPixels(budget:)`: the photos are read smaller, all alike, when they are larger.
// Plain Swift, tested on Linux.

import Foundation
import Still

public enum FocusStack {
    /// The stack's own memory for each pixel of its result, at its most (a frame being warped in the second pass),
    /// in bytes: the blend's sums over its bands (21), the depth map (4), the frame as decoded (6), warped (12) and
    /// where it has data (4).
    public static let bytesPerPixel = 48

    /// The largest result, in pixels, whose stack fits the memory a panorama of `budget` pixels takes (six bytes a
    /// pixel): 15 million at the phone's 120 million.
    public static func maxPixels(budget: Int) -> Int { max(1, budget * 6 / bytesPerPixel) }

    /// The blend's bands (the server's).
    public static let levels = 6

    /// A stack joined.
    public struct Stacked: Sendable {
        /// The result's size: what every photo saw.
        public var width: Int
        public var height: Int
        /// The reference's size, and where the result is in it.
        public var fullWidth: Int
        public var fullHeight: Int
        public var crop: (x: Int, y: Int)
        /// Which of the photos is the reference: the middle one.
        public var reference: Int
        /// What multiplies each photo's values (its white at 1) into the reference's.
        public var scales: [Double]
        public var baselineExposure: Float
        /// What the stack did, for the DNG's notes and the log.
        public var notes: [String]
    }

    /// Joins `photos`, in the order they were focused (the order they were taken), into a linear DNG at `url`.
    /// Neighbours that don't look like one focus stack (too few matches agree, a scale focusing can't make, a scene
    /// that moved) are refused with `MergeFailure.notOneStack`, unless `force`. `budget` is the panorama's: the
    /// result is at most `maxPixels(budget:)`. `make`, `model` and `dateTime` (as EXIF writes it) are the DNG's.
    public static func merge(_ photos: [Photo], to url: URL, force: Bool = false, budget: Int = 120_000_000,
                             make: String? = nil, model: String = "Tonalite merge", dateTime: String? = nil,
                             progress: (String, Double) -> Void = { _, _ in }) throws -> Stacked {
        let n = photos.count
        guard n >= 2 else { throw MergeFailure.tooFew("a focus stack needs two photos") }
        let reference = n / 2
        var notes = ["focus stack of \(n) photos, the reference \(photos[reference].name) (the middle one)"]
        progress("Reading the photos", 0)

        // Reference → each frame on proxies, composed outward along the chain; and each frame's exposure against
        // the reference's, a neighbour at a time.
        var fromRef = [Homography](repeating: .identity, count: n)
        var scales = [Double](repeating: 1, count: n)
        var proxyWidth = [Int](repeating: 1, count: n)
        var referenceProxyWidth = 1
        do {
            let referenceProxy = try photos[reference].proxy()
            let referencePyramid = Align.Pyramid(referenceProxy.grey)
            referenceProxyWidth = referenceProxy.picture.w
            proxyWidth[reference] = referenceProxyWidth
            var done = 0
            for (range, step) in [(Array((reference + 1)..<n), -1), (Array((0..<reference).reversed()), 1)] {
                var (neighbour, neighbourPyramid) = (referenceProxy, referencePyramid)
                for i in range {
                    progress("Aligning", Double(done) / Double(n - 1))
                    done += 1
                    let nb = i + step
                    let proxy = try photos[i].proxy()
                    let pyramid = Align.Pyramid(proxy.grey)
                    proxyWidth[i] = proxy.picture.w
                    // At the proxies' size, and at a half and a quarter of it: neighbours focused far apart show no
                    // corner alike until their blur is small beside the picture.
                    guard let (a, reduced) = Align.align(neighbourPyramid, pyramid) else {
                        throw MergeFailure.notOneStack(first: photos[nb].name, second: photos[i].name, reason: "they don't align")
                    }
                    // How many times more light the neighbour recorded: 1 unless EXIF says otherwise, then what the
                    // pictures say when that is within half a stop of it (a stop and a half for rendered photos).
                    var guess = 1.0
                    if let before = photos[nb].light, let this = photos[i].light, before > 0, this > 0 { guess = before / this }
                    func frame(_ k: Int, _ picture: Decoded, _ h: Homography) -> HDR.Frame {
                        HDR.Frame(picture: picture, unit: photos[k].unit, nearWhite: photos[k].nearWhite, clipSpace: photos[k].clipSpace,
                                  scale: 1, gain: 0, read: 0, fromRef: h.betweenCentres)
                    }
                    let measured = HDR.measuredRatio(frame(nb, neighbour.picture, .identity), frame(i, proxy.picture, a.h),
                                                     w: neighbour.picture.w, h: neighbour.picture.h)
                    var exposure = guess
                    if let m = measured, abs(log2(m) - log2(guess)) < (photos[i].linear && photos[nb].linear ? 0.5 : 1.5) { exposure = m }
                    scales[i] = scales[nb] * exposure
                    // What changes between frames of a stack is focus: the alignment must be trustworthy (Brown and
                    // Lowe's test), the scale no more than focus breathing, and the coarse picture (what defocus
                    // leaves alone) the same. Otherwise the subject moved, and no stack can be made of it.
                    let scale = a.h.scale
                    let moved = Focus.coarseDifference(neighbour.grey, proxy.grey, a.h, offset: Float(log2(exposure)))
                    var note = String(format: "%@ → %@: %d of %d matches agree (rms %.2f px%@), scale %.4f, coarse difference %.3f stops",
                                      photos[nb].name, photos[i].name, a.inliers, a.matches, a.rms,
                                      reduced > 1 ? ", on pictures \(reduced) times smaller" : "", scale, moved)
                    if abs(log2(exposure)) >= 0.005 { note += String(format: ", exposed %+.2f EV from it", -log2(exposure)) }
                    var reason: String?
                    if !Align.trusted(a) {
                        reason = "too few matches agree"
                    } else if !(0.9...1.1).contains(scale) {
                        reason = "the scale changes more than focusing can"
                    } else if moved > Focus.moved {
                        reason = "the scene itself changed, not only its focus"
                    }
                    if let reason {
                        guard force else { throw MergeFailure.notOneStack(first: photos[nb].name, second: photos[i].name, reason: reason) }
                        note += "; stacked all the same (\(reason))"
                    }
                    notes.append(note)
                    fromRef[i] = a.h * fromRef[nb]
                    (neighbour, neighbourPyramid) = (proxy, pyramid)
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
        let (rw, rh) = try photos[reference].size(edges[reference])
        let toReference = Double(rw) / Double(referenceProxyWidth)
        /// Reference pixel → frame `i`'s pixel at the sizes read.
        func carried(_ i: Int, _ picture: Decoded) -> Homography {
            fromRef[i].carried(from: toReference, to: Double(picture.w) / Double(proxyWidth[i]))
        }

        // The first pass: each frame's focus measure, into the depth map.
        let step = max(max(rw, rh) / 3000, 1)
        var depth: [Float] = []
        var crop = (x0: 0, y0: 0, x1: 0, y1: 0)
        do {
            var focus = Focus(w: rw, h: rh)
            for i in 0..<n {
                progress("Finding what is sharp", Double(i) / Double(n))
                let picture = try photos[i].decoded(longEdge: edges[i])
                var (lum, alpha) = logLuminance(picture, unit: photos[i].unit, fromRef: carried(i, picture), ow: rw, oh: rh)
                focus.add(i, measure: Focus.measure(logLuminance: &lum, w: rw, h: rh, step: step), alpha: alpha)
            }
            depth = focus.depth(levels: levels)
            // What every frame saw, in whole blocks of 8 (the server's); all of it when every frame saw all of it
            // (in blocks, a view not a multiple of 8 wide would lose its last columns for nothing).
            crop = focus.covered.contains(false) ? Focus.largestRectangle(focus.covered, w: rw, h: rh, block: 8) : (0, 0, rw, rh)
        }
        let (w, h) = (crop.x1 - crop.x0, crop.y1 - crop.y0)
        guard w > 0, h > 0 else {
            throw MergeFailure.notOneStack(first: photos[0].name, second: photos[n - 1].name, reason: "the photos share no part of the view")
        }

        // The second pass: each frame blended by its share of the depth map, on a canvas padded to the bands' step.
        let unit = 1 << levels
        let (pw, ph) = ((rw + unit - 1) / unit * unit, (rh + unit - 1) / unit * unit)
        var bands = Bands(w: pw, h: ph, levels: levels, wrap: false)
        for i in 0..<n {
            progress("Blending", Double(i) / Double(n))
            var (val, alpha) = try warped(photos[i], longEdge: edges[i], times: Float(scales[i]), ow: rw, oh: rh, pw: pw, ph: ph) { carried(i, $0) }
            Blend.fill(&val, alpha: alpha, levels: levels, wrap: false)
            // The frame's share: 1 at its own index of the depth map, falling to 0 one frame away; where it has data.
            let frame = Float(i)
            depth.withUnsafeBufferPointer { depth in
                alpha.data.withUnsafeMutableBufferPointer { a in
                    DispatchQueue.concurrentPerform(iterations: rh) { y in
                        for x in 0..<rw { a[y * pw + x] *= max(1 - abs(depth[y * rw + x] - frame), 0) }
                    }
                }
            }
            bands.add(x0: 0, y0: 0, filled: &val, mask: alpha, wrap: false)
        }
        depth = []
        let image = bands.finish()

        // The reference's white at the file's white, 1.0, unless the stack holds more (`Bracket.headroom`).
        // BaselineExposure brings the reference's white back to where its own decode has it.
        var peak: Float = 0
        image.data.withUnsafeBufferPointer { p in
            for y in crop.y0..<crop.y1 {
                for i in ((y * pw + crop.x0) * 3)..<((y * pw + crop.x1) * 3) where p[i].isFinite && p[i] > peak { peak = p[i] }
            }
        }
        let white = max(photos[reference].white, 1e-6)
        let headroom = Bracket.headroom(peak: peak, white: white)
        let baseline = log2(white * headroom)
        notes.append(w == rw && h == rh ? "every photo saw the whole view" : "cropped to what every photo saw: \(w) × \(h) of \(rw) × \(rh)")
        notes.append("\(w) × \(h)")
        let writer = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: baseline, orientation: 1,
                                         make: make, model: model, dateTime: dateTime, notes: notes.joined(separator: "; "))
        var row = [Float](repeating: 0, count: w * 3)
        let k = 1 / headroom
        for y in 0..<h {
            if y % 64 == 0 { progress("Writing", Double(y) / Double(h)) }
            let from = ((crop.y0 + y) * pw + crop.x0) * 3
            try row.withUnsafeMutableBufferPointer { out in
                image.data.withUnsafeBufferPointer { p in
                    for i in 0..<(w * 3) { out[i] = max(0, min(1, p[from + i] * k)) }
                }
                try writer.append(UnsafeBufferPointer(out), rows: 1)
            }
        }
        try writer.finish()
        progress("Writing", 1)
        return Stacked(width: w, height: h, fullWidth: rw, fullHeight: rh, crop: (crop.x0, crop.y0), reference: reference,
                       scales: scales, baselineExposure: baseline, notes: notes)
    }

    /// The point, if it is in a frame of `w × h` (0 its first pixel's centre): one a hair beyond its last pixel is
    /// that pixel.
    @inline(__always)
    static func inside(_ p: (x: Double, y: Double), _ w: Int, _ h: Int) -> (x: Double, y: Double)? {
        let e = Homography.edge
        guard p.x >= -e, p.y >= -e, p.x <= Double(w - 1) + e, p.y <= Double(h - 1) + e else { return nil }
        return (min(max(p.x, 0), Double(w - 1)), min(max(p.y, 0), Double(h - 1)))
    }

    /// A frame's log₂ luminance in the reference's geometry (the mean of its three channels, its white at 1,
    /// floored at 1e-4 as `Focus.measure` floors it), and where it has data: what the first pass needs of a frame,
    /// without its three channels warped.
    static func logLuminance(_ picture: Decoded, unit: Float, fromRef: Homography, ow: Int, oh: Int) -> (lum: [Float], alpha: Plane) {
        let (w, h) = (picture.w, picture.h)
        let nothing = log2(Float(1e-4))
        var lum = [Float](repeating: nothing, count: ow * oh)
        var alpha = Plane(w: ow, h: oh, c: 1)
        guard w >= 2, h >= 2 else { return (lum, alpha) }
        picture.rgb.withUnsafeBufferPointer { s in
            Half.values.withUnsafeBufferPointer { t in
                lum.withUnsafeMutableBufferPointer { lum in
                    alpha.data.withUnsafeMutableBufferPointer { a in
                        DispatchQueue.concurrentPerform(iterations: oh) { y in
                            for x in 0..<ow {
                                guard let p = inside(fromRef.apply(Double(x), Double(y)), w, h) else { continue }
                                let (x0, y0) = (min(Int(p.x), w - 2), min(Int(p.y), h - 2))
                                let (fx, fy) = (Float(p.x - Double(x0)), Float(p.y - Double(y0)))
                                let i = (y0 * w + x0) * 3, j = i + w * 3
                                // The four pixels around, each the sum of its three channels.
                                let a00: Float = t[Int(s[i])] + t[Int(s[i + 1])] + t[Int(s[i + 2])]
                                let a10: Float = t[Int(s[i + 3])] + t[Int(s[i + 4])] + t[Int(s[i + 5])]
                                let a01: Float = t[Int(s[j])] + t[Int(s[j + 1])] + t[Int(s[j + 2])]
                                let a11: Float = t[Int(s[j + 3])] + t[Int(s[j + 4])] + t[Int(s[j + 5])]
                                let top: Float = a00 * (1 - fx) + a10 * fx
                                let bottom: Float = a01 * (1 - fx) + a11 * fx
                                let v = (top * (1 - fy) + bottom * fy) * (unit / 3)
                                lum[y * ow + x] = log2(v > 1e-4 ? v : 1e-4)
                                a[y * ow + x] = 1
                            }
                        }
                    }
                }
            }
        }
        return (lum, alpha)
    }

    /// A photo read and resampled into the reference's geometry (`ow × oh`), on the blend's canvas (`pw × ph`,
    /// nothing in the padding): three channels, each value times the photo's unit and `times`, and where it has
    /// data. The photo as decoded is let go before this returns.
    static func warped(_ photo: Photo, longEdge: Int, times: Float, ow: Int, oh: Int, pw: Int, ph: Int,
                       fromRef: (Decoded) -> Homography) throws -> (val: Plane, alpha: Plane) {
        let picture = try photo.decoded(longEdge: longEdge)
        let h = fromRef(picture)
        let (w, hh) = (picture.w, picture.h)
        var val = Plane(w: pw, h: ph, c: 3)
        var alpha = Plane(w: pw, h: ph, c: 1)
        guard w >= 2, hh >= 2 else { return (val, alpha) }
        let k = photo.unit * times
        picture.rgb.withUnsafeBufferPointer { s in
            Half.values.withUnsafeBufferPointer { t in
                val.data.withUnsafeMutableBufferPointer { v in
                    alpha.data.withUnsafeMutableBufferPointer { a in
                        DispatchQueue.concurrentPerform(iterations: oh) { y in
                            for x in 0..<ow {
                                guard let p = inside(h.apply(Double(x), Double(y)), w, hh) else { continue }
                                let (x0, y0) = (min(Int(p.x), w - 2), min(Int(p.y), hh - 2))
                                let (fx, fy) = (Float(p.x - Double(x0)), Float(p.y - Double(y0)))
                                let i = (y0 * w + x0) * 3, j = i + w * 3
                                var finite = true
                                for c in 0..<3 {
                                    let top: Float = t[Int(s[i + c])] * (1 - fx) + t[Int(s[i + 3 + c])] * fx
                                    let bottom: Float = t[Int(s[j + c])] * (1 - fx) + t[Int(s[j + 3 + c])] * fx
                                    let value = (top * (1 - fy) + bottom * fy) * k
                                    finite = finite && value.isFinite
                                    v[(y * pw + x) * 3 + c] = value
                                }
                                if finite {
                                    a[y * pw + x] = 1
                                } else {
                                    // A value that is no number is no data: the other frames', or what is around.
                                    (v[(y * pw + x) * 3], v[(y * pw + x) * 3 + 1], v[(y * pw + x) * 3 + 2]) = (0, 0, 0)
                                }
                            }
                        }
                    }
                }
            }
        }
        return (val, alpha)
    }
}
