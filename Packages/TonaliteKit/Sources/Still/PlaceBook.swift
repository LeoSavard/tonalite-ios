// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How panoramas lie around the camera, kept apart from their shots' folders (docs/PANORAMA.md, "A panorama that does not
// say"): a merge from before its file said it is known by what is in its folder, and stays known once that is deleted.
// Two lists: merges, by their picture's name and size, as their merge decided; and photos, by the key their edit is kept
// under, as worked out from the picture or set by hand. One small file. Plain Swift, tested on Linux.

import Foundation
import Synchronization

public final class PlaceBook: Sendable {
    /// A photo's: `byHand`, someone set it.
    public struct Photo: Codable, Sendable, Equatable {
        public var place: PanoramaPlace
        public var byHand: Bool

        public init(place: PanoramaPlace, byHand: Bool) { (self.place, self.byHand) = (place, byHand) }
    }

    struct Pages: Codable, Equatable {
        var merges: [String: PanoramaPlace] = [:]
        var photos: [String: Photo] = [:]
    }

    private let file: URL
    private let pages: Mutex<Pages>

    /// The one kept in `file`; an empty one where there is none that can be read.
    public init(file: URL) {
        self.file = file
        let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Pages.self, from: $0) }
        pages = Mutex(kept ?? Pages())
    }

    private static func key(_ name: String, _ width: Int, _ height: Int) -> String { "\(name) \(width)x\(height)" }

    /// The merge whose picture is called `name`, of that size.
    public func merge(_ name: String, width: Int, height: Int) -> PanoramaPlace? {
        pages.withLock { $0.merges[Self.key(name, width, height)] }
    }

    public func photo(_ key: String) -> Photo? { pages.withLock { $0.photos[key] } }

    public func remember(merges: [(name: String, width: Int, height: Int, place: PanoramaPlace)]) {
        change { p in for m in merges { p.merges[Self.key(m.name, m.width, m.height)] = m.place } }
    }

    /// nil forgets it.
    public func remember(_ photo: Photo?, of key: String) { change { $0.photos[key] = photo } }

    private func change(_ make: (inout Pages) -> Void) {
        pages.withLock { p in
            let was = p
            make(&p)
            guard p != was else { return }
            // Within the lock: of two changes, the later is the one the file ends with.
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? encoder.encode(p).write(to: file, options: .atomic)
        }
    }
}

extension PanoramaPlace: Codable {
    private enum Key: String, CodingKey { case projection, left, top, right, bottom }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func n(_ k: Key) throws -> Double { try c.decode(Double.self, forKey: k) }
        guard let p = PanoramaPlace(projection: try c.decode(String.self, forKey: .projection), left: try n(.left), top: try n(.top),
                                    right: try n(.right), bottom: try n(.bottom))
        else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no picture lies so")) }
        self = p
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(projection, forKey: .projection)
        for (k, v) in [(Key.left, left), (.top, top), (.right, right), (.bottom, bottom)] { try c.encode(v, forKey: k) }
    }
}

/// What a merge's own notes say of a panorama that does not say how it lies.
public enum PanoramaNotes {
    /// Whether they are a panorama's (a bracket's and a burst's are not).
    public static func arePanoramas(_ notes: String) -> Bool { notes.contains("aligned from ") }

    /// The pixels to a unit the lens they name gives a merge of this phone's at full size: as the owner's merges of
    /// December 2026 have it (main, 2767 to 2863; telephoto, 11708 to 11979). nil for another lens, for other
    /// cameras' photos, and for a picture made smaller to keep to a merge's most pixels (150 million).
    public static func focal(_ notes: String, width: Int, height: Int) -> Double? {
        guard notes.hasPrefix("panorama of "), width > 0, height > 0, width * height < 145_000_000 else { return nil }
        let words = notes.prefix(200).split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }
        guard words.count > 1 else { return nil }
        return switch words[1] {
        case "main": 2815
        case "telephoto": 11_750
        default: nil
        }
    }
}
