// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A small grey picture of a frame of the camera's, made for every frame as it comes (docs/PRINT.md, "The dots follow"): the
// packed mosaic read here and there, a few sensels in each cell, in a few milliseconds and with no copy of the frame. Its
// values are the square root of the light, so that the dark parts of a print count as its light ones do. Plain Swift, tested
// on Linux.

import Foundation

public struct Glimpse: Sendable {
    public let width: Int
    public let height: Int
    /// 0 to 1, the square root of the sensor's light: row after row.
    public var values: [Float]

    public init(width: Int, height: Int, values: [Float]) { (self.width, self.height, self.values) = (width, height, values) }

    /// Reads a packed 'btp2' frame (two 12-bit sensels in three bytes, as `SensorScope` does): one value for each `cell` sensels
    /// each way, from two 2 × 2 blocks of it, each with all its colours.
    public init?(_ bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int, black: Double, white: Double, cell: Int = 8) {
        guard cell >= 4, cell % 4 == 0, width >= 16 * cell, height >= 16 * cell, white > black, bytesPerRow * 2 >= width * 3,
              bytes.count >= bytesPerRow * height, let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let (w, h) = (width / cell, height / cell)
        var out = [Float](repeating: 0, count: w * h)
        let floor = Float(8 * black), scale = Float(1 / (8 * (white - black)))
        out.withUnsafeMutableBufferPointer { out in
            for j in 0..<h {
                let rows = (base + (j * cell) * bytesPerRow, base + (j * cell + 1) * bytesPerRow,
                            base + (j * cell + cell / 2) * bytesPerRow, base + (j * cell + cell / 2 + 1) * bytesPerRow)
                for i in 0..<w {
                    /// Two sensels side by side, from an even one.
                    func two(_ row: UnsafePointer<UInt8>, _ x: Int) -> Int {
                        let at = row + x / 2 * 3, low = Int(at[2])
                        return (Int(at[0]) << 4 | low & 15) + (Int(at[1]) << 4 | low >> 4)
                    }
                    let x = i * cell, far = x + cell / 2
                    let sum = two(rows.0, x) + two(rows.1, x) + two(rows.2, far) + two(rows.3, far)
                    out[j * w + i] = max(0, (Float(sum) - floor) * scale).squareRoot()
                }
            }
        }
        (self.width, self.height, values) = (w, h, out)
    }

    /// Half as large each way, each value the mean of four.
    public func halved() -> Glimpse {
        let (w, h) = (width / 2, height / 2)
        var out = [Float](repeating: 0, count: w * h)
        values.withUnsafeBufferPointer { v in
            for y in 0..<h {
                for x in 0..<w {
                    let i = 2 * y * width + 2 * x
                    out[y * w + x] = (v[i] + v[i + 1] + v[i + width] + v[i + width + 1]) / 4
                }
            }
        }
        return Glimpse(width: w, height: h, values: out)
    }
}
