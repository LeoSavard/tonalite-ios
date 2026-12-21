// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: a RAW the phone unpacks goes through the server's decode (Decode's MosaicDecode), and comes out the
// picture the plain Swift ingest makes of the same file, upright, through the camera's matrix.

#if canImport(Metal)
import ColorScience
@testable import Decode
import Evidence
import Foundation
import Metal
import RawDecode
import Render
import Still
import Testing

// One at a time: the tests share the decoder's one kept RAW picture (`MosaicDecode`'s state, as the editor has one
// photo open), which one test forgetting while another reads from it would make the samples be asked for twice.
@Suite("A RAW decoded as the server decodes it", .serialized)
struct MosaicDecodeTests {
    /// The ingest evidence case's scene as a DNG the camera would write, turned a quarter.
    static func photo() throws -> (url: URL, data: Data) {
        let (m, wb) = EvidenceCatalog.ingestMosaic(EvidenceCatalog.ingestBayer.inputs(), shifted: false)
        var photo = MosaicDNG(
            width: m.width, height: m.height, sensels: m.data, pattern: [0, 1, 1, 2], black: 64, white: 4095,
            cameraToXYZ: [0.6, 0.3, 0.1, 0.25, 0.7, 0.05, 0.02, 0.1, 0.9])
        photo.asShotNeutral = wb.map { 1 / $0 }
        photo.orientation = 6
        let data = try photo.data()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-mosaic-decode-\(UUID().uuidString).dng")
        try data.write(to: url)
        return (url, data)
    }

    static func read(_ gpu: GPU, _ texture: MTLTexture) throws -> [Float] {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: texture.width, height: texture.height, mipmapped: false)
        d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
        guard let shared = gpu.device.makeTexture(descriptor: d), let commands = gpu.queue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder()
        else { throw RenderError.commandFailed("read") }
        blit.copy(from: texture, to: shared)
        if shared.storageMode == .managed { blit.synchronize(resource: shared) }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var halves = [UInt16](repeating: 0, count: texture.width * texture.height * 4)
        shared.getBytes(&halves, bytesPerRow: texture.width * 8, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return halves.map { Half.value($0) }
    }

    /// The largest ΔE2000 between a decoded texture (linear Rec. 2020) and the reference picture through `matrix`.
    static func difference(_ got: [Float], _ want: LinearPicture, _ matrix: Matrix3) -> Double {
        var worst = 0.0
        let toXYZ = RGBColorSpace.rec2020.toXYZ
        for i in 0..<(want.width * want.height) {
            let a = SIMD3(Double(got[i * 4]), Double(got[i * 4 + 1]), Double(got[i * 4 + 2]))
            let b = matrix * SIMD3(Double(want.data[i * 4]), Double(want.data[i * 4 + 1]), Double(want.data[i * 4 + 2]))
            worst = max(worst, DeltaE.ciede2000(Lab(xyz: toXYZ * b), Lab(xyz: toXYZ * a)))
        }
        return worst
    }

    @Test("At full size and reduced, upright, the ingest's picture through the camera's matrix")
    func decodes() throws {
        let (url, data) = try Self.photo()
        defer { try? FileManager.default.removeItem(at: url) }
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        let raw = try DNGFile.unpack(data)
        let matrix = raw.camera.proxyMatrix(developed: false)
        #expect(ImageDecoder.rawDecode(of: url) == .tonalite)

        let full = try decoder.decode(url, maxDimension: 4096)
        #expect(full.isRAW && full.rawDecode == .tonalite && !full.carriesToneMap)
        #expect(full.texture.width == 96 && full.texture.height == 128 && full.fullSize == CGSize(width: 96, height: 128))
        let reference = try Ingest.demosaic(raw.mosaic, wb: raw.wb)
        let dFull = Self.difference(try Self.read(gpu, full.texture), reference.oriented(raw.mosaic.flip), matrix)
        // The working image is half floats again after the matrix: a step of one in a dark value is the 0.1 seen.
        #expect(dFull < 0.2, "full size: ΔE2000 \(dFull)")
        #expect(abs(full.asShot.x - raw.camera.asShot.x) < 1e-9)

        let small = try decoder.decode(url, maxDimension: 64)
        #expect(small.texture.width == 48 && small.texture.height == 64 && small.fullSize == CGSize(width: 96, height: 128))
        let dSmall = Self.difference(try Self.read(gpu, small.texture), reference.reduced(longEdge: 64).oriented(raw.mosaic.flip), matrix)
        #expect(dSmall < 0.2, "reduced: ΔE2000 \(dSmall)")

        // The loupe's tile: a square of the full size, from the picture kept.
        let tile = try decoder.decodeRegion(url, center: CGPoint(x: 0.5, y: 0.5), size: 32)
        #expect(tile.texture.width == 32 && tile.texture.height == 32 && tile.isRAW)
        ImageDecoder.forgetRawPicture()
    }

    /// A server photo's picture (Server's ServerMosaic, the server's S-23): the mosaic and numbers handed in, as the
    /// server sends them, make the picture the file's own unpack makes; its clip level is the one given.
    @Test("A mosaic unpacked elsewhere, with its numbers, is the file's picture")
    func fromAnotherUnpack() throws {
        let (url, data) = try Self.photo()
        defer { try? FileManager.default.removeItem(at: url) }
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        let raw = try DNGFile.unpack(data)
        let clip = Levels.clipLevel(raw.mosaic)
        let fromFile = try decoder.decode(url, maxDimension: 64)
        ImageDecoder.forgetRawPicture()
        var asked = 0
        let given = try decoder.decode(mosaicKey: "k|\"e\"", sensels: raw.mosaic.width * raw.mosaic.height, maxDimension: 64, label: "server") {
            asked += 1
            return (raw.mosaic, raw.wb, clip, raw.camera)
        }
        #expect(asked == 1 && given.isRAW && given.rawDecode == .tonalite && given.fullSize == fromFile.fullSize)
        #expect(given.texture.width == fromFile.texture.width && given.texture.height == fromFile.texture.height)
        #expect(try Self.read(gpu, given.texture) == Self.read(gpu, fromFile.texture), "the same picture")
        // Another clip level is taken as given, not measured again: the picture changes.
        let other = try decoder.decode(mosaicKey: "k|\"f\"", sensels: raw.mosaic.width * raw.mosaic.height, maxDimension: 64, label: "server") {
            (raw.mosaic, raw.wb, clip * 0.5, raw.camera)
        }
        #expect(try Self.read(gpu, other.texture) != Self.read(gpu, fromFile.texture))
        // Too large for the device: refused before the samples are asked for.
        #expect(throws: (any Error).self) {
            try decoder.decode(mosaicKey: "k", sensels: Int.max / 64, maxDimension: 64, label: "server") {
                asked += 1
                return (raw.mosaic, raw.wb, clip, raw.camera)
            }
        }
        #expect(asked == 1)
        ImageDecoder.forgetRawPicture()
    }

    /// The loupe's tile of a server photo (`PhotoSource.mosaic`): the same pixels as the tile of the file opened on
    /// the phone, from the picture kept under the key the screen's picture was decoded with (the samples are not
    /// asked for again), with or without a lens margin; the focus measure reads it too.
    @Test("The loupe's tile of a mosaic unpacked elsewhere is the file's tile")
    func loupeFromAnotherUnpack() throws {
        let (url, data) = try Self.photo()
        defer { try? FileManager.default.removeItem(at: url) }
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        let raw = try DNGFile.unpack(data)
        let clip = Levels.clipLevel(raw.mosaic)
        let centre = CGPoint(x: 0.3, y: 0.7)
        let fromFile = try decoder.decodeRegion(url, center: centre, size: 40)
        ImageDecoder.forgetRawPicture()
        let asked = Counter()
        let source = PhotoSource.mosaic(key: "k|\"e\"", sensels: raw.mosaic.width * raw.mosaic.height) {
            asked.add()
            return (raw.mosaic, raw.wb, clip, raw.camera)
        }
        let tile = try decoder.decodeRegion(source, center: centre, size: 40)
        #expect(tile.isRAW && tile.fullSize == fromFile.fullSize && tile.asShot == fromFile.asShot)
        #expect(tile.placement?.origin == fromFile.placement?.origin && tile.placement?.frame == fromFile.placement?.frame)
        #expect(try Self.read(gpu, tile.texture) == Self.read(gpu, fromFile.texture), "the same pixels")
        // A margin read around it for a lens correction, and a second tile: from the picture kept.
        let margin = try decoder.decodeRegion(source, center: centre, size: 40) { tile, _ in tile.insetBy(dx: -4, dy: -4) }
        #expect(margin.texture.width == 48 && margin.shown?.origin == CGPoint(x: 4, y: 4))
        #expect(asked.value == 1, "the samples were read \(asked.value) times")
        ImageDecoder.forgetRawPicture()
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.withLock { n += 1 } }
        var value: Int { lock.withLock { n } }
    }

    @Test("A mosaic too large for the device's memory is left to Core Image")
    func memory() {
        let gigabyte: UInt64 = 1 << 30
        #expect(MosaicDecode.fits(sensels: 20_800_000, memory: 4 * gigabyte))
        #expect(!MosaicDecode.fits(sensels: 48_800_000, memory: 6 * gigabyte))
        #expect(MosaicDecode.fits(sensels: 48_800_000, memory: 8 * gigabyte))
        #expect(MosaicDecode.fits(sensels: 61_000_000, memory: 12 * gigabyte))
    }

    @Test("An Adobe DNG opened teaches the device its camera; another DNG teaches nothing")
    func learns() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-learned-\(UUID().uuidString)", isDirectory: true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-adobe-\(UUID().uuidString).dng")
        defer {
            RawCameras.keepLearned(in: nil)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: url)
        }
        var dng = MosaicDNG(
            width: 8, height: 8, sensels: [UInt16](repeating: 500, count: 64), pattern: [0, 1, 1, 2], black: 64, white: 4095,
            cameraToXYZ: [0.6, 0.3, 0.1, 0.25, 0.7, 0.05, 0.02, 0.1, 0.9])
        (dng.make, dng.model) = ("TESTMAKER", "TESTMAKER T1")
        // Not Adobe's: nothing learned, nothing written.
        try dng.write(to: url)
        RawCameras.keepLearned(in: folder)
        #expect(RawCameras.learn(from: try Data(contentsOf: url), url: url) == nil)
        #expect(CameraLibrary.load(folder).entries.isEmpty)

        dng.software = "Adobe Lightroom 8.3.1 (Macintosh)"
        try dng.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: url.path)
        // Through the decoder, as the editor opens it.
        _ = MosaicDecode.load(url, maxDimension: 64)
        ImageDecoder.forgetRawPicture()
        let learned = CameraLibrary.load(folder).entries
        #expect(learned.count == 1 && learned.first?.sources.first?.file == url.lastPathComponent)
        #expect(RawCameras.library.entries(make: "TESTMAKER", model: "TESTMAKER T1").map(\.layer) == [.learned])
        // Offered once a run: the same file again is not read again.
        #expect(RawCameras.learn(from: try Data(contentsOf: url), url: url) == nil)
    }

    /// A real NEF (`TONALITE_NEF_FILE`, a Nikon D5's): the phone's own unpack, through the camera's entry, and the
    /// server's decode, not Core Image's.
    @Test("A NEF of a camera with an entry is decoded as the server decodes it",
          .enabled(if: ProcessInfo.processInfo.environment["TONALITE_NEF_FILE"] != nil))
    func nef() throws {
        let url = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["TONALITE_NEF_FILE"]))
        #expect(ImageDecoder.rawDecode(of: url) == .tonalite)
        let decoded = try ImageDecoder(gpu: try GPU()).decode(url, maxDimension: 1024)
        defer { ImageDecoder.forgetRawPicture() }
        let raw = try RawFile.unpack(try Data(contentsOf: url))
        let upright = Orientation.size(width: raw.mosaic.width, height: raw.mosaic.height, flip: raw.mosaic.flip)
        #expect(decoded.isRAW && decoded.rawDecode == .tonalite)
        #expect(decoded.fullSize == CGSize(width: upright.width, height: upright.height))
        #expect(max(decoded.texture.width, decoded.texture.height) == 1024)

        // The loupe on the same NEF from the server's mosaic (here the phone's own unpack in the server's shape: its
        // samples, levels, white balance, measured clip level and camera colour): the same pixels as from the file.
        let decoder = ImageDecoder(gpu: try GPU())
        let centre = CGPoint(x: 0.62, y: 0.41)
        let fromFile = try decoder.decodeRegion(url, center: centre, size: 256)
        ImageDecoder.forgetRawPicture()
        let source = PhotoSource.mosaic(key: "nef|\"e\"", sensels: raw.mosaic.width * raw.mosaic.height) {
            (raw.mosaic, raw.wb, Levels.clipLevel(raw.mosaic), raw.camera)
        }
        let tile = try decoder.decodeRegion(source, center: centre, size: 256)
        #expect(tile.placement?.origin == fromFile.placement?.origin)
        #expect(try Self.read(decoder.gpu, tile.texture) == Self.read(decoder.gpu, fromFile.texture), "the same pixels")
    }

    @Test("A file the phone doesn't unpack is not claimed")
    func others() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-not-a-raw-\(ProcessInfo.processInfo.processIdentifier).dng")
        try Data([0x49, 0x49, 42, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ImageDecoder.rawDecode(of: url) == nil)
    }
}
#endif
