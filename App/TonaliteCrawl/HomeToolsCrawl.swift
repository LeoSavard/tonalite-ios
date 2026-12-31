// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home's own tools (the owner, 2026-12-30): Merge photos asks what to make in a menu over the page, with "Take the photos" for
// the three kinds the camera can take (MergeTool.swift); Send to server plans a card as the server answers, sends it, and finds
// nothing left to send the second time (SendPage.swift). The card is a folder of made-up files, `-TonaliteCard`; the server, the
// stand-in.

import XCTest

final class HomeToolsCrawl: XCTestCase {
    @MainActor
    func testMergeIsChosenOverHome() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let merge = app.buttons["home.merge"]
        XCTAssertTrue(merge.waitForExistence(timeout: 30), "no Merge photos on Home")
        XCTAssertTrue(app.staticTexts["Standalone tools"].exists, "no heading over the tools")
        XCTAssertTrue(app.buttons["home.send"].exists, "no Send to server on Home")
        XCTAssertLessThan(app.buttons["home.photos"].frame.maxY, merge.frame.minY, "Merge photos isn't under Photos")
        XCTAssertLessThan(merge.frame.maxY, app.buttons["home.videos"].frame.minY, "Merge photos isn't over Videos")
        XCTAssertLessThan(app.buttons["home.videos"].frame.maxY, app.buttons["home.send"].frame.minY, "Send to server isn't under Videos")
        keep(app, "Home")
        let take = app.buttons["Take the photos"], files = app.buttons["From Files"]
        func choose(_ kind: String) {
            merge.tap()
            let one = app.buttons[kind]
            XCTAssertTrue(one.waitForExistence(timeout: 5), "the menu has no \(kind)")
            if kind == "Focus stack" {
                for all in ["Panorama", "HDR", "Printed photo"] { XCTAssertTrue(app.buttons[all].exists, "the menu has no \(all)") }
                keep(app, "Merge photos: the four kinds")
            }
            one.tap()
            XCTAssertTrue(files.waitForExistence(timeout: 5), "\(kind) offers no Files")
            keep(app, "Merge photos: \(kind)")
        }
        // No camera takes a focus stack.
        choose("Focus stack")
        XCTAssertFalse(take.exists, "a focus stack offers the camera")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        if files.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap() }
        XCTAssertTrue(files.waitForNonExistence(timeout: 5), "the menu stays")
        // An HDR photo: the photo camera, HDR lit.
        choose("HDR")
        take.tap()
        let series = app.buttons["photo.series"]
        XCTAssertTrue(series.waitForExistence(timeout: 20), "the photo camera didn't come")
        XCTAssertTrue(series.label.contains("HDR"), "HDR isn't lit: \(series.label)")
        series.tap()
        XCTAssertTrue(app.buttons["photo.single"].waitForExistence(timeout: 5))
        app.buttons["photo.single"].tap()
        app.buttons["camera.close"].tap()
        XCTAssertTrue(merge.waitForExistence(timeout: 10), "not back on Home")
        // A panorama: the same camera, its guide.
        choose("Panorama")
        take.tap()
        XCTAssertTrue(app.staticTexts["panorama.status"].waitForExistence(timeout: 20), "the panorama's camera didn't come")
        keep(app, "Panorama, from Merge photos")
        app.buttons["camera.close"].tap()
        XCTAssertTrue(merge.waitForExistence(timeout: 10), "not back on Home")
        // A printed photo: its own camera.
        choose("Printed photo")
        take.tap()
        XCTAssertTrue(app.buttons["print.shutter"].waitForExistence(timeout: 20), "the print's camera didn't come")
        keep(app, "Printed photo, from Merge photos")
    }

    @MainActor
    func testACardIsSentToTheServer() async throws {
        let server = StandInServer()
        server.panoramas = true
        server.footageFolder = "Videos"
        let base = try server.start()
        defer { server.stop() }
        let card = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("NIKON D850", isDirectory: true)
        try Self.fill(card)
        defer { try? FileManager.default.removeItem(at: card) }
        let s = try StandIn(self, "send-folder", arguments: ["-TonaliteCard", card.path], timeline: false)
        // No server: the page says so, and offers to pair.
        XCTAssertTrue(s.reach(s.element("home.send")), "no Send to server on Home")
        s.element("home.send").tap()
        XCTAssertTrue(s.element("send.pair").waitForExistence(timeout: 10), "with no server, nothing says to pair one")
        s.keep(self, "Send to server, no server")
        s.app.navigationBars.buttons.firstMatch.tap()
        try await s.pair(with: base)
        defer { s.unpair() }
        XCTAssertTrue(s.reach(s.element("home.send")))
        s.element("home.send").tap()

        // Where this server files things, read as it was connected.
        let layout = s.element("send.layout")
        XCTAssertTrue(layout.waitForExistence(timeout: 15), "the server's folders aren't there")
        layout.tap()
        let photos = s.element("storage.photos")
        XCTAssertTrue(photos.waitForExistence(timeout: 5) && photos.label.contains("Editing"), "not the server's words")
        s.keep(self, "Send to server, where files go")

        let known = s.element("send.known")
        XCTAssertTrue(known.waitForExistence(timeout: 10) && known.label.contains("NIKON D850"), "the card isn't offered by its name")
        known.tap()
        let summary = s.element("send.summary"), start = s.element("send.start")
        XCTAssertTrue(start.waitForExistence(timeout: 20), "no plan came: \(s.element("send.problem").exists ? s.element("send.problem").label : "")")
        XCTAssertEqual(summary.label, "2 photos, 1 video to send")
        XCTAssertTrue(start.label.contains("3 files"), start.label)
        XCTAssertTrue(server.photosSent.isEmpty, "something went before Send")
        s.keep(self, "Send to server, the plan")
        start.tap()
        let progress = s.element("send.progress")
        let end = Date().addingTimeInterval(60)
        while Date() < end, !(progress.exists && progress.label.hasPrefix("3 files sent")) { s.pause(0.3) }
        XCTAssertTrue(progress.exists && progress.label == "3 files sent", "not sent: \(progress.exists ? progress.label : "nothing said")")
        s.keep(self, "Send to server, sent")
        let sent = server.photosSent
        XCTAssertEqual(Set(sent.keys), ["NIKON D850/DCIM/100NIKON/DSC_0001.NEF", "NIKON D850/DCIM/100NIKON/DSC_0002.NEF", "NIKON D850/PRIVATE/M4ROOT/CLIP/C0001.MP4"], "\(sent)")
        XCTAssertEqual(sent["NIKON D850/DCIM/100NIKON/DSC_0001.NEF"], 5_000_000)

        // The same card again: all of it is there.
        s.element("send.another").tap()
        XCTAssertTrue(known.waitForExistence(timeout: 10))
        known.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 20))
        XCTAssertEqual(summary.label, "Nothing to send")
        XCTAssertFalse(start.exists, "nothing to send, and Send is offered")
        s.keep(self, "Send to server, all there already")
    }

    /// A card's files, of made-up bytes.
    private static func fill(_ card: URL) throws {
        try? FileManager.default.removeItem(at: card)
        for (path, bytes) in [("DCIM/100NIKON/DSC_0001.NEF", 5_000_000), ("DCIM/100NIKON/DSC_0002.NEF", 300_000), ("DCIM/100NIKON/._DSC_0001.NEF", 4096),
                              ("PRIVATE/M4ROOT/CLIP/C0001.MP4", 2_000_000), ("notes.txt", 12)] {
            let url = card.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: bytes).write(to: url)
        }
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
