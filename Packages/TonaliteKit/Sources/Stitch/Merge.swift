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

    /// The method's name and number, the last of every merge's notes. Tonalité's server merges a panorama's package
    /// by the same method written again (tonality-editor, crates/merge/src/stitch), and the two are held to each
    /// other by `contract/phone/panorama-merge.json` (docs/PEER.md): a change to what a merge computes is a new
    /// number here, and the server's follows.
    ///
    /// 2 (2026-12-24): the frames' gains are levelled on the middle one of them, not on the frame the others are
    /// placed from; each frame has a colour; the tone smoothing is of red, green and blue each (`Photometric`).
    ///
    /// 3 (2026-12-24): once the seams are cut, the frames are made to meet along them (`Meet`); a frame's warp is a
    /// grid as fine as whoever fitted it made it, 8 × 8 points or 29 × 29.
    ///
    /// 4 (2026-12-24): the fits read the dark places two frames share, each believed by its light, where they read
    /// only what is over a hundredth of white; the tone smoothing gives way to what moved and is held less; the seams
    /// take the noise of a dark place for detail no more (`Sight.weight`, `Tones`, `Seams.Look.light`).
    ///
    /// 5 (2026-12-24): frames exposed each on its own begin from what their exposures gave them (`Frame.exposure`), their
    /// lost light is the reference's white (`Picture.whiten`), and a frame whose light is lost somewhere gives way there
    /// to one that has it (`Seams.Look.blown`); a frame claims detail less near its own end, where its noise is most
    /// (`Seams.claimed`).
    public static let method = "Tonalité stitch 5"

    public struct Outcome: Sendable {
        public var url: URL
        public var result: Stitcher.Result
        /// What the merge did, for the notes and the log.
        public var notes: [String]
        /// What it decided, as numbers; nil for a merge made elsewhere.
        public var solution: Solution?
        /// The photos that share nothing with the others, by name: not in the picture (`photos`).
        public var leftOut: [String] = []

        /// For a merge made elsewhere (PhotoMerge's HDR merge and focus stack).
        public init(url: URL, result: Stitcher.Result, notes: [String]) {
            (self.url, self.result, self.notes) = (url, result, notes)
        }
    }

    /// What a merge decided, as numbers: where each frame looks and through what lens, what its exposure is divided
    /// by, the picture's plan and how much of it the seams gave each frame. What a merge of the same frames made
    /// elsewhere is compared with (the server's, `contract/phone/panorama-merge.json`).
    public struct Solution: Codable, Sendable, Equatable {
        public struct Placed: Codable, Sendable, Equatable {
            public var name: String
            /// World → camera, row-major.
            public var rotation: [Double]
            public var focal: Double
            public var cx: Double
            public var cy: Double
            public var k1: Double
            public var k2: Double
            /// Where the camera stood, if it was found to have moved between frames (`Stand`).
            public var stand: [Double]?
            /// The frame's warp: every point's displacement across, then every point's down, of a square grid
            /// (`Warp`: the adjustment's 8 × 8 points, or the 29 × 29 of a frame moved to meet its neighbours, `Meet`).
            public var warp: [Float]?
            /// The log of what its picture is divided by; what its red, green and blue are each divided by besides;
            /// and its three tone grids', red's, green's then blue's (`Photometric`).
            public var gain: Double
            public var colour: [Double]?
            public var tone: [Float]?
        }

        public struct Cut: Codable, Sendable, Equatable {
            public var cell: Int
            public var width: Int
            public var height: Int
            /// The cells given to each frame.
            public var cells: [Int]
            /// Which cells: the grid's labels as runs (`Seams.runs`).
            public var runs: [Int]?
        }

        public var method: String
        /// The frame the others were placed from.
        public var root: Int
        public var frames: [Placed]
        /// The surface the cameras stood before (round, x, y, z), if they were found to have moved (`Surface`).
        public var surface: [Double]?
        /// Each lens's fall-off: a, b and the farthest r² it was measured at.
        public var falloff: [String: [Double]]
        public var projection: Projection
        /// World → the picture's middle, row-major.
        public var middle: [Double]
        public var planFocal: Double
        public var origin: [Double]
        public var width: Int
        public var height: Int
        public var seams: Cut?
        public var baselineExposure: Float
        /// What the frames' values were divided by to fit under the file's white (`Stitcher.Result.headroom`).
        public var headroom: Float

        init(root: Int, frames: [Frame], photometric: Photometric, plan: Plan, seams: Seams?, result: Stitcher.Result) {
            method = Merge.method
            self.root = root
            self.frames = frames.enumerated().map { i, f in
                Placed(name: f.name, rotation: f.rotation.m, focal: f.camera.focal, cx: f.camera.cx, cy: f.camera.cy,
                       k1: f.distortion.k1, k2: f.distortion.k2, stand: f.stand.map { [$0.x, $0.y, $0.z] },
                       warp: f.warp.map { $0.dx + $0.dy }, gain: photometric.gains[i],
                       colour: photometric.colour.isEmpty ? nil : photometric.colour[i],
                       tone: photometric.tone.isEmpty ? nil : photometric.tone[i])
            }
            surface = frames.compactMap(\.stand).first.map { [$0.surface.round, $0.surface.x, $0.surface.y, $0.surface.z] }
            falloff = photometric.falloff.mapValues { [$0.0, $0.1] }
            for (lens, reach) in photometric.reach { falloff[lens]?.append(reach) }
            projection = plan.projection
            middle = plan.middle.m
            (planFocal, origin, width, height) = (plan.focal, [plan.origin.x, plan.origin.y], plan.width, plan.height)
            self.seams = seams.map { s in
                var cells = [Int](repeating: 0, count: frames.count)
                for l in s.labels where l >= 0 { cells[Int(l)] += 1 }
                return Cut(cell: s.cell, width: s.width, height: s.height, cells: cells, runs: s.runs)
            }
            baselineExposure = result.baselineExposure
            headroom = result.headroom
        }
    }

    /// What a merge of a panorama decided, as it is written beside the merged picture (`decidedName`) and travels
    /// with the package (docs/PANORAMA.md, "The same merge on the server"): whoever has it and the frames draws the
    /// same picture without searching or fitting anything again (`panorama(_:as:)` here, `tonality_merge::stitch`
    /// on the server). Two merges that each decide for themselves need not agree: the frames each develops on its
    /// own graphics hardware differ in a few values in a hundred thousand, and a search can land elsewhere for less.
    public struct Decided: Codable, Sendable, Equatable {
        public var version = 1
        public var method: String
        /// The merge's notes, the last of them the picture's size.
        public var notes: [String]
        public var solution: Solution

        public init(notes: [String], solution: Solution) {
            (method, self.notes, self.solution) = (solution.method, notes, solution)
        }

        /// What `folder`'s merge decided, if it was written there and reads.
        public static func read(_ folder: URL) -> Decided? {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(decidedName)) else { return nil }
            return try? JSONDecoder().decode(Decided.self, from: data)
        }

        public func write(to url: URL) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(self).write(to: url, options: .atomic)
        }

        /// How many times larger, a side, the picture would be at its frames' own size, where it was drawn smaller for
        /// this phone's memory (`maxPixels`) and a server can draw it so: nil where it was drawn whole, by under a
        /// fiftieth (the server's own rule, its `Decided::larger`), and where another method decided, which a
        /// server decides again. The owner, 2026-12-24: the frames of a panorama merged here are worth sending "only
        /// for panoramas that would get a different result on the computer than the phone, I.e. panoramas that are
        /// larger than the phone's resolution limit".
        public var larger: Double? {
            guard method == Merge.method, let first = solution.frames.first, solution.planFocal > 0 else { return nil }
            let times = first.focal / solution.planFocal
            return times >= 1.02 ? times : nil
        }
    }

    /// The file a panorama's folder keeps what its merge decided in.
    public static let decidedName = Panorama.decidedName

    /// A panorama's folder read and its frames developed: what `panorama(_:)` merges.
    public struct Developed: Sendable {
        public var frames: [Frame]
        /// Where the merge is written.
        public var url: URL
        /// When the first frame was taken, ISO 8601.
        public var taken: String
        public var notes: [String]
        /// The frames' pictures are kept in files mapped into memory (`budget`).
        public var mapped: Bool
    }

    /// The panorama in `folder` (Panorama.swift) into `merged_<the folder>.dng` beside its frames (`Shot.mergedName`).
    /// A direction whose burst was kept and not merged yet is merged here (Still's BurstMerge). `adjust`: the frames,
    /// their lens and what the camera's own move left, fitted together (`Adjust`). `budget`: the pixels of developed
    /// frames kept in memory; a panorama of more keeps them in files mapped into memory, which the system can put
    /// away and bring back. `ingest`: the develop to use (the app's, on the GPU); nil, the engine's own. `meet`: once
    /// the seams are cut, the frames are made to meet along them (`Meet`).
    public static func panorama(_ folder: URL, smoothTones: Bool = true, cutSeams: Bool = true, adjust: Bool = true,
                                meet: Bool = true, maxPixels: Int = 150_000_000, budget: Int = 120_000_000,
                                ingest: Picture.Ingester? = nil,
                                progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        let developed = try develop(folder, budget: budget, ingest: ingest, progress: progress)
        var outcome = try panorama(developed, smoothTones: smoothTones, cutSeams: cutSeams, adjust: adjust, meet: meet,
                                   maxPixels: maxPixels, progress: progress)
        keep(&outcome, in: folder)
        return outcome
    }

    /// Writes what `outcome`'s merge decided in its panorama's `folder`, beside the picture (`decidedName`): it
    /// travels with the package, and a server that has it draws this picture and no other. A merge is not lost for
    /// it: one that cannot be written is said in the notes and no more.
    public static func keep(_ outcome: inout Outcome, in folder: URL) {
        guard let solution = outcome.solution else { return }
        do {
            try Decided(notes: outcome.notes, solution: solution).write(to: folder.appendingPathComponent(decidedName))
        } catch {
            outcome.notes.append("what was decided could not be written beside the picture: \(error.localizedDescription)")
        }
    }

    /// A panorama's developed frames drawn as a merge already decided, here or on Tonalité's server (`Decided`):
    /// nothing is searched or fitted, each frame is put where it was found to look, with its lens, its exposure and
    /// its share of the picture, and the picture drawn. Of the same frames it is the picture that merge made, but
    /// for what the two develops round differently. Throws when what was decided is another method's or of other
    /// frames.
    public static func panorama(_ developed: Developed, as decided: Decided,
                                progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        let s = decided.solution
        guard s.method == method else {
            throw MosaicDNG.Failure.shape("decided by \(s.method): this merge is \(method)")
        }
        var frames = developed.frames
        guard s.frames.map(\.name) == frames.map(\.name), s.middle.count == 9, s.origin.count == 2,
              s.frames.allSatisfy({ $0.rotation.count == 9 && ($0.stand?.count ?? 3) == 3
                  && ($0.warp.map { $0.count % 2 == 0 && Warp.side(of: $0.count / 2) != nil } ?? true)
                  && ($0.colour?.count ?? 3) == 3 && ($0.tone?.count ?? 3 * Photometric.nodes) == 3 * Photometric.nodes }),
              (s.surface?.count ?? 4) == 4, s.headroom > 0, s.width > 0, s.height > 0 else {
            throw MosaicDNG.Failure.shape("what was decided is not of these frames")
        }
        let surface = s.surface.map { Surface(round: $0[0], x: $0[1], y: $0[2], z: $0[3]) }
        for (i, p) in s.frames.enumerated() {
            frames[i].rotation = Rotation(p.rotation)
            frames[i].camera = Intrinsics(focal: p.focal, cx: p.cx, cy: p.cy)
            frames[i].distortion = Distortion(k1: p.k1, k2: p.k2)
            frames[i].stand = p.stand.flatMap { c in surface.map { Stand((c[0], c[1], c[2]), surface: $0) } }
            frames[i].warp = p.warp.map {
                Warp(width: Double(frames[i].picture.width), height: Double(frames[i].picture.height),
                     dx: Array($0[..<($0.count / 2)]), dy: Array($0[($0.count / 2)...]))
            }
        }
        var photometric = Photometric(gains: s.frames.map(\.gain), falloff: s.falloff.compactMapValues { $0.count >= 2 ? ($0[0], $0[1]) : nil })
        photometric.reach = s.falloff.compactMapValues { $0.count >= 3 ? $0[2] : nil }
        if s.frames.allSatisfy({ $0.colour != nil }) { photometric.colour = s.frames.map { $0.colour ?? [] } }
        if s.frames.allSatisfy({ $0.tone != nil }) { photometric.tone = s.frames.map { $0.tone ?? [] } }
        let plan = Plan(projection: s.projection, middle: Rotation(s.middle), focal: s.planFocal, origin: (s.origin[0], s.origin[1]),
                        width: s.width, height: s.height)
        var seams: Seams?
        if let cut = s.seams {
            progress("Cutting seams", 0)
            guard let runs = cut.runs, let labels = Seams.labels(runs: runs, count: cut.width * cut.height),
                  let made = Seams.decided(frames, plan: plan, photometric: photometric, cell: cut.cell, width: cut.width,
                                           height: cut.height, labels: labels) else {
                throw MosaicDNG.Failure.shape("what was decided does not say where its seams are")
            }
            seams = made
        }
        progress("Merging", 0)
        var lines = Array(decided.notes.dropLast())
        let exifDate = ISO8601DateFormatter().date(from: developed.taken).map { Shot.exifDate($0, timeZone: .current) }
        let placed = frames
        frames = frames.map { $0.reduced(by: Int($0.camera.focal / plan.focal), mapped: developed.mapped) }
        let result = try Stitcher.render(frames, plan: plan, photometric: photometric, baselineExposure: editorExposure,
                                         to: developed.url, dateTime: exifDate, notes: lines.joined(separator: "; "),
                                         seams: seams, headroom: s.headroom) { progress("Merging", $0) }
        lines.append(String(format: "%d × %d, %@, %.1f %% unseen", result.width, result.height, result.projection.rawValue, result.empty * 100))
        var outcome = Outcome(url: developed.url, result: result, notes: lines)
        var solution = Solution(root: s.root, frames: placed, photometric: photometric, plan: plan, seams: seams, result: result)
        solution.baselineExposure = s.baselineExposure
        outcome.solution = solution
        return outcome
    }

    /// The first half of `panorama(_:)`: the folder read, each direction's mosaic developed.
    public static func develop(_ folder: URL, budget: Int = 120_000_000, ingest: Picture.Ingester? = nil,
                               progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Developed {
        let pano = try Panorama.read(folder)
        guard pano.frames.count >= 2 else { throw MosaicDNG.Failure.shape("a panorama needs two frames") }
        progress("Developing", 0)
        let mapped = pano.frames.reduce(0) { $0 + $1.width * $1.height } > budget
        // The light each frame recorded, against the first's, where the record says every one's exposure: each is
        // developed as its own exposure made it. That is its seconds × ISO over the gain its DNG states
        // (`BaselineExposure`): an iPhone's sensor gives a frame a part of its ISO and leaves the rest to that, another
        // part from one exposure to the next (docs/MERGES.md, "The photos, as the phone decodes them"). Where the record
        // says no exposure, that gain alone.
        let given = pano.frames.map { ($0.exposureSeconds ?? 0) * ($0.iso ?? 0) }
        let said = given.allSatisfy { $0 > 0 && $0.isFinite }
        var firstLight: Double?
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
            let picture = Picture.develop(dng, scale: said ? 1 : Steady.exp2(dng.baselineExposure - first), mapped: mapped, ingest: ingest)
            let recorded = given[k] / Steady.exp2(Double(dng.baselineExposure))
            let share = recorded / (firstLight ?? recorded)
            firstLight = firstLight ?? recorded
            if said { picture.whiten(by: Float(share)) }
            var frame = Frame(name: f.file, lens: pano.lens, picture: picture, rotation: f.rotation, camera: camera)
            if said { frame.exposure = Steady.log(share) }
            frames.append(frame)
        }
        var notes = ["panorama of \(pano.frames.count) frames, \(pano.lens)" + (pano.exposureHeld ? ", exposure held" : "")]
        if bursts > 0 {
            notes.append(String(format: "%d directions merged from %d of the sensor's frames, %.1f frames' light each on average",
                                bursts, burstFrames, light / Double(bursts)))
        }
        let most = frames.map(\.exposure).max() ?? 0, least = frames.map(\.exposure).min() ?? 0
        if most - least > 0.1 * Steady.ln2 {
            notes.append(String(format: "each direction exposed on its own, %+.1f to %+.1f stops from the first", least / Steady.ln2, most / Steady.ln2))
        }
        if mapped { notes.append("frames kept in files mapped into memory") }
        return Developed(frames: frames, url: folder.appendingPathComponent(Shot.mergedName(in: folder)), taken: pano.taken,
                         notes: notes, mapped: mapped)
    }

    /// The second half: a panorama's developed frames, each looking where the phone's motion said, merged into one
    /// DNG at `developed.url`.
    public static func panorama(_ developed: Developed, smoothTones: Bool = true, cutSeams: Bool = true, adjust: Bool = true,
                                meet: Bool = true, maxPixels: Int = 150_000_000,
                                progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        // The search about where the motion said is half a degree wide, no more: the phone's motion is right between
        // neighbours to a small part of that, and a wider search has more places to be wrong in than right (a plain
        // wall, the arcs of a round thing: the owner's own captures had frames turned 4° to 9° to a better score
        // and a broken picture). What the motion leaves, the matches find, which look much farther on their own
        // (`Match.pair`) and are weighed by how surely each is known.
        return try finish(developed.frames, reference: editorExposure, plan: { frames in
            let (projection, middle) = panoramaShape(frames)
            var plan = Plan.covering(frames, projection: projection, middle: middle, focal: frames[0].camera.focal, maxPixels: maxPixels)
            plan.orientation = 1
            return plan
        }, root: nil, range: panoramaRange, url: developed.url,
           date: developed.taken, notes: developed.notes, progress: progress, smoothTones: smoothTones, seamCells: cutSeams ? 2_000_000 : nil,
           adjust: adjust ? Adjust.Options() : nil, motion: developed.frames.map(\.rotation), mapped: developed.mapped, level: true,
           meet: meet ? Meet.Options() : nil)
    }

    /// Photos taken beforehand, in any order, into one DNG at `url`: placed against each other without any motion, by
    /// the details they share (`Align.photos`), then adjusted and merged as a panorama's frames. One that shares
    /// nothing with the others is left out (`Outcome.leftOut`). Each frame's `rotation` is ignored;
    /// its `lens` groups frames whose corners darken alike (the same camera and focal length).
    /// `orientation` is the result's (TIFF's, 1 upright); `smoothTones` adds the tone smoothing pass
    /// (`Photometric.smoothed`); `cutSeams` takes each place from one photo, the seams cut where they agree
    /// (`Seams`), on a grid of at most `seamCells` cells; `meet` then makes the photos meet along them (`Meet`).
    public static func photos(_ frames: [Frame], to url: URL, date: Date, notes: [String] = [], make: String? = nil,
                              model: String = "Tonalite merge", orientation: UInt16 = 1, smoothTones: Bool = true,
                              cutSeams: Bool = true, seamCells: Int = 2_000_000, maxPixels: Int = 150_000_000,
                              adjust: Bool = true, meet: Bool = true,
                              progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        guard frames.count >= 2 else { throw MosaicDNG.Failure.shape("a panorama needs two photos") }
        var frames = frames
        progress("Placing", 0)
        let placing = Align.photos(&frames) { progress("Placing", $0) }
        func names(_ photos: [Int]) -> String { photos.map { frames[$0].name }.joined(separator: ", ") }
        var lines = notes + ["\(frames.count) photos placed by their pictures alone"
                             + (placing.chained ? "" : ", by the details \(placing.pairs) pairs of them share")]
        if !placing.nowhere.isEmpty {
            lines.append((placing.chained ? "found nowhere, put beside the one before: " : "found nowhere, left out: ") + names(placing.nowhere))
        }
        // One that shares nothing with the others would be drawn over what is there.
        let leftOut = placing.chained ? [] : placing.nowhere.map { frames[$0].name }
        if !placing.chained { frames = frames.indices.filter { !placing.nowhere.contains($0) }.map { frames[$0] } }
        let focal = frames.map(\.camera.focal).sorted()[frames.count / 2]
        var out = try finish(frames, reference: 0, plan: { frames in
            let (projection, middle) = panoramaShape(frames)
            var plan = Plan.covering(frames, projection: projection, middle: middle, focal: focal, maxPixels: maxPixels)
            plan.orientation = orientation
            return plan
        }, root: nil, range: placing.chained || !adjust ? 2 * .pi / 180 : nil, url: url, date: ISO8601DateFormatter().string(from: date), notes: lines,
           progress: progress, said: "placed", make: make, model: model, smoothTones: smoothTones,
           seamCells: cutSeams ? seamCells : nil, adjust: adjust ? Adjust.Options.photos : nil, level: true,
           meet: meet ? Meet.Options() : nil)
        out.leftOut = leftOut
        return out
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
            let picture = Picture.develop(dng, scale: Steady.exp2(dng.baselineExposure - reference), ingest: ingest)
            frames.append(Frame(name: c.file, lens: c.name, picture: picture, rotation: rotation, camera: camera))
        }
        // A finer lens counts more where it overlaps.
        let coarsest = frames.map(\.camera.focal).min() ?? 1
        for i in frames.indices {
            let finer = frames[i].camera.focal / coarsest
            frames[i].priority = Float(finer * finer)
        }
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
        let yaw = Steady.atan2(f.1, f.0)
        let n = (f.0 * f.0 + f.1 * f.1 + f.2 * f.2).squareRoot()
        let pitch = Steady.asin(max(-1, min(1, f.2 / max(n, 1e-9))))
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
            return d.2 > 0 && abs(Steady.atan2(d.0, d.2)) < limit && abs(Steady.atan2(d.1, d.2)) < limit
        }
        if flatFits { return (.flat, flat) }
        // Wider: a cylinder around the vertical while every corner is within 60° of level, else a sphere.
        var up = 0.0
        for c in corners {
            let d = level.apply(c)
            up = max(up, abs(Steady.asin(max(-1, min(1, d.1 / max(1e-9, (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()))))))
        }
        return (up < 60 * .pi / 180 ? .cylinder : .sphere, level)
    }

    /// The frames placed roughly, made one picture. `range` is how far from there each is looked for by how it looks as
    /// a whole (`Align.refine`), radians: nil for frames placed by the details they share, which are finer than that
    /// already and go straight to `adjust`.
    static func finish(_ frames: [Frame], reference: Float, plan makePlan: ([Frame]) -> Plan, root: Int?, range: Double?,
                       url: URL, date: String, notes: [String], progress: @escaping (String, Double) -> Void,
                       said: String = "where the motion said", make: String? = "Apple", model: String = "iPhone",
                       smoothTones: Bool = false, seamCells: Int? = nil, adjust: Adjust.Options? = nil,
                       motion: [Rotation]? = nil, mapped: Bool = false, level: Bool = false,
                       meet: Meet.Options? = nil) throws -> Outcome {
        var frames = frames
        progress("Aligning", 0)
        let report = range.map { Align.refine(&frames, root: root, range: $0) }
        let first = report?.root ?? root ?? Align.middle(Align.overlaps(frames))
        var adjusted: Adjust.Report?
        if let adjust {
            progress("Adjusting", 0)
            adjusted = Adjust.run(&frames, root: first, said: motion, options: adjust) { progress("Adjusting", $0) }
        }
        progress("Matching exposures", 0)
        // `level`: frames that are one camera's, of one exposure or each brought to the first's (a panorama, photos
        // taken before): their gains are levelled on the middle one, and each has its colour found.
        let sights = Photometric.sights(frames)
        var photometric = Photometric.fit(frames, reference: first, level: level, sights: sights)
        if level || smoothTones {
            if level {
                progress("Matching colours", 0)
                photometric = photometric.coloured(frames, sights: sights)
            }
            if smoothTones {
                progress("Smoothing tones", 0)
                photometric = photometric.smoothed(frames, sights: sights)
            }
        }
        let plan = makePlan(frames)
        var seams: Seams?
        if let seamCells {
            progress("Cutting seams", 0)
            seams = Seams.cut(frames, plan: plan, photometric: photometric, cells: seamCells) { progress("Cutting seams", $0) }
        }
        // Where the seams run, the frames are made to meet (`Meet`); the seams' cells stay, softened again for the
        // frames as they now are, as whoever draws this merge from what it decided softens them.
        var met: Meet.Report?
        if let meet, let cut = seams {
            progress("Closing seams", 0)
            let report = Meet.run(&frames, plan: plan, seams: cut, photometric: photometric, options: meet) { progress("Closing seams", $0) }
            if report.measured > 0, var again = Seams.decided(frames, plan: plan, photometric: photometric, cell: cut.cell, width: cut.width,
                                                              height: cut.height, labels: cut.labels) {
                again.notes = cut.notes
                seams = again
            }
            met = report
        }
        progress("Merging", 0)
        var lines = notes
        if let report {
            lines.append(String(format: "aligned from %@: %@", frames[first].name,
                                report.turned.enumerated().filter { $0.offset != first }
                                    .map { report.kept[$0.offset] ? String(format: "kept %@ (%.2f)", said, report.score[$0.offset])
                                        : String(format: "turned %.2f° (%.2f)", $0.element, report.score[$0.offset]) }.joined(separator: ", ")))
        }
        if let adjusted { lines.append(adjusted.notes) }
        lines.append(String(format: "exposures: gains %@ stops; fall-off %@; %d samples, residual %.3f",
                            photometric.gains.map { String(format: "%+.2f", $0 / Steady.ln2) }.joined(separator: ", "),
                            photometric.falloff.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f, %.2f", $0.key, $0.value.0, $0.value.1) }.joined(separator: "; "),
                            photometric.samples, photometric.residual))
        if !photometric.colour.isEmpty {
            let most = photometric.colour.flatMap { $0 }.map { abs($0) }.max() ?? 0
            lines.append(String(format: "colours matched, at most %.2f stops", most / Steady.ln2))
        }
        if !photometric.tone.isEmpty {
            let most = photometric.tone.flatMap { $0 }.map { abs($0) }.max() ?? 0
            lines.append(String(format: "tones smoothed, at most %.2f stops", Double(most) / Steady.ln2))
        }
        if let seams { lines.append(seams.notes) }
        if let met { lines.append(met.notes) }
        lines.append("method: " + method)
        let placed = frames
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
        var outcome = Outcome(url: url, result: result, notes: lines)
        outcome.solution = Solution(root: first, frames: placed, photometric: photometric, plan: plan, seams: seams, result: result)
        return outcome
    }
}
