// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where a storyline clip's picture sits in the timeline's frame (the owner, 2026-12-16: "the clip geometry tools …
// moving the position of clips in the image"): moved, scaled, turned and cropped, in this use of the clip only. Saved
// on the item as `transform` ({"x","y","scale","rotation","crop":{"left","top","right","bottom"}}), a field the
// server keeps without reading until its export places pictures too (docs/VIDEO-EDITOR.md, "Transform"). The web's
// timeline page has no transform yet; these are the phone's first. Plain Swift, tested on Linux: the compositor
// (Export/VideoGrade.swift) and the viewer's outline (the app's TransformOverlay.swift) read the same matrix.

import Foundation

extension Project {
    public struct Transform: Codable, Equatable, Hashable, Sendable {
        /// The picture's centre moved from the frame's, in fractions of the frame's width and height, right and down.
        public var x = 0.0
        public var y = 0.0
        /// Its size, 1 being as the timeline fits or fills it.
        public var scale = 1.0
        /// Turned clockwise, in degrees.
        public var rotation = 0.0
        /// What is cut off each side, in fractions of the picture's width and height; the rest stays where it was.
        public var crop = Crop()

        public struct Crop: Codable, Equatable, Hashable, Sendable {
            public var left = 0.0
            public var top = 0.0
            public var right = 0.0
            public var bottom = 0.0

            public init(left: Double = 0, top: Double = 0, right: Double = 0, bottom: Double = 0) {
                (self.left, self.top, self.right, self.bottom) = (left, top, right, bottom)
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                left = try c.decodeIfPresent(Double.self, forKey: .left) ?? 0
                top = try c.decodeIfPresent(Double.self, forKey: .top) ?? 0
                right = try c.decodeIfPresent(Double.self, forKey: .right) ?? 0
                bottom = try c.decodeIfPresent(Double.self, forKey: .bottom) ?? 0
            }

            /// The least a picture keeps across and down: a hundredth of itself.
            public static let least = 0.01
            public var isNone: Bool { self == Crop() }
        }

        public init(x: Double = 0, y: Double = 0, scale: Double = 1, rotation: Double = 0, crop: Crop = Crop()) {
            (self.x, self.y, self.scale, self.rotation, self.crop) = (x, y, scale, rotation, crop)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
            y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
            scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
            rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
            crop = try c.decodeIfPresent(Crop.self, forKey: .crop) ?? Crop()
        }

        public var isIdentity: Bool { self == Transform() }

        /// The smallest and largest scale the tools allow.
        public static let scales = 0.05...20.0

        /// An affine map of the plane, `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`, as Core Graphics writes it.
        public struct Affine: Equatable, Sendable {
            public var a, b, c, d, tx, ty: Double

            public static let identity = Affine(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

            public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
                (self.a, self.b, self.c, self.d, self.tx, self.ty) = (a, b, c, d, tx, ty)
            }

            /// `self`, then `next`.
            public func then(_ next: Affine) -> Affine {
                Affine(a: a * next.a + b * next.c, b: a * next.b + b * next.d,
                       c: c * next.a + d * next.c, d: c * next.b + d * next.d,
                       tx: tx * next.a + ty * next.c + next.tx, ty: tx * next.b + ty * next.d + next.ty)
            }

            public func apply(_ p: (x: Double, y: Double)) -> (x: Double, y: Double) {
                (a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)
            }

            public var inverted: Affine? {
                let det = a * d - b * c
                guard abs(det) > 1e-12 else { return nil }
                let (ia, ib, ic, id) = (d / det, -b / det, -c / det, a / det)
                return Affine(a: ia, b: ib, c: ic, d: id, tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
            }

            static func translate(_ x: Double, _ y: Double) -> Affine { Affine(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y) }
            static func scale(_ s: Double) -> Affine { Affine(a: s, b: 0, c: 0, d: s, tx: 0, ty: 0) }
            /// Clockwise on a page whose y runs down.
            static func turn(degrees: Double) -> Affine {
                let r = degrees * .pi / 180
                return Affine(a: cos(r), b: sin(r), c: -sin(r), d: cos(r), tx: 0, ty: 0)
            }
        }

        /// From the picture's pixels (`source` wide and high, from its top left, y down) to the frame's (`frame`,
        /// from its top left, y down): fitted into the frame or filling it (at its own size where `natural`, a
        /// title's, drawn in the frame's pixels), centred, then scaled and turned about the frame's centre and moved.
        public func matrix(source: (width: Double, height: Double), frame: (width: Double, height: Double), fill: Bool,
                           natural: Bool = false) -> Affine {
            let (sw, sh) = (max(source.width, 1), max(source.height, 1))
            let (fw, fh) = (frame.width, frame.height)
            let fit = natural ? 1 : fill ? max(fw / sw, fh / sh) : min(fw / sw, fh / sh)
            return Affine.translate(-sw / 2, -sh / 2)
                .then(.scale(fit * scale))
                .then(.turn(degrees: rotation))
                .then(.translate(fw / 2 + x * fw, fh / 2 + y * fh))
        }

        /// The part of the picture kept, in its pixels from its top left, y down.
        public func kept(source: (width: Double, height: Double)) -> (x: Double, y: Double, width: Double, height: Double) {
            let l = min(max(crop.left, 0), 1), r = min(max(crop.right, 0), 1)
            let t = min(max(crop.top, 0), 1), b = min(max(crop.bottom, 0), 1)
            let w = max(1 - l - r, Crop.least), h = max(1 - t - b, Crop.least)
            return (min(l, 1 - Crop.least) * source.width, min(t, 1 - Crop.least) * source.height, w * source.width, h * source.height)
        }

        /// The kept picture's corners in the frame, from its top left, clockwise: the outline the viewer draws.
        public func corners(source: (width: Double, height: Double), frame: (width: Double, height: Double), fill: Bool,
                            natural: Bool = false) -> [(x: Double, y: Double)] {
            let m = matrix(source: source, frame: frame, fill: fill, natural: natural)
            let k = kept(source: source)
            return [(k.x, k.y), (k.x + k.width, k.y), (k.x + k.width, k.y + k.height), (k.x, k.y + k.height)].map(m.apply)
        }
    }
}
