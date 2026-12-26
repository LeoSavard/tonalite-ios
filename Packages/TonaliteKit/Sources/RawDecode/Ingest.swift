// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The ingest, in plain Swift: a mosaic to camera-native linear RGB as Tonalité's server develops one on its GPU
// (tonality-editor, crates/engine/src/ingest.rs: `phase`, `crop_region`, `Ingest::demosaic`, `encode_demosaic`,
// `proxy`, translated; the passes themselves are in IngestPasses.swift). The order of the passes, their sizes and
// their parameters follow that file: a change there is a change here. This is the reference the Metal ingest is
// held to (docs/CI.md), and what a machine without a GPU runs.

import Foundation

public enum Ingest {
    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// The crop that puts a mosaic on the phase the passes expect (RGGB; for X-Trans the 3 × 3 block phase), and the
    /// size left: whole 2 × 2 or 3 × 3 blocks.
    public struct Phase: Sendable, Equatable {
        public var x, y, width, height: Int
        /// 0 Bayer, 1 X-Trans.
        public var sensor: Int
        /// One pixel of the ingest's output for each `scale` × `scale` block of the mosaic (3 for X-Trans, binned).
        public var scale: Int { sensor == 1 ? 3 : 1 }
    }

    public static func phase(width: Int, height: Int, pattern: [UInt8], period: Int) throws -> Phase {
        func colour(_ y: Int, _ x: Int) -> Int {
            let c = Int(pattern[(y % period) * 6 + x % period])
            return c == 3 ? 1 : c
        }
        if period == 2 {
            for (oy, ox) in [(0, 0), (0, 1), (1, 0), (1, 1)] {
                if colour(oy, ox) == 0, colour(oy, ox + 1) == 1, colour(oy + 1, ox) == 1, colour(oy + 1, ox + 1) == 2 {
                    return Phase(x: ox, y: oy, width: (width - ox) / 2 * 2, height: (height - oy) / 2 * 2, sensor: 0)
                }
            }
            throw Failure("unsupported Bayer layout")
        }
        // X-Trans: greens at the corners and centre of each 3 × 3 block, blue left and right of the centre on even
        // blocks and red above and below it, swapped on odd ones.
        for oy in 0..<6 {
            for ox in 0..<6 {
                func green(_ x: Int, _ y: Int) -> Bool { colour(oy + y, ox + x) == 1 }
                func block(_ bx: Int, _ by: Int) -> Bool {
                    let (x0, y0) = (bx * 3, by * 3)
                    let greens = green(x0, y0) && green(x0 + 2, y0) && green(x0 + 1, y0 + 1) && green(x0, y0 + 2) && green(x0 + 2, y0 + 2)
                    let (side, cap) = (bx + by) % 2 == 0 ? (2, 0) : (0, 2)
                    return greens && colour(oy + y0 + 1, ox + x0) == side && colour(oy + y0 + 1, ox + x0 + 2) == side
                        && colour(oy + y0, ox + x0 + 1) == cap && colour(oy + y0 + 2, ox + x0 + 1) == cap
                }
                if block(0, 0), block(1, 0), block(0, 1), block(1, 1) {
                    return Phase(x: ox, y: oy, width: (width - ox) / 3 * 3, height: (height - oy) / 3 * 3, sensor: 1)
                }
            }
        }
        throw Failure("unsupported X-Trans layout")
    }

    /// The part of the ingest's output that is the mosaic's crop, or nil for all of it: the output starts at the
    /// phase's offset and has one pixel for each `scale` × `scale` block, and the crop keeps the pixels whose block
    /// lies inside it.
    public static func cropRegion(_ crop: RawMosaic.Rect?, phase: Phase, output: (width: Int, height: Int)) -> RawMosaic.Rect? {
        guard let crop else { return nil }
        let scale = phase.scale
        func first(_ c: Int, _ offset: Int) -> Int { (max(c - offset, 0) + scale - 1) / scale }
        func end(_ c: Int, _ offset: Int, _ size: Int) -> Int { min(max(c - offset, 0) / scale, size) }
        let x0 = first(crop.x, phase.x), y0 = first(crop.y, phase.y)
        let x1 = end(crop.x + crop.width, phase.x, output.width), y1 = end(crop.y + crop.height, phase.y, output.height)
        let region = RawMosaic.Rect(x: x0, y: y0, width: max(x1 - x0, 0), height: max(y1 - y0, 0))
        guard region.width > 0, region.height > 0,
              region != RawMosaic.Rect(x: 0, y: 0, width: output.width, height: output.height) else { return nil }
        return region
    }

    /// What every pass reads (the server's `IngestParams`), for a mosaic already cropped to its phase.
    public struct Parameters: Sendable, Equatable {
        public var width, height: Int
        public var black: [Float]
        /// As-shot white balance multipliers (red, green, blue, green), green 1.
        public var wb: [Float]
        public var white: Float
        /// The normalised level a sample counts as clipped from.
        public var clip: Float
        /// Highlight desaturation, as the server sets it.
        public var desat: Float = IngestConstants.desaturation
        public var sensor: Int
        /// 6 × 6 colour indices from the cropped mosaic's first sensel, row-major.
        public var pattern: [UInt8]
    }

    /// The mosaic on its phase, its samples, and the parameters of its passes; `clip` is measured from the whole
    /// mosaic (`Levels.clipLevel`) unless given.
    public static func prepare(_ m: RawMosaic, wb: [Float], clip: Float? = nil) throws -> (phase: Phase, samples: [UInt16], parameters: Parameters) {
        if let why = m.unusable { throw Failure(why) }
        precondition(wb.count == 3, "three white balance multipliers")
        let p = try phase(width: m.width, height: m.height, pattern: m.pattern, period: m.period)
        guard p.width > 0, p.height > 0 else { throw Failure("the mosaic holds no whole block") }
        var samples = [UInt16](repeating: 0, count: p.width * p.height)
        m.data.withUnsafeBufferPointer { src in
            samples.withUnsafeMutableBufferPointer { dst in
                for y in 0..<p.height {
                    let from = (y + p.y) * m.width + p.x
                    for x in 0..<p.width { dst[y * p.width + x] = src[from + x] }
                }
            }
        }
        let pattern: [UInt8] = (0..<36).map { i in
            m.pattern[((i / 6 + p.y) % m.period) * 6 + (i % 6 + p.x) % m.period]
        }
        let parameters = Parameters(
            width: p.width, height: p.height, black: m.black, wb: [wb[0], wb[1], wb[2], wb[1]], white: m.white,
            clip: clip ?? Levels.clipLevel(m), sensor: p.sensor, pattern: pattern)
        return (p, samples, parameters)
    }

    /// The whole ingest at full size: camera-native linear RGB, alpha the clip coverage, cropped to the mosaic's
    /// crop, stored as half floats as the server's texture is (`storage`: how its GPU stores them). Orientation is not
    /// applied. An X-Trans mosaic comes out one pixel a 3 × 3 block, as the server's GPU ingest makes it.
    public static func demosaic(_ m: RawMosaic, wb: [Float], clip: Float? = nil, storage: Half.Storage = .reference) throws -> LinearPicture {
        let (phase, samples, parameters) = try prepare(m, wb: wb, clip: clip)
        let rgb = IngestPasses.run(samples, parameters).stored(storage)
        guard let region = cropRegion(m.crop, phase: phase, output: (rgb.width, rgb.height)) else { return rgb }
        return rgb.cropped(region)
    }

    /// The server's proxy before orientation: the ingest, then its reduction to `longEdge` (`LinearPicture.reduced`).
    public static func proxy(_ m: RawMosaic, wb: [Float], longEdge: Int, clip: Float? = nil, storage: Half.Storage = .reference) throws -> LinearPicture {
        try demosaic(m, wb: wb, clip: clip, storage: storage).reduced(longEdge: longEdge, storage: storage)
    }
}
