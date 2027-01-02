// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What a camera setting does, said over the picture once it is set and its menu closed, once each since the app opened, and
// gone by itself (the owner, 2026-12-26: "a temporary message displayed over the viewport after the menu has been closed,
// after a setting has been selected for the first time since the app has been opened"). It was a paragraph at the foot of the
// menu, in the way of whoever knew it already. For the video camera and photo mode.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import SwiftUI
#endif

/// One setting as it is set now, and what it does.
public struct SettingNote: Equatable, Identifiable, Sendable {
    /// The setting with its value (`waveform.rgb`): another value is another choice.
    public let id: String
    /// What the note explains, said once whatever the value (`waveform`).
    public let topic: String
    public let name: String
    public let words: String

    public init(_ id: String, topic: String? = nil, _ name: String, _ words: String) {
        (self.id, self.topic, self.name, self.words) = (id, topic ?? id, name, words)
    }

    /// How long the notes stay: long enough to be read, at three words a second, and never under four seconds.
    public static func seconds(_ notes: [SettingNote]) -> Double {
        let words = notes.reduce(0) { $0 + ($1.name + " " + $1.words).split(separator: " ").count }
        return min(max(Double(words) / 3 + 1, 4), 12)
    }
}

/// Which notes to say: what is set as a menu closes that was not as it opened, and has not been said since the app opened.
public struct SettingNotes: Sendable {
    /// The topics said since the app opened, for both cameras.
    @MainActor public static var said: Set<String> = []
    private var before: Set<String>?

    public init() {}

    public mutating func menuOpened(_ now: [SettingNote]) {
        // From one menu straight to another is one visit.
        if before == nil { before = Set(now.map(\.id)) }
    }

    /// The notes to show now, `said` then holding them too.
    public mutating func menuClosed(_ now: [SettingNote], said: inout Set<String>) -> [SettingNote] {
        guard let before else { return [] }
        self.before = nil
        var new: [SettingNote] = []
        for note in now where !before.contains(note.id) && !said.contains(note.topic) {
            said.insert(note.topic)
            new.append(note)
        }
        return new
    }
}

#if os(iOS)
extension View {
    /// Shows over this view's foot what the settings chosen in a menu do, once it is closed. `open`: a menu is; `now`: what
    /// is set, with what it does.
    /// `say`: notes to show at once, whatever was said before, each time they change (what is held from the last time).
    public func settingNotes(open: Bool, now: @escaping () -> [SettingNote], say: [SettingNote] = [], inset: CGFloat = 8) -> some View {
        modifier(SettingNotesOverlay(open: open, now: now, say: say, inset: inset))
    }
}

private struct SettingNotesOverlay: ViewModifier {
    let open: Bool
    let now: () -> [SettingNote]
    let say: [SettingNote]
    let inset: CGFloat
    @State private var notes = SettingNotes()
    @State private var shown: [SettingNote] = []

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if !shown.isEmpty, !open {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(shown) { n in
                            Text("\(Text(n.name).fontWeight(.semibold).foregroundStyle(Color.fg)): \(n.words)")
                                .font(.footnote).foregroundStyle(Color.fg2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                    .overPicture()
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 12).padding(.bottom, inset)
                    // The picture under it is still tapped to focus.
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .combine)
                    .identified("camera.note")
                    .transition(.opacity)
                }
            }
            .onChange(of: say) { _, new in
                guard !new.isEmpty, !open else { return }
                withAnimation(.easeOut(duration: 0.2)) { shown = new }
                AccessibilityNotification.Announcement(new.map { "\($0.name): \($0.words)" }.joined(separator: " ")).post()
            }
            .onChange(of: open) { _, open in
                if open {
                    shown = []
                    notes.menuOpened(now())
                } else {
                    let new = notes.menuClosed(now(), said: &SettingNotes.said)
                    guard !new.isEmpty else { return }
                    withAnimation(.easeOut(duration: 0.2)) { shown = new }
                    AccessibilityNotification.Announcement(new.map { "\($0.name): \($0.words)" }.joined(separator: " ")).post()
                }
            }
            .task(id: shown) {
                guard !shown.isEmpty else { return }
                try? await Task.sleep(for: .seconds(SettingNote.seconds(shown)))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.4)) { shown = [] }
            }
    }
}
#endif
#endif
