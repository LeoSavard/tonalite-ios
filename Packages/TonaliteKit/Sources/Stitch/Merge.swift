// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama's folder, or a shot of three cameras, into one linear DNG beside its frames (docs/PANORAMA.md): the
// frames read and developed, aligned, their exposures brought together, and rendered. Plain Swift, tested on Linux.

import Foundation
import RawDecode
import Still

public enum Merge {
    /// The exposure Tonalité's editor shows a camera's mosaic DNG at when the file states no gain of the phone's own
    /// camera (the editor's stand-in, `ImageDecoder.standInBaselineEV`, as LibRaw on the server).
    public static let editorExposure: Float = 1.15

    /// The stops a panorama's picture opens at: as bright as the middle one of its frames opens by itself (the owner's
    /// choice, 2026-12-13: "They should match Tonalité"), each as its preview was, by the gain its file states
    /// (`DNGFile.ownExposure`; the owner, 2026-12-25). The picture is of the first frame's exposure: another's opens as
    /// bright as its own light makes it beside that. Frames of one exposure all open alike.
    static func opens(_ frames: [Frame]) -> Float {
        frames.isEmpty ? editorExposure : Float(Photometric.middle(frames.map { Double($0.opens) + $0.exposure / Steady.ln2 }))
    }

    /// What a frame's file states, where the editor would take it at its word (`DNGFile.ownExposure`'s bounds).
    static func stated(_ dng: MosaicDNG) -> Float {
        dng.baselineExposure.isFinite && abs(dng.baselineExposure) <= 8 ? dng.baselineExposure : editorExposure
    }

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
    ///
    /// 6 (2026-12-24): a view too wide for a flat picture is drawn flat all the same, its far edges cut, where that leaves
    /// out under a third of it (`own`), chosen before the frames are aligned; a picture all the way round, or up to a
    /// pole, is whole, where it ended 8° short of each end (`Plan.bounds`).
    ///
    /// 7 (2026-12-25): the picture opens as bright as the middle one of its frames, by the gain each states (`opens`),
    /// where it opened at the editor's stand-in. Its values are method 6's.
    public static let method = "Tonalité stitch 7"

    public struct Outcome: Sendable {
        public var url: URL
        public var result: Stitcher.Result
        /// What the merge did, for the notes and the log.
        public var notes: [String]
        /// What it decided, as numbers; nil for a merge made elsewhere.
        public var solution: Solution?
        /// The photos that share nothing with the others, by name: not in the picture (`photos`).
        public var leftOut: [String] = []
        /// The projection asked for; nil, the merge chose (`panoramaShape`).
        public var asked: Projection?
        /// Each frame's warp before the frames were made to meet along the seams, as `Solution.Placed.warp`, empty for
        /// none (`Decided.unmet`).
        public var unmet: [[Float]]?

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
        /// The projection that was asked for; nil, the merge chose the one `solution` has.
        public var asked: Projection?
        /// Each frame's warp as the adjustment left it, before the frames were made to meet along this picture's seams
        /// (`Meet`): empty for a frame with none. Another projection has other seams, and its frames are made to meet
        /// from here (`again`). Nil from a merge that did not write it: that one is merged again from the beginning.
        public var unmet: [[Float]]?

        public init(notes: [String], solution: Solution, asked: Projection? = nil, unmet: [[Float]]? = nil) {
            (method, self.notes, self.solution) = (solution.method, notes, solution)
            (self.asked, self.unmet) = (asked, unmet)
        }

        /// What `folder`'s merge decided, if it was written there and reads; `projection`, what the one merged again as
        /// that decided (`again`).
        public static func read(_ folder: URL, as projection: Projection? = nil) -> Decided? {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Panorama.decidedName(as: projection?.rawValue))) else { return nil }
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
    /// the seams are cut, the frames are made to meet along them (`Meet`). `projection`: the one asked for; nil, the
    /// one its view takes (`panoramaShape`). One that would leave out most of the view is refused before anything is
    /// developed (`Unfit`), never drawn as another.
    public static func panorama(_ folder: URL, projection: Projection? = nil, smoothTones: Bool = true, cutSeams: Bool = true, adjust: Bool = true,
                                meet: Bool = true, maxPixels: Int = 150_000_000, budget: Int = 120_000_000,
                                ingest: Picture.Ingester? = nil,
                                progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        if projection != nil { try fits(outlines(Panorama.read(folder)), projection) }
        let developed = try develop(folder, budget: budget, ingest: ingest, progress: progress)
        var outcome = try panorama(developed, projection: projection, smoothTones: smoothTones, cutSeams: cutSeams, adjust: adjust, meet: meet,
                                   maxPixels: maxPixels, progress: progress)
        keep(&outcome, in: folder)
        return outcome
    }

    /// Writes what `outcome`'s merge decided in its panorama's `folder`, beside the picture (`decidedName`): it
    /// travels with the package, and a server that has it draws this picture and no other. A merge is not lost for
    /// it: one that cannot be written is said in the notes and no more. `projection`: beside the picture merged again as
    /// that (`again`).
    public static func keep(_ outcome: inout Outcome, in folder: URL, as projection: Projection? = nil) {
        guard let solution = outcome.solution else { return }
        do {
            try Decided(notes: outcome.notes, solution: solution, asked: outcome.asked, unmet: outcome.unmet)
                .write(to: folder.appendingPathComponent(Panorama.decidedName(as: projection?.rawValue)))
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
        var (frames, photometric) = try placed(developed, as: decided)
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
        let whole = frames
        frames = frames.map { $0.reduced(by: Int($0.camera.focal / plan.focal), mapped: developed.mapped) }
        let result = try Stitcher.render(frames, plan: plan, photometric: photometric, baselineExposure: opens(whole),
                                         to: developed.url, dateTime: exifDate, notes: lines.joined(separator: "; "),
                                         seams: seams, headroom: s.headroom) { progress("Merging", $0) }
        lines.append(String(format: "%d × %d, %@, %.1f %% unseen", result.width, result.height, result.projection.rawValue, result.empty * 100))
        var outcome = Outcome(url: developed.url, result: result, notes: lines)
        var solution = Solution(root: s.root, frames: whole, photometric: photometric, plan: plan, seams: seams, result: result)
        solution.baselineExposure = s.baselineExposure
        outcome.solution = solution
        (outcome.asked, outcome.unmet) = (decided.asked, decided.unmet)
        return outcome
    }

    /// `developed`'s frames where `decided` found them to look, each with its lens, its stand and its warp, and what
    /// they are divided by. Throws when what was decided is another method's or of other frames.
    static func placed(_ developed: Developed, as decided: Decided) throws -> ([Frame], Photometric) {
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
        return (frames, photometric)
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
        var reference: Float?, opens: Float?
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
            // Brought to the first's exposure by what each states, or as its own made it.
            frame.opens = said ? stated(dng) : (opens ?? stated(dng))
            opens = frame.opens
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
    /// DNG at `developed.url`. `projection`: the one asked for, refused where it would leave out most of the view (`Unfit`).
    public static func panorama(_ developed: Developed, projection: Projection? = nil, smoothTones: Bool = true, cutSeams: Bool = true, adjust: Bool = true,
                                meet: Bool = true, maxPixels: Int = 150_000_000,
                                progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        try fits(developed.frames, projection)
        // Chosen from where the motion said the frames look, as the choice shown before the merge is (`choices`).
        let drawn = projection ?? own(developed.frames)
        // The search about where the motion said is half a degree wide, no more: the phone's motion is right between
        // neighbours to a small part of that, and a wider search has more places to be wrong in than right (a plain
        // wall, the arcs of a round thing: the owner's own captures had frames turned 4° to 9° to a better score
        // and a broken picture). What the motion leaves, the matches find, which look much farther on their own
        // (`Match.pair`) and are weighed by how surely each is known.
        return try finish(developed.frames, reference: opens(developed.frames), plan: {
            panoramaPlan($0, as: drawn, focal: $0[0].camera.focal, maxPixels: maxPixels)
        }, asked: projection, root: nil, range: panoramaRange, url: developed.url,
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
    /// `projection`: the one asked for; nil, the one the photos' view takes. Where the photos look is not known before
    /// they are placed, and one that would leave out most of their view is refused then (`Unfit`).
    public static func photos(_ frames: [Frame], to url: URL, date: Date, projection: Projection? = nil, notes: [String] = [], make: String? = nil,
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
        try fits(frames, projection)
        let drawn = projection ?? own(frames)
        let focal = frames.map(\.camera.focal).sorted()[frames.count / 2]
        var out = try finish(frames, reference: 0, plan: { frames in
            var plan = panoramaPlan(frames, as: drawn, focal: focal, maxPixels: maxPixels)
            plan.orientation = orientation
            return plan
        }, asked: projection, root: nil, range: placing.chained || !adjust ? 2 * .pi / 180 : nil, url: url, date: ISO8601DateFormatter().string(from: date), notes: lines,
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
        // The main camera's depth, where the shot has it: the merge then has one too.
        let map = shot.depth.flatMap { d in
            d.file == shot.cameras[main].file ? (try? Data(contentsOf: folder.appendingPathComponent(d.file), options: .mappedIfSafe)) : nil
        }.flatMap { DNGDepth($0, asStored: true) }.map { DepthMap(width: $0.width, height: $0.height, metres: $0.metres) }
        let base = (shot.cameras[main].file as NSString).deletingPathExtension.replacingOccurrences(of: "-main", with: "")
        // As bright as the main frame opens by itself: at the gain it states, as the preview showed it.
        return try finish(frames, reference: reference, plan: { frames in
            var plan = Plan.covering(frames, projection: .flat, middle: frames[main].rotation, focal: focal, maxPixels: maxPixels)
            plan.orientation = orientation
            return plan
        }, root: main, range: 2 * .pi / 180, url: folder.appendingPathComponent(base + "-merged.dng"),
           date: shot.taken, notes: ["merge of " + shot.cameras.map(\.name).joined(separator: ", ") + " at the \(resolution) lens's resolution"],
           progress: progress, adjust: adjust ? Adjust.Options() : nil, depth: map)
    }

    /// How far from where the phone's motion said a panorama's frame is searched for, radians.
    static let panoramaRange = 0.5 * Double.pi / 180
    /// The pitch past which a panorama's view counts as steep, radians (`panoramaShape`).
    static let steep = 60 * Double.pi / 180

    /// The frames placed roughly, made one picture. `range` is how far from there each is looked for by how it looks as
    /// a whole (`Align.refine`), radians: nil for frames placed by the details they share, which are finer than that
    /// already and go straight to `adjust`.
    static func finish(_ frames: [Frame], reference: Float, plan: ([Frame]) -> Plan, asked: Projection? = nil, root: Int?, range: Double?,
                       url: URL, date: String, notes: [String], progress: @escaping (String, Double) -> Void,
                       said: String = "where the motion said", make: String? = "Apple", model: String = "iPhone",
                       smoothTones: Bool = false, seamCells: Int? = nil, adjust: Adjust.Options? = nil,
                       motion: [Rotation]? = nil, mapped: Bool = false, level: Bool = false,
                       meet: Meet.Options? = nil, depth: DepthMap? = nil) throws -> Outcome {
        let solved = solve(frames, root: root, range: range, notes: notes, progress: progress, said: said, smoothTones: smoothTones,
                           adjust: adjust, motion: motion, level: level)
        return try draw(solved, reference: reference, plan: plan, asked: asked, url: url, date: date, progress: progress, make: make,
                        model: model, seamCells: seamCells, mapped: mapped, meet: meet, level: level, depth: depth)
    }

    /// What a merge finds before it has a picture in mind: nothing of it hangs on the projection.
    struct Solved {
        var frames: [Frame]
        var photometric: Photometric
        /// The frame the others were placed from.
        var root: Int
        /// The notes so far.
        var notes: [String]
    }

    /// The first half of `finish`: where each frame looks and through what lens, and what it is divided by.
    static func solve(_ frames: [Frame], root: Int?, range: Double?, notes: [String], progress: @escaping (String, Double) -> Void,
                      said: String, smoothTones: Bool, adjust: Adjust.Options?, motion: [Rotation]?, level: Bool) -> Solved {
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
        return Solved(frames: frames, photometric: photometric, root: first, notes: lines)
    }

    /// The second half: the picture's plan, the seams cut on it, the frames made to meet along them, and the picture.
    static func draw(_ solved: Solved, reference: Float, plan makePlan: ([Frame]) -> Plan, asked: Projection?, url: URL, date: String,
                     progress: @escaping (String, Double) -> Void, make: String? = "Apple", model: String = "iPhone",
                     seamCells: Int?, mapped: Bool, meet: Meet.Options?, level: Bool = true, depth: DepthMap? = nil) throws -> Outcome {
        var (frames, lines) = (solved.frames, solved.notes)
        let photometric = solved.photometric
        let plan = makePlan(frames)
        var seams: Seams?
        if let seamCells {
            progress("Cutting seams", 0)
            seams = Seams.cut(frames, plan: plan, photometric: photometric, cells: seamCells) { progress("Cutting seams", $0) }
        }
        // Where the seams run, the frames are made to meet (`Meet`); the seams' cells stay, softened again for the
        // frames as they now are, as whoever draws this merge from what it decided softens them.
        let unmet = frames.map { $0.warp.map { $0.dx + $0.dy } ?? [] }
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
        if let seams { lines.append(seams.notes) }
        if let met { lines.append(met.notes) }
        if let asked { lines.append("asked for: " + asked.rawValue) }
        if level {
            let out = leftOut(solved.frames, of: plan)
            if out >= 0.005 { lines.append(String(format: "beyond its edges: %.0f %% of what the frames saw", out * 100)) }
        }
        lines.append("method: " + method)
        let placed = frames
        // `depth`: the root frame's map, for the picture to carry one of its own.
        let distances = depth.flatMap { MergedDepth.drawn($0, main: solved.root, frames: frames, plan: plan) }
        if let d = distances {
            lines.append(String(format: "depth: %d × %d, the main camera's; %.0f %% of it estimated, around what the LiDAR saw", d.map.width, d.map.height, d.estimated * 100))
        }
        let formatter = ISO8601DateFormatter()
        let exifDate = formatter.date(from: date).map { Shot.exifDate($0, timeZone: .current) }
        // A merge written smaller than its frames (more pixels than `maxPixels` holds) is drawn from the frames made
        // that much smaller first, each pixel the mean of those it covers: drawn from the large ones, fine texture
        // would alias.
        frames = frames.map { $0.reduced(by: Int($0.camera.focal / plan.focal), mapped: mapped) }
        let result = try Stitcher.render(frames, plan: plan, photometric: photometric, baselineExposure: reference, to: url,
                                         make: make, model: model, dateTime: exifDate, notes: lines.joined(separator: "; "),
                                         seams: seams, depth: distances?.map) { progress("Merging", $0) }
        lines.append(String(format: "%d × %d, %@, %.1f %% unseen", result.width, result.height, result.projection.rawValue, result.empty * 100))
        var outcome = Outcome(url: url, result: result, notes: lines)
        outcome.solution = Solution(root: solved.root, frames: placed, photometric: photometric, plan: plan, seams: seams, result: result)
        (outcome.asked, outcome.unmet) = (asked, unmet)
        return outcome
    }
}
