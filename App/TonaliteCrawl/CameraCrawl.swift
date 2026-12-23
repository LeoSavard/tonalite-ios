// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The walk's camera alone (Crawl.swift's `camera`): the stand-in camera records a copy of dev/crawl's take, with its
// sound, Takes develops it, and the clip is put in a timeline, played and the timeline deleted. For checking the
// camera after a change without the hours the walk takes, and for the tests that want a clip of the camera's, its
// sound included, before them (LevelCrawl's meter), without the walk:
//   TONALITE_CRAWL_ONLY="CameraCrawl LevelCrawl/testAPiecesLevelAndTheMeter" dev/crawl
// (CameraCrawl runs first: xcodebuild runs the classes by name.)

import XCTest

final class CameraCrawl: XCTestCase {
    @MainActor
    func testATakeRecordedAndDeveloped() throws {
        guard !(ProcessInfo.processInfo.environment["TONALITE_STAND_IN_TAKE"] ?? "").isEmpty else {
            throw XCTSkip("no stand-in take (dev/crawl makes one: TONALITE_STAND_IN_TAKE)")
        }
        continueAfterFailure = true
        let crawler = Crawler()
        crawler.start()
        crawler.camera()
        for audit in crawler.audits where !audit.issues.isEmpty {
            print("accessibility at \(audit.at):\n" + audit.issues.map { "  - " + $0 }.joined(separator: "\n"))
        }
        XCTAssertTrue(crawler.problems.isEmpty, crawler.problems.map { "\($0.kind) at \($0.at): \($0.detail)" }.joined(separator: "\n"))
    }
}
