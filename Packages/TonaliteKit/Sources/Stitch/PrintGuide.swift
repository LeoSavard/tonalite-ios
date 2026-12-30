// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where to take each close-up of a paper print, and where the camera is over it now (docs/PRINT.md, "Taking one").
// A panorama's guide places its points by how the phone turns (Still's PanoramaGuide). Over a print the phone moves
// and does not turn, so its motion says nothing: the camera's own picture does. The first photo is of the whole
// print; every picture after it (a photo taken, or a small frame of the preview) is found on that first one by the
// details they share, as a print's photos are placed (PrintSolve), and its outline there is where the camera is.
// The first close-up found gives the grid: rows and columns of points over the first photo, a third of a close-up
// between two of them. Plain Swift, tested on Linux.

import Foundation
import Still

public struct PrintGuide: Sendable {
    /// A place on the first photo, 0 to 1 across it and down it.
    public struct Place: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }
    }

    /// A point of the grid: where a close-up's middle should be, and whether one was taken there.
    public struct Spot: Sendable, Equatable {
        public var at: Place
        public var taken = false
    }

    /// A picture found on the first photo.
    public struct Found: Sendable {
        /// Its four corners there, from its top left, clockwise.
        public var corners: [Place]
        public var middle: Place
        /// How many times larger the print is in it than in the first photo.
        public var closer: Double
        /// The details that agree.
        public var agree: Int
        /// The first photo's places to the picture's, 0 to 1 across it and down it: row-major 3 × 3.
        var back: [Double]?

        /// Where a place of the first photo is in the picture, 0 to 1 across it and down it (outside that, off the
        /// picture); nil where it is behind the camera.
        public func inPicture(_ place: Place) -> Place? {
            guard let back else { return nil }
            let z = back[6] * place.x + back[7] * place.y + back[8]
            guard z * back[8] > 0 else { return nil }
            let p = PrintSolve.apply(back, (place.x, place.y))
            return Place(x: p.0, y: p.1)
        }
    }

    /// How much of a close-up its neighbours share with it, each way: a third, and a little for a hand's aim.
    public static let overlap = 0.4
    /// The margin of the first photo no point is put in: what lies around the print.
    public static let margin = 0.04

    public private(set) var spots: [Spot] = []
    public private(set) var columns = 0
    public private(set) var rows = 0
    let width: Int
    let height: Int
    let focal: Double
    /// The first photo's details at three sizes: a close-up shows them two to four times larger.
    let details: [Details]

    /// `overview`: the first photo, of the whole print.
    public init(overview: Frame) {
        (width, height, focal) = (overview.picture.width, overview.picture.height, overview.camera.focal)
        let long = Double(max(width, height))
        details = [1600.0, 1130, 800].map { size in
            Details.of(overview, angle: max(overview.levels.first?.scale ?? 1, long / size) * overview.pixelAngle, most: 1500)
        }
    }

    /// Where `picture` (a close-up, or a frame of the preview: 400 pixels long is enough) is on the first photo; nil
    /// where too few details agree to say.
    public func find(_ picture: Frame) -> Found? {
        let long = Double(max(picture.picture.width, picture.picture.height))
        let angle = max(picture.levels.first?.scale ?? 1, long / 420) * picture.pixelAngle
        let own = Details.of(picture, angle: angle, most: 500)
        guard own.count >= 16 else { return nil }
        var best: (kept: [PrintSolve.Match], map: [Double])?
        for d in details {
            let matches: [PrintSolve.Match] = Details.shared(own, d).map { p in
                let (u, v) = (own.rays[p.0], d.rays[p.1])
                return ((u.0 / u.2, u.1 / u.2), (v.0 / v.2, v.1 / v.2))
            }
            // A pixel of the picture is several of the first photo's angle: loose by the picture's own.
            if let kept = PrintSolve.agreeing(matches, near: 4 * angle, tries: 300), kept.kept.count > (best?.kept.count ?? 15) { best = kept }
        }
        guard let best else { return nil }
        let (w, h) = (Double(picture.picture.width), Double(picture.picture.height)), c = picture.camera
        func place(_ x: Double, _ y: Double) -> Place {
            let p = PrintSolve.apply(best.map, ((x - c.cx) / c.focal, (y - c.cy) / c.focal))
            return Place(x: (p.0 * focal + Double(width) / 2) / Double(width), y: (p.1 * focal + Double(height) / 2) / Double(height))
        }
        let corners = [place(0, 0), place(w, 0), place(w, h), place(0, h)]
        // The picture's width on the first photo, in parts of that photo's: the smaller, the closer.
        let across = ((corners[1].x - corners[0].x) * Double(width), (corners[1].y - corners[0].y) * Double(height))
        let span = (across.0 * across.0 + across.1 * across.1).squareRoot() / Double(width)
        guard span > 0.05, span < 1.5 else { return nil }
        // Its angle of view against the first photo's, for lenses that differ.
        let closer = (w / c.focal) / (Double(width) / focal) / span
        var found = Found(corners: corners, middle: place(w / 2, h / 2), closer: closer, agree: best.kept.count)
        found.back = PrintSolve.map(corners.map { ($0.x, $0.y) }, [(0, 0), (1, 0), (1, 1), (0, 1)])
        return found
    }

    /// The grid for close-ups like `found`: points over the first photo, `overlap` of a close-up shared between two.
    /// Asked again (the hand came nearer), the points taken are kept where they still are points.
    public mutating func plan(for found: Found) {
        func length(_ a: Place, _ b: Place) -> Double { ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot() }
        // The close-up's own width and height on the first photo, whichever way the phone is held.
        let sides = (length(found.corners[0], found.corners[1]), length(found.corners[1], found.corners[2]))
        let level = abs(found.corners[1].x - found.corners[0].x) >= abs(found.corners[1].y - found.corners[0].y)
        let (seenAcross, seenDown) = level ? (sides.0, sides.1) : (sides.1, sides.0)
        func count(_ seen: Double) -> Int {
            let room = 1 - 2 * PrintGuide.margin
            guard seen < room else { return 1 }
            return max(2, Int(((room - seen) / (seen * (1 - PrintGuide.overlap))).rounded(.up)) + 1)
        }
        let (c, r) = (min(12, count(seenAcross)), min(12, count(seenDown)))
        let before = spots.filter(\.taken).map(\.at)
        (columns, rows) = (c, r)
        spots = []
        let m = PrintGuide.margin
        for j in 0..<r {
            for i in 0..<c {
                // The outermost close-ups reach the margin; the others are spread between.
                func along(_ k: Int, _ n: Int, _ seen: Double) -> Double {
                    n == 1 ? 0.5 : m + seen / 2 + (1 - 2 * m - seen) * Double(k) / Double(n - 1)
                }
                spots.append(Spot(at: Place(x: along(i, c, min(seenAcross, 1 - 2 * m)), y: along(j, r, min(seenDown, 1 - 2 * m)))))
            }
        }
        for p in before { took(at: p) }
    }

    /// The point nearest `place`, if one is within half a step of it.
    public func nearest(_ place: Place) -> Int? {
        guard !spots.isEmpty else { return nil }
        let reach = 0.5 * max(columns > 1 ? (1 - 2 * PrintGuide.margin) / Double(columns) : 1, rows > 1 ? (1 - 2 * PrintGuide.margin) / Double(rows) : 1)
        var best: (Int, Double)?
        for (k, s) in spots.enumerated() {
            let d = max(abs(s.at.x - place.x), abs(s.at.y - place.y))
            if d < (best?.1 ?? reach) { best = (k, d) }
        }
        return best?.0
    }

    /// A close-up was taken with its middle at `place`.
    public mutating func took(at place: Place) {
        if let k = nearest(place) { spots[k].taken = true }
    }

    /// The point to take next: along the rows, back and forth, the first not taken; nil when all are.
    public var next: Int? {
        for j in 0..<rows {
            for step in 0..<columns {
                let k = j * columns + (j % 2 == 0 ? step : columns - 1 - step)
                if !spots[k].taken { return k }
            }
        }
        return nil
    }

    /// The points not taken that have taken ones on both sides in their row or their column: left out.
    public var holes: [Int] {
        spots.indices.filter { k in
            guard !spots[k].taken else { return false }
            let (i, j) = (k % columns, k / columns)
            let row = (0..<columns).filter { spots[j * columns + $0].taken }, column = (0..<rows).filter { spots[$0 * columns + i].taken }
            return (row.contains { $0 < i } && row.contains { $0 > i }) || (column.contains { $0 < j } && column.contains { $0 > j })
        }
    }
}
