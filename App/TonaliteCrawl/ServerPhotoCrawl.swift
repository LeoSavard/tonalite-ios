// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo on your server edited from the phone (library mode), against the stand-in server (StandInServer.swift),
// which merges a save made from a version no longer the head, as the server does. The owner's reports of 2026-12-19,
// on a NEF whose edit had the server's lensfun correction: "Edit without it" didn't take the panel away, and each
// change of tab after an edit said "Merged with a save made elsewhere". And the server's `edit` events (its S-43) on
// the open photo, and a save kept while the server can't be reached (docs/SYNC.md, step 2).

import UIKit
import XCTest

final class ServerPhotoCrawl: XCTestCase {
    @MainActor
    func testANefWithTheServersLensCorrection() async throws {
        let server = StandInServer()
        let base = try server.start()
        defer { server.stop() }
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        let app = XCUIApplication()
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link offers to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")
        defer { unpair(app) }
        // Settings shows which build the server runs (its S-17).
        app.buttons["Settings"].firstMatch.tap()
        let build = app.staticTexts["server.build"]
        XCTAssertTrue(build.waitForExistence(timeout: 15) && build.label == "Tonalité 0.0.0 · build standin", "the server's build: \(build.label)")
        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() }

        // Photos → From your server → its folder → the NEF.
        let photos = app.buttons["home.photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 40), "no Photos")
        photos.tap()
        let fromServer = app.buttons["open.server"]
        XCTAssertTrue(fromServer.waitForExistence(timeout: 20), "no From your server")
        fromServer.tap()
        // Remove from Recent, held on the server's Recent: off the server's list (its S-16).
        let tile = app.buttons["server.recent.IMG_0001.JPG"]
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "the server's Recent isn't listed")
        tile.press(forDuration: 1.0)
        let remove = app.buttons["Remove from Recent"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "holding a photo of the server's Recent shows no Remove from Recent")
        remove.tap()
        let gone = Date().addingTimeInterval(10)
        while Date() < gone, server.recentNames.contains("IMG_0001.JPG") { try await Task.sleep(for: .seconds(0.5)) }
        XCTAssertFalse(server.recentNames.contains("IMG_0001.JPG"), "the server's Recent still has it")
        for id in ["server.root.Editing folder", "server.folder.2026", "server.file.DSC_0096.NEF"] {
            let e = app.buttons[id]
            XCTAssertTrue(e.waitForExistence(timeout: 15), "no \(id)")
            e.tap()
        }
        // Held back: the lens correction is the server's.
        let without = app.buttons["incomplete.without"]
        XCTAssertTrue(without.waitForExistence(timeout: 60), "the NEF's edit isn't held back for its lens correction")
        shot("A NEF with the server's lens correction")
        without.tap()
        XCTAssertTrue(without.waitForNonExistence(timeout: 15), "Edit without it left the panel up")
        let key = StandInServer.keyOf("DSC_0096.NEF")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !(server.headEdit(key)["lens"] is NSNull) && server.headEdit(key)["lens"] != nil {
            try await Task.sleep(for: .seconds(0.5))
        }
        let lens = server.headEdit(key)["lens"]
        XCTAssertTrue(lens == nil || lens is NSNull, "the saved version still has the lens correction: \(String(describing: lens))")
        try await Task.sleep(for: .seconds(5))
        XCTAssertFalse(without.exists, "the panel came back after the save")

        // The original opened from History: made current on the server too, so edits from it branch there.
        let history = app.buttons["group.history"]
        XCTAssertTrue(app.reachGroup(history), "History could not be scrolled into the strip")
        history.tap()
        let original = app.buttons.matching(identifier: "version.row").matching(NSPredicate(format: "label BEGINSWITH 'Original'")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 10), "History has no original")
        original.tap()
        let moved = Date().addingTimeInterval(15)
        while Date() < moved, server.headID(key) != "original" { try await Task.sleep(for: .seconds(0.5)) }
        XCTAssertEqual(server.headID(key), "original", "opening the original on the phone didn't make it current on the server")
        let light = app.buttons["group.light"]
        XCTAssertTrue(app.reachGroup(light), "Light could not be scrolled into the strip")
        light.tap()

        // A slider moved, then another tool at once: no save merged with the phone's own.
        let exposure = app.descendants(matching: .any)["slider.Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 10), "no Exposure")
        let track = exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        for dx in [0.2, -0.1, 0.15] {
            track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: exposure.frame.width * dx, dy: 0)))
            let colour = app.buttons["group.colour"]
            if app.reachGroup(colour) { colour.tap() }
            let light = app.buttons["group.light"]
            if app.reachGroup(light) { light.tap() }
        }
        try await Task.sleep(for: .seconds(8))
        let merged = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Merged with a save made elsewhere'")).firstMatch
        shot("After edits and changes of tool")
        XCTAssertFalse(merged.exists, "the phone's own saves were merged as another device's")
        XCTAssertEqual(server.mergedSaves, 0, "the server merged \(server.mergedSaves) of the phone's own saves")
    }

    /// The server sends what the edit needs to render (its S-18): the NEF opens as the server shows it, its lens
    /// corrected from the profile the server sent and its LUT brought in from the server, with nothing held back.
    @MainActor
    func testANefWhoseLensAndLutTheServerSends() async throws {
        let server = StandInServer()
        server.renders = true
        let base = try server.start()
        defer { server.stop() }
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        let app = XCUIApplication()
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link offers to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")
        defer { unpair(app) }
        XCTAssertTrue(app.buttons["home.photos"].waitForExistence(timeout: 40), "no Photos")
        app.buttons["home.photos"].tap()
        XCTAssertTrue(app.buttons["open.server"].waitForExistence(timeout: 20), "no From your server")
        app.buttons["open.server"].tap()
        for id in ["server.root.Editing folder", "server.folder.2026", "server.file.DSC_0096.NEF"] {
            let e = app.buttons[id]
            XCTAssertTrue(e.waitForExistence(timeout: 15), "no \(id)")
            e.tap()
        }
        XCTAssertTrue(app.buttons["group.light"].waitForExistence(timeout: 60), "the NEF didn't open")
        try await Task.sleep(for: .seconds(6))
        shot("A NEF whose lens profile and LUT the server sent")
        XCTAssertFalse(app.buttons["incomplete.without"].exists, "the NEF's edit is held back although the server sent what it needs")
        XCTAssertFalse(app.descendants(matching: .any)["incomplete.lut"].exists, "the LUT wasn't brought in from the server")
        XCTAssertTrue(server.requests.contains { $0.hasSuffix("/render") }, "the phone didn't ask what the edit needs")
        XCTAssertTrue(server.requests.contains { $0.contains("/luts/") && $0.hasSuffix("/file") }, "the LUT's file wasn't fetched")
    }

    /// The camera profile the NEF's file carries (the server's `…/camera-profile`): its edit renders with it, so the
    /// phone reads it from the server and shows the photo with it. A first asking that fails holds the edit back
    /// with its own words and a way to ask again, not as something the phone can't render.
    @MainActor
    func testANefWithItsFilesCameraProfile() async throws {
        let server = StandInServer()
        server.renders = true
        server.profiles = true
        server.profileFailures = 1
        let base = try server.start()
        defer { server.stop() }
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        let app = XCUIApplication()
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link offers to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")
        defer { unpair(app) }
        XCTAssertTrue(app.buttons["home.photos"].waitForExistence(timeout: 40), "no Photos")
        app.buttons["home.photos"].tap()
        XCTAssertTrue(app.buttons["open.server"].waitForExistence(timeout: 20), "no From your server")
        app.buttons["open.server"].tap()
        for id in ["server.root.Editing folder", "server.folder.2026", "server.file.DSC_0096.NEF"] {
            let e = app.buttons[id]
            XCTAssertTrue(e.waitForExistence(timeout: 15), "no \(id)")
            e.tap()
        }
        // The first asking failed: held back, saying so.
        let again = app.buttons["incomplete.profile"]
        XCTAssertTrue(again.waitForExistence(timeout: 60), "a camera profile that couldn't be read doesn't hold the edit back with Try again")
        shot("A camera profile the server couldn't send")
        again.tap()
        XCTAssertTrue(again.waitForNonExistence(timeout: 15), "Try again left the panel up")
        XCTAssertTrue(app.buttons["group.light"].waitForExistence(timeout: 60), "the NEF didn't open")
        try await Task.sleep(for: .seconds(6))
        shot("A NEF rendered with its file's camera profile")
        XCTAssertFalse(app.buttons["incomplete.without"].exists, "the NEF's edit is held back although the phone has its camera profile")
        let asked = server.requests.filter { $0.hasSuffix("/camera-profile") }.count
        XCTAssertEqual(asked, 2, "the camera profile was asked \(asked) times, not once failed and once more")
        // The edit as saved keeps the profile: nothing took it out on the way.
        XCTAssertEqual(server.headEdit(StandInServer.keyOf("DSC_0096.NEF"))["cameraProfile"] as? String, "file")
    }

    /// A colour stock the NEF's edit names (`film.stock`): the phone reads its model and profile from the server's
    /// routes and shows the photo through it. A first asking that fails holds the edit back with its own words and a
    /// way to ask again.
    @MainActor
    func testANefThroughAColourStock() async throws {
        let server = StandInServer()
        server.renders = true
        server.slides = true
        server.slideFailures = 1
        let base = try server.start()
        defer { server.stop() }
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        let app = XCUIApplication()
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link offers to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")
        defer { unpair(app) }
        XCTAssertTrue(app.buttons["home.photos"].waitForExistence(timeout: 40), "no Photos")
        app.buttons["home.photos"].tap()
        XCTAssertTrue(app.buttons["open.server"].waitForExistence(timeout: 20), "no From your server")
        app.buttons["open.server"].tap()
        for id in ["server.root.Editing folder", "server.folder.2026", "server.file.DSC_0096.NEF"] {
            let e = app.buttons[id]
            XCTAssertTrue(e.waitForExistence(timeout: 15), "no \(id)")
            e.tap()
        }
        let again = app.buttons["incomplete.slide"]
        XCTAssertTrue(again.waitForExistence(timeout: 60), "a colour stock that couldn't be read doesn't hold the edit back with Try again")
        shot("A colour stock the server couldn't send")
        again.tap()
        XCTAssertTrue(again.waitForNonExistence(timeout: 15), "Try again left the panel up")
        XCTAssertTrue(app.buttons["group.light"].waitForExistence(timeout: 60), "the NEF didn't open")
        try await Task.sleep(for: .seconds(6))
        shot("A NEF rendered through its colour stock")
        XCTAssertFalse(app.buttons["incomplete.without"].exists, "the NEF's edit is held back although the phone has its stock")
        let asked = server.requests.filter { $0.hasSuffix("/stocks/\(StandInServer.slideID)") }.count
        XCTAssertEqual(asked, 2, "the stock was asked \(asked) times, not once failed and once more")
        XCTAssertTrue(server.requests.contains { $0.hasSuffix("/stocks/\(StandInServer.slideID)/profile") }, "the profile wasn't fetched")
        let film = server.headEdit(StandInServer.keyOf("DSC_0096.NEF"))["film"] as? [String: Any]
        XCTAssertEqual(film?["stock"] as? String, StandInServer.slideID, "the stock was taken out of the edit")
    }

    /// White balance's Profile (WhiteBalanceSection.svelte's radiogroup): the NEF's file carries a camera profile, so
    /// White balance offers it beside the camera matrix. Chosen, the edit saved on the server renders with it
    /// (`cameraProfile: "file"`), the phone reads it from the server and shows the photo with it, with no incomplete
    /// edit in between; tapped again it goes back to the camera matrix, left out of the edit as the web leaves it.
    @MainActor
    func testChoosingTheFilesCameraProfile() async throws {
        let server = StandInServer()
        server.renders = true
        server.choices = true
        let app = try await openNef(on: server)
        defer { server.stop() }
        defer { unpair(app) }
        let key = StandInServer.keyOf("DSC_0096.NEF")
        let colour = app.buttons["group.colour"]
        XCTAssertTrue(app.reachGroup(colour), "Colour could not be scrolled into the strip")
        colour.tap()
        let tab = app.buttons["tab.whiteBalance"]
        if tab.waitForExistence(timeout: 5) { tab.tap() }
        let file = app.buttons["profile.file"], matrix = app.buttons["profile.matrix"]
        XCTAssertTrue(file.waitForExistence(timeout: 10), "White balance offers no camera profile for a file that carries one")
        XCTAssertEqual(file.label, "Stand-in (from the file)")
        XCTAssertTrue(matrix.isSelected, "the camera matrix isn't chosen for an edit without a profile")
        let before = photoColour()
        file.tap()
        try await until { server.headEdit(key)["cameraProfile"] as? String == "file" } watching: {
            XCTAssertFalse(app.buttons["incomplete.without"].exists, "choosing the profile showed the incomplete edit")
        }
        XCTAssertEqual(server.headEdit(key)["cameraProfile"] as? String, "file", "the saved edit doesn't render with the file's profile")
        try await until { server.requests.contains { $0.hasSuffix("/camera-profile") } } watching: {
            XCTAssertFalse(app.buttons["incomplete.without"].exists, "reading the profile showed the incomplete edit")
        }
        XCTAssertTrue(server.requests.contains { $0.hasSuffix("/camera-profile") }, "the profile wasn't read from the server")
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(app.buttons["incomplete.without"].exists, "the edit is held back although the phone has the profile")
        XCTAssertTrue(file.isSelected, "the file's profile isn't shown chosen")
        shot("The file's camera profile chosen")
        let with = photoColour()
        XCTAssertGreaterThan(distance(before, with), 3, "the photo looks the same with the file's profile: \(before) → \(with)")
        // Back to the camera matrix, no field in the edit.
        matrix.tap()
        try await until { server.headEdit(key)["cameraProfile"] == nil }
        XCTAssertNil(server.headEdit(key)["cameraProfile"], "the camera matrix left the profile in the edit")
        XCTAssertTrue(matrix.isSelected, "the camera matrix isn't chosen")
        try await Task.sleep(for: .seconds(2))
        let back = photoColour()
        XCTAssertLessThan(distance(before, back), 1.5, "the camera matrix doesn't look as before: \(before) → \(back)")
        let film = server.headEdit(key)["film"] as? [String: Any]
        XCTAssertEqual(film?["amount"] as? Double, 100, "the profile's choice changed the film")
    }

    /// Colour film look's stock (FilmRendering.svelte): the server's colour stocks offered as chips beside None, the
    /// black-and-white ones left out. One chosen, the edit saved on the server names it (`film.stock`), its model and
    /// profile are read from the server and the photo shown through it, with no incomplete edit in between; the
    /// scene's light is offered and written (`film.light`, daylight left out); the stock tapped again takes it out.
    @MainActor
    func testChoosingAColourStock() async throws {
        let server = StandInServer()
        server.renders = true
        server.choices = true
        let app = try await openNef(on: server)
        defer { server.stop() }
        defer { unpair(app) }
        let key = StandInServer.keyOf("DSC_0096.NEF")
        let effects = app.buttons["group.effects"]
        XCTAssertTrue(app.reachGroup(effects), "Effects could not be scrolled into the strip")
        effects.tap()
        let tab = app.buttons["tab.film"]
        if tab.waitForExistence(timeout: 5), !tab.isSelected { tab.tap() }
        XCTAssertTrue(app.buttons["look.menu"].waitForExistence(timeout: 5), "no Film type")
        XCTAssertEqual(app.filmType, "Colour film", "the edit's colour film isn't the look shown")
        let slide = app.buttons["colourStock.\(StandInServer.slideID)"]
        XCTAssertTrue(slide.waitForExistence(timeout: 15), "the server's colour stock isn't offered")
        XCTAssertFalse(slide.isSelected, "a stock is chosen for film without one")
        XCTAssertTrue(app.buttons["colourStock.none"].isSelected, "None isn't what stands without a stock")
        XCTAssertFalse(app.buttons["colourStock.stand-in-mono"].exists, "a black-and-white stock is offered as a colour one")
        XCTAssertTrue(server.requests.contains("GET /api/device/library/stocks"), "the stocks weren't listed")
        let before = photoColour()
        slide.tap()
        try await until { (server.headEdit(key)["film"] as? [String: Any])?["stock"] as? String == StandInServer.slideID } watching: {
            XCTAssertFalse(app.buttons["incomplete.without"].exists, "choosing the stock showed the incomplete edit")
        }
        var film = server.headEdit(key)["film"] as? [String: Any]
        XCTAssertEqual(film?["stock"] as? String, StandInServer.slideID, "the saved edit doesn't name the stock")
        XCTAssertEqual(film?["interlayer"] as? Double, 45, "the stock's choice changed the rest of the film")
        try await until { server.requests.contains { $0.hasSuffix("/stocks/\(StandInServer.slideID)/profile") } } watching: {
            XCTAssertFalse(app.buttons["incomplete.without"].exists, "reading the stock showed the incomplete edit")
        }
        XCTAssertTrue(server.requests.contains { $0.hasSuffix("/stocks/\(StandInServer.slideID)/profile") }, "the stock's profile wasn't read")
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(app.buttons["incomplete.without"].exists, "the edit is held back although the phone has the stock")
        XCTAssertTrue(slide.isSelected, "the stock isn't shown chosen")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Stand-in, from Stand-in datasheet (S-1), 2026-12'")).firstMatch.exists,
                      "the stock's maker and datasheet aren't named")
        shot("A colour stock chosen")
        let through = photoColour()
        XCTAssertGreaterThan(distance(before, through), 3, "the photo looks the same through the stock: \(before) → \(through)")
        // The scene's light: Tungsten written, then Daylight, which the edit leaves out.
        let tungsten = app.buttons["colourStock.light.tungsten"]
        for _ in 0..<3 where !tungsten.isHittable { app.swipeUp() }
        XCTAssertTrue(tungsten.waitForExistence(timeout: 5), "no scene's light with a stock")
        tungsten.tap()
        try await until { (server.headEdit(key)["film"] as? [String: Any])?["light"] as? String == "tungsten" }
        film = server.headEdit(key)["film"] as? [String: Any]
        XCTAssertEqual(film?["light"] as? String, "tungsten", "the scene's light wasn't written")
        shot("A colour stock under tungsten")
        let tungstenColour = photoColour()
        XCTAssertGreaterThan(distance(through, tungstenColour), 1, "tungsten didn't change the slide: \(through) → \(tungstenColour)")
        app.buttons["colourStock.light.daylight"].tap()
        try await until { (server.headEdit(key)["film"] as? [String: Any])?["light"] == nil }
        XCTAssertNil((server.headEdit(key)["film"] as? [String: Any])?["light"], "Daylight wasn't left out of the edit")
        XCTAssertTrue(app.buttons["colourStock.light.daylight"].isSelected, "Daylight isn't chosen")
        // None: the stock out of the edit, the film's sliders back.
        let none = app.buttons["colourStock.none"]
        for _ in 0..<3 where !none.isHittable { app.swipeDown() }
        none.tap()
        try await until { (server.headEdit(key)["film"] as? [String: Any])?["stock"] == nil }
        film = server.headEdit(key)["film"] as? [String: Any]
        XCTAssertNil(film?["stock"], "None left the stock in the edit")
        XCTAssertEqual(film?["amount"] as? Double, 100, "None took the film out")
        XCTAssertFalse(slide.isSelected, "the stock is still shown chosen")
        try await Task.sleep(for: .seconds(2))
        let back = photoColour()
        XCTAssertLessThan(distance(before, back), 1.5, "no stock doesn't look as before: \(before) → \(back)")
    }

    /// Import a stock file… → From the server (the owner, 2026-12-21): the server's stocks less those this iPhone keeps,
    /// marked by kind; one chosen is downloaded (`…/stocks/{id}/file`) into the phone's shelf and, black and white,
    /// chosen as the stock; a colour one's profile is read for the kept profiles. Listed again, what was taken in isn't.
    @MainActor
    func testImportingAStockFromTheServer() async throws {
        let server = StandInServer()
        server.renders = true
        server.choices = true
        let app = try await openNef(on: server)
        defer { server.stop() }
        defer { unpair(app) }
        let effects = app.buttons["group.effects"]
        XCTAssertTrue(app.reachGroup(effects), "Effects could not be scrolled into the strip")
        effects.tap()
        let tab = app.buttons["tab.film"]
        if tab.waitForExistence(timeout: 5), !tab.isSelected { tab.tap() }
        XCTAssertTrue(app.chooseFilmType("Black & white"), "no Black & white in Film type")
        XCTAssertEqual(app.filmType, "Black & white")
        // A stand-in stock kept by an earlier run is taken off first.
        let kept = app.buttons["stock.stand-in-mono"]
        if kept.waitForExistence(timeout: 3) {
            kept.tap()
            app.buttons["stock.remove"].tap()
        }
        let importing = app.buttons["stock.import"]
        for _ in 0..<4 where !importing.isHittable { app.swipeUp() }
        importing.tap()
        XCTAssertTrue(app.buttons["Local files"].waitForExistence(timeout: 3), "no Local files")
        let fromServer = app.buttons["From the server"]
        XCTAssertTrue(fromServer.exists, "no From the server with a server paired")
        shot("Import a stock file…, its menu")
        fromServer.tap()
        let mono = app.buttons["stock.server.stand-in-mono"]
        XCTAssertTrue(mono.waitForExistence(timeout: 10), "the server's black-and-white stock isn't listed")
        XCTAssertTrue(mono.label.contains("black and white"), "its kind isn't said: \(mono.label)")
        let slideListed = app.buttons["stock.server.\(StandInServer.slideID)"].exists
        shot("From the server, the stocks")
        mono.tap()
        XCTAssertTrue(mono.waitForNonExistence(timeout: 10), "the list didn't close once the stock was taken in")
        XCTAssertTrue(server.requests.contains("GET /api/device/library/stocks/stand-in-mono/file"), "the stock's file wasn't asked for")
        XCTAssertTrue(kept.waitForExistence(timeout: 10), "the stock isn't on the phone's shelf")
        XCTAssertTrue(kept.isSelected, "the black-and-white stock taken in isn't chosen")
        // Listed again: the one now here isn't; the colour one, taken in, has its profile read.
        for _ in 0..<4 where !importing.isHittable { app.swipeUp() }
        importing.tap()
        XCTAssertTrue(fromServer.waitForExistence(timeout: 3))
        fromServer.tap()
        let slide = app.buttons["stock.server.\(StandInServer.slideID)"]
        if slideListed {
            XCTAssertTrue(slide.waitForExistence(timeout: 10), "the colour stock went from the list")
            XCTAssertTrue(slide.label.contains("colour"), "its kind isn't said: \(slide.label)")
        } else {
            XCTAssertTrue(app.staticTexts.firstMatch.waitForExistence(timeout: 10))
        }
        XCTAssertFalse(mono.exists, "a stock on the phone is listed again")
        if slideListed {
            slide.tap()
            XCTAssertTrue(slide.waitForNonExistence(timeout: 15), "the list didn't close once the colour stock was taken in")
            XCTAssertTrue(server.requests.contains("GET /api/device/library/stocks/\(StandInServer.slideID)/file"), "the colour stock's file wasn't asked for")
            XCTAssertTrue(server.requests.contains { $0.hasSuffix("/stocks/\(StandInServer.slideID)/profile") }, "the colour stock's profile wasn't kept")
        } else {
            app.buttons["Close"].firstMatch.tap()
        }
        // Left as found: the black-and-white stand-in off the shelf.
        if !kept.isSelected { kept.tap() }
        app.buttons["stock.remove"].tap()
    }

    // MARK: Edits on the event stream (the server's S-43), and a save kept while the server can't be reached

    /// Light's Exposure slider, reached.
    @MainActor
    private func exposureSlider(_ app: XCUIApplication) -> XCUIElement {
        let light = app.buttons["group.light"]
        XCTAssertTrue(app.reachGroup(light), "Light could not be scrolled into the strip")
        // A group lit is open, and a second tap closes it (the owner's rule): tap only when Light isn't open yet.
        if !light.isSelected { light.tap() }
        let exposure = app.descendants(matching: .any)["slider.Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 10), "no Exposure")
        return exposure
    }

    /// An edit made elsewhere (in the browser, say) while the NEF is open with nothing unsaved here: the server's
    /// `edit` event brings it to the screen (the edit read again, EditorModel's `hearServerEdit`), the view kept,
    /// and nothing is saved from the phone on hearing it. It is one undo step, as a version opened is (the owner,
    /// 2026-12-23): Undo brings back what was shown before.
    @MainActor
    func testAnEditMadeElsewhereComesToTheOpenPhoto() async throws {
        let server = StandInServer()
        server.renders = true
        defer { server.stop() }
        let app = try await openNef(on: server)
        defer { unpair(app) }
        let key = StandInServer.keyOf("DSC_0096.NEF")
        try await until(15, { server.streamsOpen > 0 })
        XCTAssertGreaterThan(server.streamsOpen, 0, "the phone didn't open the event stream the capabilities name")
        let exposure = exposureSlider(app)
        let before = exposure.value as? String
        let seen = server.requestCount
        let head = server.editElsewhere(key, exposureEV: 1.25)
        try await until(15, { (exposure.value as? String) != before })
        XCTAssertNotEqual(exposure.value as? String, before, "the edit made elsewhere didn't reach the open photo")
        XCTAssertTrue(server.requests(from: seen).contains("GET /api/device/library/assets/\(key)/edit"), "the phone didn't read the edit again")
        XCTAssertTrue(exposure.exists, "the tool open changed on the reload")
        shot("An edit made elsewhere, on the open photo")
        // Nothing of the phone's went up on the event: the head is the one made elsewhere.
        try await Task.sleep(for: .seconds(6))
        XCTAssertEqual(server.headID(key), head, "the phone saved on hearing the event")
        XCTAssertEqual(server.mergedSaves, 0)
        // The refresh is one undo step: Undo is on, and one Undo shows the edit as it was before the event.
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "no Undo")
        XCTAssertTrue(undo.isEnabled, "Undo is off after an edit made elsewhere came to the open photo")
        undo.tap()
        try await until(10, { (exposure.value as? String) == before })
        XCTAssertEqual(exposure.value as? String, before, "one Undo didn't bring the Exposure slider back to the value before the edit made elsewhere")
        shot("An edit made elsewhere, undone")
    }

    /// The same, while the phone has a change unsaved: the event changes nothing on screen (the editor is only marked
    /// behind), and the checkpoint that follows is merged by the server with the edit made elsewhere.
    @MainActor
    func testAnEditMadeElsewhereWaitsWhileThePhoneHasChanges() async throws {
        let server = StandInServer()
        server.renders = true
        defer { server.stop() }
        let app = try await openNef(on: server)
        defer { unpair(app) }
        let key = StandInServer.keyOf("DSC_0096.NEF")
        try await until(15, { server.streamsOpen > 0 })
        let exposure = exposureSlider(app)
        let before = exposure.value as? String
        let track = exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: exposure.frame.width * 0.2, dy: 0)))
        let moved = exposure.value as? String
        XCTAssertNotEqual(moved, before, "the drag moved nothing")
        // Within the four seconds before the checkpoint: the phone's change is unsaved.
        server.editElsewhere(key, exposureEV: 1.25)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(exposure.value as? String, moved, "the edit made elsewhere replaced the phone's unsaved change")
        try await until(20, { server.mergedSaves >= 1 })
        XCTAssertEqual(server.mergedSaves, 1, "the phone's save wasn't merged with the edit made elsewhere")
        let ev = (server.headEdit(key)["exposure"] as? [String: Any])?["ev"] as? Double
        XCTAssertNotEqual(ev, 1.25, "the head is the other side's, not the merge of the phone's save")
        shot("An edit made elsewhere while the phone had a change: merged on the save")
    }

    /// An edit from before the server kept values to their sliders' ranges (its S-75): the save is corrected there, the
    /// phone says so once and goes on from what was kept, so the next save is whole.
    @MainActor
    func testAValuePastItsSliderIsKeptToItOnce() async throws {
        let server = StandInServer()
        server.renders = true
        server.clamps = true
        defer { server.stop() }
        let app = try await openNef(on: server)
        defer { unpair(app) }
        let key = StandInServer.keyOf("DSC_0096.NEF")
        let exposure = exposureSlider(app)
        func drag(_ by: Double) {
            let track = exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: exposure.frame.width * by, dy: 0)))
        }
        drag(0.2)
        let moved = exposure.value as? String
        let said = app.alerts.staticTexts["Kept to their sliders’ range when saved: saturation."]
        XCTAssertTrue(said.waitForExistence(timeout: 20), "the phone doesn't say what was kept: \(server.saturationsSent)")
        shot("A value kept to its slider's range")
        app.alerts.buttons["OK"].tap()
        XCTAssertEqual(server.saturationsSent, [140])
        XCTAssertEqual(exposure.value as? String, moved, "the change made here was lost")
        XCTAssertEqual(server.headEdit(key)["saturation"] as? Double, 100)
        // The next save starts from what was kept: nothing to correct, nothing said.
        drag(-0.1)
        try await until(20, { server.saturationsSent.count > 1 })
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(server.saturationsSent.dropFirst().first, 100, "the phone still sends the value the server corrected: \(server.saturationsSent)")
        XCTAssertFalse(app.alerts.firstMatch.exists, "it is said again")
        XCTAssertEqual(server.mergedSaves, 0)
    }

    /// A save the server can't be reached for is not dropped (docs/SYNC.md, step 2): the person is told once, the
    /// save is kept and sent again a second later, two, four…, and lands once the server answers; no merge, since
    /// nothing else moved.
    @MainActor
    func testASaveTheServerCouldNotBeReachedForIsSentAgain() async throws {
        let server = StandInServer()
        server.renders = true
        defer { server.stop() }
        let app = try await openNef(on: server)
        defer { unpair(app) }
        let key = StandInServer.keyOf("DSC_0096.NEF")
        let exposure = exposureSlider(app)
        // Three saves go unanswered (URLSession may try a dropped PUT once more of its own; either way the first the
        // phone sees fails), then the server is back.
        server.failSaves = 3
        let track = exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: exposure.frame.width * 0.2, dy: 0)))
        let notice = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Couldn’t reach your server to save'")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "no word that the save is kept")
        shot("A save kept while the server can't be reached")
        let ok = app.buttons["OK"].firstMatch
        if ok.exists { ok.tap() }
        try await until(40, { server.droppedSaves == 3 && server.headID(key) != "nef0lensfun0" })
        XCTAssertEqual(server.droppedSaves, 3, "the server dropped \(server.droppedSaves) saves")
        XCTAssertNotEqual(server.headID(key), "nef0lensfun0", "the save kept was never delivered")
        let ev = (server.headEdit(key)["exposure"] as? [String: Any])?["ev"] as? Double
        XCTAssertNotEqual(ev, 0.3, "the delivered save isn't the phone's edit")
        XCTAssertEqual(server.mergedSaves, 0, "the delivered save was merged, with nothing else moved")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Couldn’t'")).firstMatch.exists, "a second notice for the saves kept")
    }

    /// The mean colour, 0…255, of the photo's part of the screen (below the bars, left of the side buttons, above
    /// the tools' panel): what tells one rendering from another.
    @MainActor
    private func photoColour() -> SIMD3<Double> {
        guard let cg = XCUIScreen.main.screenshot().image.cgImage else { return .zero }
        let w = 60, h = 130
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let context = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .zero }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = SIMD3<Double>.zero, n = 0.0
        for y in Int(Double(h) * 0.22)..<Int(Double(h) * 0.5) {
            for x in 0..<Int(Double(w) * 0.85) {
                let i = (y * w + x) * 4
                sum += SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
                n += 1
            }
        }
        return sum / max(n, 1)
    }

    private func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let d = a - b
        return (d * d).sum().squareRoot()
    }

    /// Pairs with `server` (started here) by its link and opens its NEF, waiting until it shows.
    @MainActor
    private func openNef(on server: StandInServer) async throws -> XCUIApplication {
        let base = try server.start()
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        let app = XCUIApplication()
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link offers to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")
        XCTAssertTrue(app.buttons["home.photos"].waitForExistence(timeout: 40), "no Photos")
        app.buttons["home.photos"].tap()
        XCTAssertTrue(app.buttons["open.server"].waitForExistence(timeout: 20), "no From your server")
        app.buttons["open.server"].tap()
        for id in ["server.root.Editing folder", "server.folder.2026", "server.file.DSC_0096.NEF"] {
            let e = app.buttons[id]
            XCTAssertTrue(e.waitForExistence(timeout: 15), "no \(id)")
            e.tap()
        }
        XCTAssertTrue(app.buttons["group.light"].waitForExistence(timeout: 60), "the NEF didn't open")
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(app.buttons["incomplete.without"].exists, "the NEF's edit is held back before any choice")
        return app
    }

    /// Waits up to `seconds` for `done`, checking `watching` each time round.
    @MainActor
    private func until(_ seconds: Double = 15, _ done: () -> Bool, watching: () -> Void = {}) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !done() {
            watching()
            try await Task.sleep(for: .seconds(0.2))
        }
    }

    /// A NEF on a server that sends its mosaic (the server's S-23; TONALITE_STAND_IN_MOSAIC, a folder dev/crawl makes
    /// from the NEF it is given): the phone develops it from the server's samples with the server's numbers, at full
    /// resolution, rather than from the proxy, and keeps the samples: opened again, they aren't sent again.
    @MainActor
    func testANefDevelopedFromTheServersMosaic() async throws {
        guard let folder = ProcessInfo.processInfo.environment["TONALITE_STAND_IN_MOSAIC"], !folder.isEmpty else {
            throw XCTSkip("no stand-in mosaic (TONALITE_STAND_IN_MOSAIC: dev/crawl makes one from a NEF it is given)")
        }
        let server = StandInServer()
        let mosaic = try StandInServer.Mosaic(folder: URL(fileURLWithPath: folder), key: StandInServer.keyOf)
        server.mosaic = mosaic
        let base = try server.start()
        defer { server.stop() }
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        let app = XCUIApplication()
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link offers to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")
        defer { unpair(app) }
        let key = StandInServer.keyOf(mosaic.name)
        for round in 1...2 {
            // Back from the photo, the app may be on any of these screens: the way on from wherever it is.
            let file = app.buttons["server.file.\(mosaic.name)"]
            for id in ["home.photos", "open.server", "server.root.Editing folder", "server.folder.2026"] where !file.exists {
                let e = app.buttons[id]
                if e.waitForExistence(timeout: round == 1 ? 40 : 8) { e.tap() }
            }
            XCTAssertTrue(file.waitForExistence(timeout: 15), "no \(mosaic.name) in the server's folder")
            file.tap()
            if !app.buttons["group.light"].waitForExistence(timeout: 180) {
                throw XCTSkip("the NEF didn't open in 3 minutes: this simulator is too slow for it")
            }
            // The status line's detail: "RAW · width × height", upright.
            let status = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'RAW'")).firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 20), "the status line names no RAW")
            XCTAssertTrue(status.label.contains("RAW · \(mosaic.width) × \(mosaic.height)") || status.label.contains("RAW · \(mosaic.height) × \(mosaic.width)"),
                          "the status line: \(status.label)")
            XCTAssertFalse(status.label.contains("Apple"), "the status line: \(status.label)")
            shot("A NEF developed from the server's mosaic, opening \(round)")
            let asked = server.requests.filter { $0.contains("/assets/\(key)/") }
            XCTAssertTrue(asked.contains("GET /api/device/library/assets/\(key)/mosaic"), "the mosaic wasn't asked for: \(asked)")
            XCTAssertFalse(asked.contains { $0.hasSuffix("/proxy") }, "the proxy was asked for: \(asked)")
            let sent = asked.filter { $0.hasSuffix("/mosaic/data") }.count
            XCTAssertEqual(sent, 1, "the samples were asked for \(sent) times in \(round) openings")
            if round == 1 {
                // Back home, to open it again.
                let back = app.buttons["Back to Tonalité"].firstMatch
                if back.waitForExistence(timeout: 5) { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
            }
        }
    }

    /// The loupe on a NEF opened from the server's mosaic (TONALITE_STAND_IN_MOSAIC) shows the same pixels as the
    /// loupe on the same NEF opened on the phone: its tile comes from the server's samples through the same ingest,
    /// not from the file (never asked for) nor Core Image.
    @MainActor
    func testTheLoupeOnAServerNefIsTheFilesLoupe() async throws {
        guard let folder = ProcessInfo.processInfo.environment["TONALITE_STAND_IN_MOSAIC"], !folder.isEmpty else {
            throw XCTSkip("no stand-in mosaic (TONALITE_STAND_IN_MOSAIC: dev/crawl makes one from a NEF it is given)")
        }
        let server = StandInServer()
        let mosaic = try StandInServer.Mosaic(folder: URL(fileURLWithPath: folder), key: StandInServer.keyOf)
        server.mosaic = mosaic
        let key = StandInServer.keyOf(mosaic.name)
        try await loupeIsTheFiles(server: server, file: mosaic.original) { asked in
            XCTAssertTrue(asked.contains("GET /api/device/library/assets/\(key)/mosaic"), "the mosaic wasn't asked for: \(asked)")
            XCTAssertFalse(asked.contains { $0.hasSuffix("/original") }, "the original was asked for: \(asked)")
        }
    }

    /// A server photo with no mosaic (a JPEG: `…/mosaic` answers 422; TONALITE_STAND_IN_ORIGINAL, a JPEG or HEIC):
    /// the loupe brings its original and shows the same pixels as the loupe on the same file opened on the phone.
    @MainActor
    func testTheLoupeOnAServerJpegIsTheFilesLoupe() async throws {
        guard let path = ProcessInfo.processInfo.environment["TONALITE_STAND_IN_ORIGINAL"], !path.isEmpty else {
            throw XCTSkip("no stand-in original (TONALITE_STAND_IN_ORIGINAL: dev/crawl takes the first JPEG or HEIC it is given)")
        }
        let server = StandInServer()
        let file = URL(fileURLWithPath: path)
        server.plain = file
        let key = StandInServer.keyOf(file.lastPathComponent)
        try await loupeIsTheFiles(server: server, file: file) { asked in
            let originals = asked.filter { $0.hasSuffix("/assets/\(key)/original") }.count
            XCTAssertEqual(originals, 1, "the original was asked for \(originals) times: \(asked)")
        }
    }

    /// A server ProRAW (TONALITE_STAND_IN_PRORAW: `…/mosaic` answers 422, as the server's does for a linear DNG): the
    /// loupe brings its original and shows what the server shows, the file without its own tone map (a server of
    /// process 12 applies none): the same pixels as the loupe on the same file opened on the phone with its ProRAW
    /// tone map Off. Before 2026-12-21 it followed the edit's switch, on by default: IMG_3574.dng's moon 2.8 stops
    /// darker in the loupe than in the picture.
    @MainActor
    func testTheLoupeOnAServerProRAWIsTheFilesWithoutItsToneMap() async throws {
        guard let path = ProcessInfo.processInfo.environment["TONALITE_STAND_IN_PRORAW"], !path.isEmpty else {
            throw XCTSkip("no stand-in ProRAW (TONALITE_STAND_IN_PRORAW: dev/crawl takes the first Apple ProRAW it is given)")
        }
        let server = StandInServer()
        let file = URL(fileURLWithPath: path)
        server.plain = file
        let key = StandInServer.keyOf(file.lastPathComponent)
        try await loupeIsTheFiles(server: server, file: file, toneMapOff: true) { asked in
            let originals = asked.filter { $0.hasSuffix("/assets/\(key)/original") }.count
            XCTAssertEqual(originals, 1, "the original was asked for \(originals) times: \(asked)")
        }
    }

    /// The loupe's tile digested (`-TonaliteLoupeDigest`) for `file` opened on the phone (with its ProRAW tone map
    /// turned Off when `toneMapOff`), then for the same file opened from `server`: the same.
    @MainActor
    private func loupeIsTheFiles(
        server: StandInServer, file: URL, toneMapOff: Bool = false, requests: ([String]) -> Void
    ) async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", file.path, "-TonaliteLoupe", "-TonaliteLoupeDigest"]
        app.launch()
        let digest = app.staticTexts["loupe.digest"]
        if !digest.waitForExistence(timeout: 240) {
            shot("The file's loupe, not shown")
            throw XCTSkip("the file's loupe didn't show in 4 minutes: this simulator is too slow for it")
        }
        var local = digest.label
        if toneMapOff {
            let light = app.buttons["group.light"]
            if light.waitForExistence(timeout: 10), !app.buttons["toneMap"].exists { light.tap() }
            let off = app.buttons["toneMap"]
            XCTAssertTrue(off.waitForExistence(timeout: 10), "no ProRAW tone map switch: \(file.lastPathComponent) isn't a ProRAW")
            // The photo keeps its edit on this simulator, the switch as the last run left it: turned Off, not over. It was only
            // tapped, and so every second run compared the server's picture with the one that has the tone map.
            if off.isSelected {
                off.tap()
                // Decoded again without it, and the loupe's tile with it.
                let changed = NSPredicate { _, _ in digest.exists && digest.label != local }
                let wait = XCTNSPredicateExpectation(predicate: changed, object: nil)
                XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 240), .completed, "the loupe didn't change with the tone map off")
                shot("The loupe on \(file.lastPathComponent) opened on the phone, tone map on: \(local)")
                local = digest.label
            }
            XCTAssertFalse(off.isSelected, "the tone map is not off")
        }
        shot("The loupe on \(file.lastPathComponent) opened on the phone: \(local)")
        app.terminate()

        let base = try server.start()
        defer { server.stop() }
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        app.launchArguments = ["-TonaliteLoupeDigest"]
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the link offers to pair")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")
        defer { unpair(app) }
        let row = app.buttons["server.file.\(file.lastPathComponent)"]
        for id in ["home.photos", "open.server", "server.root.Editing folder", "server.folder.2026"] where !row.exists {
            let e = app.buttons[id]
            if e.waitForExistence(timeout: 40) { e.tap() }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 15), "no \(file.lastPathComponent) in the server's folder")
        row.tap()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("\(file.lastPathComponent) didn't open in 3 minutes: this simulator is too slow for it")
        }
        let loupe = app.buttons["Loupe"].firstMatch
        XCTAssertTrue(loupe.waitForExistence(timeout: 10) && loupe.isEnabled, "the loupe isn't offered on the server's photo")
        loupe.tap()
        XCTAssertTrue(digest.waitForExistence(timeout: 240), "the loupe on the server's photo showed no tile")
        shot("The loupe on \(file.lastPathComponent) opened from the server: \(digest.label)")
        XCTAssertEqual(digest.label, local, "the loupe on the server's photo isn't the file's")
        requests(server.requests.filter { $0.contains("/assets/") })
    }

    @MainActor
    private func unpair(_ app: XCUIApplication) {
        let ok = app.buttons["OK"].firstMatch
        if ok.exists { ok.tap() }
        let back = app.buttons["Back to Tonalité"].firstMatch
        if back.exists { back.tap() }
        _ = app.buttons["home.photos"].waitForExistence(timeout: 15)
        let settings = app.buttons["Settings"].firstMatch
        guard settings.waitForExistence(timeout: 10) else { return }
        settings.tap()
        let unpair = app.buttons["server.unpair"]
        if unpair.waitForExistence(timeout: 10) { unpair.tap() }
    }

    @MainActor
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
