// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photos another app hands Tonalité through the share sheet (Immich's share menu, Files, Mail): the phone's stand-in for
// the web editor opening a file from a folder or from Immich. Each is kept under a hash of its content, so the same
// photo shared again is the same photo, and its edit continues. Its type is read from what it holds, not from its
// name: an app may share a RAW under a JPEG's extension, and Apple's decoders read it as a RAW either way (checked
// with a ProRAW renamed .JPG and with no extension, 2026-12-08).

#if canImport(ImageIO) && canImport(CryptoKit)
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ReceivedFiles {
    public enum Failure: Error, CustomStringConvertible, Equatable {
        case notAPhoto(String)

        public var description: String {
            switch self {
            case let .notAPhoto(name): "“\(name)” isn’t a photo Tonalité can open."
            }
        }
    }

    /// A shared photo, kept.
    public struct Received: Sendable, Equatable {
        /// Where it is kept, named by its hash.
        public let url: URL
        /// What its edit and its place in Recent are kept under: `shared:` and its content's hash.
        public let key: String
        /// The name it came with, its extension made to say what it holds.
        public let fileName: String
        public let type: UTType
    }

    public static let keyPrefix = "shared:"

    /// Keeps the file at `incoming` in `directory`, unless the same content is already there. The directory is left
    /// out of backups.
    public static func receive(_ incoming: URL, into directory: URL) throws -> Received {
        let scoped = incoming.startAccessingSecurityScopedResource()
        defer { if scoped { incoming.stopAccessingSecurityScopedResource() } }
        guard let type = contentType(of: incoming) else { throw Failure.notAPhoto(incoming.lastPathComponent) }
        let hash = try hashOf(incoming)
        let ext = type.preferredFilenameExtension ?? incoming.pathExtension
        let kept = directory.appendingPathComponent(ext.isEmpty ? hash : "\(hash).\(ext.lowercased())")
        if !FileManager.default.fileExists(atPath: kept.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Copies of files kept elsewhere (Immich, Files): not worth a place in the phone's backup.
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            let partial = kept.appendingPathExtension("partial")
            try? FileManager.default.removeItem(at: partial)
            try FileManager.default.copyItem(at: incoming, to: partial)
            try FileManager.default.moveItem(at: partial, to: kept)
        }
        return Received(url: kept, key: keyPrefix + hash, fileName: fileName(incoming.lastPathComponent, type: type), type: type)
    }

    /// The kept file for `key`, if it is still there.
    public static func stored(_ key: String, in directory: URL) -> URL? {
        guard key.hasPrefix(keyPrefix) else { return nil }
        let hash = String(key.dropFirst(keyPrefix.count))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.first { ($0 == hash || $0.hasPrefix(hash + ".")) && !$0.hasSuffix(".partial") }
            .map { directory.appendingPathComponent($0) }
    }

    /// Lets the kept file for `key` go (it left Recent). Its edit stays: shared again, it continues.
    public static func remove(_ key: String, in directory: URL) {
        if let url = stored(key, in: directory) { try? FileManager.default.removeItem(at: url) }
    }

    /// Lets every kept file go but those of `keys` (the shared photos still in Recent), and any copy left half made.
    public static func prune(in directory: URL, keeping keys: Set<String>) {
        let hashes = Set(keys.filter { $0.hasPrefix(keyPrefix) }.map { String($0.dropFirst(keyPrefix.count)) })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names {
            let hash = name.split(separator: ".", maxSplits: 1).first.map(String.init) ?? name
            if name.hasSuffix(".partial") || !hashes.contains(hash) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    /// What the file holds, by its content (ImageIO reads the header; the name is only a hint it overrides). Nil for
    /// anything that isn't an image.
    public static func contentType(of url: URL) -> UTType? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              CGImageSourceGetCount(source) > 0
        else { return nil }
        return type
    }

    /// `name` with an extension that says what the file holds: kept when it already does, replaced (in the same
    /// case) when it names something else, added when there is none.
    public static func fileName(_ name: String, type: UTType) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        if !ext.isEmpty, let named = UTType(filenameExtension: ext), named.conforms(to: type) { return name }
        guard let wanted = type.preferredFilenameExtension else { return name }
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        let upper = !ext.isEmpty && ext == ext.uppercased()
        return "\(stem.isEmpty ? "Photo" : stem).\(upper ? wanted.uppercased() : wanted)"
    }

    /// SHA-256 of the file, read a megabyte at a time: the first 32 hexadecimal digits.
    static func hashOf(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
