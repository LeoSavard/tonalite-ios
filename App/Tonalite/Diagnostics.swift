// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Report a problem (the owner, 2026-12-28): the app keeps a diary of what it does (Library's Diary.swift: the
// camera's own words, how the app started and stopped, what made it stop), and Settings makes one text file of it,
// with the last crashes and the camera's last runs, which the person sends as they like: the share sheet, or from
// Files (On My iPhone, Tonalité, Diagnostics). The app sends nothing itself. No web counterpart.
//
// What is in a report: the build, the phone's model and iOS, its room and heat; the diary; what stopped the app the
// last times (an exception's reason and where, a crash's stack as iOS gives it the next time the app starts); the
// camera's last runs (their log, their events, what the phone's cameras offer). What is never in it: a photo, a
// video, a sound, a place, the phone's name, your server's address or its token.

import Foundation
import Library
import MachO
import MetricKit
import SwiftUI
import UIKit

// What a crash's handler may touch: set once, before the handlers are.
nonisolated(unsafe) private var crashDescriptor: Int32 = -1
nonisolated(unsafe) private var crashFrames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)

// The handlers are functions of the file, of no actor. Written as closures in `begin`, which is the main actor's, they were
// the main actor's too: Swift checks that as such a closure is called, and off the main thread the check is itself a trap.
// So a crash of any other thread trapped again in the handler of the trap, for ever: the app stood still, one core busy, and
// neither closed nor said why (the owner's report, 2026-12-30: the camera's framework raised an exception as the front
// camera was opened).

/// An exception nobody catches (the camera's framework raises them for a setting a camera lacks): its name, its reason
/// and where, before the app stops.
private func uncaught(_ e: NSException) {
    Diagnostics.note("EXCEPTION \(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.prefix(40).joined(separator: "\n"))
}

/// A trap (a value that should be there and isn't, an index past the end): the signal and where, written with what a
/// handler may use, then the signal as it would have been, so that iOS still makes its report.
private func stopped(_ s: Int32) {
    if crashDescriptor >= 0 {
        let words: StaticString = "SIGNAL (5 trap, 6 abort, 10 bus, 11 segv): the stack follows\n"
        _ = write(crashDescriptor, words.utf8Start, words.utf8CodeUnitCount)
        var digits: (UInt8, UInt8, UInt8) = (UInt8(ascii: "0") + UInt8(s / 10 % 10), UInt8(ascii: "0") + UInt8(s % 10), 10)
        _ = write(crashDescriptor, &digits, 3)
        let n = backtrace(&crashFrames, 64)
        backtrace_symbols_fd(&crashFrames, n, crashDescriptor)
        fsync(crashDescriptor)
    }
    signal(s, SIG_DFL)
    raise(s)
}

final class Diagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = Diagnostics()

    /// The diary and iOS's crash reports: beside the app's other state, not in Files.
    private let folder: URL
    let diary: Diary
    /// Where a report is written, in Files.
    static var reports: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics", isDirectory: true) }
    private static let runningKey = "diagnostics.running"
    /// The app did not stop of its own the last time: it crashed, or iOS ended it (for memory, most often).
    private(set) var endedBadly = false
    /// Read on the main thread at the start, for a report made off it.
    private var build = "", system = "", phoneName = ""

    private override init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = support.appendingPathComponent("Diagnostics", isDirectory: true)
        diary = Diary(folder: folder)
        super.init()
    }

    /// One line in the diary; from any queue.
    static func note(_ line: String) { shared.diary.note(line) }

    /// At the app's start, once.
    @MainActor func begin() {
        (build, system, phoneName) = (SettingsView.build, UIDevice.current.systemVersion, UIDevice.current.name)
        let defaults = UserDefaults.standard
        endedBadly = defaults.bool(forKey: Self.runningKey)
        defaults.set(true, forKey: Self.runningKey)
        diary.note("—— start: \(build); \(Self.model), iOS \(system)"
                   + (endedBadly ? "; the app did not close by itself the last time" : ""))
        // Where the app's own code sits in memory this time: a stack's addresses less this are places in the build,
        // which its dSYM names where a release build's stack has no names of its own.
        if let header = _dyld_get_image_header(0) {
            diary.note("the app's code is loaded at \(String(format: "0x%lx", UInt(bitPattern: header))) (\(String(cString: _dyld_get_image_name(0)).split(separator: "/").last ?? ""))")
        }
        crashDescriptor = diary.descriptor
        NSSetUncaughtExceptionHandler(uncaught)
        // Each handler is taken away as it is called, and does not hold its own signal back: whatever fails inside one ends the
        // app, as iOS does by itself, and never calls it again.
        for s in [SIGTRAP, SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = stopped
            action.sa_flags = Int32(bitPattern: UInt32(SA_RESETHAND)) | SA_NODEFER
            sigaction(s, &action, nil)
        }
        MXMetricManager.shared.add(self)
        Pulse.shared.begin()
        #if DEBUG
        // The test of the screens stops the app on purpose (`-diagnostics.stop trap`, or `exception`), then reads
        // the report of the next start (TonaliteCrawl's ReportCrawl.swift).
        switch UserDefaults.standard.string(forKey: "diagnostics.stop") {
        case "trap":
            let nothing: Int? = Int("none")
            diary.note("stopping on purpose: \(nothing!)")
        case "exception": NSException(name: .invalidArgumentException, reason: "stopped on purpose, for the test", userInfo: nil).raise()
        // The same off the main thread, where most of the app's work is.
        case "trap-behind":
            let nothing: Int? = Int("none")
            Task.detached { Diagnostics.note("stopping on purpose: \(nothing!)") }
        case "exception-behind":
            Task.detached { NSException(name: .invalidArgumentException, reason: "stopped on purpose, for the test", userInfo: nil).raise() }
        // Every shared worker taken for a while: what Pulse.swift is to notice.
        case "stall":
            for _ in 0..<200 { DispatchQueue.global(qos: .utility).async { Thread.sleep(forTimeInterval: 25) } }
        default: break
        }
        #endif
    }

    /// The scene's phase: in the background the app may be ended without a word, which is not a crash.
    func scene(active: Bool, background: Bool) {
        Pulse.shared.watches(active && !background)
        let cameras = Self.openCameras
        if background {
            UserDefaults.standard.set(false, forKey: Self.runningKey)
            diary.note("in the background" + cameras)
        } else if active {
            UserDefaults.standard.set(true, forKey: Self.runningKey)
            diary.note("active; \(Self.state)" + cameras)
        }
    }

    /// iOS's own account of a crash or a hang, given the next time the app starts: kept as it comes.
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            let crashes = p.crashDiagnostics?.count ?? 0, hangs = p.hangDiagnostics?.count ?? 0
            guard crashes + hangs > 0 else { continue }
            let name = "crash-\(Self.stamp.string(from: p.timeStampEnd)).json"
            try? p.jsonRepresentation().write(to: folder.appendingPathComponent(name), options: .atomic)
            for c in p.crashDiagnostics ?? [] {
                diary.note("iOS reports a crash of \(c.metaData.applicationBuildVersion): \(c.terminationReason ?? ""), "
                           + "exception \(c.exceptionType?.stringValue ?? "?"), signal \(c.signal?.stringValue ?? "?"); kept as \(name)")
            }
            if hangs > 0 { diary.note("iOS reports \(hangs) hang(s); kept as \(name)") }
        }
        // The last five are enough.
        let kept = Self.files(in: folder, prefix: "crash-")
        kept.dropLast(5).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {}

    // MARK: The report

    /// The report, written into Files (Diagnostics) and given back; the three latest are kept. Off the main thread.
    /// What the latest report held, for the test of the screens: which of a few words.
    nonisolated(unsafe) static var marks = ""

    func report(secrets: [String]) throws -> URL {
        let fm = FileManager.default
        func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        // What the person was asked to try, in their words, before all the rest (PhoneTest.swift).
        var parts = [Report.Part("Test this phone: what was tried and answered", PhoneTest.text()),
                     Report.Part("The diary: what the app said, the latest last", diary.text(last: 400_000))]
        for crash in Self.files(in: folder, prefix: "crash-").suffix(3).reversed() {
            parts.append(Report.Part("iOS's report, \(crash.lastPathComponent)", Report.tail(read(crash), bytes: 250_000)))
        }
        // The camera's last runs: how it opened, what it found, how it stopped.
        let runs = Takes.shared.roots.flatMap { Self.files(in: $0, prefix: "run-") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for (k, run) in runs.suffix(4).reversed().enumerated() {
            let name = run.lastPathComponent
            parts.append(Report.Part("Camera run \(name): log.txt", Report.tail(read(run.appendingPathComponent("log.txt")), bytes: 60_000)))
            parts.append(Report.Part("Camera run \(name): events.jsonl", Report.ends(read(run.appendingPathComponent("events.jsonl")), head: 40_000, tail: 40_000)))
            if k == 0 {
                parts.append(Report.Part("What this phone's cameras offer (cameras.json)", Report.tail(read(run.appendingPathComponent("cameras.json")), bytes: 300_000)))
            }
        }
        var secrets = secrets
        // A phone left with its maker's name ("iPhone") names nobody, and taking the word out took it from the model
        // and the microphone too ("[removed]18,1").
        if !["iphone", "ipad", "ipod touch"].contains(phoneName.lowercased()) { secrets.append(phoneName) }
        let facts: [(String, String)] = [
            ("Made", Self.long.string(from: Date())),
            ("Build", build),
            ("Phone", "\(Self.model), iOS \(system)"),
            ("Now", Self.state),
            ("Last time", endedBadly ? "the app did not close by itself (a crash, or iOS ended it)" : "the app closed as it should"),
        ]
        let text = Report.text(facts: facts, parts: parts, secrets: secrets)
        try fm.createDirectory(at: Self.reports, withIntermediateDirectories: true)
        let url = Self.reports.appendingPathComponent("Tonalite-report-\(Self.stamp.string(from: Date())).txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        Self.marks = ["Test this phone: ", "The camera by itself, ", "SIGNAL (", "EXCEPTION ", "stopped on purpose, for the test", "did not close by itself", "—— start", "STUCK"].filter(text.contains).joined(separator: "|")
        Self.files(in: Self.reports, prefix: "Tonalite-report-").dropLast(3).forEach { try? fm.removeItem(at: $0) }
        diary.note("a report was made: \(url.lastPathComponent), \(text.utf8.count / 1000) kB")
        return url
    }

    // MARK: Facts

    /// The files of `folder` whose names begin with `prefix`, by name (their names carry their dates).
    private static func files(in folder: URL, prefix: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The phone's model as Apple numbers it (iPhone18,1).
    static let model: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    /// The phone's room, heat and power, in a few words.
    static var state: String {
        let p = ProcessInfo.processInfo
        let heat = ["nominal", "fair", "serious", "critical"][min(max(p.thermalState.rawValue, 0), 3)]
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        return "heat \(heat)" + (p.isLowPowerModeEnabled ? ", low power mode" : "")
            + (free.map { String(format: ", %.1f GB free", Double($0) / 1e9) } ?? "")
            + String(format: ", %.1f GB of memory", Double(p.physicalMemory) / 1e9)
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private static let long: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZ"
        return f
    }()
}

/// Settings → Report a problem.
struct ReportSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Report a problem").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
            Text("Makes one text file of what the app did lately. You choose where it goes. No photo, video or place is in it.")
                .font(.subheadline).foregroundStyle(Color.fg2)
            ReportButton()
        }
    }
}

/// Makes the report and opens the share sheet with it: here, and at the foot of Test this phone.
struct ReportButton: View {
    @State private var making = false
    @State private var made: URL?
    @State private var sharing = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                making = true
                problem = nil
                // Your server's address and token are taken out of whatever names them.
                var secrets: [String] = []
                if let (server, token) = YourServer.shared.credentials { secrets = [token, server.absoluteString, server.host ?? ""] }
                Task.detached(priority: .userInitiated) { [secrets] in
                    let result = Result { try Diagnostics.shared.report(secrets: secrets) }
                    await MainActor.run {
                        making = false
                        switch result {
                        case .success(let url): (made, sharing) = (url, true)
                        case .failure(let error): problem = "The report could not be made: \(error.localizedDescription)"
                        }
                    }
                }
            } label: {
                Text(making ? "Making the report…" : "Make a report and send it").padding(.horizontal, 12)
            }
            .controlButton()
            .disabled(making)
            .identified("settings.report")
            if let made {
                Text("Kept in Files too: On My iPhone, Tonalité, Diagnostics, \(made.lastPathComponent).")
                    .font(.caption).foregroundStyle(Color.fg2)
                    .accessibilityValue(Diagnostics.marks)
                    .identified("settings.report.made")
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(Color.danger) }
        }
        .sheet(isPresented: $sharing) {
            if let made { ShareSheet(url: made) }
        }
    }
}
