// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The person's settings, as Tonalité's (tonality-editor, web/src/lib/settings.ts and routes/settings): the output
// space, the clipping warnings a photo starts with, and the hand the scrolling gutter sits on. Kept on this device.

import Export
import Foundation
import Observation

@MainActor @Observable
final class AppSettings {
    static let shared = AppSettings()

    enum Hand: String, CaseIterable { case right, left }

    /// The space new exports are made in. Tonalité's viewport and loupe use it too; here the screen still shows
    /// Display P3 (docs/PORT.md).
    var outputSpace: ExportSettings.Space { didSet { store(outputSpace.rawValue, "outputSpace") } }
    var clipHighlights: Bool { didSet { store(clipHighlights, "clipHighlights") } }
    var clipShadows: Bool { didSet { store(clipShadows, "clipShadows") } }
    var hand: Hand { didSet { store(hand.rawValue, "handedness") } }

    private let defaults = UserDefaults.standard

    private init() {
        outputSpace = ExportSettings.Space(rawValue: defaults.string(forKey: "outputSpace") ?? "") ?? .srgb
        clipHighlights = defaults.bool(forKey: "clipHighlights")
        clipShadows = defaults.bool(forKey: "clipShadows")
        hand = Hand(rawValue: defaults.string(forKey: "handedness") ?? "") ?? .right
    }

    private func store(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
}
