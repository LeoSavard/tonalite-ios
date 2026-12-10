// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The lab's state: the output folder (kept as a security-scoped bookmark), the log, the tests, and the sweeps that
// record test 4 under one setting after another.

import AVFoundation
import Foundation
import UIKit

final class Lab: ObservableObject {
    @Published var log = ""
    @Published var busy = false
    @Published var outputDescription = "Output: the app's own Documents folder (choose the SSD instead)."
    private var output: URL?
    private let work = DispatchQueue(label: "lab.work")
    private var capture: RawCapture?

    init() {
        if let data = UserDefaults.standard.data(forKey: "output") {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale), url.startAccessingSecurityScopedResource() {
                output = url
                outputDescription = "Output: \(url.path)"
            }
        }
        say("OpenGateLab on \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)")
    }

    func setOutput(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { say("cannot access \(url.path)"); return }
        output = url
        if let data = try? url.bookmarkData() { UserDefaults.standard.set(data, forKey: "output") }
        outputDescription = "Output: \(url.path)"
        say("output folder: \(url.path)")
    }

    /// A new folder for one run, in the output folder (or in `parent`): run-<date>-<what>.
    func runFolder(_ what: String, in parent: URL? = nil) throws -> URL {
        let base = parent ?? output ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let name = what.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }
        let dir = base.appendingPathComponent("run-\(f.string(from: Date()))-\(String(name))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func say(_ s: String) {
        let line = "\(String(format: "%.3f", CACurrentMediaTime().truncatingRemainder(dividingBy: 1000))) \(s)\n"
        DispatchQueue.main.async { self.log += line }
    }

    private func run(_ what: String, _ body: @escaping (URL) throws -> Void) {
        busy = true
        work.async {
            do {
                let dir = try self.runFolder(what)
                self.say("== \(what) → \(dir.lastPathComponent)")
                try body(dir)
                let text = DispatchQueue.main.sync { self.log }
                try? text.write(to: dir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            } catch {
                self.say("FAILED: \(error)")
            }
            DispatchQueue.main.async { self.busy = false }
        }
    }

    /// The camera screen opens: the tests wait until it closes. Returns where the log stands, for `endSession`.
    func beginSession() -> Int {
        busy = true
        return log.utf8.count
    }

    /// The camera screen has closed: its part of the log goes into its folder.
    func endSession(log folder: URL?, from mark: Int) {
        let text = DispatchQueue.main.sync { String(decoding: self.log.utf8.dropFirst(mark), as: UTF8.self) }
        if let folder { try? text.write(to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8) }
        DispatchQueue.main.async { self.busy = false }
    }

    func survey() {
        run("survey") { dir in try Survey.write(to: dir, say: self.say) }
    }

    func encoderTest() {
        run("encoder") { dir in try EncoderTest.run(to: dir, say: self.say) }
    }

    func record(_ settings: RecordSettings) {
        run("record-\(settings.tag)") { dir in
            try Record(dir: dir, settings: settings, say: self.say).run()
        }
    }

    /// Test 4 under each of a sweep's settings, one take after another in a folder of their own, cooling down between
    /// them. A take that fails is logged and the sweep goes on.
    func sweep(_ sweep: Sweep, from base: RecordSettings) {
        let takes = sweep.takes(from: base)
        run("sweep-\(sweep)") { dir in
            self.say("\(takes.count) takes: \(takes.map(\.0).joined(separator: "; "))")
            // Each take starts as cool as the first did, so that the takes compare settings rather than heat.
            let start = ProcessInfo.processInfo.thermalState
            if onMain({ UIDevice.current.batteryState == .charging }) {
                self.say("the phone is charging: that adds heat, and the takes may wait longer to cool down")
            }
            var results: [[String: Any]] = []
            for (i, (name, settings)) in takes.enumerated() {
                if i > 0 { self.coolDown(atLeast: base.cooldownSeconds, to: start) }
                let mark = DispatchQueue.main.sync { self.log.utf8.count }
                let take = try self.runFolder(String(format: "%02d-%@", i + 1, name), in: dir)
                self.say("== take \(i + 1)/\(takes.count): \(name) → \(take.lastPathComponent)")
                do {
                    try Record(dir: take, settings: settings, say: self.say).run()
                    results.append(["take": take.lastPathComponent, "name": name, "result": "done"])
                } catch {
                    self.say("take \(name) FAILED: \(error)")
                    results.append(["take": take.lastPathComponent, "name": name, "result": "\(error)"])
                }
                let text = DispatchQueue.main.sync { String(decoding: self.log.utf8.dropFirst(mark), as: UTF8.self) }
                try? text.write(to: take.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
                try? Json.write(["sweep": sweep.rawValue, "takes": results], to: dir.appendingPathComponent("sweep.json"))
            }
        }
    }

    /// Waits `atLeast` seconds, then until the phone is no warmer than `state` (the sweep's start), ten minutes at
    /// most.
    private func coolDown(atLeast seconds: Int, to state: ProcessInfo.ThermalState) {
        say("cooling down: \(seconds) s at least; thermal \(Telemetry.thermal())")
        let t0 = Date()
        Thread.sleep(forTimeInterval: Double(seconds))
        let limit = Date().addingTimeInterval(600)
        while ProcessInfo.processInfo.thermalState.rawValue > state.rawValue, Date() < limit {
            Thread.sleep(forTimeInterval: 5)
        }
        say(String(format: "cooled for %.0f s: thermal %@", Date().timeIntervalSince(t0), Telemetry.thermal()))
    }

    func rawCapture(fps: Int, seconds: Int) {
        run("raw\(fps)") { dir in
            let c = RawCapture(dir: dir, fps: fps, seconds: seconds, say: self.say)
            self.capture = c
            try c.run()
            self.capture = nil
        }
    }
}

/// JSON helpers: anything Core Foundation hands back, made writable.
enum Json {
    static func value(_ v: Any) -> Any {
        switch v {
        case let d as Data:
            return d.count <= 4096 ? ["hex": d.map { String(format: "%02x", $0) }.joined()] : ["bytes": d.count]
        case let n as NSNumber: return n
        case let s as String: return s
        case let a as [Any]: return a.map(value)
        case let d as [String: Any]: return d.mapValues(value)
        case let d as NSDictionary:
            var out: [String: Any] = [:]
            for (k, x) in d { out["\(k)"] = value(x) }
            return out
        default: return "\(v)"
        }
    }

    /// A `Codable` value as JSON values.
    static func encodable<T: Encodable>(_ v: T) -> Any {
        (try? JSONEncoder().encode(v)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? "\(v)"
    }

    static func write(_ obj: Any, to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: value(obj), options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    }
}

func fourcc(_ v: OSType) -> String {
    let b = [24, 16, 8, 0].map { UInt8((v >> UInt32($0)) & 0xff) }
    return b.allSatisfy({ $0 >= 32 && $0 < 127 }) ? String(bytes: b, encoding: .ascii)! : String(v)
}

func fourccCode(_ s: String) -> OSType { s.utf8.reduce(0) { ($0 << 8) | OSType($1) } }
