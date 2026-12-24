// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's histogram and waveform (docs/PHOTO-MODE.md, "Histogram and waveform"): the sensor's own values, before
// any look, on the scale the video camera's waveform has, stops under the sensor's clip, middle grey marked where the
// camera's gain puts it. One 2 × 2 block in many is read, on the processor, a few times a second: nothing is read while
// neither is shown. Whichever lens, by its Bayer pattern; the waveform's left is the left of the picture as the phone is
// held. Plain Swift, tested on Linux.

import Foundation

public struct SensorScope: Equatable, Sendable {
    /// The scale's length: from this many stops under the clip, at 0, to the clip, at 1.
    public static let stops = 10.0
    public static let levels = 128, columns = 160

    /// How many blocks at each level, 0 the darkest.
    public var red = [UInt32](repeating: 0, count: levels)
    public var green = [UInt32](repeating: 0, count: levels)
    public var blue = [UInt32](repeating: 0, count: levels)
    /// The luminance at each place across the picture: `levels` rows from the darkest, `columns` in each.
    public var wave = [UInt16](repeating: 0, count: levels * columns)
    /// The shares of the sensels read that are clipped, and within half a stop of it.
    public var clipped = 0.0, near = 0.0
    /// Where middle grey falls on the scale, 0 to 1.
    public var grey = 0.0

    /// Where `v`, 1 at the clip, falls on the scale.
    public static func place(_ v: Double) -> Double { min(1, max(0, (log2(max(v, 1e-9)) + stops) / stops)) }

    /// Reads a packed 'btp2' frame (two 12-bit sensels in three bytes, as `MosaicDNG.unpack`). `pattern`: the colours of
    /// a block's four sensels, 0 red, 1 green, 2 blue. `turn`: the degrees clockwise the frame is turned to stand upright on
    /// the screen. `every`: one block in this many, each way.
    public init?(_ bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int, pattern: [UInt8], black: Double, white: Double,
                 gain: Double, turn: Int, every: Int = 16) {
        guard pattern.count == 4, width >= 16, height >= 16, white > black, bytesPerRow * 2 >= width * 3,
              bytes.count >= bytesPerRow * height, every > 0 else { return nil }
        func sensel(_ x: Int, _ y: Int) -> Double {
            let at = y * bytesPerRow + x / 2 * 3, low = Int(bytes[at + 2])
            let raw = x & 1 == 0 ? Int(bytes[at]) << 4 | low & 15 : Int(bytes[at + 1]) << 4 | low >> 4
            return max(0, (Double(raw) - black) / (white - black))
        }
        var read = 0, over = 0, close = 0
        let halfStop = 0.98 / 2.0.squareRoot()
        for y in stride(from: 0, to: height - 1, by: 2 * every) {
            for x in stride(from: 0, to: width - 1, by: 2 * every) {
                var sum = (0.0, 0.0, 0.0)
                for k in 0..<4 {
                    let v = sensel(x + k % 2, y + k / 2)
                    read += 1
                    if v >= 0.98 { over += 1 } else if v >= halfStop { close += 1 }
                    switch pattern[k] {
                    case 0: sum.0 += v
                    case 1: sum.1 += v / 2
                    default: sum.2 += v
                    }
                }
                func level(_ v: Double) -> Int { min(Self.levels - 1, Int(Self.place(v) * Double(Self.levels))) }
                red[level(sum.0)] += 1
                green[level(sum.1)] += 1
                blue[level(sum.2)] += 1
                // BT.2020's luminance, as the video camera's.
                let l = level(0.2627 * sum.0 + 0.678 * sum.1 + 0.0593 * sum.2)
                let across = switch ((turn % 360) + 360) % 360 {
                case 90: 1 - Double(y) / Double(height)
                case 180: 1 - Double(x) / Double(width)
                case 270: Double(y) / Double(height)
                default: Double(x) / Double(width)
                }
                let at = l * Self.columns + min(Self.columns - 1, Int(across * Double(Self.columns)))
                if wave[at] < .max { wave[at] += 1 }
            }
        }
        guard read > 0 else { return nil }
        (clipped, near) = (Double(over) / Double(read), Double(close) / Double(read))
        grey = Self.place(0.18 / max(gain, 1e-6))
    }
}
