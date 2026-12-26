// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A history's versions as a tree, as Tonalité's History panel draws them (tonality-editor, web/src/lib/ui/
// HistoryPanel.svelte): newest first, the line through the current version the first lane, each branch a lane of its
// own, a line from each version to the one it was made from. A tap opens a version; its ⋯, or pressing and holding it,
// opens what is done with it. One view for a photo's history (HistoryPanel.swift) and a timeline's
// (TimelineHistory.swift), the owner's ask (2026-12-16): the video editor reuses the photo editor's history.

import History
import SwiftUI

struct VersionTreeList<Document: HistoryDocument, Actions: View>: View {
    let history: VersionTree<Document>
    /// A version's name.
    let title: (VersionTree<Document>.Node) -> String
    /// Its line under the name: when, what kind.
    let detail: (VersionTree<Document>.Node) -> String
    /// Tags beside the name besides "Current" (a photo's "Comparing").
    var tags: (VersionTree<Document>.Node) -> [String] = { _ in [] }
    let open: (String) -> Void
    @ViewBuilder let actions: (VersionTree<Document>.Node) -> Actions

    @State private var width: CGFloat = 320

    private static var row: CGFloat { 52 }
    private static var laneStep: CGFloat { 14 }

    var body: some View {
        let graph = VersionGraph(history)
        // Past a third of the width the lanes draw closer together, so many branches keep the rows readable.
        let step = max(2, min(Self.laneStep, (width * 0.3 - Self.laneStep) / CGFloat(max(graph.lanes - 1, 1))))
        let graphWidth = Self.laneStep / 2 + CGFloat(max(graph.lanes - 1, 0)) * step + Self.laneStep / 2
        ZStack(alignment: .topLeading) {
            tree(graph, step: step)
                .frame(width: graphWidth, height: CGFloat(graph.rows.count) * Self.row)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            // Lazily: a long history has hundreds of versions, each row a menu; built all at once they held the main
            // thread for seconds (and VoiceOver's snapshot of them longer). Rows are one height, so the tree beside
            // them stays in line.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(graph.rows) { node in row(node) }
            }
            .padding(.leading, graphWidth + 6)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// The lines from each version to the one it was made from, and a dot for each: the current version's line
    /// brighter, a checkpoint hollow.
    private func tree(_ graph: VersionGraph<Document>, step: CGFloat) -> some View {
        let row = Self.row
        let x = { (lane: Int) in Self.laneStep / 2 + CGFloat(lane) * step }
        let y = { (index: Int) in CGFloat(index) * row + row / 2 }
        let head = history.head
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
                let isHead = node.id == head
                let r: CGFloat = isHead ? 6 : 5
                let dot = Path(ellipseIn: CGRect(x: x(graph.lane[node.id] ?? 0) - r, y: y(i) - r, width: 2 * r, height: 2 * r))
                if isHead {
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

    private func row(_ node: VersionTree<Document>.Node) -> some View {
        let current = node.id == history.head
        let name = title(node)
        return HStack(spacing: 8) {
            // The version itself, one element for VoiceOver; its ⋯ beside it, another.
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(name)
                            .font(.subheadline.weight(node.label != nil || current ? .medium : .regular))
                            .foregroundStyle(Color.fg)
                            .lineLimit(1)
                        if current { tag("Current", filled: true) }
                        ForEach(tags(node), id: \.self) { tag($0, filled: false) }
                    }
                    Text(detail(node))
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { open(node.id) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(current ? [.isSelected, .isButton] : .isButton)
            .accessibilityHint("Opens this version. Press and hold for what can be done with it.")
            .identified("version.row")
            Menu {
                actions(node)
            } label: {
                Label("Version", systemImage: "ellipsis")
            }
            .controlButton(.quiet)
            .accessibilityLabel("What to do with \(name)")
            .identified("version.menu")
        }
        .frame(height: Self.row)
        .background(current ? Color.raised.opacity(0.6) : Color.clear, in: .rect(cornerRadius: Metrics.photoRadius))
        // Press and hold: the same menu as ⋯ (the owner's note, 2026-12-16).
        .contextMenu { actions(node) }
    }

    private func tag(_ text: String, filled: Bool) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Color.fg)
            .padding(.horizontal, 4)
            .background {
                RoundedRectangle(cornerRadius: Metrics.badgeRadius, style: .continuous)
                    .fill(filled ? Color.pickGround : Color.raised).strokeBorder(filled ? Color.pick : Color.clear, lineWidth: 1)
            }
            .fixedSize()
    }
}

/// The tree as the web lays it out: rows newest first; lanes from the original down, the current version's
/// ancestry in the first one, each node's first child continuing its lane and the others branching.
struct VersionGraph<Document: HistoryDocument> {
    let rows: [VersionTree<Document>.Node]
    let index: [String: Int]
    let lane: [String: Int]
    let lanes: Int
    /// The current version and the versions it was made from.
    let current: Set<String>

    init(_ history: VersionTree<Document>) {
        let nodes = history.nodes
        let order = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
        var children: [String: [VersionTree<Document>.Node]] = [:]
        for n in nodes { if let p = n.parent { children[p, default: []].append(n) } }
        var current = Set<String>()
        var at = history.node(history.head)
        while let n = at {
            current.insert(n.id)
            at = n.parent.flatMap(history.node)
        }
        var lane: [String: Int] = [:]
        var lanes = 0
        var stack: [(VersionTree<Document>.Node, Int)] = []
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
