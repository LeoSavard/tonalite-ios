// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's bracket or burst, from its folder to one DNG (docs/PHOTO-MODE.md, "Brackets and bursts"; docs/MERGES.md,
// "From the sensels"). Plain Swift, tested on Linux.

import Foundation
import RawDecode
import Still

extension Bracket {
    /// Merges the bracket or burst in `folder` (Shot.swift's `series`) into a linear DNG at `url`, from the frames' own
    /// sensels. The reference is the shot's own frame, or the sharpest of those of its exposure that follow it at once;
    /// the merge is upright and opens as bright as it. `white`: what the editor's decode makes of a frame's white.
    /// A series taken with depth gives its map to the merge.
    /// `ingest`: the demosaic to use (the app's, on the GPU). `make`, `model` and `dateTime` are the DNG's. Throws
    /// `MosaicDNG.Failure` for a frame that is not one of the phone's own mosaics, before anything is written.
    public static func series(_ folder: URL, to url: URL, white: Float, budget: Int = 120_000_000,
                              make: String? = "Apple", model: String = "iPhone", dateTime: String? = nil,
                              progress: (String, Double) -> Void = { _, _ in }, ingest: Photo.Ingester? = nil) throws -> Merged {
        let shot = try Shot.read(folder)
        guard let kind = shot.series, let frames = shot.frames else { throw MosaicDNG.Failure.shape("neither a bracket nor a burst") }
        guard frames.count >= 2 else { throw MosaicDNG.Failure.shape("a \(kind.rawValue) needs two frames") }
        var photos: [Photo] = [], first: MosaicDNG?
        for f in frames {
            let file = folder.appendingPathComponent(f.file), dng = try MosaicDNG.read(file)
            let like = first ?? dng
            guard dng.width == like.width, dng.height == like.height, dng.pattern == like.pattern, dng.pattern.count == 4,
                  dng.asShotNeutral.allSatisfy({ abs($0 - 1) < 1e-3 }) else { throw MosaicDNG.Failure.shape("\(f.file) is not a frame like the first") }
            if first == nil { first = dng }
            let (seconds, iso) = (f.exposureSeconds ?? dng.exif.exposureSeconds, f.iso ?? dng.exif.iso)
            var light: Double?
            if let seconds, let iso, seconds > 0, iso > 0 { light = Photo.light(seconds: seconds, iso: iso, baselineExposure: Double(dng.baselineExposure)) }
            photos.append(Photo(name: f.file, light: light, iso: iso ?? 100, ingest: ingest) { try MosaicDNG.read(file) })
        }
        let like = first!
        let raw = RawMosaic(width: like.width, height: like.height, data: [], black: [0, 0, 0, 0], white: like.white,
                            pattern: RawMosaic.bayerPattern(like.pattern), period: 2)
        let phase = try? Ingest.phase(width: raw.width, height: raw.height, pattern: raw.pattern, period: 2)
        // The map is of the first frame's view. The reference, where it is another, is a tenth of a second on at most,
        // and what is written begins a sensel or two in: both well under one of the map's own samples, 13 pixels wide.
        let depth = shot.depth.flatMap { try? Data(contentsOf: folder.appendingPathComponent($0.file), options: .mappedIfSafe) }
            .flatMap { DNGDepth($0) }.map { DepthMap(width: $0.width, height: $0.height, metres: $0.metres) }
        let finish = Finish(name: kind == .bracket ? "HDR" : "Burst", toRec2020: MosaicDNG.multiply(MosaicDNG.inverse(LinearDNGWriter.rec2020ToXYZ), like.cameraToXYZ),
                            orientation: like.orientation, white: white, shown: phase.map { ($0.x, $0.y, $0.width, $0.height) }, depth: depth)
        return try merge(photos, to: url, budget: budget, finish: finish, make: make, model: model, dateTime: dateTime, progress: progress)
    }
}
