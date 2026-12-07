// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The edit: what the user set, stored with the photo in its Photos adjustment data. Small, versioned, and
// independent of the file's size: rendering it again gives the same picture.

import ColorScience
import Foundation

public struct EditRecipe: Codable, Sendable, Hashable {
    /// The rendering this recipe was made with. A new process (a changed curve, a new step) gets a new number, and an
    /// old recipe keeps rendering with the process it names.
    public var process: Int = EditRecipe.currentProcess

    /// Stops, −5 to 5.
    public var exposure: Double = 0
    /// The white to make neutral; `nil` keeps the camera's (as shot).
    public var whiteBalance: WhiteBalance?
    /// −1 to 1: steeper or flatter around mid-grey.
    public var contrast: Double = 0
    /// −1 to 1: brightens or darkens the bright tones, up to two stops at the brightest.
    public var highlights: Double = 0
    /// −1 to 1: brightens or darkens the dark tones, up to two stops at the darkest.
    public var shadows: Double = 0
    /// −1 (no colour) to 1 (double).
    public var saturation: Double = 0

    public static let currentProcess = 1
    public static let processes = 1...1

    public init() {}

    /// Whether it changes nothing.
    public var isDefault: Bool { self == EditRecipe() }

    // MARK: Stored form

    /// Identifies our data among other apps' in Photos.
    public static let formatIdentifier = "com.leosavard.tonalite.recipe"
    public static let formatVersion = "1"

    /// JSON, with sorted keys so the same recipe is the same bytes.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(_ data: Data) throws -> EditRecipe {
        let recipe = try JSONDecoder().decode(EditRecipe.self, from: data)
        guard processes.contains(recipe.process) else { throw RecipeError.unknownProcess(recipe.process) }
        return recipe
    }

    /// Fields missing from older stored recipes take their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        process = try c.decodeIfPresent(Int.self, forKey: .process) ?? 1
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        whiteBalance = try c.decodeIfPresent(WhiteBalance.self, forKey: .whiteBalance)
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
    }
}

public enum RecipeError: Error, CustomStringConvertible {
    case unknownProcess(Int)

    public var description: String {
        switch self {
        case .unknownProcess(let p): "This edit was made by a newer version of Tonalité (process \(p))."
        }
    }
}
