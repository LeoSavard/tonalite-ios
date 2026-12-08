// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The glossary's first entry, opened while WebKit starts: no white before its page (the owner's report, 2026-12-08:
// a short bright flash on the first entry). The screen is looked at again and again until the page has drawn.

import XCTest

final class GlossaryPage: XCTestCase {
    @MainActor
    func testFirstEntryHasNoFlash() throws {
        let app = XCUIApplication()
        app.launch()
        let glossary = app.buttons["Glossary"]
        XCTAssertTrue(glossary.waitForExistence(timeout: 30), "\(app.debugDescription)")
        glossary.tap()
        let row = app.buttons["glossary.0"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "\(app.debugDescription)")
        row.tap()

        let text = app.webViews.firstMatch.staticTexts.firstMatch
        var brightest: (share: Double, shot: XCUIScreenshot)?
        var frames = 0
        // The first page takes 6.6 s on this Mac's simulator (2026-12-08); a second more once it is there.
        var drawnAt: Date?
        let end = Date().addingTimeInterval(25)
        while Date() < end {
            let shot = XCUIScreen.main.screenshot()
            frames += 1
            let share = Self.whiteShare(shot.image)
            if share > (brightest?.share ?? -1) { brightest = (share, shot) }
            if drawnAt == nil, text.exists { drawnAt = Date() }
            if let drawnAt, Date().timeIntervalSince(drawnAt) > 1 { break }
        }
        XCTAssertNotNil(drawnAt, "the entry's page never drew\n\(app.debugDescription)")
        let drawn = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        drawn.name = "the page, drawn"
        drawn.lifetime = .keepAlways
        add(drawn)
        if let brightest {
            let attachment = XCTAttachment(screenshot: brightest.shot)
            attachment.name = String(format: "brightest of %d frames: %.0f%% white", frames, brightest.share * 100)
            attachment.lifetime = .keepAlways
            add(attachment)
            // The page is grey with light text: a few percent of near-white pixels are its letters.
            XCTAssertLessThan(brightest.share, 0.2, "white showed before the page: \(attachment.name ?? "")")
        }
    }

    /// The share of the screen below the navigation bar that is near white.
    private static func whiteShare(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 0 }
        let w = 60, h = 130
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let context = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Rows are top first in memory: skip the top sixth (status and navigation bars).
        var white = 0, counted = 0
        for y in (h / 6)..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                counted += 1
                if pixels[i] > 230 && pixels[i + 1] > 230 && pixels[i + 2] > 230 { white += 1 }
            }
        }
        return Double(white) / Double(max(counted, 1))
    }
}
