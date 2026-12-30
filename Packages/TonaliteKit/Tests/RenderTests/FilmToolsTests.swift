// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The photo editor's other tools on a film (the owner, 2026-12-29: "I would want all the visual changes applicable to an image to
// also be available for video"): the crop and its turns, Sharpening and noise, Defringe, Retouch and the masks. Each draws on a
// film's frame what an exported photo's steps do (Export's EditPasses.swift), and where it is asked to: the frame here is
// different in each corner, so one read upside down or from the wrong side shows.

#if canImport(Metal) && canImport(AVFoundation)
import AVFoundation
import ColorScience
import CoreImage
import CoreVideo
import Cut
import Develop
import Metal
import Render
import Testing

@testable import Export

/// A frame whose four quarters are of four colours, with grain and a fine pattern over them, and a dark spot in the top-left one
/// with a purple fringe round it.
private struct Quarters {
    static let width = 240, height = 160
    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    /// The spot, as fractions of the frame.
    static let spot = SIMD2(0.25, 0.25)
    var rgba: [Float] = []

    init(brighter: Float = 1) {
        // Top left, top right, bottom left, bottom right.
        let colours: [SIMD3<Float>] = [SIMD3(0.30, 0.30, 0.30), SIMD3(0.40, 0.12, 0.08), SIMD3(0.08, 0.30, 0.10), SIMD3(0.10, 0.14, 0.45)]
        var seed: UInt64 = 7
        func grain() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24) - 0.5
        }
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                var c = colours[(y < Self.height / 2 ? 0 : 2) + (x < Self.width / 2 ? 0 : 1)] * brighter
                let dx = Double(x) - Self.spot.x * Double(Self.width), dy = Double(y) - Self.spot.y * Double(Self.height)
                let away = (dx * dx + dy * dy).squareRoot()
                if away < 5 { c *= 0.2 } else if away < 6.5 { c = SIMD3(0.24, 0.08, 0.34) * brighter }
                c *= 1 + 0.12 * sin(Float(x) * 0.9) * sin(Float(y) * 0.7)
                rgba += [c.x * (1 + 0.1 * grain()), c.y * (1 + 0.1 * grain()), c.z * (1 + 0.1 * grain()), 1]
            }
        }
    }

    var image: CIImage {
        CIImage(bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: Self.width * 16, size: CGSize(width: Self.width, height: Self.height),
                format: .RGBAf, colorSpace: Self.linear)
    }

    /// The same as a photo's decode is: half floats, its first row the top one.
    func texture(_ gpu: GPU) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Self.width, height: Self.height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        let t = try #require(gpu.device.makeTexture(descriptor: d))
        #if arch(arm64)
        let halves = rgba.map { Float16($0).bitPattern }
        #else
        let halves = rgba.map { half($0) }
        #endif
        halves.withUnsafeBytes {
            t.replace(region: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: Self.width * 8)
        }
        return t
    }
}

/// A float as a half's bits, for what is between 0.0001 and 1 (an Intel Mac has no Float16).
private func half(_ v: Float) -> UInt16 {
    guard v > 6.2e-5 else { return 0 }
    let bits = v.bitPattern
    let e = Int((bits >> 23) & 0xff) - 127 + 15
    return UInt16(e << 10) + UInt16((bits & 0x7fffff) >> 13)
}

/// A picture read back, its first row the top one.
private struct Read {
    let width: Int, height: Int
    let px: [Float]

    /// `coded`: a frame written for a screen, read back as the light it stands for.
    init(_ image: CIImage, coded: Bool = false) {
        let e = image.extent.integral
        (width, height) = (Int(e.width), Int(e.height))
        var out = [Float](repeating: 0, count: width * height * 4)
        CIContext(options: [.workingColorSpace: coded ? Quarters.linear as Any : NSNull()])
            .render(image, toBitmap: &out, rowBytes: width * 16, bounds: e, format: .RGBAf, colorSpace: Quarters.linear)
        px = out
    }

    /// The mean colour of the box about (`x`, `y`), fractions from the top left, `r` pixels each way.
    func at(_ x: Double, _ y: Double, r: Int = 6) -> SIMD3<Float> {
        let cx = Int(x * Double(width)), cy = Int(y * Double(height))
        var sum = SIMD3<Float>(), n: Float = 0
        for j in max(cy - r, 0)...min(cy + r, height - 1) {
            for i in max(cx - r, 0)...min(cx + r, width - 1) {
                sum += SIMD3(px[4 * (j * width + i)], px[4 * (j * width + i) + 1], px[4 * (j * width + i) + 2])
                n += 1
            }
        }
        return sum / n
    }

    /// How much neighbours differ, in a box: grain and fine detail.
    func rough(_ x: Double, _ y: Double, r: Int = 20) -> Float {
        let cx = Int(x * Double(width)), cy = Int(y * Double(height))
        var sum: Float = 0
        for j in (cy - r)...(cy + r) { for i in (cx - r)..<(cx + r) { sum += abs(px[4 * (j * width + i) + 1] - px[4 * (j * width + i + 1) + 1]) } }
        return sum
    }

    func apart(_ o: Read) -> (most: Float, mean: Float) {
        guard px.count == o.px.count, width == o.width else { return (.infinity, .infinity) }
        var most: Float = 0, sum: Float = 0
        for i in px.indices {
            let d = abs(px[i] - o.px[i])
            most = max(most, d)
            sum += d
        }
        return (most, sum / Float(px.count))
    }
}

private func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ by: Float = 0.02) -> Bool {
    let d = a - b
    return max(abs(d.x), abs(d.y), abs(d.z)) < by
}

private func buffer(_ w: Int = Quarters.width, _ h: Int = Quarters.height) throws -> CVPixelBuffer {
    var b: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_64RGBAHalf,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &b)
    return try #require(b)
}

@Suite("The photo editor's tools on a film", .serialized)
struct FilmToolsTests {
    static func recipe(_ change: (inout EditRecipe) -> Void) -> EditRecipe {
        var r = EditRecipe()
        change(&r)
        return r
    }

    private static func layer(_ kind: MaskLayer.NewKind, _ change: (inout MaskLayer) -> Void) -> MaskLayer {
        var m = MaskLayer.new(kind)
        change(&m)
        return m
    }

    static let tools: [(String, EditRecipe)] = [
        ("A crop", recipe { $0.geometry = Geometry(); $0.geometry?.crop = Crop(left: 0.1, top: 0.05, right: 0.6, bottom: 0.7) }),
        ("A quarter turn, mirrored", recipe { $0.geometry = Geometry(); $0.geometry?.rotate = 1; $0.geometry?.flip = true }),
        ("Straightened", recipe {
            $0.geometry = Geometry()
            ($0.geometry!.angle, $0.geometry!.crop) = (7, Crop(left: 0.15, top: 0.15, right: 0.85, bottom: 0.85))
        }),
        ("Keystone", recipe {
            $0.geometry = Geometry()
            ($0.geometry!.vertical, $0.geometry!.crop) = (40, Crop(left: 0.2, top: 0.2, right: 0.8, bottom: 0.8))
        }),
        ("Sharpening", recipe { $0.detail = Detail(sharpenAmount: 80) }),
        ("Noise reduction", recipe { $0.detail = Detail(denoiseLuminance: 60, denoiseChroma: 60) }),
        ("Defringe", recipe { $0.defringe = Defringe(purple: 100) }),
        ("A spot healed", recipe { $0.spots = [Spot(at: [0.25, 0.25], from: [0.38, 0.25], radius: 0.05)] }),
        ("A gradient", recipe { $0.masks = [layer(.linear) { $0.exposure = -2 }] }),
        ("A radial gradient, its edge moved", recipe { $0.masks = [layer(.radial) { ($0.exposure, $0.edge) = (1, MaskEdge()) }] }),
        ("A colour range", recipe { $0.masks = [layer(.color) { ($0.color!.hue, $0.color!.width, $0.saturation) = (270, 60, -80) }] }),
        ("A mask that sharpens and reduces noise", recipe { $0.masks = [layer(.linear) { ($0.sharpness, $0.noise) = (80, 60) }] }),
        ("All of it", recipe {
            ($0.exposure, $0.presence, $0.detail) = (0.4, Presence(clarity: 40, dehaze: 30), Detail(sharpenAmount: 60, denoiseLuminance: 40))
            $0.spots = [Spot(at: [0.25, 0.25], from: [0.38, 0.25], radius: 0.05)]
            $0.masks = [layer(.linear) { $0.exposure = -1 }, layer(.color) { ($0.color!.hue, $0.exposure) = (270, 1) }]
            $0.geometry = Geometry()
            $0.geometry?.crop = Crop(left: 0.1, top: 0.05, right: 0.9, bottom: 0.7)
        }),
    ]

    /// `recipe` on the frame as an exported photo's steps draw it.
    private func photo(_ frame: Quarters, _ recipe: EditRecipe, _ gpu: GPU) throws -> Read {
        let passes = try EditPasses(gpu: gpu)
        let (source, spare) = (try frame.texture(gpu), try frame.texture(gpu))
        var given = EditPasses.Given(asShot: WhitePoint.d65, isRAW: false, display: .rec2020)
        if EditPasses.needsNoise(recipe) { given.noise = passes.noise(of: source) }
        let commands = try #require(gpu.queue.makeCommandBuffer())
        let ready = passes.prepare(into: commands, source: source, spare: spare, recipe: recipe, given: given)
        let made = try #require(passes.develop(into: commands, ready, destination: ready.free, recipe: recipe, given: given, headroom: 1))
        commands.commit()
        commands.waitUntilCompleted()
        return Read(try #require(CIImage(mtlTexture: made, options: [.colorSpace: Quarters.linear])).oriented(.downMirrored))
    }

    @Test(arguments: tools.indices) func aToolDrawsOnAFilmWhatItDrawsOnAPhoto(_ i: Int) throws {
        let (name, recipe) = Self.tools[i]
        let gpu = try GPU(), frame = Quarters()
        let grader = try FrameGrader(gpu: gpu)
        let film = Read(try grader.graded(frame.image, recipe: recipe, headroom: 1))
        let asItCame = Read(try grader.graded(frame.image, recipe: EditRecipe(), headroom: 1))
        #expect(film.apart(asItCame).most > 0.02, "\(name) changes nothing on a film")
        let d = film.apart(try photo(frame, recipe, gpu))
        #expect(d.most < 0.02 && d.mean < 0.001, "\(name): the film's frame is not the photo's, \(d)")
    }

    // MARK: Where they are asked to

    @Test func aCropKeepsThePartAskedFor() throws {
        let grader = try FrameGrader(gpu: GPU()), frame = Quarters()
        let whole = Read(try grader.graded(frame.image, recipe: EditRecipe(), headroom: 1))
        // The bottom-right quarter, and a little of what is over it.
        let r = Self.recipe { $0.geometry = Geometry(); $0.geometry?.crop = Crop(left: 0.5, top: 0.4, right: 1, bottom: 1) }
        let part = Read(try grader.graded(frame.image, recipe: r, headroom: 1))
        #expect(part.width == 120 && part.height == 96, "\(part.width) × \(part.height)")
        #expect(close(part.at(0.5, 0.6), whole.at(0.75, 0.76)), "its middle is \(part.at(0.5, 0.6))")
        #expect(close(part.at(0.5, 0.07, r: 4), whole.at(0.75, 0.44, r: 4)), "its top is \(part.at(0.5, 0.07, r: 4))")
        // Turned a quarter clockwise, the top-left quarter is at the top right.
        let turned = Read(try grader.graded(frame.image, recipe: Self.recipe { $0.geometry = Geometry(); $0.geometry?.rotate = 1 }, headroom: 1))
        #expect(turned.width == 160 && turned.height == 240)
        #expect(close(turned.at(0.25, 0.75), whole.at(0.75, 0.75)) && close(turned.at(0.75, 0.75), whole.at(0.75, 0.25))
            && close(turned.at(0.25, 0.25), whole.at(0.25, 0.75)), "turned the wrong way")
    }

    @Test func aMaskAndASpotAreWhereTheyWerePut() throws {
        let grader = try FrameGrader(gpu: GPU()), frame = Quarters()
        let whole = Read(try grader.graded(frame.image, recipe: EditRecipe(), headroom: 1))
        // A stop and more off the top, nothing of the bottom.
        let top = Read(try grader.graded(frame.image, recipe: Self.recipe { $0.masks = [Self.layer(.linear) { $0.exposure = -2 }] }, headroom: 1))
        #expect(top.at(0.75, 0.1).x < whole.at(0.75, 0.1).x * 0.5, "the top is not darker")
        #expect(close(top.at(0.75, 0.9), whole.at(0.75, 0.9), 0.005), "the bottom is not as it was")
        let healed = Read(try grader.graded(
            frame.image, recipe: Self.recipe { $0.spots = [Spot(at: [0.25, 0.25], from: [0.38, 0.25], radius: 0.05)] }, headroom: 1))
        #expect(whole.at(0.25, 0.25, r: 2).y < whole.at(0.38, 0.25, r: 2).y * 0.5, "the frame has no spot")
        #expect(healed.at(0.25, 0.25, r: 2).y > whole.at(0.38, 0.25, r: 2).y * 0.8, "the spot is there still")
        #expect(close(healed.at(0.25, 0.75), whole.at(0.25, 0.75), 0.005), "the bottom is not as it was")
    }

    // MARK: From frame to frame

    /// The textures and the masks are kept from one frame to the next: each frame has its own all the same, and so it has when the
    /// grade changes under it.
    @Test func aFrameIsNotDrawnWithTheOneBefore() throws {
        let (first, second) = (Quarters(), Quarters(brighter: 0.6))
        let one = try FrameGrader(gpu: GPU())
        // Without noise reduction: the noise is the clip's first frame's, below.
        for (name, recipe) in Self.tools where !EditPasses.needsNoise(recipe) {
            let fresh = try FrameGrader(gpu: GPU())
            let (a, b, c) = (try buffer(), try buffer(), try buffer())
            try one.grade(first.image, recipe: recipe, into: a)
            try one.grade(second.image, recipe: recipe, into: b)
            try fresh.grade(second.image, recipe: recipe, into: c)
            let (x, y, z) = (Read(CIImage(cvPixelBuffer: a)), Read(CIImage(cvPixelBuffer: b)), Read(CIImage(cvPixelBuffer: c)))
            #expect(x.apart(y).mean > 0.005, "\(name): the two frames are one")
            #expect(y.apart(z).most < 0.003, "\(name): the second frame is drawn with something of the first's, \(y.apart(z))")
        }
    }

    /// A clip's noise is measured on its first frame seen, and is another clip's own.
    @Test func noiseIsMeasuredOnceAClip() throws {
        let grader = try FrameGrader(gpu: GPU())
        let recipe = Self.recipe { $0.detail = Detail(denoiseLuminance: 80, denoiseChroma: 80) }
        // A picture with no grain at all, then the grainy one: as a clip of its own the second is smoothed as it is on a grader that never
        // saw the first; as the same clip, it is left with its grain.
        let flat = CIImage(color: CIColor(red: 0.3, green: 0.3, blue: 0.3, colorSpace: Quarters.linear)!)
            .cropped(to: CGRect(x: 0, y: 0, width: Quarters.width, height: Quarters.height))
        func rough(_ frames: [(CIImage, String)]) throws -> Float {
            let b = try buffer()
            for (i, (image, item)) in frames.enumerated() {
                let d = FrameGrader.Developed(item: item, time: CMTime(value: Int64(i), timescale: 30), recipe: recipe, width: Quarters.width, height: Quarters.height)
                try grader.compose([.init(image: image, recipe: recipe, transform: nil, developed: d)], into: b)
            }
            return Read(CIImage(cvPixelBuffer: b)).rough(0.75, 0.75)
        }
        let grainy = Quarters().image
        let plain = Read(try grader.graded(grainy, recipe: EditRecipe())).rough(0.75, 0.75)
        let own = try rough([(grainy, "a")]), other = try rough([(flat, "b"), (grainy, "c")]), same = try rough([(flat, "d"), (grainy, "d")])
        #expect(own < plain * 0.9, "no grain is gone: \(own) of \(plain)")
        #expect(abs(other - own) < plain * 0.02, "a clip has the noise of the one before: \(other), \(own)")
        #expect(same > own * 1.05, "the noise is measured on each frame: \(same), \(own)")
    }

    // MARK: Sizes

    /// A frame is graded no larger than it is shown: with a crop, that is of the crop, not of the whole.
    @Test func aCroppedFrameIsGradedAsFineAsItIsShown() {
        let take = CGSize(width: 4000, height: 3000), hd = CGSize(width: 1920, height: 1080)
        func shrink(_ size: CGSize, _ g: Geometry? = nil, frame: CGSize, fill: Bool = false, scale: Double = 1) -> Double {
            FrameGrader.shrink(size, geometry: g, frame: frame, fill: fill, scale: scale)
        }
        #expect(abs(shrink(take, frame: hd) - 0.36) < 1e-9)
        #expect(abs(shrink(take, frame: hd, fill: true) - 0.48) < 1e-9)
        #expect(shrink(take, frame: hd, scale: 4) == 1 && shrink(CGSize(width: 640, height: 480), frame: hd) == 1)
        var g = Geometry()
        g.crop = Crop(left: 0.25, top: 0.25, right: 0.75, bottom: 0.75)
        #expect(abs(shrink(take, g, frame: hd) - 0.72) < 1e-9)
        // Turned on its side, its long edge is the frame's height.
        g.rotate = 1
        #expect(abs(shrink(take, g, frame: hd) - 0.54) < 1e-9)
    }

    /// The diary's line of what a stretch of graded frames took: its size and its steps, and nothing of whose clip it is.
    @Test func whatAGradeCostsIsSaidOnceAStretch() async throws {
        final class Lines: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [String] = []
            func add(_ l: String) { lock.withLock { all.append(l) } }
            var now: [String] { lock.withLock { all } }
        }
        let lines = Lines()
        let cost = GradeCost { lines.add($0) }
        let recipe = Self.recipe {
            ($0.presence, $0.detail) = (Presence(dehaze: 20), Detail(sharpenAmount: 0, denoiseLuminance: 30))
            $0.geometry = Geometry()
            $0.geometry?.rotate = 1
        }
        for i in 0..<20 { cost.add(seconds: i == 7 ? 0.030 : 0.010, width: 1920, height: 1080, recipes: [recipe]) }
        // Another grade: the first's line, and too few of its own for one.
        for _ in 0..<3 { cost.add(seconds: 0.5, width: 1920, height: 1080, recipes: [EditRecipe()]) }
        for _ in 0..<100 where lines.now.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(lines.now == ["grade: 20 frames, 11.0 ms each, 95 of 100 under 30.0, the slowest 30.0; 1920×1080, develop, noise, dehaze, crop"])
    }

    /// Sharpening's radius is in the film's own pixels; too small to see, it is left out.
    @Test func sharpeningGoesByTheFilmsPixels() {
        let r = Self.recipe { $0.detail = Detail(sharpenAmount: 50, sharpenRadius: 1.2, denoiseChroma: 20) }
        #expect(FrameGrader.recipe(r, shrunk: 1) == r)
        #expect(FrameGrader.recipe(r, shrunk: 0.5).detail == Detail(sharpenAmount: 50, sharpenRadius: 0.6, denoiseChroma: 20))
        let far = FrameGrader.recipe(r, shrunk: 0.2).detail
        #expect(far?.sharpenAmount == 0 && far?.denoiseChroma == 20)
    }

    /// The crop follows the clip, and the timeline's Transform is on top (the owner, 2026-12-29: "Yes to all three"): the cropped picture is
    /// fitted into the frame as a clip of that shape is, then scaled about the frame's middle.
    @Test func aCropIsFittedIntoTheFrameAndTheTransformIsOnTop() throws {
        let grader = try FrameGrader(gpu: GPU()), frame = Quarters()
        let whole = Read(try grader.graded(frame.image, recipe: EditRecipe()))
        // The left half: 120 × 160, half the frame's width, in its middle.
        let left = Self.recipe { $0.geometry = Geometry(); $0.geometry?.crop = Crop(left: 0, top: 0, right: 0.5, bottom: 1) }
        let b = try buffer()
        try grader.grade(frame.image, recipe: left, into: b)
        let fitted = Read(CIImage(cvPixelBuffer: b), coded: true)
        #expect(close(fitted.at(0.1, 0.5), .zero, 0.001) && close(fitted.at(0.9, 0.5), .zero, 0.001), "the sides are not black")
        #expect(close(fitted.at(0.5, 0.75), whole.at(0.25, 0.75)), "the middle is not the crop's: \(fitted.at(0.5, 0.75))")
        try grader.grade(frame.image, recipe: left, transform: Project.Transform(scale: 0.5), into: b)
        let half = Read(CIImage(cvPixelBuffer: b), coded: true)
        #expect(close(half.at(0.5, 0.1), .zero, 0.001) && close(half.at(0.32, 0.5), .zero, 0.001), "it is not half as large")
        #expect(close(half.at(0.5, 0.62), whole.at(0.25, 0.75), 0.03), "scaled, the middle is not the crop's: \(half.at(0.5, 0.62))")
    }
}
#endif
