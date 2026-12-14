// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A minimum cut of a graph, for the merge's seams (Seams.swift): Boykov and Kolmogorov's max-flow algorithm (Y.
// Boykov, V. Kolmogorov, "An Experimental Comparison of Min-Cut/Max-Flow Algorithms for Energy Minimization in
// Vision", IEEE TPAMI 26(9), 2004), written here from the paper: two search trees, one from the source and one from
// the sink, grown until they touch, the path between them saturated, and the trees mended where it cut them, with the
// paper's timestamps and distances to choose new parents. Integer capacities. Plain Swift, tested on Linux.

import Foundation

public struct MaxFlow {
    // Arcs: each node's out-arcs are stored together; `sister` is the reverse arc.
    private var head: [Int32] = []
    private var next: [Int32] = []
    private var sister: [Int32] = []
    private var residual: [Int64] = []
    private var first: [Int32]
    /// Residual capacity from the source (positive) or to the sink (negative).
    private var terminal: [Int64]
    public private(set) var flow: Int64 = 0

    private enum Tree: UInt8 { case free, source, sink }
    private var tree: [Tree]
    /// The arc from a node to its parent; `toTerminal` for a root, `none` for no parent.
    private var parent: [Int32]
    private var stamp: [Int32]
    private var distance: [Int32]
    private static let none: Int32 = -1
    private static let toTerminal: Int32 = -2

    public init(nodes: Int) {
        first = Array(repeating: -1, count: nodes)
        terminal = Array(repeating: 0, count: nodes)
        tree = Array(repeating: .free, count: nodes)
        parent = Array(repeating: Self.none, count: nodes)
        stamp = Array(repeating: 0, count: nodes)
        distance = Array(repeating: 0, count: nodes)
    }

    public var nodes: Int { first.count }

    /// What cutting `node` from the source costs (`source`) and from the sink (`sink`): a node on the sink's side
    /// pays `source`, on the source's side `sink`.
    public mutating func setTerminals(_ node: Int, source: Int64, sink: Int64) {
        let both = min(source, sink)
        flow += both
        terminal[node] += (source - both) - (sink - both)
    }

    /// An edge between `a` and `b`: `ab` its capacity from a to b, `ba` from b to a.
    public mutating func addEdge(_ a: Int, _ b: Int, _ ab: Int64, _ ba: Int64) {
        let i = Int32(head.count)
        head.append(Int32(b)); next.append(first[a]); sister.append(i + 1); residual.append(ab)
        first[a] = i
        head.append(Int32(a)); next.append(first[b]); sister.append(i); residual.append(ba)
        first[b] = i + 1
    }

    /// Whether `node` is on the source's side of the minimum cut found (`solve`).
    public func onSourceSide(_ node: Int) -> Bool { tree[node] == .source }

    /// The maximum flow; the cut is then `onSourceSide`.
    @discardableResult
    public mutating func solve() -> Int64 {
        var active = [Int32]()
        active.reserveCapacity(nodes)
        var isActive = [Bool](repeating: false, count: nodes)
        func activate(_ p: Int) {
            if !isActive[p] { isActive[p] = true; active.append(Int32(p)) }
        }
        for p in 0..<nodes {
            if terminal[p] > 0 {
                tree[p] = .source; parent[p] = Self.toTerminal; distance[p] = 1; activate(p)
            } else if terminal[p] < 0 {
                tree[p] = .sink; parent[p] = Self.toTerminal; distance[p] = 1; activate(p)
            }
        }
        var time: Int32 = 0
        var cursor = 0
        var orphans: [Int32] = []
        while cursor < active.count {
            let p = Int(active[cursor])
            // Growth: from `p`, until a path from the source to the sink is found.
            guard tree[p] != .free else { isActive[p] = false; cursor += 1; continue }
            var middle: Int32 = Self.none
            var a = first[p]
            while a >= 0 {
                let q = Int(head[Int(a)])
                if tree[p] == .source {
                    if residual[Int(a)] > 0 {
                        if tree[q] == .free {
                            tree[q] = .source; parent[q] = sister[Int(a)]
                            stamp[q] = stamp[p]; distance[q] = distance[p] + 1
                            activate(q)
                        } else if tree[q] == .sink {
                            middle = a; break
                        }
                    }
                } else {
                    let back = sister[Int(a)]
                    if residual[Int(back)] > 0 {
                        if tree[q] == .free {
                            tree[q] = .sink; parent[q] = back
                            stamp[q] = stamp[p]; distance[q] = distance[p] + 1
                            activate(q)
                        } else if tree[q] == .source {
                            middle = back; break
                        }
                    }
                }
                a = next[Int(a)]
            }
            guard middle >= 0 else {
                // Nothing more from `p`.
                isActive[p] = false
                cursor += 1
                continue
            }
            // `p` stays active: it may touch the other tree again once this path is saturated.
            time += 1
            augment(middle, orphans: &orphans)
            adopt(&orphans, time: time) { activate($0) }
            if cursor > 1 << 16 {
                // Keep the queue short: drop what has been passed.
                active.removeFirst(cursor)
                cursor = 0
            }
        }
        return flow
    }

    /// Pushes the bottleneck along the path through `middle` (from a source tree node to a sink tree node).
    private mutating func augment(_ middle: Int32, orphans: inout [Int32]) {
        let m = Int(middle)
        let u = Int(head[Int(sister[m])]), v = Int(head[m])
        // The bottleneck.
        var delta = residual[m]
        var x = u
        while parent[x] != Self.toTerminal {
            delta = min(delta, residual[Int(sister[Int(parent[x])])])
            x = Int(head[Int(parent[x])])
        }
        delta = min(delta, terminal[x])
        x = v
        while parent[x] != Self.toTerminal {
            delta = min(delta, residual[Int(parent[x])])
            x = Int(head[Int(parent[x])])
        }
        delta = min(delta, -terminal[x])
        // Through the middle.
        residual[m] -= delta
        residual[Int(sister[m])] += delta
        // The source's side.
        x = u
        while parent[x] != Self.toTerminal {
            let pa = Int(parent[x])
            residual[Int(sister[pa])] -= delta
            residual[pa] += delta
            let up = Int(head[pa])
            if residual[Int(sister[pa])] == 0 { parent[x] = Self.none; orphans.append(Int32(x)) }
            x = up
        }
        terminal[x] -= delta
        if terminal[x] == 0 { parent[x] = Self.none; orphans.append(Int32(x)) }
        // The sink's side.
        x = v
        while parent[x] != Self.toTerminal {
            let pa = Int(parent[x])
            residual[pa] -= delta
            residual[Int(sister[pa])] += delta
            let up = Int(head[pa])
            if residual[pa] == 0 { parent[x] = Self.none; orphans.append(Int32(x)) }
            x = up
        }
        terminal[x] += delta
        if terminal[x] == 0 { parent[x] = Self.none; orphans.append(Int32(x)) }
        flow += delta
    }

    /// Finds the orphans new parents in their own tree, or frees them.
    private mutating func adopt(_ orphans: inout [Int32], time: Int32, activate: (Int) -> Void) {
        var k = 0
        while k < orphans.count {
            let p = Int(orphans[k])
            k += 1
            let side = tree[p]
            var best: Int32 = Self.none
            var bestDistance = Int32.max
            var a = first[p]
            while a >= 0 {
                let q = Int(head[Int(a)])
                // A parent must carry flow towards `p` (source tree) or from it (sink tree).
                let carries = side == .source ? residual[Int(sister[Int(a)])] > 0 : residual[Int(a)] > 0
                if carries, tree[q] == side, parent[q] != Self.none {
                    // Is `q` rooted at a terminal? Walk up, counting.
                    var d: Int32 = 0
                    var j = q
                    var rooted = false
                    while true {
                        if stamp[j] == time { d += distance[j]; rooted = true; break }
                        d += 1
                        if parent[j] == Self.toTerminal { stamp[j] = time; distance[j] = 1; rooted = true; break }
                        if parent[j] == Self.none { break }
                        j = Int(head[Int(parent[j])])
                    }
                    if rooted {
                        if d < bestDistance { bestDistance = d; best = a }
                        // Mark the way up with its distances.
                        var j = q
                        var dd = d
                        while stamp[j] != time {
                            stamp[j] = time; distance[j] = dd
                            dd -= 1
                            j = Int(head[Int(parent[j])])
                        }
                    }
                }
                a = next[Int(a)]
            }
            if best >= 0 {
                parent[p] = best
                stamp[p] = time
                distance[p] = bestDistance + 1
                continue
            }
            // No parent: `p` is freed; its neighbours in its tree may grow into it again, its children are orphans.
            a = first[p]
            while a >= 0 {
                let q = Int(head[Int(a)])
                if tree[q] == side {
                    let carries = side == .source ? residual[Int(sister[Int(a)])] > 0 : residual[Int(a)] > 0
                    if carries { activate(q) }
                    if parent[q] >= 0, Int(head[Int(parent[q])]) == p {
                        parent[q] = Self.none
                        orphans.append(Int32(q))
                    }
                }
                a = next[Int(a)]
            }
            tree[p] = .free
        }
        orphans.removeAll(keepingCapacity: true)
    }
}
