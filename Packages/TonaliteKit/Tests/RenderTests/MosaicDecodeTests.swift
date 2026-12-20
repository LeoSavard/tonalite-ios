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

@Suite("A RAW decoded as the server decodes it")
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-mosaic-decode-\(ProcessInfo.processInfo.processIdentifier).dng")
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

    @Test("A mosaic too large for the device's memory is left to Core Image")
    func memory() {
        let gigabyte: UInt64 = 1 << 30
        #expect(MosaicDecode.fits(sensels: 20_800_000, memory: 4 * gigabyte))
        #expect(!MosaicDecode.fits(sensels: 48_800_000, memory: 6 * gigabyte))
        #expect(MosaicDecode.fits(sensels: 48_800_000, memory: 8 * gigabyte))
        #expect(MosaicDecode.fits(sensels: 61_000_000, memory: 12 * gigabyte))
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
