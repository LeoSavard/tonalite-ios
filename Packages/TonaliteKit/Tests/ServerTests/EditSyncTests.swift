// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A server photo kept in step (EditSync.swift; the server's S-43, docs/PEER.md P-45): what an `edit` event asks of
// the open photo, and the saves kept to be sent again with their backoff.

import Develop
import Foundation
@testable import Server
import Testing

@Test func anEditEventReloadsTheOpenPhotoOnlyWhenItsHeadMovedAndNothingIsUnsaved() {
    typealias R = EditRefresh
    let open = "0123456789abcdef0123456789abcdef01234567"
    // Another photo's, or no server photo open: nothing.
    #expect(R.decide(eventKey: "other", eventHead: "n2", openKey: open, heldHead: "n1", dirty: false, saving: false) == .ignore)
    #expect(R.decide(eventKey: open, eventHead: "n2", openKey: nil, heldHead: nil, dirty: false, saving: false) == .ignore)
    // A virtual copy's save is the copy's head, not the photo's.
    #expect(R.decide(eventKey: open + "~c1", eventHead: "n2", openKey: open, heldHead: "n1", dirty: false, saving: false) == .ignore)
    // This phone's own save: the head the save answered is the one heard.
    #expect(R.decide(eventKey: open, eventHead: "n1", openKey: open, heldHead: "n1", dirty: true, saving: true) == .ignore)
    // Changed elsewhere, nothing unsaved here: read again.
    #expect(R.decide(eventKey: open, eventHead: "n2", openKey: open, heldHead: "n1", dirty: false, saving: false) == .reload)
    // Changed elsewhere while this phone has changes, or a save on its way: the next save's merge settles it.
    #expect(R.decide(eventKey: open, eventHead: "n2", openKey: open, heldHead: "n1", dirty: true, saving: false) == .behind)
    #expect(R.decide(eventKey: open, eventHead: "n2", openKey: open, heldHead: "n1", dirty: false, saving: true) == .behind)
}

@Test func aNewerSaveOfAPhotoReplacesTheOlderAndTheOrderIsOldestFirst() {
    var q = PendingEditSaves()
    #expect(q.isEmpty && q.count == 0 && q.nextTry == nil)
    q.put(PendingEditSave(key: "a", edit: ServerEdit(), base: "n1", checkpoint: true, session: "s1", since: 10))
    q.put(PendingEditSave(key: "b", edit: ServerEdit(), base: "m1", checkpoint: false, session: "s1", since: 11))
    q.failed("a")
    q.failed("a")
    #expect(q.keys == ["a", "b"] && q["a"]?.failures == 3)
    // The newer save of `a` carries the whole edit: it takes the older's place, keeps its failures and its age.
    q.put(PendingEditSave(key: "a", edit: ServerEdit(), base: "n1", checkpoint: false, session: "s1", since: 20))
    #expect(q.count == 2 && q.keys == ["a", "b"])
    #expect(q["a"]?.checkpoint == false && q["a"]?.failures == 3 && q["a"]?.since == 10)
    #expect(q.remove("a")?.key == "a" && q.keys == ["b"])
    #expect(q.remove("a") == nil)
    q.failed("nobody")
    #expect(q.count == 1)
}

@Test func theBackoffDoublesFromASecondToAMinuteAndStaysThere() {
    let waits = (1...9).map { PendingEditSaves.backoff(after: $0) }
    #expect(waits == [1, 2, 4, 8, 16, 32, 60, 60, 60].map { Duration.seconds($0) })
    #expect(PendingEditSaves.backoff(after: 0) == .seconds(1), "before any failure, a second")
    var q = PendingEditSaves()
    q.put(PendingEditSave(key: "a", edit: ServerEdit(), base: "n1", checkpoint: false, session: nil, failures: 5))
    q.put(PendingEditSave(key: "b", edit: ServerEdit(), base: "m1", checkpoint: false, session: nil, failures: 2))
    #expect(q.nextTry == .seconds(2), "the next try is the soonest entry's")
}

@Test func theSavesKeptComeBackAsTheyWereFromTheirJSON() throws {
    var q = PendingEditSaves()
    var recipe = EditRecipe()
    recipe.exposure = 0.7
    q.put(PendingEditSave(key: "a", edit: ServerEdit(recipe, over: nil), base: "n1", checkpoint: true, session: "s1", failures: 2, since: 1234))
    q.put(PendingEditSave(key: "b", edit: ServerEdit(), base: "m1", checkpoint: false, session: nil, since: 1235))
    let data = try JSONEncoder().encode(q)
    let back = try JSONDecoder().decode(PendingEditSaves.self, from: data)
    #expect(back == q)
    #expect(back["a"]?.edit.recipe.exposure == 0.7)
    // Nothing of the photo but its key and the edit's JSON.
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains("\"key\":\"a\"") && !text.contains("fileName") && !text.contains("path"))
}
