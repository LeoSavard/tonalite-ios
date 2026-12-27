// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The style guide held over the app's sources, as web/scripts/style.test.mjs holds the web's (tonality-editor,
// docs/STYLE.md; here docs/UX-REVIEW.md): corners from the tokens, no pills behind words, one look for what is chosen.
// A size or a colour that is no token's is a decision: it is named below with whose it is, or the guide changes first.

import Foundation
import Testing

private let repo = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

/// Every source of the app's screens and the camera's, but the style files themselves: name, line, text.
private let lines: [(file: String, at: Int, text: String)] = ["App/Tonalite", "Packages/TonaliteKit/Sources/Capture"].flatMap { folder in
    let url = repo.appendingPathComponent(folder)
    return ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Style.swift" }
        .flatMap { file in
            ((try? String(contentsOf: file, encoding: .utf8)) ?? "").components(separatedBy: "\n").enumerated()
                .map { (file.lastPathComponent, $0.offset + 1, $0.element) }
        }
}

private func found(_ pattern: String, but allowed: (String, String) -> Bool = { _, _ in false }) -> [String] {
    lines.filter { $0.text.range(of: pattern, options: .regularExpression) != nil && !$0.text.trimmingCharacters(in: .whitespaces).hasPrefix("//")
        && !allowed($0.file, $0.text) }
        .map { "\($0.file):\($0.at): \($0.text.trimmingCharacters(in: .whitespaces))" }
}

@Suite("The style guide") struct StyleTests {
    @Test("There are sources to read") func sources() { #expect(lines.count > 20_000, "\(lines.count) lines") }

    @Test("Corners come from the tokens") func corners() {
        // The panorama's overview over the shutter ("a small dark squircle", the owner, 2026-12-24), the record button.
        let own = [("PhotoCamera.swift", "cornerRadius: 20"), ("CameraScreen.swift", "cornerRadius: 18")]
        let raw = found(#"cornerRadius: ([6-9]|[1-9][0-9])\b"#) { file, text in own.contains { $0.0 == file && text.contains($0.1) } }
        #expect(raw.isEmpty, "\(raw.joined(separator: "\n"))")
    }

    @Test("No pill stands behind words") func pills() {
        let pills = found(#"\.background\([^\n]*in: Capsule\(\)"#)
        #expect(pills.isEmpty, "\(pills.joined(separator: "\n"))")
    }

    @Test("What is chosen has one look, the one blue") func chosen() {
        let others = found(#"pickerStyle\(\.segmented\)"#) + found(#"\? Color\.fg : Color\.raised"#)
        #expect(others.isEmpty, "\(others.joined(separator: "\n"))")
    }

    @Test("An explanation on the screen is 15 words or fewer; the rest is behind an ⓘ") func words() {
        let long = lines.compactMap { line -> String? in
            guard let start = line.text.range(of: #"(Caption\(text: |Hint\()""#, options: .regularExpression) else { return nil }
            // To the string's closing quote; what is interpolated counts as a word.
            var words = "", depth = 0, escaped = false
            for c in line.text[start.upperBound...] {
                if escaped { escaped = false; if c == "(" { depth += 1; words += "x" }; continue }
                if c == "\\" { escaped = true; continue }
                if depth > 0 { if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }; continue }
                if c == "\"" { break }
                words.append(c)
            }
            let n = words.split(whereSeparator: \.isWhitespace).count
            return n > 15 ? "\(line.file):\(line.at): \(n) words: \(words)" : nil
        }
        #expect(long.isEmpty, "\(long.joined(separator: "\n"))")
    }
}
