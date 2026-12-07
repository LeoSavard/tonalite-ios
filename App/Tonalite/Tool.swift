// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The editing controls: one slider each, chosen from a row of chips.

import ColorScience
import Develop
import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case exposure, contrast, highlights, shadows, temperature, tint, saturation

    var id: Self { self }

    var title: LocalizedStringKey {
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

    var symbol: String {
        switch self {
        case .exposure: "plusminus.circle"
        case .contrast: "circle.lefthalf.filled"
        case .highlights: "sun.max"
        case .shadows: "moon"
        case .temperature: "thermometer.medium"
        case .tint: "drop.halffull"
        case .saturation: "paintpalette"
        }
    }

    /// The slider's range, in the slider's own units (see `value` and `set`).
    var range: ClosedRange<Double> {
        switch self {
        case .exposure: -5...5
        case .contrast, .highlights, .shadows, .saturation: -100...100
        // Temperature slides in mireds (even steps to the eye), negated so that right is warmer.
        case .temperature: -1e6 / 2000 ... -1e6 / 15000
        case .tint: -150...150
        }
    }

    /// The slider position for a recipe, `asShot` standing in for an unset white balance.
    func value(_ recipe: EditRecipe, asShot: WhiteBalance) -> Double {
        let wb = recipe.whiteBalance ?? asShot
        return switch self {
        case .exposure: recipe.exposure
        case .contrast: recipe.contrast * 100
        case .highlights: recipe.highlights * 100
        case .shadows: recipe.shadows * 100
        case .saturation: recipe.saturation * 100
        case .temperature: -1e6 / wb.temperature
        case .tint: wb.tint
        }
    }

    func set(_ v: Double, in recipe: inout EditRecipe, asShot: WhiteBalance) {
        var wb = recipe.whiteBalance ?? asShot
        switch self {
        case .exposure: recipe.exposure = v
        case .contrast: recipe.contrast = v / 100
        case .highlights: recipe.highlights = v / 100
        case .shadows: recipe.shadows = v / 100
        case .saturation: recipe.saturation = v / 100
        case .temperature:
            wb.temperature = -1e6 / v
            recipe.whiteBalance = wb
        case .tint:
            wb.tint = v
            recipe.whiteBalance = wb
        }
    }

    /// The control back to its default (white balance: as shot).
    func reset(_ recipe: inout EditRecipe) {
        let d = EditRecipe()
        switch self {
        case .exposure: recipe.exposure = d.exposure
        case .contrast: recipe.contrast = d.contrast
        case .highlights: recipe.highlights = d.highlights
        case .shadows: recipe.shadows = d.shadows
        case .saturation: recipe.saturation = d.saturation
        case .temperature, .tint: recipe.whiteBalance = nil
        }
    }

    func isDefault(_ recipe: EditRecipe) -> Bool {
        var r = recipe
        reset(&r)
        return r == recipe
    }

    func label(_ v: Double) -> String {
        switch self {
        case .exposure: v.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false)))
        case .temperature: "\(Int((-1e6 / v / 10).rounded()) * 10) K"
        case .tint, .contrast, .highlights, .shadows, .saturation:
            Int(v.rounded()).formatted(.number.sign(strategy: .always(includingZero: false)))
        }
    }
}
