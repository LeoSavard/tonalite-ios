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
    /// `ProResRAW_BayerPattern`. Only 3 (BGGR, blue at the first sensel) has been seen and checked.
    public var pattern: Int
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

    /// This frame described for a kernel that takes the first sensel for blue (BGGR, the main camera's), whichever lens
    /// it is from. The ultra wide's and the telephoto's start with red (pattern 0, RGGB): the kernel's red is then their
    /// blue and its blue their red, so the matrix takes them in that order. The monitor alone, which adds each colour
    /// over a block; the develop reads where a sensel is.
    public var readAsBGGR: Btp2Frame {
        guard pattern == 0, cameraToXYZ.count == 9 else { return self }
        var f = self
        for r in 0..<3 { f.cameraToXYZ.swapAt(3 * r, 3 * r + 2) }
        f.pattern = 3
        return f
    }

    /// The developed frame's size: the sensor's from `origin`, even in both directions.
    public var developedSize: (width: Int, height: Int) {
        ((width - origin.x) / 2 * 2, (height - origin.y) / 2 * 2)
    }

    /// `stills`: a still's frame, written as a DNG with its pattern (ShotWriter.pattern), which also takes 0 (the
    /// ultra-wide's and telephoto's); the video's ingest takes 3 alone.
    public init(width: Int, height: Int, bytesPerRow: Int, attachments: [String: Any], stills: Bool = false) throws {
        func number(_ key: String) throws -> Float {
            guard let n = attachments[key] as? NSNumber else { throw SetupError("the frame has no \(key)") }
            return n.floatValue
        }
        (self.width, self.height, self.bytesPerRow) = (width, height, bytesPerRow)
        guard bytesPerRow * 2 == width * 3, width % 8 == 0 else {
            throw SetupError("\(width) sensels in \(bytesPerRow) bytes a row is not packed 'btp2'")
        }
        pattern = Int(try number("ProResRAW_BayerPattern"))
        guard pattern == 3 || stills && pattern == 0 else { throw SetupError("Bayer pattern \(pattern) has not been checked; only 3 (BGGR) has") }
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
    }

    /// A frame described by its values alone: a take's mosaic, unpacked (MosaicCodec.swift), whose sensels are
    /// `black`…`white` (16 times the camera's levels).
    public init(width: Int, height: Int, pattern: Int, black: Float, white: Float, cameraToXYZ: [Float], gain: Float) throws {
        guard pattern == 3 else { throw SetupError("Bayer pattern \(pattern) has not been checked; only 3 (BGGR) has") }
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
