// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Which projection a panorama is drawn on (docs/PANORAMA.md, "Which projection"): the one its view takes by itself,
// or the one asked for before it is merged or after, and what each would make of it, known from the package's record
// alone. Plain Swift, tested on Linux.

import Foundation
import Still

extension Merge {
    /// A panorama's view, as its frames' corners say it: what the choice of a projection hangs on.
    struct View {
        /// The middle of a flat picture: the frames' mean direction, its rows level, but for a view over 60° down or
        /// up, whose rows are the frames' own.
        var flat: Rotation
        /// The middle of a cylinder's or a sphere's picture: the same heading, at the horizon, so that verticals are.
        var level: Rotation
        /// How far the farthest corner is from the flat picture's middle, across or up as a flat picture lays it,
        /// radians: infinite where a corner is beside the middle or behind it.
        var wide: Double
        /// How far the frames see above or below the horizon, radians: by their outlines, a frame that looks up
        /// having the middle of its top edge far above its corners, and a quarter turn where one sees straight up or
        /// down.
        var high: Double

        /// A flat picture holds it whole and stretches it little: every corner is within 55° of the middle, across and
        /// up, seen from the middle itself (a view straight down or up as well as one at the horizon).
        var narrow: Bool { wide < 55 * Double.pi / 180 }
        /// A cylinder around the vertical holds it: all of it is within 60° of level.
        var low: Bool { high < 60 * Double.pi / 180 }

        func middle(_ projection: Projection) -> Rotation { projection == .flat ? flat : level }

        init(_ frames: [Frame]) {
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
            var (wide, high) = (0.0, 0.0)
            for v in frames {
                let (w, h) = (Double(v.picture.width), Double(v.picture.height))
                for corner in [(0.0, 0.0), (w, 0), (0, h), (w, h)] {
                    let c = v.direction(corner.0, corner.1)
                    let d = flat.apply(c)
                    wide = d.2 > 0 ? max(wide, abs(Steady.atan2(d.0, d.2)), abs(Steady.atan2(d.1, d.2))) : .infinity
                }
                if let b = Plan.bounds(v, projection: .sphere, middle: level, steps: 24) { high = max(high, -b.lo.1, b.hi.1) }
            }
            (self.flat, self.level, self.wide, self.high) = (flat, level, wide, high)
        }
    }

    /// The projection a panorama takes by itself: flat, also where the view is too wide for all of it, as long as that
    /// leaves out under a third of what the frames saw (`flatLeaves`); else a cylinder for a view that is not tall, and
    /// a sphere for one that is. A merge asks before it aligns the frames, as `choices` does before the merge: what was
    /// said is what is made.
    static func own(_ frames: [Frame]) -> Projection {
        let view = View(frames)
        if view.narrow { return .flat }
        guard let focal = frames.first?.camera.focal else { return .flat }
        if leftOut(frames, of: plan(frames, view, as: .flat, focal: focal, maxPixels: .max)) < flatLeaves { return .flat }
        return view.low ? .cylinder : .sphere
    }

    /// The projection a panorama takes by itself, and its middle (`View`).
    static func panoramaShape(_ frames: [Frame]) -> (Projection, Rotation) {
        let own = own(frames)
        return (own, View(frames).middle(own))
    }

    /// How far from its middle a flat picture is drawn, across and up, and a cylinder up and down, in units of the focal
    /// length: 65° (the owner's choice, 2026-12-24, of 60°, 65° and 70° drawn side by side). There a flat picture draws a
    /// thing 2.4 times larger across its way out than in its middle and 5.6 times along it, and from there on it grows
    /// without end. What the frames saw beyond is left out, and how much that is is said before the merge
    /// (`Choice.leaves`) and in its notes.
    static let widest = 2.1445069
    /// A flat picture that leaves out less than this is what a panorama takes by itself (the owner, 2026-12-24).
    static let flatLeaves = 1.0 / 3
    /// The most a projection asked for may leave out of what the frames saw: more, and it is refused (`Unfit`).
    static let mostLeft = 0.5

    /// A projection asked for that would leave out most of the panorama.
    public struct Unfit: Error, Equatable, LocalizedError, CustomStringConvertible {
        public var projection: Projection
        /// The share of what the frames saw that it would leave out.
        public var leaves: Double

        public var description: String {
            String(format: "%@ would leave out %.0f %% of this panorama.", projection == .flat ? "A flat picture" : "A cylinder", leaves * 100)
        }
        public var errorDescription: String? { description }
    }

    /// The picture's plan for a panorama's frames on `projection`, drawn as far out as it goes (`widest`).
    static func panoramaPlan(_ frames: [Frame], as projection: Projection, focal: Double, maxPixels: Int) -> Plan {
        plan(frames, View(frames), as: projection, focal: focal, maxPixels: maxPixels)
    }

    private static func plan(_ frames: [Frame], _ view: View, as projection: Projection, focal: Double, maxPixels: Int) -> Plan {
        // A cylinder goes all the way round, and a sphere up and down too.
        let limit = switch projection {
        case .flat: (widest, widest)
        case .cylinder: (Double.pi, widest)
        case .sphere: (Double.pi, Double.pi / 2)
        }
        return Plan.covering(frames, projection: projection, middle: view.middle(projection), focal: focal, maxPixels: maxPixels, limit: limit)
    }

    /// The share of what `frames` saw that is beyond the edges of `plan`'s picture: of the sphere's directions, one
    /// every 2° or so.
    static func leftOut(_ frames: [Frame], of plan: Plan) -> Double {
        let count = 10_000
        var (seen, out) = (0, 0)
        for i in 0..<count {
            // Evenly over the sphere: heights evenly from pole to pole, each turned from the last by the golden angle.
            let z = 1 - (2 * Double(i) + 1) / Double(count), r = max(0, 1 - z * z).squareRoot()
            let a = Double(i) * .pi * (3 - 5.0.squareRoot())
            let d = (r * Steady.cos(a), r * Steady.sin(a), z)
            guard frames.contains(where: { $0.sees(d) }) else { continue }
            seen += 1
            guard let p = plan.projection.place(plan.middle.apply(d)) else { out += 1; continue }
            let (x, y) = (p.0 * plan.focal + plan.origin.x, p.1 * plan.focal + plan.origin.y)
            if x < 0 || y < 0 || x > Double(plan.width) || y > Double(plan.height) { out += 1 }
        }
        return seen == 0 ? 0 : Double(out) / Double(seen)
    }

    /// Throws where `projection` would leave out most of what `frames` saw, by where they look before they are aligned:
    /// a merge is refused before its work and not after it. Once they are placed the share may be another (the camera
    /// found to have moved, near a wall, sees farther to the sides than its frames turned about one place would), and
    /// the merge's notes say what it was.
    static func fits(_ frames: [Frame], _ projection: Projection?) throws {
        guard let projection, let first = frames.first else { return }
        let leaves = leftOut(frames, of: panoramaPlan(frames, as: projection, focal: first.camera.focal, maxPixels: .max))
        guard leaves <= mostLeft else { throw Unfit(projection: projection, leaves: leaves) }
    }

    /// A panorama's frames as its record has them, with no picture in them: where their corners are, and no more.
    static func outlines(_ pano: Panorama) -> [Frame] {
        pano.frames.map { f in
            Frame(outline: f.file, lens: pano.lens, width: f.width, height: f.height, rotation: f.rotation,
                  camera: f.camera ?? Intrinsics(fieldOfView: 70, width: f.width, height: f.height))
        }
    }

    /// What one projection would make of a panorama.
    public struct Choice: Sendable, Equatable, Identifiable {
        public var projection: Projection
        /// The one the panorama takes by itself.
        public var own: Bool
        /// The share of what the frames saw that it leaves out, beyond its edges.
        public var leaves: Double
        /// It can be asked for: one that leaves out most of the panorama is refused (`Unfit`).
        public var fits: Bool { leaves <= mostLeft }
        /// The picture's size, near enough to choose by: the merge places the frames a little otherwise.
        public var width: Int
        public var height: Int
        /// How many times smaller a side its middle would be than the frames themselves, for this phone's memory
        /// (`maxPixels`): 1 where it is drawn whole.
        public var smaller: Double
        public var id: Projection { projection }
    }

    /// What each projection would make of the panorama `pano`, by its record alone: flat, cylinder, sphere. Empty for
    /// one that is no panorama yet (under two frames).
    public static func choices(_ pano: Panorama, maxPixels: Int = 150_000_000) -> [Choice] {
        let frames = outlines(pano)
        guard frames.count >= 2 else { return [] }
        let view = View(frames), focal = frames[0].camera.focal, own = own(frames)
        return Projection.allCases.map { p in
            let plan = plan(frames, view, as: p, focal: focal, maxPixels: maxPixels)
            return Choice(projection: p, own: p == own, leaves: leftOut(frames, of: plan),
                          width: plan.width, height: plan.height, smaller: focal / plan.focal)
        }
    }

    /// A merge of a panorama that is in its folder.
    public struct Made: Sendable, Equatable, Identifiable {
        public var picture: URL
        /// What it is drawn on; nil for a first merge that does not say (made before what was decided was written).
        public var projection: Projection?
        /// The panorama's first merge; false, one merged again (`again`).
        public var first: Bool
        public var id: URL { picture }
    }

    /// The merges of the panorama in `folder`, the one made last first.
    public static func made(in folder: URL) -> [Made] {
        struct Brief: Decodable {
            struct Solution: Decodable { var projection: Projection }
            var solution: Solution
        }
        func there(_ url: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        var out: [(Made, Date)] = []
        let first = folder.appendingPathComponent(Shot.mergedName(in: folder))
        if let when = there(first) {
            let brief = (try? Data(contentsOf: folder.appendingPathComponent(decidedName))).flatMap { try? JSONDecoder().decode(Brief.self, from: $0) }
            out.append((Made(picture: first, projection: brief?.solution.projection, first: true), when))
        }
        for p in Projection.allCases {
            // What it decided is written after the picture: without it, the merge was stopped on the way.
            let picture = folder.appendingPathComponent(Shot.mergedName(in: folder, as: p.rawValue))
            guard there(folder.appendingPathComponent(Panorama.decidedName(as: p.rawValue))) != nil, let when = there(picture) else { continue }
            out.append((Made(picture: picture, projection: p, first: false), when))
        }
        return out.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// How the merged picture called `name` (`merged_<its folder>.dng`, or with a projection after the folder) lies
    /// around the camera, as what its merge decided says, in its folder under `root`; for a picture whose own file does
    /// not (`PanoramaPlace.init(of:)`): one merged before files said it. `width` and `height`, the picture's: a folder
    /// merged another way since says nothing of it.
    public static func place(of name: String, in root: URL, width: Int, height: Int) -> PanoramaPlace? {
        guard name.hasPrefix("merged_"), name.hasSuffix(".dng"), !name.contains("/") else { return nil }
        let stem = String(name.dropFirst("merged_".count).dropLast(".dng".count))
        var tries = [(stem, String?.none)]
        for p in Projection.allCases where stem.hasSuffix("-" + p.rawValue) {
            tries.append((String(stem.dropLast(p.rawValue.count + 1)), p.rawValue))
        }
        for (folder, way) in tries where !folder.isEmpty && !folder.hasPrefix(".") {
            let file = root.appendingPathComponent(folder).appendingPathComponent(Panorama.decidedName(as: way))
            guard let (w, h, place) = lies(file), w == width, h == height else { continue }
            return place
        }
        return nil
    }

    /// What `merge.json` at `file` says of its picture: its size, and how it lies.
    private static func lies(_ file: URL) -> (width: Int, height: Int, place: PanoramaPlace)? {
        struct Brief: Decodable {
            struct Solution: Decodable {
                var projection: Projection
                var planFocal: Double
                var origin: [Double]
                var width: Int
                var height: Int
            }
            var solution: Solution
        }
        guard let data = try? Data(contentsOf: file), let s = (try? JSONDecoder().decode(Brief.self, from: data))?.solution, s.origin.count == 2,
              let place = PanoramaPlace(projection: s.projection.rawValue, focal: s.planFocal, origin: (s.origin[0], s.origin[1]), width: s.width, height: s.height)
        else { return nil }
        return (s.width, s.height, place)
    }

    /// Every merged panorama in the shots' folder `root`: its picture's name and size, and how it lies; so that it is
    /// still known once its folder is gone (Still's `PlaceBook`). A picture deleted since counts: it may be in Photos.
    public static func places(in root: URL) -> [(name: String, width: Int, height: Int, place: PanoramaPlace)] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.sorted { $0.path < $1.path }.flatMap { folder in
            ([nil] + Projection.allCases.map(\.rawValue)).compactMap { way in
                lies(folder.appendingPathComponent(Panorama.decidedName(as: way))).map {
                    (Shot.mergedName(in: folder, as: way), $0.width, $0.height, $0.place)
                }
            }
        }
    }

    /// The panorama in `folder`, merged already, merged again as another projection, beside the first merge and never
    /// in its place: `merged_<the folder>-flat.dng`, and what it decided in `merge-flat.json`. An edit made on the first
    /// stays on it, and what a server was sent stays what it is.
    ///
    /// Where the frames look, their lens, their exposures, colours and tones hang on no projection: they are the first
    /// merge's (`Decided`), and only the seams are cut anew and the frames made to meet along them, so that this is, to
    /// the byte, the picture a merge from the beginning would make. It is made from the beginning where the first merge
    /// was another method's, or did not write all this needs. Throws `Unfit` where `projection` would leave out most of it.
    public static func again(_ folder: URL, as projection: Projection, maxPixels: Int = 150_000_000, budget: Int = 120_000_000,
                             ingest: Picture.Ingester? = nil,
                             progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Outcome {
        try fits(outlines(Panorama.read(folder)), projection)
        var developed = try develop(folder, budget: budget, ingest: ingest, progress: progress)
        developed.url = folder.appendingPathComponent(Shot.mergedName(in: folder, as: projection.rawValue))
        var outcome: Outcome
        if let decided = Decided.read(folder), let solved = solved(developed, by: decided) {
            outcome = try draw(solved, reference: opens(developed.frames), plan: {
                panoramaPlan($0, as: projection, focal: $0[0].camera.focal, maxPixels: maxPixels)
            }, asked: projection, url: developed.url, date: developed.taken, progress: progress,
               seamCells: decided.solution.seams == nil ? nil : 2_000_000, mapped: developed.mapped, meet: Meet.Options())
        } else {
            outcome = try panorama(developed, projection: projection, maxPixels: maxPixels, progress: progress)
        }
        keep(&outcome, in: folder, as: projection)
        return outcome
    }

    /// What `decided`'s merge had found before it cut its seams; nil where it is another method's, of other frames, or
    /// does not say how its frames were before they were made to meet.
    static func solved(_ developed: Developed, by decided: Decided) -> Solved? {
        guard let unmet = decided.unmet, unmet.count == developed.frames.count,
              unmet.allSatisfy({ $0.isEmpty || $0.count % 2 == 0 && Warp.side(of: $0.count / 2) != nil }),
              case (var frames, let photometric)? = try? placed(developed, as: decided) else { return nil }
        for (i, w) in unmet.enumerated() {
            frames[i].warp = w.isEmpty ? nil : Warp(width: Double(frames[i].picture.width), height: Double(frames[i].picture.height),
                                                    dx: Array(w[..<(w.count / 2)]), dy: Array(w[(w.count / 2)...]))
        }
        // The notes up to the seams: the others are of the picture it drew.
        let after = ["seams cut on", "frames met at", "frames not moved", "asked for: ", "beyond its edges: ", "method: "]
        let notes = Array(decided.notes.prefix { note in !after.contains { note.hasPrefix($0) } })
        return Solved(frames: frames, photometric: photometric, root: decided.solution.root, notes: notes)
    }
}
