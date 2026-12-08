// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The sky's edge. An iPhone photo carries Apple's semantic sky matte, a third of the photo's size each way (Core
// Image's `semanticSegmentationSkyMatte`); scaled up as it is, it leaves a halo a few pixels wide along every edge
// against the sky once the sky is darkened. Here it is brought to the photo's own resolution by a colour guided
// filter with the photo as its guide (He, Sun and Tang, "Guided Image Filtering", TPAMI 2013, the colour-line model
// of its §3.5), in its fast form (He and Sun, "Fast Guided Filter", arXiv:1505.00996, 2015): the statistics on a
// grid of at most 2048 texels along the long edge, the model applied against the full-resolution guide, which is
// where the edges come from. The owner chose this by eye on 2026-12-08, over Apple's matte as it is and over the
// matte steepened before the filter (tonality-editor, docs/HANDOFF.md, waiting item 3).
//
// In double precision; Shaders/SkyMatte.metal does the same on the GPU, and the Mac's evidence holds the two
// together (docs/CI.md).

import ColorScience
import Develop
import Foundation

public enum SkyMatte {
    /// The statistics' grid, at most this many texels along its long edge: the frame is averaged down by a whole
    /// number to fit. Against the filter at full resolution, on the owner's ProRAW at 3456 pixels across (grid 1728),
    /// the matte differs by 0.2 to 0.6 in 255 on average, 3 at the 99th percentile.
    public static let gridLongEdge = 2048
    /// The window's radius, a share of the frame's long edge: 16 pixels on a frame 3456 pixels across, as chosen.
    public static let radiusShare = 16.0 / 3456.0
    /// The regularisation, in the guide's units (display-encoded, 0 to 1) squared: a window whose colours vary less
    /// than about 0.01 takes the matte's mean, one with an edge follows the edge.
    public static let eps = 1e-4
    /// The guide is the photo as decoded, each channel one stop up, clipped at 1 and sRGB-encoded: the picture the
    /// owner judged the filter on.
    public static let guideGain = 2.0

    /// How many of the frame's pixels a grid texel averages in each direction.
    public static func scale(width: Int, height: Int) -> Int {
        max(1, (max(width, height) + gridLongEdge - 1) / gridLongEdge)
    }

    /// The window's radius on the grid, in texels.
    public static func radius(width: Int, height: Int) -> Int {
        let s = Double(scale(width: width, height: height))
        return max(1, Int((radiusShare * Double(max(width, height)) / s).rounded()))
    }

    /// A pixel's guide: linear RGB to display-encoded RGB in 0…1.
    public static func guide(_ c: RGB) -> RGB {
        func encode(_ v: Double) -> Double { SRGB.encode(min(max(guideGain * v, 0), 1)) }
        return RGB(encode(c.x), encode(c.y), encode(c.z))
    }

    /// Apple's matte at pixel (x, y) of a frame `width` × `height`: bilinear between its texels' centres, clamped at
    /// its edges. `matte` is `matteWidth` × `matteHeight` values in 0…1, row by row, upright as the frame is.
    public static func coarse(
        _ matte: [Double], matteWidth: Int, matteHeight: Int, x: Int, y: Int, width: Int, height: Int
    ) -> Double {
        let fx = (Double(x) + 0.5) * Double(matteWidth) / Double(width) - 0.5
        let fy = (Double(y) + 0.5) * Double(matteHeight) / Double(height) - 0.5
        return bilinear(matte, matteWidth, matteHeight, fx, fy)
    }

    /// The refined matte of a frame of linear RGB (`width` × `height`, row by row, three values a pixel), from
    /// Apple's matte for it: one value in 0…1 a pixel, 1 the sky.
    public static func refine(
        rgb: [Float], width: Int, height: Int, matte: [Float], matteWidth: Int, matteHeight: Int
    ) -> [Double] {
        let s = scale(width: width, height: height), r = radius(width: width, height: height)
        let gw = (width + s - 1) / s, gh = (height + s - 1) / s
        let n = gw * gh
        let coarseMatte = matte.map(Double.init)
        func pixel(_ x: Int, _ y: Int) -> RGB {
            let i = 3 * (y * width + x)
            return RGB(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
        }
        // The guide and Apple's matte averaged down onto the grid.
        var guides = [RGB](repeating: .zero, count: n), inputs = [Double](repeating: 0, count: n)
        for ty in 0..<gh {
            for tx in 0..<gw {
                var sum = RGB.zero, p = 0.0, count = 0.0
                for y in (ty * s)..<min(ty * s + s, height) {
                    for x in (tx * s)..<min(tx * s + s, width) {
                        sum += guide(pixel(x, y))
                        p += coarse(
                            coarseMatte, matteWidth: matteWidth, matteHeight: matteHeight, x: x, y: y, width: width,
                            height: height)
                        count += 1
                    }
                }
                guides[ty * gw + tx] = sum / count
                inputs[ty * gw + tx] = p / count
            }
        }
        // The window means: of the guide, of the input, of their products and of the guide's own (its covariance).
        func mean(_ v: [Double]) -> [Double] { box(v, gw, gh, r) }
        let channels = (0..<3).map { c in guides.map { $0[c] } }
        let meanI = channels.map(mean)
        let meanP = mean(inputs)
        let meanIP = channels.map { ch in mean(zip(ch, inputs).map(*)) }
        var meanII = [[Double]](repeating: [], count: 9)
        for u in 0..<3 {
            for v in u..<3 { meanII[u * 3 + v] = mean(zip(channels[u], channels[v]).map(*)) }
        }
        // Each window's linear model q = a·I + b: a = (Σ + εU)⁻¹ cov(I, p), b = mean(p) − a·mean(I).
        var a = [[Double]](repeating: [Double](repeating: 0, count: n), count: 3)
        var b = [Double](repeating: 0, count: n)
        for k in 0..<n {
            let m = RGB(meanI[0][k], meanI[1][k], meanI[2][k])
            func sigma(_ u: Int, _ v: Int) -> Double {
                meanII[min(u, v) * 3 + max(u, v)][k] - m[u] * m[v] + (u == v ? eps : 0)
            }
            let cov = RGB(meanIP[0][k], meanIP[1][k], meanIP[2][k]) - m * meanP[k]
            let model = solve(
                (sigma(0, 0), sigma(0, 1), sigma(0, 2), sigma(1, 1), sigma(1, 2), sigma(2, 2)), cov)
            for c in 0..<3 { a[c][k] = model[c] }
            b[k] = meanP[k] - (model * m).sum()
        }
        // The models averaged over the windows that hold each texel, then applied at every pixel.
        let ma = a.map(mean), mb = mean(b)
        return (0..<(width * height)).map { i in
            let (x, y) = (i % width, i / width)
            let fx = (Double(x) + 0.5) / Double(s) - 0.5, fy = (Double(y) + 0.5) / Double(s) - 0.5
            let model = RGB(
                bilinear(ma[0], gw, gh, fx, fy), bilinear(ma[1], gw, gh, fx, fy), bilinear(ma[2], gw, gh, fx, fy))
            let q = (model * guide(pixel(x, y))).sum() + bilinear(mb, gw, gh, fx, fy)
            return min(max(q, 0), 1)
        }
    }

    /// (Σ)⁻¹ v for a symmetric 3 × 3 matrix given by its upper triangle (00, 01, 02, 11, 12, 22), by its cofactors.
    static func solve(_ m: (Double, Double, Double, Double, Double, Double), _ v: RGB) -> RGB {
        let (a00, a01, a02, a11, a12, a22) = m
        let i00 = a11 * a22 - a12 * a12, i01 = a02 * a12 - a01 * a22, i02 = a01 * a12 - a02 * a11
        let i11 = a00 * a22 - a02 * a02, i12 = a01 * a02 - a00 * a12, i22 = a00 * a11 - a01 * a01
        let det = a00 * i00 + a01 * i01 + a02 * i02
        return RGB(
            i00 * v.x + i01 * v.y + i02 * v.z, i01 * v.x + i11 * v.y + i12 * v.z, i02 * v.x + i12 * v.y + i22 * v.z
        ) / det
    }

    /// A box mean of radius `r`, across then down; at the edge the window is cut and the mean is over what remains
    /// (as `LocalMap`'s, and the same kernel on the GPU).
    static func box(_ v: [Double], _ w: Int, _ h: Int, _ r: Int) -> [Double] {
        func pass(_ v: [Double], across: Bool) -> [Double] {
            var out = v
            for y in 0..<h {
                for x in 0..<w {
                    var sum = 0.0, n = 0.0
                    for k in -r...r {
                        let (px, py) = across ? (x + k, y) : (x, y + k)
                        guard px >= 0, px < w, py >= 0, py < h else { continue }
                        sum += v[py * w + px]
                        n += 1
                    }
                    out[y * w + x] = sum / n
                }
            }
            return out
        }
        return pass(pass(v, across: true), across: false)
    }

    /// `v` (`w` × `h`, row by row) at `(fx, fy)` in texels, 0 the first texel's centre: bilinear, clamped.
    static func bilinear(_ v: [Double], _ w: Int, _ h: Int, _ fx: Double, _ fy: Double) -> Double {
        let x0 = fx.rounded(.down), y0 = fy.rounded(.down)
        let tx = fx - x0, ty = fy - y0
        func at(_ x: Int, _ y: Int) -> Double { v[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)] }
        let (x, y) = (Int(x0), Int(y0))
        let top = at(x, y) * (1 - tx) + at(x + 1, y) * tx
        let bottom = at(x, y + 1) * (1 - tx) + at(x + 1, y + 1) * tx
        return top * (1 - ty) + bottom * ty
    }
}
