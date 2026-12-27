// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A shared timeline changed both here and on another device: the settings changed both ways, each kept from this
// iPhone or the other device, then saved as the next version (TimelineSync.resolve; docs/VIDEO-EDITOR.md, "Shared with
// your server"; tonality-editor docs/UI.md, "Conflicts on a timeline"). Each clash is named as the web's timeline page
// names it (web/src/routes/videos/timelines/[id]/+page.svelte, `clashed`), a clip by its place in this iPhone's
// storyline (ServerTimelineState.Conflict.name). No web counterpart for the choice: the web keeps the tab's version and
// puts the other in History.

import Server
import SwiftUI

/// A timeline changed both here and on another device (TimelineSync's conflict): each setting changed both ways, the
/// other device's or this iPhone's, then kept as the next version on your server.
struct ConflictTimelineSheet: View {
    let id: String
    let conflict: ServerTimelineState.Conflict
    @State private var theirs: Set<String> = []
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    let project = VideoLibrary.shared.project(id)
                    ForEach(conflict.settings, id: \.path) { s in
                        Picker(ServerTimelineState.Conflict.name(s.path, in: project), selection: Binding(
                            get: { theirs.contains(s.path) },
                            set: { if $0 { theirs.insert(s.path) } else { theirs.remove(s.path) } })) {
                            Text("This iPhone’s").tag(false)
                            Text("The other device’s").tag(true)
                        }
                        .identified("conflict.\(s.path)")
                    }
                } footer: {
                    Text("These were changed here and on another device since this iPhone last saw the timeline. What you choose is kept on your server as the next version; both versions stay in its history.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Changed in two places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() }.tint(Color.fg) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Keeping…" : "Keep") {
                        saving = true
                        Task {
                            await TimelineSync.shared.resolve(id, theirs: theirs)
                            dismiss()
                        }
                    }
                    .disabled(saving)
                        .tint(Color.fg)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
