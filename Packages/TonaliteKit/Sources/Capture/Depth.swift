// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// Depth beside a take (docs/CAPTURE.md, "Depth"): the LiDAR scanner's depth maps as the camera gives them while the
// take records, for a workstation to read. Three files in the take's folder:
//
//   depth.json    what the maps are: their size, the lens they were seen through (its focal length and centre in
//                 pixels, its distortion, where it sits beside the other cameras), once, from the first map.
//   depth.jsonl   one line for each map: its number, its time on the capture clock (the clock of `frames.csv`'s `t`;
//                 less the take's `movieStart` in `stats.json`, the movie's time), where its bytes are in depth.bin and
//                 how they are packed, and what the camera says of its quality.
//   depth.bin     the maps one after another: 16-bit floats, metres, little-endian, row after row from the top, as the
//                 sensor reads them (never turned, like the frames); each packed with DEFLATE (RFC 1951, no header)
//                 when that is smaller. In Python: numpy.frombuffer(zlib.decompress(bytes, -15), "<f2").
//
// The three go to the server with the take's other sidecars (Server/Footage.swift, `FootageTake.sidecars`), and the
// server reads them as written here: tonality-editor's crates/video/src/depth.rs (`tonality_video::depth`, whose
// tests write and read this format). A change to what is written here is a change there.
//
// The packing is Foundation's `.zlib`, which Apple documents (for the Compression library it comes from) as raw
// DEFLATE at level 5. The translation in `extrinsicColumns` and `pixelSizeMillimetres` are in millimetres, as
// AVCameraCalibrationData gives them.
//
// A map is small (320 × 240 is 154 kB before packing), so this costs the take little beside its movie.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import AVFoundation
import CoreVideo
import Foundation

/// Writes a take's depth maps as they arrive; from one queue at a time.
public final class DepthLog {
    public static let binName = "depth.bin"
    public static let indexName = "depth.jsonl"
    public static let aboutName = "depth.json"

    private let folder: URL
    private let bin: FileHandle?
    private let index: FileHandle?
    private var offset = 0
    private var rawBytes = 0
    private var first: Double?
    private var last = 0.0
    private var size = (width: 0, height: 0)
    private var failures = 0
    public private(set) var count = 0

    public init(folder: URL) {
        self.folder = folder
        func handle(_ name: String) -> FileHandle? {
            let url = folder.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            return try? FileHandle(forWritingTo: url)
        }
        bin = handle(Self.binName)
        index = handle(Self.indexName)
    }

    /// One map, at `t` seconds on the capture clock.
    public func write(_ depth: AVDepthData, t: Double) {
        // Metres in 16-bit floats, whatever the camera's own type (disparity, or 32-bit floats).
        let d = depth.depthDataType == kCVPixelFormatType_DepthFloat16 ? depth : depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat16)
        let map = d.depthDataMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let (w, h, stride) = (CVPixelBufferGetWidth(map), CVPixelBufferGetHeight(map), CVPixelBufferGetBytesPerRow(map))
        guard let base = CVPixelBufferGetBaseAddress(map), w > 0, h > 0, stride >= 2 * w else {
            failures += 1
            return
        }
        // The rows without their padding.
        var raw = Data(capacity: 2 * w * h)
        for y in 0..<h { raw.append(base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self), count: 2 * w) }
        var stored = raw
        var packing = "none"
        if let packed = try? (raw as NSData).compressed(using: .zlib) as Data, packed.count < raw.count {
            (stored, packing) = (packed, "deflate")
        }
        if first == nil {
            first = t
            size = (w, h)
            writeAbout(d, width: w, height: h)
        }
        let line: [String: Any] = [
            "n": count, "t": t, "offset": offset, "bytes": stored.count, "packing": packing, "width": w, "height": h,
            "quality": d.depthDataQuality == .high ? "high" : "low",
            "accuracy": d.depthDataAccuracy == .absolute ? "absolute" : "relative",
            "filtered": d.isDepthDataFiltered,
        ]
        guard var text = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else {
            failures += 1
            return
        }
        text.append(0x0a)
        do {
            try bin?.write(contentsOf: stored)
            try index?.write(contentsOf: text)
        } catch {
            failures += 1
            return
        }
        offset += stored.count
        rawBytes += raw.count
        count += 1
        last = t
    }

    /// What the maps are, from the first of them.
    private func writeAbout(_ d: AVDepthData, width: Int, height: Int) {
        var about: [String: Any] = [
            "what": "depth maps recorded beside the take: metres, 16-bit floats, little-endian, rows from the top, as the sensor reads them",
            "width": width, "height": height,
            "bin": Self.binName, "index": Self.indexName,
            "packing": "each map alone: DEFLATE (RFC 1951, no header) where the index says deflate, else as it is",
            "time": "seconds on the capture clock, as frames.csv's t; less stats.json's sidecars.movieStart, the movie's time",
        ]
        if let c = d.cameraCalibrationData {
            let k = c.intrinsicMatrix
            let e = c.extrinsicMatrix
            func floats(_ data: Data?) -> [Float] {
                guard let data else { return [] }
                return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
            about["calibration"] = [
                // The lens as a pinhole: focal lengths and centre, in pixels of `referenceDimensions`.
                "fx": k.columns.0.x, "fy": k.columns.1.y, "cx": k.columns.2.x, "cy": k.columns.2.y,
                "referenceDimensions": [c.intrinsicMatrixReferenceDimensions.width, c.intrinsicMatrixReferenceDimensions.height],
                // Where the camera sits and looks, against the phone's reference camera: a rotation's three columns, then
                // a translation in millimetres (AVCameraCalibrationData.extrinsicMatrix).
                "extrinsicColumns": [e.columns.0, e.columns.1, e.columns.2, e.columns.3].map { [$0.x, $0.y, $0.z] },
                "pixelSizeMillimetres": c.pixelSize,
                "lensDistortionCenter": [c.lensDistortionCenter.x, c.lensDistortionCenter.y],
                "lensDistortionLookupTable": floats(c.lensDistortionLookupTable),
                "inverseLensDistortionLookupTable": floats(c.inverseLensDistortionLookupTable),
            ] as [String: Any]
        }
        try? Json.write(about, to: folder.appendingPathComponent(Self.aboutName))
    }

    /// Closes the files; what was written, for the take's `stats.json`.
    @discardableResult
    public func close() -> [String: Any] {
        try? bin?.close()
        try? index?.close()
        let seconds = last - (first ?? last)
        return [
            "maps": count, "width": size.width, "height": size.height, "bytes": offset, "bytesUnpacked": rawBytes,
            "seconds": seconds, "mapsPerSecond": seconds > 0 ? Double(count - 1) / seconds : 0, "failures": failures,
        ]
    }
}
#endif
