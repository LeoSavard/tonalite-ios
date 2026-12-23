// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The app's credits (App/Tonalite/Resources/credits.json, shown by CreditsView.swift) can't drift from what the app
// ships: every licence other than the app's own named in a shipped source, every font, model and Swift package is
// credited; a licence that asks for its text to go with the app has it; the texts are NOTICE's; NOTICE and LICENSE
// are bundled as they are; and the hash is the one Tonalité's web/scripts/credits.mjs would make of the list. After a
// change that is meant, TONALITE_CREDITS_WRITE=1 copies NOTICE and LICENSE into the bundle and writes the new hash.

import Foundation
@testable import Server
import Testing

/// The repository, from this file's place in it.
private let repo = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
private let resources = repo.appendingPathComponent("App/Tonalite/Resources")
private let listURL = resources.appendingPathComponent("credits.json")
private let writing = ProcessInfo.processInfo.environment["TONALITE_CREDITS_WRITE"] == "1"

/// What the app is built from: the app's own sources and the package's (the tests, dev tools and the Lab are not
/// shipped in the App Store's app).
private let shipped = ["App/Tonalite", "Packages/TonaliteKit/Sources"]
/// The package's targets that are commands for a Mac, not linked into the app.
private let notShipped = ["Packages/TonaliteKit/Sources/evidence-check", "Packages/TonaliteKit/Sources/raw-unpack",
                          "Packages/TonaliteKit/Sources/take-develop"]

private func list() throws -> Credits { try Credits(json: Data(contentsOf: listURL)) }

private func text(_ path: String) throws -> String { try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8) }

/// Every shipped file, as a path from the repository.
private func shippedFiles() -> [String] {
    var out: [String] = []
    for dir in shipped {
        let base = repo.appendingPathComponent(dir)
        guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
        for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let path = String(url.standardizedFileURL.path.dropFirst(repo.standardizedFileURL.path.count + 1))
            if notShipped.contains(where: { path.hasPrefix($0 + "/") }) { continue }
            out.append(path)
        }
    }
    return out.sorted()
}

/// Spaces and line breaks made one space: a text kept indented in NOTICE is the same text.
private func words(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

/// Licences whose text must go with the app's binary (BSD, MIT, ISC, Zlib: "reproduce the above copyright notice…";
/// the OFL: "…this license" with the font). Apache-2.0's is the app's own LICENSE, bundled.
private func needsText(_ licence: String) -> Bool {
    ["BSD", "MIT", "ISC", "Zlib", "OFL"].contains { licence.contains($0) }
}

/// The licence ids of an SPDX expression, up to where the line goes on in words ("Apache-2.0. Part of …").
private func spdx(_ expression: String) -> [String] {
    var ids: [String] = []
    for token in expression.components(separatedBy: CharacterSet(charactersIn: " ()")) where !token.isEmpty {
        if ["AND", "OR", "WITH"].contains(token) { continue }
        let id = token.hasSuffix(".") ? String(token.dropLast()) : token
        guard id.range(of: #"^[A-Za-z0-9.+-]+$"#, options: .regularExpression) != nil else { break }
        ids.append(id)
        if token.hasSuffix(".") { break }
    }
    return ids
}

@Test func theHashIsTheOneTheWebWouldMake() throws {
    // A vector of the web's own formula (Python's json.dumps(…, separators=(',', ':'), ensure_ascii=False), which
    // writes what JSON.stringify does here; checked against the server's list of 2026-12-22, 46c0befd0a9802ed).
    let small = Credits(hash: "", app: .init(name: "T", by: "b", line: "l", url: "u", licence: "Apache-2.0"),
                        groups: ["Colour"], projects: [
                            .init(id: "a", name: "Tonalité’s \"one\"\n", group: "Colour", by: "b", licence: "MIT", url: "u", what: "w"),
                        ], rust: [.init(name: "c", version: "1", licence: "MIT OR Apache-2.0", url: "u")], npm: nil)
    #expect(small.computedHash == "ee6ee8b4fdeac96a")

    let credits = try list()
    if writing, credits.hash != credits.computedHash {
        let old = try String(contentsOf: listURL, encoding: .utf8)
        try old.replacingOccurrences(of: "\"hash\": \"\(credits.hash)\"", with: "\"hash\": \"\(credits.computedHash)\"")
            .write(to: listURL, atomically: true, encoding: .utf8)
    }
    #expect(try list().hash == credits.computedHash,
            "who or what is credited changed: run with TONALITE_CREDITS_WRITE=1 to write the new hash, and the list shows again at start")
}

@Test func theListIsWellFormed() throws {
    let credits = try list()
    #expect(credits.groups == ["Imaging", "Video", "Machine learning", "Colour", "Web", "Fonts", "Tools"])
    #expect(Set(credits.projects.map(\.id)).count == credits.projects.count)
    for p in credits.projects {
        #expect(credits.groups.contains(p.group), "\(p.id): group \(p.group)")
        #expect(!p.what.isEmpty && !p.by.isEmpty && p.url.hasPrefix("https://"), "\(p.id)")
        if needsText(p.licence) && p.tool != true {
            #expect(!(p.text ?? "").isEmpty, "\(p.id) is under \(p.licence), whose text must go with the app")
        }
    }
    #expect(credits.app.licence == "Apache-2.0" && credits.app.url == "https://github.com/LeoSavard/tonalite-ios")
}

/// NOTICE and LICENSE in the app's bundle, as they are; each licence text in the list is NOTICE's (or the font's own
/// beside it), so there is one text to keep.
@Test func theTextsAreTheRepositorysOwn() throws {
    for name in ["NOTICE", "LICENSE"] {
        let bundled = resources.appendingPathComponent("\(name).txt")
        let source = try text(name)
        if writing { try source.write(to: bundled, atomically: true, encoding: .utf8) }
        #expect(try String(contentsOf: bundled, encoding: .utf8) == source,
                "App/Tonalite/Resources/\(name).txt differs from \(name): run with TONALITE_CREDITS_WRITE=1")
    }
    let notice = words(try text("NOTICE"))
    for p in try list().projects {
        guard let t = p.text else { continue }
        if p.licence == "OFL-1.1" {
            let ofl = shippedFiles().filter { $0.hasSuffix("/OFL.txt") }
            #expect(try ofl.contains { try text($0) == t }, "\(p.id)'s text is not the OFL.txt beside its font")
        } else {
            // Its copyright line, then the licence: both in NOTICE.
            let paragraphs = t.components(separatedBy: "\n\n")
            let holder = paragraphs[0].replacingOccurrences(of: "Copyright ", with: "")
            #expect(paragraphs[0].hasPrefix("Copyright ") && notice.contains(words(holder)), "\(p.id): its copyright line is not NOTICE's")
            #expect(notice.contains(words(paragraphs.dropFirst().joined(separator: "\n\n"))), "\(p.id)'s licence text is not NOTICE's")
        }
        #expect(notice.contains(p.name), "\(p.id) is not in NOTICE")
    }
}

/// What the app ships, against the list: Swift packages, licences named in sources, fonts, models, and the works the
/// sources say they come from.
@Test func everythingShippedIsCredited() throws {
    let credits = try list()
    let ids = Set(credits.projects.map(\.id))
    let shippedLicences = credits.projects.filter { $0.tool != true }.map(\.licence)

    // No Swift package but the app's own: one added must be credited here (and its licence allowed by CLAUDE.md).
    let manifest = try text("Packages/TonaliteKit/Package.swift")
    #expect(!manifest.contains(".package("), "a Swift package dependency: credit it in credits.json and NOTICE, then update this test")
    let project = try text("App/Tonalite.xcodeproj/project.pbxproj")
    #expect(!project.contains("XCRemoteSwiftPackageReference"), "a Swift package in the Xcode project: credit it")

    let files = shippedFiles()
    #expect(files.count > 100, "the walk found \(files.count) files: is the repository where it is expected?")
    for path in files {
        let ext = (path as NSString).pathExtension.lowercased()
        // Fonts and models: each its own work.
        if ["ttf", "otf", "ttc", "woff", "woff2"].contains(ext) {
            #expect(credits.projects.contains { $0.group == "Fonts" && $0.licence == "OFL-1.1" }, "\(path): a font not credited")
            #expect(files.contains((path as NSString).deletingLastPathComponent + "/OFL.txt"), "\(path): no licence beside it")
        }
        #expect(!["mlmodel", "mlpackage", "mlmodelc", "onnx", "tflite", "cube", "3dl", "icc", "icm"].contains(ext),
                "\(path): a model, LUT or profile shipped: credit it (Machine learning / Colour) and teach this test")
        guard ["swift", "metal", "json", "plist", "xcprivacy", "txt", "h"].contains(ext),
              let contents = try? text(path) else { continue }
        // Every SPDX licence named other than the app's own is a credited one's.
        for line in contents.split(separator: "\n").prefix(3) where line.contains("SPDX-License-Identifier:") {
            for id in spdx(line.components(separatedBy: "SPDX-License-Identifier:")[1]) where id != "Apache-2.0" {
                #expect(shippedLicences.contains { $0.contains(id) }, "\(path): \(id) is not the licence of any credited project")
            }
        }
        // The works sources say they come from.
        for (marker, id) in [("vkdt", "vkdt"), ("colour-science", "colour-science"), ("ACES", "aces"),
                             ("Inter Display", "inter"), ("translated by naga", "naga"), ("OKLab", "oklab"),
                             ("Jakob", "jakob-hanika"), ("tonality-nle", "tonality-nle"), ("tonality-editor", "tonality-editor")]
        where contents.contains(marker) {
            #expect(ids.contains(id), "\(path) names \(marker), not credited as \(id)")
        }
    }
}
