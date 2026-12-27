// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Develops a small image and reads it back to the CPU: what Match the camera compares, many times over.

#if canImport(Metal)
import Develop
import Metal

public final class OffscreenDevelop {
    private let gpu: GPU
    private let kernel: DevelopKernel
    private let localMap: LocalMapKernel
    private let hazeMap: HazeMapKernel
    private let densityMap: DensityMapKernel
    private var destination: MTLTexture?
    /// The last source's map: Match the camera develops one source many times. The source is held, so another can't
    /// take its place in memory.
    private var region: (source: MTLTexture, map: RegionMap)?
    private var haze: (source: MTLTexture, map: HazeTexture)?

    public init(gpu: GPU) throws {
        self.gpu = gpu
        kernel = try DevelopKernel(gpu: gpu)
        localMap = try LocalMapKernel(gpu: gpu)
        hazeMap = try HazeMapKernel(gpu: gpu)
        densityMap = try DensityMapKernel(gpu: gpu)
    }

    /// `source` developed with `parameters`, as linear RGB triples in the parameters' display space (Display P3 unless
    /// chosen otherwise), row by row.
    public func develop(_ source: MTLTexture, parameters: DevelopParameters) throws -> [Float] {
        let width = source.width, height = source.height
        if destination?.width != width || destination?.height != height {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            // A discrete GPU (an Intel Mac's) doesn't share memory with the CPU: managed storage, synchronised before
            // reading. iOS GPUs always share it.
            #if os(macOS)
            d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
            #else
            d.storageMode = .shared
            #endif
            destination = gpu.device.makeTexture(descriptor: d)
        }
        guard let destination, let commands = gpu.queue.makeCommandBuffer() else {
            throw RenderError.commandFailed("offscreen develop")
        }
        var map: RegionMap?
        if parameters.needsLocalMap || parameters.needsHazeMap {
            if let region, region.source === source {
                map = region.map
            } else {
                map = localMap.encode(into: commands, source: source)
                region = map.map { (source, $0) }
            }
        }
        var hazeTexture: HazeTexture?
        if parameters.needsHazeMap, let map {
            if let haze, haze.source === source, haze.map.whiteBalance == parameters.whiteBalance {
                hazeTexture = haze.map
            } else {
                hazeTexture = hazeMap.encode(into: commands, region: map, whiteBalance: parameters.whiteBalance)
                haze = hazeTexture.map { (source, $0) }
            }
        }
        let density = densityMap.encode(into: commands, source: source, parameters: parameters)
        kernel.encode(
            into: commands, source: source, destination: destination, parameters: parameters, region: map,
            haze: hazeTexture, density: density)
        #if os(macOS)
        if destination.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: destination)
            blit.endEncoding()
        }
        #endif
        commands.commit()
        commands.waitUntilCompleted()
        var rgba = [Float](repeating: 0, count: width * height * 4)
        destination.getBytes(
            &rgba, bytesPerRow: width * 16, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            rgb[3 * i] = rgba[4 * i]
            rgb[3 * i + 1] = rgba[4 * i + 1]
            rgb[3 * i + 2] = rgba[4 * i + 2]
        }
        return rgb
    }
}
#endif
