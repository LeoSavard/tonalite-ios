// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Random timelines through the forms they are kept in (docs/TESTING.md, "The engine"): the server's
// (Server's `ServerTimeline`: sent with each clip under the server's key, and read back), a file of the phone's
// (`ProjectStore`), and a file written before a field existed or by another reader that left some out. The rules:
//   server     sent to the server and read back, a timeline is equal to itself: only its clips change key and back
//              (a picture's key is its content's, a title has none), as the page maps them
//              (App/Tonalite/TimelineSync.swift: `serverKeys`, `localKey`).
//   kept       what the server's copy holds that the phone doesn't know (a field of the timeline, of an item, of a
//              sound, of an overlay) is still there in what the phone sends next.
//   file       saved and read from its folder, a timeline is equal to itself but for when it was saved.
//   older      a timeline's JSON with any field the reader may do without taken out, or given a value it cannot
//              read where the reader forgives that, still reads; what was left in is read as it was.

import Cut
import Foundation
import Server
import Testing
import TimelineFuzz

enum ServerFuzz {
    /// The server's key for a clip of the phone's: forty characters of its own, as the server's keys are.
    static func serverKey(_ key: String) -> String {
        let hex = key.utf8.map { String($0, radix: 16) }.joined()
        return String((hex + String(repeating: "0", count: 40)).prefix(40))
    }

    /// The keys the page sends a timeline with: each clip's on the server, each picture's own.
    static func keys(for p: Project) -> [String: String] {
        var out: [String: String] = [:]
        for key in p.items.filter({ $0.kind == .video }).map(\.key) + p.sounds.map(\.key) + p.overlays.filter({ $0.kind == .video }).map(\.key) {
            out[key] = serverKey(key)
        }
        for o in p.overlays where o.kind == .picture { out[o.key] = o.key }
        for it in p.items where it.kind == .picture { out[it.key] = it.key }
        return out
    }

    static func roundTrip(_ p: Project, world: FuzzWorld = .standard) -> [Violation] {
        var out: [Violation] = []
        let keys = keys(for: p)
        // A key sent from here is the phone's again only where the phone has that clip; any other is a clip of the
        // server's, played from its preview.
        let sent = Dictionary(keys.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let local: (String, Project.Source?) -> String = { key, _ in
            if let k = sent[key], world.duration(k) != nil { return k }
            return "Server/\(key).mp4"
        }
        do {
            let doc = try ServerTimeline.shared(p, id: "srv-1", keys: keys, over: nil)
            let back = try ServerTimeline.local(doc, id: p.id, local: local)
            if back != p { out.append(Violation("server", difference(p, back))) }

            // The server's copy with fields of its own, and its bookkeeping: kept in the next save, the bookkeeping not.
            guard case .object(var copy) = doc else { return out + [Violation("server", "what is sent is no object")] }
            copy["web_only"] = .string("kept")
            copy["head"] = .string("v1")
            for list in ["items", "audio", "overlays"] {
                guard case .array(let entries)? = copy[list] else { continue }
                copy[list] = .array(entries.map {
                    guard case .object(var o) = $0 else { return $0 }
                    o["web_note"] = .string(list)
                    return .object(o)
                })
            }
            let next = try ServerTimeline.shared(p, id: "srv-1", keys: keys, over: .object(copy))
            guard case .object(let top) = next else { return out + [Violation("kept", "what is sent is no object")] }
            if top["web_only"] != .string("kept") || top["head"] != nil { out.append(Violation("kept", "the timeline's own field of the server's")) }
            for (list, count) in [("items", p.items.count), ("audio", p.sounds.count), ("overlays", p.overlays.count)] where count > 0 {
                guard case .array(let entries)? = top[list], entries.count == count,
                      entries.allSatisfy({ $0["web_note"] == .string(list) }) else {
                    out.append(Violation("kept", "a field of the server's on the \(list)"))
                    continue
                }
            }
            if try ServerTimeline.local(next, id: p.id, local: local) != p { out.append(Violation("server", "read back from over the server's copy")) }
            // Nothing chosen of a clash: the timeline as it is.
            if ServerTimelineState.Conflict.choose([], in: next) != next { out.append(Violation("server", "a clash with nothing chosen changed the timeline")) }
        } catch {
            out.append(Violation("server", "\(error)"))
        }
        return out
    }

    static func difference(_ a: Project, _ b: Project) -> String {
        for (i, (x, y)) in zip(a.items, b.items).enumerated() where x != y { return "clip \(i) was \(x), comes back \(y)" }
        for (i, (x, y)) in zip(a.sounds, b.sounds).enumerated() where x != y { return "sound \(i) was \(x), comes back \(y)" }
        for (i, (x, y)) in zip(a.overlays, b.overlays).enumerated() where x != y { return "overlay \(i) was \(x), comes back \(y)" }
        return "the timeline comes back other than it went"
    }

    /// The fields of a timeline's JSON its reader may do without, by where they are.
    static let optional: [String: Set<String>] = [
        "": ["width", "height", "fps_num", "fps_den", "items", "updated", "colour_space", "video_codec", "video_mbps", "audio_codec",
             "audio_sample_rate", "audio_kbps", "fill", "sdr_as_on_sdr", "audio", "overlays"],
        "items": ["id", "kind", "grade", "grade_from", "sound_apart", "from", "transform", "speed", "fade_in", "fade_out"],
        "audio": ["id", "from", "speed", "fade_in", "fade_out"],
        "overlays": ["id", "kind", "in_s", "at_s", "lane", "transform", "opacity", "from", "title", "fade_in", "fade_out", "speed", "sound_apart"],
    ]
    /// The fields a reader forgives a value it cannot read in ("An unreadable speed, sound apart or fade falls back
    /// to its default"), by where they are.
    static let forgiven: [String: Set<String>] = [
        "items": ["id", "kind", "sound_apart", "from", "transform", "speed", "fade_in", "fade_out"],
        "audio": ["id", "from", "speed", "fade_in", "fade_out"],
        "overlays": ["id", "kind", "transform", "from", "title", "fade_in", "fade_out", "speed", "sound_apart"],
    ]

    /// `p`'s JSON with each field of `fields` (by list, "" the timeline's own) dealt with by `change`: nil takes it out.
    static func json(_ p: Project, changing fields: [String: Set<String>], _ change: (String, String) -> Any??) throws -> Data {
        var top = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        for list in ["items", "audio", "overlays"] {
            guard let entries = top[list] as? [[String: Any]] else { continue }
            top[list] = entries.map { entry -> [String: Any] in
                var e = entry
                for field in fields[list] ?? [] where e[field] != nil {
                    if let changed = change(list, field) { e[field] = changed }
                }
                return e
            }
        }
        for field in fields[""] ?? [] where top[field] != nil {
            if let changed = change("", field) { top[field] = changed }
        }
        return try JSONSerialization.data(withJSONObject: top)
    }
}

@Test(arguments: Fuzz.seeds)
func aTimelineGoesToTheServerAndComesBackAsItWas(seed: UInt64) throws {
    // At several lengths: a timeline of a few pieces, and one a long edit left.
    for steps in [12, 60, Fuzz.steps] {
        guard case .success(let p) = TimelineFuzzer.run(seed: seed &+ 1000, steps: steps) else { continue }
        for v in ServerFuzz.roundTrip(p) { Issue.record(Comment(rawValue: "seed \(seed &+ 1000), \(steps) changes: \(v)")) }
    }
}

@Test(arguments: Fuzz.seeds.prefix(8))
func aTimelineSavedToItsFolderReadsBackAsItWas(seed: UInt64) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fuzz-projects-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ProjectStore(folder: folder)
    guard case .success(let p) = TimelineFuzzer.run(seed: seed &+ 2000, steps: 80) else { return }
    let saved = try store.save(p, now: Date(timeIntervalSince1970: 1_797_500_000))
    var read = try store.get(p.id)
    #expect(read == saved && read.updated == 1_797_500_000_000)
    read.updated = p.updated
    #expect(read == p, "seed \(seed &+ 2000)")
    #expect(store.list() == [saved])
    // One saved before pieces had ids is given them once, in its file: the same from one read to the next.
    let bare = try ServerFuzz.json(saved, changing: ["items": ["id"], "audio": ["id"], "overlays": ["id"]]) { _, _ in .some(nil) }
    try bare.write(to: folder.appendingPathComponent("\(p.id).json"))
    let first = try store.get(p.id), second = try store.get(p.id)
    #expect(first.items.map(\.id) == second.items.map(\.id) && first.sounds.map(\.id) == second.sounds.map(\.id))
    #expect(first.overlays.map(\.id) == second.overlays.map(\.id), "an overlay without an id is given another at every read")
}

@Test(arguments: Fuzz.seeds.prefix(12))
func anOlderOrPartialTimelineStillReads(seed: UInt64) throws {
    guard case .success(let p) = TimelineFuzzer.run(seed: seed &+ 3000, steps: 120) else { return }
    var random = FuzzRandom(seed: seed)
    func read(_ data: Data, _ what: String) -> Project? {
        do {
            return try JSONDecoder().decode(Project.self, from: data)
        } catch {
            Issue.record(Comment(rawValue: "seed \(seed &+ 3000), \(what): \(error)"))
            return nil
        }
    }
    // As the web's first editor wrote it: an id, a name, and clips cut by their in and out.
    let web = try ServerFuzz.json(p, changing: ServerFuzz.optional) { list, field in field == "items" ? nil : .some(nil) }
    if let old = read(web, "as the web's first editor wrote it") {
        #expect(old.items.map(\.key) == p.items.map(\.key) && old.items.map(\.inS) == p.items.map(\.inS) && old.items.map(\.outS) == p.items.map(\.outS))
        #expect(old.sounds.isEmpty && old.overlays.isEmpty && old.encoding == Encoding() && old.width == 3840 && old.fpsNum == 60)
        #expect(Set(old.items.map(\.id)).count == old.items.count, "ids given to those that had none are each its own")
    }
    // Each field the reader may do without, taken out alone.
    for (list, fields) in ServerFuzz.optional.sorted(by: { $0.key < $1.key }) {
        for field in fields.sorted() {
            let data = try ServerFuzz.json(p, changing: [list: [field]]) { _, _ in .some(nil) }
            guard let back = read(data, "without \(list.isEmpty ? "" : list + "’ ")\(field)") else { continue }
            #expect(back.items.count == (field == "items" ? 0 : p.items.count))
            #expect(back.sounds.count == (field == "audio" ? 0 : p.sounds.count) && back.overlays.count == (field == "overlays" ? 0 : p.overlays.count))
            for kind in [back.items.map(\.id), back.sounds.map(\.id), back.overlays.map(\.id)] { #expect(Set(kind).count == kind.count) }
        }
    }
    // Any of them, at random; and the forgiven ones given what cannot be read.
    for round in 0..<24 {
        let some = try ServerFuzz.json(p, changing: ServerFuzz.optional) { _, _ in random.chance(0.3) ? .some(nil) : nil }
        _ = read(some, "round \(round), fields taken out at random")
        let wrong = try ServerFuzz.json(p, changing: ServerFuzz.forgiven) { _, _ in
            random.chance(0.4) ? .some(random.pick(["fast", NSNull(), ["x": 1], [1, 2], true, -3] as [Any])) : nil
        }
        guard let back = read(wrong, "round \(round), fields given what cannot be read") else { continue }
        // What it reads is still a timeline: its numbers, ids and speeds hold.
        let rules: Set<String> = ["numbers", "ids", "speed", "opacity"]
        for v in TimelineInvariants.check(back, world: .standard, roundTrip: false) where rules.contains(v.rule) {
            Issue.record(Comment(rawValue: "seed \(seed &+ 3000), round \(round), fields given what cannot be read: \(v)"))
        }
    }
    // A field no reader of ours knows is passed over.
    var top = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
    top["from_the_future"] = ["a": 1]
    #expect(read(try JSONSerialization.data(withJSONObject: top), "with a field it doesn't know") == p)
}
