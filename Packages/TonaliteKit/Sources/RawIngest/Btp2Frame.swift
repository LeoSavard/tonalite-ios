// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// What a 'btp2' frame says about itself, in its buffer attachments (docs/research/OPEN-GATE.md, "The frames:
// format"): the Bayer pattern, levels, the camera-to-XYZ matrix and the gain. The same dictionary comes from
// `CVBufferCopyAttachments` on the phone and from OpenGateLab's `frameNNNN.json` dumps on a Mac.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Foundation
import MetalKernels

public struct Btp2Frame {
    public var width: Int
    public var height: Int
    public var bytesPerRow: Int
    /// The Bayer pattern this description is read by: `ProResRAW_BayerPattern`'s numbers, which are CoreVideo's
    /// (`kCVVersatileBayer_BayerPattern_…`: 0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR). A video frame's is always 3: whatever the
    /// sensor's, it is described as a BGGR frame at the door (`readAsBGGR`), so that the kernels, the take's mosaic and
    /// the server that develops it know one layout. A still's (`stills`) is the sensor's own, as its DNG says it.
    public var pattern: Int
    /// The pattern as the camera gave it.
    public var sensorPattern: Int
    /// The row of the camera's buffer this description's first row is: 1 where the sensor's first row is green and
    /// red or green and blue (GRBG, GBRG), which begin as BGGR or RGGB one row down.
    public var firstRow = 0
    public var black: Float
    public var white: Float
    /// White-balanced camera RGB → XYZ (D65), row-major: `ProResRAW_ColorMatrix`.
    public var cameraToXYZ: [Float]
    /// `ProResRAW_GainFactor`: what the camera multiplies the sensor's values by for a normal exposure.
    public var gain: Float

    /// The 32-bit words a row holds: three for each eight sensels.
    public var wordsPerRow: Int { bytesPerRow / 4 }

    /// Where Tonalité's ingest starts reading: the first red sensel (it expects the RGGB phase).
    public var origin: (x: Int, y: Int) { (1, 1) }

    /// How a sensor's pattern is read as BGGR: from which row, and whether what the kernel takes for red is the
    /// sensor's blue (and its blue the sensor's red). nil for a number that is no Bayer pattern.
    ///   3 BGGR  B G / G R   as it is
    ///   0 RGGB  R G / G B   red and blue changed over (the ultra wide's and the telephoto's on an iPhone 17 Pro)
    ///   1 GRBG  G R / B G   from the second row, which begins B G
    ///   2 GBRG  G B / R G   from the second row, which begins R G, red and blue changed over
    /// The greens are where a BGGR frame's are in each, so nothing is moved sideways and no kernel changes.
    public static func reading(pattern: Int) -> (firstRow: Int, turned: Bool)? {
        switch pattern {
        case 3: (0, false)
        case 0: (0, true)
        case 1: (1, false)
        case 2: (1, true)
        default: nil
        }
    }

    /// This frame described for kernels that take the first sensel for blue (BGGR, the main camera's), whichever
    /// sensor it is from. Where red and blue are changed over the matrix takes them in that order, which is exact: the
    /// kernels treat the two alike until the matrix. Where the reading starts a row down, the last row goes too, so that
    /// the height stays even; who hands the buffer to a kernel starts at `firstRow` (the recorder's and the photo
    /// monitor's `words`).
    public var readAsBGGR: Btp2Frame {
        guard pattern != 3, cameraToXYZ.count == 9, let how = Btp2Frame.reading(pattern: pattern) else { return self }
        var f = self
        if how.turned { for r in 0..<3 { f.cameraToXYZ.swapAt(3 * r, 3 * r + 2) } }
        if how.firstRow > 0 { (f.firstRow, f.height) = (firstRow + how.firstRow, height - 2) }
        f.pattern = 3
        return f
    }

    /// The developed frame's size: the sensor's from `origin`, even in both directions.
    public var developedSize: (width: Int, height: Int) {
        ((width - origin.x) / 2 * 2, (height - origin.y) / 2 * 2)
    }

    /// `stills`: a still's frame, kept as the sensor gave it and written as a DNG with its pattern
    /// (ShotWriter.pattern). A video frame is described as BGGR, whatever the sensor's pattern (`readAsBGGR`).
    public init(width: Int, height: Int, bytesPerRow: Int, attachments: [String: Any], stills: Bool = false) throws {
        func number(_ key: String) throws -> Float {
            guard let n = attachments[key] as? NSNumber else { throw SetupError("the frame has no \(key)") }
            return n.floatValue
        }
        (self.width, self.height, self.bytesPerRow) = (width, height, bytesPerRow)
        // Rows may be longer than their sensels (the front camera's standing frames: 3024 sensels in 4608 bytes), in
        // whole words: the texture is `wordsPerRow` wide and each row read from its start.
        guard bytesPerRow * 2 >= width * 3, bytesPerRow % 4 == 0, width % 8 == 0 else {
            throw SetupError("\(width) sensels in \(bytesPerRow) bytes a row is not packed 'btp2'")
        }
        pattern = Int(try number("ProResRAW_BayerPattern"))
        guard Btp2Frame.reading(pattern: pattern) != nil else { throw SetupError("Bayer pattern \(pattern) is none of the four (0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR)") }
        sensorPattern = pattern
        black = try number("ProResRAW_BlackLevel")
        white = try number("ProResRAW_WhiteLevel")
        gain = try number("ProResRAW_GainFactor")
        let matrix: Data
        switch attachments["ProResRAW_ColorMatrix"] {
        case let d as Data: matrix = d
        case let d as [String: Any]:
            guard let hex = d["hex"] as? String, let bytes = Data(hex: hex) else { throw SetupError("bad colour matrix") }
            matrix = bytes
        default: throw SetupError("the frame has no ProResRAW_ColorMatrix")
        }
        guard matrix.count == 36 else { throw SetupError("the colour matrix is \(matrix.count) bytes, not 36") }
        cameraToXYZ = (0..<9).map { k in
            Float(bitPattern: matrix.subdata(in: (4 * k)..<(4 * k + 4)).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
        }
        if !stills { self = readAsBGGR }
    }

    /// A frame described by its values alone: a take's mosaic, unpacked (MosaicCodec.swift), whose sensels are
    /// `black`…`white` (16 times the camera's levels).
    public init(width: Int, height: Int, pattern: Int, black: Float, white: Float, cameraToXYZ: [Float], gain: Float) throws {
        guard pattern == 3 else { throw SetupError("a take's mosaic is BGGR (3), whatever its sensor; this says \(pattern)") }
        sensorPattern = pattern
        guard cameraToXYZ.count == 9 else { throw SetupError("the colour matrix has \(cameraToXYZ.count) values, not 9") }
        (self.width, self.height, bytesPerRow) = (width, height, width * 3 / 2)
        (self.pattern, self.black, self.white, self.cameraToXYZ, self.gain) = (pattern, black, white, cameraToXYZ, gain)
    }

    /// From an OpenGateLab dump's description (`frameNNNN.json`).
    public init(dumpDescription json: Data) throws {
        guard let d = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              let w = d["width"] as? Int, let h = d["height"] as? Int, let bpr = d["bytesPerRow"] as? Int,
              let att = d["attachments"] as? [String: Any] else { throw SetupError("not an OpenGateLab frame description") }
        var merged = (att["propagate"] as? [String: Any]) ?? [:]
        for (k, v) in (att["doNotPropagate"] as? [String: Any]) ?? [:] { merged[k] = v }
        try self.init(width: w, height: h, bytesPerRow: bpr, attachments: merged)
    }
}

extension Data {
    init?(hex: String) {
        var bytes = [UInt8]()
        var it = hex.makeIterator()
        while let a = it.next(), let b = it.next() {
            guard let v = UInt8(String([a, b]), radix: 16) else { return nil }
            bytes.append(v)
        }
        self.init(bytes)
    }
}
#endif
