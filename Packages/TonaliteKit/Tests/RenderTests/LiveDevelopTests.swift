// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the photo camera's picture as it is seen (Render's LiveDevelop) against the editor's of the same frame: the
// made-up chart's 'btp2' rows developed live, and its DNG written, decoded and developed as the editor does.

#if canImport(Metal)
import ColorScience
@testable import Decode
import Develop
import Foundation
import Metal
import RawIngest
@testable import Render
import Still
import Testing

@Suite("The photo camera's picture, developed", .serialized)
struct LiveDevelopTests {
    private static let gpu = try? GPU()

    /// The chart as a frame of the sensor, `gain` left for the photo to apply.
    private static func chart(gain: Float = 1) -> ShotWriter.Frame {
        var f = TestChart.frame(camera: "main", width: 1024, height: 768, zoom: 1, time: 0)
        f.gain = gain
        return f
    }

    /// What the camera attaches to a frame, as `Btp2Frame` reads it.
    private static func described(_ f: ShotWriter.Frame, pattern: Int = 3) throws -> LiveDevelop.Frame {
        let matrix = f.cameraToXYZ.withUnsafeBytes { Data($0) }
        let b = try Btp2Frame(width: f.camera.width, height: f.camera.height, bytesPerRow: f.bytesPerRow, attachments: [
            "ProResRAW_BayerPattern": NSNumber(value: pattern), "ProResRAW_BlackLevel": NSNumber(value: f.black),
            "ProResRAW_WhiteLevel": NSNumber(value: f.white), "ProResRAW_GainFactor": NSNumber(value: f.gain), "ProResRAW_ColorMatrix": matrix,
        ], stills: true).readAsBGGR
        return .init(width: b.width, height: b.height, black: b.black, white: b.white, cameraToXYZ: b.cameraToXYZ, gain: b.gain)
    }

    private static func words(_ f: ShotWriter.Frame, _ gpu: GPU) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: f.bytesPerRow / 4, height: f.camera.height, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
        let t = try #require(gpu.device.makeTexture(descriptor: d))
        f.packed.withUnsafeBytes {
            t.replace(region: MTLRegionMake2D(0, 0, d.width, d.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: f.bytesPerRow)
        }
        return t
    }

    private static func read(_ gpu: GPU, _ t: MTLTexture) throws -> [Float] {
        let v = try MosaicDecodeTests.read(gpu, t)
        var rgb: [Float] = []
        rgb.reserveCapacity(t.width * t.height * 3)
        for i in stride(from: 0, to: v.count, by: 4) { rgb.append(contentsOf: v[i..<(i + 3)]) }
        return rgb
    }

    /// `frame` through `live`, as linear Display P3.
    private static func picture(_ live: LiveDevelop, _ f: ShotWriter.Frame, _ frame: LiveDevelop.Frame, slot: Int = 0) throws -> [Float] {
        let commands = try #require(live.gpu.queue.makeCommandBuffer())
        #expect(live.encode(into: commands, words: try words(f, live.gpu), frame: frame, slot: slot))
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        return try read(live.gpu, live.images[slot])
    }

    /// The means of the frame's blocks, `across × down` of them, `n` pixels of the picture on a side; the picture begins
    /// `inset` pixels into the frame.
    private static func blocks(_ rgb: [Float], width: Int, _ n: Int, across: Int, down: Int, inset: Int = 0) -> [SIMD3<Double>] {
        let height = rgb.count / 3 / width
        var out: [SIMD3<Double>] = []
        for y in 0..<down {
            for x in 0..<across {
                var s = SIMD3<Double>(repeating: 0), count = 0.0
                for j in max(y * n - inset, 0)..<min((y + 1) * n - inset, height) {
                    for i in max(x * n - inset, 0)..<min((x + 1) * n - inset, width) {
                        let p = 3 * (j * width + i)
                        s += SIMD3(Double(rgb[p]), Double(rgb[p + 1]), Double(rgb[p + 2]))
                        count += 1
                    }
                }
                out.append(s / count)
            }
        }
        return out
    }

    private static func deltas(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) -> [Double] {
        let toXYZ = RGBColorSpace.displayP3.toXYZ
        return zip(a, b).map { DeltaE.ciede2000(Lab(xyz: toXYZ * $0), Lab(xyz: toXYZ * $1)) }.sorted()
    }

    private static func recipes() -> [(String, EditRecipe)] {
        var strong = EditRecipe()
        (strong.exposure, strong.contrast, strong.highlights, strong.shadows, strong.vibrance) = (0.4, 25, -40, 30, 30)
        var warm = EditRecipe()
        warm.whiteBalance = WhiteBalance(temperature: 7500, tint: 10)
        var film = EditRecipe()
        film.film = Film()
        var mono = EditRecipe()
        mono.monochrome = Monochrome()
        var clear = EditRecipe()
        clear.presence = Presence(texture: 0, clarity: 40, dehaze: 20)
        return [("a new photo", EditRecipe()), ("light and colour", strong), ("a white of its own", warm), ("film", film), ("black and white", mono), ("clarity and dehaze", clear)]
    }

    /// The point of it: what the screen shows is what the photo opens as.
    @Test func theScreenShowsWhatTheEditorOpens() throws {
        let gpu = try #require(Self.gpu), live = try LiveDevelop(gpu: gpu), offscreen = try OffscreenDevelop(gpu: gpu)
        for gain in [Float(1), 2.5] {
            let f = Self.chart(gain: gain)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-live-\(UUID().uuidString).dng")
            defer { try? FileManager.default.removeItem(at: url) }
            try ShotWriter.dng(f, orientation: 1, date: Date()).write(to: url)
            let photo = try ImageDecoder(gpu: gpu).decode(url, maxDimension: 1024)
            let camera = try #require(photo.camera)
            for (name, recipe) in Self.recipes() {
                live.look = .init(recipe)
                let seen = try Self.picture(live, f, Self.described(f))
                let opened = try offscreen.develop(photo.texture, parameters: DevelopParameters(
                    recipe, asShot: photo.asShot, headroom: 1, isRAW: true, sensor: camera, balance: photo.balance))
                let width = live.images[0].width
                // The editor's begins at the first red sensel, one in (`Btp2Frame.origin`).
                #expect(photo.texture.width == width * 4 - 2)
                let d = Self.deltas(Self.blocks(seen, width: width, 8, across: 32, down: 24),
                                    Self.blocks(opened, width: photo.texture.width, 32, across: 32, down: 24, inset: 1))
                #expect(d[d.count / 2] < 0.5 && d.reduce(0, +) / Double(d.count) < 1.5, "\(name), gain \(gain): median \(d[d.count / 2]), mean \(d.reduce(0, +) / Double(d.count)), worst \(d.last!)")
            }
        }
    }

    /// The small picture's light: each colour's sensels averaged, through the matrix, at the frame's gain; and the other
    /// lenses' frames, red first, read the same.
    @Test func aFrameIsReadByItsColours() throws {
        let gpu = try #require(Self.gpu), live = try LiveDevelop(gpu: gpu)
        let (w, h) = (64, 32)
        // A flat field, each colour at its own level; then the same light through a sensor that begins with red.
        func field(_ pattern: [UInt8]) -> ShotWriter.Frame {
            let level: [UInt16] = [1200, 2000, 700]
            let sensels = (0..<(w * h)).map { i in level[Int(pattern[(i / w % 2) * 2 + i % w % 2])] }
            var f = Self.chart(gain: 1.5)
            (f.camera.width, f.camera.height, f.bytesPerRow, f.pattern) = (w, h, w * 3 / 2, pattern)
            f.packed = Data(Btp2.pack(sensels, width: w, height: h))
            return f
        }
        let blueFirst = field([2, 1, 1, 0]), redFirst = field([0, 1, 1, 2])
        let a = try Self.picture(live, blueFirst, Self.described(blueFirst)), b = try Self.picture(live, redFirst, Self.described(redFirst, pattern: 0), slot: 1)
        #expect(zip(a, b).allSatisfy { abs($0 - $1) < 2e-3 }, "\(a[0..<3]) and \(b[0..<3])")
        // Against the same colour taken through the camera's matrix by hand, and the reference develop.
        let frame = try Self.described(blueFirst)
        let range = Double(blueFirst.white - blueFirst.black), black = Double(blueFirst.black)
        let native = SIMD3((1200 - black) / range, (2000 - black) / range, (700 - black) / range)
        let light = frame.camera.proxyMatrix(developed: false) * native
        let p = DevelopParameters(EditRecipe(), asShot: frame.camera.asShot, headroom: 1, isRAW: true, sensor: frame.camera, balance: frame.camera)
        let want = Develop.apply(RGB(light.x, light.y, light.z), p)
        #expect(abs(Double(a[0]) - want.x) < 3e-3 && abs(Double(a[1]) - want.y) < 3e-3 && abs(Double(a[2]) - want.z) < 3e-3, "\(a[0..<3]), \(want)")
    }

    /// Thirty frames a second: the edit is made ready once a change, whatever the exposure does meanwhile; and the edits
    /// that read the camera's white, once a white.
    @Test func theEditIsMadeReadyOnceAChange() throws {
        let gpu = try #require(Self.gpu), live = try LiveDevelop(gpu: gpu)
        for (i, gain) in [Float(1), 1.1, 1.3, 2].enumerated() {
            let f = Self.chart(gain: gain)
            _ = try Self.picture(live, f, Self.described(f), slot: i % LiveDevelop.slots)
        }
        #expect(live.parametersMade == 1)
        live.headroom = 1.01
        let f = Self.chart()
        _ = try Self.picture(live, f, Self.described(f))
        #expect(live.parametersMade == 1, "a flicker of the screen's headroom")
        live.headroom = 3
        _ = try Self.picture(live, f, Self.described(f))
        #expect(live.parametersMade == 2)
        var warm = EditRecipe()
        warm.whiteBalance = WhiteBalance(temperature: 7500, tint: 10)
        live.look = .init(warm)
        var other = f
        other.cameraToXYZ[0] *= 1.1
        _ = try Self.picture(live, f, Self.described(f))
        _ = try Self.picture(live, other, Self.described(other))
        #expect(live.parametersMade == 4)
    }

    /// The maps are made in the same textures each frame, and still are this frame's.
    @Test func mapsKeptFromFrameToFrameAreThisFrames() throws {
        let gpu = try #require(Self.gpu)
        var clear = EditRecipe()
        clear.presence = Presence(texture: 20, clarity: 60, dehaze: 40)
        let f = Self.chart(), dim = Self.chart(gain: 0.3)
        let once = try LiveDevelop(gpu: gpu), again = try LiveDevelop(gpu: gpu)
        (once.look, again.look) = (.init(clear), .init(clear))
        let want = try Self.picture(once, f, Self.described(f))
        _ = try Self.picture(again, dim, Self.described(dim))
        _ = try Self.picture(again, dim, Self.described(dim), slot: 1)
        #expect(try Self.picture(again, f, Self.described(f), slot: 2) == want)
    }

    @Test func aDarkFrameIsKnown() throws {
        let gpu = try #require(Self.gpu), live = try LiveDevelop(gpu: gpu)
        var night = Self.chart()
        night.packed = Data(Btp2.pack([UInt16](repeating: UInt16(night.black), count: 1024 * 768), width: 1024, height: 768))
        _ = try Self.picture(live, night, Self.described(night))
        #expect(live.dark(slot: 0) == 1)
        let f = Self.chart()
        _ = try Self.picture(live, f, Self.described(f))
        #expect(live.dark(slot: 0) < 0.5)
    }

    /// What belongs to one photo isn't drawn on the moving picture.
    @Test func whatIsOnePhotosIsLeftOut() {
        var r = EditRecipe()
        (r.exposure, r.saturation) = (0.5, 20)
        let plain = r
        r.geometry = Geometry()
        r.spots = [Spot()]
        r.haze = 30
        r.detail = Detail()
        r.lens = Lens()
        #expect(r.live == plain)
    }
}
#endif
