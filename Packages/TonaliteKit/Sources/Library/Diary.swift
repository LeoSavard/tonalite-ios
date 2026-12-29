// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the app says while it runs, kept on the phone, and the one file made of it on demand (the owner, 2026-12-28:
// "a remote reporting feature … a file … that contains the logs you would be pulling. I can then send that file from
// wherever I am … sent as diagnostics for beta testers, not just me"). The diary is a text file the app adds a line
// to as things happen, written at once so that a crash keeps what came before it; the report puts the diary, the
// last crashes and the camera's last runs into one text file, which the person sends as they like (Settings, Report
// a problem: the app's Diagnostics.swift). Nothing is sent by the app itself. No web counterpart: the web's server
// has its own logs. Plain Swift, tested on Linux.

import Foundation

/// A text file added to line by line, each line written before `note` returns. It starts again in a new file once it
/// is larger than `limit`, the one before kept beside it: at most twice `limit` on the phone.
public final class Diary: @unchecked Sendable {
    public let folder: URL
    public let limit: Int
    private let lock = NSLock()
    private var handle: FileHandle?
    private var written = 0

    public static let name = "diary.txt"
    public static let nameBefore = "diary-before.txt"

    public var url: URL { folder.appendingPathComponent(Diary.name) }
    public var urlBefore: URL { folder.appendingPathComponent(Diary.nameBefore) }

    public init(folder: URL, limit: Int = 1_000_000) {
        (self.folder, self.limit) = (folder, limit)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        open()
    }

    private func open() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: url)
        written = Int((try? handle?.seekToEnd()) ?? 0)
    }

    /// The open file's descriptor, for what must write without Foundation (a crash's handler); -1 if it is not open.
    public var descriptor: Int32 { lock.withLock { handle?.fileDescriptor ?? -1 } }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// One line, the time before it. A line's own line ends are kept, each on a line of its own.
    public func note(_ line: String, at date: Date = Date()) {
        let text = Diary.stamp.string(from: date) + " " + line + "\n"
        lock.withLock {
            if written > limit {
                try? handle?.close()
                try? FileManager.default.removeItem(at: urlBefore)
                try? FileManager.default.moveItem(at: url, to: urlBefore)
                open()
            }
            guard let data = text.data(using: .utf8) else { return }
            try? handle?.write(contentsOf: data)
            written += data.count
        }
    }

    /// The last `bytes` of what was said, the file before first.
    public func text(last bytes: Int = 400_000) -> String {
        lock.withLock { try? handle?.synchronize() }
        let now = (try? Data(contentsOf: url)) ?? Data()
        let before = now.count < bytes ? ((try? Data(contentsOf: urlBefore)) ?? Data()) : Data()
        return Report.tail(String(decoding: before + now, as: UTF8.self), bytes: bytes)
    }
}

/// The one file a person sends: what the build and the phone are, then each part under its title.
public enum Report {
    public struct Part: Equatable, Sendable {
        public var title: String
        public var text: String
        public init(_ title: String, _ text: String) { (self.title, self.text) = (title, text) }
    }

    /// The end of `text`, at most `bytes` of it, from the start of a line, saying what was left out.
    public static func tail(_ text: String, bytes: Int) -> String {
        let all = Array(text.utf8)
        guard all.count > bytes else { return text }
        var cut = all.count - bytes
        while cut < all.count, all[cut] != UInt8(ascii: "\n") { cut += 1 }
        return "[… \(min(cut + 1, all.count)) bytes before this left out]\n" + String(decoding: all[min(cut + 1, all.count)...], as: UTF8.self)
    }

    /// The start and the end of `text`, where it is longer than both together: a run's events begin with how the
    /// camera opened and end with how it stopped, and the middle is one line a tick.
    public static func ends(_ text: String, head: Int, tail bytes: Int) -> String {
        let all = Array(text.utf8)
        guard all.count > head + bytes else { return text }
        var cut = head
        while cut > 0, all[cut - 1] != UInt8(ascii: "\n") { cut -= 1 }
        if cut == 0 { cut = head }
        return String(decoding: all[..<cut], as: UTF8.self) + tail(String(decoding: all[cut...], as: UTF8.self), bytes: bytes)
    }

    /// What must not leave the phone in a report, taken out of a text: each of `secrets` (a server's address, a
    /// token) written as `[removed]`.
    public static func without(_ secrets: [String], in text: String) -> String {
        secrets.filter { $0.count >= 4 }.reduce(text) { $0.replacingOccurrences(of: $1, with: "[removed]") }
    }

    /// The names of sound devices taken out of a text: headphones and microphones are named by their owner ("Ana's
    /// AirPods"), and the camera's notes say which one was recorded and heard. Their kind stays (the owner's report of
    /// 2026-12-28 held the name of their headphones).
    public static func withoutSoundNames(_ text: String) -> String {
        let rules: [(String, String)] = [
            // "from NAME (Kind, 2 channels) to NAME (Kind, 2 channels)", also several, comma separated
            (#"(?<=from |to |channels\), )[^(\n]+? \((\w+), (\d+) channels\)"#, "a device ($1, $2 channels)"),
            (#"microphone: (?!iOS's choice)[^\n]+? (asked for|refused)"#, "microphone: a device $1"),
            (#"sound: [^\n]+? (disconnected|silent): recording [^\n"]+"#, "sound: a device $1: recording another"),
            (#"("kind":"microphone"[^\n]*?"to":)"[^"]*""#, "$1\"a device\""),
            (#""from":"[^"]*"(?=[^\n]*"kind":"microphone")"#, "\"from\":\"a device\""),
        ]
        return rules.reduce(text) { t, rule in
            guard let re = try? NSRegularExpression(pattern: rule.0) else { return t }
            return re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: rule.1)
        }
    }

    /// The report's text: a first line saying what it is, the facts one a line, then the parts.
    public static func text(facts: [(String, String)], parts: [Part], secrets: [String] = []) -> String {
        var out = "Tonalité for iPhone: a report of a problem. No photo, no video, no place, no account.\n\n"
        for (name, value) in facts { out += "\(name): \(value)\n" }
        for p in parts where !p.text.isEmpty {
            out += "\n" + String(repeating: "=", count: 8) + " " + p.title + " " + String(repeating: "=", count: 8) + "\n"
            out += p.text
            if !p.text.hasSuffix("\n") { out += "\n" }
        }
        return without(secrets, in: withoutSoundNames(out))
    }
}
