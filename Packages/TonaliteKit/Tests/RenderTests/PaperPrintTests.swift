// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A paper print merged from photos in files, as the app does it (PhotoMerge.paperPrint; docs/PRINT.md): made-up close-ups of a
// made-up print, each from its own place and a little tilted, written as JPEGs that say their lens, one of them turned as a
// phone held upright turns it. What the merge computes is StitchTests' PrintTests'.

#if canImport(Metal) && canImport(CoreImage)
import CoreImage
import Decode
import Foundation
import ImageIO
import Metal
import PhotoMerge
import Render
import Testing
import UniformTypeIdentifiers

private let context = CIContext()

/// A sheet with detail at three sizes and colours of its own, `width` × `height` pixels.
private func sheet(_ width: Int, _ height: Int, seed: Double = 0) -> CIImage {
    let all = CGRect(x: 0, y: 0, width: width, height: height)
    /// Noise of `size` pixels a grain, softened by as much, about a half.
    func noise(_ size: Double, _ at: Double) -> CIImage {
        CIFilter(name: "CIRandomGenerator")!.outputImage!.transformed(by: CGAffineTransform(translationX: -at - seed, y: -at * 0.7 - seed))
            .cropped(to: CGRect(x: -8, y: -8, width: Double(width) / size + 16, height: Double(height) / size + 16))
            .settingAlphaOne(in: CGRect(x: -8, y: -8, width: Double(width) / size + 16, height: Double(height) / size + 16))
            .applyingGaussianBlur(sigma: 1).transformed(by: CGAffineTransform(scaleX: size, y: size)).cropped(to: all)
    }
    func adding(_ a: CIImage, _ b: CIImage) -> CIImage { a.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: b]).settingAlphaOne(in: all) }
    let sum = adding(adding(noise(1.5, 100), noise(8, 900)), noise(70, 2000))
    // The three about 1.5 in all: brought to 0.3, their differences kept.
    return sum.applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: 0.8, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.8, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0.8, w: 0),
        "inputBiasVector": CIVector(x: -0.9, y: -0.9, z: -0.9, w: 0)])
        .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0.02, y: 0.02, z: 0.02, w: 1), "inputMaxComponents": CIVector(x: 0.8, y: 0.8, z: 0.8, w: 1)])
        .cropped(to: all)
}

/// The sheet as a camera of 24 mm (on 35 mm film) sees it from `height` over (`x`, `y`), all in the sheet's pixels, tilted by a little.
private func closeUp(_ sheet: CIImage, x: Double, y: Double, height: Double, tilt: (Double, Double), turn: Double, w: Int, h: Int, light: Double = 1) -> CIImage {
    let f = 24.0 / 36 * Double(max(w, h))
    func lands(_ u: Double, _ v: Double) -> CGPoint {
        // The pixel's ray, turned about the camera's own axis, then tilted about the sheet's two.
        let (px, py) = ((u * cos(turn) - v * sin(turn)) / f, (u * sin(turn) + v * cos(turn)) / f)
        let (dx, dy, dz) = (px + tilt.0, py + tilt.1, 1 - px * tilt.0 - py * tilt.1)
        return CGPoint(x: x + height * dx / dz, y: y + height * dy / dz)
    }
    let (r, t) = (Double(w) / 2, Double(h) / 2)
    let square = sheet.applyingFilter("CIPerspectiveCorrection", parameters: [
        "inputTopLeft": CIVector(cgPoint: lands(-r, t)), "inputTopRight": CIVector(cgPoint: lands(r, t)),
        "inputBottomLeft": CIVector(cgPoint: lands(-r, -t)), "inputBottomRight": CIVector(cgPoint: lands(r, -t)), "inputCrop": true])
    let e = square.extent
    return square.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
        .concatenating(CGAffineTransform(scaleX: Double(w) / e.width, y: Double(h) / e.height)))
        .applyingFilter("CIExposureAdjust", parameters: ["inputEV": log2(light)])
        .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
}

private func write(_ image: CIImage, _ name: String, in folder: URL, onItsSide: Bool = false, second: Int) throws -> PhotoMerge.Source {
    let shown = onItsSide ? image.oriented(.left) : image
    let moved = shown.transformed(by: CGAffineTransform(translationX: -shown.extent.minX, y: -shown.extent.minY))
    let made = try #require(context.createCGImage(moved, from: moved.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
    let url = folder.appendingPathComponent(name)
    let to = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(to, made, [
        kCGImageDestinationLossyCompressionQuality: 0.95, kCGImagePropertyOrientation: onItsSide ? 6 : 1,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifFocalLenIn35mmFilm: 24,
                                         kCGImagePropertyExifDateTimeOriginal: String(format: "2026:12:30 12:00:%02d", second)],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Made up", kCGImagePropertyTIFFModel: "Close-up"],
    ] as CFDictionary)
    #expect(CGImageDestinationFinalize(to))
    return PhotoMerge.Source(url: url, name: name)
}

private func folder(_ what: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(what)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Six close-ups in two rows, each overlapping its neighbours by about half, the fourth as a phone held upright has it.
private func closeUps(of print: CIImage, w: Int, h: Int, in dir: URL, rows: Int = 2, columns: Int = 3) throws -> [PhotoMerge.Source] {
    let (W, H) = (print.extent.width, print.extent.height)
    // Each photo's own width on the sheet: the sheet's, shared by the columns that overlap by half.
    let across = W / (Double(columns + 1) / 2) * 0.96, height = across / 1.5
    var out: [PhotoMerge.Source] = []
    for r in 0..<rows {
        for c in 0..<columns {
            let i = r * columns + c
            let wave = Double(i % 5) - 2
            let one = closeUp(print, x: W * (Double(c) + 1) / Double(columns + 1), y: H * (Double(r) + 1) / Double(rows + 1), height: height * (1 + 0.03 * wave),
                              tilt: (0.02 * wave, -0.015 * wave), turn: 0.03 * wave, w: w, h: h, light: 1 + 0.05 * wave)
            out.append(try write(one, "close-\(i).jpg", in: dir, onItsSide: i == 3, second: i))
        }
    }
    return out
}

@Suite("A paper print from photos in files", .serialized)
struct PaperPrintTests {
    @Test(arguments: [true, false]) func closeUpsBecomeOnePicture(glare: Bool) throws {
        let dir = try folder("print")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paper = sheet(2000, 1300)
        let sources = try closeUps(of: paper, w: 1000, h: 750, in: dir)
        let url = dir.appendingPathComponent("merged.dng")
        nonisolated(unsafe) var said: [(String, Double)] = []
        let out = try PhotoMerge.paperPrint(sources, to: url, glare: glare) { said.append(($0, $1)) }
        #expect(out.leftOut.isEmpty, "\(out.leftOut)")
        #expect(out.notes.contains { $0.hasPrefix("6 photos placed") }, "\(out.notes)")
        // The sheet's own shape, as large as the photos see it: 1000 pixels of theirs for 960 of the sheet's.
        #expect((1500...2300).contains(out.result.width) && (1000...1600).contains(out.result.height), "\(out.result.width) × \(out.result.height)")
        #expect(said.first?.0 == "Reading the photos" && said.contains { $0.0 == "Merging" } && said.allSatisfy { (0...1).contains($0.1) })
        // It opens in the editor, as its photos do: as bright, and with their detail.
        let gpu = try GPU()
        let opened = try ImageDecoder(gpu: gpu).decode(url, maxDimension: 1000), photo = try ImageDecoder(gpu: gpu).decode(sources[1].url, maxDimension: 500)
        #expect(opened.isRAW && Int(opened.fullSize.width) == out.result.width)
        let (a, b) = (try light(opened.texture, gpu), try light(photo.texture, gpu))
        #expect(abs(log2(a / b)) < 0.15, "the merge opens at \(a), its photo at \(b)")
    }

    @Test func aPhotoOfSomethingElseIsLeftOutAndNamed() throws {
        let dir = try folder("print")
        defer { try? FileManager.default.removeItem(at: dir) }
        var sources = try closeUps(of: sheet(2000, 1300), w: 1000, h: 750, in: dir)
        // Mirrored: Core Image's noise is one tile over and over, and any other part of it would hold the same details.
        let other = closeUp(sheet(2000, 1300, seed: 5000), x: 1000, y: 650, height: 600, tilt: (0, 0), turn: 0, w: 1000, h: 750).oriented(.upMirrored)
        sources.append(try write(other, "other.jpg", in: dir, second: 20))
        let out = try PhotoMerge.paperPrint(sources, to: dir.appendingPathComponent("merged.dng"))
        #expect(out.leftOut == ["other.jpg"], "\(out.leftOut)")
        #expect(throws: (any Error).self) { try PhotoMerge.paperPrint([sources[0]], to: dir.appendingPathComponent("one.dng")) }
    }

    /// Sixteen photos of 12 MP, read at the phone's budget (or `PRINT_BUDGET`): how long and how much memory each part takes (`TONALITE_MEMORY=1`).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TONALITE_MEMORY"] == "1")) func atACamerasSize() throws {
        let dir = try folder("print-large")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sources = try autoreleasepool { try closeUps(of: sheet(9000, 6500), w: 4032, h: 3024, in: dir, rows: 4, columns: 4) }
        context.clearCaches()
        let began = Date(), before = held(), budget = ProcessInfo.processInfo.environment["PRINT_BUDGET"].flatMap { Int($0) } ?? 120_000_000
        // Looked at a hundred times a second, by the part the merge says it is at.
        let lock = NSLock()
        nonisolated(unsafe) var part = "Reading the photos", most: [String: Double] = [:], order = ["Reading the photos"], going = true
        let watch = Thread {
            while true {
                let now = held()
                lock.lock()
                most[part] = max(most[part] ?? 0, now)
                let on = going
                lock.unlock()
                if !on { return }
                usleep(10_000)
            }
        }
        watch.start()
        let out = try PhotoMerge.paperPrint(sources, to: dir.appendingPathComponent("merged.dng"), budget: budget) { what, _ in
            lock.lock()
            if part != what { part = what; if !order.contains(what) { order.append(what); print(String(format: "PRINT %@ from %.0f s", what, Date().timeIntervalSince(began))) } }
            lock.unlock()
        }
        lock.lock()
        going = false
        print(String(format: "PRINT %d × %d from %d photos in %.0f s; %.0f MB before; left out %d", out.result.width, out.result.height, sources.count,
                     Date().timeIntervalSince(began), before, out.leftOut.count))
        for what in order { print(String(format: "PRINT %@: %.0f MB at most", what, most[what] ?? 0)) }
        lock.unlock()
        print("PRINT " + out.notes.joined(separator: "\nPRINT "))
    }
}

/// The mean of the green, linear.
private func light(_ t: MTLTexture, _ gpu: GPU) throws -> Double {
    let image = try #require(CIImage(mtlTexture: t, options: [.colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!]))
    let mean = try #require(CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent.insetBy(dx: 100, dy: 100))])?.outputImage)
    var px = [Float](repeating: 0, count: 4)
    context.render(mean, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!)
    return Double(px[1])
}

/// What the process holds now, as the system counts it against an app, in MB.
private func held() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Double(info.phys_footprint) / 1e6
}
#endif
