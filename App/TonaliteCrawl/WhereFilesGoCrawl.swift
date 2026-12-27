// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where files go, before they are sent (the server's S-72; the owner, 2026-12-26: "Different servers will have different
// storage configurations, and the clients must respect them. I want this to be an information the phone app can obtain
// from the server once paired"): in Settings, beside Send in Takes and on a take's page by the take's own day, on a
// video's menu and in a timeline's export there; another folder once the server is set another way; and nothing from a
// server that doesn't say. Against the stand-in server, on a stand-in library.

import XCTest

final class WhereFilesGoCrawl: XCTestCase {
    private static let runs = ["run-20261220-101500-camera/take-01", "run-20261221-181000-camera/take-02"]

    @MainActor
    func testWhereFilesGo() async throws {
        guard let take = ProcessInfo.processInfo.environment["TONALITE_STAND_IN_TAKE"], !take.isEmpty else {
            throw XCTSkip("no stand-in take (dev/crawl makes one: TONALITE_STAND_IN_TAKE)")
        }
        let server = StandInServer()
        server.footageFolder = "Videos"
        let base = try server.start()
        defer { server.stop() }
        let s = try StandIn(self, "where-files-go", takes: Self.runs.map { (URL(fileURLWithPath: take), $0) })
        let app = s.app
        try await pair(s, with: base)

        // Settings: every kind the server takes, in its words.
        app.buttons["Settings"].firstMatch.tap()
        let takes = s.element("storage.takes")
        XCTAssertTrue(takes.waitForExistence(timeout: 15), "Settings doesn't say where files go")
        XCTAssertTrue(s.reach(s.element("storage.imports")), "not every kind is listed")
        XCTAssertTrue(takes.label.hasPrefix("The phone's takes") && takes.label.contains("Videos › 2026/"), "not the server's words: \(takes.label)")
        XCTAssertTrue(s.element("storage.imports").label.contains("Your Immich library, filed by Immich's storage template"))
        XCTAssertTrue(s.element("storage.photos").exists && s.element("storage.clips").exists, "not every kind is listed")
        s.keep(self, "Settings, where files go")
        // A server that doesn't say (one older than that): nothing; and again once it does.
        let again = app.buttons["Check again"].firstMatch
        server.footageFolder = nil
        XCTAssertTrue(s.reach(again))
        again.tap()
        XCTAssertTrue(takes.waitForNonExistence(timeout: 10), "a server that doesn't say is said to file somewhere")
        XCTAssertTrue(s.element("server.build").waitForExistence(timeout: 10), "the server isn't there any more")
        server.footageFolder = "Videos"
        again.tap()
        XCTAssertTrue(takes.waitForExistence(timeout: 10), "a server that says it now isn't heard")
        app.navigationBars.buttons.firstMatch.tap()

        // A video's menu: its folder, before it is sent.
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        let video = s.element("videos.clip.0")
        XCTAssertTrue(s.reach(video), "no video brought in")
        video.press(forDuration: 1)
        let send = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Send it to your server'")).firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "the video's menu offers no send")
        s.keep(self, "A video's menu")
        XCTAssertTrue(send.label.contains("Where it goes: Your Immich library"), "the menu doesn't say where: \(send.label)")
        s.dismissMenu(send)

        // Takes: beside Send all, for the newest take's own day.
        XCTAssertTrue(s.reach(s.element("home.takes")))
        s.element("home.takes").tap()
        XCTAssertTrue(s.element("takes.send").waitForExistence(timeout: 20), "Takes offers no send")
        XCTAssertTrue(takes.waitForExistence(timeout: 10), "Takes doesn't say where they go")
        s.keep(self, "Takes")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'take.'")).firstMatch
        XCTAssertTrue(s.reach(row), "no take listed")
        row.tap()
        XCTAssertTrue(s.reach(s.element("take.send")) && takes.waitForExistence(timeout: 10), "the take's page doesn't say where it goes")
        s.keep(self, "A take")
        let asked = Set(server.footageAsked)
        XCTAssertTrue(asked.contains("today") && asked.count >= 2, "not asked for the take's own day: \(asked)")
        let day = try XCTUnwrap(asked.first { $0 != "today" && takes.label.contains($0) }, "the example isn't for the take's day: \(takes.label)")

        // Set another way there: what is shown follows, as the page is opened again.
        server.footageFolder = "Films"
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(s.reach(row))
        row.tap()
        XCTAssertTrue(s.reach(s.element("take.send")))
        let follows = Date().addingTimeInterval(10)
        while !takes.label.contains("Films › 2026/\(day)/"), Date() < follows { s.pause(0.5) }
        XCTAssertTrue(takes.label.contains("Films › 2026/\(day)/"), "the server's new folder isn't shown: \(takes.label)")

        // A timeline exported there, with a video it hasn't got.
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(s.reach(s.element("videos.timeline.0")), "no timeline")
        s.element("videos.timeline.0").tap()
        XCTAssertTrue(s.element("video.export").waitForExistence(timeout: 20))
        app.buttons["video.export"].firstMatch.tap()
        XCTAssertTrue(s.tap("video.export.server"), "no export on your server")
        XCTAssertTrue(s.element("serverExport.sendVideo").waitForExistence(timeout: 30), "the sheet offers no video to send")
        XCTAssertTrue(s.reach(s.element("storage.imports")), "the sheet doesn't say where a video goes")
        s.keep(self, "Export on your server")
        app.buttons["Cancel"].firstMatch.tap()
    }

    @MainActor
    private func pair(_ s: StandIn, with base: URL) async throws {
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        XCTAssertTrue(s.element("home.photos").waitForExistence(timeout: 40), "Home didn't come")
        s.app.open(link.url!)
        let confirm = s.app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link doesn't offer to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "pairing didn't end")
    }
}
