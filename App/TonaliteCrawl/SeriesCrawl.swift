// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's HDR and Burst alone (docs/PHOTO-MODE.md, "Brackets and bursts"): the walk's steps for them
// (Crawl.swift's `series`), for checking them after a change without the quarter of an hour the walk takes:
//   TONALITE_CRAWL_ONLY=SeriesCrawl dev/crawl
// The simulator has no camera: the shutter takes the made-up chart's bracket, then its burst (Still's TestChart),
// each merged as the camera's would be, and each merge is opened in the editor; then a series beside a long
// exposure, where the one chosen last puts the other out.

import XCTest

final class SeriesCrawl: XCTestCase {
    @MainActor
    func testBracketAndBurst() throws {
        continueAfterFailure = true
        let crawler = Crawler()
        crawler.start()
        crawler.series()
        for audit in crawler.audits where !audit.issues.isEmpty {
            print("accessibility at \(audit.at):\n" + audit.issues.map { "  - " + $0 }.joined(separator: "\n"))
        }
        XCTAssertTrue(crawler.problems.isEmpty, crawler.problems.map { "\($0.kind) at \($0.at): \($0.detail)" }.joined(separator: "\n"))
    }
}
