// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the model masks' way from a texture or a matte to 8-bit grey (`ImageDecoder.grey`): the right way up,
// stretched to the size asked, and as stored, with no colour management.

#if canImport(Metal) && canImport(CoreImage) && canImport(Vision)
@testable import Decode
import Develop
import Foundation
import Metal
import Render
import Testing

@Suite("Model masks")
struct ModelMasksTests {
    /// A one-channel half-float texture, rows from the top. (Half floats by their bits: an Intel Mac has no Float16.)
    private func texture(_ gpu: GPU, width: Int, height: Int, halves: [UInt16]) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        let t = try #require(gpu.device.makeTexture(descriptor: d))
        halves.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 2 * width) }
        return t
    }

    @Test("A matte texture reads back upright, as stored, stretched to the size asked")
    func greyFromTexture() throws {
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        // Top row 1, bottom row 0.5: no gamma between (0.5 is 128, not 188).
        let t = try texture(gpu, width: 2, height: 2, halves: [0x3C00, 0x3C00, 0x3800, 0x3800])
        let image = try #require(ImageDecoder.upright(t, colorSpace: nil))
        let grey = try #require(decoder.grey(image, width: 4, height: 4))
        #expect(grey.values[0] == 255 && grey.values[3] == 255, "top row: \(grey.values[0..<4])")
        #expect(abs(Int(grey.values[12]) - 128) <= 1 && abs(Int(grey.values[15]) - 128) <= 1, "bottom row: \(grey.values[12..<16])")
    }

    @Test("A photo with no mattes gets none; Vision's subject is made or not, without failing")
    func photoWithoutMattes() throws {
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        // A bright disc on a dark ground: something Vision may take for a subject.
        let (w, h) = (96, 64)
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) - 48, dy = Double(y) - 32
                let v: UInt8 = dx * dx + dy * dy < 400 ? 230 : 30
                for c in 0..<3 { bytes[4 * (y * w + x) + c] = v }
            }
        }
        let url = try writePNG(bytes, width: w, height: h)
        do {
            let set = try decoder.modelMasks(url, toneMap: false)
            #expect(set.masks["sky"] == nil && set.masks["skin"] == nil && set.masks["hair"] == nil)
            if let subject = set.masks["subject"] {
                #expect(subject.width == w && subject.height == h)
                print("model masks: Vision found a subject, centre \(subject.values[32 * w + 48]), corner \(subject.values[0])")
            } else {
                print("model masks: Vision found no subject")
            }
        } catch {
            // Vision's foreground mask needs hardware some Macs lack; on them it throws, as the panel will say.
            print("model masks: Vision failed: \(error)")
        }
    }
}
#endif
