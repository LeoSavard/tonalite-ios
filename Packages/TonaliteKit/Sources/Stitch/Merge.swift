// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama's folder, or a shot of three cameras, into one linear DNG beside its frames (docs/PANORAMA.md): the
// frames read and developed, aligned, their exposures brought together, and rendered. Plain Swift, tested on Linux.

import Foundation
import Still

public enum Merge {
    /// The exposure Tonalité's editor shows a camera's mosaic DNG at, whatever the file's own BaselineExposure (the
    /// editor's stand-in, `ImageDecoder.standInBaselineEV`, as LibRaw on the server). A merge of the camera's frames
    /// is written to open as bright as its middle frame does in the editor (the owner's choice, 2026-12-13).
    public static let editorExposure: Float = 1.15

    public struct Outcome: Sendable {
        public var url: URL
        public var result: Stitcher.Result
        /// What the merge did, for the notes and the log.
        public var notes: [String]

        /// For a merge made elsewhere (PhotoMerge's HDR merge and focus stack).
        public init(url: URL, result: Stitcher.Result, notes: [String]) {
            (self.url, self.result, self.notes) = (url, result, notes)
        }
    }

    /// The panorama in `folder` (Panorama.swift) into `merged_<the folder>.dng` beside its frames (`Shot.mergedName`).
    /// A direction whose burst was kept and not merged yet is merged here (Still's BurstMerge). `adjust`: the frames,
    /// their lens and what the camera's own move left, fitted together (`Adjust`). `budget`: the pixels of developed
    /// frames kept in memory; a panorama of more keeps them in files mapped into memory, which the system can put
    /// away and bring back. `ingest`: the develop to use (the app's, on the GPU); nil, the engine's own.
    public static func panorama(_ folder: URL, smoothTones: Bool = true, cutSeams: Bool = true, adjust: Bool = true,
                                maxPixels: Int = 150_000_000, budget: Int = 120_000_000, ingest: Picture.Ingester? = nil,
                                progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        let pano = try Panorama.read(folder)
        guard pano.frames.count >= 2 else { throw MosaicDNG.Failure.shape("a panorama needs two frames") }
        progress("Developing", 0)
        let mapped = pano.frames.reduce(0) { $0 + $1.width * $1.height } > budget
        var reference: Float?
        var frames: [Frame] = []
        var bursts = 0, burstFrames = 0, light = 0.0
        for (k, f) in pano.frames.enumerated() {
            progress("Developing", Double(k) / Double(pano.frames.count))
            // One frame's mosaic at a time: read (or merged from its burst), developed, let go.
            var dng: MosaicDNG
            let kept = (f.burst ?? []).compactMap(\.file)
            if f.merged == nil, kept.count >= 2 {
                let merged = try BurstMerge.merge(try kept.map { try MosaicDNG.read(folder.appendingPathComponent($0)) })
                dng = merged.dng
                (bursts, burstFrames, light) = (bursts + 1, burstFrames + kept.count, light + merged.result.effective)
            } else {
                dng = try MosaicDNG.read(folder.appendingPathComponent(f.file))
                if let m = f.merged { (bursts, burstFrames, light) = (bursts + 1, burstFrames + m.frames, light + m.effective) }
            }
            let first = reference ?? dng.baselineExposure
            reference = first
            let camera = f.camera ?? Intrinsics(fieldOfView: 70, width: dng.width, height: dng.height)
            let picture = Picture.develop(dng, scale: pow(2, dng.baselineExposure - first), mapped: mapped, ingest: ingest)
            frames.append(Frame(name: f.file, lens: pano.lens, picture: picture, rotation: f.rotation, camera: camera))
        }
        var notes = ["panorama of \(pano.frames.count) frames, \(pano.lens)" + (pano.exposureHeld ? ", exposure held" : "")]
        if bursts > 0 {
            notes.append(String(format: "%d directions merged from %d of the sensor's frames, %.1f frames' light each on average",
                                bursts, burstFrames, light / Double(bursts)))
        }
        if mapped { notes.append("frames kept in files mapped into memory") }
        // The search about where the motion said is half a degree wide, no more: the phone's motion is right between
        // neighbours to a small part of that, and a wider search has more places to be wrong in than right (a plain
        // wall, the arcs of a round thing: the owner's own captures had frames turned 4° to 9° to a better score
        // and a broken picture). What the motion leaves, the matches find, which look much farther on their own
        // (`Match.pair`) and are weighed by how surely each is known.
        return try finish(frames, reference: editorExposure, plan: { frames in
            let (projection, middle) = panoramaShape(frames)
            var plan = Plan.covering(frames, projection: projection, middle: middle, focal: frames[0].camera.focal, maxPixels: maxPixels)
            plan.orientation = 1
            return plan
        }, root: nil, range: panoramaRange, url: folder.appendingPathComponent(Shot.mergedName(in: folder)),
           date: pano.taken, notes: notes, progress: progress, smoothTones: smoothTones, seamCells: cutSeams ? 2_000_000 : nil,
           adjust: adjust ? Adjust.Options() : nil, motion: pano.frames.map(\.rotation), mapped: mapped)
    }

    /// Photos taken beforehand, in their order, into one DNG at `url`: placed against each other without any motion
    /// (`Align.chain`), then refined, matched and merged as a panorama's frames. Each frame's `rotation` is ignored;
    /// its `lens` groups frames whose corners darken alike (the same camera and focal length).
    /// `orientation` is the result's (TIFF's, 1 upright); `smoothTones` adds the tone smoothing pass
    /// (`Photometric.smoothed`); `cutSeams` takes each place from one photo, the seams cut where they agree
    /// (`Seams`), on a grid of at most `seamCells` cells.
    public static func photos(_ frames: [Frame], to url: URL, date: Date, notes: [String] = [], make: String? = nil,
                              model: String = "Tonalite merge", orientation: UInt16 = 1, smoothTones: Bool = true,
                              cutSeams: Bool = true, seamCells: Int = 2_000_000, maxPixels: Int = 150_000_000,
                              adjust: Bool = true,
                              progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        guard frames.count >= 2 else { throw MosaicDNG.Failure.shape("a panorama needs two photos") }
        var frames = frames
        progress("Placing", 0)
        let placing = Align.chain(&frames) { progress("Placing", $0) }
        let lost = placing.kept.enumerated().filter(\.element).map { frames[$0.offset].name }
        var lines = notes + ["\(frames.count) photos placed by their pictures alone"]
        if !lost.isEmpty { lines.append("found nowhere, put beside the one before: " + lost.joined(separator: ", ")) }
        let focal = frames.map(\.camera.focal).sorted()[frames.count / 2]
        return try finish(frames, reference: 0, plan: { frames in
            let (projection, middle) = panoramaShape(frames)
            var plan = Plan.covering(frames, projection: projection, middle: middle, focal: focal, maxPixels: maxPixels)
            plan.orientation = orientation
            return plan
        }, root: nil, range: 2 * .pi / 180, url: url, date: ISO8601DateFormatter().string(from: date), notes: lines,
           progress: progress, said: "placed", make: make, model: model, smoothTones: smoothTones,
           seamCells: cutSeams ? seamCells : nil, adjust: adjust ? Adjust.Options.photos : nil)
    }

    /// The shot of several cameras in `folder` (Shot.swift) into `<its name>-merged.dng`: the main camera's frame in
    /// the middle, the others placed by their calibration against it, at the resolution of `resolution`'s lens.
    public static func shot(_ folder: URL, resolution: String = "main", maxPixels: Int = 150_000_000, adjust: Bool = true,
                            ingest: Picture.Ingester? = nil,
                            progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        let shot = try Shot.read(folder)
        guard shot.cameras.count >= 2 else { throw MosaicDNG.Failure.shape("a merge needs frames of two cameras") }
        guard let main = shot.cameras.firstIndex(where: { $0.name == "main" }) else { throw MosaicDNG.Failure.shape("no main camera's frame") }
        progress("Developing", 0)
        var dngs: [MosaicDNG] = []
        for c in shot.cameras { dngs.append(try MosaicDNG.read(folder.appendingPathComponent(c.file))) }
        let reference = dngs[main].baselineExposure
        var frames: [Frame] = []
        for (k, (c, dng)) in zip(shot.cameras, dngs).enumerated() {
            progress("Developing", Double(k) / Double(dngs.count))
            let camera = Intrinsics(matrix: c.intrinsics) ?? c.focalLength35.map { f35 in
                let halfDiagonal = (Double(dng.width * dng.width + dng.height * dng.height)).squareRoot() / 2
                return Intrinsics(focal: halfDiagonal * f35 / 21.635, cx: Double(dng.width) / 2, cy: Double(dng.height) / 2)
            } ?? Intrinsics(fieldOfView: 70, width: dng.width, height: dng.height)
            // Each camera against the main one: the rotation of `fromMain` (3 × 4, rotation then translation).
            var rotation = Rotation.identity
            if let m = c.fromMain, m.count == 12, let r = Rotation.nearest([m[0], m[1], m[2], m[4], m[5], m[6], m[8], m[9], m[10]]) {
                rotation = r
            }
            let picture = Picture.develop(dng, scale: pow(2, dng.baselineExposure - reference), ingest: ingest)
            frames.append(Frame(name: c.file, lens: c.name, picture: picture, rotation: rotation, camera: camera))
        }
        // A finer lens counts more where it overlaps.
        let coarsest = frames.map(\.camera.focal).min() ?? 1
        for i in frames.indices { frames[i].priority = Float(pow(frames[i].camera.focal / coarsest, 2)) }
        let focal = frames.first { $0.lens == resolution }?.camera.focal ?? frames[main].camera.focal
        let orientation = dngs[main].orientation
        let base = (shot.cameras[main].file as NSString).deletingPathExtension.replacingOccurrences(of: "-main", with: "")
        return try finish(frames, reference: editorExposure, plan: { frames in
            var plan = Plan.covering(frames, projection: .flat, middle: frames[main].rotation, focal: focal, maxPixels: maxPixels)
            plan.orientation = orientation
            return plan
        }, root: main, range: 2 * .pi / 180, url: folder.appendingPathComponent(base + "-merged.dng"),
           date: shot.taken, notes: ["merge of " + shot.cameras.map(\.name).joined(separator: ", ") + " at the \(resolution) lens's resolution"],
           progress: progress, adjust: adjust ? Adjust.Options() : nil)
    }

    /// How far from where the phone's motion said a panorama's frame is searched for, radians.
    static let panoramaRange = 0.5 * Double.pi / 180
    /// The pitch past which a panorama's view counts as steep, radians (`panoramaShape`).
    static let steep = 60 * Double.pi / 180

    /// The projection for a panorama, and its middle: flat if every frame is within 55° of the middle, else a
    /// cylinder if within 60° up and down, else a sphere. The middle's rows level: the horizon stays level; but a
    /// flat picture of a steep view (over 60° down or up) has the frames' own rows.
    static func panoramaShape(_ frames: [Frame]) -> (Projection, Rotation) {
        // The middle: the frames' mean direction, by their forward vectors.
        var f = (0.0, 0.0, 0.0)
        for v in frames { let d = v.forward; f = (f.0 + d.0, f.1 + d.1, f.2 + d.2) }
        let yaw = atan2(f.1, f.0)
        let n = (f.0 * f.0 + f.1 * f.1 + f.2 * f.2).squareRoot()
        let pitch = asin(max(-1, min(1, f.2 / max(n, 1e-9))))
        var flat = Rotation.camera(yaw: yaw, pitch: pitch)
        let level = Rotation.camera(yaw: yaw, pitch: 0)
        // A view steeply down or up has no heading to speak of: at the pole the mean direction's yaw turns with the
        // slightest lean, and the picture with it, at any angle to the frames (the owner's captures straight down
        // came out a quarter and more unseen, the frames askew in them). There the picture's rows are the frames'
        // own, by the quarter turn nearest the level picture.
        if abs(pitch) > steep, n > 1e-9 {
            let z = (f.0 / n, f.1 / n, f.2 / n)
            var r = (0.0, 0.0, 0.0)
            for v in frames { let m = v.rotation.m; r = (r.0 + m[0], r.1 + m[1], r.2 + m[2]) }
            let along = r.0 * z.0 + r.1 * z.1 + r.2 * z.2
            r = (r.0 - along * z.0, r.1 - along * z.1, r.2 - along * z.2)
            let length = (r.0 * r.0 + r.1 * r.1 + r.2 * r.2).squareRoot()
            // Frames held every which way have no rows in common: the level picture stays.
            if length > 0.5 * Double(frames.count) {
                let x = (r.0 / length, r.1 / length, r.2 / length)
                let y = (z.1 * x.2 - z.2 * x.1, z.2 * x.0 - z.0 * x.2, z.0 * x.1 - z.1 * x.0)
                let heading = flat
                var best = -Double.infinity
                for quarter in 0..<4 {
                    let (c, s) = ([1.0, 0, -1, 0][quarter], [0.0, 1, 0, -1][quarter])
                    let own = Rotation([c * x.0 + s * y.0, c * x.1 + s * y.1, c * x.2 + s * y.2,
                                        c * y.0 - s * x.0, c * y.1 - s * x.1, c * y.2 - s * x.2, z.0, z.1, z.2])
                    let agrees = (0..<6).reduce(0.0) { $0 + own.m[$1] * heading.m[$1] }
                    if agrees > best { (best, flat) = (agrees, own) }
                }
            }
        }
        let corners = frames.flatMap { v in
            [(0.0, 0.0), (Double(v.picture.width), 0), (0, Double(v.picture.height)), (Double(v.picture.width), Double(v.picture.height))]
                .map { v.direction($0.0, $0.1) }
        }
        // Flat if every corner is within 55° of the middle, across and up, seen from the middle itself (a view
        // straight down or up as well as one at the horizon).
        let limit = 55 * Double.pi / 180
        let flatFits = corners.allSatisfy { c in
            let d = flat.apply(c)
            return d.2 > 0 && abs(atan2(d.0, d.2)) < limit && abs(atan2(d.1, d.2)) < limit
        }
        if flatFits { return (.flat, flat) }
        // Wider: a cylinder around the vertical while every corner is within 60° of level, else a sphere.
        var up = 0.0
        for c in corners {
            let d = level.apply(c)
            up = max(up, abs(asin(max(-1, min(1, d.1 / max(1e-9, (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()))))))
        }
        return (up < 60 * .pi / 180 ? .cylinder : .sphere, level)
    }

    static func finish(_ frames: [Frame], reference: Float, plan makePlan: ([Frame]) -> Plan, root: Int?, range: Double,
                       url: URL, date: String, notes: [String], progress: @escaping (String, Double) -> Void,
                       said: String = "where the motion said", make: String? = "Apple", model: String = "iPhone",
                       smoothTones: Bool = false, seamCells: Int? = nil, adjust: Adjust.Options? = nil,
                       motion: [Rotation]? = nil, mapped: Bool = false) throws -> Outcome {
        var frames = frames
        progress("Aligning", 0)
        let report = Align.refine(&frames, root: root, range: range)
        var adjusted: Adjust.Report?
        if let adjust {
            progress("Adjusting", 0)
            adjusted = Adjust.run(&frames, root: report.root, said: motion, options: adjust) { progress("Adjusting", $0) }
        }
        progress("Matching exposures", 0)
        var photometric = Photometric.fit(frames, reference: report.root)
        if smoothTones {
            progress("Smoothing tones", 0)
            photometric = photometric.smoothed(frames)
        }
        let plan = makePlan(frames)
        var seams: Seams?
        if let seamCells {
            progress("Cutting seams", 0)
            seams = Seams.cut(frames, plan: plan, photometric: photometric, cells: seamCells) { progress("Cutting seams", $0) }
        }
        progress("Merging", 0)
        var lines = notes
        lines.append(String(format: "aligned from %@: %@", frames[report.root].name,
                            report.turned.enumerated().filter { $0.offset != report.root }
                                .map { report.kept[$0.offset] ? String(format: "kept %@ (%.2f)", said, report.score[$0.offset])
                                    : String(format: "turned %.2f° (%.2f)", $0.element, report.score[$0.offset]) }.joined(separator: ", ")))
        if let adjusted { lines.append(adjusted.notes) }
        lines.append(String(format: "exposures: gains %@ stops; fall-off %@; %d samples, residual %.3f",
                            photometric.gains.map { String(format: "%+.2f", $0 / log(2)) }.joined(separator: ", "),
                            photometric.falloff.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f, %.2f", $0.key, $0.value.0, $0.value.1) }.joined(separator: "; "),
                            photometric.samples, photometric.residual))
        if !photometric.tone.isEmpty {
            let most = photometric.tone.flatMap { $0 }.map { abs($0) }.max() ?? 0
            lines.append(String(format: "tones smoothed, at most %.2f stops", Double(most) / log(2)))
        }
        if let seams { lines.append(seams.notes) }
        let formatter = ISO8601DateFormatter()
        let exifDate = formatter.date(from: date).map { Shot.exifDate($0, timeZone: .current) }
        // A merge written smaller than its frames (more pixels than `maxPixels` holds) is drawn from the frames made
        // that much smaller first, each pixel the mean of those it covers: drawn from the large ones, fine texture
        // would alias.
        frames = frames.map { $0.reduced(by: Int($0.camera.focal / plan.focal), mapped: mapped) }
        let result = try Stitcher.render(frames, plan: plan, photometric: photometric, baselineExposure: reference, to: url,
                                         make: make, model: model, dateTime: exifDate, notes: lines.joined(separator: "; "),
                                         seams: seams) { progress("Merging", $0) }
        lines.append(String(format: "%d × %d, %@, %.1f %% unseen", result.width, result.height, result.projection.rawValue, result.empty * 100))
        return Outcome(url: url, result: result, notes: lines)
    }
}
