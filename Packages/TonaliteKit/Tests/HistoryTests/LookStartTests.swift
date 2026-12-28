// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo opened for the first time with the look it was taken with (PhotoEdit.start(look:)): a version of its own, named,
// after the photo as it was taken.

import Develop
import Foundation
import History
import Testing

@Suite struct LookStartTests {
    private var look: EditRecipe {
        var r = EditRecipe()
        (r.exposure, r.contrast) = (0.7, 20)
        return r
    }

    @Test func theLookIsAVersionAfterThePhoto() throws {
        var e = PhotoEdit(history: History(current: EditRecipe()))
        let added = e.start(look: look, named: "Look: Warm", session: "s")
        #expect(added)
        #expect(e.current == look && e.history.nodes.count == 2 && e.history.headNode.label == "Look: Warm")
        #expect(e.history.node(History.original)?.recipe == EditRecipe())
        // The next change is a step after it, not written into it.
        var next = look
        next.exposure = 0.9
        _ = e.history.commit(next, base: e.history.head, checkpoint: true, session: "s")
        #expect(e.history.nodes.count == 3 && e.history.nodes[1].recipe == look)
    }

    @Test func aCropTheFileAsksForStays() {
        var e = PhotoEdit(history: History(current: EditRecipe()))
        e.start(cropped: Crop(left: 0.1, top: 0, right: 0.9, bottom: 1), session: "s")
        let cropped = e.current
        #expect(cropped.geometry != nil)
        var seen = cropped
        seen.exposure = 0.7
        let added = e.start(look: seen, named: "Look: Warm", session: "s")
        #expect(added)
        #expect(e.current.geometry == cropped.geometry && e.history.nodes.count == 3)
    }

    @Test func aLookThatChangesNothingIsNoVersion() {
        var e = PhotoEdit(history: History(current: EditRecipe()))
        let added = e.start(look: EditRecipe(), named: "Look: Plain", session: "s")
        #expect(!added)
        #expect(e.history.nodes.count == 1)
    }
}
