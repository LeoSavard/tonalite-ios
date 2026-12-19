// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Retouch on the GPU (Shaders/Retouch.metal), as Tonalité's engine runs it (crates/engine/src/retouch.rs): the photo
// copied, then each spot over its own box into a scratch the box's size, copied back, in order, so the cost is the
// spots' area, not the photo's. First of all the passes, on the linear picture.

#if canImport(Metal)
import Develop
import Metal

public final class RetouchKernel {
    private let spot: MTLComputePipelineState
    private let device: MTLDevice
    private var scratch: MTLTexture?

    public init(gpu: GPU) throws {
        spot = try gpu.pipeline("retouch_spot")
        device = gpu.device
    }

    private struct Params {
        var wb: SIMD4<Float>
        var centre: SIMD2<Float>
        var takeFrom: SIMD2<Float>
        var radius: Float
        var feather: Float
        var opacity: Float
        var kind: UInt32
        var origin: SIMD2<UInt32>
        var size: SIMD2<UInt32>
    }

    /// Copies `source` into `destination` (the same size and format) and applies `spots` in order over their boxes.
    /// False, and nothing encoded, when no spot touches the picture or the GPU has no memory for the scratch.
    @discardableResult
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, spots: [PixelSpot],
        wb: SIMD3<Float> = SIMD3(repeating: 1)
    ) -> Bool {
        let boxes = spots.compactMap { s in s.box(width: destination.width, height: destination.height).map { (s, $0) } }
        guard !boxes.isEmpty else { return false }
        let side = boxes.reduce(0) { max($0, $1.1.x1 - $1.1.x0, $1.1.y1 - $1.1.y0) }
        guard let scratch = scratch(side: side, format: destination.pixelFormat) else { return false }
        guard let copy = commands.makeBlitCommandEncoder() else { return false }
        copy.label = "retouch copy"
        copy.copy(from: source, to: destination)
        copy.endEncoding()
        for (s, b) in boxes {
            var p = Params(
                wb: SIMD4(wb.x, wb.y, wb.z, 0), centre: SIMD2(Float(s.at.x), Float(s.at.y)),
                takeFrom: SIMD2(Float(s.from.x), Float(s.from.y)), radius: Float(max(s.radius, 0.5)),
                feather: Float(s.feather), opacity: Float(s.opacity),
                kind: s.kind == .heal ? 0 : s.kind == .clone ? 1 : 2,
                origin: SIMD2(UInt32(b.x0), UInt32(b.y0)), size: SIMD2(UInt32(b.x1 - b.x0), UInt32(b.y1 - b.y0)))
            guard let encoder = commands.makeComputeCommandEncoder() else { return false }
            encoder.label = "retouch spot"
            encoder.setComputePipelineState(spot)
            encoder.setTexture(destination, index: 0)
            encoder.setTexture(scratch, index: 1)
            encoder.setBytes(&p, length: MemoryLayout<Params>.size, index: 0)
            let tw = spot.threadExecutionWidth
            let th = max(1, spot.maxTotalThreadsPerThreadgroup / tw)
            encoder.dispatchThreads(
                MTLSize(width: b.x1 - b.x0, height: b.y1 - b.y0, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
            encoder.endEncoding()
            guard let back = commands.makeBlitCommandEncoder() else { return false }
            back.label = "retouch box back"
            back.copy(
                from: scratch, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: b.x1 - b.x0, height: b.y1 - b.y0, depth: 1),
                to: destination, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: b.x0, y: b.y0, z: 0))
            back.endEncoding()
        }
        return true
    }

    /// A scratch at least `side` a side, in `format`, kept while it fits.
    private func scratch(side: Int, format: MTLPixelFormat) -> MTLTexture? {
        if let scratch, scratch.pixelFormat == format, scratch.width >= side, scratch.height >= side { return scratch }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: side, height: side, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        scratch = device.makeTexture(descriptor: d)
        scratch?.label = "retouch scratch"
        return scratch
    }
}
#endif
