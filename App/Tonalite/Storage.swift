// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A drive as the library (the owner, 2026-12-14 and 17: "A drive as a library, I want it before merges"; docs/PARITY.md,
// "A drive as the library"): a folder chosen in Files, an external SSD's most often, kept as a bookmark as OpenGateLab
// keeps its output folder (TonaliteLab/Lab.swift). While it is there, what the app makes goes to it, in the same layout
// as the phone's own Documents (Takes, Videos, Pictures, Shots, Exports), so a file's key (its path from the library's
// top) means the same file on either; a file is looked for on the drive first, then on the phone. What is on the phone
// stays there. When the drive is unplugged, new files go to the phone, and those on the drive are missing until it is
// back. The library's index, thumbnails and the keychain stay on the phone. No web counterpart: the server's footage
// roots are its own folders (a drive it mounts can be one).

import Foundation
import Library
import UIKit

final class Storage: @unchecked Sendable {
    static let shared = Storage()

    /// The app's own Documents.
    let phone: URL
    private let lock = NSLock()
    /// The chosen folder, while it is reachable (its access begun), and whether one was chosen at all.
    private var drive: URL?
    private var chosen = false
    /// The folder as Files names it, its drive first; kept for when the drive is unplugged.
    private var named: String?
    private static let bookmarkKey = "storage.drive"
    private static let nameKey = "storage.drive.name"

    /// The app's Documents. A debug build launched with `-TonaliteLibrary <folder>` keeps its videos' library (the takes,
    /// videos, pictures, exports, timelines and clips' edits) in that folder of the Mac's instead: a library the stress
    /// test makes for each run and may do anything to (App/TonaliteCrawl/Stress.swift; docs/TESTING.md). Such a run
    /// starts from every setting's default and never has a server (`StandInLibrary`). Never in a release.
    static let documents: URL = {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "TonaliteLibrary") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        #endif
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }()

    private init() {
        phone = Self.documents
        refresh()
    }

    /// Where new files go: the drive while it is there, else the phone.
    var root: URL { lock.withLock { drive ?? phone } }

    /// Where files are looked for: the drive first, then the phone.
    var roots: [URL] { lock.withLock { (drive.map { [$0] } ?? []) + [phone] } }

    /// The drive's folder while it is there.
    var driveFolder: URL? { lock.withLock { drive } }

    /// A drive was chosen (it may be unplugged now).
    var hasDrive: Bool { lock.withLock { chosen } }

    /// `name` (a folder of the library: Takes, Videos, Pictures, Shots, Exports) where new files go, made if need be.
    func folder(_ name: String) -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `name` in every root, the drive's first.
    func folders(_ name: String) -> [URL] { roots.map { $0.appendingPathComponent(name, isDirectory: true) } }

    /// The file a key names (a path from a library's top): on the drive, else on the phone; nil where on neither.
    func file(_ key: String) -> URL? {
        roots.map { $0.appendingPathComponent(key) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A file's key: its path from the top of the root it is under.
    func key(of url: URL) -> String? {
        let path = url.standardizedFileURL.path
        for r in roots {
            let top = r.standardizedFileURL.path
            if path.hasPrefix(top + "/") { return String(path.dropFirst(top.count + 1)) }
        }
        return nil
    }

    /// The chosen folder looked for again (an SSD plugged in or out since): at launch and whenever the app comes back.
    /// Not to be called while a take records.
    func refresh() {
        #if DEBUG
        // The crawl's stand-in for a drive: `-TonaliteDrive <folder>`, a folder of the Mac's, no bookmark.
        if let path = UserDefaults.standard.string(forKey: "TonaliteDrive") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            lock.withLock { (drive, chosen, named) = (url, true, Self.name(of: url)) }
            return
        }
        #endif
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else {
            lock.withLock { (drive, chosen, named) = (nil, false, nil) }
            return
        }
        var stale = false
        var found: URL?
        if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) {
            let current = lock.withLock { drive }
            if url != current { _ = url.startAccessingSecurityScopedResource() }
            if (try? url.checkResourceIsReachable()) == true { found = url }
            if stale, found != nil, let fresh = try? url.bookmarkData() {
                UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
            }
        }
        let name = found.map(Self.name(of:)) ?? UserDefaults.standard.string(forKey: Self.nameKey)
        if found != nil { UserDefaults.standard.set(name, forKey: Self.nameKey) }
        let before = lock.withLock {
            defer { (drive, chosen, named) = (found, true, name) }
            return chosen ? drive != nil : nil
        }
        // Only when it changed: looked for each time the app comes back.
        if before != (found != nil) { Diagnostics.note("the drive: " + (found == nil ? "not there, files go to the phone" : "there")) }
    }

    private static func name(of url: URL) -> String {
        FolderName.shown(path: url.path, volume: (try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName)
    }

    /// A folder chosen in Files: new files go to it from now on. Nil, or why not.
    func choose(_ url: URL) -> String? {
        guard url.startAccessingSecurityScopedResource() else {
            Diagnostics.note("the drive: iOS gives no access to the folder chosen")
            return "Tonalité can't use that folder."
        }
        let data: Data
        do {
            data = try url.bookmarkData()
        } catch {
            Diagnostics.note("the drive: the folder chosen can't be kept: \(Diagnostics.why(error))")
            return "Tonalité can't keep that folder."
        }
        let name = Self.name(of: url)
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        UserDefaults.standard.set(name, forKey: Self.nameKey)
        lock.withLock { (drive, chosen, named) = (url, true, name) }
        // How it is formatted: what iOS can do with a file there depends on it.
        let format = (try? url.resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey]))?.volumeLocalizedFormatDescription
        Task.detached(priority: .utility) { Diagnostics.note("the drive: chosen\(format.map { ", \($0)" } ?? ""), \(Storage.shared.room() ?? "its room unknown")") }
        return nil
    }

    /// The drive forgotten: new files go to the phone. What is on it stays there.
    func forget() {
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
        lock.withLock {
            drive?.stopAccessingSecurityScopedResource()
            (drive, chosen, named) = (nil, false, nil)
        }
        Diagnostics.note("the drive: forgotten, files go to the phone")
    }

    // MARK: Moving the phone's files to the drive

    /// The library's folders that move: what the app makes, not its index.
    static let movable = ["Takes", "Videos", "Pictures", "Shots", "Exports"]

    /// The bytes of the phone's own library files (those that would move).
    func phoneBytes() -> Int64 {
        var total: Int64 = 0
        for name in Self.movable {
            let walk = FileManager.default.enumerator(at: phone.appendingPathComponent(name), includingPropertiesForKeys: [.fileSizeKey])
            while let url = walk?.nextObject() as? URL {
                if url.lastPathComponent == "names.json" { continue }
                total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        return total
    }

    /// The phone's library files moved to the drive, each to the same path, the phone's copy removed once the drive's
    /// is whole (a file already on the drive at that path is kept and the phone's left). `progress` gets the bytes moved.
    /// The files moved and why any failed.
    ///
    /// Each file and folder keeps its dates. `busy`: the paths of the folders a merge or a develop has in hand or waits for, which stay
    /// until the next time: moved from under it, a merge would find half of its frames gone.
    func moveToDrive(busy: Set<String>, progress: @escaping @Sendable (Int64) -> Void) async -> (moved: Int, problem: String?) {
        guard let drive = driveFolder else { return (0, "The drive isn't there.") }
        let phone = phone
        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var moved = 0, bytes: Int64 = 0
            var problem: String?
            // Why files stayed, each reason once, with how many.
            var stayed: [String: Int] = [:]
            var kept = Set<String>()
            Diagnostics.note("the drive: moving the phone's files to it")
            for name in Self.movable {
                let top = phone.appendingPathComponent(name)
                let walk = fm.enumerator(at: top, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey])
                var files: [URL] = [], folders: [(URL, [FileAttributeKey: Any])] = []
                while let url = walk?.nextObject() as? URL {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                        if busy.contains(url.standardizedFileURL.path) {
                            kept.insert(url.lastPathComponent)
                            walk?.skipDescendants()
                        } else { folders.append((url, Self.dates(url))) }
                    } else if url.lastPathComponent != "names.json" {
                        files.append(url)
                    }
                }
                for url in files {
                    let path = String(url.standardizedFileURL.path.dropFirst(phone.standardizedFileURL.path.count + 1))
                    let target = drive.appendingPathComponent(path)
                    let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    if fm.fileExists(atPath: target.path) { continue }
                    do {
                        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.copyItem(at: url, to: target)
                        try? fm.setAttributes(Self.dates(url), ofItemAtPath: target.path)
                        let copied = Int64((try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1)
                        guard copied == size else {
                            try? fm.removeItem(at: target)
                            problem = "\(url.lastPathComponent) didn't copy whole; it stays on this iPhone."
                            stayed["not copied whole", default: 0] += 1
                            continue
                        }
                        try fm.removeItem(at: url)
                        moved += 1
                        bytes += size
                        progress(bytes)
                    } catch {
                        problem = "\(url.lastPathComponent): \(error.localizedDescription)"
                        stayed[Diagnostics.why(error), default: 0] += 1
                    }
                }
                // The folders' own dates, once nothing more is put in them; and those left empty here go. The deepest first.
                for (folder, dates) in folders.sorted(by: { $0.0.path.count > $1.0.path.count }) {
                    let path = String(folder.standardizedFileURL.path.dropFirst(phone.standardizedFileURL.path.count + 1))
                    try? fm.setAttributes(dates, ofItemAtPath: drive.appendingPathComponent(path).path)
                    if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
                }
            }
            if !kept.isEmpty, problem == nil { problem = "\(kept.count) still being merged or developed: \(kept.count == 1 ? "it stays" : "they stay") on this iPhone. Move again after." }
            Diagnostics.note(String(format: "the drive: %d file(s) moved, %.2f GB", moved, Double(bytes) / 1e9)
                             + (kept.isEmpty ? "" : "; \(kept.count) still at work stayed")
                             + stayed.sorted { $0.key < $1.key }.map { "; \($0.value) stayed: \($0.key)" }.joined())
            return (moved, problem)
        }.value
    }

    /// A file's or a folder's own dates, to be put on its copy.
    private static func dates(_ url: URL) -> [FileAttributeKey: Any] {
        let a = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        return a.filter { $0.key == .creationDate || $0.key == .modificationDate }
    }

    /// Where things go, in a sentence (Settings → Library, Takes).
    var sentence: String {
        let name = lock.withLock { named }
        if let drive = driveFolder { return "New takes, videos, pictures and exports go to \(name ?? drive.lastPathComponent)." }
        if hasDrive { return "\(name ?? "The chosen folder") isn’t there (drive unplugged?): new files go to this iPhone meanwhile." }
        return "New takes, videos, pictures and exports go to this iPhone."
    }

    /// The room left where they go, "1.2 TB free of 2 TB"; nil where it can't be read. Asks the drive: not on the main thread.
    func room() -> String? {
        let onDrive = driveFolder != nil
        // What iOS would make room for by itself counts on the phone, and is 0 on a drive.
        let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        let free = onDrive ? v?.volumeAvailableCapacity.map(Int64.init) : v?.volumeAvailableCapacityForImportantUsage
        return FolderName.room(free: free, of: v?.volumeTotalCapacity.map(Int64.init))
    }
}

#if DEBUG
/// What goes with a stand-in library (`-TonaliteLibrary`, above), so that a stress run is the same whatever the
/// simulator was set to, and leaves it as it was: every setting starts from its default, the settings as they were kept
/// in the file `-TonaliteSettingsKept <file>` names (written once, when it isn't there yet); a launch with
/// `-TonaliteSettingsBack <file>` puts them back and removes the file. With the settings goes the pairing: a stress run
/// never talks to a server (YourServer.swift reads none). A test that wants one pairs by a stand-in server's link for
/// its run (App/TonaliteCrawl/ServerPanoramasCrawl.swift); the settings put back hold none of it.
enum StandInLibrary {
    /// The app was launched on a stand-in library.
    static let on = UserDefaults.standard.string(forKey: "TonaliteLibrary") != nil

    /// Before anything reads a setting (TonaliteApp's first property).
    static func begin() {
        let defaults = UserDefaults.standard
        guard let id = Bundle.main.bundleIdentifier else { return }
        if let back = defaults.string(forKey: "TonaliteSettingsBack") {
            guard let kept = NSDictionary(contentsOfFile: back) as? [String: Any] else { return }
            defaults.setPersistentDomain(kept, forName: id)
            try? FileManager.default.removeItem(atPath: back)
            return
        }
        guard on, let keep = defaults.string(forKey: "TonaliteSettingsKept") else { return }
        if !FileManager.default.fileExists(atPath: keep) {
            let now = (defaults.persistentDomain(forName: id) ?? [:]) as NSDictionary
            guard now.write(toFile: keep, atomically: true) else { return }
        }
        defaults.removePersistentDomain(forName: id)
    }
}
#endif
