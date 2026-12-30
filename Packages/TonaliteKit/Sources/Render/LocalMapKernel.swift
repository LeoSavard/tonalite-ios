// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The local-contrast map on the GPU (Shaders/LocalMap.metal), from the same constants as its reference
// (Develop.LocalMap): built once per decoded photo, whatever the edit, and read by the develop step for Texture,
// Clarity and Highlights by region; its third band (`wide`) is Clarity's from the server's process version 14. Its
// averaged-down frame (`small`) is also the haze map's source (HazeMapKernel).

#if canImport(Metal)
import Develop
import Metal

/// A frame's map, as the develop step reads it.
public struct RegionMap: @unchecked Sendable {
    /// The texture band's smoothed linear model (a, b) and the clarity band's, per texel, RGBA32Float.
    public let texture: MTLTexture
    /// Clarity's wide band's smoothed linear model (a, b) per texel, RG32Float: read from process version 14 on (the
    /// server's map layer 3).
    public let wide: MTLTexture
    /// The frame averaged down to the map's grid (linear, as decoded), RGBA32Float: what the maps are made from.
    public let small: MTLTexture
    /// The size of the image it was made from, in pixels.
    public let frame: SIMD2<Float>
    /// The developed image's pixels per map texel, across and down: the server's `k` (`map_texel`), which the
    /// develop step divides by.
    public var scale: SIMD2<Float>
    /// Where the developed image's first pixel sits in the frame, in the developed image's pixels.
    public var origin = SIMD2<Float>(0, 0)

    /// The map as an image that is part of the frame reads it: `part`'s first pixel at `origin` in a frame `full`
    /// pixels across (the loupe's tile, decoded at full resolution, of a photo whose map was made from its screen
    /// proxy).
    public func reading(part origin: SIMD2<Float>, ofFrame full: SIMD2<Float>) -> RegionMap {
        var placed = self
        placed.scale = scale * full / frame
        placed.origin = origin
        return placed
    }
}

public final class LocalMapKernel {
    private let small: MTLComputePipelineState
    private let stats: MTLComputePipelineState
    private let box: MTLComputePipelineState
    private let coef: MTLComputePipelineState
    private let pack: MTLComputePipelineState
    private let device: MTLDevice

    public init(gpu: GPU) throws {
        small = try gpu.pipeline("localmap_small")
        stats = try gpu.pipeline("localmap_stats")
        box = try gpu.pipeline("localmap_box")
        coef = try gpu.pipeline("localmap_coef")
        pack = try gpu.pipeline("localmap_pack")
        device = gpu.device
    }

    /// A map-sized RGBA32Float texture on the GPU (or of another format: the wide band's two channels).
    static func texture(
        _ device: MTLDevice, width: Int, height: Int, label: String, format: MTLPixelFormat = .rgba32Float
    ) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)
        t?.label = label
        return t
    }

    /// Runs `pipeline` over `to`'s texels, `from` at texture 0, `to` at 1, the optional third texture at 2.
    static func run(
        _ encoder: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState, _ from: MTLTexture, _ to: MTLTexture,
        third: MTLTexture? = nil, _ set: () -> Void = {}
    ) {
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(from, index: 0)
        encoder.setTexture(to, index: 1)
        if let third { encoder.setTexture(third, index: 2) }
        set()
        let tw = pipeline.threadExecutionWidth
        let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
        encoder.dispatchThreads(
            MTLSize(width: to.width, height: to.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    /// The guided filter's smoothed coefficients (a, b) of `input`'s first channel against `small`'s log luminance
    /// (`LocalMap.guided`), windows of radius `r`, into `out`; `a` and `b` are scratch of the same size. Self-guided
    /// without an input.
    func guided(
        _ encoder: MTLComputeCommandEncoder, small: MTLTexture, input: MTLTexture?, radius r: Int, eps: Double,
        scratch a: MTLTexture, _ b: MTLTexture, into out: MTLTexture
    ) {
        var selfGuided: UInt32 = input == nil ? 1 : 0
        var epsilon = Float(eps)
        func boxed(_ from: MTLTexture, _ to: MTLTexture, axis: UInt32) {
            var radiusAxis = SIMD2<UInt32>(UInt32(r), axis)
            Self.run(encoder, box, from, to) { encoder.setBytes(&radiusAxis, length: MemoryLayout<SIMD2<UInt32>>.size, index: 0) }
        }
        // The statistics into a, boxed (a → b → a), the model (a → b), boxed (b → a → out).
        Self.run(encoder, stats, small, a, third: input ?? small) {
            encoder.setBytes(&selfGuided, length: MemoryLayout<UInt32>.size, index: 0)
        }
        boxed(a, b, axis: 0)
        boxed(b, a, axis: 1)
        Self.run(encoder, coef, a, b) { encoder.setBytes(&epsilon, length: MemoryLayout<Float>.size, index: 0) }
        boxed(b, a, axis: 0)
        boxed(a, out, axis: 1)
    }

    /// Encodes `source`'s map (linear Rec. 2020, as decoded) into `commands`. Nil if the GPU has no memory for it.
    public func encode(into commands: MTLCommandBuffer, source: MTLTexture) -> RegionMap? { encode(into: commands, source: source, scratch: nil) }

    /// The same, with `scratch`'s textures taken up again: the map is then this source's until the next is encoded.
    public func encode(into commands: MTLCommandBuffer, source: MTLTexture, scratch: MapScratch?) -> RegionMap? {
        func texture(_ label: String, _ w: Int, _ h: Int, _ format: MTLPixelFormat = .rgba32Float) -> MTLTexture? {
            scratch.map { $0.texture(device, width: w, height: h, label: label, format: format) }
                ?? Self.texture(device, width: w, height: h, label: label, format: format)
        }
        let width = source.width, height = source.height
        let k = LocalMap.scale(width: width, height: height)
        let w = (width + k - 1) / k, h = (height + k - 1) / k
        guard let small = texture("small frame", w, h),
              let a = texture("map scratch a", w, h),
              let b = texture("map scratch b", w, h),
              let fine = texture("texture band", w, h),
              let map = texture("region map", w, h),
              let wide = texture("clarity wide band", w, h, .rg32Float),
              let encoder = commands.makeComputeCommandEncoder()
        else { return nil }
        encoder.label = "region map"
        var scale = UInt32(k)
        Self.run(encoder, self.small, source, small) { encoder.setBytes(&scale, length: MemoryLayout<UInt32>.size, index: 0) }
        guided(
            encoder, small: small, input: nil, radius: LocalMap.radius(width: width, height: height, share: LocalMap.textureRadiusShare),
            eps: LocalMap.textureEps, scratch: a, b, into: fine)
        guided(
            encoder, small: small, input: nil, radius: LocalMap.radius(width: width, height: height), eps: LocalMap.eps,
            scratch: a, b, into: map)
        guided(
            encoder, small: small, input: nil,
            radius: LocalMap.radius(width: width, height: height, share: LocalMap.wideRadiusShare), eps: LocalMap.wideEps,
            scratch: a, b, into: wide)
        // Both bands side by side: the texture band's (a, b) then the clarity band's, as the reference packs them.
        Self.run(encoder, pack, fine, a, third: map)
        encoder.endEncoding()
        return RegionMap(
            texture: a, wide: wide, small: small, frame: SIMD2(Float(width), Float(height)), scale: SIMD2(Float(k), Float(k)))
    }
}
#endif
