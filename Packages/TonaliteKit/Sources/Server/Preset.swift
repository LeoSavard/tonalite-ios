// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Presets (tonality-editor, web/src/lib/state/presets.ts; its DESIGN.md §15, "Presets, copy and paste, sync"): named
// sets of sections and their values, applied like a pasted look, and passed around as files. The web keeps a
// person's presets on their server; the phone keeps them on the phone (the app's PresetStore), and the file is the
// web's, its edit written as the server's `EditParams`, so a preset exported from either opens in the other.

import Develop
import Foundation

public struct Preset: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var sections: [EditSection]
    /// Only the sections' values, taken onto a fresh photo's edit: a preset carries nothing of the photo it was
    /// made from beyond what it applies.
    public var edit: EditRecipe
    public var created: Date

    public init(id: String = Preset.newID(), name: String, sections: [EditSection], from edit: EditRecipe, created: Date = Date()) {
        self.id = id
        self.name = name
        self.sections = EditSection.allCases.filter(sections.contains)
        var kept = EditRecipe()
        EditSection.take(self.sections, from: edit, into: &kept)
        self.edit = kept
        self.created = created
    }

    public static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
    }

    /// This preset applied to `recipe`, in place.
    public func apply(to recipe: inout EditRecipe) {
        EditSection.take(sections, from: edit, into: &recipe)
    }

    // MARK: As a file

    /// What a preset file says it is.
    public static let format = "tonality-preset"
    /// What a preset file said before Tonalité (2026-11-21): still read.
    static let formatBefore = "sidecar-preset"
    public static let version = 1

    /// The name Export gives the file, as the web's download does.
    public var fileName: String {
        let safe = name.unicodeScalars.map { c -> String in
            CharacterSet.alphanumerics.contains(c) || " _.-".unicodeScalars.contains(c) ? String(c) : "_"
        }.joined()
        return "\(safe).sidecar-preset.json"
    }

    /// The preset as a file: what Export writes and Import reads.
    public func file() throws -> Data {
        let body: [String: JSONValue] = [
            "format": .string(Self.format),
            "version": .number(Double(Self.version)),
            "name": .string(name),
            "sections": .array(sections.map { .string($0.rawValue) }),
            "edit": .object(ServerEdit(edit).tree),
        ]
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(JSONValue.object(body))
    }

    /// Why a file couldn't be read as a preset, in the web's words.
    public struct ReadError: Error, Equatable, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// A preset file read: the preset, and what of it the phone can't do yet (left out).
    public static func read(_ data: Data, fileName: String, now: Date = Date()) throws -> (preset: Preset, leftOut: [String]) {
        guard let parsed = try? JSONDecoder().decode(JSONValue.self, from: data), let o = parsed.object else {
            throw ReadError(message: "\(fileName) isn't a preset file.")
        }
        guard let format = o["format"]?.string, format == Self.format || format == Self.formatBefore,
              let version = o["version"]?.number, let edit = o["edit"]?.object, let listed = o["sections"]?.array
        else { throw ReadError(message: "\(fileName) isn't a Tonalité preset.") }
        if version > Double(Self.version) { throw ReadError(message: "\(fileName) was written by a newer Tonalité.") }
        let sections = listed.compactMap { $0.string.flatMap(EditSection.init(rawValue:)) }
        if sections.isEmpty { throw ReadError(message: "\(fileName) carries no section this Tonalité knows.") }
        var name = o["name"]?.string ?? ""
        if name.isEmpty {
            name = fileName
            for suffix in [".sidecar-preset.json", ".json"] where name.hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count))
                break
            }
        }
        // Kept to the sliders' ranges, as the server keeps a preset it is given (its S-75): a file may say anything.
        let server = ServerEdit(tree: edit).inRange.edit
        let preset = Preset(name: name, sections: sections, from: server.recipe, created: now)
        // Lens blur and haze by distance render on a photo with a depth map: a preset carries them as the web's does.
        return (preset, server.missing(raw: true, stocks: nil, depth: true))
    }
}
