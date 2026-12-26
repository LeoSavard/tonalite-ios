// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The depth map a DNG carries, read from the file itself: photo mode's (Still's MosaicDNG writes the LiDAR's into the
// main camera's DNG), which ImageIO gives no auxiliary depth for (seen on a shot of the owner's phone, 2026-12-24).
// Written from the DNG specification 1.7.1: a depth map is the directory whose NewSubfileType is 8 and whose
// PhotometricInterpretation is 51177; DepthFormat (51177), DepthNear (51178), DepthFar (51179) and DepthUnits (51180)
// are the first directory's. Uncompressed 16-bit samples in strips. Plain Swift, tested on Linux.

import Foundation

public struct DNGDepth: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// Along the optical axis, row after row from the top, turned upright as the photo decodes.
    public var metres: [Float]

    /// Nil where `file` is no DNG, carries no depth map, or one in a form this does not read.
    /// `asStored`: its rows and columns as the file has them, the sensor's, not turned.
    public init?(_ file: Data, asStored: Bool = false) {
        guard let t = try? TIFFReader(file), let main = try? t.directory(at: t.first), main.fields[50706] != nil,
              let d = t.directories().first(where: { t.integer($0, 254) == 8 && t.integer($0, 262) == 51177 }),
              let w = t.integer(d, 256), let h = t.integer(d, 257), (1...16384).contains(w), (1...16384).contains(h),
              t.integer(d, 258) == 16, t.integer(d, 259) ?? 1 == 1, t.integer(d, 277) ?? 1 == 1,
              let offsets = t.integers(d, 273), let near = t.numbers(main, 51178)?.first, let far = t.numbers(main, 51179)?.first,
              near >= 0, far > near, far.isFinite else { return nil }
        // Linear, or inverse (nearer things finer): 1 and 2. Metres, or a unit not said, which only ranks.
        let format = t.integer(main, 51177) ?? 0
        guard format == 1 || (format == 2 && near > 0) else { return nil }
        let rows = min(max(t.integer(d, 278) ?? h, 1), h)
        guard offsets.count == (h + rows - 1) / rows else { return nil }
        var out = [Float](repeating: 0, count: w * h)
        let little = t.littleEndian
        // Metres, or their inverse, at 0 and what 65,535 adds. In steps: Xcode Cloud's compiler gave up on it in one (2026-12-25).
        let inverse = format == 2
        let start: Double = inverse ? 1 / near : near
        let end: Double = inverse ? 1 / far : far
        let span: Double = end - start
        let whole = t.data.withUnsafeBytes { b -> Bool in
            for y in 0..<h {
                let at = offsets[y / rows] + (y % rows) * w * 2
                guard at >= 0, at + w * 2 <= b.count else { return false }
                for x in 0..<w {
                    let v = Double(TIFFReader.integer(b, at + x * 2, 2, little)) / 65535
                    let d: Double = start + v * span
                    out[y * w + x] = Float(inverse ? 1 / d : d)
                }
            }
            return true
        }
        guard whole else { return nil }
        (width, height, metres) = Self.upright(out, w, h, orientation: asStored ? 1 : t.integer(main, 274) ?? 1)
    }

    /// TIFF 6.0's Orientation (tag 274): 1 as it is, 2 to 4 mirrored or turned half, 5 to 8 with its sides changed.
    public static func upright(_ v: [Float], _ w: Int, _ h: Int, orientation: Int) -> (Int, Int, [Float]) {
        guard (2...8).contains(orientation) else { return (w, h, v) }
        let (ow, oh) = orientation >= 5 ? (h, w) : (w, h)
        var out = [Float](repeating: 0, count: v.count)
        for y in 0..<oh {
            for x in 0..<ow {
                let (sx, sy): (Int, Int) = switch orientation {
                case 2: (w - 1 - x, y)
                case 3: (w - 1 - x, h - 1 - y)
                case 4: (x, h - 1 - y)
                case 5: (y, x)
                case 6: (y, h - 1 - x)
                case 7: (w - 1 - y, h - 1 - x)
                default: (w - 1 - y, x)
                }
                out[y * ow + x] = v[sy * w + sx]
            }
        }
        return (ow, oh, out)
    }
}
