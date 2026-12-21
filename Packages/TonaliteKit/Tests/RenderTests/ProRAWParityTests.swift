// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A ProRAW opened on the phone against the same photo as the server renders it (docs/TESTING.md, "A ProRAW, phone
// against server"): the phone's decode of the file (Core Image, as a local file and the loupe's tile are) against the
// server's proxy of it (its own linear DNG decode, crates/raw/src/linear_dng.rs) through the same develop, with a
// default edit and with the photo's own. Opt-in, on files read from the owner's server, never committed:
// TONALITE_PRORAW_CASES=<folder> holds one folder per photo, each with `original.dng`, `proxy.bin` (+ `.headers`),
// `meta.json` and `edit.json` as the server answered them (`GET …/assets/{key}/…`).

#if canImport(MetalKit)
import ColorScience
import CoreGraphics
@testable import Decode
import Develop
import Foundation
import Metal
@testable import Render
import Server
import Testing

@Suite("A ProRAW, phone against server")
@MainActor
struct ProRAWParityTests {
    struct Case {
        let name: String
        let original: URL
        let proxy: ServerProxy
        let meta: ServerPhotoMeta
        let edit: ServerEdit
    }

    static func cases() -> [Case] {
        guard let dir = ProcessInfo.processInfo.environment["TONALITE_PRORAW_CASES"] else { return [] }
        let root = URL(fileURLWithPath: dir)
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: dir).sorted() } catch {
            Issue.record("\(dir): \(error)")
            return []
        }
        return names.compactMap { name in
            let d = root.appendingPathComponent(name)
            let headers: String, pixels: Data, meta: ServerPhotoMeta, state: ServerEditState
            do {
                headers = try String(contentsOf: d.appendingPathComponent("proxy.bin.headers"), encoding: .utf8)
                pixels = try Data(contentsOf: d.appendingPathComponent("proxy.bin"))
                meta = try JSONDecoder().decode(ServerPhotoMeta.self, from: Data(contentsOf: d.appendingPathComponent("meta.json")))
                state = try JSONDecoder().decode(ServerEditState.self, from: Data(contentsOf: d.appendingPathComponent("edit.json")))
            } catch {
                Issue.record("\(name): \(error)")
                return nil
            }
            func header(_ h: String) -> Int? {
                headers.split(whereSeparator: \.isNewline).first { $0.lowercased().hasPrefix(h + ":") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            guard let w = header("x-width"), let h = header("x-height"), pixels.count == w * h * 8 else {
                Issue.record("\(name): a proxy of \(pixels.count) bytes, headers \(headers)")
                return nil
            }
            return Case(
                name: meta.fileName, original: d.appendingPathComponent("original.dng"),
                proxy: ServerProxy(width: w, height: h, processVersion: header("x-process-version"), pixels: pixels),
                meta: meta, edit: state.edit)
        }
    }

    /// The edit's picture, sRGB 8-bit, as the phone's screen develops `decoded`.
    static func developed(_ gpu: GPU, _ decoded: DecodedImage, _ recipe: EditRecipe) throws -> (rgba: [UInt8], width: Int, height: Int) {
        let renderer = try PhotoRenderer(gpu: gpu)
        renderer.measuresNoise = false
        renderer.image = decoded.texture
        renderer.isRAW = decoded.isRAW
        renderer.asShot = decoded.asShot
        renderer.recipe = recipe
        let image = try #require(renderer.thumbnail(longEdge: max(decoded.texture.width, decoded.texture.height)))
        let data = [UInt8](try #require(image.dataProvider?.data as Data?))
        // Rows may be padded.
        var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
        for y in 0..<image.height {
            rgba[(y * image.width * 4)..<((y + 1) * image.width * 4)] = data[(y * image.bytesPerRow)..<(y * image.bytesPerRow + image.width * 4)]
        }
        return (rgba, image.width, image.height)
    }

    static func lab(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Lab {
        func lin(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let (R, G, B) = (lin(r), lin(g), lin(b))
        let xyz = SIMD3(
            0.4123908 * R + 0.3575843 * G + 0.1804808 * B,
            0.2126390 * R + 0.7151687 * G + 0.0721923 * B,
            0.0193308 * R + 0.1191948 * G + 0.9505322 * B)
        return Lab(xyz: xyz)
    }

    /// ΔE2000 of two pictures of one size, pixel by pixel, after a `box` × `box` average of each (the server's proxy
    /// is a box average of the file, Core Image's reduction is not: detail at the pixel would count otherwise).
    static func deltaE(_ a: [UInt8], _ b: [UInt8], width: Int, height: Int, box: Int = 4) -> (mean: Double, p99: Double, max: Double) {
        var all: [Double] = []
        for by in 0..<(height / box) {
            for bx in 0..<(width / box) {
                var sa = SIMD3<Double>(), sb = SIMD3<Double>()
                for y in 0..<box { for x in 0..<box {
                    let i = ((by * box + y) * width + bx * box + x) * 4
                    sa += SIMD3(Double(a[i]), Double(a[i + 1]), Double(a[i + 2]))
                    sb += SIMD3(Double(b[i]), Double(b[i + 1]), Double(b[i + 2]))
                } }
                let n = Double(box * box)
                sa /= n; sb /= n
                func u(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v.rounded()))) }
                all.append(DeltaE.ciede2000(lab(u(sa.x), u(sa.y), u(sa.z)), lab(u(sb.x), u(sb.y), u(sb.z))))
            }
        }
        all.sort()
        return (all.reduce(0, +) / Double(max(all.count, 1)), all[min(all.count - 1, all.count * 99 / 100)], all.last ?? 0)
    }

    /// Linear Rec. 2020 RGBA floats of a half-float texture.
    static func linear(_ texture: MTLTexture, gpu: GPU) throws -> [Float] {
        let count = texture.width * texture.height * 4
        let buffer = try #require(gpu.device.makeBuffer(length: count * 2, options: .storageModeShared))
        let commands = try #require(gpu.queue.makeCommandBuffer())
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
            to: buffer, destinationOffset: 0, destinationBytesPerRow: texture.width * 8, destinationBytesPerImage: count * 2)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let halves = buffer.contents().bindMemory(to: UInt16.self, capacity: count)
        return (0..<count).map { half(halves[$0]) }
    }

    /// IEEE 754 binary16 to Float, without `Float16` (which Intel Macs lack).
    static func half(_ h: UInt16) -> Float {
        let sign: Float = (h & 0x8000) != 0 ? -1 : 1
        let exponent = Int((h >> 10) & 0x1F)
        let fraction = Float(h & 0x3FF)
        switch exponent {
        case 0: return sign * fraction * 0x1p-24
        case 31: return fraction == 0 ? sign * .infinity : .nan
        default: return sign * (1 + fraction / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
        }
    }

    /// The exposure offset of `a` against `b` in stops: the median of log2 of their luminances' ratio, over pixels
    /// both see well (neither near black nor clipped), averaged `box` × `box` first; `brightest`, only where `b` is
    /// above 1 (two and a half stops over grey: a moon, a sky).
    static func offset(_ a: [Float], _ b: [Float], width: Int, height: Int, box: Int = 4, brightest: Bool = false) -> (stops: Double, pixels: Int) {
        var ratios: [Double] = []
        for by in 0..<(height / box) {
            for bx in 0..<(width / box) {
                var ya = 0.0, yb = 0.0
                for y in 0..<box { for x in 0..<box {
                    let i = ((by * box + y) * width + bx * box + x) * 4
                    ya += 0.2627 * Double(a[i]) + 0.6780 * Double(a[i + 1]) + 0.0593 * Double(a[i + 2])
                    yb += 0.2627 * Double(b[i]) + 0.6780 * Double(b[i + 1]) + 0.0593 * Double(b[i + 2])
                } }
                ya /= Double(box * box); yb /= Double(box * box)
                if ya > 0.005, yb > (brightest ? 1 : 0.005), ya < 4, yb < 4 { ratios.append(log2(ya / yb)) }
            }
        }
        ratios.sort()
        return (ratios.isEmpty ? .nan : ratios[ratios.count / 2], ratios.count)
    }

    @Test("Measured: each ProRAW decoded on the phone against the server's proxy, developed alike",
          .enabled(if: ProcessInfo.processInfo.environment["TONALITE_PRORAW_CASES"] != nil))
    func measure() throws {
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        let cases = Self.cases()
        #expect(!cases.isEmpty, "no case read in \(ProcessInfo.processInfo.environment["TONALITE_PRORAW_CASES"] ?? "")")
        for c in cases {
            let p = c.proxy
            let server = try decoder.decode(
                proxyPixels: p.pixels, width: p.width, height: p.height, camera: c.meta.info.color, developed: false,
                fullSize: CGSize(width: c.meta.info.width, height: c.meta.info.height), label: c.name)
            let serverLinear = try Self.linear(server.texture, gpu: gpu)
            let photo = c.edit.recipe
            for toneMap in [false, true] {
                let phone = try decoder.decode(c.original, maxDimension: max(p.width, p.height), toneMap: toneMap)
                guard phone.texture.width == p.width, phone.texture.height == p.height else {
                    Issue.record("\(c.name): the phone decodes \(phone.texture.width)×\(phone.texture.height), the proxy is \(p.width)×\(p.height)")
                    continue
                }
                let phoneLinear = try Self.linear(phone.texture, gpu: gpu)
                let (stops, n) = Self.offset(phoneLinear, serverLinear, width: p.width, height: p.height)
                let (bright, nb) = Self.offset(phoneLinear, serverLinear, width: p.width, height: p.height, brightest: true)
                var line = "\(c.name) toneMap \(toneMap ? "on " : "off"): exposure \(String(format: "%+.3f", stops)) stops (\(n) blocks), "
                    + "above 1: \(String(format: "%+.3f", bright)) (\(nb))"
                for (label, recipe) in [("default", EditRecipe()), ("photo's", photo)] {
                    var phoneRecipe = recipe, serverRecipe = recipe
                    phoneRecipe.cameraToneMap = toneMap
                    serverRecipe.cameraToneMap = false
                    let a = try Self.developed(gpu, phone, phoneRecipe)
                    let b = try Self.developed(gpu, server, serverRecipe)
                    let d = Self.deltaE(a.rgba, b.rgba, width: a.width, height: a.height)
                    line += String(format: "; %@ edit ΔE2000 mean %.2f p99 %.2f max %.2f", label, d.mean, d.p99, d.max)
                    // Without the tone map (as the server renders, process 12), the phone's decode is the server's.
                    if !toneMap { #expect(d.mean < 1 && d.p99 < 4, "\(c.name), \(label) edit: ΔE2000 mean \(d.mean), p99 \(d.p99)") }
                }
                print("ProRAW parity: " + line)
            }
        }
    }

    /// L*a*b* of linear Rec. 2020, its white `white` times D65's: scene light, read with room above 1 (a moon).
    static func sceneLab(_ c: SIMD3<Double>, white: Double = 4) -> Lab {
        let xyz = SIMD3(
            0.6369580 * c.x + 0.1446169 * c.y + 0.1688810 * c.z,
            0.2627002 * c.x + 0.6779981 * c.y + 0.0593017 * c.z,
            0.0000000 * c.x + 0.0280727 * c.y + 1.0609851 * c.z)
        return Lab(xyz: xyz / white)
    }

    @Test("A server ProRAW's loupe: its tile matches the server's proxy at the same place",
          .enabled(if: ProcessInfo.processInfo.environment["TONALITE_PRORAW_CASES"] != nil))
    func loupe() throws {
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        for c in Self.cases() {
            let p = c.proxy
            let server = try decoder.decode(
                proxyPixels: p.pixels, width: p.width, height: p.height, camera: c.meta.info.color, developed: false,
                fullSize: CGSize(width: c.meta.info.width, height: c.meta.info.height), label: c.name)
            let whole = try Self.linear(server.texture, gpu: gpu)
            // The centre, and where the photo is brightest (the moon of IMG_3574).
            var best = (0, 0.0)
            for i in 0..<(p.width * p.height) where Double(whole[4 * i + 1]) > best.1 { best = (i, Double(whole[4 * i + 1])) }
            let places = [CGPoint(x: 0.5, y: 0.5),
                          CGPoint(x: (Double(best.0 % p.width) + 0.5) / Double(p.width), y: (Double(best.0 / p.width) + 0.5) / Double(p.height))]
            // The loupe decodes as the picture was: a server photo's, from its proxy, without the file's tone map
            // (EditorModel's `decodedToneMap`); before the fix, as the edit's switch said (on by default).
            for toneMap in [false, true] {
                var line = "\(c.name) loupe, toneMap \(toneMap ? "on " : "off"):"
                for place in places {
                    let tile = try decoder.decodeRegion(c.original, center: place, size: 512, toneMap: toneMap)
                    let (origin, frame) = try #require(tile.placement)
                    let factor = Int((frame.width / Double(p.width)).rounded())
                    #expect(factor >= 1 && Int(frame.height) / factor == p.height)
                    let t = try Self.linear(tile.texture, gpu: gpu)
                    let tw = tile.texture.width
                    // The tile box-averaged to the proxy's scale (as the server makes its proxy), against the proxy's
                    // pixels it covers; whole blocks only.
                    let (x0, y0) = ((Int(origin.x) + factor - 1) / factor, (Int(origin.y) + factor - 1) / factor)
                    let (x1, y1) = ((Int(origin.x) + tw) / factor, (Int(origin.y) + tile.texture.height) / factor)
                    var all: [Double] = []
                    for y in y0..<y1 { for x in x0..<x1 {
                        var sum = SIMD3<Double>()
                        for dy in 0..<factor { for dx in 0..<factor {
                            let i = ((y * factor + dy - Int(origin.y)) * tw + x * factor + dx - Int(origin.x)) * 4
                            sum += SIMD3(Double(t[i]), Double(t[i + 1]), Double(t[i + 2]))
                        } }
                        let j = (y * p.width + x) * 4
                        let proxy = SIMD3(Double(whole[j]), Double(whole[j + 1]), Double(whole[j + 2]))
                        all.append(DeltaE.ciede2000(Self.sceneLab(sum / Double(factor * factor)), Self.sceneLab(proxy)))
                    } }
                    all.sort()
                    let (mean, p99, worst) = (all.reduce(0, +) / Double(all.count), all[all.count * 99 / 100], all.last ?? 0)
                    line += String(format: " at (%.2f, %.2f) ΔE2000 mean %.2f p99 %.2f max %.2f;", place.x, place.y, mean, p99, worst)
                    if !toneMap { #expect(mean < 1 && p99 < 4, "\(c.name) at \(place): ΔE2000 mean \(mean), p99 \(p99)") }
                }
                print("ProRAW parity: " + line)
            }
        }
    }
}
#endif
