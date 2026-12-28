// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Before anything goes to your server: what, how much, and where the server files each kind of it (the server's S-72; the
// owner, 2026-12-28: shown "only when transferring files to the server to keep the page light […] before the confirmation
// step"): on the one sheet every send opens, from Takes, a take's page, a video's menu and a timeline's export there, by the
// day of what goes; another folder once the server is set another way; no place from a server that doesn't say; nothing sent
// by Cancel, and none of it in Settings. Against the stand-in server, on a stand-in library.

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

        // Settings: the server, and none of its folders.
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(s.reach(s.element("server.build")), "the server isn't in Settings")
        s.pause(1.5)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Videos ›'")).firstMatch.exists, "Settings still lists where files go")
        s.keep(self, "Settings, your server")
        app.navigationBars.buttons.firstMatch.tap()

        // A video's menu: the sheet, where it would go, and nothing sent by Cancel.
        let takes = s.element("storage.takes"), imports = s.element("storage.imports"), start = app.buttons["send.start"], cancel = app.buttons["send.cancel"]
        func cancelled(_ what: String) {
            cancel.tap()
            XCTAssertTrue(start.waitForNonExistence(timeout: 5), "Cancel left the sheet up: \(what)")
        }
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        let video = s.element("videos.clip.0")
        XCTAssertTrue(s.reach(video), "no video brought in")
        video.press(forDuration: 1)
        let send = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Send it to your server'")).firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "the video's menu offers no send")
        send.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10), "a video goes without asking")
        XCTAssertTrue(imports.waitForExistence(timeout: 10) && imports.label.contains("Your Immich library, filed by Immich's storage template"), "not where a video goes")
        XCTAssertFalse(takes.exists, "a video's sheet says where takes go")
        s.keep(self, "Before a video goes")
        cancelled("a video")

        // Takes: all of them, by the newest's day.
        XCTAssertTrue(s.reach(s.element("home.takes")))
        s.element("home.takes").tap()
        XCTAssertTrue(s.element("takes.send").waitForExistence(timeout: 20), "Takes offers no send")
        s.pause(1)
        XCTAssertFalse(takes.exists, "Takes lists where they go before any is sent")
        s.element("takes.send").tap()
        XCTAssertTrue(takes.waitForExistence(timeout: 10), "nothing says where takes go")
        XCTAssertTrue(takes.label.hasPrefix("The phone's takes") && takes.label.contains("Videos › 2026/"), "not the server's words: \(takes.label)")
        XCTAssertTrue(s.element("send.what").label.contains("2 takes"), "what goes: \(s.element("send.what").label)")
        s.keep(self, "Before the takes go")
        let day = try XCTUnwrap(Set(server.footageAsked).first { takes.label.contains($0) }, "the example isn't for a take's day: \(takes.label), \(server.footageAsked)")
        cancelled("takes")

        // Set another way there: read again as it is asked again, on the take's own page.
        server.footageFolder = "Films"
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'take.'")).firstMatch
        XCTAssertTrue(s.reach(row), "no take listed")
        row.tap()
        XCTAssertTrue(s.reach(s.element("take.send")), "the take's page offers no send")
        s.element("take.send").tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        let follows = Date().addingTimeInterval(10)
        while !takes.exists || !takes.label.contains("Films › 2026/\(day)/"), Date() < follows { s.pause(0.5) }
        XCTAssertTrue(takes.exists && takes.label.contains("Films › 2026/\(day)/"), "the server's new folder isn't shown")
        cancelled("a take")

        // A timeline exported there, with a video it hasn't got.
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(s.reach(s.element("videos.timeline.0")), "no timeline")
        s.element("videos.timeline.0").tap()
        XCTAssertTrue(s.element("video.export").waitForExistence(timeout: 20))
        app.buttons["video.export"].firstMatch.tap()
        XCTAssertTrue(s.tap("video.export.server"), "no export on your server")
        let one = s.element("serverExport.sendVideo")
        XCTAssertTrue(one.waitForExistence(timeout: 30), "the sheet offers no video to send")
        XCTAssertFalse(imports.exists, "the export lists where videos go before one is sent")
        one.tap()
        XCTAssertTrue(imports.waitForExistence(timeout: 10), "nothing says where the video goes")
        s.keep(self, "Before a timeline's video goes")
        cancelled("a timeline's video")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertFalse(server.requests.contains { $0.hasPrefix("POST") && $0.contains("/footage/") }, "something was sent by Cancel: \(server.requests.filter { $0.hasPrefix("POST") })")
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
