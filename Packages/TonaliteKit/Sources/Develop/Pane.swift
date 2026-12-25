// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama seen from where it was taken (docs/PANORAMA.md, "Looking around"), and the crop made there: a pane of
// glass held between the camera and the scene, of which what lies outside is cropped.
//
// A cylinder or a sphere bends the scene's straight lines: a rectangle cropped out of one is bent too. What is seen
// through a pane is the scene as a camera there would draw it. A flat pane keeps every straight line straight; past
// some 110° across it would stretch its sides out of shape, so a wider one curves around the viewer, as the panorama
// itself does, only nearer: from side to side before a cylinder, and up and down as well before a sphere. Side to side
// its curve is the Pannini projection (T. K. Sharpless, B. Postle, D. M. German, "Pannini: A New Projection for
// Rendering Wide Angle Perspective Images", 2010): a cylinder around the camera drawn as seen from up to its own radius
// behind it; verticals, and every line toward the middle, stay straight however wide it is. Both ways it is the same of
// a sphere: flat, then ever nearer to the stereographic projection, which keeps the shape of every small thing.
//
// Three frames, in the order a renderer goes through them: the *pane*, (u, v) in 0…1, which is the picture the rest
// of `Geometry` (crop, straighten, keystone, turns) works on; the *direction* it is seen in, x to the right, y down
// and z ahead of the panorama's middle; the *picture*, the decoded panorama, (u, v) in 0…1. Plain Swift, so it tests
// on Linux; the shaders (Present.metal, Warp.metal) do the same with `Pane.Map`'s numbers.

import ColorScience
import Foundation

/// How a panorama lies around the camera: what its left, top, right and bottom edges are in its projection's own
/// units (a plan's, `Stitch.Plan`: focal lengths from the panorama's middle; radians, across, on a cylinder and
/// both ways on a sphere).
public struct Surround: Codable, Sendable, Hashable {
    public enum Projection: String, Codable, Sendable, CaseIterable {
        case flat, cylinder, sphere
    }

    public var projection: Projection
    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double

    public init(projection: Projection, left: Double, top: Double, right: Double, bottom: Double) {
        self.projection = projection
        (self.left, self.top, self.right, self.bottom) = (left, top, right, bottom)
    }

    /// Of a merge's plan: a picture of `width` by `height` pixels, `focal` of them to a unit, whose middle is at
    /// `origin`. nil for numbers no plan has.
    public init?(projection: Projection, focal: Double, origin: SIMD2<Double>, width: Int, height: Int) {
        guard focal.isFinite, focal > 0, origin.x.isFinite, origin.y.isFinite, width > 0, height > 0 else { return nil }
        self.init(projection: projection, left: -origin.x / focal, top: -origin.y / focal,
                  right: (Double(width) - origin.x) / focal, bottom: (Double(height) - origin.y) / focal)
    }

    public var width: Double { right - left }
    public var height: Double { bottom - top }

    /// Goes all the way round (to a pixel or so): what leaves by one side comes in by the other.
    public var isRound: Bool { projection != .flat && width > 2 * .pi - 0.002 }

    /// How far it goes across, degrees.
    public var degreesAcross: Double {
        let a = projection == .flat ? atan(right) - atan(left) : min(width, 2 * .pi)
        return a * 180 / .pi
    }

    /// The direction a point of the picture (0…1) is seen in; not of length one.
    public func direction(_ p: SIMD2<Double>) -> SIMD3<Double> {
        let x = left + p.x * width, y = top + p.y * height
        return switch projection {
        case .flat: SIMD3(x, y, 1)
        case .cylinder: SIMD3(sin(x), y, cos(x))
        case .sphere: SIMD3(sin(x) * cos(y), sin(y), cos(x) * cos(y))
        }
    }

    /// Where in the picture (0…1 within it) a direction is; nil behind a flat one, and straight up or down on a
    /// cylinder.
    public func point(_ d: SIMD3<Double>) -> SIMD2<Double>? {
        var x: Double, y: Double
        let across = (d.x * d.x + d.z * d.z).squareRoot()
        switch projection {
        case .flat:
            guard d.z > 1e-9 else { return nil }
            return SIMD2((d.x / d.z - left) / width, (d.y / d.z - top) / height)
        case .cylinder:
            guard across > 1e-9 else { return nil }
            (x, y) = (atan2(d.x, d.z), d.y / across)
        case .sphere:
            (x, y) = (atan2(d.x, d.z), atan2(d.y, across))
        }
        // The turn that brings it nearest the picture's middle.
        let middle = (left + right) / 2
        x -= ((x - middle) / (2 * .pi)).rounded() * 2 * .pi
        var u = (x - left) / width
        if isRound { u = min(max(u, 0), 1) }
        y = (y - top) / height
        return SIMD2(u, y)
    }
}

/// The pane: where it stands before the camera, and how much of the scene it covers. Angles in degrees.
public struct Pane: Codable, Sendable, Hashable {
    /// How the picture it is held before lies around the camera.
    public var around: Surround
    /// Where its middle is, to the right of the panorama's.
    public var yaw: Double
    /// How much it covers from side to side.
    public var across: Double
    /// How far above the horizon its top and bottom edges are, at its middle; below is negative.
    public var top: Double
    public var bottom: Double
    /// Its curve, 0 (flat: every straight line stays straight) to 100; nil lets its width say (`curve`).
    public var arc: Double?
    /// How far it leans back, looking up; nil keeps it upright, so that verticals stay parallel, for as long as
    /// what it covers allows (`lean`).
    public var tilt: Double?

    public init(around: Surround, yaw: Double, across: Double, top: Double, bottom: Double, arc: Double? = nil, tilt: Double? = nil) {
        self.around = around
        (self.yaw, self.across, self.top, self.bottom) = (yaw, across, top, bottom)
        (self.arc, self.tilt) = (arc, tilt)
    }

    /// Flat up to this much to either side, and all of its curve at `curvedFrom`.
    public static let flatTo = 55.0
    public static let curvedFrom = 95.0
    /// The most it covers to either side of its middle, flat, and what all of its curve adds.
    public static let mostFlat = 70.0
    public static let mostCurved = 35.0
    /// Upright, it goes no further up or down than this; past it, it leans.
    public static let uprightTo = 50.0
    /// What all of a curve up and down adds to that: a bowl stretches no more at 90° than a flat pane at 45°.
    public static let curvedUprightBy = 40.0
    /// The least it covers, either way.
    public static let least = 4.0
    /// The longest side a texture has.
    public static let longestSide = 16384

    /// Whether it curves up and down as it does from side to side: before a sphere, which does.
    public var curvesBothWays: Bool { around.projection == .sphere }

    /// Its curve, 0…1: the one set, or the one what it covers asks for, the way or ways it curves.
    public var curve: Double {
        if let arc { return min(max(arc / 100, 0), 1) }
        let spread = curvesBothWays ? max(across, top - bottom) : across
        let t = min(max((spread / 2 - Self.flatTo) / (Self.curvedFrom - Self.flatTo), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// How far it leans back, degrees: the tilt set, or as little as keeps both of its edges within `uprightTo`, or
    /// further where its curve goes up and down too.
    public var lean: Double {
        if let tilt { return tilt }
        let reach = Self.uprightTo + (curvesBothWays ? Self.curvedUprightBy * curve : 0)
        let (least, most) = (top - reach, bottom + reach)
        if least > most { return (top + bottom) / 2 }
        return min(max(0, least), most)
    }

    /// Its middle, above the horizon.
    public var middle: Double { (top + bottom) / 2 }

    /// Everything about it a renderer or a gesture asks for, worked out once.
    public var map: Map { Map(self) }

    /// Its width over its height.
    public var aspect: Double { let m = map; return m.size.x / m.size.y }

    /// The most it covers above or below where it faces.
    private var mostHigh: Double { Self.mostFlat + (curvesBothWays ? Self.mostCurved * curve : 0) }

    /// Whether it is a pane at all: angles a curve like its own can cover.
    public var isSound: Bool {
        let (p, half, high) = (lean, across / 2, mostHigh)
        return [yaw, across, top, bottom, p].allSatisfy(\.isFinite) && around.width > 0 && around.height > 0
            && across >= Self.least - 1e-9 && top - bottom >= Self.least - 1e-9
            && half <= Self.mostFlat + Self.mostCurved * curve + 1e-9
            && top - p <= high + 1e-9 && p - bottom <= high + 1e-9
    }

    /// The size of what is seen through it, for a picture of `size` pixels: as many to a degree at its middle as the
    /// picture has, but never more pixels than the picture nor a side longer than a texture holds.
    public func pixels(_ size: SIMD2<Int>) -> SIMD2<Int> {
        let m = map
        let focal = Double(size.x) / around.width
        let (w, h) = (m.size.x * focal, m.size.y * focal)
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return SIMD2(1, 1) }
        let k = min(1, (Double(size.x) * Double(size.y) / (w * h)).squareRoot(), Double(Self.longestSide) / max(w, h))
        return SIMD2(max(1, Int((w * k).rounded())), max(1, Int((h * k).rounded())))
    }

    /// A pane as a renderer reads it.
    public struct Map: Sendable, Equatable {
        public var around: Surround
        /// The pane's own axes (right, down, ahead) → the panorama's.
        public var turn: Matrix3
        public var curve: Double
        /// Whether it curves up and down too.
        public var bothWays: Bool
        /// Its top-left corner and its size, on a pane at distance one.
        public var corner: SIMD2<Double>
        public var size: SIMD2<Double>

        init(_ pane: Pane) {
            around = pane.around
            curve = pane.curve
            bothWays = pane.curvesBothWays
            let r = Double.pi / 180
            let (sy, cy, sp, cp) = (sin(pane.yaw * r), cos(pane.yaw * r), sin(pane.lean * r), cos(pane.lean * r))
            turn = Matrix3(columns: SIMD3(cy, 0, -sy), SIMD3(sy * sp, cp, cy * sp), SIMD3(sy * cp, -sp, cy * cp))
            let half = Self.across(pane.across / 2 * r, curve)
            let (up, down) = ((pane.top - pane.lean) * r, (pane.bottom - pane.lean) * r)
            let (t, b) = bothWays ? (-Self.across(up, curve), -Self.across(down, curve)) : (-tan(up), -tan(down))
            corner = SIMD2(-half, t)
            size = SIMD2(2 * half, b - t)
        }

        /// How far from its middle a pane curved by `d` shows what is `a` radians to the side.
        static func across(_ a: Double, _ d: Double) -> Double { (d + 1) * sin(a) / (d + cos(a)) }

        /// The angle's cosine `across` is the way back from, by the square of how far from the middle, over (d + 1)².
        private static func cosine(_ k: Double, _ d: Double) -> Double {
            (-k * d + max(0, k * k * d * d - (k + 1) * (k * d * d - 1)).squareRoot()) / (k + 1)
        }

        /// How far to the right of where it faces, and how far below, the point `p` is on the lines through there:
        /// degrees.
        func angles(_ p: SIMD2<Double>) -> SIMD2<Double> {
            func angle(_ v: Double, _ d: Double) -> Double {
                let u = v / (d + 1), c = Self.cosine(u * u, d)
                return atan2(u * (d + c), c) * 180 / .pi
            }
            return SIMD2(angle(corner.x + p.x * size.x, curve), angle(corner.y + p.y * size.y, bothWays ? curve : 0))
        }

        /// The direction seen through the pane's point `p`, 0…1 across and down (and past its edges).
        public func direction(_ p: SIMD2<Double>) -> SIMD3<Double> {
            let (x, y, d) = (corner.x + p.x * size.x, corner.y + p.y * size.y, curve)
            let c = Self.cosine((bothWays ? x * x + y * y : x * x) / ((d + 1) * (d + 1)), d)
            let s = (d + 1) / (d + c)
            return turn * SIMD3(x / s, y / s, c)
        }

        /// Where on the pane a direction is seen, 0…1 on it; nil for one it does not face.
        public func point(_ d: SIMD3<Double>) -> SIMD2<Double>? {
            let l = turn.transposed * d
            let across = (l.x * l.x + (bothWays ? l.y * l.y : 0) + l.z * l.z).squareRoot()
            guard across > 1e-12, curve + l.z / across > 1e-6 else { return nil }
            let s = (curve + 1) / (curve + l.z / across)
            return SIMD2((s * l.x / across - corner.x) / size.x, (s * l.y / across - corner.y) / size.y)
        }

        /// The panorama's point (0…1 within it) seen through the pane's.
        public func toPicture(_ p: SIMD2<Double>) -> SIMD2<Double>? { around.point(direction(p)) }

        /// The pane's point the panorama's is seen through.
        public func fromPicture(_ p: SIMD2<Double>) -> SIMD2<Double>? { point(around.direction(p)) }

        /// What a renderer is given, as floats: the turn's three columns, the pane's corner and size, the picture's
        /// left and top and one over its width and height, then its projection (0 flat, 1 cylinder, 2 sphere, before
        /// which the pane curves both ways),
        /// whether it goes all the way round, the middle a turn is brought nearest to, and the curve.
        public var numbers: [Float] {
            let c = turn.transposed.rows
            let kind: Double = switch around.projection {
            case .flat: 0
            case .cylinder: 1
            case .sphere: 2
            }
            return [c.0.x, c.0.y, c.0.z, 0, c.1.x, c.1.y, c.1.z, 0, c.2.x, c.2.y, c.2.z, 0,
                    corner.x, corner.y, size.x, size.y,
                    around.left, around.top, 1 / around.width, 1 / around.height,
                    kind, around.isRound ? 1 : 0, (around.left + around.right) / 2, curve].map(Float.init)
        }
    }
}

// MARK: Looking around

extension Pane {
    /// What someone standing where the panorama was taken sees, looking `yaw` to the right and `pitch` up: a flat
    /// view, `height` degrees from top to bottom, `aspect` wide for its height.
    public static func view(_ around: Surround, yaw: Double, pitch: Double, height: Double, aspect: Double) -> Pane {
        let half = tan(height / 2 * .pi / 180) * aspect
        return Pane(around: around, yaw: yaw, across: 2 * atan(half) * 180 / .pi, top: pitch + height / 2,
                    bottom: pitch - height / 2, arc: 0, tilt: pitch)
    }
}

/// Someone looking around a panorama: where, and how wide. Kept in what the picture covers.
public struct Gaze: Equatable, Sendable {
    public var yaw = 0.0
    public var pitch = 0.0
    /// What the view's longer side covers, degrees.
    public var field = 75.0

    public init(yaw: Double = 0, pitch: Double = 0, field: Double = 75) {
        (self.yaw, self.pitch, self.field) = (yaw, pitch, field)
    }

    public static let fields = 12.0...110.0

    /// The view, `aspect` wide for its height.
    public func pane(_ around: Surround, aspect: Double) -> Pane {
        let long = field / 2 * .pi / 180
        let height = aspect > 1 ? 2 * atan(tan(long) / aspect) * 180 / .pi : field
        return .view(around, yaw: yaw, pitch: pitch, height: height, aspect: aspect)
    }

    /// Turned by a finger that moved by `d` (shares of the view, `aspect` wide for its height): what was under it
    /// stays under it, near the middle.
    public func dragged(by d: SIMD2<Double>, _ around: Surround, aspect: Double) -> Gaze {
        let m = pane(around, aspect: aspect).map
        var out = self
        out.yaw -= atan(d.x * m.size.x) * 180 / .pi / max(0.2, cos(pitch * .pi / 180))
        out.pitch += atan(d.y * m.size.y) * 180 / .pi
        return out.kept(around)
    }

    /// Zoomed by a pinch.
    public func zoomed(by magnification: Double, _ around: Surround) -> Gaze {
        var out = self
        let half = tan(field / 2 * .pi / 180) / max(magnification, 1e-3)
        out.field = min(max(2 * atan(half) * 180 / .pi, Self.fields.lowerBound), Self.fields.upperBound)
        return out.kept(around)
    }

    /// Looking at the picture, never past its edges.
    public func kept(_ around: Surround) -> Gaze {
        let r = Double.pi / 180
        var out = self
        var (left, right, up, down) = (around.left, around.right, -around.top, -around.bottom)
        if around.projection == .flat { (left, right) = (atan(left), atan(right)) }
        if around.projection != .sphere { (up, down) = (atan(up), atan(down)) }
        out.pitch = min(max(pitch, max(down / r, -90)), min(up / r, 90))
        let middle = (left + right) / 2 / r
        out.yaw -= ((yaw - middle) / 360).rounded() * 360
        if !around.isRound { out.yaw = min(max(out.yaw, left / r), right / r) }
        return out
    }
}

// MARK: The crop made there

extension Pane {
    /// What a finger takes a pane by: a corner, an edge (n is its top), or its middle, which moves it.
    public enum Grip: String, CaseIterable, Sendable {
        case nw, n, ne, e, se, s, sw, w, move
    }

    /// Where a grip is on the pane, 0…1.
    public static func place(of grip: Grip) -> SIMD2<Double> {
        switch grip {
        case .nw: SIMD2(0, 0)
        case .n: SIMD2(0.5, 0)
        case .ne: SIMD2(1, 0)
        case .e: SIMD2(1, 0.5)
        case .se: SIMD2(1, 1)
        case .s: SIMD2(0.5, 1)
        case .sw: SIMD2(0, 1)
        case .w: SIMD2(0, 0.5)
        case .move: SIMD2(0.5, 0.5)
        }
    }

    /// Whether everything seen through it is in the picture, or in the part of it `within` keeps.
    public func fits(within: Crop = Crop()) -> Bool {
        guard isSound else { return false }
        let m = map, slack = 1e-6
        func isIn(_ p: SIMD2<Double>) -> Bool {
            guard let q = m.toPicture(p) else { return false }
            return q.x >= within.left - slack && q.x <= within.right + slack && q.y >= within.top - slack && q.y <= within.bottom + slack
        }
        // Along its outline closely, and here and there inside: a ring of a panorama has no zenith.
        let n = 24
        for i in 0...n {
            let t = Double(i) / Double(n)
            guard isIn(SIMD2(t, 0)), isIn(SIMD2(t, 1)), isIn(SIMD2(0, t)), isIn(SIMD2(1, t)) else { return false }
        }
        for i in 1..<8 { for j in 1..<8 where !isIn(SIMD2(Double(i) / 8, Double(j) / 8)) { return false } }
        return true
    }

    /// This pane once a finger has taken it by `grip` from the direction `from` to the direction `to`: as far as the
    /// picture allows, and on along the picture's edge where it can go one way but not the other. `ratio`: as in
    /// `dragged`. This pane is in the picture; one that is not (the panorama merged again, smaller) goes anywhere.
    public func pulled(_ grip: Grip, from: SIMD3<Double>, to: SIMD3<Double>, ratio: Double = 0) -> Pane {
        let free = !fits()
        func furthest(_ start: Pane, _ part: Grip, _ to: SIMD3<Double>) -> Pane {
            if let whole = start.dragged(part, to: to, ratio: ratio), free ? whole.isSound : whole.fits() { return whole }
            if free { return start }
            func unit(_ v: SIMD3<Double>) -> SIMD3<Double> { v / (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot() }
            let (a, b) = (unit(from), unit(to))
            var lo = 0.0, hi = 1.0
            var best = start
            for _ in 0..<20 {
                let mid = (lo + hi) / 2
                if let p = start.dragged(part, to: a + (b - a) * mid, ratio: ratio), p.fits() { (lo, best) = (mid, p) } else { hi = mid }
            }
            return best
        }
        switch grip {
        case .move:
            let out = furthest(self, .move, to)
            // Then sideways alone, and up or down alone, from where it stopped.
            func at(_ side: SIMD3<Double>, _ up: SIMD3<Double>) -> SIMD3<Double> {
                let across = (side.x * side.x + side.z * side.z).squareRoot(), over = (up.x * up.x + up.z * up.z).squareRoot()
                return SIMD3(side.x / max(across, 1e-9) * over, up.y, side.z / max(across, 1e-9) * over)
            }
            func slid(_ p: Pane, sideways: Bool) -> Pane {
                let here = p.aim
                let there = sideways ? at(to, here) : at(here, to)
                if let whole = p.dragged(.move, to: there, ratio: ratio), whole.fits() { return whole }
                var lo = 0.0, hi = 1.0
                var best = p
                for _ in 0..<20 {
                    let mid = (lo + hi) / 2
                    if let q = p.dragged(.move, to: here + (there - here) * mid, ratio: ratio), q.fits() { (lo, best) = (mid, q) } else { hi = mid }
                }
                return best
            }
            return free ? out : slid(slid(out, sideways: true), sideways: false)
        case .nw, .ne, .sw, .se:
            guard ratio == 0 else { return furthest(self, grip, to) }
            // Free, a corner is its two edges, and one that has to stop doesn't stop the other.
            let sideways: Grip = grip == .ne || grip == .se ? .e : .w, upward: Grip = grip == .nw || grip == .ne ? .n : .s
            return furthest(furthest(self, sideways, to), upward, to)
        default:
            return furthest(self, grip, to)
        }
    }

    /// The direction of its middle: straight ahead of it, halfway between its edges.
    public var aim: SIMD3<Double> {
        let r = Double.pi / 180
        return SIMD3(sin(yaw * r) * cos(middle * r), -sin(middle * r), cos(yaw * r) * cos(middle * r))
    }

    /// The pane a finger asks for that has taken this one by `grip` to the direction `d`: the edge or corner across
    /// from it stays where it is. `ratio`, its width over its height, where that is held to one (0: free). nil for a
    /// direction it does not face. Not checked against the picture (`pulled`).
    public func dragged(_ grip: Grip, to d: SIMD3<Double>, ratio: Double = 0) -> Pane? {
        let deg = 180 / Double.pi, m = map
        var out = self
        if grip == .move {
            let up = atan2(-d.y, (d.x * d.x + d.z * d.z).squareRoot()) * deg - middle
            out.yaw = atan2(d.x, d.z) * deg
            (out.top, out.bottom) = (top + up, bottom + up)
            // The same angles, elsewhere; the same shape, where that is held.
            return ratio > 0 ? out.with(spread: out.across, ratio: ratio) : out
        }
        guard let q = m.point(d) else { return nil }
        let name = grip.rawValue
        let most = 2 * (Self.mostFlat + Self.mostCurved * (arc.map { min(max($0 / 100, 0), 1) } ?? 1))
        // What stays: the middle of the edge across from it, or the corner; how far to the side that is.
        let g = Self.place(of: grip), anchor = SIMD2(1 - g.x, 1 - g.y)
        func side(_ p: Pane) -> Double {
            let a = p.map.direction(anchor)
            return atan2(a.x, a.z) * deg
        }
        let stays = side(self)
        /// `p` with its finger's edges where the finger is on it, at `q`, and the side across from it where it was.
        func reached(_ p: Pane, _ m: Map, _ q: SIMD2<Double>) -> Pane {
            var out = p
            let at = m.angles(q)
            if name.contains("e") { out.across = min(max(p.across / 2 + at.x, Self.least), most) }
            if name.contains("w") { out.across = min(max(p.across / 2 - at.x, Self.least), most) }
            if name.contains("n") { out.top = max(p.lean - at.y, bottom + Self.least) }
            if name.contains("s") { out.bottom = min(p.lean - at.y, top - Self.least) }
            return out
        }
        func held(_ p: Pane) -> Pane {
            var out = p
            guard name.contains("e") || name.contains("w") else { return out }
            let off = stays - side(p)
            out.yaw += off - (off / 360).rounded() * 360
            return out
        }
        out = reached(self, m, q)
        if ratio > 0 {
            switch grip {
            case .e, .w: out = out.with(spread: out.across, ratio: ratio)
            case .n, .s: out.across = out.across { $0.x < $0.y * ratio }
            default:
                // The larger of the two sizes the finger asks for, from the corner across.
                let size = out.map.size, wide = max(size.x, size.y * ratio)
                out.across = out.across { $0.x < wide }
                if name.contains("n") { out.top = out.edge(ratio, from: bottom, up: 1) } else { out.bottom = out.edge(ratio, from: top, up: -1) }
            }
            return held(out)
        }
        out = held(out)
        // On a bowl what is a level or an upright moves as the bowl turns: its edges are brought to the finger again.
        if curvesBothWays {
            for _ in 0..<6 {
                let n = out.map
                guard let at = n.point(d) else { break }
                out = held(reached(out, n, at))
            }
        }
        return out
    }

    /// The most a pane like this one covers from side to side whose size is still one that `isLess`.
    private func across(_ isLess: (SIMD2<Double>) -> Bool) -> Double {
        var p = self
        var lo = 0.0, hi = 2 * (Self.mostFlat + Self.mostCurved)
        for _ in 0..<48 {
            p.across = (lo + hi) / 2
            if p.across / 2 <= Self.mostFlat + Self.mostCurved * p.curve, isLess(p.map.size) { lo = p.across } else { hi = p.across }
        }
        return (lo + hi) / 2
    }

    /// The most a pane could cover above or below where it faces, whatever its curve.
    private var highest: Double { Self.mostFlat + (curvesBothWays ? Self.mostCurved : 0) }

    /// Where its other edge is for it to be `ratio` wide for its height with one at `fixed`, that way up from it.
    private func edge(_ ratio: Double, from fixed: Double, up: Double) -> Double {
        var p = self
        var lo = 0.0, hi = 2 * highest
        for _ in 0..<48 {
            let mid = (lo + hi) / 2
            (p.top, p.bottom) = up > 0 ? (fixed + mid, fixed) : (fixed, fixed - mid)
            let size = p.map.size
            if size.y * ratio < size.x { lo = mid } else { hi = mid }
        }
        return fixed + up * (lo + hi) / 2
    }

    /// This pane, `spread` from side to side and as high as `ratio` makes it, about its own middle.
    private func with(spread: Double, ratio: Double) -> Pane {
        var out = self
        out.across = spread
        var lo = 0.0, hi = highest
        for _ in 0..<48 {
            let mid = (lo + hi) / 2
            (out.top, out.bottom) = (middle + mid, middle - mid)
            let size = out.map.size
            if size.y * ratio < size.x { lo = mid } else { hi = mid }
        }
        return out
    }

    /// This pane in another shape, `ratio` wide for its height: as large, about the same middle, and smaller where
    /// the picture doesn't reach.
    public func shaped(_ ratio: Double, within: Crop = Crop()) -> Pane {
        guard ratio > 0 else { return self }
        let size = map.size
        let wide = (size.x * size.y * ratio).squareRoot()
        // Its curve goes by its height too, before a sphere: the width is found with the height that goes with it.
        var start = self
        var whole = with(spread: across { $0.x < wide }, ratio: ratio)
        for _ in 0..<(curvesBothWays && arc == nil ? 8 : 0) {
            (start.top, start.bottom) = (whole.top, whole.bottom)
            whole = with(spread: start.across { $0.x < wide }, ratio: ratio)
        }
        return whole.shrunk(ratio: ratio, within: within) ?? whole
    }

    /// The first pane someone gets who asks for one while they look through `look`: three quarters of what they
    /// see, where they look, in the picture, and in the part of it that is `whole` where there is one; near an edge,
    /// further in where it has room. nil where the picture has no room for any.
    public static func placed(in look: Pane, ratio: Double = 0, whole: Crop? = nil) -> Pane? {
        let around = look.around, half = (look.top - look.bottom) * 0.375
        var asked = Pane(around: around, yaw: look.yaw, across: look.across * 0.75, top: look.middle + half, bottom: look.middle - half)
        if ratio > 0 { asked = asked.with(spread: asked.across, ratio: ratio) }
        for keep in [whole, Crop()].compactMap({ $0 }) {
            let round = around.isRound && keep.left < 1e-6 && keep.right > 1 - 1e-6
            let at = around.point(asked.aim) ?? keep.center
            var best: Pane?
            for inset in [0.1, 0.2, 0.3, 0.4, 0.5] {
                let (mx, my) = (keep.width * inset, keep.height * inset)
                let to = SIMD2(round ? at.x : min(max(at.x, keep.left + mx), keep.right - mx), min(max(at.y, keep.top + my), keep.bottom - my))
                let moved = to == at ? asked : asked.dragged(.move, to: around.direction(to), ratio: ratio) ?? asked
                guard let found = moved.shrunk(ratio: ratio, within: keep) else { continue }
                if found.across > asked.across * 0.6 { return found }
                if found.across > best?.across ?? 0 { best = found }
            }
            if let best { return best }
        }
        return nil
    }

    /// This pane, or as much of it about its middle as is in the picture; nil where not even a little is.
    func shrunk(ratio: Double, within: Crop) -> Pane? {
        if fits(within: within) { return self }
        let half = (top - bottom) / 2
        var lo = 0.0, hi = 1.0
        var best: Pane?
        for _ in 0..<24 {
            let k = (lo + hi) / 2
            var q = self
            (q.across, q.top, q.bottom) = (across * k, middle + half * k, middle - half * k)
            if ratio > 0 { q = q.with(spread: across * k, ratio: ratio) }
            // Too little to be a pane is not too much for the picture.
            if q.fits(within: within) { (lo, best) = (k, q) } else if q.across < Self.least || q.top - q.bottom < Self.least { lo = k } else { hi = k }
        }
        return best
    }
}

// MARK: Drawing it over the view

extension Pane.Map {
    /// Points along a line on this pane, as directions.
    public func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>, steps: Int = 24) -> [SIMD3<Double>] {
        (0...steps).map { direction(a + (b - a) * (Double($0) / Double(steps))) }
    }

    /// This pane's outline as directions, clockwise from its top-left corner; the last point is not the first again.
    public func outline(steps: Int = 24) -> [SIMD3<Double>] {
        let c = [SIMD2(0.0, 0.0), SIMD2(1.0, 0.0), SIMD2(1.0, 1.0), SIMD2(0.0, 1.0)]
        return (0..<4).flatMap { line(c[$0], c[($0 + 1) % 4], steps: steps).dropLast() }
    }

    /// How far ahead, for its length, a direction has to be to be drawn on a flat view: behind it nothing is.
    private static let ahead = 0.02

    private func local(_ d: SIMD3<Double>) -> SIMD3<Double> {
        let l = turn.transposed * d
        return l / max((l.x * l.x + l.y * l.y + l.z * l.z).squareRoot(), 1e-12)
    }

    private func place(_ l: SIMD3<Double>) -> SIMD2<Double> {
        SIMD2((l.x / l.z - corner.x) / size.x, (l.y / l.z - corner.y) / size.y)
    }

    private func crossing(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        a + (b - a) * ((Self.ahead - a.z) / (b.z - a.z))
    }

    /// A closed outline as this flat view shows it (0…1 on the view, and past it), cut where it goes behind; empty
    /// when all of it is behind.
    public func shown(outline: [SIMD3<Double>]) -> [SIMD2<Double>] {
        let l = outline.map(local)
        var out: [SIMD2<Double>] = []
        for i in l.indices {
            let (a, b) = (l[i], l[(i + 1) % l.count])
            if a.z >= Self.ahead { out.append(place(a)) }
            if (a.z >= Self.ahead) != (b.z >= Self.ahead) { out.append(place(crossing(a, b))) }
        }
        return out.count > 2 ? out : []
    }

    /// An open line as this flat view shows it: its pieces ahead of the viewer.
    public func shown(line: [SIMD3<Double>]) -> [[SIMD2<Double>]] {
        let l = line.map(local)
        var out: [[SIMD2<Double>]] = [], piece: [SIMD2<Double>] = []
        for (i, b) in l.enumerated() {
            if i > 0, (l[i - 1].z >= Self.ahead) != (b.z >= Self.ahead) { piece.append(place(crossing(l[i - 1], b))) }
            if b.z >= Self.ahead {
                piece.append(place(b))
            } else if !piece.isEmpty {
                out.append(piece)
                piece = []
            }
        }
        if !piece.isEmpty { out.append(piece) }
        return out.filter { $0.count > 1 }
    }
}

// MARK: Its curve, set by hand

extension Pane {
    /// The least curve (0…100) this much of the scene fits on: a flat pane ends before a half turn does.
    public var leastArc: Double {
        let half = curvesBothWays ? max(across, top - bottom) / 2 : across / 2
        return min(max((half - Self.mostFlat) / Self.mostCurved * 100, 0), 100)
    }

    /// This pane with its curve set, or left to its width (nil): never less than what it covers needs, and covering
    /// less where its sides would then be past the picture's edge.
    public func curved(_ arc: Double?, ratio: Double = 0) -> Pane {
        var out = self
        out.arc = arc.map { min(max($0, leastArc), 100) }
        if ratio > 0 { out = out.with(spread: out.across, ratio: ratio) }
        return out.shrunk(ratio: ratio, within: Crop()) ?? self
    }

    /// This pane flat and kept so, however wide it is asked to be: one that covers more than a flat pane can is
    /// narrowed to the most it can.
    public func flattened(ratio: Double = 0) -> Pane {
        var out = self
        out.across = min(across, 2 * Self.mostFlat)
        let half = min((top - bottom) / 2, Self.mostFlat)
        (out.top, out.bottom) = (middle + half, middle - half)
        return out.curved(0, ratio: ratio)
    }
}
