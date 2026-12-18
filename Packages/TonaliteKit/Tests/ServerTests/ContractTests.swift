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
    p.separateSound(1)
    // Lanes: a video above, a picture below, a title above them, a sped-up clip with its sound apart on a lane.
    let video = p.addOverlay(.video, key: "Videos/IMG_2.mov", inS: 1, outS: 3, at: 2, lane: 0)
    p.overlays[video].opacity = 0.8
    p.overlays[video].transform = Project.Transform(x: 0.25, y: 0.25, scale: 0.4)
    p.setOverlayFades(video, in: 0.25, out: 0.25)
    p.setOverlaySpeed(video, 0.5)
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

/// The server's examples of a timeline (`contract/server/timeline-*.json`, copied by `dev/peer --contract`) are read
/// as the phone reads one from the server. None there yet is no failure: the server's half comes when it does.
@Test func theServersTimelinesAreRead() throws {
    let folder = contract.appendingPathComponent("server", isDirectory: true)
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    for url in files where url.lastPathComponent.hasPrefix("timeline-") && url.pathExtension == "json" {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
        #expect(throws: Never.self, "\(url.lastPathComponent) isn't read") {
            _ = try ServerTimeline.local(value, id: "from-the-server") { key, _ in key }
        }
    }
}
