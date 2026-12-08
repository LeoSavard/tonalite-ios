// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only (ImageIO, CryptoKit): photos handed over by the share sheet, read by their content, kept by their hash.

#if canImport(ImageIO) && canImport(CryptoKit)
import CoreGraphics
import Decode
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Shared photos")
struct ReceivedFilesTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("received-\(UUID())", isDirectory: true)

    /// A 2 × 2 PNG, `shade` in every pixel, saved as `name` whatever that says it is.
    func png(named name: String, shade: UInt8 = 128) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("incoming-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let bytes = [UInt8](repeating: shade, count: 2 * 2 * 4)
        let data = NSMutableData()
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(
            width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        try (data as Data).write(to: url)
        return url
    }

    @Test("A photo shared under the wrong extension is read by what it holds, and named for it")
    func wrongExtension() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let incoming = try png(named: "IMG_0042.JPG")
        let received = try ReceivedFiles.receive(incoming, into: directory)
        #expect(received.type == .png)
        #expect(received.fileName == "IMG_0042.PNG")
        #expect(received.url.pathExtension == "png")
        #expect(received.key.hasPrefix(ReceivedFiles.keyPrefix))
        #expect(try Data(contentsOf: received.url) == Data(contentsOf: incoming))
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let bare = try ReceivedFiles.receive(try png(named: "download", shade: 7), into: directory)
        #expect(bare.fileName == "download.png")
    }

    @Test("The same photo shared twice is one photo; another is another")
    func sameContentSameKey() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try ReceivedFiles.receive(try png(named: "a.png"), into: directory)
        let again = try ReceivedFiles.receive(try png(named: "b.jpeg"), into: directory)
        let other = try ReceivedFiles.receive(try png(named: "a.png", shade: 200), into: directory)
        #expect(first.key == again.key && first.url == again.url)
        #expect(other.key != first.key)
        #expect(ReceivedFiles.stored(first.key, in: directory) == first.url)
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(kept.count == 2, "\(kept)")
        ReceivedFiles.remove(first.key, in: directory)
        #expect(ReceivedFiles.stored(first.key, in: directory) == nil)
        #expect(ReceivedFiles.stored(other.key, in: directory) == other.url)
        #expect(ReceivedFiles.stored("photo-library-id", in: directory) == nil)
    }

    @Test("Pruning keeps the photos still listed, and nothing else")
    func prune() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let kept = try ReceivedFiles.receive(try png(named: "a.png", shade: 1), into: directory)
        let gone = try ReceivedFiles.receive(try png(named: "b.png", shade: 2), into: directory)
        try Data().write(to: directory.appendingPathComponent("0123.dng.partial"))
        ReceivedFiles.prune(in: directory, keeping: [kept.key, "photo-library-id"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [kept.url.lastPathComponent])
        #expect(ReceivedFiles.stored(gone.key, in: directory) == nil)
    }

    @Test("Something that isn't a photo is refused, and nothing is kept")
    func notAPhoto() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID()).jpg")
        try Data("not a photo".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ReceivedFiles.Failure.notAPhoto(url.lastPathComponent)) {
            try ReceivedFiles.receive(url, into: directory)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("A name is kept when its extension already says what the file holds")
    func names() {
        #expect(ReceivedFiles.fileName("IMG_1.jpeg", type: .jpeg) == "IMG_1.jpeg")
        #expect(ReceivedFiles.fileName("IMG_1.jpg", type: .heic) == "IMG_1.heic")
        #expect(ReceivedFiles.fileName("IMG_1.JPG", type: .heic) == "IMG_1.HEIC")
    }
}
#endif
