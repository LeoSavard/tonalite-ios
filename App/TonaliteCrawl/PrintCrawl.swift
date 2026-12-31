// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A paper print taken with the app's camera, the stand-in's (PrintCamera.swift; the owner, 2026-12-31): the next dot is the yellow
// one, the plane shows how the phone leans, the merge can be left while it works and once it is done, without opening what it
// made, and close-ups not merged wait in the library.

import XCTest

final class PrintCrawl: XCTestCase {
    @MainActor
    private func open(_ s: StandIn) throws {
        let merge = s.element("home.merge")
        XCTAssertTrue(merge.waitForExistence(timeout: 40), "no Merge photos on Home")
        if !s.element("home.merge.print").exists { XCTAssertTrue(s.reach(merge)); merge.tap() }
        XCTAssertTrue(s.element("home.merge.print").waitForExistence(timeout: 5))
        if !s.element("home.merge.print.take").exists { s.element("home.merge.print").tap() }
        XCTAssertTrue(s.element("home.merge.print.take").waitForExistence(timeout: 5), "no camera for a print")
        s.pause(0.6)
        s.element("home.merge.print.take").tap()
        XCTAssertTrue(s.app.buttons["print.shutter"].waitForExistence(timeout: 20), "the print's camera didn't come")
    }

    /// The whole print, then `closeUps` of it.
    @MainActor
    private func take(_ s: StandIn, closeUps: Int, keep: String? = nil) {
        let shutter = s.app.buttons["print.shutter"], status = s.element("print.status")
        func press(_ until: String) {
            let ready = Date().addingTimeInterval(20)
            while Date() < ready, !shutter.isEnabled { s.pause(0.2) }
            shutter.tap()
            let end = Date().addingTimeInterval(60)
            while Date() < end, !status.label.contains(until) { s.pause(0.3) }
            XCTAssertTrue(status.label.contains(until), "the words are “\(status.label)”, not “\(until)”")
        }
        press("come close")
        for n in 1...closeUps { press("\(n) of ") }
        // The stand-in hand is over the next point.
        let there = Date().addingTimeInterval(20)
        while Date() < there, status.label.contains("looking for") { s.pause(0.2) }
        if let keep { s.pause(1); s.keep(self, keep) }
    }

    @MainActor
    func testAPrintsMergeIsLeftWhileItWorksAndOnceItIsDone() throws {
        continueAfterFailure = false
        let s = try StandIn(self, "print", timeline: false)
        try open(s)
        XCTAssertTrue(s.element("print.status").label.contains("Hold the phone level"), s.element("print.status").label)
        s.keep(self, "Print: the whole print first")
        take(s, closeUps: 2, keep: "Print: the next dot in yellow")
        XCTAssertTrue(s.element("print.status").label.contains("yellow dot"), s.element("print.status").label)
        s.app.buttons["print.merge"].tap()
        // Left while it works.
        let leave = s.app.buttons["working.leave"]
        XCTAssertTrue(leave.waitForExistence(timeout: 10), "no way back from the merge")
        s.keep(self, "Print: merging")
        leave.tap()
        XCTAssertTrue(s.element("home.photos").waitForExistence(timeout: 10), "not back on Home")
        s.element("home.photos").tap()
        let shot = s.app.buttons.matching(identifier: "library.shot").firstMatch
        XCTAssertTrue(shot.waitForExistence(timeout: 20), "the library lists no print")
        XCTAssertTrue(shot.label.contains("Printed photo") && shot.label.contains("2 close-ups"), shot.label)
        let done = Date().addingTimeInterval(180)
        while Date() < done, s.app.staticTexts["Merging"].exists || s.app.staticTexts["Waiting"].exists { s.pause(0.5) }
        XCTAssertFalse(s.app.staticTexts["Not merged yet"].exists, "the merge did not go on without its screen")
        s.keep(self, "Print: merged, in the library")
        s.app.navigationBars.buttons.firstMatch.tap()

        // Another, waited for, and left without opening it.
        try open(s)
        take(s, closeUps: 2)
        s.app.buttons["print.merge"].tap()
        let back = s.app.buttons["print.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 180), "the merge didn't end")
        XCTAssertTrue(s.app.buttons["print.open"].exists && s.app.buttons["print.another"].exists)
        s.keep(self, "Print: merged, and the ways on")
        back.tap()
        XCTAssertTrue(s.element("home.merge").waitForExistence(timeout: 10) && !back.exists, "not back on Home")
    }

    @MainActor
    func testCloseUpsKeptAreMergedFromTheLibraryAndThePlaneSaysHowThePhoneLeans() throws {
        continueAfterFailure = false
        let s = try StandIn(self, "print-lean", arguments: ["-print.lean", "11"], timeline: false)
        try open(s)
        take(s, closeUps: 2, keep: "Print: the phone leans")
        XCTAssertTrue(s.element("print.status").label.contains("level the phone"), s.element("print.status").label)
        s.app.buttons["print.close"].tap()
        let keep = s.app.buttons["print.keep"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5), "the close-ups can't be kept")
        s.keep(self, "Print: leaving")
        keep.tap()
        XCTAssertTrue(s.element("home.photos").waitForExistence(timeout: 10))
        s.element("home.photos").tap()
        let merge = s.app.buttons["library.merge"].firstMatch
        XCTAssertTrue(merge.waitForExistence(timeout: 20), "the library doesn't offer to merge the close-ups")
        s.keep(self, "Print: close-ups waiting in the library")
        merge.tap()
        XCTAssertTrue(merge.waitForNonExistence(timeout: 20))
        let done = Date().addingTimeInterval(180)
        while Date() < done, s.app.staticTexts["Merging"].exists || s.app.staticTexts["Waiting"].exists { s.pause(0.5) }
        XCTAssertFalse(merge.exists, "they were not merged")
    }
}
