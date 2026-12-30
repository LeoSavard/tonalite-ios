// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo developed from a command line as the app exports it (the editor's decode, its passes and its develop, on
// this Mac's GPU): for looking at a merge, or at a frame beside it, as the app shows them.
//
//   photo-develop <photo> <developed.tif> [exposure, stops] [noise reduction] [colour noise reduction]
//   photo-develop write <floats> <width> <height> <baseline exposure> <linear.dng>
//
// The first writes a 16-bit sRGB TIFF at full size, of the edit with nothing set but what is given (noise
// reduction 0…100, as the Detail tool's). The second writes a linear DNG as the merges do, from `width` × `height`
// pixels of red, green and blue in linear Rec. 2020, 32-bit floats in this machine's byte order, 1.0 the picture's
// white: for a picture worked out elsewhere, to be developed as a merge of the app's is.

import Foundation
import Still
#if canImport(Metal)
import Develop
import Export
import Render
#endif

let arguments = CommandLine.arguments
func stop(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}
do {
    if arguments.count == 7, arguments[1] == "write" {
        guard let width = Int(arguments[3]), let height = Int(arguments[4]), let baseline = Float(arguments[5]) else { stop("photo-develop: a width, a height and a baseline exposure", 2) }
        let floats = try Data(contentsOf: URL(fileURLWithPath: arguments[2]), options: .mappedIfSafe)
        guard floats.count == width * height * 12 else { stop("photo-develop: \(floats.count) bytes are not \(width) × \(height) pixels of three floats", 2) }
        let writer = try LinearDNGWriter(url: URL(fileURLWithPath: arguments[6]), width: width, height: height, baselineExposure: baseline)
        try floats.withUnsafeBytes { bytes in
            let all = bytes.bindMemory(to: Float.self)
            for y in stride(from: 0, to: height, by: 64) {
                let rows = min(64, height - y)
                try writer.append(UnsafeBufferPointer(rebasing: all[(y * width * 3)..<((y + rows) * width * 3)]), rows: rows)
            }
        }
        try writer.finish()
    } else if (3...6).contains(arguments.count) {
        #if canImport(Metal)
        var recipe = EditRecipe()
        let numbers = arguments.dropFirst(3).map { Double($0) }
        guard numbers.allSatisfy({ $0 != nil }) else { stop("photo-develop: the exposure and the noise reductions are numbers", 2) }
        if numbers.count > 0 { recipe.exposure = numbers[0]! }
        let (light, colour) = (numbers.count > 1 ? numbers[1]! : 0, numbers.count > 2 ? numbers[2]! : 0)
        if light > 0 || colour > 0 { recipe.detail = Detail(denoiseLuminance: light, denoiseChroma: colour) }
        try Exporter(gpu: GPU()).render(source: URL(fileURLWithPath: arguments[1]), recipe: recipe, settings: ExportSettings(format: .tiff),
                                        to: URL(fileURLWithPath: arguments[2]))
        #else
        stop("photo-develop: the develop needs a Mac", 1)
        #endif
    } else {
        stop("photo-develop <photo> <developed.tif> [exposure] [noise reduction] [colour noise reduction]\nphoto-develop write <floats> <width> <height> <baseline exposure> <linear.dng>", 2)
    }
} catch {
    stop("photo-develop: \(error)", 1)
}
