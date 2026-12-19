// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sharpening and noise reduction on the GPU (Shaders/Detail.metal), from the same constants as the reference
// (Develop.DetailFilter): the picture in tiles with a margin around each (as Tonalité's engine runs them,
// crates/engine/src/detail.rs), the work in 32-bit textures made once and kept, the noise measured on the picture's
// centre by the reference's own code after a read-back. Runs on the linear picture before the develop. With mask
// layers that have a Detail of their own (`DetailMasks`; the web's `Detail::strength_map`, shaders/detail/
// strength.wgsl), each tile's strengths are drawn from the layers' masks first, and the luminance's threshold and
// the sharpening's blend read them at each pixel.

#if canImport(Metal)
import Develop
import Metal

/// The mask layers a layered detail reads: the layers' masks (`MaskKernel`: one slice a layer), what each adds
/// (`DetailStrength.layers`), and where the picture's first pixel sits (`origin`) in the frame the masks cover
/// (`frame`, in the picture's pixels).
public struct DetailMasks {
    public let texture: MTLTexture
    public let layers: [DetailLayer?]
    public let origin: SIMD2<Float>
    public let frame: SIMD2<Float>

    public init(texture: MTLTexture, layers: [DetailLayer?], origin: SIMD2<Float>, frame: SIMD2<Float>) {
        (self.texture, self.layers, self.origin, self.frame) = (texture, layers, origin, frame)
    }
}

public final class DetailKernel {
    private let toOpponent: MTLComputePipelineState
    private let strengths: MTLComputePipelineState
    private let crop: MTLComputePipelineState
    private let atrous: MTLComputePipelineState
    private let shrink: MTLComputePipelineState
    private let fromOpponent: MTLComputePipelineState
    private let luma: MTLComputePipelineState
    private let gauss: MTLComputePipelineState
    private let ratio: MTLComputePipelineState
    private let update: MTLComputePipelineState
    private let apply: MTLComputePipelineState
    private let device: MTLDevice
    private let unified: Bool

    /// A tile's side before its margin, as the web's (web/src/lib/engine/denoise.ts).
    public static let tile = 768

    /// The working textures for one tile side, kept while the side stays.
    private struct Work {
        let side: Int
        /// Opponent channels: fine, scratch, coarse.
        let opp: [MTLTexture]
        /// The details kept, two to alternate.
        let acc: [MTLTexture]
        /// The tile in linear RGB after noise reduction (or as it was).
        let linear: MTLTexture
        /// Single channels: observed, two estimates, two scratch.
        let channel: [MTLTexture]
    }
    private var work: Work?
    /// A tile's strengths (`detail_strength`), made the first time mask layers ask for one, kept while the side stays.
    private var strengthWork: MTLTexture?

    public init(gpu: GPU) throws {
        toOpponent = try gpu.pipeline("detail_to_opponent")
        strengths = try gpu.pipeline("detail_strength")
        crop = try gpu.pipeline("detail_crop")
        atrous = try gpu.pipeline("detail_atrous")
        shrink = try gpu.pipeline("detail_shrink")
        fromOpponent = try gpu.pipeline("detail_from_opponent")
        luma = try gpu.pipeline("detail_luma")
        gauss = try gpu.pipeline("detail_gauss")
        ratio = try gpu.pipeline("detail_ratio")
        update = try gpu.pipeline("detail_update")
        apply = try gpu.pipeline("detail_apply")
        device = gpu.device
        unified = gpu.device.hasUnifiedMemory
    }

    // MARK: Noise

    /// The picture's centre (at most `DetailFilter.measureSide` a side) as linear RGB triples, row by row, read
    /// back from the GPU: what the noise is measured on. Waits for the GPU. Nil if the GPU has no memory for it.
    public func centre(of source: MTLTexture, queue: MTLCommandQueue) -> (rgb: [Float], width: Int, height: Int)? {
        let w = min(source.width, DetailFilter.measureSide), h = min(source.height, DetailFilter.measureSide)
        guard w > 0, h > 0 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        #if os(macOS)
        d.storageMode = unified ? .shared : .managed
        #else
        d.storageMode = .shared
        #endif
        guard let tile = device.makeTexture(descriptor: d), let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder()
        else { return nil }
        commands.label = "detail noise centre"
        var offset = SIMD2<Int32>(Int32((source.width - w) / 2), Int32((source.height - h) / 2))
        run(encoder, crop, [source, tile], width: w, height: h) {
            encoder.setBytes(&offset, length: MemoryLayout<SIMD2<Int32>>.size, index: 0)
        }
        encoder.endEncoding()
        #if os(macOS)
        if tile.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: tile)
            blit.endEncoding()
        }
        #endif
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        var rgba = [Float](repeating: 0, count: w * h * 4)
        tile.getBytes(&rgba, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[3 * i] = rgba[4 * i]
            rgb[3 * i + 1] = rgba[4 * i + 1]
            rgb[3 * i + 2] = rgba[4 * i + 2]
        }
        return (rgb, w, h)
    }

    /// The picture's noise, measured on its centre (`DetailNoise`): the read-back and the measurement in one, for
    /// a caller that can wait (the export).
    public func noise(of source: MTLTexture, queue: MTLCommandQueue) -> DetailNoise? {
        guard let c = centre(of: source, queue: queue) else { return nil }
        return DetailNoise(rgb: c.rgb, width: c.width, height: c.height)
    }

    // MARK: The passes

    /// Encodes `detail` applied to `source` into `destination` (the same size), tile by tile. Noise reduction needs
    /// the picture's `noise`; without it only the sharpening runs. `masks`: the mask layers with a Detail of their
    /// own, added to `detail`'s amounts where their masks are; a pass runs when `detail` or a layer asks for it.
    /// False, and nothing encoded, when there is nothing to do or the GPU has no memory for the work.
    @discardableResult
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, detail: Detail, noise: DetailNoise?,
        masks: DetailMasks? = nil
    ) -> Bool {
        var detail = detail
        var layers = masks?.layers ?? []
        if noise == nil {
            detail.denoiseLuminance = 0
            detail.denoiseChroma = 0
            layers = layers.map { $0.map { DetailLayer(noise: 0, sharpness: $0.sharpness, amount: $0.amount, invert: $0.invert) } }
        }
        let layered = layers.contains { l in l.map { ($0.noise != 0 || $0.sharpness != 0) && $0.amount > 0 } ?? false }
        // Which passes run, and the tile's margin: by the most any pixel may get.
        let d = layered ? DetailStrength.most(detail, layers) : detail
        guard !d.isNoop else { return false }
        let m = DetailFilter.margin(d)
        let side = Self.tile + 2 * m
        guard let work = work(side: side), let strengthMap = layered ? strengthTexture(side: side) : work.linear,
              let encoder = commands.makeComputeCommandEncoder()
        else { return false }
        var layerUniforms: [SIMD4<Float>] = (0..<8).map { i in
            guard i < layers.count, let l = layers[i] else { return .zero }
            return SIMD4(Float(l.noise), Float(l.sharpness), Float(l.amount), l.invert ? 1 : 0)
        }
        layerUniforms.append(SIMD4(masks?.origin.x ?? 0, masks?.origin.y ?? 0, masks?.frame.x ?? 1, masks?.frame.y ?? 1))
        layerUniforms.append(SIMD4(
            Float(min(max(detail.denoiseLuminance, 0), 100) / 100), Float(min(max(detail.sharpenAmount, 0), 100) / 100),
            Float(min(layers.count, 8)), 0))
        var picture = SIMD2<Int32>(Int32(source.width), Int32(source.height))
        encoder.label = "detail"
        let stabilization = noise?.stabilization
        var stab = SIMD4<Float>(0, 0, 0, 0)
        if let p = stabilization?.params { stab = SIMD4(Float(p.a), Float(p.b), Float(p.c), 0) }
        let (sigma, radius) = DetailFilter.sharpenRadius(sigma: d.sharpenRadius)
        let iterations = min(max(d.sharpenIterations, 1), 30)
        // With layers the strengths are each pixel's (`strengthMap`): the threshold at full strength, and no one amount.
        let strength = layered ? 1 : min(max(detail.denoiseLuminance, 0), 100) / 100
        let chroma = 4.0 * min(max(detail.denoiseChroma, 0), 100) / 100
        var amount: Float = layered ? -1 : Float(min(max(detail.sharpenAmount, 0), 100) / 100)
        for ty in stride(from: 0, to: destination.height, by: Self.tile) {
            for tx in stride(from: 0, to: destination.width, by: Self.tile) {
                var offset = SIMD2<Int32>(Int32(tx - m), Int32(ty - m))
                // The picture's bounds in the tile: a blur's read past the picture's edge takes the edge, as the
                // reference clamps its indices (the tile's margin beyond the picture is never read).
                var bounds = SIMD4<Int32>(
                    Int32(max(0, m - tx)), Int32(max(0, m - ty)),
                    Int32(min(side - 1, source.width - 1 - tx + m)), Int32(min(side - 1, source.height - 1 - ty + m)))
                let linear = work.linear
                if layered, let masks {
                    run(encoder, strengths, [masks.texture, strengthMap], width: side, height: side) {
                        encoder.setBytes(&layerUniforms, length: layerUniforms.count * 16, index: 0)
                        encoder.setBytes(&offset, length: MemoryLayout<SIMD2<Int32>>.size, index: 1)
                        encoder.setBytes(&picture, length: MemoryLayout<SIMD2<Int32>>.size, index: 2)
                    }
                }
                if d.denoises, let stabilization {
                    run(encoder, toOpponent, [source, work.opp[0]], width: side, height: side) {
                        encoder.setBytes(&stab, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
                        encoder.setBytes(&offset, length: MemoryLayout<SIMD2<Int32>>.size, index: 1)
                    }
                    var fine = work.opp[0]
                    var accIn = work.acc[0], accOut = work.acc[1]
                    for (j, bandNoise) in DetailFilter.bandNoise.enumerated() {
                        let coarse = fine === work.opp[0] ? work.opp[2] : work.opp[0]
                        for axis: UInt32 in [0, 1] {
                            var stepAxis = SIMD2<UInt32>(UInt32(1 << j), axis)
                            run(encoder, atrous, [axis == 0 ? fine : work.opp[1], axis == 0 ? work.opp[1] : coarse], width: side, height: side) {
                                encoder.setBytes(&stepAxis, length: MemoryLayout<SIMD2<UInt32>>.size, index: 0)
                                encoder.setBytes(&bounds, length: MemoryLayout<SIMD4<Int32>>.size, index: 1)
                            }
                        }
                        let t = stabilization.sigma * bandNoise
                        var thresholds = SIMD4<Float>(
                            Float(3 * t * strength), Float(chroma * t * DetailFilter.chromaNoise), j == 0 ? 1 : 0, layered ? 1 : 0)
                        run(encoder, shrink, [fine, coarse, accIn, accOut, strengthMap], width: side, height: side) {
                            encoder.setBytes(&thresholds, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
                        }
                        swap(&accIn, &accOut)
                        fine = coarse
                    }
                    run(encoder, fromOpponent, [fine, accIn, work.linear], width: side, height: side) {
                        encoder.setBytes(&stab, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
                    }
                } else {
                    run(encoder, crop, [source, work.linear], width: side, height: side) {
                        encoder.setBytes(&offset, length: MemoryLayout<SIMD2<Int32>>.size, index: 0)
                    }
                }
                let observed = work.channel[0]
                var estimate = work.channel[1], next = work.channel[2]
                if d.sharpens {
                    run(encoder, luma, [linear, observed], width: side, height: side)
                    run(encoder, luma, [linear, estimate], width: side, height: side)
                    let (g1, g2) = (work.channel[3], work.channel[4])
                    for _ in 0..<iterations {
                        blur(encoder, estimate, g1, g2, sigma: sigma, radius: radius, side: side, bounds: &bounds)
                        run(encoder, ratio, [observed, g2, g1], width: side, height: side)
                        blur(encoder, g1, g2, g1, sigma: sigma, radius: radius, side: side, bounds: &bounds)
                        run(encoder, update, [estimate, g1, next], width: side, height: side)
                        swap(&estimate, &next)
                    }
                } else {
                    amount = 0
                }
                var p = ApplyParams(amount: amount, margin: Int32(m), origin: SIMD2<Int32>(Int32(tx), Int32(ty)))
                run(encoder, apply, [linear, observed, estimate, destination, strengthMap],
                    width: min(Self.tile, destination.width - tx), height: min(Self.tile, destination.height - ty)) {
                    encoder.setBytes(&p, length: MemoryLayout<ApplyParams>.size, index: 0)
                }
            }
        }
        encoder.endEncoding()
        return true
    }

    private struct ApplyParams {
        var amount: Float
        var margin: Int32
        var origin: SIMD2<Int32>
    }

    /// A Gaussian blur of `from` into `to`, across then down, through `scratch`.
    private func blur(
        _ encoder: MTLComputeCommandEncoder, _ from: MTLTexture, _ scratch: MTLTexture, _ to: MTLTexture,
        sigma: Double, radius: Int, side: Int, bounds: inout SIMD4<Int32>
    ) {
        for axis in 0..<2 {
            var p = SIMD4<Float>(Float(sigma), Float(radius), Float(axis), 0)
            run(encoder, gauss, [axis == 0 ? from : scratch, axis == 0 ? scratch : to], width: side, height: side) {
                encoder.setBytes(&p, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
                encoder.setBytes(&bounds, length: MemoryLayout<SIMD4<Int32>>.size, index: 1)
            }
        }
    }

    private func run(
        _ encoder: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState, _ textures: [MTLTexture],
        width: Int, height: Int, _ set: () -> Void = {}
    ) {
        encoder.setComputePipelineState(pipeline)
        for (i, t) in textures.enumerated() { encoder.setTexture(t, index: i) }
        set()
        let tw = pipeline.threadExecutionWidth
        let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    private func strengthTexture(side: Int) -> MTLTexture? {
        if let strengthWork, strengthWork.width == side { return strengthWork }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: side, height: side, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        strengthWork = device.makeTexture(descriptor: d)
        strengthWork?.label = "detail strengths"
        return strengthWork
    }

    private func work(side: Int) -> Work? {
        if let work, work.side == side { return work }
        work = nil
        func texture(_ format: MTLPixelFormat, _ label: String) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: side, height: side, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            let t = device.makeTexture(descriptor: d)
            t?.label = label
            return t
        }
        let opp = (0..<3).compactMap { texture(.rgba32Float, "detail opponent \($0)") }
        let acc = (0..<2).compactMap { texture(.rgba32Float, "detail kept \($0)") }
        let channel = (0..<5).compactMap { texture(.r32Float, "detail channel \($0)") }
        guard opp.count == 3, acc.count == 2, channel.count == 5, let linear = texture(.rgba32Float, "detail linear")
        else { return nil }
        work = Work(side: side, opp: opp, acc: acc, linear: linear, channel: channel)
        return work
    }
}
#endif
