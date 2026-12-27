// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Counts the developed photo's tones on the GPU (Shaders/Histogram.metal) and reads the counts back.

#if canImport(Metal)
import ColorScience
import Foundation
import Metal

/// What the histogram shows: counts per bin of sRGB-encoded Display P3 (0 is black, 255 SDR white or brighter), and
/// how many pixels are at the screen's white or at black.
public struct HistogramData: Sendable, Equatable {
    public var red: [UInt32]
    public var green: [UInt32]
    public var blue: [UInt32]
    public var luma: [UInt32]
    public var atWhite: UInt32
    public var atBlack: UInt32
    public var total: UInt32

    public static let binCount = 256
    static let bufferCount = 4 * 256 + 2
}

public final class HistogramKernel {
    private let pipeline: MTLComputePipelineState
    private let device: MTLDevice

    public init(gpu: GPU) throws {
        pipeline = try gpu.pipeline("histogram")
        device = gpu.device
    }

    /// A buffer the counts go into, to pass to `encode` and then `read`.
    public func makeBuffer() -> MTLBuffer? {
        device.makeBuffer(length: HistogramData.bufferCount * 4, options: .storageModeShared)
    }

    /// The display-linear levels counted as at white and at black: within half an 8-bit step of the top of what the
    /// screen shows (`headroom` times SDR white) and of zero.
    public static func thresholds(headroom: Double) -> (high: Float, low: Float) {
        func decode(_ e: Double) -> Double { e <= 0.04045 ? e / 12.92 : pow((e + 0.055) / 1.055, 2.4) }
        return (Float(decode(254.5 / 255) * max(headroom, 1)), Float(decode(0.5 / 255)))
    }

    /// Counts `developed` (in the screen's linear space, Display P3, as the develop leaves it) into `buffer`, every
    /// `stride`-th pixel.
    public func encode(
        into commands: MTLCommandBuffer, developed: MTLTexture, buffer: MTLBuffer, headroom: Double, stride: Int = 2
    ) {
        memset(buffer.contents(), 0, buffer.length)
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        // The develop ends in the screen's space; the kernel's matrix is the identity.
        var matrix = Matrix3.identity.metalFloat3x3
        let t = Self.thresholds(headroom: headroom)
        var params = HistogramParams(stride: SIMD2(UInt32(stride), UInt32(stride)), hiT: t.high, loT: t.low)
        encoder.label = "histogram"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(developed, index: 0)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBytes(&matrix, length: matrix.count * MemoryLayout<Float>.stride, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<HistogramParams>.stride, index: 2)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: (developed.width + stride - 1) / stride, height: (developed.height + stride - 1) / stride, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }

    /// The counts in `buffer`, once the command buffer that filled it has completed.
    public static func read(_ buffer: MTLBuffer) -> HistogramData {
        let p = buffer.contents().bindMemory(to: UInt32.self, capacity: HistogramData.bufferCount)
        let all = Array(UnsafeBufferPointer(start: p, count: HistogramData.bufferCount))
        let n = HistogramData.binCount
        return HistogramData(
            red: Array(all[0..<n]), green: Array(all[n..<2 * n]), blue: Array(all[2 * n..<3 * n]),
            luma: Array(all[3 * n..<4 * n]), atWhite: all[1024], atBlack: all[1025],
            total: all[0..<n].reduce(0, +))
    }
}

/// Mirrors `HistogramParams` in Histogram.metal.
struct HistogramParams {
    var stride: SIMD2<UInt32>
    var hiT: Float
    var loT: Float
}
#endif
