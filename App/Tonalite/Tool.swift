// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The editor's tools as data, named, grouped and scaled as in Tonalité's editor (tonality-editor,
// web/src/lib/editor/catalog.ts): groups in the tool strip, tools as tabs in a group, sliders in a tool. Only what the
// develop step can do yet is listed; the other groups come with their milestones.

import ColorScience
import Develop
import SwiftUI

/// One entry of the tool strip.
enum ToolGroup: String, CaseIterable, Identifiable {
    case light, colour

    var id: Self { self }

    var label: String {
        switch self {
        case .light: "Light"
        case .colour: "Colour"
        }
    }

    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .colour: "circle.hexagongrid"
        }
    }

    var tools: [Tool] {
        switch self {
        case .light: [.light]
        case .colour: [.whiteBalance, .mixer]
        }
    }
}

/// One tool: a set of sliders, a tab of its group.
enum Tool: String, CaseIterable, Identifiable {
    case light, whiteBalance, mixer

    var id: Self { self }

    var label: String {
        switch self {
        case .light: "Light"
        case .whiteBalance: "White balance"
        case .mixer: "Mixer"
        }
    }

    var group: ToolGroup { ToolGroup.allCases.first { $0.tools.contains(self) }! }

    var adjustments: [Adjustment] {
        switch self {
        case .light: [.exposure, .contrast, .highlights, .shadows]
        case .whiteBalance: [.temperature, .tint]
        case .mixer: [.saturation]
        }
    }
}

/// One slider: its scale on screen, and how it reads and writes the recipe.
enum Adjustment: String, CaseIterable, Identifiable {
    case exposure, contrast, highlights, shadows, temperature, tint, saturation

    var id: Self { self }

    var label: String {
        switch self {
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .temperature: "Temperature"
        case .tint: "Tint"
        case .saturation: "Saturation"
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .exposure: -5...5
        case .contrast: -70...100
        case .highlights, .shadows, .saturation: -100...100
        case .temperature: 2000...12000
        case .tint: -150...150
        }
    }

    var step: Double {
        switch self {
        case .exposure: 0.01
        case .temperature: 10
        default: 1
        }
    }

    /// Where the detent is, and what a double tap goes back to: the camera's white for white balance.
    func defaultValue(asShot: WhiteBalance) -> Double {
        switch self {
        case .temperature: asShot.temperature.rounded()
        case .tint: asShot.tint.rounded()
        default: 0
        }
    }

    var bipolar: Bool { self != .temperature }

    /// White balance's tracks show which way is which, as in Tonalité.
    var gradient: [Color]? {
        switch self {
        case .temperature: [Color(hex: 0x5F7FB6), Color(hex: 0x9AA0A6), Color(hex: 0xC9A15F)]
        case .tint: [Color(hex: 0x6F9F6F), Color(hex: 0x9AA0A6), Color(hex: 0xB07AA6)]
        default: nil
        }
    }

    func format(_ v: Double) -> String {
        switch self {
        case .exposure: "\(signed(v, decimals: 2)) EV"
        case .temperature: "\(Int(v.rounded())) K"
        default: signed(v, decimals: 0)
        }
    }

    func value(_ recipe: EditRecipe, asShot: WhiteBalance) -> Double {
        let wb = recipe.whiteBalance ?? asShot
        return switch self {
        case .exposure: recipe.exposure
        case .contrast: recipe.contrast * 100
        case .highlights: recipe.highlights * 100
        case .shadows: recipe.shadows * 100
        case .saturation: recipe.saturation * 100
        case .temperature: recipe.whiteBalance == nil ? defaultValue(asShot: asShot) : wb.temperature
        case .tint: recipe.whiteBalance == nil ? defaultValue(asShot: asShot) : wb.tint
        }
    }

    func set(_ v: Double, in recipe: inout EditRecipe, asShot: WhiteBalance) {
        switch self {
        case .exposure: recipe.exposure = v
        case .contrast: recipe.contrast = v / 100
        case .highlights: recipe.highlights = v / 100
        case .shadows: recipe.shadows = v / 100
        case .saturation: recipe.saturation = v / 100
        case .temperature, .tint:
            let shown = WhiteBalance(
                temperature: Adjustment.temperature.value(recipe, asShot: asShot),
                tint: Adjustment.tint.value(recipe, asShot: asShot))
            var wb = recipe.whiteBalance ?? shown
            if self == .temperature { wb.temperature = v } else { wb.tint = v }
            // Back on both of the camera's values is as shot: no white balance in the recipe.
            let atDefault = abs(wb.temperature - Adjustment.temperature.defaultValue(asShot: asShot)) < 0.5
                && abs(wb.tint - Adjustment.tint.defaultValue(asShot: asShot)) < 0.5
            recipe.whiteBalance = atDefault ? nil : wb
        }
    }

    func isDefault(_ recipe: EditRecipe, asShot: WhiteBalance) -> Bool {
        abs(value(recipe, asShot: asShot) - defaultValue(asShot: asShot)) < step / 2
    }
}

private func signed(_ v: Double, decimals: Int) -> String {
    let r = v.rounded(toPlaces: decimals)
    let text = abs(r).formatted(.number.precision(.fractionLength(decimals)))
    // A minus sign, as typeset text has; a plus on positive values; zero bare.
    return r > 0 ? "+" + text : r < 0 ? "−" + text : text
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}
