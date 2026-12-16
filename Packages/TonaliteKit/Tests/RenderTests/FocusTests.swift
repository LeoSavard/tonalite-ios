// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: focus peaking's measure on the GPU (FocusKernel, Focus.metal) against its reference (FocusMeasure), a
// tile at a time as the phone runs it, and the mask the whole measure gives.

#if canImport(Metal) && canImport(CoreImage)
import Decode
import Develop
import Evidence
import Foundation
import Metal
import Render
import Testing

extension RenderTests {
    /// A rectangle of an RGB picture as an `rgba32Float` texture: a tile as the decoder would give it.
    static func focusTile(_ gpu: GPU, _ rgb: [Float], width: Int, rect: SIMD4<Int>) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: rect.z, height: rect.w, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture") }
        var rgba = [Float](repeating: 1, count: rect.z * rect.w * 4)
        for y in 0..<rect.w {
            for x in 0..<rect.z {
                for c in 0..<3 { rgba[4 * (y * rect.z + x) + c] = rgb[3 * ((rect.y + y) * width + rect.x + x) + c] }
            }
        }
        t.replace(region: MTLRegionMake2D(0, 0, rect.z, rect.w), mipmapLevel: 0, withBytes: rgba, bytesPerRow: rect.z * 16)
        return t
    }

    @Test("Focus peaking: the measure in tiles matches FocusMeasure over the whole picture, as it is and pooled", arguments: [
        EvidenceCatalog.focusEnergy, EvidenceCatalog.focusPooled,
    ])
    func focusMeasure(evidenceCase: EvidenceCase) throws {
        let gpu = try GPU()
        let kernel = try FocusKernel(gpu: gpu)
        let width = evidenceCase.width!, height = evidenceCase.count / width
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.focusScene(input)
            let plan = FocusKernel.Plan(width: 128, height: 96, pooledWidth: width, pooledHeight: height, side: 32)
            #expect((plan.pooledWidth, plan.pooledHeight) == (width, height))
            #expect(plan.tiles.count >= 12)
            let spans = try #require(kernel.spans(plan))
            return try Self.throughTextures(gpu, scene, width: 128, output: (width, height)) { commands, _, destination in
                for tile in plan.tiles {
                    let source = try? Self.focusTile(gpu, scene, width: 128, rect: tile.read)
                    #expect(source != nil)
                    guard let source else { continue }
                    #expect(kernel.encode(into: commands, source: source, tile: tile, plan: plan, spans: spans, mask: destination))
                }
            }
        }
    }

    @Test("Focus peaking: the tiles cover the mask once, each with the measure's reach inside the photo")
    func focusPlan() {
        for (w, h, pw, ph, side) in [(8064, 6048, 2048, 1536, 2048), (128, 96, 50, 37, 32), (100, 60, 100, 60, 16), (33, 7, 500, 100, 8)] {
            let plan = FocusKernel.Plan(width: w, height: h, pooledWidth: pw, pooledHeight: ph, side: side)
            var covered = [Int](repeating: 0, count: plan.pooledWidth * plan.pooledHeight)
            for t in plan.tiles {
                for y in t.block.y..<(t.block.y + t.block.w) {
                    for x in t.block.x..<(t.block.x + t.block.z) { covered[y * plan.pooledWidth + x] += 1 }
                }
                #expect(t.read.x >= 0 && t.read.y >= 0 && t.read.x + t.read.z <= w && t.read.y + t.read.w <= h)
                #expect(t.read.x <= max(t.core.x - FocusMeasure.reach, 0) && t.read.x + t.read.z >= min(t.core.x + t.core.z + FocusMeasure.reach, w))
                #expect(t.read.y <= max(t.core.y - FocusMeasure.reach, 0) && t.read.y + t.read.w >= min(t.core.y + t.core.w + FocusMeasure.reach, h))
                // No tile much larger than asked for: the memory a measure takes doesn't grow with the photo.
                #expect(t.core.z <= side + 8 && t.core.w <= side + 8)
            }
            #expect(covered.allSatisfy { $0 == 1 })
            #expect(plan.pooledWidth <= w && plan.pooledHeight <= h)
        }
    }

    @Test("Focus peaking: the mask of a photo measured tile by tile is the whole photo's, to a byte's rounding")
    func focusMask() throws {
        let gpu = try GPU()
        let kernel = try FocusKernel(gpu: gpu)
        let scene = EvidenceCatalog.focusScene(EvidenceCatalog.focusPooled.inputs())
        let (w, h, pw, ph) = (128, 96, 50, 37)
        let expected = FocusMeasure.mask(
            FocusMeasure.maxPooled(FocusMeasure.energy(rgb: scene, width: w, height: h), width: w, height: h, toWidth: pw, toHeight: ph),
            width: pw, height: ph)
        var masks: [ModelMask] = []
        for side in [24, 4096] {
            var asked = 0
            let mask = try #require(try kernel.measure(width: w, height: h, pooledWidth: pw, pooledHeight: ph, side: side) { tile in
                asked += 1
                return try Self.focusTile(gpu, scene, width: w, rect: tile.read)
            })
            #expect(asked == (side == 24 ? 30 : 1))
            #expect((mask.width, mask.height) == (pw, ph))
            let worst = zip(mask.values, expected.values).map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(worst <= 1, "side \(side): \(worst) of 255 from the reference")
            masks.append(mask)
        }
        #expect(masks[0] == masks[1])
        // The scene has sharp and soft parts: the mask tells them apart at the view's threshold.
        let inFocus = expected.values.filter { Double($0) / 255 >= FocusMeasure.inFocus }.count
        #expect(inFocus > 20 && inFocus < expected.values.count / 2, "\(inFocus) of \(expected.values.count) in focus")
        // A measure stopped between two tiles gives nothing.
        var tiles = 0
        let stopped = try kernel.measure(width: w, height: h, pooledWidth: pw, pooledHeight: ph, side: 24, cancelled: { tiles >= 3 }) { tile in
            tiles += 1
            return try Self.focusTile(gpu, scene, width: w, rect: tile.read)
        }
        #expect(stopped == nil && tiles == 3)
    }

    @Test("Focus peaking: a file's mask, decoded a tile at a time, is the one a single tile gives, the right way up")
    func focusFile() throws {
        let gpu = try GPU()
        let kernel = try FocusKernel(gpu: gpu)
        // 96 × 64, mid-grey, with hard-edged stripes six pixels wide in its bottom-right quarter alone.
        let (w, h) = (96, 64)
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v: UInt8 = x >= w / 2 && y >= h / 2 && (x / 6) % 2 == 0 ? 20 : 128
                for c in 0..<3 { bytes[4 * (y * w + x) + c] = v }
            }
        }
        let url = try writePNG(bytes, width: w, height: h)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = ImageDecoder(gpu: gpu)
        let tiled = try #require(try decoder.focusMask(url, kernel: kernel, width: 48, height: 32, side: 20))
        let whole = try #require(try decoder.focusMask(url, kernel: kernel, width: 48, height: 32, side: 4096))
        #expect((tiled.width, tiled.height) == (48, 32))
        #expect(tiled == whole)
        func inFocus(_ xs: Range<Int>, _ ys: Range<Int>) -> Int {
            ys.reduce(0) { n, y in n + xs.filter { Double(tiled.values[y * 48 + $0]) / 255 >= FocusMeasure.inFocus }.count }
        }
        #expect(inFocus(24..<48, 16..<32) > 60, "the stripes' edges are sharp: \(inFocus(24..<48, 16..<32)) of 384")
        #expect(inFocus(0..<22, 0..<32) == 0 && inFocus(0..<48, 0..<14) == 0, "the flat grey is not")
        // Shown no smaller than the file: the mask is the file's size, nothing pooled.
        let own = try #require(try decoder.focusMask(url, kernel: kernel, width: 200, height: 150, side: 40))
        #expect((own.width, own.height) == (w, h))
    }

    /// With a RAW of one's own (`TONALITE_RAW_SAMPLE=/path/to/photo.dng`, `TEST_RUNNER_`-prefixed under xcodebuild):
    /// the time its focus mask takes at the phone's proxy size, by tile side, and that the tiles' sides agree.
    @Test("Focus peaking: a RAW's mask, timed by tile side",
          .enabled(if: ProcessInfo.processInfo.environment["TONALITE_RAW_SAMPLE"] != nil))
    func focusRAW() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TONALITE_RAW_SAMPLE"]!)
        let gpu = try GPU()
        let kernel = try FocusKernel(gpu: gpu)
        let decoder = ImageDecoder(gpu: gpu)
        let shown = try decoder.decode(url, maxDimension: 2048)
        let (w, h) = (shown.texture.width, shown.texture.height)
        var masks: [ModelMask] = []
        for side in [1024, 2048, 4096] {
            let start = Date()
            var tiles = 0
            let mask = try #require(try decoder.focusMask(url, kernel: kernel, width: w, height: h, side: side) {
                tiles += 1
                return false
            })
            let share = Double(mask.values.filter { Double($0) / 255 >= FocusMeasure.inFocus }.count) / Double(mask.values.count)
            print(String(
                format: "focus mask: %@ %d × %d to %d × %d, tiles of %d (%d): %.2f s, %.1f %% in focus, on %@",
                url.lastPathComponent, Int(shown.fullSize.width), Int(shown.fullSize.height), mask.width, mask.height, side, tiles,
                Date().timeIntervalSince(start), share * 100, gpu.name))
            #expect((mask.width, mask.height) == (w, h))
            masks.append(mask)
        }
        for other in masks.dropFirst() {
            // Core Image may decode a RAW's pixels a little differently from one crop to another: within a byte or two.
            let differ = zip(masks[0].values, other.values).filter { abs(Int($0) - Int($1)) > 2 }.count
            #expect(Double(differ) / Double(other.values.count) < 0.01, "\(differ) of \(other.values.count) pixels differ by tile side")
        }
    }
}
#endif
