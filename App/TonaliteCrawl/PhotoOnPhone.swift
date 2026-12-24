// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode on the iPhone itself (docs/PHOTO-MODE.md, "The first shots on the iPhone"): three shots, the main camera
// with depth, three cameras with depth, three cameras without, each one's screen and what it says kept as the test's
// attachments and printed. The shots stay in the app's Documents/Shots, to be read on the Mac (`devicectl device copy
// from`). Only on a phone, and only when asked: TONALITE_PHONE_PHOTO=1 (TEST_RUNNER_TONALITE_PHONE_PHOTO for
// xcodebuild).

import XCTest

final class PhotoOnPhone: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("the iPhone's own cameras: a phone only")
        #else
        guard ProcessInfo.processInfo.environment["TONALITE_PHONE_PHOTO"] == "1" else { throw XCTSkip("not asked (TONALITE_PHONE_PHOTO=1)") }
        continueAfterFailure = true
        #endif
    }

    /// The camera's permission, if iOS asks: only an alert about the camera or the microphone is answered (Allow);
    /// any other is printed and left for the owner.
    @MainActor
    private func allowIfAsked() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: 1) else { return }
        let text = alert.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        print("PHOTO alert: " + text + " | buttons: " + alert.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: ", "))
        let lower = text.lowercased()
        guard lower.contains("camera") || lower.contains("microphone") else { return }
        let allow = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "OK", "Allow While Using App"])).firstMatch
        if allow.exists { allow.tap() }
    }

    @MainActor
    private func keep(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// What the screen says, printed for the log.
    @MainActor
    private func say(_ name: String) {
        let texts = app.staticTexts.allElementsBoundByIndex.map { $0.label }.filter { !$0.isEmpty }
        print("PHOTO \(name): " + texts.joined(separator: " | "))
    }

    @MainActor
    private func shot(_ name: String, three: Bool, depth: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.threeCameras", three ? "YES" : "NO", "-photo.depth", depth ? "YES" : "NO"]
        app.launch()
        let open = app.buttons["camera.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 20), "\(name): no camera button")
        open.tap()
        allowIfAsked()
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10), "\(name): no shutter")
        let started = Date()
        while !shutter.isEnabled && Date().timeIntervalSince(started) < 30 {
            allowIfAsked()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        print(String(format: "PHOTO %@: ready after %.1f s", name, Date().timeIntervalSince(started)))
        say("\(name), open")
        keep("\(name), open")
        guard shutter.isEnabled else { return XCTFail("\(name): the camera never got ready") }
        RunLoop.current.run(until: Date().addingTimeInterval(2))  // exposure settles
        let pressed = Date()
        shutter.tap()
        let last = app.buttons["photo.last"]
        let came = last.waitForExistence(timeout: 60)
        print(String(format: "PHOTO %@: shot after %.1f s", name, Date().timeIntervalSince(pressed)))
        say("\(name), taken")
        keep("\(name), taken")
        XCTAssertTrue(came, "\(name): no shot came")
        app.buttons["camera.close"].tap()
        app.terminate()
    }

    /// Opens photo mode with one camera and no depth; true once its shutter is ready.
    @MainActor
    private func openOneCamera(_ name: String) -> Bool {
        app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.threeCameras", "NO", "-photo.depth", "NO"]
        app.launch()
        let open = app.buttons["camera.open"]
        guard open.waitForExistence(timeout: 20) else { XCTFail("\(name): no camera button"); return false }
        open.tap()
        allowIfAsked()
        let shutter = app.buttons["camera.shutter"]
        let started = Date()
        while !(shutter.exists && shutter.isEnabled) && Date().timeIntervalSince(started) < 30 {
            allowIfAsked()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        guard shutter.isEnabled else { XCTFail("\(name): the camera never got ready"); return false }
        return true
    }

    @MainActor
    private func choose(_ menu: String, _ value: String) {
        app.buttons[menu].tap()
        let v = app.buttons["\(menu).\(value)"]
        XCTAssertTrue(v.waitForExistence(timeout: 3), "no \(menu) \(value)")
        v.tap()
    }

    /// Long exposures (docs/PHOTO-MODE.md, "Long exposures"): 2 s to the end; 8 s stopped after 2.5 s; and a short
    /// exposure by hand, 1/250 at ISO 400.
    @MainActor
    func testLongExposures() {
        guard openOneCamera("long exposures") else { return }
        say("long exposures, open")
        choose("photo.shutterSpeed", "1/250")
        choose("photo.iso", "400")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        keep("1/250 at ISO 400, the picture")
        var last = app.buttons["photo.last"]
        app.buttons["camera.shutter"].tap()
        XCTAssertTrue(last.waitForExistence(timeout: 20), "1/250: no shot")
        say("1/250 at ISO 400, taken")
        // Both back to the camera's own, then 2 s alone (its ISO keeping the brightness).
        choose("photo.iso", "400")
        choose("photo.shutterSpeed", "2 s")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        for (name, stopAfter) in [("2 s", nil), ("8 s, stopped", 6)] as [(String, Double?)] {
            if name.hasPrefix("8") { choose("photo.shutterSpeed", "8 s") }
            let before = app.buttons["photo.last"].exists ? app.buttons["photo.last"].label : ""
            let pressed = Date()
            app.buttons["camera.shutter"].tap()
            let exposing = app.staticTexts["photo.exposing"]
            XCTAssertTrue(exposing.waitForExistence(timeout: 5), "\(name): no progress shown")
            var seen: [String] = []
            while exposing.exists && Date().timeIntervalSince(pressed) < 30 {
                if exposing.exists { seen.append(exposing.label) }
                if let s = stopAfter, Date().timeIntervalSince(pressed) > s, app.buttons["camera.shutter"].label.hasPrefix("Stop") {
                    keep("\(name), during")
                    app.buttons["camera.shutter"].tap()
                    print(String(format: "PHOTO %@: stopped at %.1f s", name, Date().timeIntervalSince(pressed)))
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            }
            print(String(format: "PHOTO %@: done after %.1f s; progress: %@", name, Date().timeIntervalSince(pressed),
                         Array(Set(seen)).sorted().joined(separator: " / ")))
            last = app.buttons["photo.last"]
            XCTAssertTrue(last.waitForExistence(timeout: 20), "\(name): no shot")
            _ = before
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            say("\(name), taken")
            keep("\(name), taken")
        }
        app.buttons["camera.close"].tap()
        app.terminate()
    }

    /// The picture in colour (Capture's StillMonitor; `-photo.colour YES`), kept as screenshots: as photo mode opens, after
    /// each change that opens the camera again (what covered it with black on 2026-12-24), after two depth photos one
    /// after the other, in a panorama and back. Each is also measured: a black picture fails the test.
    @MainActor
    func testThePictureInColour() {
        app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "NO", "-photo.threeCameras", "NO", "-photo.depth", "NO",
                               "-photo.series", "", "-photo.colour", ProcessInfo.processInfo.environment["TONALITE_PHONE_COLOUR"] ?? "YES"]
        app.launch()
        let open = app.buttons["camera.open"]
        guard open.waitForExistence(timeout: 20) else { return XCTFail("no camera button") }
        open.tap()
        ready("opened")
        for (name, chip) in [("Depth lit", "photo.depth"), ("Depth off", "photo.depth"), ("Panorama", "photo.panorama"),
                             ("back from Panorama", "photo.panorama"), ("Depth lit again", "photo.depth")] {
            app.buttons[chip].tap()
            ready(name)
        }
        for n in 1...2 {
            let pressed = Date()
            app.buttons["camera.shutter"].tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            keep("depth photo \(n), during")
            ready("after depth photo \(n)")
            print(String(format: "PHOTO depth photo %d: ready again after %.1f s", n, Date().timeIntervalSince(pressed)))
        }
        app.buttons["camera.close"].tap()
        app.terminate()
    }

    /// Waits for the shutter, then two seconds for the picture; keeps the screen and says how light its middle is.
    @MainActor
    private func ready(_ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let shutter = app.buttons["camera.shutter"]
        let started = Date()
        while !(shutter.exists && shutter.isEnabled) && Date().timeIntervalSince(started) < 30 {
            allowIfAsked()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        XCTAssertTrue(shutter.exists && shutter.isEnabled, "\(name): the camera never got ready")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let shot = app.screenshot()
        keep(name)
        let light = Self.light(shot.image)
        print(String(format: "PHOTO %@: the picture's middle is %.3f light, %.3f coloured", name, light.mean, light.colour))
        say(name)
        XCTAssertGreaterThan(light.mean, 0.004, "\(name): the picture is black")
    }

    /// The mean of the picture's middle, 0 to 1, and how far its colours are from grey.
    private static func light(_ image: UIImage) -> (mean: Double, colour: Double) {
        guard let cg = image.cgImage else { return (0, 0) }
        let (w, h) = (Double(cg.width), Double(cg.height))
        guard let part = cg.cropping(to: CGRect(x: w * 0.1, y: h * 0.32, width: w * 0.8, height: h * 0.12)) else { return (0, 0) }
        var px = [UInt8](repeating: 0, count: 40 * 20 * 4)
        px.withUnsafeMutableBytes { b in
            guard let c = CGContext(data: b.baseAddress, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            c.draw(part, in: CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        var mean = 0.0, colour = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let v = [Double(px[i]), Double(px[i + 1]), Double(px[i + 2])].map { $0 / 255 }
            mean += (v[0] + v[1] + v[2]) / 3
            colour += v.max()! - v.min()!
        }
        return (mean / 800, colour / 800)
    }

    /// Panoramas (docs/PANORAMA.md) with each lens: two frames where the phone lies (Auto off, the exposure held),
    /// Done, the merge; then a shot of three cameras merged. The folders stay in Documents/Shots, read on the Mac.
    @MainActor
    func testPanoramasAndMerges() {
        for lens in ["ultraWide", "main", "telephoto"] {
            let name = "panorama, \(lens)"
            app = XCUIApplication()
            app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "YES", "-photo.panorama.lens", lens,
                                   "-photo.panorama.auto", "NO", "-photo.panorama.hold", "YES", "-photo.panorama.vary", "NO"]
            app.launch()
            let open = app.buttons["camera.open"]
            XCTAssertTrue(open.waitForExistence(timeout: 20), "\(name): no camera button")
            open.tap()
            allowIfAsked()
            let shutter = app.buttons["camera.shutter"]
            let started = Date()
            while !(shutter.exists && shutter.isEnabled) && Date().timeIntervalSince(started) < 30 {
                allowIfAsked()
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            }
            guard shutter.isEnabled else { XCTFail("\(name): the camera never got ready"); continue }
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            say("\(name), open")
            let status = app.staticTexts["panorama.status"]
            for n in 1...2 {
                let pressed = Date()
                shutter.tap()
                while !status.label.hasPrefix("\(n) frame") && Date().timeIntervalSince(pressed) < 20 {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                }
                print(String(format: "PHOTO %@: frame %d after %.1f s (%@)", name, n, Date().timeIntervalSince(pressed), status.label))
            }
            keep("\(name), two frames")
            say("\(name), two frames")
            app.buttons["panorama.done"].tap()
            merge(name)
            app.buttons["camera.close"].tap()
            app.terminate()
        }
        // Three cameras, merged.
        app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "NO", "-photo.threeCameras", "YES", "-photo.depth", "NO"]
        app.launch()
        app.buttons["camera.open"].tap()
        allowIfAsked()
        let shutter = app.buttons["camera.shutter"]
        let started = Date()
        while !(shutter.exists && shutter.isEnabled) && Date().timeIntervalSince(started) < 30 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shutter.tap()
        XCTAssertTrue(app.buttons["photo.last"].waitForExistence(timeout: 30), "three cameras: no shot")
        merge("three cameras")
        app.buttons["camera.close"].tap()
        app.terminate()
    }

    /// Merge, waited for, its time printed.
    @MainActor
    private func merge(_ name: String) {
        let button = app.buttons["photo.merge"]
        guard button.waitForExistence(timeout: 10) else { return XCTFail("\(name): no Merge") }
        let pressed = Date()
        button.tap()
        // On its own screen, the camera off (WorkingScreen.swift); back to the camera after.
        let edit = app.buttons["working.edit"], failed = app.descendants(matching: .any)["working.failed"]
        var seen: [String] = []
        while !edit.exists && !failed.exists && Date().timeIntervalSince(pressed) < 300 {
            let m = app.descendants(matching: .any)["working.progress"]
            if m.exists { seen.append(m.label) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        let merged = edit.exists
        if app.buttons["working.camera"].exists { app.buttons["working.camera"].tap() }
        let last = app.buttons["photo.last"]
        _ = last.waitForExistence(timeout: 20)
        print(String(format: "PHOTO %@: merge after %.1f s; %@", name, Date().timeIntervalSince(pressed),
                     Array(Set(seen)).sorted().joined(separator: " / ")))
        say("\(name), merged")
        keep("\(name), merged")
        XCTAssertTrue(merged && last.label == "Open the merged photo", "\(name): no merge")
    }

    @MainActor
    func testThreeShots() {
        shot("main, depth", three: false, depth: true)
        shot("three cameras, depth", three: true, depth: true)
        shot("three cameras, no depth", three: true, depth: false)
    }
}
