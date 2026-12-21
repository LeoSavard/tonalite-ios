// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A sensor's mosaic as Tonalité's server holds one after the unpack (tonality-editor, crates/raw/src/lib.rs:
// `Mosaic`, `Crop`, `oriented_rect`, `usable_mosaic`, translated): the visible area's samples, a black level for each
// colour of the filter array, the level the sensor saturates at, the pattern, the orientation still to apply and the
// picture within it. The server fills it from LibRaw; the phone from its own unpackers (docs/CLEAN-ROOM.md), and
// everything after it is the same code on both (Ingest.swift).

import Foundation

/// The visible sensor mosaic, before orientation.
public struct RawMosaic: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// One sample a sensel, row-major from the top left.
    public var data: [UInt16]
    /// The black level of each colour index (0 red, 1 green, 2 blue, 3 the second green), in the samples' units.
    /// What varies within a colour (a DNG's per-row and per-column deltas) is already out of `data`.
    public var black: [Float]
    /// The level a sample saturates at.
    public var white: Float
    /// The colour index of (row % period, column % period), 6 × 6 row-major whatever the period.
    public var pattern: [UInt8]
    /// 2 for a Bayer array, 6 for X-Trans.
    public var period: Int
    /// The orientation still to apply, in LibRaw's numbering as the server keeps it (`Orientation`).
    public var flip: Int
    /// The picture within the mosaic (a DNG's DefaultCrop): the demosaic runs on all of it and keeps this.
    public var crop: Rect?

    public struct Rect: Sendable, Equatable {
        public var x, y, width, height: Int
        public init(x: Int, y: Int, width: Int, height: Int) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }
    }

    public init(width: Int, height: Int, data: [UInt16], black: [Float], white: Float, pattern: [UInt8], period: Int,
                flip: Int = 0, crop: Rect? = nil) {
        precondition(pattern.count == 36 && black.count == 4, "a 6 × 6 pattern and four black levels")
        (self.width, self.height, self.data, self.black, self.white) = (width, height, data, black, white)
        (self.pattern, self.period, self.flip, self.crop) = (pattern, period, flip, crop)
    }

    /// A 6 × 6 pattern from a Bayer array's 2 × 2 repeat, in reading order.
    public static func bayerPattern(_ block: [UInt8]) -> [UInt8] {
        precondition(block.count == 4)
        return (0..<36).map { i in block[((i / 6) % 2) * 2 + (i % 6) % 2] }
    }

    @inline(__always) public func colour(row: Int, column: Int) -> Int {
        Int(pattern[(row % period) * 6 + column % period])
    }

    public var isXTrans: Bool { period == 6 }

    /// Why this mosaic can't be developed, or nil (the server's `usable_mosaic`): the normalisation divides by
    /// `white − black[c]`, so a white at or under black gives a black frame and no error.
    public var unusable: String? {
        if width <= 0 || height <= 0 || data.count != width * height { return "mosaic is empty (\(data.count) samples)" }
        if !white.isFinite { return "maximum is not a number (\(white))" }
        var used = [Bool](repeating: false, count: 4)
        let p = min(max(period, 1), 6)
        for y in 0..<p { for x in 0..<p where pattern[y * 6 + x] < 4 { used[Int(pattern[y * 6 + x])] = true } }
        for c in 0..<4 where used[c] {
            if !black[c].isFinite || white - black[c] < 1 {
                return "levels make no sense: maximum \(white) is not above black \(black[c]) for colour \(c)"
            }
        }
        return nil
    }
}

/// An orientation as the server keeps it (LibRaw's `flip`, a bit set): 4 transposes, 2 mirrors top to bottom, 1
/// mirrors left to right, applied in that order (tonality-editor, crates/engine/src/lib.rs, `RgbaF32::oriented`).
public enum Orientation {
    /// TIFF's Orientation (TIFF 6.0, tag 274: 1 to 8) in that numbering. The eight cases follow from the tag's
    /// definition (where the image's row 0 and column 0 lie in the upright picture) and `oriented`'s formula.
    public static func flip(exif: Int) -> Int {
        switch exif {
        case 2: return 1   // row 0 top, column 0 right: mirrored left to right
        case 3: return 3   // bottom, right: half a turn
        case 4: return 2   // bottom, left: mirrored top to bottom
        case 5: return 4   // left, top: transposed
        case 6: return 6   // right, top: a quarter turn clockwise to stand upright
        case 7: return 7   // right, bottom: transposed the other way
        case 8: return 5   // left, bottom: a quarter turn counter-clockwise
        default: return 0
        }
    }

    /// Where the pixel (x, y) of the oriented image comes from in an image of `width` × `height`.
    @inline(__always) public static func source(x: Int, y: Int, width: Int, height: Int, flip: Int) -> (x: Int, y: Int) {
        var (sx, sy) = flip & 4 != 0 ? (y, x) : (x, y)
        if flip & 2 != 0 { sy = height - 1 - sy }
        if flip & 1 != 0 { sx = width - 1 - sx }
        return (sx, sy)
    }

    /// The oriented image's size.
    public static func size(width: Int, height: Int, flip: Int) -> (width: Int, height: Int) {
        flip & 4 != 0 ? (height, width) : (width, height)
    }

    /// Where a rectangle of an image of `size` (before orientation) lands once oriented (the server's `oriented_rect`).
    public static func rect(_ r: RawMosaic.Rect, in size: (width: Int, height: Int), flip: Int) -> RawMosaic.Rect {
        let x = flip & 1 != 0 ? max(size.width - (r.x + r.width), 0) : r.x
        let y = flip & 2 != 0 ? max(size.height - (r.y + r.height), 0) : r.y
        return flip & 4 != 0
            ? RawMosaic.Rect(x: y, y: x, width: r.height, height: r.width)
            : RawMosaic.Rect(x: x, y: y, width: r.width, height: r.height)
    }
}
