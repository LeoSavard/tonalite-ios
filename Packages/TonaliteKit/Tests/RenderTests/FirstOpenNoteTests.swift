// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The note on the first photo opened with each build (Decode's FirstOpenNote): shown for a RAW while its kernels are
// not made and the build is not recorded; not after it is; again for another build.

import Decode
import Foundation
import Testing

@Suite("The note on the first open")
struct FirstOpenNoteTests {
    let suite = "first-open-\(UUID())"

    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: suite))
    }

    @Test func shownForABuildNotYetRecorded() throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let note = FirstOpenNote(build: "Version 0.3.0 (20)", defaults: defaults)
        #expect(note.shows(raw: true, kernelsReady: false))
    }

    @Test func notShownOnceRecorded() throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let note = FirstOpenNote(build: "Version 0.3.0 (20)", defaults: defaults)
        note.record()
        #expect(!note.shows(raw: true, kernelsReady: false))
        // Another launch of the same build reads the same.
        #expect(!FirstOpenNote(build: "Version 0.3.0 (20)", defaults: defaults).shows(raw: true, kernelsReady: false))
    }

    @Test func shownAgainForANewBuild() throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        FirstOpenNote(build: "Version 0.3.0 (20)", defaults: defaults).record()
        #expect(FirstOpenNote(build: "Version 0.3.1 (21)", defaults: defaults).shows(raw: true, kernelsReady: false))
    }

    /// A JPEG or HEIC runs no kernels, and kernels made earlier in this launch need no compiling: neither waits.
    @Test func notShownWhereNothingCompiles() throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let note = FirstOpenNote(build: "Version 0.3.0 (20)", defaults: defaults)
        #expect(!note.shows(raw: false, kernelsReady: false))
        #expect(!note.shows(raw: true, kernelsReady: true))
    }

    @Test func theOwnersWords() {
        #expect(FirstOpenNote.text == "The first time opening a photo is longer. It will be faster every time after.")
    }
}
