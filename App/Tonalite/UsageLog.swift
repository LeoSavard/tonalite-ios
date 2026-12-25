// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How the app is used, written down when the person asks for it (Settings → Usage recording; the owner, 2026-12-25: "I
// would like to record the steps, taps, drags, position of the fingers etc. whilst using the app. I think that would be
// good data to have for the next usability study"). Off until turned on. A file a day in the app's Usage folder, a line
// of JSON each: a finger from down to up, with its path, what it came down on and the screen it was on; each step of an
// edit; the app coming and going. Kept on the phone: nothing sends it. The keyboard is another window's, so what is typed
// is not in it; a control is there by its name in the code (`identified`), not by what it shows. docs/USAGE.md has the lines.

import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

@MainActor @Observable
final class UsageLog {
    static let shared = UsageLog()
    static let key = "usage.record"

    var on = UserDefaults.standard.bool(forKey: UsageLog.key) {
        didSet {
            guard on != oldValue else { return }
            if !on { write(["kind": "off"]) }
            UserDefaults.standard.set(on, forKey: Self.key)
            if on { begin() } else { opened = nil }
        }
    }

    @ObservationIgnored private let queue = DispatchQueue(label: "usage", qos: .utility)
    /// The file being written; nil until the first line since the app started, or since it was turned on.
    @ObservationIgnored private var opened: URL?
    @ObservationIgnored private var screen = ""

    static var folder: URL { Storage.documents.appendingPathComponent("Usage", isDirectory: true) }
    static var files: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// One file of all of them, to hand on. Off the main thread: nil when there is nothing.
    nonisolated static func together(_ files: [URL]) -> URL? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-usage.jsonl")
        var all = Data()
        for f in files { all.append((try? Data(contentsOf: f)) ?? Data()) }
        guard !all.isEmpty, (try? all.write(to: out, options: .atomic)) != nil else { return nil }
        return out
    }

    func deleteAll() {
        opened = nil
        let folder = Self.folder
        queue.sync { try? FileManager.default.removeItem(at: folder) }
        if on { begin() }
    }

    /// A step that is not a touch: an edit's, a photo opened.
    func step(_ kind: String, _ what: @autoclosure () -> String) {
        if on { write(["kind": kind, "what": what(), "screen": screen]) }
    }

    fileprivate func finger(_ line: [String: Any], in window: UIWindow) {
        guard on else { return }
        write(line)
    }

    /// The screen a touch is on, a line of its own when it is another.
    fileprivate func now(on window: UIWindow) -> String {
        let name = Self.screen(of: window), size = window.bounds.size
        let place = "\(name) \(Int(size.width))×\(Int(size.height))"
        if place != screen {
            screen = place
            write(["kind": "screen", "screen": name, "width": size.width, "height": size.height])
        }
        return name
    }

    private func begin() {
        guard opened == nil else { return }
        let now = Date(), day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyyMMdd"
        opened = Self.folder.appendingPathComponent("usage-\(day.string(from: now)).jsonl")
        screen = ""
        write(["kind": "on", "date": ISO8601DateFormatter().string(from: now), "build": SettingsView.build,
               "system": UIDevice.current.systemVersion, "hand": AppSettings.shared.hand == .left ? "left" : "right",
               "type": UIApplication.shared.preferredContentSizeCategory.rawValue])
    }

    /// `line` with the time, in seconds since 1970, at the end of the file.
    private func write(_ line: [String: Any]) {
        if opened == nil { begin() }
        guard let url = opened else { return }
        var line = line
        if line["t"] == nil { line["t"] = Self.short(Date().timeIntervalSince1970, 3) }
        guard JSONSerialization.isValidJSONObject(line),
              var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        queue.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// `v` to so many decimals, written with no more of them (0.067, where a Double is written 0.067000000000000004).
    static func short(_ v: Double, _ decimals: Int) -> NSNumber { NSDecimalNumber(string: String(format: "%.\(decimals)f", v)) }

    // MARK: What is where

    /// The titles of what is on the screen, from the bottom to the sheet on top.
    private static func screen(of window: UIWindow) -> String {
        var names: [String] = [], at = window.rootViewController
        while let c = at {
            names.append(title(c) ?? (names.isEmpty ? "app" : "sheet"))
            at = c.presentedViewController
        }
        return names.joined(separator: " › ")
    }

    private static func title(_ c: UIViewController) -> String? {
        if let n = c as? UINavigationController { return n.topViewController.flatMap(title) }
        // The page shown first: what holds it goes by the first page's title.
        for child in c.children.reversed() { if let t = title(child) { return t } }
        return (c.navigationItem.title ?? c.title).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The control at `point` of the window: the smallest marked one there (`identified`), on the sheet on top.
    static func control(at point: CGPoint, in window: UIWindow) -> String? {
        var best: (area: CGFloat, id: String)?
        func look(_ v: UIView) {
            guard !v.isHidden, v.alpha > 0.01 else { return }
            let p = v.convert(point, from: window)
            if let name = v.layer.name, name.hasPrefix(UsageMark.prefix) {
                let area = v.bounds.width * v.bounds.height
                // A small control answers to a 44-point target around it.
                if v.bounds.insetBy(dx: -4, dy: -4).contains(p), area < best?.area ?? .infinity {
                    best = (area, String(name.dropFirst(UsageMark.prefix.count)))
                }
                return
            }
            if v.clipsToBounds, !v.bounds.contains(p) { return }
            v.subviews.forEach(look)
        }
        var top = window.rootViewController
        while let over = top?.presentedViewController { top = over }
        if let view = top?.viewIfLoaded { look(view) }
        return best?.id
    }
}

/// A control's name on the screen, for `UsageLog.control`: an empty view behind it, only while usage is recorded. SwiftUI
/// tells its controls' names to VoiceOver alone (tried in the simulator, 2026-12-25: nothing without it). The video
/// camera's screens, in the package, mark theirs the same way (Capture's Style.swift).
struct UsageMark: UIViewRepresentable {
    static let prefix = "usage:"
    let id: String

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.isAccessibilityElement = false
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { v.layer.name = Self.prefix + id }
}

extension View {
    /// `accessibilityIdentifier`, and the same name in what is recorded of how the app is used.
    func identified(_ id: String) -> some View {
        accessibilityIdentifier(id).background { if UsageLog.shared.on { UsageMark(id: id).accessibilityHidden(true) } }
    }
}

/// Sees every finger on the window from down to up, and takes none: it never begins, and nothing waits for it.
final class UsageFingers: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private final class Finger {
        let number: Int, began: TimeInterval, wall: Double, screen: String, on: String?
        var path: [[NSNumber]] = []
        /// The farthest it went from where it came down.
        var far = 0.0
        var first = CGPoint.zero
        /// The most fingers that were down with it.
        var together = 1
        var last = CGPoint.zero
        init(number: Int, began: TimeInterval, wall: Double, screen: String, on: String?) {
            (self.number, self.began, self.wall, self.screen, self.on) = (number, began, wall, screen, on)
        }
    }
    private var down: [ObjectIdentifier: Finger] = [:]
    private var count = 0

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard UsageLog.shared.on, let window = view as? UIWindow else {
            if down.isEmpty { state = .failed }
            return
        }
        let screen = UsageLog.shared.now(on: window)
        for t in touches {
            count += 1
            let p = t.location(in: window)
            let f = Finger(number: count, began: t.timestamp, wall: Date().timeIntervalSince1970 - (ProcessInfo.processInfo.systemUptime - t.timestamp),
                           screen: screen, on: UsageLog.control(at: p, in: window))
            add(t, to: f, always: true)
            down[ObjectIdentifier(t)] = f
        }
        for f in down.values { f.together = max(f.together, down.count) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches { if let f = down[ObjectIdentifier(t)] { add(t, to: f, always: false) } }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { up(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { up(touches, cancelled: true) }

    override func reset() {
        super.reset()
        down = [:]
    }

    /// A point of the path: seconds since the finger came down, where, and how wide it is, in points. A finger that
    /// rests adds none.
    private func add(_ t: UITouch, to f: Finger, always: Bool) {
        let p = t.location(in: view)
        guard always || hypot(p.x - f.last.x, p.y - f.last.y) >= 1 else { return }
        if f.path.isEmpty { f.first = p }
        f.last = p
        f.far = max(f.far, hypot(p.x - f.first.x, p.y - f.first.y))
        f.path.append([UsageLog.short(t.timestamp - f.began, 3), UsageLog.short(p.x, 1), UsageLog.short(p.y, 1), UsageLog.short(t.majorRadius, 1)])
    }

    private func up(_ touches: Set<UITouch>, cancelled: Bool) {
        for t in touches {
            guard let f = down.removeValue(forKey: ObjectIdentifier(t)), let window = view as? UIWindow else { continue }
            add(t, to: f, always: true)
            let seconds = t.timestamp - f.began
            var line: [String: Any] = [
                "kind": "finger", "n": f.number, "t": UsageLog.short(f.wall, 3), "seconds": UsageLog.short(seconds, 3),
                "did": f.far >= 10 ? "drag" : seconds >= 0.5 ? "hold" : "tap", "screen": f.screen, "path": f.path,
            ]
            if let on = f.on { line["on"] = on }
            if f.together > 1 { line["fingers"] = f.together }
            if cancelled { line["cancelled"] = true }
            UsageLog.shared.finger(line, in: window)
        }
        if down.isEmpty { state = .failed }
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Settings' own part: the switch, and what has been recorded.
struct UsageSection: View {
    @Bindable private var usage = UsageLog.shared
    @State private var files: [URL] = []
    @State private var bytes: Int64 = 0
    @State private var shared: URL?
    @State private var deleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Usage recording").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
            Group {
                // Said whole: what is written down is for the person to know before the switch, not behind a glyph.
                Text("Writes down where your fingers go, the controls they touch and each edit.")
                Text("It stays on this iPhone until you share it. It may name files, never what you type.")
            }
            .font(.subheadline).foregroundStyle(Color.fg2)
            Toggle("Record how I use the app", isOn: $usage.on)
                .font(.subheadline).foregroundStyle(Color.fg)
                .padding(.horizontal, 12).frame(minHeight: 56)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                .identified("settings.usage")
            if !files.isEmpty {
                HStack(spacing: 8) {
                    Button {
                        let all = files
                        Task { shared = await Task.detached { UsageLog.together(all) }.value }
                    } label: { Text("Share \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))").padding(.horizontal, 12) }
                        .controlButton()
                        .identified("settings.usage.share")
                    Button { deleting = true } label: { Text("Delete").padding(.horizontal, 12) }
                        .controlButton()
                        .identified("settings.usage.delete")
                }
            }
        }
        .onAppear(perform: look)
        .onChange(of: usage.on) { Task { try? await Task.sleep(for: .milliseconds(300)); look() } }
        .sheet(isPresented: Binding(get: { shared != nil }, set: { if !$0 { shared = nil } })) {
            if let shared { ShareSheet(url: shared) }
        }
        .confirmationDialog("Delete what was recorded of how you use the app?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                usage.deleteAll()
                look()
            }
        }
    }

    private func look() {
        files = UsageLog.files
        bytes = files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
