// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Merges that wait their turn behind the camera: a bracket's or a burst's as soon as it is taken, and any the library
// asks for (ShotLibrary.swift), one at a time (ShotMerge.swift). A capture comes first ("it can do it but yield the
// processor to a new capture and resume work once it's free", the owner, 2026-12-24): while one is under way the merge
// stops at its next step (`MergeGate`) and goes on after it. One left when the app is closed stays unmerged, and the
// library says so.

import Foundation
import Stitch

/// Shut while the camera is taking something; a merge waits here between its steps, on its own thread.
final class MergeGate: @unchecked Sendable {
    static let shared = MergeGate()
    private let condition = NSCondition()
    private var shut = false
    /// Shut for a panorama, for as long as it takes: nothing merges beside it, and its end opens the gate.
    private var whole = false
    private var opens = Date.distantPast
    private var merging = 0

    /// A merge begins on its thread, or has ended (ShotMerge.swift); whether one is under way, for Pulse.swift.
    func merges(_ on: Bool) { condition.withLock { merging += on ? 1 : -1 } }
    var isMerging: Bool { condition.withLock { merging > 0 } }

    /// A capture begins, or has ended: open again a moment later, for the one that may follow at once.
    func capturing(_ on: Bool, whole: Bool = false) {
        condition.lock()
        (shut, self.whole) = (on, on && whole)
        if !on { opens = Date().addingTimeInterval(1) }
        condition.broadcast()
        condition.unlock()
    }

    /// Returns when nothing is being taken; after a minute in any case, but for a panorama.
    func wait() {
        var end = Date().addingTimeInterval(60)
        condition.lock()
        defer { condition.unlock() }
        while Date() < end {
            if whole { end = Date().addingTimeInterval(60) }
            if shut { _ = condition.wait(until: min(end, Date().addingTimeInterval(0.5))); continue }
            guard Date() < opens else { return }
            _ = condition.wait(until: opens)
        }
    }
}

@MainActor
@Observable
final class MergeQueue {
    static let shared = MergeQueue()

    struct Item: Identifiable {
        let folder: URL
        let kind: ShotMerge.Kind
        let projection: Projection?
        let again: Bool
        let watched: Bool
        let done: @MainActor (URL) async -> Void
        var id: String { folder.lastPathComponent }
    }

    private(set) var waiting: [Item] = []
    private(set) var current: Item?
    private var merge: ShotMerge?
    /// Counted up as each ends: the library reads its folders again.
    private(set) var ended = 0
    /// Why a merge failed, by its folder's name.
    private(set) var failures: [String: String] = [:]

    func has(_ folder: URL) -> Bool { current?.id == folder.lastPathComponent || waiting.contains { $0.id == folder.lastPathComponent } }
    /// The share done of the one under way, if it is `folder`'s.
    func share(_ folder: URL) -> Double? { current?.id == folder.lastPathComponent ? merge?.share : nil }
    /// What the merge of `folder` does now ("Aligning"); nil where it waits its turn, or there is none.
    func step(_ folder: URL) -> String? { current?.id == folder.lastPathComponent ? merge?.step : nil }
    /// How many of its photos the last merge of `folder` could not place.
    private(set) var leftOut: [String: Int] = [:]

    /// `projection`, `again`: a panorama's; `watched`: somebody waits for it (`ShotMerge.start`).
    func add(_ folder: URL, kind: ShotMerge.Kind, projection: Projection? = nil, again: Bool = false, watched: Bool = false, done: @escaping @MainActor (URL) async -> Void = { _ in }) {
        guard kind != .single, !has(folder) else { return }
        failures[folder.lastPathComponent] = nil
        waiting.append(Item(folder: folder, kind: kind, projection: projection, again: again, watched: watched, done: done))
        next()
    }

    private func next() {
        guard current == nil, !waiting.isEmpty else { return }
        let item = waiting.removeFirst()
        let m = ShotMerge()
        (current, merge) = (item, m)
        m.start(folder: item.folder, kind: item.kind, projection: item.projection, again: item.again, behind: true, watched: item.watched) { [weak self, weak m] made in
            self?.leftOut[item.id] = m?.leftOut.count ?? 0
            await item.done(made)
            self?.end()
        } failed: { [weak self] why in
            self?.failures[item.id] = why
            self?.end()
        }
    }

    private func end() {
        (current, merge) = (nil, nil)
        ended += 1
        // Once this one's task has been handed back to the system, which runs one at a time.
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            next()
        }
    }
}
