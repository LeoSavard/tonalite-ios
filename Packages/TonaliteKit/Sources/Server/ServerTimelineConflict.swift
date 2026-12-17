// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What clashed when a timeline's save was kept apart, named and settled (tonality-editor docs/VIDEO.md, "A timeline's
// history": Merging by id; the web names a clash in web/src/routes/videos/timelines/[id]/+page.svelte, `clashed`).
// The server merges a timeline item by item where every item has an id, so a clash is a setting (`name`, `size`,
// `rate`, `items` or `audio` whole, any other top-level field), the storyline's order (`items/order`), an item or a
// sound removed on one side and changed on the other (`items/<id>`, `audio/<id>`), or one of its fields changed on
// both (`items/<id>/in_s`, `audio/<id>/at_s`). Here a clip is named by its place in this iPhone's storyline, as the
// timeline's page numbers them; the web names it by its film. Plain Swift, tested on Linux.

import Cut
import Foundation

extension ServerTimelineState.Conflict {
    /// A clash's path, read.
    public enum Path: Equatable, Sendable {
        /// A setting of the timeline: `name`, `size`, `rate`, `items` (the storyline whole), `audio` (the sounds apart
        /// whole), or any other top-level field.
        case setting(String)
        /// `items/order`: the order of the storyline, each side's ids.
        case order
        /// `items/<id>` or `audio/<id>`: removed on one side, changed on the other (`null` on the side that removed it).
        case entry(list: String, id: String)
        /// `items/<id>/<field>` or `audio/<id>/<field>`: one field changed on both.
        case field(list: String, id: String, field: String)

        /// `path` read; `ids`, the items' and sounds' ids known, tell an id with a `/` in it from its field.
        public init(_ path: String, ids: Set<String> = []) {
            if path == "items/order" { self = .order; return }
            guard let slash = path.firstIndex(of: "/") else { self = .setting(path); return }
            let list = String(path[..<slash]), rest = String(path[path.index(after: slash)...])
            guard list == "items" || list == "audio", !rest.isEmpty else { self = .setting(path); return }
            if ids.contains(rest) { self = .entry(list: list, id: rest); return }
            if let id = ids.first(where: { rest.hasPrefix($0 + "/") }) {
                self = .field(list: list, id: id, field: String(rest.dropFirst(id.count + 1)))
                return
            }
            // A field's name has no `/`: what comes after the last one.
            if let last = rest.lastIndex(of: "/") {
                self = .field(list: list, id: String(rest[..<last]), field: String(rest[rest.index(after: last)...]))
            } else {
                self = .entry(list: list, id: rest)
            }
        }
    }

    private static let settingNames = [
        "name": "Name", "size": "Frame size", "rate": "Frame rate", "items": "The storyline", "audio": "The sounds apart",
        "overlays": "The overlays",
    ]

    /// What a clash is called on this iPhone: a clip by its place in `project`'s storyline ("The in point of clip 2"),
    /// a sound apart by its place among the sounds ("Sound 1’s start"), "a clip" or "a sound" where it isn't there.
    public static func name(_ path: String, in project: Project?) -> String {
        let items = project?.items ?? [], sounds = project?.sounds ?? []
        switch Path(path, ids: Set(items.map(\.id) + sounds.map(\.id))) {
        case .setting(let s):
            return settingNames[s] ?? s
        case .order:
            return "The order of the storyline"
        case .entry(let list, let id):
            if list == "items" {
                return (items.firstIndex { $0.id == id }.map { "Clip \($0 + 1)" } ?? "A clip") + ", removed on one side"
            }
            return (sounds.firstIndex { $0.id == id }.map { "Sound \($0 + 1)" } ?? "A sound apart") + ", removed on one side"
        case .field(let list, let id, let field):
            if list == "items" {
                let n = items.firstIndex { $0.id == id }.map { $0 + 1 }
                let clip = n.map { "clip \($0)" } ?? "a clip", owner = n.map { "Clip \($0)’s" } ?? "A clip’s"
                switch field {
                case "in_s": return "The in point of \(clip)"
                case "out_s": return "The out point of \(clip)"
                case "sound_apart": return "\(owner) sound apart"
                case "grade": return "\(owner) grade"
                case "grade_from": return "The still \(clip)’s grade follows"
                case "key": return "The film \(clip) uses"
                case "from": return "Where \(clip) came from"
                case "transform": return "Where \(clip) sits in the frame"
                default: return "\(owner) “\(field)”"
                }
            }
            let n = sounds.firstIndex { $0.id == id }.map { $0 + 1 }
            let sound = n.map { "sound \($0)" } ?? "a sound", owner = n.map { "Sound \($0)’s" } ?? "A sound’s"
            switch field {
            case "at_s": return "\(owner) start"
            case "in_s": return "\(owner) in point"
            case "out_s": return "\(owner) out point"
            case "key": return "The film \(sound) comes from"
            case "from": return "Where \(sound) came from"
            default: return "\(owner) “\(field)”"
            }
        }
    }

    /// `timeline` (in the server's terms) with the other side's value of each of `chosen`: a setting set (`null`
    /// unset); a field set on the item or sound with that id (`null` taken off); an item or sound put back whole
    /// where it is gone here (at the end), replaced where it is here, or removed (`null`); the storyline put in the
    /// other side's order (the items it names in its order, in the places they hold, the others left where they are).
    public static func choose(_ chosen: [Setting], in timeline: JSONValue) -> JSONValue {
        guard case .object(var top) = timeline else { return timeline }
        func ids(_ list: String) -> [String] {
            guard case .array(let a)? = top[list] else { return [] }
            return a.compactMap { if case .object(let o) = $0, case .string(let i)? = o["id"] { i } else { nil } }
        }
        for s in chosen {
            let v = s.theirs ?? .null
            switch Path(s.path, ids: Set(ids("items") + ids("audio"))) {
            case .setting("size"):
                if case .object(let o) = v { top["width"] = o["width"]; top["height"] = o["height"] }
            case .setting("rate"):
                if case .object(let o) = v { top["fps_num"] = o["fps_num"]; top["fps_den"] = o["fps_den"] }
            case .setting(let k):
                top[k] = v == .null ? nil : v
            case .order:
                guard case .array(let order) = v, case .array(var items)? = top["items"] else { continue }
                let wanted = order.compactMap { if case .string(let i) = $0 { i } else { nil } }
                let at = Dictionary(items.enumerated().compactMap { i, e in
                    if case .object(let o) = e, case .string(let id)? = o["id"] { (id, i) } else { nil }
                }, uniquingKeysWith: { a, _ in a })
                let named = wanted.filter { at[$0] != nil }
                let places = named.compactMap { at[$0] }.sorted()
                let moved = named.compactMap { at[$0].map { items[$0] } }
                for (place, item) in zip(places, moved) { items[place] = item }
                top["items"] = .array(items)
            case .entry(let list, let id):
                var entries: [JSONValue] = if case .array(let a)? = top[list] { a } else { [] }
                let i = entries.firstIndex { if case .object(let o) = $0, o["id"] == .string(id) { true } else { false } }
                switch (v, i) {
                case (.null, let i?): entries.remove(at: i)
                case (.null, nil): break
                case (_, let i?): entries[i] = v
                case (_, nil): entries.append(v)
                }
                top[list] = .array(entries)
            case .field(let list, let id, let field):
                guard case .array(var entries)? = top[list] else { continue }
                for i in entries.indices {
                    guard case .object(var o) = entries[i], o["id"] == .string(id) else { continue }
                    o[field] = v == .null ? nil : v
                    entries[i] = .object(o)
                }
                top[list] = .array(entries)
            }
        }
        return .object(top)
    }
}
