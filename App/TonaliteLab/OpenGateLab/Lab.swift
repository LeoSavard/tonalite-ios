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
    /// Also print what is said, for the autopilot's console.
    var echo = false
    /// The log is also kept in Documents/log.txt, with the time of day, so that it outlives the app: a crash, or the
    /// system ending the app in the background, used to leave an empty log with no trace of what happened.
    private let logFile: FileHandle?
    private let logWrites = DispatchQueue(label: "lab.log")
    private static let logURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("log.txt")

    init() {
        let previous = Self.keptLog(lines: 40)
        logFile = Self.openLog()
        if !previous.isEmpty { log = "— before this launch —\n" + previous + "— the app started —\n" }
        refreshOutput()
        say("OpenGateLab on \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)")
    }

    /// The last `lines` lines of the kept log.
    private static func keptLog(lines: Int) -> String {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return "" }
        let tail = text.split(separator: "\n", omittingEmptySubsequences: true).suffix(lines)
        return tail.isEmpty ? "" : tail.joined(separator: "\n") + "\n"
    }

    /// The kept log, opened to append; cut to its last megabyte when it passes four.
    private static func openLog() -> FileHandle? {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 4_000_000,
           let data = try? Data(contentsOf: logURL) {
            try? data.suffix(1_000_000).write(to: logURL, options: .atomic)
        }
        if !fm.fileExists(atPath: logURL.path) { fm.createFile(atPath: logURL.path, contents: nil) }
        let h = try? FileHandle(forWritingTo: logURL)
        _ = try? h?.seekToEnd()
        return h
    }

    /// Where the runs go: the chosen folder (the SSD), or the app's Documents.
    var outputFolder: URL { output ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// Where the runs go, in a word or two.
    var outputName: String { output.map { "the folder \($0.lastPathComponent)" } ?? "this iPhone" }

    /// The chosen folder, if it is there now (an SSD may have been unplugged or plugged in since); else the phone.
    /// Not while a run writes (`busy`).
    func refreshOutput() {
        guard !busy else { return }
        var url: URL?
        if let data = UserDefaults.standard.data(forKey: "output") {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) {
                if u != output { _ = u.startAccessingSecurityScopedResource() }
                if (try? u.checkResourceIsReachable()) == true { url = u }
            }
        }
        output = url
        if let url {
            outputDescription = "Takes go to \(url.path)"
        } else if UserDefaults.standard.data(forKey: "output") != nil {
            outputDescription = "The chosen folder is not there (the SSD unplugged?): takes go to this iPhone."
        } else {
            outputDescription = "Takes go to this iPhone (the app's folder in Files)."
        }
    }

    func setOutput(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { say("cannot access \(url.path)"); return }
        output = url
        if let data = try? url.bookmarkData() { UserDefaults.standard.set(data, forKey: "output") }
        outputDescription = "Takes go to \(url.path)"
        say("output folder: \(url.path)")
    }

    /// Forgets the chosen folder: the takes go to the phone.
    func useThisPhone() {
        UserDefaults.standard.removeObject(forKey: "output")
        output = nil
        refreshOutput()
        say("output: this iPhone")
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
        if echo { print(line, terminator: "") }
        DispatchQueue.main.async { self.log += line }
        let kept = Self.clock.string(from: Date()) + " " + s + "\n"
        logWrites.async { [logFile] in try? logFile?.write(contentsOf: Data(kept.utf8)) }
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// Where the log stands now (not on the main thread), for `writeLog`.
    func logMark() -> Int { DispatchQueue.main.sync { log.utf8.count } }

    /// The log since `mark` into `folder`'s `log.txt` (not on the main thread).
    func writeLog(to folder: URL, from mark: Int) {
        let text = DispatchQueue.main.sync { String(decoding: self.log.utf8.dropFirst(mark), as: UTF8.self) }
        try? text.write(to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
    }

    /// A run now, on the caller's thread (the autopilot's): its folder, with its log.
    func runNow(_ what: String, _ body: (URL) throws -> Void) throws -> URL {
        let mark = logMark()
        let dir = try runFolder(what)
        say("== \(what) → \(dir.lastPathComponent)")
        defer { writeLog(to: dir, from: mark) }
        try body(dir)
        return dir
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
        if let folder { writeLog(to: folder, from: mark) }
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

    /// Waits `atLeast` seconds, then until the phone is no warmer than `state` (the sweep's start), `max` seconds at
    /// most (ten minutes).
    func coolDown(atLeast seconds: Int, to state: ProcessInfo.ThermalState, max: Double = 600) {
        say("cooling down: \(seconds) s at least; thermal \(Telemetry.thermal())")
        let t0 = Date()
        Thread.sleep(forTimeInterval: Double(seconds))
        let limit = Date().addingTimeInterval(max)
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
        // JSONSerialization raises an Objective-C exception on NaN or infinity, which no `try?` catches: the
        // first codec sweep of 2026-12-09 died of one in its event log. Write them as null.
        case let n as NSNumber: return n.doubleValue.isFinite ? n : NSNull()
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
