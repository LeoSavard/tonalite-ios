// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Both DNG writers, read back against the published rules: TIFF 6.0 (directories sorted, values word-aligned, ASCII
// 7-bit and NUL-ended, an RGB image's resolution), TIFF/EP and DNG 1.7.1 (DNGVersion and UniqueCameraModel in IFD0,
// a raw image's strip and pattern tags, PreviewColorSpace on an RGB preview), and EXIF 2.32 (ExifVersion in the
// Exif IFD).

import Foundation
import RawDecode
import Testing
@testable import Still

/// Every directory of a file this module writes: IFD0, its SubIFDs and its Exif IFD, each with its tags in the order
/// they were written.
private struct Walk {
    let d: [UInt8]
    var problems: [String] = []
    /// Directory name → its fields, tag → (type, count, where the value is).
    var dirs: [(name: String, fields: [(tag: Int, kind: Int, count: Int, at: Int)])] = []

    func u16(_ at: Int) -> Int { Int(d[at]) | Int(d[at + 1]) << 8 }
    func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }

    init(_ data: Data) {
        d = Array(data)
        if d[0] != 0x49 || d[1] != 0x49 || u16(2) != 42 { problems.append("not a little-endian TIFF") }
        if u32(4) % 2 != 0 { problems.append("IFD0 not on a word boundary") }
        read("IFD0", at: u32(4))
    }

    mutating func read(_ name: String, at: Int) {
        if at % 2 != 0 { problems.append("\(name) not on a word boundary") }
        var fields: [(Int, Int, Int, Int)] = []
        var last = -1
        for k in 0..<u16(at) {
            let e = at + 2 + 12 * k
            let (tag, kind, count) = (u16(e), u16(e + 2), u32(e + 4))
            if tag <= last { problems.append("\(name): tag \(tag) after \(last), not ascending") }
            last = tag
            guard let width = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8][kind] else {
                problems.append("\(name): tag \(tag) of unknown type \(kind)"); continue
            }
            let size = width * count
            let where_ = size <= 4 ? e + 8 : u32(e + 8)
            if size > 4 && where_ % 2 != 0 { problems.append("\(name): tag \(tag)'s value not on a word boundary") }
            if where_ + size > d.count { problems.append("\(name): tag \(tag)'s value beyond the file") }
            if kind == 2 {
                let s = d[where_..<(where_ + size)]
                if s.last != 0 { problems.append("\(name): ASCII tag \(tag) not NUL-ended") }
                if s.contains(where: { $0 > 127 }) { problems.append("\(name): ASCII tag \(tag) not 7-bit") }
            }
            fields.append((tag, kind, count, where_))
        }
        if u32(at + 2 + 12 * u16(at)) != 0 && name == "IFD0" { read("IFD1", at: u32(at + 2 + 12 * u16(at))) }
        dirs.append((name, fields.map { (tag: $0.0, kind: $0.1, count: $0.2, at: $0.3) }))
        let f = dirs.last!.fields
        if let subs = f.first(where: { $0.tag == 330 }) {
            for i in 0..<subs.count { read("\(name).SubIFD\(i)", at: value(subs, i)) }
        }
        if let exif = f.first(where: { $0.tag == 34665 }) { read("\(name).Exif", at: value(exif, 0)) }
    }

    func value(_ f: (tag: Int, kind: Int, count: Int, at: Int), _ i: Int) -> Int {
        switch f.kind {
        case 1, 7: Int(d[f.at + i])
        case 3: u16(f.at + 2 * i)
        default: u32(f.at + 4 * i)
        }
    }

    func field(_ dir: String, _ tag: Int) -> (tag: Int, kind: Int, count: Int, at: Int)? {
        dirs.first { $0.name == dir }?.fields.first { $0.tag == tag }
    }

    func string(_ dir: String, _ tag: Int) -> String? {
        guard let f = field(dir, tag) else { return nil }
        return String(decoding: d[f.at..<(f.at + f.count)].prefix { $0 != 0 }, as: UTF8.self)
    }

    /// What the specifications ask of every image directory: its strip, its samples, and by its kind the rest.
    func check() -> [String] {
        var out = problems
        for (name, fields) in dirs where !name.hasSuffix("Exif") {
            let tags = Set(fields.map(\.tag))
            func need(_ t: [Int], _ why: String) {
                for tag in t where !tags.contains(tag) { out.append("\(name): no tag \(tag) (\(why))") }
            }
            need([254, 256, 257, 258, 259, 262, 277], "TIFF 6.0 image")
            // Its pixels in strips or in tiles (TIFF 6.0, section 15), each within the file.
            if tags.contains(322) {
                need([323, 324, 325], "TIFF 6.0 tiles")
                if let off = fields.first(where: { $0.tag == 324 }), let n = fields.first(where: { $0.tag == 325 }) {
                    let w = fields.first { $0.tag == 256 }.map { value($0, 0) } ?? 0, h = fields.first { $0.tag == 257 }.map { value($0, 0) } ?? 0
                    let tw = fields.first { $0.tag == 322 }.map { value($0, 0) } ?? 1, th = fields.first { $0.tag == 323 }.map { value($0, 0) } ?? 1
                    if tw % 16 != 0 || th % 16 != 0 { out.append("\(name): tiles not a multiple of 16") }
                    let tiles = ((w + tw - 1) / tw) * ((h + th - 1) / th)
                    if off.count != tiles || n.count != tiles { out.append("\(name): \(off.count) tile offsets for \(tiles) tiles") }
                    for i in 0..<min(off.count, n.count) where value(off, i) == 0 || value(off, i) + value(n, i) > d.count {
                        out.append("\(name): tile \(i) beyond the file"); break
                    }
                }
            } else {
                need([273, 278, 279], "TIFF 6.0 strips")
            }
            let photometric = fields.first { $0.tag == 262 }.map { value($0, 0) } ?? 0
            need([282, 283, 296], "TIFF 6.0 image's resolution")
            if photometric == 2 { need([50970], "DNG RGB preview") }
            if photometric == 32803 { need([33421, 33422, 50710, 50714, 50717], "DNG CFA image") }
            // A linear raw's BlackLevel defaults to 0 and its WhiteLevel to the bits' largest: neither is required.
            // A strip within the file.
            if let off = fields.first(where: { $0.tag == 273 }), let n = fields.first(where: { $0.tag == 279 }),
               value(off, 0) + value(n, 0) > d.count {
                out.append("\(name): strip beyond the file")
            }
        }
        if let ifd0 = dirs.first(where: { $0.name == "IFD0" }) {
            let tags = Set(ifd0.fields.map(\.tag))
            for t in [50706, 50707, 50708, 50721, 271, 272] where !tags.contains(t) { out.append("IFD0: no tag \(t) (DNG)") }
        }
        return out
    }
}

@Test func theMosaicDNGFollowsTheSpecifications() throws {
    let k = Intrinsics(fieldOfView: 60, width: 64, height: 48)
    var f = TestWorld.frame(name: "main", rotation: .camera(yaw: 0.2, pitch: 0.1), camera: k, width: 64, height: 48)
    f.camera.exposureSeconds = 1.0 / 60
    f.camera.iso = 400
    f.camera.focalLength = 6.86
    f.camera.focalLength35 = 24
    let dng = ShotWriter.dng(f, orientation: 6, date: Date(timeIntervalSince1970: 0))
    let w = Walk(try dng.data())
    #expect(w.check() == [])
    #expect(w.dirs.map(\.name).contains("IFD0.Exif"))
    #expect(w.field("IFD0", 50707).map { Array(w.d[$0.at..<($0.at + 4)]) } == [1, 2, 0, 0], "DNGBackwardVersion 1.2")
    #expect(w.string("IFD0.Exif", 36864) == "0232" || w.field("IFD0.Exif", 36864).map { w.d[$0.at..<($0.at + 4)] } == Array("0232".utf8)[...])
    let a = TIFF.Entry.ascii(270, "1/60 s at 24 mm, 3° turned → Tonalité")
    #expect(String(decoding: a.bytes.dropLast(), as: UTF8.self) == "1/60 s at 24 mm, 3 deg turned -> Tonalite", "ASCII, transliterated")
}

@Test func theLinearDNGFollowsTheSpecifications() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("c-\(UUID().uuidString).dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let (w, h) = (96, 40)
    let writer = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: 0.5,
                                     make: "Nikon", model: "Z 8", dateTime: "2026:12:13 10:15:30", notes: "two photos, 12° apart", previewEdge: 32)
    let rows = [UInt16](repeating: 13107, count: w * 3 * h)
    try rows.withUnsafeBufferPointer { try writer.append($0, rows: h) }
    try writer.finish()
    let walk = Walk(try Data(contentsOf: url))
    #expect(walk.check() == [])
    #expect(walk.string("IFD0", 271) == "Nikon" && walk.string("IFD0", 272) == "Z 8")
    #expect(walk.string("IFD0", 270) == "two photos, 12 deg apart")
    #expect(walk.string("IFD0.Exif", 36867) == "2026:12:13 10:15:30")

    // The same with the crop a merge's file starts with (DNG's DefaultUserCrop): still in order and in place.
    let cropped = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: 0.5, notes: "a merge", previewEdge: 32, userCrop: true)
    try rows.withUnsafeBufferPointer { try cropped.append($0, rows: h) }
    try cropped.finish(userCrop: (8, 4, 90, 36))
    #expect(Walk(try Data(contentsOf: url)).check() == [])
    #expect(LinearDNGWriter.userCrop(url) == UserCrop(left: 8.0 / 96, top: 0.1, right: 90.0 / 96, bottom: 0.9, width: 96, height: 40))

    // And with a depth map (a bracket's or a burst's merge): its directory beside the preview's, EXIF's after both.
    let deep = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: 0.5, dateTime: "2026:12:13 10:15:30", notes: "a merge",
                                   previewEdge: 32, userCrop: true, depth: DepthMap(width: 5, height: 3, metres: (1...15).map(Float.init)))
    try rows.withUnsafeBufferPointer { try deep.append($0, rows: h) }
    try deep.finish(userCrop: (8, 4, 90, 36))
    let data = try Data(contentsOf: url), both = Walk(data)
    #expect(both.check() == [] && both.dirs.map(\.name).contains("IFD0.Exif"))
    let map = try #require(DNGDepth(data))
    #expect(map.width == 5 && map.height == 3 && zip(map.metres, 1...15).allSatisfy { abs($0 - Float($1)) < 1e-3 })
    #expect(LinearDNGWriter.userCrop(url)?.width == 96)
}
