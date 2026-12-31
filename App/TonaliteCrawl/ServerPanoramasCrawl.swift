// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Panoramas on your server (ServerPanoramas.swift; docs/PANORAMA.md, "The same merge on the server"), against the
// stand-in server (StandInServer.swift, `panoramas`), the app on a library of its own (StandIn.swift) and paired by
// the link the editor's QR code holds. A package in this phone's Shots is listed, sent whole in pieces with its
// record last, merged there as it arrives and opened from the page; and of a package the server already holds,
// each way is asked for: the server's own merge given up and asked for again, the one it hasn't the memory for
// failing in the server's words, the larger made and opened. Nothing is a real photo: the package is the record
// the phone's own tests keep (`contract/phone/panorama.json`) with a made-up file for each file it names. And one
// taken in the camera (the simulator's made-up world) is merged on this phone from the page and sent finished; and of
// one this phone drew smaller than its frames allow, the frames go after.
//
//   TONALITE_CRAWL_ONLY=ServerPanoramasCrawl dev/crawl

import XCTest

final class ServerPanoramasCrawl: XCTestCase {
    /// Why a test ended early: what it needed and didn't get. What follows would only fail for the same reason.
    private struct Stopped: Error, CustomStringConvertible {
        let description: String
    }

    @MainActor
    private func need(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) throws {
        if !condition() { throw Stopped(description: message()) }
    }

    /// A photo taken here goes to the server from its tile in the library: what, how much and where first, then sent, and
    /// said to be there, also once the app has started again.
    @MainActor
    func testAPhotoOfTheLibraryIsSentToTheServer() async throws {
        let server = StandInServer()
        server.panoramas = true
        server.footageFolder = "Videos"
        let base = try server.start()
        defer { server.stop() }
        let s = try StandIn(self, "photo-send", timeline: false)
        try await pair(s, with: base)
        defer { unpair(s) }
        try need(s.tap("home.photos", within: 40), "no Photos on Home")
        try need(s.tap("photos.camera", within: 20), "Photos has no camera")
        let mode = s.app.buttons["photo.series"]
        try need(mode.waitForExistence(timeout: 20), "the photo camera didn't come")
        if mode.label != "Mode Single" { mode.tap(); s.app.buttons["photo.single"].tap() }
        s.app.buttons["camera.shutter"].tap()
        try need(s.app.buttons["photo.last"].waitForExistence(timeout: 30), "no photo came")
        s.app.buttons["camera.close"].tap()
        let send = s.app.buttons.matching(identifier: "library.send").firstMatch
        try need(send.waitForExistence(timeout: 20), "the library offers no Send for a photo, with a server paired")
        for _ in 0..<6 where !send.isHittable { s.app.swipeUp(velocity: .slow) }
        s.keep(self, "Library: a photo to send")
        send.tap()
        let goes = s.element("storage.photos")
        XCTAssertTrue(goes.waitForExistence(timeout: 10) && goes.label.contains("Editing"), "nothing says where a photo goes")
        s.keep(self, "Library: before a photo goes")
        try press(s, "send.start")
        let there = s.app.staticTexts["On your server"].firstMatch
        try need(there.waitForExistence(timeout: 30), "the photo isn't said to be on the server: \(failure(s)) \(server.requests(from: 0).filter { $0.contains("/push/") })")
        s.keep(self, "Library: a photo on the server")
        let sent = server.photosSent
        XCTAssertEqual(sent.count, 1, "\(sent)")
        XCTAssertTrue(sent.first.map { $0.key.hasPrefix("Shots/shot-") && $0.key.hasSuffix(".dng") && $0.value > 1000 } == true, "\(sent)")
        XCTAssertFalse(send.exists, "a photo on the server is still offered to be sent")
    }

    /// A package sent to a server that takes no merge of the phone's: listed under On this phone with its frames
    /// counted, sent whole (each file as it is, the long frame in three pieces, the record last), then listed as the
    /// server has it, its first merge under way and then filed, and that merge opened in the editor.
    @MainActor
    func testAPanoramaIsSentMergedThereAndOpened() async throws {
        let server = StandInServer()
        server.panoramas = true
        server.finishedPanoramas = false
        server.footageFolder = "Videos"
        // Long enough to see the merge under way before it is filed.
        server.mergeSeconds = 10
        let base = try server.start()
        defer { server.stop() }
        let s = try StandIn(self, "panoramas-send", timeline: false)
        let id = "pano-20261220-101010"
        let sizes = try Self.package(id, in: s.library)
        try await pair(s, with: base)
        defer { unpair(s) }
        try openPanoramas(s)

        let send = s.element("panorama.\(id).send")
        try need(send.waitForExistence(timeout: 20), "the panorama in this phone's Shots isn't listed under On this phone")
        XCTAssertTrue(s.app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '2 frames'")).firstMatch.exists,
                      "the panorama's two frames aren't counted")
        XCTAssertTrue(s.element("panorama.\(id).merge").exists, "a panorama not merged here isn't offered to be")
        s.keep(self, "Panoramas: one on this phone")
        send.tap()
        // Asked first, with where it would go, by the day in its name (the server's S-72).
        let goes = s.element("storage.photos")
        XCTAssertTrue(goes.waitForExistence(timeout: 10) && goes.label.contains("Editing › 2026/2026-12-20/"), "nothing says where a panorama goes")
        s.keep(self, "Panoramas: before it goes")
        try press(s, "send.start")

        // Whole there, its first merge begins: said, with a way to stop it.
        let stop = s.element("panorama.\(id).phone.stop")
        let open = s.element("panorama.\(id).phone.open")
        try need(waitFor(30) { stop.exists || open.exists },
                 "the panorama sent isn't listed as the server has it: \(failure(s)) \(server.requests(from: 0).filter { $0.contains("/push/") || $0.contains("/panoramas") })")
        XCTAssertTrue(stop.exists, "the first merge was filed before it was seen under way")
        s.keep(self, "Panoramas: sent, its first merge under way")
        XCTAssertFalse(send.exists, "a panorama whole on the server is still offered to be sent")
        XCTAssertTrue(s.element("panorama.\(id).merge").exists, "it can no longer be merged on this phone")

        // What arrived is what the phone holds, the record last, the long frame in pieces.
        XCTAssertEqual(server.panoramaFiles(id), sizes, "the server's files aren't the phone's")
        XCTAssertEqual(server.panoramaArrivals.last, StandInServer.recordName, "the record didn't go last: \(server.panoramaArrivals)")
        XCTAssertEqual(server.panoramaPieces[Self.longFrame], 3, "the long frame's pieces: \(server.panoramaPieces)")
        let asked = server.requests(from: 0).filter { $0.contains("/push/") }
        XCTAssertEqual(asked.first, "POST /api/device/push/plan", "the plan wasn't asked first")

        // Filed: it opens from here, cropped to where its file says it is whole.
        try need(open.waitForExistence(timeout: 60), "the first merge was never filed: \(server.panoramaState(id, "phone") ?? "not asked")")
        s.keep(self, "Panoramas: the first merge filed")
        open.tap()
        try need(s.app.buttons["group.light"].waitForExistence(timeout: 60), "the merge didn't open in the editor")
        let key = StandInServer.keyOf("merged_\(id).dng")
        XCTAssertTrue(server.requests(from: 0).contains("GET /api/device/library/assets/\(key)/meta"),
                      "the photo opened isn't the merge the server filed")
        s.pause(3)
        s.keep(self, "The first merge, opened from Panoramas")
        s.app.buttons["Back to Tonalité"].firstMatch.tap()
    }

    /// A panorama merged on this phone from the page, then sent finished: two frames of the simulator's made-up world
    /// taken in the camera, whose screen offers the phone's own merge alone (the owner, 2026-12-24: "the option does
    /// not need to show on the camera screen"); on the page it can be merged here, or merged and sent; merged here, its
    /// picture, what the merge decided and its record go, and no frame; the server files the picture as it is, and
    /// the frames aren't offered, the phone having drawn it at their size.
    @MainActor
    func testAPanoramaMergedHereFromThePageIsSentFinished() async throws {
        let server = StandInServer()
        server.panoramas = true
        server.mergeSeconds = 3
        let base = try server.start()
        defer { server.stop() }
        let s = try StandIn(self, "panoramas-finished",
                            arguments: ["-camera.mode", "photo", "-photo.panorama", "YES", "-photo.panorama.auto", "NO", "-photo.panorama.vary", "NO"], timeline: false)
        try await pair(s, with: base)
        defer { unpair(s) }

        // The camera, Panorama lit: two frames, Done, and the camera closed without merging.
        try need(s.tap("camera.open", within: 40), "no camera button on Home")
        let status = s.element("panorama.status")
        try need(status.waitForExistence(timeout: 30), "the camera didn't open on Panorama")
        for n in 1...2 {
            try need(s.tap("camera.shutter", within: 20), "no shutter")
            try need(waitFor(30) { status.label.hasPrefix("\(n) frame") }, "frame \(n) did not come (\(status.label))")
        }
        try need(s.tap("panorama.done"), "no Done after two frames")
        try need(s.element("photo.merge").waitForExistence(timeout: 30), "the camera doesn't offer to merge the panorama")
        XCTAssertFalse(s.element("photo.merge.server").exists, "the camera's screen still offers the server")
        s.keep(self, "Camera: a panorama taken, to merge on this phone")
        try need(s.tap("camera.close"), "the camera has no way out")

        // On the page: merged here, on the working screen, then back.
        try openPanoramas(s)
        let merge = try needed(s, ours(s, "merge"))
        XCTAssertTrue(ours(s, "mergeAndSend").exists, "a panorama not merged here can't be merged and sent")
        XCTAssertFalse(ours(s, "send").exists, "its frames are offered to be sent")
        s.keep(self, "Panoramas: one not merged on this phone yet")
        merge.tap()
        let back = s.element("working.back"), failed = s.element("working.failed")
        try need(waitFor(180) { back.exists }, "the merge never ended on the working screen")
        try need(!failed.exists, "the merge failed: \(failed.exists ? failed.label : "")")
        XCTAssertTrue(s.element("working.edit").exists, "the merged photo isn't offered to open")
        s.keep(self, "Panoramas: merged on this phone, the working screen")
        back.tap()

        // Merged, it goes as its picture: no frame, the record last.
        let send = try needed(s, ours(s, "send"))
        try need(waitFor(20) { !self.ours(s, "merge").exists }, "it is still offered to be merged on this phone")
        s.keep(self, "Panoramas: one merged on this phone")
        send.tap()
        try press(s, "send.start")
        let open = ours(s, "phone.open")
        try need(open.waitForExistence(timeout: 90), "the merged panorama wasn't sent and filed: \(failure(s))")
        let first = server.panoramaArrivals
        XCTAssertEqual(first.last, StandInServer.recordName, "the record didn't go last: \(first)")
        XCTAssertEqual(first.filter { $0.hasSuffix(".dng") }.count, 1, "more than its picture went: \(first)")
        XCTAssertTrue(first.contains { $0.hasPrefix("merged_pano-") } && first.contains(StandInServer.decidedName),
                      "its picture and what its merge decided didn't both go: \(first)")
        XCTAssertFalse(ours(s, "frames").exists, "the frames of a panorama drawn at their own size are offered")
        XCTAssertFalse(ours(s, "server.ask").exists, "the server's own merge is on offer without the frames")
        s.keep(self, "Panoramas: sent finished")
    }

    /// Of a panorama this phone drew smaller than its frames allow, sent finished: its frames are offered with how
    /// much larger the server can draw it, sent after without what is there already, and the larger is on offer. (The
    /// owner, 2026-12-24: "only for panoramas that would get a different result on the computer than the phone".)
    @MainActor
    func testTheFramesOfAPanoramaDrawnSmallerAreSentAfterIt() async throws {
        let server = StandInServer()
        server.panoramas = true
        let base = try server.start()
        defer { server.stop() }
        let s = try StandIn(self, "panoramas-frames", timeline: false)
        let id = "pano-20261220-121212"
        let sizes = try Self.package(id, in: s.library, drawnAt: 0.6)
        try await pair(s, with: base)
        defer { unpair(s) }
        try openPanoramas(s)

        try press(s, "panorama.\(id).send")
        try press(s, "send.start")
        try need(s.element("panorama.\(id).phone.open").waitForExistence(timeout: 60), "the merged panorama wasn't sent and filed: \(failure(s))")
        let first = server.panoramaArrivals
        XCTAssertEqual(first, ["merged_\(id).dng", StandInServer.decidedName, StandInServer.recordName], "what went first")
        _ = try needed(s, "panorama.\(id).frames")
        XCTAssertTrue(s.app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'draw it 1.67 times the size.'")).firstMatch.exists,
                      "how much larger the server can draw it isn't said")
        s.keep(self, "Panoramas: sent finished, its frames offered")
        try press(s, "panorama.\(id).frames")
        try press(s, "send.start")
        _ = try needed(s, "panorama.\(id).larger.ask")
        let after = Array(server.panoramaArrivals.dropFirst(first.count))
        XCTAssertEqual(Set(after), Set(StandInServer.needed(by: StandInServer.panoramaRecord)), "what went after")
        XCTAssertEqual(server.panoramaFiles(id)[Self.longFrame], sizes[Self.longFrame], "the long frame isn't the phone's")
        XCTAssertFalse(s.element("panorama.\(id).frames").exists, "the frames are still offered once they are there")
        s.keep(self, "Panoramas: its frames sent too, the larger on offer")
    }

    /// The panorama taken in the test, whatever its folder is called: its button or row `what` (`merge`, `send`…).
    @MainActor
    private func ours(_ s: StandIn, _ what: String) -> XCUIElement {
        s.app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'panorama.pano-' AND identifier ENDSWITH %@", ".\(what)")).firstMatch
    }

    /// The ways of a package the server holds, its first merge filed: the server's own merge asked for, given up
    /// while under way and asked for again; its own merge in its other shape, which the stand-in hasn't the memory
    /// for, cautioned before it is asked and failing in the server's words with Try again; the larger made, and
    /// opened in the editor.
    @MainActor
    func testTheWaysOfAPanoramaOnYourServer() async throws {
        let server = StandInServer()
        server.panoramas = true
        let id = "pano-20261220-161616"
        server.hold(id)
        let base = try server.start()
        defer { server.stop() }
        let s = try StandIn(self, "panoramas-ways", timeline: false)
        try await pair(s, with: base)
        defer { unpair(s) }
        try openPanoramas(s)

        try need(s.element("panorama.\(id).phone.open").waitForExistence(timeout: 20),
                 "the panorama the server holds isn't listed with its first merge: \(failure(s))")
        s.keep(self, "Panoramas: one on your server")

        // The server's own merge: asked for, given up while it is under way, then asked for again and made.
        server.mergeSeconds = 600
        let own = try needed(s, "panorama.\(id).server.ask")
        XCTAssertTrue(own.label.hasPrefix("Make it"), "the server's own merge is asked for with “\(own.label)”")
        try press(s, "panorama.\(id).server.ask")
        try need(s.element("panorama.\(id).server.stop").waitForExistence(timeout: 20),
                 "the merge asked for isn't shown under way: \(failure(s))")
        s.keep(self, "Panoramas: the server's own merge under way")
        try press(s, "panorama.\(id).server.stop")
        try need(waitFor(20) { server.panoramaState(id, "server") == "cancelled" }, "Stop didn't reach the server: \(failure(s))")
        XCTAssertTrue(server.requests(from: 0).contains("DELETE /api/device/library/panoramas/\(id)/merge"), "Stop asked something else")
        server.mergeSeconds = 4
        try press(s, "panorama.\(id).server.ask")
        try need(s.element("panorama.\(id).server.open").waitForExistence(timeout: 60),
                 "the server's own merge was never filed: \(server.panoramaState(id, "server") ?? "not asked") \(failure(s))")

        // Its own merge in its other shape, as this repository's server names it: more memory than is free.
        if let other = StandInServer.panoramaWays.dropFirst(3).first {
            let ask = try needed(s, "panorama.\(id).\(other).ask")
            XCTAssertTrue(s.app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Your server may not have the memory'")).firstMatch.exists,
                          "a way that needs more memory than is free has no caution")
            s.keep(self, "Panoramas: a way the server may not have the memory for")
            try press(s, "panorama.\(id).\(other).ask")
            try need(waitFor(30) { server.panoramaState(id, other) == "failed" && ask.exists && ask.label.hasPrefix("Try again") },
                     "a merge that failed isn't offered again: \(server.panoramaState(id, other) ?? "not asked"), “\(ask.exists ? ask.label : "no button")”")
            XCTAssertTrue(s.app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The stand-in server hasn'")).firstMatch.exists,
                          "the server's sentence for a merge that failed isn't shown")
            s.keep(self, "Panoramas: a merge that failed, in the server's words")
        }

        // The larger: made, and opened.
        try press(s, "panorama.\(id).larger.ask")
        let open = s.element("panorama.\(id).larger.open")
        try need(open.waitForExistence(timeout: 60), "the larger was never filed: \(server.panoramaState(id, "larger") ?? "not asked") \(failure(s))")
        s.keep(self, "Panoramas: the larger filed")
        open.tap()
        try need(s.app.buttons["group.light"].waitForExistence(timeout: 60), "the larger didn't open in the editor")
        let key = StandInServer.keyOf("merged_\(id)_larger.dng")
        XCTAssertTrue(server.requests(from: 0).contains("GET /api/device/library/assets/\(key)/meta"),
                      "the photo opened isn't the larger the server filed")
        s.app.buttons["Back to Tonalité"].firstMatch.tap()
    }

    // MARK: The package

    /// The frame made longer than two pieces.
    private static let longFrame = "001-main.dng"

    /// A panorama's package in the library's Shots, as the phone keeps one: the record the phone's own tests keep,
    /// a made-up file for each file it names (the first frame longer than two of the stand-in's pieces), and what a
    /// merge decided. The screen reads the record, and what the merge decided, alone and the stand-in keeps bytes: none
    /// of it is a picture. `drawnAt`: merged on this phone, a made-up file for its picture, drawn at that share of its
    /// frames' own size. Each file's size, by name.
    private static func package(_ id: String, in library: URL, drawnAt share: Double? = nil) throws -> [String: Int] {
        let record = StandInServer.panoramaRecord
        let names = StandInServer.named(by: record)
        guard names.contains(longFrame) else {
            throw Stopped(description: "contract/phone/panorama.json wasn't read, or names no \(longFrame)")
        }
        let folder = library.appendingPathComponent("Shots", isDirectory: true).appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var sizes: [String: Int] = [:]
        func write(_ name: String, _ data: Data) throws {
            try data.write(to: folder.appendingPathComponent(name))
            sizes[name] = data.count
        }
        try write(StandInServer.recordName, record)
        for (i, name) in names.enumerated() {
            let size = name == longFrame ? (5 << 19) + 123 : 40_000 + i
            try write(name, Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ i) }))
        }
        guard let share else {
            try write(StandInServer.decidedName, Data(#"{"standIn":true}"#.utf8))
            return sizes
        }
        try write("merged_\(id).dng", Data(repeating: 5, count: 60_000))
        try write(StandInServer.decidedName, StandInServer.decided(at: share))
        return sizes
    }

    // MARK: Getting there

    /// The app paired with the stand-in at `base`, by the link the editor's QR code holds. A library of its own
    /// begins with no server (Storage.swift's `StandInLibrary`): this pairing lasts the run, and the settings put
    /// back at its end hold none of it.
    @MainActor
    private func pair(_ s: StandIn, with base: URL) async throws {
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        try need(s.element("home.photos").waitForExistence(timeout: 40), "Home didn't come")
        s.app.open(link.url!)
        let confirm = s.app.buttons["pair.confirm"]
        try need(confirm.waitForExistence(timeout: 15), "the link doesn't offer to pair")
        confirm.tap()
        try need(confirm.waitForNonExistence(timeout: 15), "pairing with the stand-in server didn't end")
    }

    /// Home → Photos → From your server → Panoramas.
    @MainActor
    private func openPanoramas(_ s: StandIn) throws {
        try need(s.tap("home.photos", within: 40), "no Photos on Home")
        try need(s.tap("open.server", within: 20), "Photos offers no From your server although one is paired")
        try need(s.tap("server.panoramas", within: 20), "From your server offers no Panoramas although the server merges them")
    }

    /// Unpaired in Settings, where Home can be reached from where the test ended: the token this run's pairing
    /// kept goes with it.
    @MainActor
    private func unpair(_ s: StandIn) {
        let back = s.app.buttons["Back to Tonalité"].firstMatch
        if back.exists { back.tap() }
        let settings = s.app.buttons["Settings"].firstMatch
        guard settings.waitForExistence(timeout: 10), settings.isHittable else { return }
        settings.tap()
        let unpair = s.app.buttons["server.unpair"]
        if unpair.waitForExistence(timeout: 10) { unpair.tap() }
    }

    // MARK: On the page

    /// What the page says went wrong, if it says anything.
    @MainActor
    private func failure(_ s: StandIn) -> String {
        let said = s.element("panoramas.failure")
        return said.exists ? "the page says “\(said.label)”" : ""
    }

    /// `id` on the screen. The list holds only the rows near the screen, so a way further down the page isn't there
    /// until the list is moved up. Only ever upward: a pull down at the list's top would take the sheet away. The
    /// tests ask for the ways in the order the page shows them.
    @MainActor
    private func needed(_ s: StandIn, _ id: String) throws -> XCUIElement {
        try needed(s, s.element(id))
    }

    @MainActor
    private func needed(_ s: StandIn, _ e: XCUIElement) throws -> XCUIElement {
        if e.waitForExistence(timeout: 5), e.isHittable { return e }
        for _ in 0..<6 {
            s.app.swipeUp(velocity: .slow)
            if e.waitForExistence(timeout: 2), e.isHittable { return e }
        }
        throw Stopped(description: "no \(e) on the page: \(failure(s))")
    }

    /// The button `id` brought onto the screen and tapped once it takes taps: a way's button is off while the server
    /// is being asked about that way.
    @MainActor
    private func press(_ s: StandIn, _ id: String) throws {
        let button = try needed(s, id)
        try need(waitFor(10) { button.exists && button.isEnabled }, "\(id) never took a tap")
        button.tap()
    }

    @MainActor
    private func waitFor(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}
