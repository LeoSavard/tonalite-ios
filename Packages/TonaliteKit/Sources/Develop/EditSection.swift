// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The sections of an edit, as the editor names them (tonality-editor, web/src/lib/state/edit-view.ts `PICKS` and
// web/src/lib/state/look-clipboard.ts): what History's "use a section of it" takes from another version, what a
// copied look carries to another photo, and what a preset keeps. The ids are the web's, so a preset file moves
// between the two. The retouch's spots belong to the photo they were made on and are in no section, as on the web.

import Foundation

public enum EditSection: String, CaseIterable, Codable, Sendable {
    case lens, geometry, wb, grading, light, film, channels, curve, rendering, depth, color, detail, masks

    public var label: String {
        switch self {
        case .lens: "Lens correction"
        case .geometry: "Crop and straighten"
        case .wb: "White balance"
        case .grading: "Colour grading"
        case .light: "Light"
        case .film: "Black & white, film, grain"
        case .channels: "Channels"
        case .curve: "Curve"
        case .rendering: "Tone rendering"
        case .depth: "Depth"
        case .color: "Color mixer"
        case .detail: "Detail"
        case .masks: "Masks"
        }
    }

    /// The sections a look carries unless chosen otherwise: how a photo looks. Lens correction, crop and masks belong
    /// to the photo they were made for.
    public static let look: [EditSection] = [.wb, .light, .film, .curve, .color, .detail]

    /// Takes this section of `source` into `target`; everything else stays.
    public func take(from source: EditRecipe, into target: inout EditRecipe) {
        switch self {
        case .lens:
            target.lens = source.lens
            target.defringe = source.defringe
        case .geometry:
            // A pane is held before one panorama, and a crop made through it is of what it shows: neither means
            // anything on another photo, which keeps its own.
            if source.geometry?.pane == nil, target.geometry?.pane == nil { target.geometry = source.geometry }
        case .wb:
            target.whiteBalance = source.whiteBalance
            // Apple's ProRAW tone map is the phone's camera profile, which the web keeps with the white balance.
            target.cameraToneMap = source.cameraToneMap
            target.cameraProfile = source.cameraProfile
        case .grading:
            target.grading = source.grading
            // A LUT is a grade too.
            target.lut = source.lut
        case .light:
            target.exposure = source.exposure
            target.contrast = source.contrast
            target.whites = source.whites
            target.blacks = source.blacks
            target.highlights = source.highlights
            target.shadows = source.shadows
            target.presence = source.presence
            // Clarity comes with the process it was set under (process 3: the server's 14), so it looks as it did.
            target.process = source.clarityCalibrated ? EditRecipe.clarityProcess : 2
        case .film:
            target.monochrome = source.monochrome
            target.film = source.film
            target.grain = source.grain
            // A roll's base and contrast are the same frame to frame.
            target.negative = source.negative
        case .channels:
            target.channels = source.channels
        case .curve:
            target.curve = source.curve
        case .rendering:
            target.perChannel = source.perChannel
            target.toWhite = source.toWhite
            target.gamutMap = source.gamutMap
            // The process goes with the rendering: it decides where Blacks and Whites at 0 sit, so the tones come
            // across as they look. Processes 2 and 3 differ in Clarity alone, which is Light's: between them the
            // target keeps its own.
            target.process = source.process >= 2 ? (target.clarityCalibrated ? EditRecipe.clarityProcess : 2) : source.process
        case .depth:
            target.lensBlur = source.lensBlur
            target.haze = source.haze
        case .color:
            target.mixer = source.mixer
            target.mixerScene = source.mixerScene
            target.saturation = source.saturation
            target.vibrance = source.vibrance
            target.primaries = source.primaries
        case .detail:
            target.detail = source.detail
        case .masks:
            target.masks = source.masks
        }
    }

    /// Takes `sections` of `source` into `target`, in place; everything else stays.
    public static func take(_ sections: some Sequence<EditSection>, from source: EditRecipe, into target: inout EditRecipe) {
        for s in sections { s.take(from: source, into: &target) }
    }

    /// The sections, by label, in the editor's order: "White balance, Light and Curve".
    public static func describe(_ sections: some Sequence<EditSection>) -> String {
        let chosen = Set(sections)
        let labels = allCases.filter(chosen.contains).map(\.label)
        guard let last = labels.last else { return "nothing" }
        return labels.count > 1 ? "\(labels.dropLast().joined(separator: ", ")) and \(last)" : last
    }
}
