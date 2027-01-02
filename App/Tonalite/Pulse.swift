// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Whether the app's workers still answer. Its work off the screen is done by threads iOS shares out: Dispatch's shared queues
// and Swift's own. When all of those wait for something that does not come, nothing crashes and nothing is said, but what is
// asked next never happens (the owner's report, 2026-12-30: the gyroscope silent, merges not begun, cameras not closed, and
// no trace of what the threads stood at). While the app is on the screen a thread of its own asks each for a sign of life
// every ten seconds; when one gives none for eight, the diary has where every thread stands, once, and later that it answered
// again. No web counterpart.

import Foundation
import MachO

final class Pulse: @unchecked Sendable {
    static let shared = Pulse()

    private let state = NSCondition()
    private var watching = false, begun = false
    /// When each was last asked and last answered, on the clock that stands while the phone sleeps.
    private var asked: [String: Double] = [:], answered: [String: Double] = [:]
    private var stuck = Set<String>()

    static let every = 10.0, longest = 8.0
    private static let workers: [(name: String, ask: @Sendable (@escaping @Sendable () -> Void) -> Void)] = [
        ("Dispatch's workers for what waits", { back in DispatchQueue.global(qos: .utility).async(execute: back) }),
        ("Dispatch's workers for what was asked for", { back in DispatchQueue.global(qos: .userInitiated).async(execute: back) }),
        ("Swift's workers for what waits", { back in Task.detached(priority: .utility) { back() } }),
        // Each priority apart: Swift's workers held at one are lost to it and to those under it, not to those above (what
        // is asked with no priority named is between the two others, and was not watched until 2026-12-30).
        ("Swift's workers for what names no priority", { back in Task.detached { back() } }),
        ("Swift's workers for what was asked for", { back in Task.detached(priority: .userInitiated) { back() } }),
    ]

    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    func begin() {
        state.lock()
        defer { state.unlock() }
        guard !begun else { return }
        begun = true
        let t = Thread { [self] in run() }
        t.name = "pulse"
        t.qualityOfService = .utility
        t.start()
    }

    /// Only while the app is on the screen: in the background iOS holds threads back as it likes.
    func watches(_ on: Bool) {
        state.lock()
        watching = on
        // What was asked before is not held against anyone.
        (asked, answered) = ([:], [:])
        state.broadcast()
        state.unlock()
    }

    private func run() {
        while true {
            state.lock()
            while !watching { state.wait() }
            for w in Self.workers where asked[w.name] == nil {
                let at = Self.now()
                asked[w.name] = at
                w.ask { [self] in
                    state.lock()
                    if asked[w.name] == at { answered[w.name] = Self.now() }
                    state.broadcast()
                    state.unlock()
                }
            }
            _ = state.wait(until: Date().addingTimeInterval(1))
            var news: [String] = [], late: [String] = []
            for w in Self.workers {
                guard let at = asked[w.name] else { continue }
                if let back = answered[w.name] {
                    if stuck.remove(w.name) != nil { news.append(String(format: "%@ answer again, after %.0f s", w.name, back - at)) }
                    // Asked again in a while.
                    if Self.now() - at >= Self.every { (asked[w.name], answered[w.name]) = (nil, nil) }
                } else if Self.now() - at > Self.longest, !stuck.contains(w.name) {
                    stuck.insert(w.name)
                    late.append(w.name)
                }
            }
            state.unlock()
            news.forEach { Diagnostics.note($0) }
            // A merge behind the camera works on all there are for what waits, and what waits does: nothing is stuck. Said in a line, not
            // in two hundred of threads, nine times over (the owner's report, 2027-01-02).
            if MergeGate.shared.isMerging {
                let busy = late.filter { $0 == Self.workers[0].name || $0 == Self.workers[2].name }
                if !busy.isEmpty { Diagnostics.note("busy: a merge has had " + busy.joined(separator: " and ") + " for \(Int(Self.longest)) s") }
                late.removeAll(where: busy.contains)
            }
            if !late.isEmpty {
                Diagnostics.note("STUCK: no answer in \(Int(Self.longest)) s from " + late.joined(separator: ", nor from ") + "; where every thread stands:\n" + Threads.standing())
            }
        }
    }
}

/// Where every thread of the app stands: each frame as the image it is in and its place there, as iOS's own reports have
/// it, to be named from the build's dSYM.
enum Threads {
    private static let most = 160, deep = 40

    static func standing() -> String {
        var list: thread_act_array_t?, count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return "(the threads could not be listed)" }
        defer {
            for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: list), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        let n = min(Int(count), most), me = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, me) }
        // All the room there is to be is had before a thread is held: one held may hold the lock memory is given under.
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: n * deep)
        let depths = UnsafeMutablePointer<Int>.allocate(capacity: n)
        frames.initialize(repeating: 0, count: n * deep)
        depths.initialize(repeating: 0, count: n)
        defer { frames.deallocate(); depths.deallocate() }
        for i in 0..<n where list[i] != me {
            guard thread_suspend(list[i]) == KERN_SUCCESS else { continue }
            depths[i] = walk(list[i], frames + i * deep)
            thread_resume(list[i])
        }
        // The same stand many threads often have: told once.
        var told: [(text: String, threads: Int)] = []
        for i in 0..<n where depths[i] > 0 {
            let text = (0..<depths[i]).map { place(frames[i * deep + $0]) }.joined(separator: "\n    ")
            if let k = told.firstIndex(where: { $0.text == text }) { told[k].threads += 1 } else { told.append((text, 1)) }
        }
        let text = "\(count) threads\n" + told.sorted { $0.threads > $1.threads }.map { "  \($0.threads) of them:\n    \($0.text)" }.joined(separator: "\n")
        return text.count > 60_000 ? text.prefix(60_000) + "\n  (and more)" : text
    }

    /// The frames of a held thread, from where it is outwards, by the chain of frame pointers. Nothing here asks for memory.
    private static func walk(_ thread: thread_t, _ out: UnsafeMutablePointer<UInt>) -> Int {
        #if arch(arm64)
        var state = arm_thread_state64_t()
        var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let flavour = thread_state_flavor_t(ARM_THREAD_STATE64)
        #else
        var state = x86_thread_state64_t()
        var size = mach_msg_type_number_t(MemoryLayout<x86_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let flavour = thread_state_flavor_t(x86_THREAD_STATE64)
        #endif
        let got = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(size)) { thread_get_state(thread, flavour, $0, &size) }
        }
        guard got == KERN_SUCCESS else { return 0 }
        #if arch(arm64)
        var (pc, fp) = (UInt(state.__pc), UInt(state.__fp))
        #else
        var (pc, fp) = (UInt(state.__rip), UInt(state.__rbp))
        #endif
        var k = 0
        while k < deep {
            // The bits above an address are a signature of it, on the system's own code.
            #if arch(arm64)
            out[k] = pc & 0x7F_FFFF_FFFF
            #else
            out[k] = pc
            #endif
            k += 1
            guard fp != 0, fp & 7 == 0 else { break }
            var pair: (UInt, UInt) = (0, 0)
            var read: vm_size_t = 0
            let ok = withUnsafeMutablePointer(to: &pair) {
                vm_read_overwrite(mach_task_self_, vm_address_t(fp), 16, vm_address_t(bitPattern: UnsafeMutableRawPointer($0)), &read)
            }
            guard ok == KERN_SUCCESS, read == 16, pair.0 > fp, pair.1 != 0 else { break }
            (fp, pc) = pair
        }
        return k
    }

    private static func place(_ address: UInt) -> String {
        var info = Dl_info()
        guard let p = UnsafeRawPointer(bitPattern: address), dladdr(p, &info) != 0, let name = info.dli_fname, let base = info.dli_fbase else {
            return String(format: "0x%lx", address)
        }
        let image = String(cString: name).split(separator: "/").last ?? "?"
        let symbol = info.dli_sname.map { " " + String(cString: $0).prefix(70) } ?? ""
        return "\(image) + \(address - UInt(bitPattern: base))\(symbol)"
    }
}
