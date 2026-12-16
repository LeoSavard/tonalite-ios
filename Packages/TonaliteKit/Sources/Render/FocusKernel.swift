// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Focus peaking's measure on the GPU (Shaders/Focus.metal), from the same constants as the reference
// (Develop.FocusMeasure). Tonalité's server measures the whole decode at full resolution in one piece and pools it to
// the proxy's size (tonality-editor, crates/worker/src/lib.rs, `focus_energy` then `max_pooled`). A phone can't hold
// a 48-megapixel photo whole in floats, so here the photo comes a tile at a time: each tile is a block of the mask's
// pixels, decoded at full resolution with the measure's reach around it, measured, pooled into its block of the
// mask, and let go before the next. The mask is the same as the whole picture's would be: every window is cut at
// the picture's edges, never at a tile's.

#if canImport(Metal)
import Develop
import Foundation
import Metal

public final class FocusKernel: @unchecked Sendable {
    private let luma: MTLComputePipelineState
    private let rows: MTLComputePipelineState
    private let blur: MTLComputePipelineState
    private let energy: MTLComputePipelineState
    private let pool: MTLComputePipelineState
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    /// One measure at a time: the work textures are the kernel's own.
    private let lock = NSLock()
    /// The work textures (`r32Float`), kept while the tiles stay the size: the luminance, the rows' sums and then the
    /// measure, the blur.
    private var work: (width: Int, height: Int, lum: MTLTexture, scratch: MTLTexture, blurred: MTLTexture)?

    /// A tile's side in the photo's pixels, before the reach around it: 34 MB of decoded picture and 50 MB of work
    /// textures at a time, whatever the photo's size (the loupe's largest tile is as big).
    public static let side = 2048

    public init(gpu: GPU) throws {
        luma = try gpu.pipeline("focus_luma")
        rows = try gpu.pipeline("focus_rows")
        blur = try gpu.pipeline("focus_blur")
        energy = try gpu.pipeline("focus_energy")
        pool = try gpu.pipeline("focus_pool")
        device = gpu.device
        queue = gpu.queue
    }

    /// Mirrors `FocusParams` in Focus.metal: four int2.
    private struct Params {
        var frame: SIMD2<Int32>
        var srcOrigin: SIMD2<Int32>
        var workOrigin: SIMD2<Int32>
        var block: SIMD2<Int32>
    }

    /// One tile of a measure: a block of the mask, the photo's pixels it covers, and what to decode for it. In
    /// pixels, from the top-left corner: `x`, `y`, `width`, `height`.
    public struct Tile: Sendable, Equatable {
        /// The mask's pixels this tile writes.
        public var block: SIMD4<Int>
        /// The photo's pixels under them.
        public var core: SIMD4<Int>
        /// The photo's pixels to decode: `core` with the measure's reach around it, cut at the photo's edges.
        public var read: SIMD4<Int>
    }

    /// The plan of a measure: the mask's size for a photo `width` × `height` shown at `pooledWidth` × `pooledHeight`
    /// (the photo's own size when that is no smaller), which of the photo's pixels each of the mask's covers, and the
    /// tiles, each at most about `side` of the photo's pixels a side.
    public struct Plan: Sendable {
        public let width: Int
        public let height: Int
        public let pooledWidth: Int
        public let pooledHeight: Int
        public let columns: [Range<Int>]
        public let rows: [Range<Int>]
        public let tiles: [Tile]

        public init(width: Int, height: Int, pooledWidth: Int, pooledHeight: Int, side: Int = FocusKernel.side) {
            (self.width, self.height) = (width, height)
            // Pooling never enlarges: a photo no larger than the screen's picture is its own mask.
            let pools = pooledWidth < width && pooledHeight < height && pooledWidth > 0 && pooledHeight > 0
            self.pooledWidth = pools ? pooledWidth : width
            self.pooledHeight = pools ? pooledHeight : height
            columns = FocusMeasure.spans(source: width, pooled: self.pooledWidth)
            rows = FocusMeasure.spans(source: height, pooled: self.pooledHeight)
            // A block of the mask about `side` of the photo's pixels across.
            let bw = max(1, side * self.pooledWidth / max(width, 1)), bh = max(1, side * self.pooledHeight / max(height, 1))
            var tiles: [Tile] = []
            let reach = FocusMeasure.reach
            for by in stride(from: 0, to: self.pooledHeight, by: bh) {
                for bx in stride(from: 0, to: self.pooledWidth, by: bw) {
                    let (ex, ey) = (min(bx + bw, self.pooledWidth), min(by + bh, self.pooledHeight))
                    let (x0, x1) = (columns[bx].lowerBound, columns[ex - 1].upperBound)
                    let (y0, y1) = (rows[by].lowerBound, rows[ey - 1].upperBound)
                    let (rx0, ry0) = (max(x0 - reach, 0), max(y0 - reach, 0))
                    let (rx1, ry1) = (min(x1 + reach, width), min(y1 + reach, height))
                    tiles.append(Tile(
                        block: SIMD4(bx, by, ex - bx, ey - by), core: SIMD4(x0, y0, x1 - x0, y1 - y0),
                        read: SIMD4(rx0, ry0, rx1 - rx0, ry1 - ry0)))
                }
            }
            self.tiles = tiles
        }
    }

    /// The buffers the pool pass reads for a plan: from and to along each edge, a pair a pixel of the mask.
    public func spans(_ plan: Plan) -> (columns: MTLBuffer, rows: MTLBuffer)? {
        func buffer(_ spans: [Range<Int>]) -> MTLBuffer? {
            let pairs = spans.map { SIMD2(Int32($0.lowerBound), Int32($0.upperBound)) }
            return device.makeBuffer(bytes: pairs, length: MemoryLayout<SIMD2<Int32>>.stride * max(pairs.count, 1))
        }
        guard !plan.columns.isEmpty, !plan.rows.isEmpty, let c = buffer(plan.columns), let r = buffer(plan.rows) else { return nil }
        return (c, r)
    }

    /// Encodes one tile's measure: `source` is the photo's pixels in `tile.read`, linear, as decoded; `mask` (the
    /// plan's pooled size) gets `tile.block`. False, and nothing encoded, without memory for the work textures.
    @discardableResult
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, tile: Tile, plan: Plan, spans: (columns: MTLBuffer, rows: MTLBuffer),
        mask: MTLTexture
    ) -> Bool {
        let reach = FocusMeasure.reach
        let (w, h) = (tile.core.z + 2 * reach, tile.core.w + 2 * reach)
        guard let work = work(width: w, height: h), let encoder = commands.makeComputeCommandEncoder() else { return false }
        encoder.label = "focus measure"
        var p = Params(
            frame: SIMD2(Int32(plan.width), Int32(plan.height)), srcOrigin: SIMD2(Int32(tile.read.x), Int32(tile.read.y)),
            workOrigin: SIMD2(Int32(tile.core.x - reach), Int32(tile.core.y - reach)),
            block: SIMD2(Int32(tile.block.x), Int32(tile.block.y)))
        func pass(_ pipeline: MTLComputePipelineState, _ textures: [MTLTexture], width: Int, height: Int) {
            encoder.setComputePipelineState(pipeline)
            for (i, t) in textures.enumerated() { encoder.setTexture(t, index: i) }
            encoder.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0)
            let tw = pipeline.threadExecutionWidth
            let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
            encoder.dispatchThreads(
                MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        }
        // The encoder runs its dispatches in order, so each pass reads what the one before wrote. The work textures
        // may be larger than this tile's: each pass writes the tile's part alone.
        pass(luma, [source, work.lum], width: w, height: h)
        pass(rows, [work.lum, work.scratch], width: w, height: h)
        pass(blur, [work.scratch, work.blurred], width: w, height: h)
        pass(energy, [work.lum, work.blurred, work.scratch], width: w, height: h)
        encoder.setBuffer(spans.columns, offset: 0, index: 1)
        encoder.setBuffer(spans.rows, offset: 0, index: 2)
        pass(pool, [work.scratch, mask], width: tile.block.z, height: tile.block.w)
        encoder.endEncoding()
        return true
    }

    /// The work textures for a tile `width` × `height` with its reach, made or kept.
    private func work(width: Int, height: Int) -> (lum: MTLTexture, scratch: MTLTexture, blurred: MTLTexture)? {
        if let work, work.width >= width, work.height >= height { return (work.lum, work.scratch, work.blurred) }
        let (w, h) = (max(width, work?.width ?? 0), max(height, work?.height ?? 0))
        work = nil
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d), let c = device.makeTexture(descriptor: d)
        else { return nil }
        (a.label, b.label, c.label) = ("focus luminance", "focus scratch", "focus blur")
        work = (w, h, a, b, c)
        return (a, b, c)
    }

    /// The focus mask of a photo `width` × `height` for a picture shown at `pooledWidth` × `pooledHeight`: `decode`
    /// gives each tile's pixels (`Tile.read` of the photo at full resolution, linear, as decoded, before any develop
    /// setting), one tile at a time, each let go before the next is asked for. Waits for the GPU: call it off the
    /// main thread. Nil when `cancelled` says so between two tiles, or the GPU has no memory for it. The work
    /// textures are let go at the end.
    public func measure(
        width: Int, height: Int, pooledWidth: Int, pooledHeight: Int, side: Int = FocusKernel.side,
        cancelled: () -> Bool = { false }, decode: (Tile) throws -> MTLTexture
    ) throws -> ModelMask? {
        guard width > 0, height > 0 else { return nil }
        lock.lock()
        defer {
            work = nil
            lock.unlock()
        }
        let plan = Plan(width: width, height: height, pooledWidth: pooledWidth, pooledHeight: pooledHeight, side: side)
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: plan.pooledWidth, height: plan.pooledHeight, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        // Read back at the end. A discrete GPU (an Intel Mac's) doesn't show the CPU its writes to a shared texture:
        // managed there, and synchronised.
        #if os(macOS)
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        d.storageMode = .shared
        #endif
        guard let mask = device.makeTexture(descriptor: d), let spans = spans(plan) else { return nil }
        mask.label = "focus mask"
        for tile in plan.tiles {
            if cancelled() { return nil }
            let done: Bool = try autoreleasepool {
                let source = try decode(tile)
                guard let commands = queue.makeCommandBuffer() else { return false }
                commands.label = "focus measure"
                guard encode(into: commands, source: source, tile: tile, plan: plan, spans: spans, mask: mask) else { return false }
                commands.commit()
                commands.waitUntilCompleted()
                if commands.status != .completed { throw RenderError.commandFailed(commands.error?.localizedDescription ?? "focus measure") }
                return true
            }
            guard done else { return nil }
        }
        #if os(macOS)
        if mask.storageMode == .managed, let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: mask)
            blit.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
        }
        #endif
        var values = [UInt8](repeating: 0, count: plan.pooledWidth * plan.pooledHeight)
        mask.getBytes(
            &values, bytesPerRow: plan.pooledWidth, from: MTLRegionMake2D(0, 0, plan.pooledWidth, plan.pooledHeight), mipmapLevel: 0)
        return ModelMask(width: plan.pooledWidth, height: plan.pooledHeight, values: values)
    }
}
#endif
