// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A long exposure from many frames (docs/PHOTO-MODE.md, "Long exposures"): the sensor's frames summed sensel by
// sensel, then written as one mosaic DNG whose sensels are their mean, in 16 bits rather than 12 (the four bits more
// are what averaging adds), and whose BaselineExposure carries the sum's brightness: N frames of t seconds are one
// exposure of N·t. Highlights clip where each frame clipped, not at the sum, so a long exposure keeps them as one
// frame does. Plain Swift, tested on Linux.

import Foundation

public struct Stack: Sendable {
    public let width: Int
    public let height: Int
    /// Each sensel's sum, row-major.
    public private(set) var sums: [UInt32]
    public private(set) var count = 0
    /// The frames' exposure times, added: the long exposure's.
    public private(set) var seconds = 0.0

    public init(width: Int, height: Int) {
        (self.width, self.height) = (width, height)
        sums = [UInt32](repeating: 0, count: width * height)
    }

    /// Adds a 'btp2' frame (Btp2's layout) of `exposure` seconds, unpacked as it is added.
    public mutating func add(packed bytes: UnsafeRawBufferPointer, bytesPerRow: Int, exposure: Double) {
        let w = width, h = height
        precondition(bytes.count >= bytesPerRow * h && bytesPerRow >= w * 3 / 2, "a frame of \(w) × \(h)")
        sums.withUnsafeMutableBufferPointer { s in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), let out = s.baseAddress else { return }
            for y in 0..<h {
                let row = base + y * bytesPerRow
                let o = out + y * w
                var i = 0, x = 0
                while x < w - 1 {
                    let lo = UInt32(row[i + 2])
                    o[x] &+= UInt32(row[i]) << 4 | (lo & 0xF)
                    o[x + 1] &+= UInt32(row[i + 1]) << 4 | (lo >> 4)
                    i += 3
                    x += 2
                }
            }
        }
        count += 1
        seconds += exposure
    }

    /// Adds sensels already unpacked (a stand-in camera's, tests').
    public mutating func add(sensels: [UInt16], exposure: Double) {
        precondition(sensels.count == sums.count, "a frame of \(width) × \(height)")
        for i in sums.indices { sums[i] &+= UInt32(sensels[i]) }
        count += 1
        seconds += exposure
    }

    /// The mean, 16 times the sensor's levels: 0…65535 for a 12-bit sensor's 0…4095.
    public func mean16() -> [UInt16] {
        guard count > 0 else { return [UInt16](repeating: 0, count: sums.count) }
        let n = UInt64(count), half = UInt64(count) / 2
        return sums.map { UInt16(min(65535, (UInt64($0) * 16 + half) / n)) }
    }

    /// The long exposure as a mosaic DNG. `black`, `white` and `gain` are one frame's (Frame's), the sensor's levels.
    public func dng(pattern: [UInt8], black: Float, white: Float, cameraToXYZ: [Float], gain: Float) -> MosaicDNG {
        var d = MosaicDNG(width: width, height: height, sensels: mean16(), pattern: pattern, black: black * 16,
                          white: min(white * 16, 65535), cameraToXYZ: cameraToXYZ)
        d.baselineExposure = (gain > 0 ? log2(gain) : 0) + log2(Float(max(count, 1)))
        return d
    }

    /// The sum so far, small and in sRGB, as bright as the exposure is long so far: a frame's brightness times the
    /// frames. Rows of RGB bytes, `edge` pixels on the long side at most, as the sensor reads (not turned upright).
    public func preview(edge: Int, pattern: [UInt8], black: Float, white: Float, cameraToXYZ: [Float],
                        gain: Float) -> (width: Int, height: Int, rgb: Data) {
        let blocksW = width / 2, blocksH = height / 2
        let step = max(1, Int((Double(max(blocksW, blocksH)) / Double(max(edge, 16))).rounded(.up)))
        let pw = max(1, blocksW / step), ph = max(1, blocksH / step)
        let toSRGB: [Float] = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]
        let m = MosaicDNG.multiply(toSRGB, cameraToXYZ)
        // The sum over N frames, each scaled as one frame would be: brighter as N grows.
        let scale = max(gain, 0) / max(white - black, 1)
        let floor = black * Float(count)
        var out = [UInt8](repeating: 0, count: pw * ph * 3)
        var c: [Float] = [0, 0, 0], n: [Float] = [0, 0, 0]
        for y in 0..<ph {
            for x in 0..<pw {
                c = [0, 0, 0]; n = [0, 0, 0]
                let bx = x * step * 2, by = y * step * 2
                for k in 0..<4 {
                    let colour = Int(pattern[k])
                    c[colour] += Float(sums[(by + k / 2) * width + bx + k % 2]) - floor
                    n[colour] += 1
                }
                let cam = (0..<3).map { i in c[i] / max(n[i], 1) * scale }
                for i in 0..<3 {
                    let lin = max(0, min(1, m[i * 3] * cam[0] + m[i * 3 + 1] * cam[1] + m[i * 3 + 2] * cam[2]))
                    let s = lin <= 0.0031308 ? 12.92 * lin : 1.055 * pow(lin, 1 / 2.4) - 0.055
                    out[(y * pw + x) * 3 + i] = UInt8((s * 255).rounded())
                }
            }
        }
        return (pw, ph, Data(out))
    }
}
