// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A video project, as Tonalité NLE's web editor keeps it (tonality-nle crates/nle/src/project.rs: one JSON file each,
// PLAN.md §7), so that a project moves between the phone and the server as it is: its frame, its rate (60 by default,
// the iPhone leading) and the storyline, clips in order, each cut by its in and out points in seconds of the clip.
// The phone adds one thing the web's prototype doesn't grade yet: each clip's grade, a recipe of Tonalité's photo
// editor (Develop's EditRecipe), the colour-grading pass (the owner, 2026-12-13). The server's reader ignores a field
// it doesn't know. Plain Swift, tested on Linux.

import Develop
import Foundation

public struct Project: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var width = 3840
    public var height = 2160
    public var fpsNum = 60
    public var fpsDen = 1
    public var items: [Item] = []
    /// Milliseconds since 1970, when last saved.
    public var updated: UInt64 = 0

    public struct Item: Codable, Equatable, Sendable, Identifiable {
        /// The clip: a key of the library it came from (the server's, or the phone's own: `Bin`).
        public var key: String
        public var inS: Double
        public var outS: Double
        /// The clip's grade, made in the photo editor; none is the clip as it came.
        public var grade: EditRecipe?
        /// The still of the clip the grade is edited on: its edit's key in the photo editor (`shared:` and the still's
        /// hash). The grade follows that edit's current version.
        public var gradeFrom: String?
        /// The phone's own, not saved: tells two cuts of one clip apart in the storyline.
        public var id = UUID()

        public init(key: String, inS: Double, outS: Double, grade: EditRecipe? = nil) {
            (self.key, self.inS, self.outS, self.grade) = (key, inS, outS, grade)
        }

        public var duration: Double { outS - inS }

        enum CodingKeys: String, CodingKey { case key, inS = "in_s", outS = "out_s", grade, gradeFrom = "grade_from" }

        public static func == (a: Item, b: Item) -> Bool {
            a.key == b.key && a.inS == b.inS && a.outS == b.outS && a.grade == b.grade && a.gradeFrom == b.gradeFrom
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, width, height, fpsNum = "fps_num", fpsDen = "fps_den", items, updated
    }

    public init(id: String, name: String) {
        (self.id, self.name) = (id, name)
    }

    /// As serde reads it: a missing field takes its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 3840
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 2160
        fpsNum = try c.decodeIfPresent(Int.self, forKey: .fpsNum) ?? 60
        fpsDen = try c.decodeIfPresent(Int.self, forKey: .fpsDen) ?? 1
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        updated = try c.decodeIfPresent(UInt64.self, forKey: .updated) ?? 0
    }

    /// A new project, named as the web names one: trimmed, at most 80 characters, "Untitled" if empty.
    public static func create(name: String, now: Date = Date()) -> Project {
        let ms = UInt64(now.timeIntervalSince1970 * 1000)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var p = Project(id: "p\(ms)", name: trimmed.isEmpty ? "Untitled" : String(trimmed.prefix(80)))
        p.updated = ms
        return p
    }

    /// The web's rule for an id: 1 to 40 of a–z, 0–9 and `-`.
    public static func isID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 40 && s.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
    }

    public var fps: Double { Double(fpsNum) / Double(max(fpsDen, 1)) }
    /// One frame of the project, seconds: the shortest a cut may be.
    public var frame: Double { Double(max(fpsDen, 1)) / Double(max(fpsNum, 1)) }

    public var duration: Double { items.reduce(0) { $0 + $1.duration } }

    /// Where each item starts on the storyline, seconds.
    public var starts: [Double] {
        var t = 0.0
        return items.map { item in
            defer { t += item.duration }
            return t
        }
    }

    /// The item at `time` on the storyline, and how far into it (from its in point); the last item's end is its own.
    public func locate(_ time: Double) -> (index: Int, offset: Double)? {
        guard !items.isEmpty else { return nil }
        var t = 0.0
        for (i, item) in items.enumerated() {
            if time < t + item.duration || i == items.count - 1 { return (i, min(max(0, time - t), item.duration)) }
            t += item.duration
        }
        return nil
    }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case width, height, frameRate
        case noClip(item: Int)
        case cut(item: Int, clipDuration: Double)

        public var description: String {
            switch self {
            case .width: "width"
            case .height: "height"
            case .frameRate: "frame rate"
            case .noClip(let i): "item \(i): no such clip"
            case .cut(let i, let d): String(format: "item %d: in and out must lie in the clip (%.3f s)", i, d)
            }
        }
    }

    /// The web's checks before a save or an export (project.rs, `validate`), against the clips' durations.
    public func validate(durations: [String: Double]) throws {
        guard width % 2 == 0, (16...8192).contains(width) else { throw Problem.width }
        guard height % 2 == 0, (16...8192).contains(height) else { throw Problem.height }
        guard fpsNum > 0, fpsDen > 0, fpsNum / fpsDen <= 240 else { throw Problem.frameRate }
        for (i, it) in items.enumerated() {
            guard let d = durations[it.key] else { throw Problem.noClip(item: i) }
            guard it.inS >= 0, it.outS > it.inS, it.outS <= d + 0.05 else { throw Problem.cut(item: i, clipDuration: d) }
        }
    }

    // MARK: The storyline

    /// Adds a clip, whole, at `index` (the end if nil).
    public mutating func add(key: String, duration: Double, at index: Int? = nil) {
        let item = Item(key: key, inS: 0, outS: max(duration, frame))
        items.insert(item, at: min(max(0, index ?? items.count), items.count))
    }

    public mutating func move(from: Int, to: Int) {
        guard items.indices.contains(from) else { return }
        let item = items.remove(at: from)
        items.insert(item, at: min(max(0, to), items.count))
    }

    public mutating func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
    }

    /// Sets an item's in and out points, kept in the clip (`clipDuration`) and at least a frame apart.
    public mutating func trim(_ index: Int, inS: Double? = nil, outS: Double? = nil, clipDuration: Double) {
        guard items.indices.contains(index) else { return }
        var it = items[index]
        let f = frame
        if let inS { it.inS = min(max(0, inS), it.outS - f) }
        if let outS { it.outS = max(min(clipDuration, outS), it.inS + f) }
        it.inS = max(0, min(it.inS, clipDuration - f))
        it.outS = min(clipDuration, max(it.outS, it.inS + f))
        items[index] = it
    }

    /// Cuts the item at `time` on the storyline in two there; false where it is within a frame of a cut.
    @discardableResult
    public mutating func split(at time: Double) -> Bool {
        guard let (i, offset) = locate(time), offset >= frame, items[i].duration - offset >= frame else { return false }
        var second = items[i]
        second.id = UUID()
        second.inS = items[i].inS + offset
        items[i].outS = second.inS
        items.insert(second, at: i + 1)
        return true
    }
}

/// The projects, a JSON file each, in a folder (the phone's Documents/Projects).
public struct ProjectStore: Sendable {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func url(_ id: String) -> URL { folder.appendingPathComponent("\(id).json") }

    /// Every project that reads, the last saved first.
    public func list() -> [Project] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { try? JSONDecoder().decode(Project.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updated > $1.updated }
    }

    public func get(_ id: String) throws -> Project {
        guard Project.isID(id) else { throw CocoaError(.fileReadInvalidFileName) }
        return try JSONDecoder().decode(Project.self, from: Data(contentsOf: url(id)))
    }

    /// Saves, stamped now; atomically, as the web does (a temporary file renamed over the old one).
    @discardableResult
    public func save(_ project: Project, now: Date = Date()) throws -> Project {
        guard Project.isID(project.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        var p = project
        p.updated = UInt64(now.timeIntervalSince1970 * 1000)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(p).write(to: url(p.id), options: .atomic)
        return p
    }

    public func delete(_ id: String) throws {
        guard Project.isID(id) else { return }
        try FileManager.default.removeItem(at: url(id))
    }
}
