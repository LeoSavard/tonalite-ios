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
    /// the merge is upright and opens as bright as it. `white`: what the editor's decode makes of the reference's white; nil,
    /// what it does of the phone's own frames, the gain each states (`DNGFile.ownExposure`), which its preview had.
    /// A series taken with depth gives the merge a map: the LiDAR's and the hand's shake joined (DepthFusion.swift).
    /// `ingest`: the demosaic to use (the app's, on the GPU). `make`, `model` and `dateTime` are the DNG's. Throws
    /// `MosaicDNG.Failure` for a frame that is not one of the phone's own mosaics, before anything is written.
    public static func series(_ folder: URL, to url: URL, white: Float? = nil, budget: Int = 120_000_000,
                              make: String? = "Apple", model: String = "iPhone", dateTime: String? = nil,
                              progress: (String, Double) -> Void = { _, _ in }, ingest: Photo.Ingester? = nil) throws -> Merged {
        let shot = try Shot.read(folder)
        guard let kind = shot.series, let frames = shot.frames else { throw MosaicDNG.Failure.shape("neither a bracket nor a burst") }
        guard frames.count >= 2 else { throw MosaicDNG.Failure.shape("a \(kind.rawValue) needs two frames") }
        var photos: [Photo] = [], gains: [Float] = [], first: MosaicDNG?
        for f in frames {
            let file = folder.appendingPathComponent(f.file), dng = try MosaicDNG.read(file)
            let like = first ?? dng
            guard dng.width == like.width, dng.height == like.height, dng.pattern == like.pattern, dng.pattern.count == 4,
                  dng.asShotNeutral.allSatisfy({ abs($0 - 1) < 1e-3 }) else { throw MosaicDNG.Failure.shape("\(f.file) is not a frame like the first") }
            if first == nil { first = dng }
            gains.append(Steady.exp2(dng.baselineExposure))
            let (seconds, iso) = (f.exposureSeconds ?? dng.exif.exposureSeconds, f.iso ?? dng.exif.iso)
            var light: Double?
            if let seconds, let iso, seconds > 0, iso > 0 { light = Photo.light(seconds: seconds, iso: iso, baselineExposure: Double(dng.baselineExposure)) }
            photos.append(Photo(name: f.file, light: light, iso: iso ?? 100, ingest: ingest) { try MosaicDNG.read(file) })
        }
        let like = first!
        let raw = RawMosaic(width: like.width, height: like.height, data: [], black: [0, 0, 0, 0], white: like.white,
                            pattern: RawMosaic.bayerPattern(like.pattern), period: 2)
        let phase = try? Ingest.phase(width: raw.width, height: raw.height, pattern: raw.pattern, period: 2)
        let finish = Finish(name: kind == .bracket ? "HDR" : "Burst", toRec2020: MosaicDNG.multiply(MosaicDNG.inverse(LinearDNGWriter.rec2020ToXYZ), like.cameraToXYZ),
                            orientation: like.orientation, white: { white ?? gains[$0] }, shown: phase.map { ($0.x, $0.y, $0.width, $0.height) }, depth: shot.depth.map { d in { depth(d, in: folder, frames, reference: $0, progress: $1) } })
        return try merge(photos, to: url, budget: budget, finish: finish, make: make, model: model, dateTime: dateTime, progress: progress)
    }

    /// The series' depth for its merge, of `reference`'s view, upright: the LiDAR's map in the file `d` names, and what the
    /// frames say of it. Without what places the lens, the LiDAR's as it is.
    private static func depth(_ d: Shot.Depth, in folder: URL, _ frames: [Shot.Camera], reference: Int,
                              progress: (String, Double) -> Void) -> (map: DepthMap, note: String)? {
        guard let file = try? Data(contentsOf: folder.appendingPathComponent(d.file), options: .mappedIfSafe),
              let stored = DNGDepth(file, asStored: true), let first = try? MosaicDNG.read(folder.appendingPathComponent(d.file)) else { return nil }
        // The map is of the first frame's view. The reference, where it is another, is a tenth of a second on at most, and
        // what is written begins a sensel or two in: both well under one of the LiDAR's own samples, 13 pixels wide.
        var map = DepthMap(width: stored.width, height: stored.height, metres: stored.metres), note = "depth from the LiDAR"
        if let k = frames[reference].intrinsics, k.count == 9, let l = d.intrinsics, l.count == 9, let rw = d.referenceWidth, let rh = d.referenceHeight,
           rw > 0, rh > 0, k[0] > 0, l[0] > 0 {
            let (w, h) = (Double(first.width), Double(first.height))
            func across(_ u: Double) -> Double { ((u - l[2]) / l[0] * k[0] + k[2]) / w }
            func down(_ v: Double) -> Double { ((v - l[5]) / l[4] * k[4] + k[5]) / h }
            let lidar = DepthFusion.Lidar(map: map, cell: k[0] / (l[0] * Double(d.width) / Double(rw)),
                                          seen: (across(0), down(0), across(Double(rw)), down(Double(rh))))
            if let made = try? DepthFusion.fuse(count: frames.count, reference: reference, focal: k[0], cx: k[2], cy: k[5], lidar: lidar,
                                                progress: { progress("Measuring depth", $0) }, frame: { try MosaicDNG.read(folder.appendingPathComponent(frames[$0].file)) }) {
                (map, note) = (made.map, made.note)
            }
        }
        let (w, h, metres) = DNGDepth.upright(map.metres, map.width, map.height, orientation: Int(first.orientation))
        return (DepthMap(width: w, height: h, metres: metres), note)
    }
}
