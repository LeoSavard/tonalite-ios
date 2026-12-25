// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline's history, as the photo editor's (the owner, 2026-12-16: "We already have a good and light history tool,
// reuse as much of that for the video editor side"): the same tree (VersionTreeList, VersionTree<Project>), each
// version named by what changed ("Clip 2 trimmed", History's TimelineStep), opened, named or the later ones deleted
// from its ⋯ or by pressing and holding it. Versions that came from your server say so. The web's timeline page keeps
// its versions on the server (tonality-editor docs/UI.md, "A timeline version's name").

import Cut
import History
import SwiftUI

struct TimelineHistorySheet: View {
    let model: VideoModel
    @State private var library = VideoLibrary.shared
    @State private var naming: VersionTree<Project>.Node?
    @State private var name = ""
    @State private var deleting: VersionTree<Project>.Node?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let history = library.history(model.project.id)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(history.nodes.count) \(history.nodes.count == 1 ? "version" : "versions")")
                        .font(.caption).foregroundStyle(Color.fg2)
                    VersionTreeList(
                        history: history,
                        title: { Self.title($0, in: history) },
                        detail: { Self.detail($0) },
                        open: { model.openVersion($0) },
                        actions: { node in menu(node, history: history) })
                }
                .padding(16)
            }
            .background(Color.ground)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(Color.fg) } }
            .alert("Name this version", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("Name", text: $name)
                Button("Save") { if let naming { library.labelVersion(model.project.id, node: naming.id, name) } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Delete the later versions?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete \(deleting.map { history.after($0.id).count } ?? 0) versions", role: .destructive) {
                    if let deleting { model.deleteVersions(after: deleting.id) }
                }
            } message: {
                Text("Every version after this one goes, on every branch, and this one opens. It can't be undone.")
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func menu(_ node: VersionTree<Project>.Node, history: VersionTree<Project>) -> some View {
        let current = node.id == history.head
        Button("Open", systemImage: "arrow.uturn.backward") { model.openVersion(node.id) }
            .disabled(current)
        Button(node.label == nil ? "Name…" : "Rename…", systemImage: "tag") {
            name = node.label ?? ""
            naming = node
        }
        Button("Delete later versions…", systemImage: "trash", role: .destructive) { deleting = node }
            .disabled(history.after(node.id).isEmpty)
    }

    /// A version's name: its label, else what changed from the version before, else the empty timeline.
    static func title(_ node: VersionTree<Project>.Node, in history: VersionTree<Project>) -> String {
        if let label = node.label { return label }
        guard let parent = node.parent.flatMap(history.node) else { return "Empty timeline" }
        return TimelineStep.summary(from: parent.recipe, to: node.recipe)
    }

    static func detail(_ node: VersionTree<Project>.Node) -> String {
        var parts = [node.updated.formatted(.relative(presentation: .named))]
        switch node.kind {
        case .original: break
        case .imported: parts.append("As it was")
        case .save: parts.append(node.session == VideoLibrary.fromServerSession ? "From another device" : "Saved")
        case .auto: parts.append("Checkpoint")
        }
        if node.label != nil { parts.append("Named") }
        return parts.joined(separator: " · ")
    }
}
