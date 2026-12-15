// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens correction and defringe on the GPU (Shaders/Lens.metal), from the same model as the reference
// (Develop.LensModel, Develop.DefringeFilter). Runs on the linear picture after Sharpening and noise and before
// the develop, as Tonalité's engine orders them.

#if canImport(Metal)
import Develop
import Metal

public final class LensKernel {
    private let remap: MTLComputePipelineState
    private let defringe: MTLComputePipelineState

    public init(gpu: GPU) throws {
        remap = try gpu.pipeline("lens_remap")
        defringe = try gpu.pipeline("lens_defringe")
    }

    private struct Params {
        var center: SIMD2<Float>
        var outOffset: SIMD2<Float>
        var inOffset: SIMD2<Float>
        var halfDiag: Float
        var zoom: Float
        var rScale: Float
        var flags: UInt32
    }

    private struct DefringeParams {
        var purple: SIMD4<Float>
        var green: SIMD4<Float>
        var reach: Int32
        var pad = SIMD3<Int32>(repeating: 0)
    }

    /// Encodes the remap of `source` into `destination` by `params` (frame pixels: the destination's first pixel
    /// sits at `params.outOffset` in the frame, the source's at `params.inOffset`). Identity parameters copy.
    public func encodeRemap(into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, params p: LensModel.Params) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "lens"
        var params = Params(
            center: SIMD2(Float(p.center.x), Float(p.center.y)), outOffset: SIMD2(Float(p.outOffset.x), Float(p.outOffset.y)),
            inOffset: SIMD2(Float(p.inOffset.x), Float(p.inOffset.y)), halfDiag: Float(p.halfDiag), zoom: Float(p.zoom),
            rScale: Float(p.rScale), flags: p.flags)
        var knots = p.knots.map { SIMD4<Float>(Float($0.x), Float($0.y), Float($0.z), Float($0.w)) }
        if knots.count != LensModel.knots { knots = LensModel.Effective.identity.knots.map { SIMD4<Float>(Float($0.x), Float($0.y), Float($0.z), Float($0.w)) } }
        encoder.setComputePipelineState(remap)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<Params>.size, index: 0)
        knots.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        dispatch(encoder, remap, width: destination.width, height: destination.height)
        encoder.endEncoding()
    }

    /// Encodes the defringe of `source` into `destination` (the same size); `longEdge` is the whole frame's, which
    /// sets the reach.
    public func encodeDefringe(into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, defringe d: Defringe, longEdge: Int) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "defringe"
        let long = Double(longEdge > 0 ? longEdge : max(source.width, source.height))
        func band(_ amount: Double, _ hue: [Double]) -> SIMD4<Float> {
            SIMD4(Float(min(max(amount, 0), 100) / 100), Float(hue[0] * .pi / 180), Float(hue[1] * .pi / 180), 0)
        }
        var params = DefringeParams(
            purple: band(d.purple, d.purpleHue), green: band(d.green, d.greenHue),
            reach: Int32(max(Int((Defringe.reach * long).rounded()), 1)))
        encoder.setComputePipelineState(defringe)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<DefringeParams>.size, index: 0)
        dispatch(encoder, defringe, width: destination.width, height: destination.height)
        encoder.endEncoding()
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let tw = pipeline.threadExecutionWidth
        let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }
}
#endif
