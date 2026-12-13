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
import Still
import Stitch

public enum PhotoMerge {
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

    /// Merges `sources`, in their order, into a DNG at `url`. All together decoded to at most `budget` pixels (each
    /// photo reduced alike): a merge's memory is about six bytes a pixel.
    public static func merge(_ sources: [Source], to url: URL, budget: Int = 120_000_000,
                             progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Merge.Outcome {
        guard sources.count >= 2 else { throw MosaicDNG.Failure.shape("a panorama needs two photos") }
        // Their sizes, for one reduction that fits them all.
        let sizes = sources.map { size($0.url) }
        let total = sizes.reduce(0.0) { $0 + Double($1.0 * $1.1) }
        let reduce = min(1, (Double(budget) / max(total, 1)).squareRoot())
        var frames: [Frame] = []
        var notes: [String] = []
        var first: Date?
        var cameras: [(make: String?, model: String?)] = []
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
            guard let picture = builder?.build() else { throw MosaicDNG.Failure.shape("\(source.name) gave no picture") }
            // The focal length in pixels from 35 mm film's terms (its half diagonal 21.63 mm), else a guess.
            let f35 = taken.focalLength35 ?? 28
            if taken.focalLength35 == nil { notes.append("\(source.name): no 35 mm focal length, 28 mm taken") }
            let halfDiagonal = (Double(picture.width * picture.width + picture.height * picture.height)).squareRoot() / 2
            let camera = Intrinsics(focal: halfDiagonal * f35 / 21.633, cx: Double(picture.width) / 2, cy: Double(picture.height) / 2)
            let lens = ((taken.camera ?? "").isEmpty ? "a camera" : taken.camera!) + String(format: " %.0f mm", f35)
            frames.append(Frame(name: source.name, lens: lens, picture: picture, rotation: .identity, camera: camera))
        }
        notes.insert("from " + sources.map(\.name).joined(separator: ", ")
                     + (reduce < 1 ? String(format: ", read at %.0f %% of their size", reduce * 100) : ""), at: 0)
        // The camera's maker and model where every photo came from the one camera; else none named.
        let one = cameras.allSatisfy { $0.make == cameras[0].make && $0.model == cameras[0].model }
        return try Merge.photos(frames, to: url, date: first ?? Date(), notes: notes, make: one ? cameras[0].make : nil,
                                model: one ? (cameras[0].model ?? "Tonalite merge") : "Tonalite merge", progress: progress)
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
