// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Which projection a panorama is drawn on, chosen before it is merged and after (the owner, 2026-12-24: "I couldn't find
// an option to decide for which type of projection I wanted before merging, and after they had merged I couldn't seem
// to find a way to ask for a different projection"): the items of a menu, on the camera's screen (PhotoCamera.swift) and
// in the library (ShotLibrary.swift), each with what it would cost this panorama (Stitch's `Merge.choices`;
// docs/PANORAMA.md, "Which projection").

import Stitch
import SwiftUI

extension Projection {
    var title: String {
        switch self {
        case .flat: "Flat"
        case .cylinder: "Cylinder"
        case .sphere: "Sphere"
        }
    }

    var keeps: String {
        switch self {
        case .flat: "Straight lines stay straight"
        case .cylinder: "Upright lines stay straight"
        case .sphere: "Holds any view, its lines bowed"
        }
    }
}

extension Merge.Choice {
    /// What it would do to this panorama, in a line.
    var words: String {
        guard fits else { return String(format: "Not for this one: it would cut off %.0f %%", leaves * 100) }
        var out = [projection.keeps]
        if leaves >= 0.005 { out.append(String(format: "cuts off the outer %.0f %%", leaves * 100)) }
        if smaller >= 1.02 { out.append(String(format: "%.1f times less fine", smaller)) }
        return out.joined(separator: "; ")
    }
}

/// The projections as a menu's items: the panorama's own first, as Automatic, where it is not merged yet.
struct ProjectionItems: View {
    let choices: [Merge.Choice]
    var automatic = false
    /// The projection asked for; nil, the panorama's own.
    let merge: (Projection?) -> Void

    var body: some View {
        if automatic {
            Button { merge(nil) } label: {
                Text("Automatic")
                if let own = choices.first(where: \.own) {
                    Text(own.projection.title + (own.leaves >= 0.005 ? String(format: "; cuts off the outer %.0f %%", own.leaves * 100) : ""))
                }
            }
            .accessibilityIdentifier("merge.as.automatic")
        }
        ForEach(choices) { c in
            Button { merge(c.projection) } label: {
                Text(c.projection.title)
                Text(c.words)
            }
            .disabled(!c.fits)
            .accessibilityIdentifier("merge.as.\(c.projection.rawValue)")
        }
    }
}
