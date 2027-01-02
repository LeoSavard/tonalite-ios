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
    /// What tells the drive's folder from another drive's: its volume's own mark, and its name; kept for when it is unplugged.
    private var mark: String?
    private static let markKey = "storage.drive.mark"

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
        // A shot half moved when the app was stopped: whole where it came from.
        sweep()
    }

    /// Where new files go: the drive while it is there, else the phone.
    var root: URL { lock.withLock { drive ?? phone } }

    /// Where files are looked for: the drive first, then the phone.
    var roots: [URL] { lock.withLock { (drive.map { [$0] } ?? []) + [phone] } }

    /// The drive's folder while it is there.
    var driveFolder: URL? { lock.withLock { drive } }

    /// A drive was chosen (it may be unplugged now).
    var hasDrive: Bool { lock.withLock { chosen } }

    /// The chosen drive as the library's index knows it (Library's ShotIndex), plugged in or not; nil where none was chosen.
    var drivePlace: (id: String, name: String)? { lock.withLock { chosen ? (mark ?? named ?? "drive", named ?? "The drive") : nil } }

    /// `name` (a folder of the library: Takes, Videos, Pictures, Shots, Exports) where new files go, made if need be.
    ///
    /// The drive is looked at first: pulled out since it was last looked for, what was taken next went to a folder that was no more.
    func folder(_ name: String) -> URL {
        if let drive = driveFolder, (try? drive.checkResourceIsReachable()) != true { refresh() }
        return (try? Self.made(name, in: root)) ?? root.appendingPathComponent(name, isDirectory: true)
    }

    /// The folder `path` names under `root`, made where it is not there; never `root` itself. With a drive pulled out a moment before, making all
    /// of the path would make a folder in the drive's place, which takes files and is lost: PhoneTestDrive found four photos gone so,
    /// with a stand-in drive (2027-01-02).
    private static func made(_ path: String, in root: URL) throws -> URL {
        var url = root
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part), isDirectory: true)
            guard mkdir(url.path, 0o755) == 0 || errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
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
            // Pulled out by the walk (`standIn(plugged:)`): chosen, and not there.
            if FileManager.default.fileExists(atPath: path + "-pulled") { return lock.withLock { (drive, chosen) = (nil, true) } }
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let back = lock.withLock {
                defer { (drive, chosen, named, mark) = (url, true, Self.name(of: url), "stand-in") }
                return chosen && drive == nil
            }
            if back { sweep() }
            return
        }
        #endif
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else {
            lock.withLock { (drive, chosen, named, mark) = (nil, false, nil, nil) }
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
        let now = found.map(Self.mark(of:)) ?? UserDefaults.standard.string(forKey: Self.markKey)
        if found != nil {
            UserDefaults.standard.set(name, forKey: Self.nameKey)
            UserDefaults.standard.set(now, forKey: Self.markKey)
        }
        let before = lock.withLock {
            defer { (drive, chosen, named, mark) = (found, true, name, now) }
            return chosen ? drive != nil : nil
        }
        // What a move left half done when the drive was pulled out.
        if before == false, found != nil { sweep() }
        // Only when it changed: looked for each time the app comes back.
        if before != (found != nil) { Diagnostics.note("the drive: " + (found == nil ? "not there, files go to the phone" : "there")) }
    }

    private static func mark(of url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        return (v?.volumeUUIDString ?? v?.volumeName ?? "") + "/" + url.lastPathComponent
    }

    /// Looks for the drive again, off the main thread, and says whether it has come or gone since: for a page that shows where things
    /// are, while it is on the screen. iOS tells no app that a drive was plugged in or pulled out.
    func changed() async -> Bool {
        let before = driveFolder
        await Task.detached(priority: .utility) { self.refresh() }.value
        return driveFolder != before
    }

    #if DEBUG
    /// The walk's drive pulled out, or put back: its folder is under another name meanwhile, so that what is being written to it fails as it
    /// would. A walk may rename it itself (LibraryCrawl).
    func standIn(plugged: Bool) {
        guard let path = UserDefaults.standard.string(forKey: "TonaliteDrive") else { return }
        let aside = path + "-pulled"
        if !plugged { rename(path, aside) } else {
            try? FileManager.default.removeItem(atPath: path)
            rename(aside, path)
        }
    }
    #endif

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
        let name = Self.name(of: url), mark = Self.mark(of: url)
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        UserDefaults.standard.set(name, forKey: Self.nameKey)
        UserDefaults.standard.set(mark, forKey: Self.markKey)
        lock.withLock { (drive, chosen, named, self.mark) = (url, true, name, mark) }
        // How it is formatted: what iOS can do with a file there depends on it.
        let format = (try? url.resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey]))?.volumeLocalizedFormatDescription
        Task.detached(priority: .utility) { Diagnostics.note("the drive: chosen\(format.map { ", \($0)" } ?? ""), \(Storage.shared.room() ?? "its room unknown")") }
        return nil
    }

    /// The drive forgotten: new files go to the phone. What is on it stays there.
    func forget() {
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
        UserDefaults.standard.removeObject(forKey: Self.markKey)
        lock.withLock {
            drive?.stopAccessingSecurityScopedResource()
            (drive, chosen, named, mark) = (nil, false, nil, nil)
        }
        Diagnostics.note("the drive: forgotten, files go to the phone")
    }

    // MARK: Shots moved between the phone and the drive

    struct Moved: Sendable {
        /// The names of those moved.
        var done: [String] = []
        /// Why the others were not; nil where all were.
        var problem: String?
    }

    /// Shots' folders, each to the drive, or to the phone. Each is copied whole under a name that is no shot's, every file as long as it was
    /// and with its dates, and only then given its own name there and taken away here: whatever happens in between, a drive pulled out or
    /// the app stopped, it is whole where it was. `progress`: how many are moved, and the bytes of this move so far.
    func move(_ folders: [URL], toDrive: Bool, progress: @escaping @Sendable (Int, Int64) -> Void = { _, _ in }) async -> Moved {
        guard let disk = driveFolder else { return Moved(problem: "The drive isn’t there.") }
        let to = toDrive ? disk : phone
        return await Task.detached(priority: .utility) { [self] in
            let fm = FileManager.default, top = to.appendingPathComponent("Shots", isDirectory: true)
            var moved = Moved(), bytes: Int64 = 0
            _ = try? Self.made("Shots", in: to)
            for folder in folders {
                let name = folder.lastPathComponent, target = top.appendingPathComponent(name, isDirectory: true)
                guard folder.deletingLastPathComponent().standardizedFileURL != top.standardizedFileURL else { continue }
                let part = top.appendingPathComponent(Self.halfway + name, isDirectory: true)
                do {
                    // Pulled out since the last one: not a folder made again where the drive was.
                    guard (try? disk.checkResourceIsReachable()) == true else { throw CocoaError(.fileNoSuchFile) }
                    // There already, and the same: what a move that ended between the copy and the taking away left.
                    if fm.fileExists(atPath: target.path) {
                        guard Self.same(folder, target) else { throw CocoaError(.fileWriteFileExists) }
                        try takeAway(folder)
                        moved.done.append(name)
                        progress(moved.done.count, bytes)
                        continue
                    }
                    let dates = Self.dates(folder)
                    if fm.fileExists(atPath: part.path) { try fm.removeItem(at: part) }
                    try fm.createDirectory(at: part, withIntermediateDirectories: false)
                    for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]) where !file.lastPathComponent.hasPrefix(".") {
                        let copy = part.appendingPathComponent(file.lastPathComponent)
                        try fm.copyItem(at: file, to: copy)
                        try? fm.setAttributes(Self.dates(file), ofItemAtPath: copy.path)
                        let (was, now) = (Self.size(file), Self.size(copy))
                        guard was == now else { throw CocoaError(.fileWriteUnknown) }
                        try Self.written(copy)
                        bytes += was
                        progress(moved.done.count, bytes)
                    }
                    try Self.written(part, all: true)
                    try fm.moveItem(at: part, to: target)
                    try Self.written(top, all: true)
                    try? fm.setAttributes(dates, ofItemAtPath: target.path)
                    try takeAway(folder)
                    moved.done.append(name)
                    progress(moved.done.count, bytes)
                } catch {
                    try? fm.removeItem(at: part)
                    Diagnostics.note("the drive: a shot not moved: \(Diagnostics.why(error))")
                    // Gone in the middle of it: nothing after it can go either.
                    if (try? disk.checkResourceIsReachable()) != true {
                        refresh()
                        let left = folders.count - moved.done.count
                        moved.problem = "The drive went away. \(left == 1 ? "1 photo stays" : "\(left) photos stay") where \(left == 1 ? "it was" : "they were")."
                        break
                    }
                    moved.problem = (error as? CocoaError)?.code == .fileWriteFileExists ? "One of them is there already." : (error as NSError).localizedDescription
                }
            }
            Diagnostics.note(String(format: "the drive: %d of %d shot(s) moved to the %@, %.2f GB", moved.done.count, folders.count, toDrive ? "drive" : "phone", Double(bytes) / 1e9)
                             + (moved.problem == nil ? "" : "; not all"))
            return moved
        }.value
    }

    /// A shot's folder taken away in one step, then its files: pulled out between two of them, the drive would keep half a shot.
    private func takeAway(_ folder: URL) throws {
        let out = folder.deletingLastPathComponent().appendingPathComponent(Self.halfway + folder.lastPathComponent, isDirectory: true)
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: folder, to: out)
        // What is left of it goes at the next `sweep`.
        try? FileManager.default.removeItem(at: out)
    }

    /// Two folders with the same files, as long.
    private static func same(_ a: URL, _ b: URL) -> Bool {
        func files(_ f: URL) -> [String: Int64]? {
            (try? FileManager.default.contentsOfDirectory(at: f, includingPropertiesForKeys: nil)).map { all in
                Dictionary(uniqueKeysWithValues: all.filter { !$0.lastPathComponent.hasPrefix(".") }.map { ($0.lastPathComponent, size($0)) })
            }
        }
        guard let one = files(a), let other = files(b) else { return false }
        return !one.isEmpty && one == other
    }

    /// Has what was written at `url` put on the drive itself, and not kept in memory for it: pulled out a moment later, it would be nowhere,
    /// for the phone's own is taken away next. `all`: the drive's own memory too.
    private static func written(_ url: URL, all: Bool = false) throws {
        let file = open(url.path, O_RDONLY)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(file) }
        if all, fcntl(file, F_FULLFSYNC) == 0 { return }
        // Not every drive's way of keeping files has it for a folder.
        guard fsync(file) == 0 || errno == EINVAL || errno == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// What a shot on its way is called until it is whole. No shot's folder is read under such a name (ShotLibrary.swift).
    static let halfway = ".moving-"

    /// Takes away what a move left half done: the whole of each is where it came from.
    private func sweep() {
        for top in folders("Shots") {
            for left in (try? FileManager.default.contentsOfDirectory(atPath: top.path)) ?? [] where left.hasPrefix(Self.halfway) {
                try? FileManager.default.removeItem(at: top.appendingPathComponent(left))
                Diagnostics.note("the drive: a shot left half moved was taken away")
            }
        }
    }

    private static func size(_ url: URL) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1 }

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
            let before = self.phoneBytes()
            // The shots whole, each in its folder.
            let shots = ((try? fm.contentsOfDirectory(at: phone.appendingPathComponent("Shots"), includingPropertiesForKeys: nil)) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
            kept = Set(shots.filter { busy.contains($0.standardizedFileURL.path) }.map(\.lastPathComponent))
            let whole = await self.move(shots.filter { !kept.contains($0.lastPathComponent) }, toDrive: true) { progress($1) }
            (moved, problem) = (whole.done.count, whole.problem)
            bytes = before - self.phoneBytes()
            for name in Self.movable where name != "Shots" {
                guard (try? drive.checkResourceIsReachable()) == true else { break }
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
                        _ = try Self.made((path as NSString).deletingLastPathComponent, in: drive)
                        try fm.copyItem(at: url, to: target)
                        try? fm.setAttributes(Self.dates(url), ofItemAtPath: target.path)
                        try Self.written(target, all: true)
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
            Diagnostics.note(String(format: "the drive: %d shot(s) and file(s) moved, %.2f GB", moved, Double(bytes) / 1e9)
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
