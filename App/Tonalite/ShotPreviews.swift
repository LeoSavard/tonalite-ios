// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library's small pictures, kept as files (the owner, 2026-12-31: "Shouldn't previews be generated upon the first image
// merge (when it's a new image) and at the time of closing the editor (for the edited images) and then saved as a small
// image?"): one for each shot's picture, made as the shot is taken or merged and again as the editor lets go of it, then as its
// edit renders it. The library reads that file and opens no DNG while it scrolls. A shot from before has its own made the
// first time it is shown: from Recent's, where it was edited and is still there, else from the picture inside the DNG.
//
// The editor works on a copy it keeps under a key of its own (Decode's ReceivedFiles): which shot a key is of is noted
// as the shot is opened (`opened`), and kept beside the pictures. In Application Support, on the phone, with the app's other
// small state: a shot's files on the drive have theirs here too.
//
// Beside the tile's, a larger one (the owner, 2027-01-02: "The library preview would have to always be held in the phone's local folder,
// but since the previews should be only a few thousand pixels that shouldn't be too heavy"): what is shown of a photo whose drive is not
// plugged in. It is made by the editor's own develop (Export), for a DNG holds none larger than a tile's: one after another while nothing
// else is going on (`Maker`), before a shot leaves for the drive, and by the editor as it lets go of one.

import Develop
import Export
import Foundation
import History
import ImageIO
import Render
import Server
import UIKit
import UniformTypeIdentifiers

final class ShotPreviews: @unchecked Sendable {
    static let shared = ShotPreviews()
    /// As wide as a tile needs at the phone's own scale.
    private static let longEdge = 480

    private let folder: URL
    private let lock = NSLock()
    /// The shot's picture (`<shot>/<file>`) of each key the editor has opened one under.
    private var shots: [String: String]
    private var listURL: URL { folder.appendingPathComponent("opened.json") }

    private init() {
        var support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        // A stand-in library's own, in it (Storage.swift).
        if StandInLibrary.on { support = Storage.documents.appendingPathComponent(".support", isDirectory: true) }
        #endif
        folder = support.appendingPathComponent("Shot previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        shots = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.appendingPathComponent("opened.json")))) ?? [:]
    }

    /// `<shot>/<file>`: the same on the phone and on the drive.
    private static func name(_ picture: URL) -> String {
        picture.deletingLastPathComponent().lastPathComponent + "/" + picture.lastPathComponent
    }

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "~") + ".jpg") }
    private func largeFile(_ name: String) -> URL { folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "~") + "~large.jpg") }

    /// What the library knows of its shots (Library's ShotIndex), beside their pictures.
    var indexFile: URL { folder.appendingPathComponent("library.json") }

    // MARK: The large one

    /// As long as the phone's screen, and some to look closer.
    static let large = 2048

    /// The large picture kept of a shot's `picture`, or the tile's where there is none yet: the file itself may be out of reach.
    func shown(of picture: URL) -> UIImage? {
        let name = Self.name(picture)
        return UIImage(contentsOfFile: largeFile(name).path) ?? UIImage(contentsOfFile: file(name).path)
    }

    /// Whether the large one is there, no older than the picture.
    func hasLarge(of picture: URL) -> Bool {
        guard let when = Self.changed(largeFile(Self.name(picture))) else { return false }
        return Self.changed(picture).map { when >= $0.addingTimeInterval(-3) } ?? true
    }

    /// Makes the large one of a shot's `picture` with its edit, or as it was taken. Off the main thread, with the app on the screen: it
    /// works on the GPU. `exporter`: one for several.
    func makeLarge(of picture: URL, by exporter: Exporter) throws {
        let name = Self.name(picture), to = largeFile(name)
        let key = lock.withLock { shots.first { $0.value == name }?.key }
        var recipe = EditRecipe()
        if let key, let edit = try? EditStore.standard().load(key) { recipe = edit.current } else { PhotoLook.kept(beside: picture)?.apply(to: &recipe) }
        let settings = ExportSettings(format: .jpeg, quality: 82, longEdge: Self.large)
        let part = to.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: part) }
        try exporter.render(source: picture, recipe: recipe, settings: settings, to: part)
        _ = try FileManager.default.replaceItemAt(to, withItemAt: part)
    }

    /// Makes those that are missing of `pictures`, before they leave for the drive; one that cannot be made has the tile's. `made`: how many
    /// are looked at, done.
    static func makeLarge(of pictures: [URL], made: @escaping @Sendable (Int) -> Void = { _ in }) async {
        await Task.detached(priority: .userInitiated) {
            var exporter: Exporter?
            for (i, picture) in pictures.enumerated() {
                if !shared.hasLarge(of: picture) {
                    if exporter == nil { exporter = (try? GPU()).flatMap { try? Exporter(gpu: $0) } }
                    guard let by = exporter else { return }
                    autoreleasepool { try? shared.makeLarge(of: picture, by: by) }
                }
                made(i + 1)
            }
        }.value
    }

    /// The photo under `key` as the editor shows it now, large.
    func editedLarge(_ image: CGImage, key: String) {
        guard let name = lock.withLock({ shots[key] }) else { return }
        write(image, to: largeFile(name))
    }

    /// Whether `key` is a photo of the camera's.
    func isShot(_ key: String) -> Bool { lock.withLock { shots[key] != nil } }

    /// Makes those that are missing, one after another, the first given first: while the app is on the screen and no camera is open, nothing
    /// merges and the phone is not hot. Asked again, it goes on with the new list.
    @MainActor final class Maker {
        static let shared = Maker()
        private var task: Task<Void, Never>?
        private var wanted: [URL] = []
        /// Those that could not be made, not tried again until the app starts anew.
        private var refused: Set<URL> = []

        func fill(_ pictures: [URL]) {
            wanted = pictures.filter { !refused.contains($0) }
            guard task == nil, !wanted.isEmpty else { return }
            task = Task {
                defer { task = nil }
                let missing = await Task.detached(priority: .utility) { [wanted] in wanted.filter { !ShotPreviews.shared.hasLarge(of: $0) } }.value
                guard !missing.isEmpty, let box = await Task.detached(priority: .utility, operation: { (try? GPU()).flatMap { try? Exporter(gpu: $0) }.map(Box.init) }).value else { return }
                wanted = missing
                var made = 0
                while !wanted.isEmpty {
                    guard isQuiet else { break }
                    let picture = wanted.removeFirst()
                    // Nil where there was nothing to do.
                    let ok = await Task.detached(priority: .utility) { () -> Bool? in
                        guard !ShotPreviews.shared.hasLarge(of: picture), FileManager.default.fileExists(atPath: picture.path) else { return nil }
                        return autoreleasepool { (try? ShotPreviews.shared.makeLarge(of: picture, by: box.exporter)) != nil }
                    }.value
                    guard let ok else { continue }
                    if ok { made += 1 } else { refused.insert(picture) }
                    // Room between two for whoever scrolls.
                    try? await Task.sleep(for: .milliseconds(500))
                }
                if made > 0 || !wanted.isEmpty { Diagnostics.note("library: \(made) large picture(s) made, \(wanted.count) left" + (refused.isEmpty ? "" : ", \(refused.count) could not be")) }
            }
        }

        /// A photo is open in the editor, which wants the GPU for itself.
        var editing = false { didSet { if !editing, oldValue { fill(wanted) } } }

        private var isQuiet: Bool {
            !editing && UIApplication.shared.applicationState == .active && !MergeQueue.shared.isBusy && !HomeNavigation.shared.camera
                && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        }

        private final class Box: @unchecked Sendable {
            let exporter: Exporter
            init(_ exporter: Exporter) { self.exporter = exporter }
        }
    }

    // MARK: Read, off the main thread

    /// The small picture of a shot's `picture`: the one kept, else made now and kept. `recent`: the picture Recent has of it, as
    /// its edit renders it, for a shot edited before these were kept.
    func image(for picture: URL, recent: URL? = nil) -> UIImage? {
        let kept = file(Self.name(picture))
        // Older than the picture, it is another's: one made again under the same name. (A drive keeps its times to two seconds.)
        if let when = Self.changed(kept), let of = Self.changed(picture), when >= of.addingTimeInterval(-3), let image = UIImage(contentsOfFile: kept.path) { return image }
        if let recent, let image = UIImage(contentsOfFile: recent.path) {
            try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.copyItem(at: recent, to: kept)
            // As new as the picture it stands for: a copy keeps its own date.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: kept.path)
            return image
        }
        // Out of reach, on a drive that is not there: what was kept of it, whatever its date.
        if Self.changed(picture) == nil { return UIImage(contentsOfFile: kept.path) }
        // The picture inside the DNG: a panorama's own may be half a gigabyte.
        guard let source = CGImageSourceCreateWithURL(picture as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Self.longEdge,
              ] as CFDictionary) else { return nil }
        write(image, to: kept)
        return UIImage(cgImage: image)
    }

    private static func changed(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func write(_ image: CGImage, to url: URL) {
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        if CGImageDestinationFinalize(to) { try? (data as Data).write(to: url, options: .atomic) }
    }

    // MARK: The editor

    /// The editor has opened `file` under `key`; noted where it is a shot's.
    func opened(_ file: URL, as key: String) {
        let top = file.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
        guard Storage.shared.folders("Shots").contains(where: { $0.standardizedFileURL == top }) else { return }
        let list = lock.withLock { () -> [String: String]? in
            guard shots[key] != Self.name(file) else { return nil }
            shots[key] = Self.name(file)
            return shots
        }
        if let list, let data = try? JSONEncoder().encode(list) { try? data.write(to: listURL, options: .atomic) }
    }

    /// The photo under `key` as its edit now renders it: a shot's small picture from now on.
    func edited(_ image: CGImage, key: String) {
        guard let name = lock.withLock({ shots[key] }) else { return }
        write(image, to: file(name))
    }

    /// A shot deleted: its small pictures go with it.
    func forget(_ shot: URL) {
        let start = shot.lastPathComponent + "/"
        let list = lock.withLock { () -> [String: String] in
            shots = shots.filter { !$0.value.hasPrefix(start) }
            return shots
        }
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: listURL, options: .atomic) }
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix(shot.lastPathComponent + "~") { try? FileManager.default.removeItem(at: old) }
    }
}
