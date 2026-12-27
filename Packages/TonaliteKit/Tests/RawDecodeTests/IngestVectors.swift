// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The reference harness's `ingest` vectors (dev/reference/src/ingest.rs; docs/TESTING.md, "The RAW decode"): a
// mosaic, and what the server's own GPU ingest makes of it, at full size and as a proxy. What the tests of the
// ingest share: finding and reading the vectors, and measuring two pictures apart in ΔE2000.

import ColorScience
import Foundation
@testable import RawDecode

struct IngestVectors: Decodable {
    struct Mosaic: Decodable {
        let width, height, period, flip: Int
        let crop: [Int]?
        let black: [Float]
        let white: Float
        let wb: [Float]
        let pattern: [UInt8]
        /// The samples (base64, little-endian) of a made mosaic; a file's are in `file`.
        let data: String?
        let file: String?
    }

    struct Picture: Decodable {
        let width, height: Int
        let data: String?
        let file: String?
    }

    /// The GPU that rendered the vectors (`wgpu::AdapterInfo`), from vectors made since 2026-12-26.
    struct Adapter: Decodable {
        let name: String
        let vendor: Int
        let backend: String
        let driver: String
        let driverInfo: String?
        var description: String { "\(name) (\(backend), vendor \(vendor), \(driver) \(driverInfo ?? ""))" }
    }

    let name: String
    let mosaic: Mosaic
    let longEdge: Int
    let full: Picture
    let proxy: Picture
    let adapter: Adapter?
    /// How that GPU stored a half float, measured by the harness's probe: "towardZero" or "nearest"; absent in the
    /// kept vectors of 2026-12-20 (made on the Mac, which cuts toward zero) and where the probe gave neither.
    let halfRounding: String?
    /// What the probe came back as (1 + ¾ step sent): 1, 1 + 2⁻¹⁰, or something to explain.
    let halfProbe: Float?

    /// The half-float store to emulate for these vectors: what they say, else the reference Mac's (toward zero), so
    /// the vectors kept before they said pass as they did.
    var storage: Half.Storage { halfRounding.flatMap(Half.Storage.named) ?? .reference }
    /// The GPU, for a test's print.
    var madeOn: String { adapter.map { "made on \($0.description), half floats \(halfRounding ?? "unsaid")" } ?? "made on a GPU the vectors don't name, half floats taken as toward zero" }

    /// The vectors kept with the tests (mosaics of formulas), then any in TONALITE_REFERENCE_DIR (real files').
    static func files() -> [URL] {
        var directories: [URL] = []
        if let kept = Bundle.module.resourceURL?.appendingPathComponent("Fixtures/reference", isDirectory: true) {
            directories.append(kept)
        }
        if let extra = ProcessInfo.processInfo.environment["TONALITE_REFERENCE_DIR"], !extra.isEmpty {
            directories.append(URL(fileURLWithPath: (extra as NSString).expandingTildeInPath, isDirectory: true))
        }
        return directories.flatMap { directory in
            ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("ingest-") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    static func read(_ url: URL) throws -> IngestVectors {
        try JSONDecoder().decode(IngestVectors.self, from: Data(contentsOf: url))
    }

    func rawMosaic(beside url: URL) throws -> RawMosaic {
        let samples: [UInt16]
        if let data = mosaic.data, let bytes = Data(base64Encoded: data) {
            var read = [UInt16](repeating: 0, count: bytes.count / 2)
            bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                for i in 0..<read.count {
                    let low = UInt16(b[2 * i]), high = UInt16(b[2 * i + 1])
                    read[i] = low | high << 8
                }
            }
            samples = read
        } else if let file = mosaic.file {
            samples = try MosaicFile.read(URL(fileURLWithPath: file)).mosaic.data
        } else {
            throw Ingest.Failure("\(url.lastPathComponent): no samples")
        }
        return RawMosaic(
            width: mosaic.width, height: mosaic.height, data: samples, black: mosaic.black, white: mosaic.white,
            pattern: mosaic.pattern, period: mosaic.period, flip: mosaic.flip,
            crop: mosaic.crop.map { RawMosaic.Rect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) })
    }

    /// A picture of the vectors: its half floats, inline or in the file beside the vectors.
    func picture(_ p: Picture, beside url: URL) throws -> LinearPicture {
        let bytes: Data
        if let data = p.data, let decoded = Data(base64Encoded: data) {
            bytes = decoded
        } else if let file = p.file {
            bytes = try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(file), options: .mappedIfSafe)
        } else {
            throw Ingest.Failure("\(url.lastPathComponent): no picture")
        }
        guard bytes.count == p.width * p.height * 8 else { throw Ingest.Failure("\(url.lastPathComponent): a picture of the wrong size") }
        var values = [Float](repeating: 0, count: p.width * p.height * 4)
        bytes.withUnsafeBytes { b in
            for i in 0..<values.count {
                let low = UInt16(b[2 * i]), high = UInt16(b[2 * i + 1])
                values[i] = Half.value(low | high << 8)
            }
        }
        return LinearPicture(width: p.width, height: p.height, data: values)
    }
}

/// How far two linear pictures are apart: each pixel's colour through `matrix` (camera RGB to a linear RGB whose
/// white is 1, here taken as Rec. 2020's), in ΔE2000; and the clip coverage in alpha, by its largest difference.
struct PictureDifference: CustomStringConvertible {
    var max = 0.0, mean = 0.0, p99 = 0.0
    var worst = (x: 0, y: 0)
    var worstGot: [Float] = [], worstWant: [Float] = []
    /// How many pixels are more than ΔE 0.5 apart.
    var above = 0
    /// The first dozen of them.
    var far: [String] = []
    var count = 0
    var alpha: Float = 0
    /// The largest difference of a channel's value.
    var value: Float = 0

    init(_ got: LinearPicture, _ want: LinearPicture, matrix: Matrix3, every stride: Int = 1) {
        precondition(got.width == want.width && got.height == want.height, "\(got.width) × \(got.height) for \(want.width) × \(want.height)")
        let toXYZ = RGBColorSpace.rec2020.toXYZ * matrix
        var all: [Float] = []
        all.reserveCapacity(got.width * got.height / (stride * stride) + 1)
        var sum = 0.0
        for y in Swift.stride(from: 0, to: got.height, by: stride) {
            for x in Swift.stride(from: 0, to: got.width, by: stride) {
                let i = (y * got.width + x) * 4
                let a = SIMD3(Double(got.data[i]), Double(got.data[i + 1]), Double(got.data[i + 2]))
                let b = SIMD3(Double(want.data[i]), Double(want.data[i + 1]), Double(want.data[i + 2]))
                alpha = Swift.max(alpha, abs(got.data[i + 3] - want.data[i + 3]))
                for c in 0..<3 { value = Swift.max(value, abs(got.data[i + c] - want.data[i + c])) }
                let d = a == b ? 0 : DeltaE.ciede2000(Lab(xyz: toXYZ * b), Lab(xyz: toXYZ * a))
                if d > max { (max, worst, worstGot, worstWant) = (d, (x, y), Array(got.data[i..<(i + 4)]), Array(want.data[i..<(i + 4)])) }
                if d > 0.5 {
                    above += 1
                    if above <= 12 { far.append("(\(x), \(y)) \(Array(got.data[i..<(i + 3)])) for \(Array(want.data[i..<(i + 3)]))") }
                }
                sum += d
                all.append(Float(d))
            }
        }
        count = all.count
        guard count > 0 else { return }
        mean = sum / Double(count)
        all.sort()
        p99 = Double(all[Swift.min(count - 1, Int((Double(count) * 0.99).rounded(.up)) - 1)])
    }

    var description: String {
        String(format: "ΔE2000 max %.4f, mean %.5f, p99 %.4f over %d pixels (worst at %d, %d: %@ for %@; %d above 0.5); largest difference of a value %.5f, of the clip coverage %.3f",
               max, mean, p99, count, worst.x, worst.y, "\(worstGot)", "\(worstWant)", above, value, alpha)
    }
}
