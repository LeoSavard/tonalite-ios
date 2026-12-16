// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens blur and haze by distance on the GPU (Shaders/Depth.metal), from the same arithmetic as the reference
// (Develop's `DepthRefine`, `DepthEffects`, `DepthMap.airlight`). Translated from tonality-editor's
// crates/engine/src/depth.rs and web/src/lib/modules/depth/pass.ts (`DepthPass`: `refined`, `apply`). Runs on the
// linear picture after the lens correction and the defringe and before the develop, as Tonalité's engine orders
// them. The depth map is the caller's (`DepthMap`: nearness over the whole photo before the lens).

#if canImport(Metal)
import Develop
import Metal

public final class DepthKernel {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let unified: Bool
    private let airlightSamples: MTLComputePipelineState
    private let refine: MTLComputePipelineState
    private let down: MTLComputePipelineState
    private let gather: MTLComputePipelineState
    private let compose: MTLComputePipelineState

    public init(gpu: GPU) throws {
        device = gpu.device
        queue = gpu.queue
        unified = gpu.device.hasUnifiedMemory
        airlightSamples = try gpu.pipeline("depth_airlight")
        refine = try gpu.pipeline("depth_refine")
        down = try gpu.pipeline("depth_down")
        gather = try gpu.pipeline("depth_gather")
        compose = try gpu.pipeline("depth_compose")
    }

    private struct Params {
        var frame: SIMD4<Float>
        var haze: SIMD4<Float>
        var blur: SIMD4<Float>
        var scale: SIMD4<Float>
    }

    private struct RefineParams {
        var taps: SIMD4<Float>
        var lensFrame = SIMD4<Float>.zero
        var lensSize = SIMD4<Float>(1, 1, 0, 0)
    }

    // MARK: The map

    /// `map` on the GPU: one 16-bit channel, sampled as nearness 0…1 through a linear filter. The values go through
    /// a shared buffer into a private texture (a discrete GPU doesn't see CPU writes to a texture's own memory).
    /// Nil if the GPU has no memory for it.
    public func texture(_ map: DepthMap) -> MTLTexture? {
        let values: [UInt16] = map.nearness.map { n in
            n.isFinite ? UInt16((min(max(n, 0), 1) * 65535).rounded()) : 0
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm, width: map.width, height: map.height, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d),
              let buffer = values.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { return nil }
        texture.label = "depth map"
        commands.label = "depth map upload"
        blit.copy(
            from: buffer, sourceOffset: 0, sourceBytesPerRow: map.width * 2, sourceBytesPerImage: map.width * map.height * 2,
            sourceSize: MTLSize(width: map.width, height: map.height, depth: 1), to: texture, destinationSlice: 0,
            destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commands.commit()
        return texture
    }

    /// The photo's airlight (`DepthMap.airlight`): `photo` (the photo as decoded, in the map's frame) read at each
    /// of the map's texels on the GPU, then the mean over the farthest 3 % of the map. Waits for the GPU. Nil if the
    /// GPU has no memory for it.
    public func airlight(of photo: MTLTexture, map: DepthMap) -> SIMD3<Double>? {
        let (w, h) = (map.width, map.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        #if os(macOS)
        d.storageMode = unified ? .shared : .managed
        #else
        d.storageMode = .shared
        #endif
        guard let samples = device.makeTexture(descriptor: d), let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder()
        else { return nil }
        commands.label = "depth airlight"
        encoder.setComputePipelineState(airlightSamples)
        encoder.setTexture(photo, index: 0)
        encoder.setTexture(samples, index: 1)
        dispatch(encoder, airlightSamples, width: w, height: h)
        encoder.endEncoding()
        #if os(macOS)
        if samples.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: samples)
            blit.endEncoding()
        }
        #endif
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        var rgba = [Float](repeating: 0, count: w * h * 4)
        samples.getBytes(&rgba, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return map.airlight(samples: rgba)
    }

    // MARK: The passes

    /// Encodes the map the effects read for `photo` (the frame the effects run on, after the lens correction; a
    /// frame of `frame` pixels, which `photo` covers whole at any size) and returns it: `depth` (`texture(_:)`, a map
    /// `mapSize` texels big) with the photo's own edges, at `DepthRefine.size`, or `depth` itself when there is
    /// nothing to repair and no correction moved the picture. `lens`: the correction `photo` went through, for a
    /// frame `lensFrame` pixels big (`MaskRaster.lens`); nil when it is the picture as decoded. Depends on the photo
    /// and the map alone: a caller keeps the result while they hold. Nil if the GPU has no memory for it.
    public func encodeRefine(
        into commands: MTLCommandBuffer, photo: MTLTexture, depth: MTLTexture, frame: SIMD2<Int>,
        lens: LensModel.Params? = nil, lensFrame: SIMD2<Int> = SIMD2(1, 1)
    ) -> MTLTexture? {
        let lens = lens.flatMap { $0.knots.count == LensModel.knots ? $0 : nil }
        guard let size = DepthRefine.size(frame: frame, mapWidth: depth.width, mapHeight: depth.height, moved: lens != nil)
        else { return depth }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: size.x, height: size.y, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let refined = device.makeTexture(descriptor: d), let encoder = commands.makeComputeCommandEncoder() else { return nil }
        refined.label = "depth map, refined"
        encoder.label = "depth refine"
        var params = RefineParams(taps: SIMD4(
            Float(DepthRefine.spacing(size, mapWidth: depth.width, mapHeight: depth.height)), Float(DepthRefine.sigma), 0, 0))
        var knots: [SIMD4<Float>] = [SIMD4<Float>](repeating: SIMD4(repeating: 1), count: LensModel.knots)
        if let lens {
            params.taps.z = 1
            params.taps.w = Float(lens.rScale)
            params.lensFrame = SIMD4(Float(lens.center.x), Float(lens.center.y), Float(lens.halfDiag), Float(lens.zoom))
            params.lensSize = SIMD4(Float(lensFrame.x), Float(lensFrame.y), 0, 0)
            knots = lens.knots.map { SIMD4<Float>(Float($0.x), Float($0.y), Float($0.z), Float($0.w)) }
        }
        encoder.setComputePipelineState(refine)
        encoder.setTexture(photo, index: 0)
        encoder.setTexture(depth, index: 1)
        encoder.setTexture(refined, index: 2)
        encoder.setBytes(&params, length: MemoryLayout<RefineParams>.size, index: 0)
        knots.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        dispatch(encoder, refine, width: size.x, height: size.y)
        encoder.endEncoding()
        return refined
    }

    /// Encodes `source` with the haze and lens blur `params` describe into `destination` (the same size). `depth` is
    /// the map covering the frame `params` places `source` in, in that frame (`encodeRefine`'s). False, and nothing
    /// encoded, if the GPU has no memory for the blur's low-resolution pictures.
    @discardableResult
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, depth: MTLTexture, params p: DepthParams
    ) -> Bool {
        var params = Params(
            frame: SIMD4(Float(p.offset.x), Float(p.offset.y), Float(p.frame.x), Float(p.frame.y)),
            haze: SIMD4(Float(p.airlight.x), Float(p.airlight.y), Float(p.airlight.z), Float(p.haze)),
            blur: SIMD4(Float(p.radius), Float(p.focus), Float(p.band), p.blurs ? 1 : 0),
            scale: SIMD4(Float(max(p.scale, 1)), 0, 0, 0))
        var blurred: MTLTexture?
        var small: MTLTexture?
        if p.blurs {
            let k = max(p.scale, 1)
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: (source.width + k - 1) / k, height: (source.height + k - 1) / k, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d) else { return false }
            a.label = "depth, low resolution"
            b.label = "depth, blurred"
            (small, blurred) = (a, b)
        }
        guard let encoder = commands.makeComputeCommandEncoder() else { return false }
        encoder.label = "depth effects"
        if let small, let blurred {
            encoder.setComputePipelineState(down)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(depth, index: 1)
            encoder.setTexture(small, index: 2)
            encoder.setBytes(&params, length: MemoryLayout<Params>.size, index: 0)
            dispatch(encoder, down, width: small.width, height: small.height)
            encoder.setComputePipelineState(gather)
            encoder.setTexture(small, index: 0)
            encoder.setTexture(depth, index: 1)
            encoder.setTexture(blurred, index: 2)
            encoder.setBytes(&params, length: MemoryLayout<Params>.size, index: 0)
            dispatch(encoder, gather, width: small.width, height: small.height)
        }
        encoder.setComputePipelineState(compose)
        encoder.setTexture(source, index: 0)
        // Without blur, the last pass reads nothing from the low-resolution side: the source stands there.
        encoder.setTexture(blurred ?? source, index: 1)
        encoder.setTexture(depth, index: 2)
        encoder.setTexture(destination, index: 3)
        encoder.setBytes(&params, length: MemoryLayout<Params>.size, index: 0)
        dispatch(encoder, compose, width: destination.width, height: destination.height)
        encoder.endEncoding()
        return true
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let tw = pipeline.threadExecutionWidth
        let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }
}
#endif
