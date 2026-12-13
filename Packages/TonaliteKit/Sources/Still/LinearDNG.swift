// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A linear DNG written row by row (docs/PANORAMA.md, "The merged DNG"): a merge's picture, demosaicked, in linear
// Rec. 2020 (D65), 16 bits a channel, too large to hold in memory at once. From the DNG specification
// (PhotometricInterpretation LinearRaw) and TIFF 6.0, laid out as Still's other DNGs are (TIFF.swift): IFD0 is the
// picture itself, with the colour tags, a small sRGB preview its SubIFD; the directories first, then the picture's
// rows as they come, then the preview, made from the rows on the way. Plain Swift, tested on Linux.

import Foundation

public final class LinearDNGWriter {
    public let width: Int
    public let height: Int
    private let handle: FileHandle
    private let url: URL
    private var rowsWritten = 0
    private let previewStep: Int
    private let previewWidth: Int
    private let previewHeight: Int
    private var preview: [UInt8]
    private let previewStart: Int
    /// Linear Rec. 2020 → sRGB, for the preview, and the scale from 16 bits to the picture's brightness.
    private let toSRGB: [Float]
    private let previewScale: Float

    /// Rec. 2020 (D65) → CIE XYZ.
    public static let rec2020ToXYZ: [Float] = [0.6369580, 0.1446169, 0.1688810,
                                               0.2627002, 0.6779981, 0.0593017,
                                               0.0000000, 0.0280727, 1.0609851]

    /// `baselineExposure`: the stops a normal rendering brightens 65535 by (the picture's white is 65535 at 0).
    /// `make`: the camera's maker, nil where the photos merged come from more than one (TIFF's Make is optional).
    public init(url: URL, width: Int, height: Int, baselineExposure: Float, orientation: UInt16 = 1,
                make: String? = "Apple", model: String = "iPhone", dateTime: String? = nil, notes: String? = nil, previewEdge: Int = 512) throws {
        guard width > 0, height > 0, width * height * 6 < Int(UInt32.max) else {
            throw MosaicDNG.Failure.shape("a picture of \(width) × \(height) is beyond one strip")
        }
        (self.width, self.height, self.url) = (width, height, url)
        previewStep = max(1, Int((Double(max(width, height)) / Double(previewEdge)).rounded(.up)))
        previewWidth = max(1, width / previewStep)
        previewHeight = max(1, height / previewStep)
        preview = [UInt8](repeating: 0, count: previewWidth * previewHeight * 3)
        let xyzToSRGB: [Float] = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]
        toSRGB = MosaicDNG.multiply(xyzToSRGB, Self.rec2020ToXYZ)
        previewScale = pow(2, baselineExposure) / 65535

        var ifd0: [TIFF.Entry] = [
            .long(254, [0]),
            .long(256, [UInt32(width)]),
            .long(257, [UInt32(height)]),
            .short(258, [16, 16, 16]),
            .short(259, [1]),
            .short(262, [34892]),                  // LinearRaw
            .ascii(272, model),
            .long(273, [0]),                       // StripOffsets, placed by TIFF.head
            .short(274, [min(max(orientation, 1), 8)]),
            .short(277, [3]),
            .long(278, [UInt32(height)]),
            .long(279, [UInt32(width * height * 6)]),
            .short(284, [1]),
            .ascii(305, "Tonalité"),
            .long(330, [0]),                       // SubIFDs: the preview, placed below
            .bytes(50706, [1, 7, 1, 0]),           // DNGVersion: written to DNG 1.7.1.0
            .bytes(50707, [1, 2, 0, 0]),           // DNGBackwardVersion: 1.2 for PreviewColorSpace (DNG 1.7.1, Appendix A)
            .ascii(50708, "Tonalité merge"),
            .long(50717, [65535, 65535, 65535]),   // WhiteLevel
            .srational(50721, MosaicDNG.inverse(Self.rec2020ToXYZ).map(Double.init)),
            .rational(50728, [1, 1, 1]),           // AsShotNeutral: D65 is (1, 1, 1) in Rec. 2020
            .srational(50730, [Double(baselineExposure)]),
            .short(50778, [21]),                   // CalibrationIlluminant1: D65
        ] + TIFF.Entry.resolution
        if let dateTime { ifd0.append(.ascii(306, dateTime)) }
        // EXIF's own directory (EXIF 2.32; DNG prefers it to TIFF/EP's tags in IFD 0): when the photos were taken.
        let exif: [TIFF.Entry] = dateTime.map { [.ascii(36867, $0), .undefined(36864, Array("0232".utf8))] } ?? []
        if !exif.isEmpty { ifd0.append(.long(34665, [0])) }
        if let make { ifd0.append(.ascii(271, make)) }
        if let notes { ifd0.append(.ascii(270, notes)) }
        let previewIFD: [TIFF.Entry] = [
            .long(254, [1]),
            .long(256, [UInt32(previewWidth)]),
            .long(257, [UInt32(previewHeight)]),
            .short(258, [8, 8, 8]),
            .short(259, [1]),
            .short(262, [2]),
            .long(273, [0]),
            .short(277, [3]),
            .long(278, [UInt32(previewHeight)]),
            .long(279, [UInt32(preview.count)]),
            .short(284, [1]),
            TIFF.Entry.previewSRGB,
        ] + TIFF.Entry.resolution
        var dirs: [(entries: [TIFF.Entry], pixels: Int)] = [(ifd0, width * height * 6), (previewIFD, preview.count)]
        if !exif.isEmpty { dirs.append((exif, 0)) }
        let (head, strips) = TIFF.head(dirs) { at in
            var links: [TIFF.Entry] = [.long(330, [UInt32(at[1])])]
            if !exif.isEmpty { links.append(.long(34665, [UInt32(at[2])])) }
            return [0: links]
        }
        previewStart = strips[1]
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        var start = head
        start.count = strips[0]
        try handle.write(contentsOf: start)
    }

    /// The next `rows` rows, each `width` pixels of red, green and blue (0…65535, 65535 the picture's white).
    public func append(_ rgb: UnsafeBufferPointer<UInt16>, rows: Int) throws {
        precondition(rgb.count >= rows * width * 3 && rowsWritten + rows <= height, "rows of \(width) RGB pixels")
        var bytes = Data(count: rows * width * 6)
        bytes.withUnsafeMutableBytes { b in
            let o = b.bindMemory(to: UInt16.self)
            for i in 0..<(rows * width * 3) { o[i] = rgb[i].littleEndian }
        }
        try handle.write(contentsOf: bytes)
        for r in 0..<rows {
            let y = rowsWritten + r
            guard y % previewStep == 0, y / previewStep < previewHeight else { continue }
            let py = y / previewStep
            for px in 0..<previewWidth {
                let i = (r * width + px * previewStep) * 3
                let lin = (Float(rgb[i]) * previewScale, Float(rgb[i + 1]) * previewScale, Float(rgb[i + 2]) * previewScale)
                for c in 0..<3 {
                    let v = max(0, min(1, toSRGB[c * 3] * lin.0 + toSRGB[c * 3 + 1] * lin.1 + toSRGB[c * 3 + 2] * lin.2))
                    let s = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
                    preview[(py * previewWidth + px) * 3 + c] = UInt8((s * 255).rounded())
                }
            }
        }
        rowsWritten += rows
    }

    /// The preview, after the last row (missing rows are black).
    public func finish() throws {
        if rowsWritten < height {
            let empty = [UInt16](repeating: 0, count: width * 3 * 64)
            while rowsWritten < height {
                let n = min(64, height - rowsWritten)
                try empty.withUnsafeBufferPointer { try append($0, rows: n) }
            }
        }
        try handle.seek(toOffset: UInt64(previewStart))
        try handle.write(contentsOf: Data(preview))
        try handle.close()
    }
}

extension MosaicDNG {
    /// A mosaic DNG as Still writes it, read back: IFD0's colour tags and orientation, the first SubIFD's mosaic. The
    /// depth, if any, is left.
    public static func read(_ url: URL) throws -> MosaicDNG {
        let r = try TIFF.Reader(Data(contentsOf: url, options: .alwaysMapped))
        let ifd0 = try r.directory(r.first)
        guard let sub = r.numbers(ifd0[330]).first else { throw Failure.shape("no SubIFD: not one of Still's DNGs") }
        let m = try r.directory(Int(sub))
        let w = Int(r.numbers(m[256]).first ?? 0), h = Int(r.numbers(m[257]).first ?? 0)
        guard r.numbers(m[262]).first == 32803, r.numbers(m[258]).first == 16, r.numbers(m[259]).first == 1,
              let at = r.numbers(m[273]).first, Int(at) + w * h * 2 <= r.data.count else {
            throw Failure.shape("not an uncompressed 16-bit mosaic")
        }
        var sensels = [UInt16](repeating: 0, count: w * h)
        sensels.withUnsafeMutableBytes { o in
            r.data.withUnsafeBytes { b in o.copyMemory(from: UnsafeRawBufferPointer(rebasing: b[Int(at)..<(Int(at) + w * h * 2)])) }
        }
        for i in sensels.indices { sensels[i] = UInt16(littleEndian: sensels[i]) }
        let pattern = r.numbers(m[33422]).map { UInt8($0) }
        let colour = r.numbers(ifd0[50721]).map(Float.init)
        var d = MosaicDNG(width: w, height: h, sensels: sensels, pattern: pattern,
                          black: Float(r.numbers(m[50714]).first ?? 0), white: Float(r.numbers(m[50717]).first ?? 65535),
                          cameraToXYZ: colour.count == 9 ? inverse(colour) : [1, 0, 0, 0, 1, 0, 0, 0, 1])
        d.baselineExposure = Float(r.numbers(ifd0[50730]).first ?? 0)
        d.orientation = UInt16(r.numbers(ifd0[274]).first ?? 1)
        let neutral = r.numbers(ifd0[50728]).map(Float.init)
        if neutral.count == 3 { d.asShotNeutral = neutral }
        return d
    }
}
