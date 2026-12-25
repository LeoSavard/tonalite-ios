// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How a merged panorama's picture lies around the camera (docs/PANORAMA.md, "Looking around"): its projection, and
// what its edges are in the projection's units. A merge writes it in its picture's ImageDescription, after its notes,
// so that the file says it wherever it is copied; of a picture merged before that, `merge.json` beside it does
// (Stitch's `Merge.place`). Plain Swift, tested on Linux.

import Foundation

public struct PanoramaPlace: Sendable, Equatable {
    /// flat, cylinder or sphere.
    public var projection: String
    /// Focal lengths from the panorama's middle; radians, across on a cylinder and both ways on a sphere; y down.
    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double

    static let projections = ["flat", "cylinder", "sphere"]
    static let word = "lies around the camera as "

    /// nil for numbers no picture has.
    public init?(projection: String, left: Double, top: Double, right: Double, bottom: Double) {
        guard Self.projections.contains(projection), [left, top, right, bottom].allSatisfy({ $0.isFinite && abs($0) < 1000 }),
              left < right, top < bottom, projection == "flat" || right - left < 7
        else { return nil }
        self.projection = projection
        (self.left, self.top, self.right, self.bottom) = (left, top, right, bottom)
    }

    /// A picture of `width` by `height` pixels, `focal` of them to a unit, with its middle at `origin`.
    public init?(projection: String, focal: Double, origin: (x: Double, y: Double), width: Int, height: Int) {
        guard focal > 0 else { return nil }
        self.init(projection: projection, left: -origin.x / focal, top: -origin.y / focal,
                  right: (Double(width) - origin.x) / focal, bottom: (Double(height) - origin.y) / focal)
    }

    /// As a file says it: "lies around the camera as sphere, left -3.1415927, top -1.2, right 3.1415927, bottom 0.9".
    public var said: String {
        func n(_ v: Double) -> String { String(format: "%.9g", v) }
        return "\(Self.word)\(projection), left \(n(left)), top \(n(top)), right \(n(right)), bottom \(n(bottom))"
    }

    /// Read back from a description that has it, wherever in it.
    public init?(in text: String) {
        guard let at = text.range(of: Self.word, options: .backwards) else { return nil }
        let words = text[at.upperBound...].prefix(200).split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" }).map(String.init)
        guard words.count >= 9, words[1] == "left", words[3] == "top", words[5] == "right", words[7] == "bottom",
              let l = Double(words[2]), let t = Double(words[4]), let r = Double(words[6]), let b = Double(words[8])
        else { return nil }
        self.init(projection: words[0], left: l, top: t, right: r, bottom: b)
    }

    /// What the TIFF or DNG at `url` says of it.
    public init?(of url: URL) {
        guard let text = Self.description(of: url) else { return nil }
        self.init(in: text)
    }

    /// The description of the TIFF or DNG at `url`. Any file may be asked: only its first mebibyte is read, where a
    /// DNG keeps its directory and this writer its description, and every read is checked.
    public static func description(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 1 << 20)).flatMap { description(head: [UInt8]($0)) }
    }

    /// IFD 0's ImageDescription, of a little-endian TIFF's first bytes (as this app writes its own).
    static func description(head d: [UInt8]) -> String? {
        func number(_ at: Int, _ bytes: Int) -> Int? {
            guard at >= 0, at + bytes <= d.count else { return nil }
            return (0..<bytes).reduce(0) { $0 | Int(d[at + $1]) << (8 * $1) }
        }
        guard d.count >= 8, d[0] == 0x49, d[1] == 0x49, number(2, 2) == 42, let ifd = number(4, 4), let n = number(ifd, 2) else { return nil }
        for i in 0..<n {
            let e = ifd + 2 + 12 * i
            guard let tag = number(e, 2), let kind = number(e + 2, 2), let count = number(e + 4, 4) else { return nil }
            guard tag == 270, kind == 2 else { continue }
            guard let at = count <= 4 ? e + 8 : number(e + 8, 4), at + count <= d.count else { return nil }
            return String(decoding: d[at..<(at + count)].prefix { $0 != 0 }, as: UTF8.self)
        }
        return nil
    }
}
