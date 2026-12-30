// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Dehaze's map on the GPU (Shaders/Haze.metal, with LocalMap.metal's guided passes), from the same constants as its
// reference (Develop.HazeMap): made from the local-contrast map's averaged-down frame under the edit's white balance,
// so it is rebuilt when the white balance changes and kept while it doesn't, and read by the develop step.

#if canImport(Metal)
import ColorScience
import Develop
import Metal

/// A frame's haze map, as the develop step reads it.
public struct HazeTexture: @unchecked Sendable {
    /// The transmission's smoothed linear model (a, b) per texel, RGBA32Float, on the region map's grid.
    public let texture: MTLTexture
    /// The airlight (white-balanced, before exposure), a 1 × 1 RGBA32Float texture.
    public let air: MTLTexture
    /// The white balance the map was made under.
    public let whiteBalance: Matrix3
    /// The size of the image it was made from, in pixels.
    public let frame: SIMD2<Float>
    /// The developed image's pixels per map texel, across and down: the server's `k`, which the develop step divides by.
    public var scale: SIMD2<Float>
    /// Where the developed image's first pixel sits in the frame, in the developed image's pixels.
    public var origin = SIMD2<Float>(0, 0)

    /// The map as an image that is part of the frame reads it (`RegionMap.reading`).
    public func reading(part origin: SIMD2<Float>, ofFrame full: SIMD2<Float>) -> HazeTexture {
        var placed = self
        placed.scale = scale * full / frame
        placed.origin = origin
        return placed
    }
}

public final class HazeMapKernel {
    private let dark: MTLComputePipelineState
    private let min: MTLComputePipelineState
    private let air: MTLComputePipelineState
    private let trans: MTLComputePipelineState
    private let guided: LocalMapKernel
    private let device: MTLDevice
    /// An airlight of 1, for the first dark channel.
    private let unit: MTLTexture

    public init(gpu: GPU) throws {
        dark = try gpu.pipeline("haze_dark")
        min = try gpu.pipeline("haze_min")
        air = try gpu.pipeline("haze_air")
        trans = try gpu.pipeline("haze_trans")
        guided = try LocalMapKernel(gpu: gpu)
        device = gpu.device
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        d.usage = [.shaderRead]
        #if os(macOS)
        d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
        #else
        d.storageMode = .shared
        #endif
        guard let unit = gpu.device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("haze unit") }
        var one: [Float] = [1, 1, 1, 1]
        unit.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &one, bytesPerRow: 16)
        unit.label = "unit airlight"
        self.unit = unit
    }

    /// Encodes the haze map of the frame `region` was made from, under `whiteBalance`, into `commands`. Nil if the
    /// GPU has no memory for it.
    public func encode(into commands: MTLCommandBuffer, region: RegionMap, whiteBalance: Matrix3) -> HazeTexture? {
        encode(into: commands, region: region, whiteBalance: whiteBalance, scratch: nil)
    }

    /// The same, with `scratch`'s textures taken up again, as `LocalMapKernel`'s.
    public func encode(into commands: MTLCommandBuffer, region: RegionMap, whiteBalance: Matrix3, scratch: MapScratch?) -> HazeTexture? {
        func texture(_ label: String, _ w: Int, _ h: Int) -> MTLTexture? {
            scratch.map { $0.texture(device, width: w, height: h, label: label, format: .rgba32Float) }
                ?? LocalMapKernel.texture(device, width: w, height: h, label: label)
        }
        let small = region.small
        let (w, h) = (small.width, small.height)
        let width = Int(region.frame.x), height = Int(region.frame.y)
        guard let a = texture("haze a", w, h),
              let b = texture("haze b", w, h),
              let coarse = texture("haze coarse", w, h),
              let map = texture("haze map", w, h),
              let airlight = texture("airlight", 1, 1),
              let encoder = commands.makeComputeCommandEncoder()
        else { return nil }
        encoder.label = "haze map"
        var wb = whiteBalance.metalFloat3x3
        var omega = Float(HazeMap.omega)
        let r = UInt32(HazeMap.patch(width: width, height: height))
        func darkChannel(against air: MTLTexture) {
            LocalMapKernel.run(encoder, dark, small, a, third: air) {
                encoder.setBytes(&wb, length: MemoryLayout<Float>.size * wb.count, index: 0)
            }
            for axis: UInt32 in [0, 1] {
                var radiusAxis = SIMD2<UInt32>(r, axis)
                LocalMapKernel.run(encoder, min, axis == 0 ? a : b, axis == 0 ? b : a) {
                    encoder.setBytes(&radiusAxis, length: MemoryLayout<SIMD2<UInt32>>.size, index: 0)
                }
            }
        }
        // The dark channel against an airlight of 1, its patch minimum, the airlight from it.
        darkChannel(against: unit)
        // One threadgroup of 256 threads over the whole map, as its reduction needs.
        encoder.setComputePipelineState(air)
        encoder.setTexture(a, index: 0)
        encoder.setTexture(airlight, index: 1)
        encoder.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        // The normalised dark channel, its patch minimum, the coarse transmission, refined against the picture.
        darkChannel(against: airlight)
        LocalMapKernel.run(encoder, trans, a, coarse) { encoder.setBytes(&omega, length: MemoryLayout<Float>.size, index: 0) }
        guided.guided(
            encoder, small: small, input: coarse, radius: LocalMap.radius(width: width, height: height, share: HazeMap.refineShare),
            eps: HazeMap.refineEps, scratch: a, b, into: map)
        encoder.endEncoding()
        return HazeTexture(
            texture: map, air: airlight, whiteBalance: whiteBalance, frame: region.frame, scale: region.scale,
            origin: region.origin)
    }
}
#endif
