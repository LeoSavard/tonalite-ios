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

import Foundation
import ImageIO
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
