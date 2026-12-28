// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The sliders' ranges the server keeps a saved edit to (EditRanges.swift; its S-75): the phone's table is the server's,
// what it keeps is what the server keeps, and nothing the phone's own sliders write is ever outside it.

import ColorScience
import Cut
import Develop
import Foundation
@testable import Server
import Testing

@Suite struct EditRangesTests {
    private static let contract = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("contract/server", isDirectory: true)

    private static func example(_ name: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: contract.appendingPathComponent(name)))
    }

    @Test func theTableIsTheServers() throws {
        let theirs = try #require(try Self.example("edit-ranges.json")["ranges"]?.object)
        #expect(Set(theirs.keys) == Set(EditRanges.table.keys), "\(Set(theirs.keys).symmetricDifference(EditRanges.table.keys).sorted())")
        for (path, r) in EditRanges.table {
            #expect(theirs[path]?["min"]?.number == r.min && theirs[path]?["max"]?.number == r.max && theirs[path]?["period"]?.number == r.period, "\(path)")
        }
    }

    /// The server's example of a save it corrected: read, its fields named, and what it holds is in range here too.
    @Test func aCorrectedSaveIsRead() throws {
        let state = try JSONDecoder().decode(ServerEditState.self, from: JSONEncoder().encode(try Self.example("edit-clamped.json")))
        #expect(state.clamped == ["saturation", "geometry.rotate", "masks[0].exposure"])
        #expect(state.edit.inRange.clamped.allSatisfy { $0.hasPrefix("geometry.crop") }, "\(state.edit.inRange.clamped)")
        // The same three sent as they may have been: kept here to what the server kept.
        let sent = state.edit.setting("saturation", to: .number(130)).setting("geometry.rotate", to: .number(90))
        var tree = sent.tree
        guard case .array(var masks)? = tree["masks"], case .object(var layer)? = masks.first else { Issue.record("no mask"); return }
        layer["exposure"] = .number(9)
        masks[0] = .object(layer)
        tree["masks"] = .array(masks)
        let (kept, clamped) = ServerEdit(tree: tree).inRange
        #expect(Set(clamped) == Set(state.clamped))
        #expect(kept == state.edit)
    }

    @Test func aValueInRangeIsUntouchedAndAHueGoesRound() {
        let tree: [String: JSONValue] = [
            "saturation": .number(0.1 + 0.2), "colorGrading": .object(["shadows": .object(["hue": .number(370), "saturation": .number(100)])]),
            "defringe": .object(["purpleHue": .array([.number(-20), .number(360)])]), "notKnown": .number(1e9), "tone": .object(["curve": .array([.array([.number(9), .number(9)])])]),
        ]
        let (kept, clamped) = EditRanges.keep(tree)
        #expect(clamped == ["colorGrading.shadows.hue", "defringe.purpleHue[0]"])
        #expect(kept["saturation"] == tree["saturation"] && kept["notKnown"] == tree["notKnown"] && kept["tone"] == tree["tone"])
        #expect(kept["colorGrading"]?["shadows"]?["hue"] == .number(10) && kept["defringe"]?["purpleHue"] == .array([.number(340), .number(360)]))
    }

    /// The phone's sliders at their ends (App's Tool.swift), written as the server reads them: Contrast, Whites and Blacks
    /// go as other numbers than they show, and a rounding past an end would have every save corrected.
    @Test func theSlidersEndsAreInRange() {
        for end in [-1.0, 1.0] {
            var r = EditRecipe()
            r.exposure = 5 * end
            (r.highlights, r.shadows, r.whites, r.blacks) = (100 * end, 100 * end, 100 * end, 100 * end)
            (r.saturation, r.vibrance) = (100 * end, 100 * end)
            r.contrast = end < 0 ? -70 : 100
            (r.perChannel, r.toWhite, r.gamutMap) = end < 0 ? (0, 0, 0) : (100, 100, 100)
            r.whiteBalance = WhiteBalance(temperature: end < 0 ? 2000 : 12000, tint: 150 * end)
            var presence = Presence()
            (presence.texture, presence.clarity, presence.dehaze) = (100 * end, 100 * end, 100 * end)
            r.presence = presence
            #expect(ServerEdit(r).inRange.clamped.isEmpty, "\(ServerEdit(r).inRange.clamped)")
            #expect(r.inRange == r)
        }
        // A spot's size goes through a logarithm.
        for v in [0.0, 100] {
            var r = EditRecipe()
            r.spots = [Spot(radius: Spot.radius(sizeValue: v))]
            #expect(ServerEdit(r).inRange.clamped.isEmpty, "\(ServerEdit(r).inRange.clamped)")
        }
        // And every step of the three between.
        for v in -100...100 {
            var r = EditRecipe()
            (r.contrast, r.whites, r.blacks) = (Double(max(v, -70)), Double(v), Double(v))
            #expect(ServerEdit(r).inRange.clamped.isEmpty, "\(v): \(ServerEdit(r).inRange.clamped)")
        }
    }

    /// An edit from before, a value outside: what is kept here is what comes back from the server.
    @Test func anOldEditIsKnownInItsAnswer() {
        var r = EditRecipe()
        (r.saturation, r.contrast, r.exposure) = (140, 30, 0.35)
        let answered = ServerEdit(r).inRange.edit.recipe
        #expect(answered.saturation == 100 && answered.exposure == 0.35)
        #expect(r.inRange == answered && answered.inRange == answered && r != answered)
    }

    @Test func aPresetsFileIsKeptToTheRanges() throws {
        var r = EditRecipe()
        r.vibrance = 40
        let file = try Preset(name: "Strong", sections: [.color, .light], from: r).file()
        let wild = try #require(String(data: file, encoding: .utf8)).replacingOccurrences(of: "\"vibrance\" : 40", with: "\"vibrance\" : 400")
        #expect(wild.contains("400"))
        #expect(try Preset.read(Data(wild.utf8), fileName: "a.json").preset.edit.vibrance == 100)
    }

    /// The server's own fields don't go back to it: a clip's Most enlargement, and an answer's `clamped`.
    @Test func whatIsTheServersIsNotSentBack() throws {
        let clip = ServerClipDocument(tree: ["volumeDb": .number(-3), "steadyBudget": .number(0.05), "clamped": .array([.string("grade.saturation")]), "speed": .number(2)])
        #expect(clip.sent.tree == ["volumeDb": .number(-3), "speed": .number(2)])
        let p = Project(id: "p", name: "One")
        let before = JSONValue.object(["clamped": .array([.string("items[0].grade.saturation")]), "theirs": .number(1)])
        guard case .object(let sent) = try ServerTimeline.shared(p, id: "s", keys: [:], over: before) else { Issue.record("nothing sent"); return }
        #expect(sent["clamped"] == nil && sent["theirs"] == .number(1))
    }
}
