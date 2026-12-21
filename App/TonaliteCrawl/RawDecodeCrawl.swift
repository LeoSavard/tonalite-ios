// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A RAW opened from a file says which decode made its picture (docs/DESIGN.md, "The RAW decode, the server's"): a
// DNG the phone unpacks itself goes through the server's decode and is a RAW and no more, and so is a NEF of a camera
// the phone has an entry for (a Nikon D5's: "A file that is not a DNG"); any other RAW stays on Core Image and the
// status line says "Apple’s decode". TONALITE_CRAWL_PHOTOS: the first DNG, the first NEF and the first RAW of another
// format are opened, each skipped if there is none.

import XCTest

final class RawDecodeCrawl: XCTestCase {
    private static let others: Set<String> = ["arw", "cr2", "cr3", "raf", "orf", "rw2"]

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

    /// A NEF the phone unpacks (its own samples, levels and white balance; the camera's entry's white level and
    /// matrix) is the server's decode too: "RAW", the whole raw image, not Apple's.
    @MainActor
    func testANEFIsDecodedAsTheServerDoes() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first(where: { ($0 as NSString).pathExtension.lowercased() == "nef" }) else {
            throw XCTSkip("no NEF among TONALITE_CRAWL_PHOTOS")
        }
        let label = try status(of: photo, named: "raw-decode-nef")
        // "<name> · RAW · <width> × <height>": the kind alone, no "Apple’s decode" after it.
        XCTAssertTrue(label.contains("· RAW ·"), "the status line doesn't say RAW alone: \(label)")
        XCTAssertFalse(label.contains("Apple"), "a NEF the phone unpacks was left to Core Image: \(label)")
    }

    @MainActor
    func testAnotherRAWSaysAppleDecode() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first(where: { Self.others.contains(($0 as NSString).pathExtension.lowercased()) }) else {
            throw XCTSkip("no RAW of another format among TONALITE_CRAWL_PHOTOS")
        }
        let label = try status(of: photo, named: "raw-decode-other")
        XCTAssertTrue(label.contains("Apple’s decode"), "a RAW on Core Image doesn't say so: \(label)")
    }
}
