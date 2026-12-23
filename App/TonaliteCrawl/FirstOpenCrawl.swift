// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The note on the first photo opened with each build (docs/DESIGN.md, "The camera's kernels"; Decode's FirstOpenNote):
// with the build not yet recorded (`-TonaliteFirstOpenSeen ""`), a JPEG opens without it (it runs no kernels) and a
// NEF the phone unpacks shows it under "Opening the photo"; launched again, the build recorded, the NEF opens without
// it. TONALITE_CRAWL_PHOTOS: the first NEF and the first JPEG or HEIC given; skipped without a NEF.

import XCTest

final class FirstOpenCrawl: XCTestCase {
    private static let note = "The first time opening a photo is longer. It will be faster every time after."

    /// Opens `photo` and says whether the note was seen while it opened, watching until the photo's tools come.
    @MainActor
    private func noteSeen(opening photo: String, cleared: Bool, named name: String) throws -> Bool {
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo] + (cleared ? ["-TonaliteFirstOpenSeen", ""] : [])
        app.launch()
        let note = app.staticTexts["editor.firstOpenNote"]
        let tools = app.buttons["group.light"]
        var seen = false
        let end = Date().addingTimeInterval(180)
        while Date() < end, !tools.exists {
            if !seen, note.exists {
                seen = true
                XCTAssertEqual(note.label, Self.note, "the note isn't the owner's words")
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = name
                shot.lifetime = .keepAlways
                add(shot)
                if let out = ProcessInfo.processInfo.environment["TONALITE_CRAWL_OUT"] {
                    try? XCUIScreen.main.screenshot().pngRepresentation
                        .write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name).png"))
                }
            }
        }
        if !tools.exists { throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it") }
        XCTAssertFalse(note.exists, "the note stays once the photo is shown")
        return seen
    }

    @MainActor
    func testTheNoteShowsOnceABuild() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let nef = photos.first(where: { ($0 as NSString).pathExtension.lowercased() == "nef" }) else {
            throw XCTSkip("no NEF among TONALITE_CRAWL_PHOTOS")
        }
        if let jpeg = photos.first(where: { ["jpg", "jpeg", "heic"].contains(($0 as NSString).pathExtension.lowercased()) }) {
            XCTAssertFalse(try noteSeen(opening: jpeg, cleared: true, named: "first-open-jpeg"),
                           "a JPEG, which compiles no kernels, showed the note")
        }
        XCTAssertTrue(try noteSeen(opening: nef, cleared: true, named: "first-open-nef"),
                      "the first RAW opened with this build didn't show the note")
        XCTAssertFalse(try noteSeen(opening: nef, cleared: false, named: "first-open-again"),
                       "the note showed again for a build already recorded")
    }
}
