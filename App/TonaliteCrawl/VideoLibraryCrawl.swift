// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home → Videos as Photos is laid out (the owner, 2026-12-26: "The video library should take inspiration from the photo
// library, its confusing to look for movies in takes instead of recents"; VideoTiles.swift): the takes just recorded are
// in Recent and in the Library, with a picture, beside the films and the videos brought in; Develop on a take's own tile,
// one waiting for the other; the film then in the take's place; the bin; Remove from Recent. On a stand-in library
// (StandIn.swift) holding two copies of the stand-in take, not developed.

import XCTest

final class VideoLibraryCrawl: XCTestCase {
    private static let runs = ["run-20261220-101500-camera/take-01", "run-20261221-181000-camera/take-02"]

    @MainActor
    private func open(_ name: String, longer: Int = 1) throws -> StandIn {
        guard let take = ProcessInfo.processInfo.environment["TONALITE_STAND_IN_TAKE"], !take.isEmpty else {
            throw XCTSkip("no stand-in take (dev/crawl makes one: TONALITE_STAND_IN_TAKE)")
        }
        let s = try StandIn(self, name, takes: Self.runs.map { (URL(fileURLWithPath: take), $0) }, longer: longer)
        // The step that is left, on Home.
        XCTAssertTrue(s.element("home.videos").waitForExistence(timeout: 40))
        s.pause(2)
        XCTAssertTrue(s.element("home.videos").label.contains("2 takes to develop"), "Home doesn't say two takes are to develop: \(s.element("home.videos").label)")
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        return s
    }

    /// The Library's tiles whose names begin with `prefix`, near the screen (the grid is lazy).
    @MainActor
    private func tiles(_ s: StandIn, _ prefix: String) -> XCUIElementQuery {
        s.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    /// How much an element's picture varies: the grey of its pixels, their spread in 0…255. A tile with no picture is flat.
    @MainActor
    private func spread(_ e: XCUIElement) -> Double {
        guard let image = e.screenshot().image.cgImage else { return 0 }
        let (w, h) = (40, 24)
        var grey = [UInt8](repeating: 0, count: w * h)
        guard let context = CGContext(data: &grey, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        // The picture alone, over the words: the tile's upper half.
        let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: image.height / 2)) ?? image
        context.draw(top, in: CGRect(x: 0, y: 0, width: w, height: h))
        let mean = grey.reduce(0.0) { $0 + Double($1) } / Double(grey.count)
        return (grey.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / Double(grey.count)).squareRoot()
    }

    @MainActor
    func testTakesAreInTheLibraryAndDevelopedThere() throws {
        let s = try open("video-library", longer: 12)
        let app = s.app
        // Recent first: the takes, the videos and the timeline together.
        // The stand-in timeline is saved again as the library opens (its picture is given its key), so it is as recent.
        let first = s.element("videos.recent.0")
        XCTAssertTrue(first.waitForExistence(timeout: 20), "Recent is empty")
        s.pause(2)
        let recent = app.buttons.matching(NSPredicate(format: "identifier IN {'videos.recent.0', 'videos.recent.1'} AND value BEGINSWITH 'To develop'")).firstMatch
        XCTAssertTrue(recent.exists, "a take just recorded isn't at the start of Recent: \(first.label), \(first.value ?? "")")
        let take = s.element("videos.take.0")
        XCTAssertTrue(take.waitForExistence(timeout: 10), "a take not developed isn't in the Library")
        // Its picture, made from the mosaic.
        let deadline = Date().addingTimeInterval(60)
        while spread(recent) < 25, Date() < deadline { s.pause(1) }
        XCTAssertGreaterThan(spread(recent), 25, "a take not developed has no picture in Recent")
        s.keep(self, "Videos, two takes to develop")

        // Develop on the tiles: the second waits for the first.
        XCTAssertTrue(s.reach(s.element("videos.take.1")), "the second take isn't in the Library")
        s.keep(self, "The Library")
        let develop = tiles(s, "videos.develop")
        XCTAssertEqual(develop.count, 2, "Develop isn't on each take's tile")
        develop.element(boundBy: 0).tap()
        // What the film is made as, where it is asked (the owner, 2026-12-26: "It should be easier to change the settings for
        // developing a take"): the two steps, the size changed, and it is so the next time.
        XCTAssertTrue(s.element("develop.start").waitForExistence(timeout: 10), "Develop asks nothing")
        s.pause(1)
        s.keep(self, "Develop")
        let half = app.buttons["develop.size.half"].firstMatch
        XCTAssertTrue(half.exists && app.buttons["develop.format"].firstMatch.exists, "no size or no format to choose")
        s.element("develop.start").tap()
        XCTAssertTrue(s.element("videos.develop.pause").waitForExistence(timeout: 10), "the take isn't being developed on its tile")
        develop.matching(identifier: "videos.develop").firstMatch.tap()
        XCTAssertTrue(half.waitForExistence(timeout: 10))
        half.tap()
        XCTAssertTrue(half.isSelected, "the size chosen isn't lit")
        s.element("develop.start").tap()
        XCTAssertTrue(app.staticTexts["Waiting"].firstMatch.waitForExistence(timeout: 5), "the second take doesn't wait its turn")
        s.keep(self, "One developed, one waiting")
        // Paused, neither goes on, and each can be developed again: the first from where it was.
        s.element("videos.develop.pause").tap()
        XCTAssertTrue(s.element("videos.develop.pause").waitForNonExistence(timeout: 20), "Pause didn't stop the develop")
        s.pause(2)
        XCTAssertEqual(develop.matching(identifier: "videos.develop").count, 2, "Develop isn't back on both tiles after a pause")
        s.keep(self, "Paused")
        develop.matching(identifier: "videos.develop").element(boundBy: 0).tap()
        XCTAssertTrue(half.waitForExistence(timeout: 10) && half.isSelected, "the size chosen isn't kept")
        XCTAssertTrue(s.tap("develop.start"))
        XCTAssertTrue(s.element("videos.develop.pause").waitForExistence(timeout: 10), "the take doesn't go on after a pause")
        develop.matching(identifier: "videos.develop").firstMatch.tap()
        XCTAssertTrue(s.tap("develop.start"))
        let end = Date().addingTimeInterval(300)
        while tiles(s, "videos.take.").count > 0, Date() < end { s.pause(2) }
        XCTAssertEqual(tiles(s, "videos.take.").count, 0, "the takes weren't both developed in five minutes")

        // The films stand where the takes were, and open their own page.
        let film = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'videos.clip.' AND label CONTAINS 'take 2'")).firstMatch
        XCTAssertTrue(film.waitForExistence(timeout: 20), "the film isn't in the take's place")
        s.keep(self, "Both developed")
        film.tap()
        XCTAssertTrue(s.element("clip.viewer").waitForExistence(timeout: 20), "the film's page didn't open")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(s.element("videos.newTimeline").waitForExistence(timeout: 10), "no way back to Videos")
        for _ in 0..<3 { app.swipeDown() }
        XCTAssertTrue(first.waitForExistence(timeout: 5) && first.label.contains("take 2"), "the film just opened isn't first in Recent: \(first.label)")
        XCTAssertTrue((first.value as? String)?.hasPrefix("Film") == true, "the film isn't called one: \(first.value ?? "")")

        // Taken off Recent, it stays in the Library.
        let label = first.label
        first.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Remove from Recent"].firstMatch.waitForExistence(timeout: 5), "no Remove from Recent")
        app.buttons["Remove from Recent"].firstMatch.tap()
        s.pause(1)
        XCTAssertNotEqual(first.label, label, "it is still first in Recent")
        XCTAssertTrue(s.reach(film), "taken off Recent, the film left the Library")
    }

    @MainActor
    func testATakeOpenedAndDeleted() throws {
        let s = try open("video-library-delete")
        let app = s.app
        let take = s.element("videos.take.0")
        XCTAssertTrue(s.reach(take), "a take not developed isn't in the Library")
        // The latest is the first.
        XCTAssertTrue(take.label.contains("take 2"), "the latest take isn't first: \(take.label)")
        take.tap()
        XCTAssertTrue(s.element("take.develop").waitForExistence(timeout: 10), "the take's page didn't open")
        // Deleted on its page: back at the library, one fewer.
        XCTAssertTrue(s.reach(s.element("take.delete")), "no Delete on the take's page")
        s.element("take.delete").tap()
        let confirm = app.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "nothing asks before a take is deleted")
        confirm.tap()
        XCTAssertTrue(s.element("videos.newTimeline").waitForExistence(timeout: 10), "deleting the take didn't return to Videos")
        s.pause(1)
        XCTAssertEqual(tiles(s, "videos.take.").count, 1, "the takes after one was deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.library.appendingPathComponent("Takes/" + Self.runs[1]).path), "its files stayed")

        // And by the bin on a tile, after a question.
        XCTAssertTrue(s.reach(take), "the other take isn't there")
        let bin = app.buttons.matching(NSPredicate(format: "identifier == 'videos.delete'")).allElementsBoundByIndex
            .first { abs($0.frame.maxX - take.frame.maxX) < 20 && abs($0.frame.maxY - take.frame.maxY) < 20 }
        guard let bin else { return XCTFail("no bin on the take's tile") }
        bin.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "nothing asks before a take is deleted")
        s.keep(self, "Delete this take?")
        confirm.tap()
        s.pause(1.5)
        XCTAssertEqual(tiles(s, "videos.take.").count, 0, "the take is still there")
        // The other videos are.
        XCTAssertTrue(s.element("videos.clip.0").exists, "the videos went with it")
        // Every take at once is a page of its own.
        XCTAssertTrue(s.tap("home.takes") && app.navigationBars["Takes"].waitForExistence(timeout: 10), "Develop or send all didn't open Takes")
    }
}
