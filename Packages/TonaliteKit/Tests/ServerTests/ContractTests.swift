// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's half of the contract with the server (docs/PEER.md, `contract/`): what the phone sends, written out as
// files the server's tests read, so a change to either side's JSON fails a test instead of needing a conversation.
// `contract/phone/timeline-everything.json` is a timeline using every field the phone writes, in the server's terms
// (ServerTimeline.project). This test makes it again from the code and fails when the file differs: run it with
// TONALITE_CONTRACT_WRITE=1 to write the file after a change that is meant, and say so in docs/PEER.md.
// And `contract/server/`: the server's own examples, copied by `dev/peer --contract`; each is read as the phone
// reads it.

import Cut
import Develop
import Foundation
@testable import Server
import Testing

/// The repository's `contract` folder, from this file's place in it.
private let contract = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("contract", isDirectory: true)

private let keys = [
    "Takes/run-1/take-01/developed.mov": String(repeating: "a", count: 40),
    "Videos/IMG_1.mov": String(repeating: "b", count: 40),
    "Videos/IMG_2.mov": String(repeating: "c", count: 40),
    // A picture goes by its content key, the same here and there.
    String(repeating: "d", count: 40): String(repeating: "d", count: 40),
]

/// A timeline with every kind of thing the phone writes, its ids fixed so the file is the same each time.
private func everything() -> Project {
    var p = Project(id: "contract-1", name: "Everything")
    p.add(key: "Takes/run-1/take-01/developed.mov", duration: 10)
    p.add(key: "Videos/IMG_1.mov", duration: 4)
    p.addPicture(key: String(repeating: "d", count: 40))
    // Ids fixed before anything names one (a sound apart names its clip: `owner`).
    for i in p.items.indices { p.items[i].id = "item-\(i + 1)" }
    var grade = EditRecipe()
    grade.exposure = 0.5
    p.items[0].grade = grade
    p.items[0].transform = Project.Transform(x: 0.1, y: -0.05, scale: 1.2, rotation: 3,
                                             crop: .init(left: 0.02, top: 0, right: 0.02, bottom: 0.1))
    p.setSpeed(0, 2)
    p.setFades(0, in: 0.5, out: 1)
    // Each piece's own level (the server's S-27): a clip's, and the one whose sound goes apart starts its sound with its.
    p.items[0].gainDB = -3
    p.items[1].level = SoundLevel(db: -6, muted: true)
    p.separateSound(1)
    // Lanes: a video above, a picture below, a title above them, a sped-up clip with its sound apart on a lane.
    let video = p.addOverlay(.video, key: "Videos/IMG_2.mov", inS: 1, outS: 3, at: 2, lane: 0)
    p.overlays[video].opacity = 0.8
    p.overlays[video].transform = Project.Transform(x: 0.25, y: 0.25, scale: 0.4)
    p.setOverlayFades(video, in: 0.25, out: 0.25)
    p.setOverlaySpeed(video, 0.5)
    p.overlays[video].gainDB = 3.5
    let picture = p.addOverlay(.picture, key: String(repeating: "e", count: 40), outS: 3, at: 1, lane: -1)
    p.overlays[picture].lane = -1
    p.addTitle(.lowerThird, at: 0.5, lane: 1)
    p.encoding.fill = true
    for i in p.sounds.indices { p.sounds[i].id = "sound-\(i + 1)" }
    for i in p.overlays.indices { p.overlays[i].id = "overlay-\(i + 1)" }
    return p
}

private func text(_ value: JSONValue) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self) + "\n"
}

@Test func theTimelineThePhoneSendsIsTheOneInTheContract() throws {
    let url = contract.appendingPathComponent("phone/timeline-everything.json")
    let now = try text(ServerTimeline.project(everything(), keys: keys))
    if ProcessInfo.processInfo.environment["TONALITE_CONTRACT_WRITE"] == "1" {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try now.write(to: url, atomically: true, encoding: .utf8)
        return
    }
    let kept = try String(contentsOf: url, encoding: .utf8)
    #expect(kept == now, """
        the timeline the phone sends changed: if meant, run this test with TONALITE_CONTRACT_WRITE=1, commit \
        contract/phone/timeline-everything.json and add a line to docs/PEER.md
        """)
}

@Test func theContractsTimelineComesBackAsItWent() throws {
    let sent = try ServerTimeline.project(everything(), keys: keys)
    let back = Dictionary(uniqueKeysWithValues: keys.map { ($1, $0) })
    let p = try ServerTimeline.local(sent, id: "contract-1") { key, _ in back[key] ?? key }
    let again = try ServerTimeline.project(p, keys: keys)
    #expect(try text(again) == text(sent), "a timeline read back from the server's form and sent again differs")
}

/// One of the server's examples (`contract/server/`, copied by `dev/peer --contract`); nil before it is there. What
/// the server marks `"<varies>"` (ids, heads, times, the disk's room, the build's modules, the codecs) is given a value of the
/// kind its name takes.
private func servers(_ name: String) throws -> JSONValue? {
    let url = contract.appendingPathComponent("server/\(name)")
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    func filled(_ v: JSONValue, _ key: String) -> JSONValue {
        switch v {
        case .string("<varies>"):
            switch key {
            case "updated", "created", "free", "left", "at": return .number(1_766_059_200_000)
            case "modules": return .array([])
            // The encoders the machine's ffmpeg has (the server's S-32): an array of strings.
            case "codecs": return .array([.string("av1")])
            default: return .string("varies")
            }
        case .array(let a): return .array(a.map { filled($0, key) })
        case .object(let o): return .object(Dictionary(uniqueKeysWithValues: o.map { ($0, filled($1, $0)) }))
        default: return v
        }
    }
    return filled(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)), "")
}

private func read<T: Decodable>(_ type: T.Type, _ value: JSONValue) throws -> T {
    try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
}

/// The server's timelines are read as the phone reads one from the server: the one with every field it writes (the
/// answer of a GET, the timeline under `timeline`), and a save's answer.
@Test(arguments: ["timeline-everything.json", "timeline-save.json"])
func theServersTimelinesAreRead(_ name: String) throws {
    guard let value = try servers(name) else { return }
    var timeline = value
    if case .object(let top) = value, let inner = top["timeline"] { timeline = inner }
    let p = try ServerTimeline.local(timeline, id: "from-the-server") { key, _ in key }
    #expect(!p.items.isEmpty, "\(name) came back with no clips")
}

/// Each piece's own level in the server's examples (S-27): read on an item, a sound and an overlay, and sent back as
/// it came.
@Test(arguments: ["timeline-everything.json", "timeline-save.json"])
func theServersPieceLevelsAreRead(_ name: String) throws {
    guard let value = try servers(name) else { return }
    var timeline = value
    if case .object(let top) = value, let inner = top["timeline"] { timeline = inner }
    let p = try ServerTimeline.local(timeline, id: "from-the-server") { key, _ in key }
    #expect(p.items.contains { $0.gainDB == -6 })
    #expect(p.sounds.contains { $0.gainDB == -6 && $0.muted })
    #expect(p.overlays.contains { $0.gainDB == 3.5 })
    let keys = Dictionary((p.items.map(\.key) + p.sounds.map(\.key) + p.overlays.map(\.key)).map { ($0, $0) }, uniquingKeysWith: { a, _ in a })
    guard case .object(let back) = try ServerTimeline.project(p, keys: keys), case .array(let sounds)? = back["audio"],
          case .object(let sound)? = sounds.first else { Issue.record("no sound sent back"); return }
    #expect(sound["gain_db"] == .number(-6) && sound["muted"] == .bool(true))
}

/// A lane's own grade in the server's examples (its S-73): read, and sent back as it wrote it.
@Test(arguments: ["timeline-everything.json", "timeline-save.json"])
func theServersLaneGradesAreRead(_ name: String) throws {
    guard let value = try servers(name) else { return }
    var timeline = value
    if case .object(let top) = value, let inner = top["timeline"] { timeline = inner }
    guard case .array(let sent)? = timeline["overlays"], let theirs = sent.first(where: { $0["grade"] != nil })?["grade"] else {
        Issue.record("no lane is graded in \(name)"); return
    }
    let p = try ServerTimeline.local(timeline, id: "from-the-server") { key, _ in key }
    #expect(p.overlays.contains { $0.grade.map { !Grade.isNone($0) } == true }, "the lane's grade wasn't read")
    let keys = Dictionary((p.items.map(\.key) + p.sounds.map(\.key) + p.overlays.map(\.key)).map { ($0, $0) }, uniquingKeysWith: { a, _ in a })
    guard case .array(let back)? = try ServerTimeline.shared(p, id: "s", keys: keys, over: timeline)["overlays"] else { Issue.record("no lanes sent back"); return }
    #expect(back.contains { $0["grade"] == theirs }, "the grade came back otherwise: \(back.compactMap { $0["grade"] })")
}

@Test func theServersMasksAnswerIsRead() throws {
    guard let value = try servers("device-masks.json") else { return }
    let set = try read(ServerMaskSet.self, value)
    #expect(set.available && set.names.contains("subject") && set.names.contains("depth"))
    // Each person's own mask (the server's S-26): named in the set, a face naming its person, the model credited.
    #expect(set.names.contains("person-1") && set.names.contains("person-2"))
    #expect(set.faces.first?.person == "person-1" && set.madeBy["person"] != nil)
    #expect(set.names.filter(MaskLayer.isModelMask) == MaskLayer.ordered(set.names))
}

/// Where files go (its S-72): a label and an example for each kind the phone sends.
@Test func theServersStorageIsRead() throws {
    guard let value = try servers("device-storage.json") else { return }
    let answer = try read(WhereFilesGo.self, value)
    #expect(FootagePath.isDay(answer.day))
    for name in [WhereFilesGo.photos, WhereFilesGo.takes, WhereFilesGo.imports] {
        let kind = try #require(answer.kind(name), "the server's example has no \(name)")
        #expect(!kind.label.isEmpty && kind.example.hasPrefix(kind.folder), "\(name): \(kind.example)")
    }
}

@Test func theServersCapabilitiesAreRead() throws {
    guard let value = try servers("capabilities.json") else { return }
    let capabilities = try read(Capabilities.self, value)
    // Masks for the phone's own photos (DeviceAssets.swift; the server's S-8).
    #expect(capabilities.masksForOwnPhotos)
    // Which build runs (the server's S-17).
    #expect(capabilities.build != nil)
    // It says where files go (its S-72).
    #expect(capabilities.storage != nil)
    // The process version it writes (the server's S-30): the phone's own, and the one the server's pipeline names
    // (its S-42; PipelineContractTests.swift holds the rest), so the lockstep is the constants against the server's
    // file, not two literals; absent from an older server, 12.
    #expect(capabilities.build?.processVersion == ServerEdit.processVersion && !capabilities.writesOlderEdits)
    let pipeline = try #require(try servers("pipeline.json"), "no contract/server/pipeline.json: dev/peer --contract")
    #expect(capabilities.build?.processVersion.map { Double($0) } == pipeline["process"]?["version"]?.number,
            "process.version: capabilities.json \(capabilities.build?.processVersion ?? 0), pipeline.json \(pipeline["process"]?["version"]?.number ?? .nan)")
    #expect(Capabilities.Build(version: "0.1.0", revision: "abc").processVersionWritten == 12)
    // The stream carries timelines and photo edits (the server's S-43; TimelineSync.swift hears both).
    let kinds = try #require(capabilities.events?.kinds, "the capabilities name no event stream")
    #expect(kinds.contains("timeline") && kinds.contains("edit"), "events.kinds: \(kinds)")
}

/// The server's `edit` event (its S-43, `contract/server/event-edit.json`), framed as the stream sends it, is read as
/// the photo's key, head and etag (EditChange; EditorModel's `hearServerEdit`).
@Test func theServersEditEventIsRead() throws {
    guard let value = try servers("event-edit.json") else { return }
    let data = try JSONEncoder().encode(value)
    var parser = ServerSentEventParser()
    let framed = Array("id: 3f2a-9\nevent: edit\ndata: ".utf8) + Array(data) + Array("\n\n".utf8)
    let events = parser.feed(framed)
    try #require(events.count == 1)
    guard case .edit(let change) = LibraryEvent(events[0]) else { Issue.record("not an edit event: \(events[0])"); return }
    #expect(change.key == value["key"]?.string && !change.key.isEmpty)
    #expect(change.head == value["head"]?.string && change.etag == value["etag"]?.string)
    #expect(change.at == 1_766_059_200_000 && change.photoKey == change.key)
}

/// The server's credits (its S-29, `GET /api/device/credits`), read as the credits page reads them, the phone's own
/// list in the same type (CreditsView.swift's "Your server").
@Test func theServersCreditsAreRead() throws {
    guard let value = try servers("credits.json") else { return }
    let credits = try read(Credits.self, value)
    #expect(credits.app.name == "Tonalité" && credits.app.licence == "Apache-2.0")
    #expect(credits.groups.first == "Imaging" && credits.groups.contains("Machine learning"))
    #expect(!credits.projects.isEmpty && credits.projects.allSatisfy { credits.groups.contains($0.group) })
    #expect(!(credits.rust ?? []).isEmpty && !(credits.npm ?? []).isEmpty)
    #expect(credits.moduleNames?["masks"] != nil)
    // An add-on's mark, in the web's words.
    if let addOn = credits.projects.first(where: { $0.addOn != nil }) {
        #expect(credits.marks(addOn).contains { $0.hasPrefix("Add-on: ") && $0.hasSuffix(", built on the server") })
    }
    #expect(credits.npm?.contains { $0.app == true } == true)
}

/// A grade the server saves leaves out fields whose value is 0 (tonality-editor docs/PEER.md, S-10): the phone reads
/// an absent field of the server's form as 0, not as a new edit's default (a new edit's gamut mapping is 100).
@Test func anAbsentFieldOfTheServersGradeIsZero() throws {
    let edit = try JSONDecoder().decode(ServerEdit.self, from: Data(#"{"processVersion":\#(ServerEdit.processVersion)}"#.utf8))
    let recipe = edit.recipe
    #expect(recipe.gamutMap == 0 && recipe.saturation == 0 && recipe.vibrance == 0)
}


/// What an edit needs to render (the server's S-18): the three examples read, the lens pass as the phone's profile,
/// and the files' routes.
@Test(arguments: ["device-render.json", "device-render-monochrome.json", "device-render-film.json"])
func theServersRenderAnswerIsRead(_ name: String) throws {
    guard let value = try servers(name) else { return }
    let render = try read(ServerRender.self, value)
    #expect(render.unknownNeeds.isEmpty, "the phone doesn't know \(render.unknownNeeds)")
    // The 85 mm's profile, as opcodes: distortion, lateral CA and vignetting, close to the lensfun model's.
    let profile = try #require(render.lensProfile?.lensProfile)
    #expect(profile.id.hasPrefix("lensfun:") && profile.distortion != nil && profile.vignetting != nil && profile.hasChromatic)
    switch name {
    case "device-render.json":
        #expect(render.lens != nil && render.lut?.file.hasPrefix(ServerClient.prefix) == true)
    case "device-render-monochrome.json":
        #expect(render.lens == nil && render.monochromeStock?.file?.hasPrefix(ServerClient.prefix) == true)
    default:
        #expect(render.filmStock?.id != nil)
    }
}

/// A ProRAW's render answer (the server's S-25): its own tone map as the edit resolves it, on for a new edit; `null`
/// for any other file.
@Test func theServersProRAWRenderAnswerNamesItsToneMap() throws {
    guard let proraw = try servers("device-render-proraw.json"), let nef = try servers("device-render.json") else { return }
    #expect(try read(ServerRender.self, proraw).cameraToneMap == true)
    #expect(try read(ServerRender.self, nef).cameraToneMap == nil)
}

/// A lens correction set against a profile the phone has from the server renders; one it hasn't is held back.
@Test func aLensCorrectionRendersWithTheServersProfile() throws {
    let json = #"{"processVersion": 12, "lens": {"profile": "lensfun:Nikon/Nikon AF-S Nikkor 85mm f/1.8G 179", "distortion": 100}}"#
    let edit = try JSONDecoder().decode(ServerEdit.self, from: Data(json.utf8))
    #expect(edit.missing().contains("Lens"))
    #expect(!edit.missing(lenses: ["lensfun:Nikon/Nikon AF-S Nikkor 85mm f/1.8G 179"]).contains("Lens"))
}
