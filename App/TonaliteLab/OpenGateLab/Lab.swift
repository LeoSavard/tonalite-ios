// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The lab's state: the output folder (kept as a security-scoped bookmark), the log, and the three tests.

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

    /// A new folder for one run, in the output folder: run-<date>-<what>.
    func runFolder(_ what: String) throws -> URL {
        let base = output ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let dir = base.appendingPathComponent("run-\(f.string(from: Date()))-\(what)")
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
                try? self.log.write(to: dir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            } catch {
                self.say("FAILED: \(error)")
            }
            DispatchQueue.main.async { self.busy = false }
        }
    }

    func survey() {
        run("survey") { dir in try Survey.write(to: dir, say: self.say) }
    }

    func encoderTest() {
        run("encoder") { dir in try EncoderTest.run(to: dir, say: self.say) }
    }

    func record(fps: Int, seconds: Int, megabits: Int) {
        run("record\(fps)") { dir in
            try Record(dir: dir, fps: fps, seconds: seconds, megabits: megabits, say: self.say).run()
        }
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
