// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The app's diary and the report made of it (Library's Diary.swift).

import Foundation
import Testing
@testable import Library

@Suite struct DiaryTests {
    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("diary-\(UUID().uuidString)")
    }

    @Test func aLineIsOnTheDiskAsSoonAsItIsSaid() throws {
        let d = Diary(folder: Self.folder())
        d.note("camera: opening the front camera", at: Date(timeIntervalSince1970: 0))
        // Read by another hand, as after a crash: no close, no flush asked.
        let text = try String(contentsOf: d.url, encoding: .utf8)
        #expect(text.hasSuffix(" camera: opening the front camera\n"))
        #expect(text.first?.isNumber == true)
        #expect(d.descriptor >= 0)
    }

    @Test func itGoesOnWhereItWasAfterTheAppStartsAgain() throws {
        let f = Self.folder()
        Diary(folder: f).note("first")
        let again = Diary(folder: f)
        again.note("second")
        let lines = again.text().split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix("first") && lines[1].hasSuffix("second"))
    }

    @Test func itStartsANewFileWhenLargeAndKeepsTheOneBefore() throws {
        let d = Diary(folder: Self.folder(), limit: 2_000)
        for k in 0..<100 { d.note("line \(k) " + String(repeating: "x", count: 40)) }
        let now = try Data(contentsOf: d.url).count, before = try Data(contentsOf: d.urlBefore).count
        #expect(now <= 2_200 && before <= 2_200 && before > 1_000)
        let text = d.text(last: 3_000)
        #expect(text.contains("line 99 "))
        #expect(text.hasPrefix("[… "))
        #expect(!text.contains("line 0 "))
    }

    @Test func aTailStartsAtALine() {
        let text = (0..<50).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let t = Report.tail(text, bytes: 40)
        let lines = t.split(separator: "\n")
        #expect(lines[0].hasPrefix("[… "))
        #expect(lines[1].hasPrefix("line ") && lines.last == "line 49")
        #expect(Report.tail("short\n", bytes: 40) == "short\n")
    }

    @Test func theEndsOfALongTextAreKept() {
        let text = (0..<1000).map { "event \($0)" }.joined(separator: "\n") + "\n"
        let e = Report.ends(text, head: 60, tail: 60)
        #expect(e.hasPrefix("event 0\nevent 1\n"))
        #expect(e.hasSuffix("event 999\n"))
        #expect(e.contains("left out"))
        #expect(!e.contains("event 500\n"))
        #expect(Report.ends("a\nb\n", head: 60, tail: 60) == "a\nb\n")
    }

    @Test func theReportHasItsFactsItsPartsAndNoSecret() {
        let r = Report.text(facts: [("Build", "Version 0.9 (41)"), ("Phone", "iPhone18,1, iOS 26.2")],
                            parts: [Report.Part("The diary", "sent to https://example.invalid with tok-12345\n"), Report.Part("Nothing", "")],
                            secrets: ["example.invalid", "tok-12345", ""])
        #expect(r.hasPrefix("Tonalité for iPhone: a report of a problem."))
        #expect(r.contains("Build: Version 0.9 (41)\n"))
        #expect(r.contains("======== The diary ========\nsent to https://[removed] with [removed]\n"))
        #expect(!r.contains("Nothing"))
        #expect(!r.contains("example.invalid") && !r.contains("tok-12345"))
    }
}

/// A report names no headphones or microphone: their kind alone (the owner's report of 2026-12-28 named theirs).
@Test func aReportNamesNoSoundDevice() {
    let said = """
    10:00 microphone: Ana's Lavalier asked for; from Ana's Lavalier (USBAudio, 1 channels) to Ana’s AirPods Pro (BluetoothA2DPOutput, 2 channels), 48000 Hz, 1 in
    10:01 sound: from iPhone Microphone (MicrophoneBuiltIn, 2 channels) to Ana’s AirPods Pro (BluetoothA2DPOutput, 2 channels), 48000 Hz, 2 in
    10:02 sound: Ana's Lavalier disconnected: recording iPhone Microphone
    10:03 microphone: iOS's choice asked for; from nothing to nothing, 48000 Hz, 0 in
    {"from":"Ana's Lavalier","hostTime":12.5,"kind":"microphone","t":3.1,"to":"the phone's own","why":"silent"}
    {"kind":"say","t":1,"text":"front camera: 4224×3024 'btp2' at 60 fps"}
    """
    let out = Report.text(facts: [], parts: [.init("The diary", said)])
    #expect(!out.contains("Ana") && !out.contains("Lavalier") && !out.contains("AirPods"))
    #expect(out.contains("(BluetoothA2DPOutput, 2 channels)") && out.contains("(USBAudio, 1 channels)") && out.contains("48000 Hz, 1 in"))
    #expect(out.contains("microphone: iOS's choice asked for; from nothing to nothing"))
    #expect(out.contains("\"why\":\"silent\"") && out.contains("front camera: 4224×3024 'btp2' at 60 fps"))
}
