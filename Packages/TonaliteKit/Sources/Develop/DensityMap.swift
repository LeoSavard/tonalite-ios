// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Black and white's adjacency map, and colour film's halation: Tonalité's density map (tonality-editor, crates/color/src/maps.rs,
// shaders/client/map_down.wgsl and density_blur.wgsl, web/src/lib/gpu/develop.ts `buildDensityMap`; DESIGN.md §7,
// "Developers"), translated. Shaders/Develop.metal makes the same map on the GPU (`density_exposure`, `density_blur`).
//
// The frame averaged down by a whole number to at most 1,024 pixels on its long edge, developed to the film's log
// exposure (stops from middle grey), blurred by a Gaussian over the developer's reach: the exposure a pixel's
// surroundings gave the film, which adjacency pushes the pixel away from (`Developer.apply`).

import ColorScience
import Foundation

public struct DensityMap: Sendable {
    /// The map's long edge, at most (Tonalité's `MAP_LONG`).
    public static let longEdge = 1024

    /// How many of the frame's pixels a texel averages each way (Tonalité's `map_scale`).
    public static func scale(width: Int, height: Int) -> Int {
        max(1, (max(width, height) + longEdge - 1) / longEdge)
    }

    public let width: Int
    public let height: Int
    /// The frame's pixels per texel, each way.
    public let scale: Int
    /// Log₂ exposure over middle grey (black and white), or the red layer's exposure (colour film's halation), row by
    /// row.
    public let values: [Double]

    /// The map of a frame `width` × `height` pixels (`rgb`: linear Rec. 2020 triples, as decoded), for the edit
    /// `parameters` (black and white with a developer that has adjacency, or colour film's halation).
    public init(rgb: [Float], width: Int, height: Int, parameters p: DevelopParameters) {
        let k = Self.scale(width: width, height: height)
        let w = (width + k - 1) / k, h = (height + k - 1) / k
        self.width = w
        self.height = h
        scale = k
        var exposure = [Double](repeating: 0, count: w * h)
        for ty in 0..<h {
            for tx in 0..<w {
                var sum = RGB.zero
                var n = 0.0
                for y in (ty * k)..<min(ty * k + k, height) {
                    for x in (tx * k)..<min(tx * k + k, width) {
                        let i = 3 * (y * width + x)
                        sum += RGB(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
                        n += 1
                    }
                }
                exposure[ty * w + tx] = Self.mapValue(sum / max(n, 1), p)
            }
        }
        let sigma = Self.sigma(parameters: p, width: width, height: height)
        let across = Self.blur(exposure, width: w, height: h, sigma: sigma, axis: 0)
        values = Self.blur(across, width: w, height: h, sigma: sigma, axis: 1)
    }

    /// What the map holds for a colour as decoded: the develop step's start, without a pixel's surroundings (as
    /// Tonalité's map pass has none). In black and white the film's log exposure; in colour, for halation, the red
    /// layer's exposure (linear), after the scene's look as the develop step has it there.
    static func mapValue(_ input: RGB, _ p: DevelopParameters) -> Double {
        var c = p.primaries * (p.whiteBalance * input) * p.gain
        if let sites = p.sites { c = sites.colour(c) }
        c = Develop.light(c, p, detail: 0)
        guard p.mono else {
            if p.isRAW, (p.mixerOn && p.mixerScene) || p.vibrance != 0 {
                c = ColourSteps.sceneLook(c, p.mixer, bandsOn: p.mixerOn && p.mixerScene, vibrance: p.vibrance)
            }
            return max(c.x, 0)
        }
        return log2(max(Spectral.exposure(c, table: p.monoTable), 1e-6) / 0.18)
    }

    /// The blur's standard deviation in texels: the developer's reach, a share of the frame's long edge.
    public static func sigma(parameters p: DevelopParameters, width: Int, height: Int) -> Double {
        p.developerReach * Double(max(width, height)) / Double(scale(width: width, height: height))
    }

    /// A Gaussian along one axis (0 across, 1 down), at least 0.3 texels, three deviations each way, the edge texel
    /// repeated beyond the edge (Tonalité's `density_blur`).
    static func blur(_ v: [Double], width: Int, height: Int, sigma s: Double, axis: Int) -> [Double] {
        let sigma = max(s, 0.3)
        let reach = Int((3 * sigma).rounded(.up))
        let weights = (-reach...reach).map { exp(-0.5 * Double($0 * $0) / (sigma * sigma)) }
        let total = weights.reduce(0, +)
        var out = v
        for y in 0..<height {
            for x in 0..<width {
                var acc = 0.0
                for (j, i) in (-reach...reach).enumerated() {
                    let xi = axis == 0 ? min(max(x + i, 0), width - 1) : x
                    let yi = axis == 1 ? min(max(y + i, 0), height - 1) : y
                    acc += weights[j] * v[yi * width + xi]
                }
                out[y * width + x] = acc / total
            }
        }
        return out
    }

    /// The map at a point given in its own texels (texel centres at whole numbers), blended from the four around it,
    /// clamped to the edge.
    public func sample(_ x: Double, _ y: Double) -> Double {
        let px = min(max(x, 0), Double(width - 1)), py = min(max(y, 0), Double(height - 1))
        let x0 = Int(px.rounded(.down)), y0 = Int(py.rounded(.down))
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let fx = px - Double(x0), fy = py - Double(y0)
        func at(_ x: Int, _ y: Int) -> Double { values[y * width + x] }
        let top = at(x0, y0) + (at(x1, y0) - at(x0, y0)) * fx
        let bottom = at(x0, y1) + (at(x1, y1) - at(x0, y1)) * fx
        return top + (bottom - top) * fy
    }

    /// The map around pixel (x, y) of the frame it was made from.
    public func around(x: Int, y: Int) -> Double {
        let k = Double(scale)
        return sample((Double(x) + 0.5) / k - 0.5, (Double(y) + 0.5) / k - 0.5)
    }
}
