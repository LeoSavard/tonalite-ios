// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the developer and the development do to a black-and-white negative: Tonalité's own (tonality-editor,
// crates/color/src/developer.rs and shaders/develop/developer.wgsl; DESIGN.md §7, "Developers"), translated.
//
// Three effects, from the photographic literature rather than any one formula's datasheet:
// - Adjacency. Developer exhausts where the negative is dense and stays fresh where it is thin, and both diffuse a
//   fraction of a millimetre: next to an edge the dense side develops further and the thin side less (the Eberhard
//   effect, Mackie lines). In log exposure that is x + a·(x − blur(x)), with the blur's reach in millimetres on the
//   negative. Tonalité reads the blurred exposure from a low-resolution map of the whole frame; this app has no such
//   map yet, so adjacency is not drawn here (docs/PORT.md).
// - Compensation. A dilute or exhausted developer slows down in the highlights: above a knee the density grows more
//   slowly, holding highlights a print would otherwise lose.
// - Development. Longer or shorter development (the zone system's N+ and N−) raises or lowers the negative's contrast
//   above its speed point in the shadows; shadows barely move.
//
// Each developer is a mix of the first two, with what it does to grain: solvent developers shrink it, sharp ones show
// it; a staining developer's stain sits on the dense parts and hides their grain.

import Foundation

/// A developer's effects.
public struct Developer: Sendable, Hashable {
    /// Adjacency: how far a pixel's log exposure moves from its surroundings', as a share of the difference.
    public var adjacency: Double
    /// How far the developer diffuses, in millimetres on a 35 mm negative: the adjacency blur's standard deviation.
    public var reachMM: Double
    /// Compensation: how much less density grows above the knee (0 none, 1 none at all).
    public var compensation: Double
    /// Grain, as a factor on the grain's strength.
    public var grain: Double
    /// A staining developer's grain masking: how much of the grain the stain hides at the white point.
    public var stain: Double

    /// The developers by id, as `Monochrome.developer` names them. An id this version doesn't know is the standard
    /// developer: the negative still develops, as any developer would develop it.
    public static func named(_ id: String) -> Developer {
        switch id {
        // A solvent fine-grain developer: finer grain, no edge effects.
        case "fine-grain": Developer(adjacency: 0, reachMM: 0.1, compensation: 0, grain: 0.75, stain: 0)
        // A dilute high-acutance developer: strong edges over a short reach, grain shown off.
        case "acutance": Developer(adjacency: 0.35, reachMM: 0.08, compensation: 0.1, grain: 1.2, stain: 0)
        // A compensating developer (two-bath, highly dilute or stand development): highlights held, broad edges.
        case "compensating": Developer(adjacency: 0.25, reachMM: 0.3, compensation: 0.45, grain: 1, stain: 0)
        // A staining developer (pyro's kind): the stain compensates and hides the highlights' grain; tanning sharpens
        // edges a little.
        case "staining": Developer(adjacency: 0.2, reachMM: 0.15, compensation: 0.3, grain: 1, stain: 0.5)
        // A standard general-purpose developer: none of it.
        default: Developer(adjacency: 0, reachMM: 0.1, compensation: 0, grain: 1, stain: 0)
        }
    }

    /// Development N−2 … N+2 → the negative's contrast above its speed point, as a factor: the zone system's N+1 fits
    /// four zones of the subject into five of the negative.
    public static func gamma(_ n: Double) -> Double { 5 / (5 - clamp(n, -2, 2)) }

    /// Development N → a factor on the grain: longer development grows it, shorter shrinks it.
    public static func developmentGrain(_ n: Double) -> Double { 1 + 0.15 * clamp(n, -2, 2) }

    /// Where development starts to tell, in stops from middle grey: the shadows a negative's speed is read at.
    static let speedPoint = -2.5
    /// Where a compensating developer starts to hold back, in stops from middle grey: the light midtones.
    static let knee = 1.5

    /// ln(1 + eᵘ): a hinge, flat below 0 and rising with slope 1 above, rounded over about a stop.
    static func softplus(_ u: Double) -> Double { u > 0 ? u + log(1 + exp(-u)) : log(1 + exp(u)) }

    /// The film's exposure `e` as the developer leaves it (Tonalité's `developer_apply`). `local`: the exposure around
    /// it, log2 over middle grey; `adjacency` 0 where there is no map. `gamma` and `compensation` as `DevelopParameters`
    /// holds them.
    static func apply(_ e: Double, local: Double, adjacency: Double, gamma: Double, compensation: Double) -> Double {
        // The standard developer at normal development does nothing, exactly.
        if e <= 1e-10 || (adjacency == 0 && gamma == 1 && compensation == 0) { return e }
        var x = log2(e / 0.18)
        // Adjacency: away from the surroundings, as fresh developer at an edge's thin side and exhausted at its dense
        // one push the two apart.
        x += adjacency * (x - local)
        // Development: contrast times `gamma` above the speed point, rounded into the shadows below it.
        x += (gamma - 1) * softplus(x - speedPoint)
        // Compensation: density grows by 1 − `compensation` as much above the knee.
        x -= compensation * softplus(x - knee)
        return 0.18 * exp2(x)
    }
}
