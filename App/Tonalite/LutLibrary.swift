// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The `.cube` files brought in for looks (tonality-editor, crates/api/src/luts.rs and web/src/lib/modules/luts/luts.ts):
// each stored by the first 16 hex digits of its SHA-256, as Tonalité's server stores it, so an edit names the table it
// was made with and the same file brought in twice is one LUT, beside the name it came under. On the phone they live
// in Application Support (the web keeps them on the server), and each table is parsed once and kept.

import CryptoKit
import Develop
import Foundation
import Observation

@MainActor @Observable
final class LutLibrary {
    /// Mirrors the server's `LutInfo`.
    struct Info: Codable, Hashable, Identifiable {
        var id: String
        /// The file name it was brought in under, without `.cube`.
        var name: String
        var title: String?
        var size: Int
    }

    static let shared = LutLibrary()

    /// Every LUT kept, by name.
    private(set) var luts: [Info] = []
    @ObservationIgnored private var tables: [String: CubeLut] = [:]
    @ObservationIgnored private let directory: URL?

    init() {
        directory = try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("LUTs", isDirectory: true)
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            luts = files.filter { $0.pathExtension == "json" }
                .compactMap { try? JSONDecoder().decode(Info.self, from: Data(contentsOf: $0)) }
            sort()
        }
    }

    /// The server's id for a file's bytes (`id_of`).
    nonisolated static func id(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    /// Takes in the `.cube` file at `url` (picked in Files): checked, stored, and its info. Throws the parser's words
    /// when the file is no 3D LUT.
    func add(fileAt url: URL) throws -> Info {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try add(Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
    }

    /// Takes in a `.cube` file's bytes, brought in under `name`.
    func add(_ data: Data, name: String) throws -> Info {
        guard let text = String(data: data, encoding: .utf8) else {
            throw CubeLut.ParseError(description: "the file is not text")
        }
        let lut = try CubeLut(cube: text)
        let info = Info(id: Self.id(of: data), name: name.isEmpty ? "LUT" : name, title: lut.title, size: lut.size)
        if let directory {
            try data.write(to: directory.appendingPathComponent("\(info.id).cube"), options: .atomic)
            try JSONEncoder().encode(info).write(to: directory.appendingPathComponent("\(info.id).json"), options: .atomic)
        }
        tables[info.id] = lut
        luts = luts.filter { $0.id != info.id } + [info]
        sort()
        return info
    }

    /// The table of the LUT `id` names, parsed once; nil when this iPhone doesn't have it.
    func table(_ id: String) -> CubeLut? {
        if let t = tables[id] { return t }
        guard let directory, let text = try? String(contentsOf: directory.appendingPathComponent("\(id).cube"), encoding: .utf8),
              let lut = try? CubeLut(cube: text)
        else { return nil }
        tables[id] = lut
        return lut
    }

    /// Takes the LUT `id` names off this iPhone (the web's `remove`): an edit that names it then shows it missing.
    func remove(_ id: String) {
        if let directory {
            for ext in ["cube", "json"] { try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id).\(ext)")) }
        }
        tables[id] = nil
        luts.removeAll { $0.id == id }
    }

    /// Whether this iPhone has no such LUT: an edit made where it was, opened where it isn't.
    func isMissing(_ id: String) -> Bool { !luts.contains { $0.id == id } }

    #if DEBUG
    /// A small warm look, for checking the tool without Files (`-TonaliteSampleLUT`).
    static var sample: Data {
        var s = "TITLE \"Crawl warm\"\nLUT_3D_SIZE 5\n"
        for b in 0..<5 { for g in 0..<5 { for r in 0..<5 {
            let c = SIMD3(Double(r), Double(g), Double(b)) / 4
            s += String(format: "%.4f %.4f %.4f\n", min(c.x * 1.08 + 0.02, 1), c.y, c.z * 0.85)
        } } }
        return Data(s.utf8)
    }
    #endif

    private func sort() { luts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }
}
