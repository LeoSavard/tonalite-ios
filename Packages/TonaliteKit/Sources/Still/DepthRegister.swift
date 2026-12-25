// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The depth map as DNG 1.7.1 asks for it ("Depth Maps"): it "should match the field of view of the main image ... if
// the depth map is resized to match the size of the main image, the pixels should correspond", and "no holes are
// allowed in depth maps": where nothing was measured, an estimate. The LiDAR's map is 4:3 (320 × 240 on an
// iPhone 17 Pro) where the mosaic is 4224 × 3024, so it is resampled onto the mosaic's view through both cameras'
// intrinsics (AVFoundation registers the LiDAR's depth to the main camera: one optical centre), then its holes and
// the edges it doesn't reach are filled from what was measured around them (pull-push: averages over ever larger
// blocks, brought back down). For another lens's frame, and for how the hand turned the phone between the frame and the
// map, the map's points are moved in space: the lenses are a centimetre or two apart, which is nothing far away and
// a tenth of the telephoto's picture half a metre away. Plain Swift, tested on Linux.

import Foundation

extension DepthMap {
    /// Whether a value is a measurement.
    static func measured(_ m: Float) -> Bool { m.isFinite && m > 0 }

    /// This map resampled onto a frame of `frameWidth` × `frameHeight`: the frame's aspect at this map's number of
    /// rows, each sample where the frame's pixels at its place look. `frameIntrinsics` are the frame's (in its
    /// pixels), `intrinsics` this map's (in `reference`'s pixels), both row-major 3 × 3. Without both, the map is
    /// taken to see what the frame sees, stretched to its aspect. Places the map doesn't reach are holes (0).
    public func registered(toFrame frameWidth: Int, _ frameHeight: Int, frameIntrinsics: [Double]?,
                           intrinsics: [Double]?, reference: (width: Int, height: Int)?) -> DepthMap {
        let outH = height
        let outW = max(1, Int((Double(frameWidth) * Double(outH) / Double(frameHeight)).rounded()))
        // Frame pixel → this map's pixel, as two affine maps (one per axis): no rotation between the two cameras.
        var ax = Double(width) / Double(frameWidth), bx = 0.0
        var ay = Double(height) / Double(frameHeight), by = 0.0
        if let kf = frameIntrinsics, kf.count == 9, let kd = intrinsics, kd.count == 9, let ref = reference,
           ref.width > 0, ref.height > 0, kf[0] > 0, kf[4] > 0 {
            let sx = Double(width) / Double(ref.width), sy = Double(height) / Double(ref.height)
            // x_d = (fx_d (x_f − cx_f) / fx_f + cx_d) · sx
            ax = kd[0] / kf[0] * sx
            bx = (kd[2] - kd[0] * kf[2] / kf[0]) * sx
            ay = kd[4] / kf[4] * sy
            by = (kd[5] - kd[4] * kf[5] / kf[4]) * sy
        }
        let fx = Double(frameWidth) / Double(outW), fy = Double(frameHeight) / Double(outH)
        var out = [Float](repeating: 0, count: outW * outH)
        for j in 0..<outH {
            let yd = ay * (Double(j) + 0.5) * fy + by - 0.5
            for i in 0..<outW {
                let xd = ax * (Double(i) + 0.5) * fx + bx - 0.5
                out[j * outW + i] = sample(xd, yd)
            }
        }
        return DepthMap(width: outW, height: outH, metres: out)
    }

    /// The same onto a frame of another lens, or taken while the phone was turned otherwise. `fromMain`: where that lens is
    /// against the main one (`Shot.Camera.fromMain`: row-major 3 × 4, millimetres; nil for the main one's own frame);
    /// `turned`: the main camera's turn from the frame's moment to the map's (row-major 3 × 3; nil for none known).
    /// How far the phone moved meanwhile is not known. Where an intrinsic matrix is missing, as `registered` above.
    public func registered(toFrame frameWidth: Int, _ frameHeight: Int, frameIntrinsics: [Double]?, intrinsics: [Double]?,
                           reference: (width: Int, height: Int)?, fromMain: [Double]?, turned: [Double]?) -> DepthMap {
        guard fromMain != nil || turned != nil, let kf = frameIntrinsics, kf.count == 9, let kd = intrinsics, kd.count == 9,
              let ref = reference, ref.width > 0, ref.height > 0, kf[0] > 0, kf[4] > 0 else {
            return registered(toFrame: frameWidth, frameHeight, frameIntrinsics: frameIntrinsics, intrinsics: intrinsics, reference: reference)
        }
        let place = fromMain.flatMap { m in m.count == 12 ? Rotation.nearest([m[0], m[1], m[2], m[4], m[5], m[6], m[8], m[9], m[10]]).map { ($0, (m[3] / 1000, m[7] / 1000, m[11] / 1000)) } : nil }
            ?? (.identity, (0, 0, 0))
        let turn = turned.flatMap { $0.count == 9 ? Rotation.nearest($0) : nil } ?? .identity
        let outH = height, outW = max(1, Int((Double(frameWidth) * Double(outH) / Double(frameHeight)).rounded()))
        let (sx, sy) = (Double(width) / Double(ref.width), Double(height) / Double(ref.height))
        var out = [Float](repeating: 0, count: outW * outH)
        for j in 0..<outH {
            for i in 0..<outW {
                let ray = (((Double(i) + 0.5) * Double(frameWidth) / Double(outW) - kf[2]) / kf[0],
                           ((Double(j) + 0.5) * Double(frameHeight) / Double(outH) - kf[5]) / kf[4], 1.0)
                // The distance along this ray at which the map, seen from its own place, agrees: from far away in, a few
                // times (the lenses are near each other, so each is far nearer than the one before).
                var z = 1e6, found = false
                for _ in 0..<8 {
                    let p = place.0.back((ray.0 * z - place.1.0, ray.1 * z - place.1.1, ray.2 * z - place.1.2))
                    let d = turn.apply(p)
                    guard d.2 > 0 else { found = false; break }
                    let (u, v) = (d.0 / d.2, d.1 / d.2)
                    let m = Double(sample((kd[0] * u + kd[2]) * sx - 0.5, (kd[4] * v + kd[5]) * sy - 0.5))
                    found = m > 0
                    guard found else { break }
                    let q = place.0.apply(turn.back((u * m, v * m, m)))
                    let next = q.2 + place.1.2
                    let done = abs(next - z) < 1e-4 * z
                    z = next
                    guard z > 0 else { found = false; break }
                    if done { break }
                }
                if found { out[j * outW + i] = Float(z) }
            }
        }
        return DepthMap(width: outW, height: outH, metres: out)
    }

    /// Bilinear among the four neighbours that were measured; 0 outside the map or where none was.
    func sample(_ x: Double, _ y: Double) -> Float {
        guard x > -0.5, y > -0.5, x < Double(width) - 0.5, y < Double(height) - 0.5 else { return 0 }
        let x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down))
        let tx = Float(x - Double(x0)), ty = Float(y - Double(y0))
        var sum: Float = 0, weight: Float = 0
        for (dx, dy, w) in [(0, 0, (1 - tx) * (1 - ty)), (1, 0, tx * (1 - ty)), (0, 1, (1 - tx) * ty), (1, 1, tx * ty)] {
            let xx = min(max(x0 + dx, 0), width - 1), yy = min(max(y0 + dy, 0), height - 1)
            let m = metres[yy * width + xx]
            if Self.measured(m), w > 0 { sum += m * w; weight += w }
        }
        return weight > 0 ? sum / weight : 0
    }

    /// Every hole filled from the measurements around it: nil if nothing at all was measured.
    public func filled() -> DepthMap? {
        guard let level = Self.pullPush(metres, width, height) else { return nil }
        return DepthMap(width: width, height: height, metres: level)
    }

    /// The share of the map that was measured, not estimated.
    public var measuredShare: Double {
        Double(metres.lazy.filter(Self.measured).count) / Double(max(1, metres.count))
    }

    /// Pull: each 2 × 2 block's mean of what it holds, up to a level with no hole (or one sample). Push: each hole
    /// takes the coarser level's value where it lies, bilinear.
    private static func pullPush(_ m: [Float], _ w: Int, _ h: Int) -> [Float]? {
        guard m.contains(where: measured) else { return nil }
        if !m.contains(where: { !measured($0) }) { return m }
        let cw = (w + 1) / 2, ch = (h + 1) / 2
        var coarse = [Float](repeating: 0, count: cw * ch)
        for y in 0..<ch {
            for x in 0..<cw {
                var sum: Float = 0, n: Float = 0
                for yy in (2 * y)..<min(2 * y + 2, h) {
                    for xx in (2 * x)..<min(2 * x + 2, w) where measured(m[yy * w + xx]) { sum += m[yy * w + xx]; n += 1 }
                }
                coarse[y * cw + x] = n > 0 ? sum / n : 0
            }
        }
        guard let full = pullPush(coarse, cw, ch) else { return nil }
        let up = DepthMap(width: cw, height: ch, metres: full)
        var out = m
        for y in 0..<h {
            for x in 0..<w where !measured(out[y * w + x]) {
                // The fine pixel's centre in the coarse level's pixels.
                out[y * w + x] = up.sample((Double(x) + 0.5) / 2 - 0.5, (Double(y) + 0.5) / 2 - 0.5)
            }
        }
        return out
    }
}
