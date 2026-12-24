// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Crop, straighten, keystone and quarter turns (Tonalité's crates/color/src/geometry.rs; its DESIGN.md §15), as one
// projective map every renderer shares: the view pass on the screen, the export's warp, Recent's thumbnail. Three
// frames, in the order the pixels go through them:
//
// - the *picture*: the decoded photo, upright, (u, v) in 0…1;
// - the *plane*: the picture after keystone, aspect and straighten. Crop coordinates live here, scaled so that with
//   nothing else set the picture spans 0…1 on both axes — `Crop()` keeps it all;
// - the *output*: the crop, then turned and mirrored, (s, t) in 0…1.
//
// The maps are written output → picture, the direction a renderer samples in. Distances are isotropic in between:
// one unit is the picture's height, so a rotation is a rotation however wide the picture is. Plain Swift, so it
// tests on Linux; the matrices are ColorScience's `Matrix3`.
//
// A panorama cropped from where it was taken (`Pane`) has one step before these, and the one that is no projective
// map: what is seen through the pane is then "the picture" of the frames above, its size and its shape the pane's
// (`seen`, `seenAspect`), and `Pane.Map` takes a point of it to the decoded photo's.

import ColorScience
import Foundation

/// A crop in the plane: fractions of the picture's width and height before any turn.
public struct Crop: Codable, Sendable, Hashable {
    public var left: Double = 0
    public var top: Double = 0
    public var right: Double = 1
    public var bottom: Double = 1

    public init(left: Double = 0, top: Double = 0, right: Double = 1, bottom: Double = 1) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        left = try c.decodeIfPresent(Double.self, forKey: .left) ?? 0
        top = try c.decodeIfPresent(Double.self, forKey: .top) ?? 0
        right = try c.decodeIfPresent(Double.self, forKey: .right) ?? 1
        bottom = try c.decodeIfPresent(Double.self, forKey: .bottom) ?? 1
    }

    public var width: Double { right - left }
    public var height: Double { bottom - top }
    public var center: SIMD2<Double> { SIMD2((left + right) / 2, (top + bottom) / 2) }

    /// A crop `w` by `h` centred on `c`.
    public static func around(_ c: SIMD2<Double>, width w: Double, height h: Double) -> Crop {
        Crop(left: c.x - w / 2, top: c.y - h / 2, right: c.x + w / 2, bottom: c.y + h / 2)
    }

    /// Its corners, clockwise from the top-left.
    public var corners: [SIMD2<Double>] {
        [SIMD2(left, top), SIMD2(right, top), SIMD2(right, bottom), SIMD2(left, bottom)]
    }

    /// The same crop, to a hair.
    public func near(_ o: Crop) -> Bool {
        abs(left - o.left) < 1e-6 && abs(top - o.top) < 1e-6 && abs(right - o.right) < 1e-6 && abs(bottom - o.bottom) < 1e-6
    }
}

extension EditRecipe {
    /// The recipe a photo never edited opens with where its file asks for a crop (DNG's DefaultUserCrop, which a
    /// merge's file says where its picture is whole; the web's `startingGeometry`, edit-view.ts): the crop alone,
    /// nothing turned or straightened. A crop like any other from there: the crop tool shows the rest of the
    /// picture and its Reset gives it back (the owner, 2026-12-23: a crop that can be undone). Itself where the
    /// file asks for none, for all of the picture or for nothing of it, or the recipe has a geometry already.
    public func starting(cropped crop: Crop?) -> EditRecipe {
        guard let crop, geometry == nil, !crop.near(Crop()),
              crop.left >= 0, crop.top >= 0, crop.right <= 1, crop.bottom <= 1, crop.left < crop.right, crop.top < crop.bottom
        else { return self }
        var next = self
        var g = Geometry()
        g.crop = crop
        next.geometry = g
        return next
    }
}

extension Geometry {
    /// What the crop tool's Reset, or a geometry brought back to nothing, leaves in a recipe: none at all, or, for
    /// a photo whose file asks for a crop to start with (`fileAsksForACrop`), all of the picture said outright
    /// (the web's `resetGeometry` and `setGeometry`). With none, such a photo on a server would be taken for never
    /// edited and open cropped again; said outright, it is an edit the server keeps.
    public static func kept(_ g: Geometry?, fileAsksForACrop: Bool) -> Geometry? {
        guard let g else { return fileAsksForACrop ? Geometry() : nil }
        return g.isIdentity && g.ratio == 0 && !fileAsksForACrop ? nil : g
    }

    /// Whether there is anything for the crop tool's Reset to take away.
    public var isResettable: Bool { !(isIdentity && ratio == 0) }
}

/// The recipe's crop and straighten (the server's `sc:Geometry`). Absent means none: every photo edited before it
/// existed renders unchanged. The field names and units are the server's, so the edit reads the same on both.
public struct Geometry: Codable, Sendable, Hashable {
    /// Quarter turns clockwise, applied after the crop.
    public var rotate = 0
    /// Mirrored left to right, after the turn.
    public var flip = false
    /// Straighten, degrees clockwise, −45…45.
    public var angle: Double = 0
    /// Keystone, −100…100: positive corrects a camera tilted up (stretches the top), negative one tilted down.
    public var vertical: Double = 0
    /// Positive stretches the right side, for a wall receding to the right.
    public var horizontal: Double = 0
    /// −100…100: positive makes the picture taller, for the stretch keystone leaves.
    public var aspect: Double = 0
    public var crop = Crop()
    /// Width ÷ height the crop is held to, in the output's orientation; 0 leaves it free. Kept so the lock is still
    /// on when the photo is opened again.
    public var ratio: Double = 0
    /// The pane a panorama is cropped with from where it was taken; nil for every other photo, and for a panorama
    /// kept as it was merged. This phone's own so far: a server is not sent it (`EditTranslation`).
    public var pane: Pane?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rotate = try c.decodeIfPresent(Int.self, forKey: .rotate) ?? 0
        flip = try c.decodeIfPresent(Bool.self, forKey: .flip) ?? false
        angle = try c.decodeIfPresent(Double.self, forKey: .angle) ?? 0
        vertical = try c.decodeIfPresent(Double.self, forKey: .vertical) ?? 0
        horizontal = try c.decodeIfPresent(Double.self, forKey: .horizontal) ?? 0
        aspect = try c.decodeIfPresent(Double.self, forKey: .aspect) ?? 0
        crop = try c.decodeIfPresent(Crop.self, forKey: .crop) ?? Crop()
        ratio = try c.decodeIfPresent(Double.self, forKey: .ratio) ?? 0
        pane = try c.decodeIfPresent(Pane.self, forKey: .pane)
    }

    /// Virtual tilt at ±100 on Vertical or Horizontal, degrees.
    public static let maxTiltDegrees = 30.0
    /// The virtual camera's focal length for keystone, in picture diagonals — about a 35 mm lens. Aspect corrects
    /// the stretch a different lens would have given.
    public static let focalDiagonals = 0.8
    /// Aspect at ±100: the output's height scaled by 2^±this.
    public static let aspectStops = 0.5
    public static let maxAngleDegrees = 45.0

    /// Nothing to do: the output is the picture. The ratio lock alone is a preference, not a change to the picture
    /// (the web's `isNoGeometry`).
    public var isIdentity: Bool {
        pane == nil && rotate % 4 == 0 && !flip && angle == 0 && vertical == 0 && horizontal == 0 && aspect == 0 && crop.near(Crop())
    }

    /// Whether the plane's frame keeps its shape: no straighten or keystone, so any crop of 0…1 is inside.
    var isSquareOn: Bool { angle == 0 && vertical == 0 && horizontal == 0 && aspect == 0 }

    /// Quarter turns, 0…3.
    var turns: Int { ((rotate % 4) + 4) % 4 }

    // MARK: The maps

    /// The size of the picture the crop works on, for a decoded photo of `size`: the photo's, or what is seen of it
    /// through the pane.
    public func seen(_ size: SIMD2<Int>) -> SIMD2<Int> { pane?.pixels(size) ?? size }

    /// That picture's width ÷ height, which the maps below are given as `a`; the pane's own, not its rounded pixels'.
    public func seenAspect(_ size: SIMD2<Int>) -> Double { pane?.aspect ?? Double(size.x) / Double(max(size.y, 1)) }

    /// The point of the decoded photo (0…1 within it) that the output's `p` shows; nil where a pane sees nothing.
    public func picturePoint(_ p: SIMD2<Double>, _ size: SIMD2<Int>) -> SIMD2<Double>? {
        let q = Self.map(toPicture(seenAspect(size)), p)
        return pane.map { $0.map.toPicture(q) } ?? q
    }

    /// Where on the output (0…1 on it) a point of the decoded photo is; nil for one a pane does not face.
    public func shownPoint(_ p: SIMD2<Double>, _ size: SIMD2<Int>) -> SIMD2<Double>? {
        let q: SIMD2<Double>? = pane.map { $0.map.fromPicture(p) } ?? p
        return q.map { Self.map(toPicture(seenAspect(size)).inverse, $0) }
    }

    /// Plane coordinates (0…1 of the picture) → isotropic, centred, in picture heights. `a` is width ÷ height.
    static func toIso(_ a: Double) -> Matrix3 {
        Matrix3(rows: SIMD3(a, 0, -a / 2), SIMD3(0, 1, -0.5), SIMD3(0, 0, 1))
    }

    private static func rx(_ t: Double) -> Matrix3 {
        let (s, c) = (sin(t), cos(t))
        return Matrix3(rows: SIMD3(1, 0, 0), SIMD3(0, c, -s), SIMD3(0, s, c))
    }

    private static func ry(_ t: Double) -> Matrix3 {
        let (s, c) = (sin(t), cos(t))
        return Matrix3(rows: SIMD3(c, 0, s), SIMD3(0, 1, 0), SIMD3(-s, 0, c))
    }

    /// Straightened plane → picture, isotropic: undo the straighten, the aspect, then the keystone.
    func planeToPicture(_ a: Double) -> Matrix3 {
        let f = Self.focalDiagonals * (a * a + 1).squareRoot()
        let k = Matrix3(diagonal: SIMD3(f, f, 1))
        let kInverse = Matrix3(diagonal: SIMD3(1 / f, 1 / f, 1))
        func tilt(_ v: Double) -> Double { -(clamp(v, -100, 100) / 100 * Self.maxTiltDegrees) * .pi / 180 }
        // A virtual camera turned by the tilt sees the picture's rays from the output's: K · R · K⁻¹.
        let keystone = k * (Self.ry(tilt(horizontal)) * Self.rx(tilt(vertical))) * kInverse
        let s = pow(2, clamp(aspect, -100, 100) / 100 * Self.aspectStops)
        let stretch = Matrix3(diagonal: SIMD3(1, 1 / s, 1))
        // y points down, so the usual rotation matrix turns clockwise on screen; this undoes it.
        let r = clamp(angle, -Self.maxAngleDegrees, Self.maxAngleDegrees) * .pi / 180
        let (sn, cs) = (sin(r), cos(r))
        let unrotate = Matrix3(rows: SIMD3(cs, sn, 0), SIMD3(-sn, cs, 0), SIMD3(0, 0, 1))
        return keystone * (stretch * unrotate)
    }

    /// Output → crop coordinates before the turn and the mirror.
    private var untwist: Matrix3 {
        let unflip = flip
            ? Matrix3(rows: SIMD3(-1, 0, 1), SIMD3(0, 1, 0), SIMD3(0, 0, 1))
            : Matrix3.identity
        let unturn: Matrix3 = switch turns {
        case 1: Matrix3(rows: SIMD3(0, 1, 0), SIMD3(-1, 0, 1), SIMD3(0, 0, 1))
        case 2: Matrix3(rows: SIMD3(-1, 0, 1), SIMD3(0, -1, 1), SIMD3(0, 0, 1))
        case 3: Matrix3(rows: SIMD3(0, -1, 1), SIMD3(1, 0, 0), SIMD3(0, 0, 1))
        default: Matrix3.identity
        }
        return unturn * unflip
    }

    /// Output (0…1) → picture (0…1), projective. `a` is the picture's width ÷ height (`seenAspect`: with a pane, this
    /// ends on the pane, and `Pane.Map` goes on from there).
    public func toPicture(_ a: Double) -> Matrix3 {
        let c = crop
        let cropMap = Matrix3(rows: SIMD3(c.width, 0, c.left), SIMD3(0, c.height, c.top), SIMD3(0, 0, 1))
        let iso = Self.toIso(a)
        let plane = iso.inverse * (planeToPicture(a) * iso)
        return plane * (cropMap * untwist)
    }

    /// A point through a projective map.
    public static func map(_ m: Matrix3, _ p: SIMD2<Double>) -> SIMD2<Double> {
        let v = m * SIMD3(p.x, p.y, 1)
        return SIMD2(v.x / v.z, v.y / v.z)
    }

    /// The picture's outline in crop coordinates: its corners, clockwise from top-left.
    public func quad(_ a: Double) -> [SIMD2<Double>] {
        let iso = Self.toIso(a)
        let toPlane = iso.inverse * (planeToPicture(a).inverse * iso)
        return [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)].map { Self.map(toPlane, $0) }
    }

    /// The smallest crop holding a quad.
    public static func bounds(_ quad: [SIMD2<Double>]) -> Crop {
        var c = Crop(left: .greatestFiniteMagnitude, top: .greatestFiniteMagnitude, right: -.greatestFiniteMagnitude, bottom: -.greatestFiniteMagnitude)
        for p in quad {
            c.left = min(c.left, p.x)
            c.top = min(c.top, p.y)
            c.right = max(c.right, p.x)
            c.bottom = max(c.bottom, p.y)
        }
        return c
    }

    /// Inside a convex quad, with a hair of slack so a crop fitted to an edge counts as inside it.
    public static func inside(_ quad: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
        var sign = 0.0
        for i in 0..<4 {
            let (a, b) = (quad[i], quad[(i + 1) % 4])
            let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if abs(cross) < 1e-9 { continue }
            if sign == 0 {
                sign = cross > 0 ? 1 : -1
            } else if (cross > 0 ? 1.0 : -1.0) != sign {
                let len = ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
                if abs(cross / len) > 1e-7 { return false }
            }
        }
        return true
    }

    static func cropInside(_ quad: [SIMD2<Double>], _ c: Crop) -> Bool {
        c.corners.allSatisfy { inside(quad, $0) }
    }

    /// The picture's output size in pixels, for a decoded photo of `size`.
    public func outputSize(_ size: SIMD2<Int>) -> SIMD2<Int> {
        let size = seen(size)
        let w = max(1, Int((crop.width * Double(size.x)).rounded()))
        let h = max(1, Int((crop.height * Double(size.y)).rounded()))
        return turns % 2 == 1 ? SIMD2(h, w) : SIMD2(w, h)
    }

    /// Width ÷ height in crop coordinates of a crop whose output is `ratio` wide, for a picture `a` wide.
    func cropRatio(_ ratio: Double, _ a: Double) -> Double {
        (turns % 2 == 1 ? 1 / ratio : ratio) / a
    }

    /// The largest crop of shape `r` (crop units) centred at `c` that fits, as its height.
    static func largest(at c: SIMD2<Double>, shape r: Double, in quad: [SIMD2<Double>]) -> Double {
        guard inside(quad, c) else { return 0 }
        var lo = 0.0, hi = 4.0
        for _ in 0..<48 {
            let mid = (lo + hi) / 2
            if cropInside(quad, .around(c, width: mid * r, height: mid)) { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// The largest crop of shape `r` anywhere inside: a pattern search for the centre, from the quad's.
    static func largest(shape r: Double, in quad: [SIMD2<Double>]) -> Crop {
        var c = quad.reduce(SIMD2<Double>(0, 0), +) / 4
        var best = largest(at: c, shape: r, in: quad)
        var step = 0.05
        while step > 1e-5 {
            var moved = false
            for d in [SIMD2(step, 0), SIMD2(-step, 0), SIMD2(0, step), SIMD2(0, -step)] {
                let t = c + d
                let k = largest(at: t, shape: r, in: quad)
                if k > best + 1e-9 {
                    (c, best, moved) = (t, k, true)
                }
            }
            if !moved { step /= 2 }
        }
        return .around(c, width: best * r, height: best)
    }

    /// What the crop is when nobody has drawn one: the largest of the photo's shape (or the locked ratio) the
    /// straightened and keystoned picture fills.
    public func autoCrop(_ a: Double) -> Crop {
        let r = ratio > 0 ? cropRatio(ratio, a) : 1
        if isSquareOn && r == 1 { return Crop() }
        return Self.largest(shape: r, in: quad(a))
    }

    /// This geometry with its crop made to fit after a change from `before`: a crop nobody drew follows the geometry
    /// (straightening further shrinks it, straightening back grows it again); a drawn one keeps its place and shape
    /// and only shrinks about its centre as far as it has to.
    public func fitted(from before: Geometry, _ a: Double) -> Geometry {
        var out = self
        let q = quad(a)
        if before.crop.near(before.autoCrop(a)) && ratio == before.ratio {
            out.crop = autoCrop(a)
            return out
        }
        var c = crop
        if ratio > 0 {
            // A newly locked ratio: the same area, in the new shape.
            let r = cropRatio(ratio, a)
            let h = (c.width * c.height / r).squareRoot()
            c = .around(c.center, width: h * r, height: h)
        }
        if Self.cropInside(q, c) {
            out.crop = c
            return out
        }
        let r = c.width / c.height
        var center = c.center
        if !Self.inside(q, center) { center = q.reduce(SIMD2<Double>(0, 0), +) / 4 }
        let h = min(Self.largest(at: center, shape: r, in: q), c.height)
        out.crop = .around(center, width: h * r, height: h)
        return out
    }

    /// Everything a renderer or the editor needs about one geometry over a picture of `size` pixels.
    public struct Frame: Sendable, Equatable {
        /// Output (0…1) → picture (0…1), projective.
        public var toPicture: Matrix3
        public var fromPicture: Matrix3
        /// The output's size in pixels.
        public var size: SIMD2<Int>
        /// The picture's outline in crop coordinates, clockwise from its top-left corner.
        public var quad: [SIMD2<Double>]
        /// The smallest crop holding the whole picture: what the crop tool shows around the crop.
        public var bounds: Crop
        /// The crop nobody drew, for "Reset crop".
        public var auto: Crop
    }

    public func frame(_ size: SIMD2<Int>) -> Frame {
        let a = seenAspect(size)
        let m = toPicture(a)
        let q = quad(a)
        return Frame(toPicture: m, fromPicture: m.inverse, size: outputSize(size), quad: q, bounds: Self.bounds(q), auto: autoCrop(a))
    }

    /// The warp's map for an export: an output pixel's centre → the picture's texel coordinates, for a picture of
    /// `picture` pixels (upright, as decoded) and an output of `output` pixels (the server's `warp_params`, with
    /// nothing pending on the input's orientation and the whole output at once). With a pane, → the pane's 0…1, from
    /// which the warp goes on to the texel itself.
    public func warpMatrix(picture: SIMD2<Int>, output: SIMD2<Int>) -> Matrix3 {
        let a = seenAspect(picture)
        let outPx = Matrix3(rows: SIMD3(1 / Double(output.x), 0, 0), SIMD3(0, 1 / Double(output.y), 0), SIMD3(0, 0, 1))
        let inPx = pane == nil ? Matrix3(diagonal: SIMD3(Double(picture.x), Double(picture.y), 1)) : .identity
        return inPx * (toPicture(a) * outPx)
    }

    /// This geometry with another pane, or none (`whole`, the crop the photo's file asks for, is then its crop again:
    /// the crop there was of what the pane showed). The crop within the pane follows, as it does any other change;
    /// the first pane starts with all of itself.
    public func with(pane next: Pane?, whole: Crop? = nil) -> Geometry {
        var out = self
        out.pane = next
        guard let next else {
            if pane != nil { out.crop = whole ?? Crop() }
            return out
        }
        guard pane != nil else {
            // Straightened and keystoned for the panorama as it lay flat: the pane needs neither.
            (out.angle, out.vertical, out.horizontal, out.aspect) = (0, 0, 0, 0)
            out.crop = Crop()
            return out
        }
        return crop.near(Crop()) && isSquareOn ? out : out.fitted(from: self, next.aspect)
    }

    /// The shape a pane is held to by the ratio, before the turn; 0 leaves it free.
    public var paneRatio: Double { ratio > 0 ? (turns % 2 == 1 ? 1 / ratio : ratio) : 0 }

    // MARK: The crop tool's own coordinates (the web's edit-view.ts)

    /// Crop coordinates before the turn (0…1 of the crop's frame) → the output, turned and mirrored.
    public func twist(_ p: SIMD2<Double>) -> SIMD2<Double> {
        var st: SIMD2<Double> = switch turns {
        case 1: SIMD2(1 - p.y, p.x)
        case 2: SIMD2(1 - p.x, 1 - p.y)
        case 3: SIMD2(p.y, 1 - p.x)
        default: p
        }
        if flip { st.x = 1 - st.x }
        return st
    }

    /// The output → crop coordinates before the turn; `twist` undone.
    public func untwist(_ q: SIMD2<Double>) -> SIMD2<Double> {
        var s = q
        if flip { s.x = 1 - s.x }
        return switch turns {
        case 1: SIMD2(s.y, 1 - s.x)
        case 2: SIMD2(1 - s.x, 1 - s.y)
        case 3: SIMD2(1 - s.y, s.x)
        default: s
        }
    }
}
