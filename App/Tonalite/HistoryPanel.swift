// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The photo's versions, as Tonalité's History panel shows them (tonality-editor, web/src/lib/ui/HistoryPanel.svelte):
// newest first, drawn as a tree — the line through the current version is the first lane, each branch (an older
// version edited again) gets a lane of its own, and a line joins each version to the one it was made from. Tap a
// version to open it; press and hold to see it in place of the edit; its menu compares the edit with it (hold the
// photo, or the split in View), names it, takes a section of it into the edit, or deletes what came after it. Above
// the versions, the look taken elsewhere (LookTools.swift), the snapshots (SnapshotsBar.swift) and the virtual copies
// (VirtualCopies.swift), as the web's History tool has them.

import Develop
import History
import SwiftUI

struct HistoryPanel: View {
    let model: EditorModel
    @State private var naming: History.Node?
    @State private var name = ""
    @State private var deleting: History.Node?
    @State private var panelWidth: CGFloat = 320

    private static let row: CGFloat = 52
    private static let laneStep: CGFloat = 14

    var body: some View {
        if let history = model.history {
            let graph = Graph(history)
            // Past a third of the panel the lanes draw closer together, so many branches keep the rows readable.
            let step = max(2, min(Self.laneStep, (panelWidth * 0.3 - Self.laneStep) / CGFloat(max(graph.lanes - 1, 1))))
            let graphWidth = Self.laneStep / 2 + CGFloat(max(graph.lanes - 1, 0)) * step + Self.laneStep / 2
            VStack(alignment: .leading, spacing: 4) {
                // The look taken elsewhere: copied, pasted, kept as presets.
                LookTools(model: model)
                    .padding(.bottom, 8)
                SnapshotsBar(model: model, history: history)
                    .padding(.bottom, 8)
                if model.offersCopies {
                    VirtualCopies(model: model)
                        .padding(.bottom, 8)
                }
                HStack {
                    Text("\(history.nodes.count) \(history.nodes.count == 1 ? "version" : "versions")")
                        .font(.caption).foregroundStyle(Color.fg2)
                    Spacer()
                    // As Tonalité's: the way back to the photo as shot, as a version like any other (undoable).
                    Button("Back to original") { model.open(version: History.original) }
                        .chip()
                        .disabled(history.head == History.original)
                }
                ZStack(alignment: .topLeading) {
                    tree(graph, history: history, step: step)
                        .frame(width: graphWidth, height: CGFloat(graph.rows.count) * Self.row)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    // Lazily: a long edit has hundreds of versions, each row a menu; built all at once they held the
                    // main thread for seconds (and VoiceOver's snapshot of them longer). Rows are one height, so the
                    // tree beside them stays in line.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(graph.rows) { node in
                            row(node, history: history)
                        }
                    }
                    .padding(.leading, graphWidth + 6)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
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

    /// The lines from each version to the one it was made from, and a dot for each: the current version's line
    /// brighter, a checkpoint hollow.
    private func tree(_ graph: Graph, history: History, step: CGFloat) -> some View {
        let row = Self.row
        let x = { (lane: Int) in Self.laneStep / 2 + CGFloat(lane) * step }
        let y = { (index: Int) in CGFloat(index) * row + row / 2 }
        return Canvas { context, _ in
            for (i, node) in graph.rows.enumerated() {
                guard let parent = node.parent, let j = graph.index[parent] else { continue }
                let (x1, y1, x2, y2) = (x(graph.lane[node.id] ?? 0), y(i), x(graph.lane[parent] ?? 0), y(j))
                var path = Path()
                path.move(to: CGPoint(x: x1, y: y1))
                if x1 == x2 {
                    path.addLine(to: CGPoint(x: x2, y: y2))
                } else {
                    path.addLine(to: CGPoint(x: x1, y: y2 - row / 2))
                    path.addCurve(
                        to: CGPoint(x: x2, y: y2), control1: CGPoint(x: x1, y: y2 - row / 4),
                        control2: CGPoint(x: x2, y: y2 - row / 4))
                }
                context.stroke(path, with: .color(graph.current.contains(node.id) ? Color.fg2 : Color.muted), lineWidth: 1.5)
            }
            for (i, node) in graph.rows.enumerated() {
                let head = node.id == history.head
                let r: CGFloat = head ? 6 : 5
                let dot = Path(ellipseIn: CGRect(x: x(graph.lane[node.id] ?? 0) - r, y: y(i) - r, width: 2 * r, height: 2 * r))
                if head {
                    context.fill(dot, with: .color(Color.fg))
                } else if node.kind == .auto {
                    context.fill(dot, with: .color(Color.panel))
                    context.stroke(dot, with: .color(Color.fg2), lineWidth: 1.5)
                } else {
                    context.fill(dot, with: .color(Color.fg2))
                }
            }
        }
    }

    private func row(_ node: History.Node, history: History) -> some View {
        let current = node.id == history.head
        let comparedHere = model.comparedWith == node.id
        let title = Self.title(node, in: history)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(node.label != nil || current ? .medium : .regular))
                        .foregroundStyle(Color.fg)
                        .lineLimit(1)
                    if current { tag("Current", filled: true) }
                    if comparedHere { tag("Comparing", filled: false) }
                }
                Text(detail(node, current: current))
                    .font(.caption)
                    .foregroundStyle(Color.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu {
                Button("Open", systemImage: "arrow.uturn.backward") { model.open(version: node.id) }
                    .disabled(current)
                Button(comparedHere ? "Stop comparing" : "Compare", systemImage: "rectangle.split.2x1") {
                    model.comparedWith = comparedHere ? nil : node.id
                }
                Button(node.label == nil ? "Name…" : "Rename…", systemImage: "tag") {
                    name = node.label ?? ""
                    naming = node
                }
                Menu("Use a section of it", systemImage: "square.on.square") {
                    ForEach(EditSection.allCases, id: \.self) { section in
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
        .frame(height: Self.row)
        .contentShape(Rectangle())
        .background(current ? Color.raised.opacity(0.6) : Color.clear, in: .rect(cornerRadius: 6))
        .onTapGesture { model.open(version: node.id) }
        .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 30) {
        } onPressingChanged: { pressing in
            model.compare(pressing && !current ? node.id : nil)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint("Opens this version. Press and hold to compare it with the edit.")
    }

    /// A version's name: its label, else what changed from the version before.
    static func title(_ node: History.Node, in history: History) -> String {
        let parent = node.parent.flatMap(history.node)
        return node.label ?? (parent.map { Setting.summary(from: $0.recipe, to: node.recipe) } ?? "Original")
    }

    private func tag(_ text: String, filled: Bool) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(filled ? Color.ground : Color.fg)
            .padding(.horizontal, 4)
            .background(filled ? Color.fg : Color.raised, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .fixedSize()
    }

    private func detail(_ node: History.Node, current: Bool) -> String {
        var parts: [String] = []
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

    /// The tree as the web lays it out: rows newest first; lanes from the original down, the current version's
    /// ancestry in the first one, each node's first child continuing its lane and the others branching.
    struct Graph {
        let rows: [History.Node]
        let index: [String: Int]
        let lane: [String: Int]
        let lanes: Int
        /// The current version and the versions it was made from.
        let current: Set<String>

        init(_ history: History) {
            let nodes = history.nodes
            let order = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
            var children: [String: [History.Node]] = [:]
            for n in nodes { if let p = n.parent { children[p, default: []].append(n) } }
            var current = Set<String>()
            var at = history.node(history.head)
            while let n = at {
                current.insert(n.id)
                at = n.parent.flatMap(history.node)
            }
            var lane: [String: Int] = [:]
            var lanes = 0
            var stack: [(History.Node, Int)] = []
            if let root = nodes.first(where: { $0.parent == nil }) {
                stack.append((root, 0))
                lanes = 1
            }
            while let (n, l) = stack.popLast() {
                lane[n.id] = l
                let kids = (children[n.id] ?? []).sorted {
                    let a = current.contains($0.id), b = current.contains($1.id)
                    return a != b ? a : (order[$0.id] ?? 0) < (order[$1.id] ?? 0)
                }
                for (i, k) in kids.enumerated() {
                    if i == 0 {
                        stack.append((k, l))
                    } else {
                        stack.append((k, lanes))
                        lanes += 1
                    }
                }
            }
            rows = nodes.reversed()
            index = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
            self.lane = lane
            self.lanes = lanes
            self.current = current
        }
    }
}
