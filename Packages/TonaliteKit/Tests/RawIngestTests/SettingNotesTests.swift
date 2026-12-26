// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Which of a camera's settings are explained as a menu closes (Capture's SettingNotes): what was just set, once each.

#if canImport(Metal)
import Capture
import Testing

@Suite("What a camera setting does, said once")
struct SettingNotesTests {
    static let auto = SettingNote("focus.auto", "Auto focus", "tap to focus.")
    static func wave(_ kind: String) -> SettingNote { SettingNote("waveform.\(kind)", topic: "waveform", "Waveform", "in stops.") }
    static let zebras = SettingNote("zebras", "Zebras", "stripes.")

    @Test("What a menu set is said as it closes, and never again; what was set already is not")
    func once() {
        var notes = SettingNotes(), said: Set<String> = []
        notes.menuOpened([Self.auto])
        #expect(notes.menuClosed([Self.auto, Self.zebras], said: &said) == [Self.zebras])
        // Off and on again: known by now.
        notes.menuOpened([Self.auto, Self.zebras])
        #expect(notes.menuClosed([Self.auto], said: &said).isEmpty)
        notes.menuOpened([Self.auto])
        #expect(notes.menuClosed([Self.auto, Self.zebras], said: &said).isEmpty)
    }

    @Test("Another value is a choice of its own, explained once for them all")
    func values() {
        var notes = SettingNotes(), said: Set<String> = []
        notes.menuOpened([Self.wave("luma")])
        #expect(notes.menuClosed([Self.wave("rgb")], said: &said) == [Self.wave("rgb")])
        notes.menuOpened([Self.wave("rgb")])
        #expect(notes.menuClosed([Self.wave("parade")], said: &said).isEmpty)
    }

    @Test("A menu looked at and closed says nothing, tried and put back neither; from one menu to the next is one visit")
    func nothing() {
        var notes = SettingNotes(), said: Set<String> = []
        notes.menuOpened([Self.auto])
        #expect(notes.menuClosed([Self.auto], said: &said).isEmpty && said.isEmpty)
        #expect(notes.menuClosed([Self.zebras], said: &said).isEmpty, "closed without having been open")
        notes.menuOpened([])
        notes.menuOpened([Self.zebras])
        #expect(notes.menuClosed([Self.zebras], said: &said) == [Self.zebras])
    }

    @Test("They stay long enough to be read, between 4 and 12 seconds")
    func time() {
        #expect(SettingNote.seconds([Self.auto]) == 4)
        let long = SettingNote("a", "A", Array(repeating: "word", count: 20).joined(separator: " "))
        #expect(SettingNote.seconds([long]) == 8)
        #expect(SettingNote.seconds([long, long, long]) == 12)
    }
}
#endif
