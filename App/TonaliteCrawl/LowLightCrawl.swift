// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's Low light alone (docs/PHOTO-MODE.md, "Low light"; Crawl.swift's `lowLight`):
//   TONALITE_CRAWL_ONLY=LowLightCrawl dev/crawl
// The simulator has no camera: the shutter takes the made-up chart's four frames, half a second apart (Still's
// TestChart), as the plan asks of a phone on a rest; the screen says to hold still meanwhile and the shutter button
// ends it early. The merge is the camera's own, and is opened in the editor.

import XCTest

final class LowLightCrawl: XCTestCase {
    @MainActor
    func testLowLight() throws {
        continueAfterFailure = true
        let crawler = Crawler()
        crawler.start()
        crawler.lowLight()
        for audit in crawler.audits where !audit.issues.isEmpty {
            print("accessibility at \(audit.at):\n" + audit.issues.map { "  - " + $0 }.joined(separator: "\n"))
        }
        XCTAssertTrue(crawler.problems.isEmpty, crawler.problems.map { "\($0.kind) at \($0.at): \($0.detail)" }.joined(separator: "\n"))
    }
}
