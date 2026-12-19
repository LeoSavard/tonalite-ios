// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité Lab, the test app (docs/LAB.md), which began as Tonalité NLE's OpenGateLab.
//
// Results, on the phone: each plan's run (Documents/autopilot/<id>/) and each run folder where the takes go, with a
// short summary read from their logs (`stats.json`, `develop.json`, `quality.json`, `status.json`), and their logs
// shared as a zip (no movies, no frame dumps), by AirDrop, Mail, Messages or to Files, from wherever the phone is.
// The app's own log (Lab.swift's `log.txt`, kept across launches and crashes) is shared alone, or in each zip.

import Foundation
import SwiftUI
import UIKit

/// What a folder of results says, in a few lines.
enum Summary {
    /// The whole summary of a plan's results, or of a run folder.
    static func text(of folder: URL) -> String {
        var lines: [String] = []
        if let s = json(folder.appendingPathComponent("status.json")) {
            lines.append("\(s["plan"] ?? "plan"): \(s["state"] ?? "?")" + ((s["error"] as? String).map { " (\($0))" } ?? ""))
            if let started = s["started"] as? String { lines.append("started \(started), ended \(s["ended"] ?? "?")") }
            for r in s["runs"] as? [[String: Any]] ?? [] {
                let a = r["start"] as? [String: Any] ?? [:], b = r["end"] as? [String: Any] ?? [:]
                lines.append("\(r["step"] ?? "?"). \(r["label"] ?? "?"): \(r["result"] ?? "?") · \(phone(a)) → \(phone(b))")
            }
            lines.append("")
        }
        for f in files(named: ["stats.json", "develop.json", "quality.json", "develop-failed.json"], under: folder) {
            guard let d = json(f) else { continue }
            let take = String(f.deletingLastPathComponent().standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count))
            let name = take.isEmpty ? "/" : take
            switch f.lastPathComponent {
            case "stats.json": lines.append("\(name) take: " + Self.take(d).joined(separator: "; "))
            case "develop.json": lines.append("\(name) develop: " + develop(d).joined(separator: "; "))
            case "quality.json": lines.append("\(name) quality: " + quality(d).joined(separator: "; "))
            default: lines.append("\(name) develop FAILED: \(d["error"] ?? "?")")
            }
        }
        return lines.isEmpty ? "Nothing measured here yet." : lines.joined(separator: "\n")
    }

    static func take(_ d: [String: Any]) -> [String] {
        let received = d["received"] as? Int ?? 0, written = d["written"] as? Int ?? 0
        let dropped = (d["dropped"] as? [String: Int] ?? [:]).values.reduce(0, +)
        let movie = d["movie"] as? [String: Any] ?? [:]
        let seconds = movie["seconds"] as? Double ?? 0
        var out = ["\(d["capture"] ?? "developed")", String(format: "%.0f s", seconds),
                   "written \(written) of \(received)" + (dropped > 0 ? ", dropped \(dropped)" : ""),
                   String(format: "%.1f fps", seconds > 0 ? Double(written) / seconds : 0),
                   String(format: "%.0f Mbit/s", d["movieMegabitsPerSecond"] as? Double ?? 0)]
        if let gpu = d["gpuMs"] as? [String: Double] { out.append(String(format: "GPU %.1f ms (p95 %.1f)", gpu["mean"] ?? 0, gpu["p95"] ?? 0)) }
        if let t = d["thermalStateFrames"] as? [String: Int], !t.isEmpty {
            out.append("thermal " + t.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        if let stop = d["stoppedBy"] as? String, stop != "user or length" { out.append("stopped by \(stop)") }
        if let refs = d["references"] as? Int, refs > 0 { out.append("\(refs) reference frames") }
        return out
    }

    static func develop(_ d: [String: Any]) -> [String] {
        var out = [String(format: "%d frames in %.0f s, %.1f fps", d["frames"] as? Int ?? 0, d["seconds"] as? Double ?? 0,
                          d["framesPerSecond"] as? Double ?? 0)]
        if let gpu = d["gpuMs"] as? [String: Double] { out.append(String(format: "GPU %.0f ms (p95 %.0f)", gpu["mean"] ?? 0, gpu["p95"] ?? 0)) }
        if let bg = d["framesInBackground"] as? Int { out.append("\(bg) in the background (task \(d["backgroundTask"] ?? "none"))") }
        if let t = d["thermalFrames"] as? [String: Int], !t.isEmpty {
            out.append("thermal " + t.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        if let m = d["memory"] as? [String: Int], let peak = m["peakFootprintMB"] {
            out.append("memory at most \(peak) MB, \(m["leastLeftMB"] ?? -1) MB left at least")
        }
        return out
    }

    static func quality(_ d: [String: Any]) -> [String] {
        let s = d["summary"] as? [String: Any] ?? [:]
        let l = s["luma"] as? [String: Double] ?? [:], c = s["chroma"] as? [String: Double] ?? [:]
        let byLevel = s["lumaMeanAbsByLevel"] as? [String: Double] ?? [:]
        let differences = d["chroma"] as? String == "differences"
        return [String(format: "%d frames compared, mosaic %.0f Mbit/s%@", d["compared"] as? Int ?? 0, d["movieMegabitsPerSecond"] as? Double ?? 0,
                       differences ? ", red and blue as differences" : ""),
                String(format: "luma |Δ| %.2f codes, RMS %.2f, %.2f %% over 8", l["meanAbs"] ?? 0, l["rms"] ?? 0, l["over8Percent"] ?? 0),
                String(format: "by level %.2f / %.2f / %.2f", byLevel["shadows"] ?? 0, byLevel["midtones"] ?? 0, byLevel["highlights"] ?? 0),
                String(format: "chroma |Δ| %.2f, RMS %.2f", c["meanAbs"] ?? 0, c["rms"] ?? 0)]
    }

    private static func phone(_ p: [String: Any]) -> String {
        let battery = (p["battery"] as? NSNumber)?.doubleValue ?? -1
        return "\(p["thermal"] ?? "?") \(battery < 0 ? "?" : "\(Int(battery * 100)) %")\((p["charging"] as? Bool) == true ? " charging" : "")"
    }

    static func json(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The files of those names under `folder`, three folders deep at most, in path order.
    static func files(named names: Set<String>, under folder: URL) -> [URL] {
        var out: [URL] = []
        func scan(_ dir: URL, _ depth: Int) {
            guard depth <= 3, let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
            for u in items.sorted(by: { $0.path < $1.path }) {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { scan(u, depth + 1) }
                else if names.contains(u.lastPathComponent) { out.append(u) }
            }
        }
        scan(folder, 0)
        return out
    }
}

enum Export {
    /// A zip of `folder`'s logs, without its movies, frame dumps or stills, in the temporary folder. Not for the main
    /// thread.
    static func zipLogs(_ folder: URL) throws -> URL {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString.prefix(6))")
            .appendingPathComponent(folder.lastPathComponent)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        if let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let u as URL in e {
                let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard v?.isRegularFile == true, !["mov", "mp4", "bin", "dng", "heic"].contains(u.pathExtension.lowercased()),
                      (v?.fileSize ?? 0) < 200_000_000 else { continue }
                let to = staging.appendingPathComponent(String(u.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)))
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: u, to: to)
            }
        }
        try Summary.text(of: folder).write(to: staging.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        // The app's log too: a plan's own log is written after each step, so it misses a step the app died in.
        try? fm.copyItem(at: Lab.logURL, to: staging.appendingPathComponent("app-log.txt"))
        // The file coordinator zips a folder for sharing.
        var zipped: URL?, failure: Error?
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: staging, options: .forUploading, error: &coordinatorError) { zip in
            let dest = fm.temporaryDirectory.appendingPathComponent(folder.lastPathComponent + "-logs.zip")
            try? fm.removeItem(at: dest)
            do { try fm.copyItem(at: zip, to: dest); zipped = dest } catch { failure = error }
        }
        try? fm.removeItem(at: staging.deletingLastPathComponent())
        if let coordinatorError { throw coordinatorError }
        if let failure { throw failure }
        guard let zipped else { throw Autopilot.Failure("no zip") }
        return zipped
    }

    /// The app's log (every line, with the time of day, across launches and crashes), copied under a name that says
    /// when, for sharing.
    static func appLog() throws -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("TonaliteLab-log-\(f.string(from: Date())).txt")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: Lab.logURL, to: dest)
        return dest
    }
}

/// A file for the share sheet, as a sheet's item.
private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The share sheet, for a file.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

struct ResultsView: View {
    @EnvironmentObject var lab: Lab
    @State private var plans: [URL] = []
    @State private var runs: [URL] = []
    @State private var share: URL?
    @State private var error: String?

    var body: some View {
        List {
            Group {
            Section {
                Button("Share the app's log") {
                    do { share = try Export.appLog() } catch { self.error = "\(error)" }
                }
            } footer: {
                Text(error ?? "Every line the app has logged, with the time of day, across launches and crashes. Each "
                     + "Share logs below adds it to its zip.")
            }
            Section("Plans") {
                if plans.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                ForEach(plans, id: \.self) { u in NavigationLink(u.lastPathComponent) { ResultDetail(folder: u) } }
            }
            Section {
                if runs.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                ForEach(runs, id: \.self) { u in NavigationLink(u.lastPathComponent) { ResultDetail(folder: u) } }
            } header: {
                Text("Run folders")
            } footer: {
                Text("Where the takes go (\(lab.outputName)). Their movies are there too, in the Files app.")
            }
            }
            .listRowBackground(Color.panel)
        }
        .neutralList()
        .navigationTitle("Results")
        .sheet(item: Binding(get: { share.map(SharedFile.init) }, set: { share = $0?.url })) { ShareSheet(url: $0.url) }
        .onAppear(perform: load)
        .refreshable { load() }
    }

    private func load() {
        let fm = FileManager.default
        func folders(_ dir: URL, prefix: String? = nil) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
                .filter { prefix == nil || $0.lastPathComponent.hasPrefix(prefix!) }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
        plans = folders(Autopilot.documents.appendingPathComponent("autopilot"))
        // Newest first: a run folder's name starts with its date.
        runs = folders(lab.outputFolder, prefix: "run-").sorted {
            $0.lastPathComponent.dropFirst(4) > $1.lastPathComponent.dropFirst(4)
        }
    }
}

struct ResultDetail: View {
    let folder: URL
    @State private var text = "Reading…"
    @State private var share: URL?
    @State private var exporting = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            Text(text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
            if let error { Text(error).foregroundStyle(Color.danger).padding() }
        }
        .background(Color.ground)
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(exporting ? "Zipping…" : "Share logs") {
                exporting = true
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let zip = try Export.zipLogs(folder)
                        DispatchQueue.main.async { (share, exporting) = (zip, false) }
                    } catch {
                        DispatchQueue.main.async { (self.error, exporting) = ("\(error)", false) }
                    }
                }
            }
            .disabled(exporting)
        }
        .sheet(item: Binding(get: { share.map(SharedFile.init) }, set: { share = $0?.url })) { ShareSheet(url: $0.url) }
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let t = Summary.text(of: folder)
                DispatchQueue.main.async { text = t }
            }
        }
    }
}
