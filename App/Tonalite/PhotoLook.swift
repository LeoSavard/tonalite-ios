// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The look of the photo camera's picture (docs/PHOTO-MODE.md, "The look"; the owner, 2026-12-27: "give the photo camera a
// preview of […] what a developed frame would look like […] by applying a saved preset from the library to the viewport"):
// "Developed", a new photo as the editor opens it, or one of the person's presets. The screen shows it live (Render's
// LiveDevelop) and the photo opens with it: what was seen is what opens, a version of its History, the photo as it was
// taken before it. No web file: the web has no camera; the preset is the web's (web/src/lib/state/presets.ts).
//
// The preset chosen is kept beside the shot, in its folder, as the preset's own file: the photo keeps the look it was
// taken with whatever becomes of the preset, and a merge made later in that folder opens with it too.

import Develop
import Foundation
import Render
import Server
import Still

enum PhotoLook {
    /// The preset chosen, by its id; empty is Developed. One since removed is Developed again.
    static let key = "photo.look"
    /// In the shot's folder: the preset's file, as Export writes it.
    nonisolated static let fileName = "look.json"

    @MainActor static var chosen: Preset? {
        guard let id = UserDefaults.standard.string(forKey: key), !id.isEmpty else { return nil }
        return PresetStore.shared.presets.first { $0.id == id }
    }

    /// What the camera's frames are developed with: a new photo's edit with `preset` applied, and what that names, brought
    /// as the editor brings it. A LUT, a stock or a server's stock that isn't there is left out, as in the editor.
    @MainActor static func drawn(_ preset: Preset?, on gpu: GPU) async -> LiveDevelop.Look {
        var recipe = EditRecipe()
        guard let preset else { return .developed }
        preset.apply(to: &recipe)
        let table = recipe.lut.flatMap { l in LutLibrary.shared.table(l.id).flatMap { try? LookTable($0, id: l.id, gpu: gpu) } }
        let stock: StockModel? = if let id = recipe.monochrome?.stock { await StockShelf.shared.model(id) } else { nil }
        let slide: SlideStock? = if let id = recipe.film?.stock, !id.isEmpty, recipe.monochrome == nil {
            try? await ColourStocks.shared.stock(id)
        } else { nil }
        return .init(recipe, table: table, stock: stock, slide: slide)
    }

    /// The look chosen, for the app's log: a preset's name is the person's, and isn't said.
    @MainActor static func words(_ preset: Preset?, _ look: LiveDevelop.Look) -> String {
        preset == nil ? "Developed" : "a preset, " + look.words
    }

    /// Kept with the shot in `folder`; nothing for Developed. A look that cannot be written leaves the photo as it was
    /// taken: never a reason to lose it.
    /// `cost`, what drawing it took on this phone, goes with the shot's notes.
    nonisolated static func keep(_ preset: Preset?, in folder: URL, cost: String? = nil) {
        if let cost, var shot = try? Shot.read(folder) {
            shot.notes.append(cost)
            try? shot.write(folder)
        }
        guard let data = try? preset?.file() else { return }
        try? data.write(to: folder.appendingPathComponent(fileName), options: .atomic)
    }

    /// The look the photo at `url` was taken with, from its shot's folder.
    nonisolated static func kept(beside url: URL) -> Preset? {
        let file = url.deletingLastPathComponent().appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? Preset.read(data, fileName: fileName).preset
    }
}
