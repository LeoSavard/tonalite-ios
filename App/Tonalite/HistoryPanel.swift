// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The photo's versions, as Tonalité's History panel shows them (tonality-editor, web/src/lib/ui/HistoryPanel.svelte):
// newest first, each branch in a lane of its own. Tap a version to open it; press and hold to see it in place of the
// edit; its menu names it, takes a section of it into the edit, or deletes what came after it.

import Develop
import History
import SwiftUI

struct HistoryPanel: View {
    let model: EditorModel
    @State private var naming: History.Node?
    @State private var name = ""
    @State private var deleting: History.Node?

    var body: some View {
        if let history = model.history {
            let lanes = Self.lanes(history)
            let width = CGFloat((lanes.values.max() ?? 0) + 1) * 14
            VStack(alignment: .leading, spacing: 0) {
                // As Tonalité's: the way back to the photo as shot, as a version like any other (undoable).
                Button("Back to original") { model.open(version: History.original) }
                    .chip()
                    .disabled(history.head == History.original)
                    .padding(.bottom, 4)
                ForEach(history.nodes.reversed()) { node in
                    row(node, history: history, lane: lanes[node.id] ?? 0, laneWidth: width)
                }
            }
            .alert("Name this version", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("Name", text: $name)
                Button("Save") {
                    if let naming { model.setLabel(naming.id, name) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Delete the later versions?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete \(deleting.map { history.after($0.id).count } ?? 0) versions", role: .destructive) {
                    if let deleting { model.deleteAfter(deleting.id) }
                }
            } message: {
                Text("Every version after this one goes, on every branch, and this one opens. It can't be undone.")
            }
        }
    }

    private func row(_ node: History.Node, history: History, lane: Int, laneWidth: CGFloat) -> some View {
        let current = node.id == history.head
        let parent = node.parent.flatMap(history.node)
        let title = node.label ?? (parent.map { Setting.summary(from: $0.recipe, to: node.recipe) } ?? "Original")
        return HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                Color.clear
                Circle()
                    .fill(current ? Color.pick : node.label != nil ? Color.fg : Color.fg2)
                    .frame(width: current ? 11 : 8, height: current ? 11 : 8)
                    .offset(x: CGFloat(lane) * 14 + (current ? 0 : 1.5))
            }
            .frame(width: laneWidth, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(node.label != nil ? .medium : .regular))
                    .foregroundStyle(current ? Color.fg : Color.fg2)
                    .lineLimit(1)
                Text(detail(node, current: current))
                    .font(.caption)
                    .foregroundStyle(Color.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu {
                Button("Open", systemImage: "arrow.uturn.backward") { model.open(version: node.id) }
                    .disabled(current)
                Button(node.label == nil ? "Name…" : "Rename…", systemImage: "tag") {
                    name = node.label ?? ""
                    naming = node
                }
                Menu("Use a section of it", systemImage: "square.on.square") {
                    ForEach(VersionSection.allCases, id: \.self) { section in
                        Button(section.label) { model.use(section, from: node.id) }
                    }
                }
                .disabled(current)
                Button("Delete later versions…", systemImage: "trash", role: .destructive) { deleting = node }
                    .disabled(history.after(node.id).isEmpty)
            } label: {
                Label("Version", systemImage: "ellipsis")
            }
            .controlButton(.quiet)
        }
        .contentShape(Rectangle())
        .background(current ? Color.pickGround.opacity(0.6) : Color.clear, in: .rect(cornerRadius: 6))
        .onTapGesture { model.open(version: node.id) }
        .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 30) {
        } onPressingChanged: { pressing in
            model.compare(pressing && !current ? node.id : nil)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint("Opens this version. Press and hold to compare it with the edit.")
    }

    private func detail(_ node: History.Node, current: Bool) -> String {
        var parts: [String] = []
        if current { parts.append("Current") }
        parts.append(node.updated.formatted(.relative(presentation: .named)))
        switch node.kind {
        case .original: break
        case .imported: parts.append("From Photos")
        case .save: parts.append("Saved")
        case .auto: parts.append("Checkpoint")
        }
        if node.exported { parts.append("In Photos") }
        return parts.joined(separator: " · ")
    }

    /// Each node's lane: a first child stays in its parent's; every later child starts the next free lane.
    static func lanes(_ history: History) -> [String: Int] {
        var lane: [String: Int] = [:]
        var next = 0
        var seenChild: Set<String> = []
        for n in history.nodes {
            if let p = n.parent {
                if seenChild.insert(p).inserted {
                    lane[n.id] = lane[p] ?? 0
                } else {
                    next += 1
                    lane[n.id] = next
                }
            } else {
                lane[n.id] = 0
            }
        }
        return lane
    }
}
