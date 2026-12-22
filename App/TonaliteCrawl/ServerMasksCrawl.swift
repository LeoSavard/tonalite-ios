// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Your server's masks for the iPhone's own photo (the owner, 2026-12-18; docs/PARITY.md, row 9), against the stand-in
// server (StandInServer.swift): paired by its link, a photo opened, its masks made at once with no button to ask,
// Server-assisted masks pressed, the photo sent to the server (it hadn't it) and its masks read, a new branch of
// History from the original named for them, and the version saying whose masks it uses. Then a version from before
// opened: the iPhone's masks again, and the button back. Unpaired at the end. And each person's own mask (the server's
// S-26): offered under People after the rest, as the web names them ("Person 1", "Person 2"), and credited.

import XCTest

final class ServerMasksCrawl: XCTestCase {
    /// A copy of the first photo given, a few bytes longer: another file to the app and the server, with no edit or
    /// masks yet. Removed by the caller.
    private func freshPhoto() throws -> String {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let given = photos.first else { throw XCTSkip("no photo given") }
        let photo = NSTemporaryDirectory() + "server-masks-\(UUID().uuidString).jpg"
        var bytes = try Data(contentsOf: URL(fileURLWithPath: given))
        bytes.append(Data(UUID().uuidString.utf8))
        try bytes.write(to: URL(fileURLWithPath: photo))
        return photo
    }

    /// The app paired with the stand-in at `base` by the link the editor's QR code holds, `photo` open.
    @MainActor
    private func paired(_ base: URL, photo: String) async throws -> XCUIApplication {
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo]
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link offers to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")
        return app
    }

    /// Two people, each with a mask of their own (the server's S-26): Server-assisted masks reads `person-1` and
    /// `person-2`; People offers them after the subject as "Person 1" and "Person 2"; SAM 2.1 is credited with "each
    /// person"; a layer on the second is named "Person 2" and renders.
    @MainActor
    func testEachPersonHasAMaskOfTheirOwn() async throws {
        let photo = try freshPhoto()
        defer { try? FileManager.default.removeItem(atPath: photo) }
        let server = StandInServer()
        server.people = true
        let base = try server.start()
        defer { server.stop() }
        let app = try await paired(base, photo: photo)
        defer { unpair(app) }
        guard app.buttons["group.light"].waitForExistence(timeout: 180) else {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let group = app.buttons["group.masks"]
        XCTAssertTrue(app.reachGroup(group), "Masks could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        let ask = app.buttons["mask.server"]
        XCTAssertTrue(ask.waitForExistence(timeout: 90), "no Server-assisted masks with a server that makes them paired")
        ask.tap()
        let uses = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'This version uses your server'")).firstMatch
        XCTAssertTrue(uses.waitForExistence(timeout: 90), "the version doesn't say it uses your server's masks")
        XCTAssertTrue(server.requests.contains { $0.hasSuffix("/masks/person-1") } && server.requests.contains { $0.hasSuffix("/masks/person-2") },
                      "each person's mask wasn't read: \(server.requests.filter { $0.contains("/masks") })")
        // People: the subject, then each person, in the server's order and the web's words.
        let people = app.buttons["mask.group.people"]
        XCTAssertTrue(people.waitForExistence(timeout: 5), "no People group")
        if !people.isSelected { people.tap() }
        let chips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mask.add.'"))
        XCTAssertTrue(chips.firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(chips.allElementsBoundByIndex.map(\.identifier), ["mask.add.subject", "mask.add.person-1", "mask.add.person-2"])
        XCTAssertEqual(app.buttons["mask.add.person-2"].label, "Add person 2")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'SAM 2.1, prompted by each face: each person'")).firstMatch.exists,
                      "each person's masks aren't credited as the web credits them")
        // The faces found, in the web's words.
        XCTAssertTrue(app.staticTexts["mask.faces"].exists, "the faces found aren't said")
        XCTAssertTrue(app.staticTexts["mask.faces"].label.hasSuffix("found."), app.staticTexts["mask.faces"].label)
        shot("Masks, People with two people")
        // A layer on the second person.
        app.buttons["mask.add.person-2"].tap()
        let layer = app.buttons["mask.0"]
        XCTAssertTrue(layer.waitForExistence(timeout: 5), "no layer added")
        XCTAssertEqual(layer.label, "Person 2")
        shot("Masks, a layer on Person 2")
    }

    @MainActor
    func testServerAssistedMasksBranchFromTheOriginal() async throws {
        let photo = try freshPhoto()
        defer { try? FileManager.default.removeItem(atPath: photo) }
        let server = StandInServer()
        let base = try server.start()
        defer { server.stop() }

        // Paired by the link the editor's QR code holds.
        let app = try await paired(base, photo: photo)
        defer { unpair(app) }
        guard app.buttons["group.light"].waitForExistence(timeout: 180) else {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }

        // Masks: none to ask for; with a server that makes masks paired, Server-assisted masks.
        let group = app.buttons["group.masks"]
        XCTAssertTrue(app.reachGroup(group), "Masks could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        XCTAssertFalse(app.buttons["mask.models"].exists, "the iPhone's own photo still asks for its masks")
        let ask = app.buttons["mask.server"]
        XCTAssertTrue(ask.waitForExistence(timeout: 90), "no Server-assisted masks with a server that makes them paired")
        shot("Masks, Server-assisted masks offered")
        ask.tap()

        // The masks read, and the version on them.
        let uses = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'This version uses your server'")).firstMatch
        XCTAssertTrue(uses.waitForExistence(timeout: 90), "the version doesn't say it uses your server's masks"
                      + (app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH \"Your server's masks couldn't\"")).firstMatch.label))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'BiRefNet HR-matting'")).firstMatch.exists,
                      "the subject's maker isn't credited")
        XCTAssertTrue(app.offersMask("subject") && app.offersMask("sky"), "the server's subject and sky aren't offered")
        XCTAssertFalse(ask.exists, "Server-assisted masks offered again on a version that uses them")
        shot("Masks, your server's")
        // Refine edges: the subject read again, credited to the matting model.
        let refine = app.buttons["mask.refine"]
        XCTAssertTrue(refine.exists, "no Refine edges where the server can refine")
        refine.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'edges by ViTMatte'")).firstMatch.waitForExistence(timeout: 30),
                      "the refined subject isn't credited")
        XCTAssertFalse(refine.exists, "Refine edges offered again once refined")
        XCTAssertTrue(server.requests.contains { $0.hasSuffix("/masks/refine") }, "the server wasn't asked to refine")
        let asked = server.requests.filter { $0.contains("/api/device/assets/") }
        XCTAssertEqual(asked.first?.hasSuffix("/claim"), true, "the photo wasn't claimed first: \(asked)")
        XCTAssertTrue(asked.contains { $0.hasPrefix("PUT ") }, "the photo the server hadn't wasn't sent: \(asked)")
        XCTAssertEqual(server.heldSizes.count, 1, "the server holds the photo")

        // The photo has no depth of its own: the server's, for Lens blur and haze by distance.
        let effects = app.buttons["group.effects"]
        XCTAssertTrue(app.reachGroup(effects), "Effects could not be scrolled into the strip")
        effects.tap()
        let depthTab = app.buttons["tab.depth"]
        XCTAssertTrue(depthTab.waitForExistence(timeout: 5), "no Depth tab in Effects")
        depthTab.tap()
        let amount = app.descendants(matching: .any)["slider.Lens blur amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 15), "no Lens blur with your server's depth")
        XCTAssertTrue(app.staticTexts["depth.source"].label.hasPrefix("Depth from your server"),
                      "the depth isn't credited to your server: \(app.staticTexts["depth.source"].label)")
        let track = amount.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: amount.frame.width * 0.3, dy: 0)))
        XCTAssertTrue(app.buttons["depth.pick"].waitForExistence(timeout: 3), "no Tap to focus once the photo blurs")
        shot("Depth, your server's, a lens blur")

        // Forgotten on the server: it no longer holds the photo.
        XCTAssertTrue(app.reachGroup(group), "Masks could not be scrolled into the strip")
        group.tap()
        let forget = app.buttons["mask.server.forget"]
        XCTAssertTrue(forget.waitForExistence(timeout: 5), "no Forget this photo on your server")
        forget.tap()
        let deadline = Date().addingTimeInterval(10)
        while !server.heldSizes.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(500)) }
        XCTAssertTrue(server.heldSizes.isEmpty, "the server still holds the photo")
        // The app says so, and the notice is put away as a person would before going on (left up, it stands over the
        // tool strip, which then can't be scrolled).
        let said = app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS 'no longer keeps this photo'")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 10), "no word that the server forgot the photo")
        app.alerts.buttons["OK"].firstMatch.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5), "the notice stays up")

        // History: a branch from the original, named for the masks.
        let history = app.buttons["group.history"]
        XCTAssertTrue(app.reachGroup(history), "History could not be scrolled into the strip")
        history.tap()
        let rows = app.buttons.matching(identifier: "version.row")
        let named = rows.matching(NSPredicate(format: "label CONTAINS \"Your server's masks\"")).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout: 10), "History has no step for your server's masks")
        shot("History, your server's masks")
        // The original opened: the iPhone's own masks, and the button back.
        let original = rows.matching(NSPredicate(format: "label BEGINSWITH 'Original'")).firstMatch
        XCTAssertTrue(original.exists, "History has no original: \(rows.allElementsBoundByIndex.map(\.label))")
        original.tap()
        XCTAssertTrue(app.reachGroup(group), "Masks could not be scrolled into the strip")
        group.tap()
        XCTAssertTrue(ask.waitForExistence(timeout: 90), "the original, on the iPhone's masks, doesn't offer your server's")
        XCTAssertFalse(uses.exists, "the original says it uses your server's masks")
        // And no depth: the server's went with its masks.
        XCTAssertTrue(app.reachGroup(effects), "Effects could not be scrolled into the strip")
        effects.tap()
        depthTab.tap()
        XCTAssertTrue(app.descendants(matching: .any)["depth.none"].waitForExistence(timeout: 15),
                      "the original, on the iPhone's masks, still has your server's depth")
        XCTAssertTrue(app.buttons["mask.server"].exists, "the Depth panel doesn't offer your server's masks")
    }

    @MainActor
    private func unpair(_ app: XCUIApplication) {
        let back = app.buttons["Back to Tonalité"].firstMatch
        if back.exists { back.tap() }
        _ = app.buttons["home.photos"].waitForExistence(timeout: 15)
        let settings = app.buttons["Settings"].firstMatch
        guard settings.waitForExistence(timeout: 10) else { return }
        settings.tap()
        let unpair = app.buttons["server.unpair"]
        if unpair.waitForExistence(timeout: 10) { unpair.tap() }
    }

    @MainActor
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
