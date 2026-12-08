// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Pairing with a real Tonalité server, end to end: a code made as the editor's Settings → Devices makes one, the link
// its QR code holds opened, the pairing confirmed, Settings → Your server ready, then unpaired, and gone from the
// server's list. Runs when TONALITE_SERVER names a server with the `devices` module behind HTTPS (or a stand-in proxy
// on this machine that says so: plain HTTP to loopback is allowed in debug builds only). `dev/crawl --server URL`.

import XCTest

final class Pairing: XCTestCase {
    @MainActor
    func testPairFromTheEditorsCode() async throws {
        guard let base = ProcessInfo.processInfo.environment["TONALITE_SERVER"].flatMap(URL.init(string:)) else {
            throw XCTSkip("no server given (dev/crawl --server URL)")
        }
        let code = try await Self.makeCode(base)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]

        let app = XCUIApplication()
        app.launch()
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "the link offers to pair")
        XCTAssertTrue(app.staticTexts["Pair with \(base.host() ?? "")?"].exists, "naming the server")
        keep(XCUIScreen.main.screenshot())
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 15), "paired, the sheet goes")

        // The same code again: used.
        app.open(link.url!)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["pair.error"].waitForExistence(timeout: 10), "a used code says so")
        app.buttons["Cancel"].tap()

        app.buttons["Settings"].tap()
        let status = app.staticTexts["server.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(10) { status.label.hasPrefix("Ready") }, "Settings → Your server: \(status.label)")
        keep(XCUIScreen.main.screenshot())
        let listed = try await Self.devices(base).count
        XCTAssertEqual(listed, 1, "the server lists the phone")

        app.buttons["server.unpair"].tap()
        XCTAssertTrue(app.buttons["server.pair"].waitForExistence(timeout: 10), "unpaired here")
        let left = try await Self.devices(base).count
        XCTAssertEqual(left, 0, "and removed there")
    }

    /// A screenshot kept even when the test passes.
    private func keep(_ shot: XCUIScreenshot) {
        let a = XCTAttachment(screenshot: shot)
        a.lifetime = .keepAlways
        add(a)
    }

    /// As the editor's Connect a phone: `POST /api/devices/pairings`.
    private static func makeCode(_ base: URL) async throws -> String {
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return try XCTUnwrap(answer?["code"] as? String, String(decoding: data, as: UTF8.self))
    }

    private static func devices(_ base: URL) async throws -> [Any] {
        let (data, _) = try await URLSession.shared.data(from: base.appending(path: "api/devices"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [Any])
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
