// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A film's grade draws what a photo's edit does (Export's VideoGrade.swift; the owner, 2026-12-29: "The clarity and dehaze edits,
// which are what I set in this clip's grade, don't seem to have stuck"): a frame through the grader and the same frame through the
// photo's develop, tool by tool.

#if canImport(Metal) && canImport(AVFoundation)
import ColorScience
import CoreImage
import CoreVideo
import Develop
import Export
import Metal
import Render
import Testing

/// A hazy frame with detail at every size, the same above and below its middle, so which way up it is read does not matter.
private struct Frame {
    static let width = 240, height = 160
    let rgba: [Float]

    init(shift: Float = 0) {
        var px = [Float]()
        for y in 0..<Self.height {
            let v = abs(Float(y) - Float(Self.height - 1) / 2) / Float(Self.height)
            for x in 0..<Self.width {
                let u = Float(x) / Float(Self.width)
                let wide = 0.5 + 0.5 * sin((u * 3 + v * 2 + shift) * .pi), fine = 0.5 + 0.5 * sin((u * 60 + v * 40) * .pi)
                let light = 0.01 + 0.45 * wide * wide + 0.06 * fine * (0.2 + wide)
                px += [light * 1.05 + 0.01, light * 0.95 + 0.015, light * 0.75 + 0.025, 1]
            }
        }
        rgba = px
    }

    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    var image: CIImage {
        CIImage(bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: Self.width * 16, size: CGSize(width: Self.width, height: Self.height),
                format: .RGBAf, colorSpace: Self.linear)
    }

    func texture(_ gpu: GPU) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: Self.width, height: Self.height, mipmapped: false)
        d.usage = .shaderRead
        let t = try #require(gpu.device.makeTexture(descriptor: d))
        rgba.withUnsafeBytes {
            t.replace(region: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: Self.width * 16)
        }
        return t
    }
}

/// The largest difference between two pictures, and their mean difference.
private func apart(_ a: [Float], _ b: [Float]) -> (most: Float, mean: Float) {
    var most: Float = 0, sum: Float = 0
    for i in a.indices {
        let d = abs(a[i] - b[i])
        most = max(most, d)
        sum += d
    }
    return (most, sum / Float(max(a.count, 1)))
}

private func read(_ image: CIImage) -> [Float] {
    let context = CIContext(options: [.workingColorSpace: NSNull()])
    var px = [Float](repeating: 0, count: Frame.width * Frame.height * 4)
    context.render(image, toBitmap: &px, rowBytes: Frame.width * 16, bounds: image.extent, format: .RGBAf, colorSpace: Frame.linear)
    return px.enumerated().filter { $0.offset % 4 != 3 }.map(\.element)
}

@Suite("A film's grade draws what a photo's edit does", .serialized)
struct FilmGradeTests {
    static let tools: [(String, @Sendable (inout EditRecipe) -> Void)] = [
        ("Exposure", { $0.exposure = 0.7 }),
        ("Contrast", { $0.contrast = 38 }),
        ("Highlights", { $0.highlights = -60 }),
        ("Shadows", { $0.shadows = 50 }),
        ("Texture", { $0.presence = Presence(texture: 60) }),
        ("Clarity", { $0.presence = Presence(clarity: 47) }),
        ("Dehaze", { $0.presence = Presence(dehaze: 57) }),
        ("Clarity and Dehaze, as the owner had them", { ($0.contrast, $0.presence) = (38, Presence(clarity: 47, dehaze: 57)) }),
        ("Saturation", { $0.saturation = 40 }),
        ("Vibrance", { $0.vibrance = 40 }),
        ("Black and white", { $0.monochrome = Monochrome() }),
    ]

    @Test(arguments: tools.indices) func aToolDrawsOnAFilmWhatItDrawsOnAPhoto(_ i: Int) throws {
        let (name, set) = Self.tools[i]
        var recipe = EditRecipe()
        set(&recipe)
        let gpu = try GPU(), frame = Frame()
        let grader = try FrameGrader(gpu: gpu)
        let film = read(try grader.graded(frame.image, recipe: recipe, headroom: 1))
        let asItCame = read(try grader.graded(frame.image, recipe: EditRecipe(), headroom: 1))
        #expect(apart(film, asItCame).mean > 0.003, "\(name) changes nothing on a film")
        let photo = try OffscreenDevelop(gpu: gpu).develop(
            frame.texture(gpu), parameters: DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: 1, isRAW: false, display: .rec2020))
        let d = apart(film, photo)
        #expect(d.most < 0.01 && d.mean < 0.001, "\(name): the film's frame is not the photo's, \(d)")
    }

    /// The maps are made in textures kept from one frame to the next: each frame has its own all the same.
    @Test func aFrameIsNotDrawnWithTheOneBeforeItsMaps() throws {
        var recipe = EditRecipe()
        recipe.presence = Presence(texture: 40, clarity: 47, dehaze: 57)
        func buffer() throws -> CVPixelBuffer {
            var b: CVPixelBuffer?
            CVPixelBufferCreate(nil, Frame.width, Frame.height, kCVPixelFormatType_64RGBAHalf,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &b)
            return try #require(b)
        }
        let (first, second) = (Frame(), Frame(shift: 0.8))
        let one = try FrameGrader(gpu: GPU()), fresh = try FrameGrader(gpu: GPU())
        let (a, b, c) = (try buffer(), try buffer(), try buffer())
        try one.grade(first.image, recipe: recipe, into: a)
        try one.grade(second.image, recipe: recipe, into: b)
        try fresh.grade(second.image, recipe: recipe, into: c)
        #expect(apart(read(CIImage(cvPixelBuffer: a)), read(CIImage(cvPixelBuffer: b))).mean > 0.01, "the two frames are one")
        #expect(apart(read(CIImage(cvPixelBuffer: b)), read(CIImage(cvPixelBuffer: c))).most < 0.002, "the second frame is drawn with the first's maps")
    }
}
#endif
