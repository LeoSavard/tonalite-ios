// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How much brighter or darker one place of a frame is than all of it, from the sensor's own values: where the video camera
// exposes for a tap while a shutter or an ISO is held by hand. iOS looks at the tapped place only while it chooses the whole exposure
// itself; with one of the two held its meter goes on reading the whole picture (the owner, 2027-01-02: "With or without focus
// lock, the camera exposes for the most coverage of the frame"). Its reading, moved by this difference, is the place's.
// Plain Swift, tested on Linux.

import Foundation

public enum SpotMeter {
    /// The place's side, a share of the frame's longer one.
    public static let side = 0.12
    /// The farthest the place may move the meter, in stops: past that it is a lamp or a hole.
    public static let most = 4.0

    /// How many stops the sensels around `at` (0 to 1 across and down the frame as it comes) are over the whole frame's, by the
    /// mean of their green. Nil where the frame cannot be read. Packed 'btp2' (two 12-bit sensels in three bytes); `pattern`: the
    /// colours of a block's four sensels, 0 red, 1 green, 2 blue.
    public static func stops(_ bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int, pattern: [UInt8], black: Double, white: Double,
                             at: (x: Double, y: Double)) -> Double? {
        guard pattern.count == 4, let green = pattern.firstIndex(of: 1), width >= 64, height >= 64, white > black, bytesPerRow * 2 >= width * 3,
              bytes.count >= bytesPerRow * height else { return nil }
        /// The mean green of `n` by `n` blocks spread over a part of the frame, 1 at the clip.
        func mean(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ n: Int) -> Double {
            var sum = 0.0
            for j in 0..<n {
                let y = min(Int((y0 + (y1 - y0) * (Double(j) + 0.5) / Double(n)) / 2), height / 2 - 1) * 2 + green / 2
                for i in 0..<n {
                    let x = min(Int((x0 + (x1 - x0) * (Double(i) + 0.5) / Double(n)) / 2), width / 2 - 1) * 2 + green % 2
                    let p = y * bytesPerRow + x / 2 * 3, low = Int(bytes[p + 2])
                    let raw = x & 1 == 0 ? Int(bytes[p]) << 4 | low & 15 : Int(bytes[p + 1]) << 4 | low >> 4
                    sum += max(0, (Double(raw) - black) / (white - black))
                }
            }
            return sum / Double(n * n)
        }
        let w = Double(width), h = Double(height), half = side * max(w, h) / 2
        // Whole, and inside the frame: a tap near an edge reads as much as one in the middle.
        let cx = min(max(at.x * w, half), w - half), cy = min(max(at.y * h, half), h - half)
        let all = mean(0, 0, w, h, 40), place = mean(cx - half, cy - half, cx + half, cy + half, 24)
        guard all > 0 else { return nil }
        return min(max(log2(max(place, 1e-5) / max(all, 1e-5)), -most), most)
    }
}
