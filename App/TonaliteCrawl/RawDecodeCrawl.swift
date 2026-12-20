// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A RAW opened from a file says which decode made its picture (docs/DESIGN.md, "The RAW decode, the server's"): a
// DNG the phone unpacks itself goes through the server's decode and is a RAW and no more; any other RAW stays on Core
// Image and the status line says "Apple’s decode". TONALITE_CRAWL_PHOTOS: the first DNG and the first RAW of
// another maker are opened, each skipped if there is none.

import XCTest

final class RawDecodeCrawl: XCTestCase {
    private static let others: Set<String> = ["arw", "cr2", "cr3", "nef", "raf", "orf", "rw2"]

    @MainActor
    private func status(of photo: String, named name: String) throws -> String {
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'RAW'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20), "the status line names no RAW")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        if let out = ProcessInfo.processInfo.environment["TONALITE_CRAWL_OUT"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name).png"))
        }
        return line.label
    }

    @MainActor
    func testADNGIsDecodedAsTheServerDoes() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first(where: { ($0 as NSString).pathExtension.lowercased() == "dng" }) else {
            throw XCTSkip("no DNG among TONALITE_CRAWL_PHOTOS")
        }
        let label = try status(of: photo, named: "raw-decode-dng")
        XCTAssertFalse(label.contains("Apple"), "a DNG the phone unpacks was left to Core Image: \(label)")
    }

    @MainActor
    func testAnotherRAWSaysAppleDecode() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first(where: { Self.others.contains(($0 as NSString).pathExtension.lowercased()) }) else {
            throw XCTSkip("no RAW of another maker among TONALITE_CRAWL_PHOTOS")
        }
        let label = try status(of: photo, named: "raw-decode-other")
        XCTAssertTrue(label.contains("Apple’s decode"), "a RAW on Core Image doesn't say so: \(label)")
    }
}
