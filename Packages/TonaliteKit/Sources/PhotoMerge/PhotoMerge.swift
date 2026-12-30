// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama from photos taken beforehand (docs/PANORAMA.md, "From photos taken before"): any photos the editor opens
// (RAWs of any camera, Apple's ProRAW, HEIC, JPEG), decoded as the editor decodes them (Decode's ImageDecoder:
// scene-referred, linear Rec. 2020, upright), placed by their pictures alone and merged (Stitch's Merge.photos) into
// one linear DNG. The order: when they were taken, where every photo says; else as chosen.

#if canImport(CoreImage)
import Decode
import Foundation
import ImageIO
import MultiFrame
import Still
import Stitch

public enum PhotoMerge {
    /// A single photo's depth map with its edges put to the picture's (MultiFrame's `PhotoDepth`), for the camera to call as
    /// it writes one.
    public static let refinedDepth: ShotWriter.Refine = { PhotoDepth.refined($0, $1, $2, $3) }

    public struct Source: Sendable, Equatable {
        public var url: URL
        /// What the person knows it by: its file name.
        public var name: String

        public init(url: URL, name: String) { (self.url, self.name) = (url, name) }
    }

    /// Ordered by when each was taken, where every one says (`ImageDecoder.taken`); else as given.
    public static func ordered(_ sources: [Source]) -> [Source] {
        let dates = sources.map { ImageDecoder.taken($0.url).date }
        guard dates.allSatisfy({ $0 != nil }) else { return sources }
        return zip(sources, dates).enumerated()
            .sorted { ($0.element.1!, $0.offset) < ($1.element.1!, $1.offset) }
            .map(\.element.0)
    }

    /// The long side photos are matched at (placed, their exposures fitted, their seams cut): read more than twice
    /// as large, each is also read this small for it.
    public static let matchEdge = 1600

    /// Whether a photo read with `longEdge` on its long side is also read at `matchEdge` to be matched on. Only where
    /// read more than twice as large: the trees' 39 photos at the phone's budget (about 2016 px) read twice crashed
    /// the phone out of memory (2026-12-13, 23:08), and matched on their own levels (made from the picture halved,
    /// 1008 px) all are placed alike.
    public static func readsSmallToMatch(longEdge: Int) -> Bool { longEdge > 2 * matchEdge }

    /// Merges `sources`, in their order, into a DNG at `url`. All together decoded to at most `budget` pixels (each
    /// photo reduced alike): a merge's memory is about six bytes a pixel.
    ///
    /// `ignoreRotation`: each photo as its sensor read it, whatever way the phone said it was held. Pointed up at a
    /// tree or down at the ground, a phone can't tell which way is up, and the way it says can turn between two photos
    /// of one panorama while the phone did not. The result then shows the way most of the photos said.
    /// `smoothTones`: the tone smoothing pass (`Photometric.smoothed`). `cutSeams`: each place from one photo, the
    /// seams cut where the photos agree (Stitch's `Seams`), on a grid of at most `seamCells` cells.
    /// `projection`: what the panorama is drawn on; nil, what its view takes by itself. One that would leave out
    /// most of the view is refused once the photos are placed (`Merge.Unfit`).
    public static func merge(_ sources: [Source], to url: URL, projection: Projection? = nil, ignoreRotation: Bool = false, smoothTones: Bool = true,
                             cutSeams: Bool = true, seamCells: Int = 2_000_000, budget: Int = 120_000_000,
                             progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Merge.Outcome {
        guard sources.count >= 2 else { throw MosaicDNG.Failure.shape("a panorama needs two photos") }
        let read = try read(sources, ignoreRotation: ignoreRotation, budget: budget, progress: progress)
        let (frames, first, cameras, orientations) = (read.frames, read.first, read.cameras, read.orientations)
        var notes = read.notes
        // The camera's maker and model where every photo came from the one camera; else none named.
        let one = cameras.allSatisfy { $0.make == cameras[0].make && $0.model == cameras[0].model }
        // Ignoring each photo's rotation: the result the way most said, the first of them where as many said two.
        var shown: UInt16 = 1
        if ignoreRotation {
            let counts = Dictionary(grouping: orientations, by: { $0 }).mapValues(\.count)
            shown = orientations.first { counts[$0] == counts.values.max() } ?? 1
            let turned = orientations.filter { $0 != orientations[0] }.count
            notes.append("each photo as its sensor read it" + (turned > 0 ? ", \(turned) said to be held otherwise than the first" : ""))
        }
        return try Merge.photos(frames, to: url, date: first ?? Date(), projection: projection, notes: notes, make: one ? cameras[0].make : nil,
                                model: one ? (cameras[0].model ?? "Tonalite merge") : "Tonalite merge", orientation: shown,
                                smoothTones: smoothTones, cutSeams: cutSeams, seamCells: seamCells, progress: progress)
    }

    /// The photos read for a merge: each decoded as the editor decodes it, all together to at most `budget` pixels
    /// (each reduced alike), with its lens from what its file says.
    struct Read {
        var frames: [Frame]
        var notes: [String]
        var first: Date?
        var cameras: [(make: String?, model: String?)]
        var orientations: [UInt16]
    }

    static func read(_ sources: [Source], ignoreRotation: Bool, budget: Int, progress: @escaping (String, Double) -> Void) throws -> Read {
        // Their sizes, for one reduction that fits them all.
        let sizes = sources.map { size($0.url) }
        let total = sizes.reduce(0.0) { $0 + Double($1.0 * $1.1) }
        let reduce = min(1, (Double(budget) / max(total, 1)).squareRoot())
        var frames: [Frame] = []
        var notes: [String] = []
        var first: Date?
        var cameras: [(make: String?, model: String?)] = []
        var orientations: [UInt16] = []
        for (k, (source, size)) in zip(sources, sizes).enumerated() {
            progress("Reading the photos", Double(k) / Double(sources.count))
            let taken = ImageDecoder.taken(source.url)
            if first == nil { first = taken.date }
            cameras.append((taken.make, taken.model))
            let longEdge = max(64, Int((Double(max(size.0, size.1)) * reduce).rounded()))
            var builder: Picture.Builder?
            var width = 0
            try ImageDecoder.decodeRows(source.url, maxDimension: longEdge, begin: { w, h in
                builder = Picture.Builder(width: w, height: h)
                width = w
            }) { y, rows, bytes in
                builder?.add(rows: y, count: rows, rgbaHalf: bytes, bytesPerRow: width * 8)
            }
            guard var picture = builder?.build() else { throw MosaicDNG.Failure.shape("\(source.name) gave no picture") }
            if ignoreRotation {
                // Decoded upright; back to how the sensor read it.
                let o = orientation(source.url)
                orientations.append(o)
                picture = picture.oriented(Picture.inverse(o))
            }
            // The focal length in pixels from 35 mm film's terms (its half diagonal 21.63 mm), else a guess.
            let f35 = taken.focalLength35 ?? 28
            if taken.focalLength35 == nil { notes.append("\(source.name): no 35 mm focal length, 28 mm taken") }
            let halfDiagonal = (Double(picture.width * picture.width + picture.height * picture.height)).squareRoot() / 2
            let camera = Intrinsics(focal: halfDiagonal * f35 / 21.633, cx: Double(picture.width) / 2, cy: Double(picture.height) / 2)
            let lens = ((taken.camera ?? "").isEmpty ? "a camera" : taken.camera!) + String(format: " %.0f mm", f35)
            var frame = Frame(name: source.name, lens: lens, picture: picture, rotation: .identity, camera: camera)
            // Decoded as the editor shows it: no gain of its file's is still to come (`Merge.opens`).
            frame.opens = 0
            // Read far larger than it is matched at: matched on its own smaller decode (`Frame.match(on:)`).
            if readsSmallToMatch(longEdge: longEdge) {
                var small: Picture.Builder?
                var smallWidth = 0
                try ImageDecoder.decodeRows(source.url, maxDimension: matchEdge, begin: { w, h in
                    small = Picture.Builder(width: w, height: h)
                    smallWidth = w
                }) { y, rows, bytes in
                    small?.add(rows: y, count: rows, rgbaHalf: bytes, bytesPerRow: smallWidth * 8)
                }
                if var s = small?.build() {
                    if ignoreRotation { s = s.oriented(Picture.inverse(orientation(source.url))) }
                    frame.match(on: s)
                }
            }
            frames.append(frame)
        }
        notes.insert("from " + sources.map(\.name).joined(separator: ", ")
                     + (reduce < 1 ? String(format: ", read at %.0f %% of their size", reduce * 100) : ""), at: 0)
        return Read(frames: frames, notes: notes, first: first, cameras: cameras, orientations: orientations)
    }

    /// A paper print from close-ups of it (docs/PRINT.md; Stitch's `PrintMerge`): `sources`, photos of parts of one
    /// print taken from close, into a DNG at `url` of the print seen square and flat. `glare`: each photo's own veil
    /// of light thrown back by the paper taken off. Read as a panorama's photos are, to at most `budget` pixels.
    public static func paperPrint(_ sources: [Source], to url: URL, glare: Bool = true, budget: Int = 120_000_000,
                             progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Merge.Outcome {
        guard sources.count >= 2 else { throw MosaicDNG.Failure.shape("a print needs two photos") }
        let read = try read(sources, ignoreRotation: false, budget: budget, progress: progress)
        let one = read.cameras.allSatisfy { $0.make == read.cameras[0].make && $0.model == read.cameras[0].model }
        var options = PrintMerge.Options()
        options.glare = glare
        return try PrintMerge.merge(read.frames, to: url, date: read.first ?? Date(), options: options, notes: read.notes,
                                    make: one ? read.cameras[0].make : nil, model: one ? (read.cameras[0].model ?? "Tonalite merge") : "Tonalite merge",
                                    progress: progress)
    }

    /// A photo's orientation as stored (TIFF's, 1–8), 1 when it says none.
    static func orientation(_ url: URL) -> UInt16 {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (1...8).contains(o) else { return 1 }
        return UInt16(o)
    }

    /// A photo's size as stored, before turning upright; for a RAW, ImageIO's.
    static func size(_ url: URL) -> (Int, Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return (4000, 3000) }
        let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 4000
        let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 3000
        return (w, h)
    }
}
#endif
