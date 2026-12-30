// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// An HDR merge and a focus stack from photos taken beforehand (docs/MERGES.md): any photos the editor opens (RAWs of
// any camera, Apple's ProRAW, HEIC, JPEG), decoded as the editor decodes them (Decode's ImageDecoder: scene-referred,
// linear Rec. 2020, upright), aligned, merged (MultiFrame's Bracket and FocusStack, translated from tonality-editor's
// crates/merge and crates/devtools/src/merge.rs: `hdr`, `merge_bracket`, `stack`) and written as one linear DNG, as
// the panorama's is. Here is what only the phone's decode can say of a photo: its white, where it stops measuring,
// and the exposure its EXIF states.

#if canImport(CoreImage)
import CoreGraphics
import Decode
import Foundation
import ImageIO
import MultiFrame
import Still
import Stitch

extension PhotoMerge {
    /// Merges a bracket (the same view at several exposures, on a tripod or held by hand) into one linear DNG at
    /// `url`, which opens as bright as its reference does in the editor. The reference is the median exposure; the
    /// notes say which, how each photo was aligned and exposed against it, and how many samples were dropped as
    /// ghosts. `budget` is `merge`'s: the result is at most `Bracket.maxPixels(budget:)` (20 million pixels at the
    /// default), the photos read smaller when they are larger.
    public static func hdr(_ sources: [Source], to url: URL, budget: Int = 120_000_000,
                           progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Merge.Outcome {
        let (photos, file) = describe(sources)
        let merged = try Bracket.merge(photos, to: url, budget: budget, make: file.make, model: file.model,
                                       dateTime: photos.isEmpty ? nil : file.dates[reference(photos)], progress: progress)
        return Merge.Outcome(url: url, result: Stitcher.Result(width: merged.width, height: merged.height, projection: .flat,
                                                                baselineExposure: merged.baselineExposure, empty: 0),
                             notes: merged.notes)
    }

    /// A bracket's or a burst's frames in `folder` (Shot.swift's `series`, as photo mode's camera takes them) into
    /// `merged_<the folder>.dng` beside them (`Shot.mergedName`): the HDR merge, then the picture corrected by the
    /// frames' own sensels (`Bracket.series`; docs/MERGES.md, "From the sensels"). The merge is linear RGB, as every
    /// merge here is, and the frames stay beside it. Frames that are not the phone's own mosaics are merged as any
    /// photos are (`hdr`). `ingest`: the demosaic to use (the app's, on the GPU); nil, the processor's.
    ///
    /// The default `budget` keeps the main camera's frame whole (4224 × 3024, 12.8 million pixels, of the 20
    /// million it allows): the merge then holds 36 bytes a pixel, 460 MB, whatever the number of frames, each read
    /// and let go in turn (docs/PHOTO-MODE.md, "Brackets and bursts", has what was measured).
    public static func series(_ folder: URL, budget: Int = 120_000_000,
                              progress: @escaping (String, Double) -> Void = { _, _ in },
                              ingest: Photo.Ingester? = nil) throws -> Merge.Outcome {
        let shot = try Shot.read(folder)
        guard let kind = shot.series, let frames = shot.frames else { throw MosaicDNG.Failure.shape("neither a bracket nor a burst") }
        // Low light's has its own merge (docs/MERGES.md, "Low light"), which cleans one frame alone too.
        guard frames.count >= (kind == .lowLight ? 1 : 2) else { throw MosaicDNG.Failure.shape("a \(kind.rawValue) needs two frames") }
        let sources = frames.map { Source(url: folder.appendingPathComponent($0.file), name: $0.file) }
        let url = folder.appendingPathComponent(Shot.mergedName(in: folder))
        let taken = ImageDecoder.taken(sources[0].url)
        if kind == .lowLight {
            let merged = try LowLight.series(folder, to: url, make: taken.make, model: taken.model ?? "Tonalite merge",
                                             dateTime: taken.date.map { Shot.exifDate($0, timeZone: .current) }, progress: progress)
            return Merge.Outcome(url: url, result: Stitcher.Result(width: merged.width, height: merged.height, projection: .flat,
                                                                    baselineExposure: merged.baselineExposure, empty: 0),
                                 notes: merged.notes)
        }
        do {
            let merged = try Bracket.series(folder, to: url, budget: budget,
                                            make: taken.make, model: taken.model ?? "Tonalite merge",
                                            dateTime: taken.date.map { Shot.exifDate($0, timeZone: .current) }, progress: progress, ingest: ingest)
            return Merge.Outcome(url: url, result: Stitcher.Result(width: merged.width, height: merged.height, projection: .flat,
                                                                    baselineExposure: merged.baselineExposure, empty: 0),
                                 notes: merged.notes)
        } catch is MosaicDNG.Failure {
            return try hdr(sources, to: url, budget: budget, progress: progress)
        }
    }

    /// Joins a focus stack (the same view focused at several distances) into one linear DNG at `url`, sharp
    /// wherever a photo was, cropped to what every photo saw. The photos are taken in the order they were shot
    /// (`ordered`), the middle one the reference; the notes say which, how each neighbour aligned, and the crop.
    /// Photos that don't look like one stack are refused (`MergeFailure.notOneStack`). `budget` is `merge`'s: the
    /// result is at most `FocusStack.maxPixels(budget:)` (15 million pixels at the default).
    public static func focusStack(_ sources: [Source], to url: URL, budget: Int = 120_000_000,
                                  progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Merge.Outcome {
        try focusStack(sources, to: url, force: false, budget: budget, progress: progress)
    }

    /// The same; with `force`, photos that don't look like one stack are stacked all the same (the server's
    /// `--force`), the notes saying why they did not.
    public static func focusStack(_ sources: [Source], to url: URL, force: Bool, budget: Int = 120_000_000,
                                  progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Merge.Outcome {
        let (photos, file) = describe(ordered(sources))
        let stacked = try FocusStack.merge(photos, to: url, force: force, budget: budget, make: file.make, model: file.model,
                                           dateTime: photos.isEmpty ? nil : file.dates[photos.count / 2], progress: progress)
        return Merge.Outcome(url: url, result: Stitcher.Result(width: stacked.width, height: stacked.height, projection: .flat,
                                                                baselineExposure: stacked.baselineExposure, empty: 0),
                             notes: stacked.notes)
    }

    /// Core Image's RAW decode takes a sensel at or above 90 % of the RAW's white for clipped, and rebuilds that
    /// colour from the other two (measured on made-up mosaics and linear DNGs, 2026-12-17: docs/MERGES.md,
    /// "Clipped samples"; `RenderTests`' `eachDecodeStopsMeasuringARawUnderTheMergesNearWhite`). A decoded value is a
    /// measurement only under that: the server's 95 % of it. A RAW the phone unpacks is decoded as the server does
    /// (measured to the ingest's clip level, about 98 %, rebuilt above): 85 % is under that too.
    public static let rawNearWhite: Float = 0.85

    /// The photos as the merges read them, and what the DNG says of its camera and time: the maker and model
    /// where every photo came from the one camera, each photo's time as EXIF writes it.
    static func describe(_ sources: [Source]) -> (photos: [Photo], file: (make: String?, model: String, dates: [String?])) {
        let taken = sources.map { ImageDecoder.taken($0.url) }
        // The aperture counts only where every photo states one: a lens that states none is the same for all.
        let apertures = taken.allSatisfy { ($0.fNumber ?? 0) > 0 }
        var photos: [Photo] = []
        for (source, t) in zip(sources, taken) {
            let url = source.url
            let raw = ImageDecoder.isRAW(url)
            var light: Double?
            if let s = t.exposureSeconds, let iso = t.iso, s > 0, iso > 0 {
                light = Photo.light(seconds: s, iso: iso, fNumber: apertures ? t.fNumber : nil,
                                    baselineExposure: raw ? ImageDecoder.statedBaselineExposure(url) : nil)
            }
            photos.append(Photo(
                name: source.name, light: light,
                white: raw ? Float(pow(2, ImageDecoder.baselineExposure(url))) : 1,
                nearWhite: raw ? rawNearWhite : HDR.nearWhite,
                clipSpace: raw ? nil : clipSpace(url), linear: raw,
                size: { try ImageDecoder.decodedSize(url, maxDimension: $0) },
                read: { longEdge, begin, band in try ImageDecoder.decodeRows(url, maxDimension: longEdge, begin: begin, band: band) }))
        }
        let one = taken.allSatisfy { $0.make == taken[0].make && $0.model == taken[0].model }
        return (photos, (one ? taken.first?.make : nil, one ? (taken.first?.model ?? "Tonalite merge") : "Tonalite merge",
                         taken.map { $0.date.map { Shot.exifDate($0, timeZone: .current) } }))
    }

    /// Which photo a bracket's merge takes for its reference (`Bracket.merge`'s rule: the median of what each let
    /// in), where every photo states its exposure; the middle one otherwise. For the merge's own time.
    static func reference(_ photos: [Photo]) -> Int {
        guard photos.allSatisfy({ ($0.light ?? 0) > 0 }) else { return photos.count / 2 }
        let order = photos.indices.sorted { photos[$0].light! != photos[$1].light! ? photos[$0].light! < photos[$1].light! : $0 < $1 }
        return order[order.count / 2]
    }

    /// Linear Rec. 2020 → the linear RGB of the colour space a rendered photo (HEIC, JPEG, TIFF) is stored in,
    /// row-major: where its channels clipped. A channel at its most in sRGB or Display P3 is under 1 in Rec. 2020
    /// (sRGB's red at 1 is 0.63 there), so saturation is looked for in the photo's own primaries. Nil for a photo
    /// whose space is not of three primaries: the decoded values are then looked at as they are.
    static func clipSpace(_ url: URL) -> [Float]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = image.colorSpace, space.model == .rgb,
              let rec2020 = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020) else { return nil }
        // Each primary at its most, in linear Rec. 2020: the columns of the photo's RGB → Rec. 2020.
        var toRec2020 = [Float](repeating: 0, count: 9)
        for (column, primary) in ([[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1]] as [[CGFloat]]).enumerated() {
            guard let c = CGColor(colorSpace: space, components: primary)?
                .converted(to: rec2020, intent: .relativeColorimetric, options: nil)?.components, c.count >= 3 else { return nil }
            for row in 0..<3 { toRec2020[row * 3 + column] = Float(c[row]) }
        }
        let det = toRec2020[0] * (toRec2020[4] * toRec2020[8] - toRec2020[5] * toRec2020[7])
            - toRec2020[1] * (toRec2020[3] * toRec2020[8] - toRec2020[5] * toRec2020[6])
            + toRec2020[2] * (toRec2020[3] * toRec2020[7] - toRec2020[4] * toRec2020[6])
        guard abs(det) > 1e-6 else { return nil }
        return MosaicDNG.inverse(toRec2020)
    }
}

#endif
