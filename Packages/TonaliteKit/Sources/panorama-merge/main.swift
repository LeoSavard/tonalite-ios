// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama's folder merged from a command line as the app merges it, with the engine's own develop (Linux too):
// what the server's merge of the same folder is checked against (docs/PANORAMA.md, "The same merge on the server";
// tonality-editor's `tonality-dev pano-package`). The merge is written beside the folder's frames, as the app writes
// it, and what it decided in `merge.json` beside it: give it a copy of a folder that must stay as it is.
//
//   panorama-merge <folder> [--decided <file.json>] [--solution <file.json>] [--pictures <directory>]
//                  [--no-tones] [--no-seams] [--no-adjust] [--max-pixels <count>]
//                  [--projection flat|cylinder|sphere] [--again flat|cylinder|sphere]
//
// `--decided`: nothing is searched or fitted, the picture is drawn as that file says a merge decided (a `merge.json`,
// the phone's or the server's: `Merge.Decided`). `--solution`: what this merge decided, written there too, laid out
// to be read. `--pictures`: each frame as it was developed, one file a frame, `<its name>.rgb16`: the width and the
// height (32 bits each, the low byte first), then red, green and blue a pixel as the merge keeps them (16 bits each,
// `Picture.code`). The server's command reads them in place of its own develop, so that the two merges can be
// compared from the same pictures on. `--projection`: what the panorama is drawn on, in place of what its view takes
// by itself. `--again`: a folder merged already, merged again as that beside its first merge (`Merge.again`).

import Foundation
import Still
import Stitch

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var folder: URL?
var solution: URL?
var decided: URL?
var pictures: URL?
var (tones, seams, adjust, maxPixels) = (true, true, true, 150_000_000)
var projection: Projection?
var again: Projection?
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let a = arguments.next() {
    func value() -> String {
        guard let v = arguments.next() else { fail("\(a) needs a value") }
        return v
    }
    switch a {
    case "--solution": solution = URL(fileURLWithPath: value())
    case "--decided": decided = URL(fileURLWithPath: value())
    case "--pictures": pictures = URL(fileURLWithPath: value(), isDirectory: true)
    case "--no-tones": tones = false
    case "--no-seams": seams = false
    case "--no-adjust": adjust = false
    case "--projection", "--again":
        guard let p = Projection(rawValue: value()) else { fail("\(a) takes flat, cylinder or sphere") }
        if a == "--again" { again = p } else { projection = p }
    case "--max-pixels":
        guard let count = Int(value()) else { fail("--max-pixels takes a count of pixels") }
        maxPixels = count
    default:
        guard folder == nil, !a.hasPrefix("--") else { fail("panorama-merge takes one folder; what is \(a)?") }
        folder = URL(fileURLWithPath: a, isDirectory: true)
    }
}
guard let folder else {
    fail("usage: panorama-merge <folder> [--decided <file.json>] [--solution <file.json>] [--pictures <directory>] [--no-tones] [--no-seams] [--no-adjust] [--max-pixels <count>] [--projection flat|cylinder|sphere] [--again flat|cylinder|sphere]")
}

/// One line a stage, as it begins.
final class Stages: @unchecked Sendable {
    private var last = ""
    private let lock = NSLock()
    func say(_ stage: String) {
        lock.lock()
        defer { lock.unlock() }
        guard stage != last else { return }
        last = stage
        print(stage.lowercased() + " …")
    }
}

do {
    let stages = Stages()
    let started = Date()
    if let pano = try? Panorama.read(folder) {
        for c in Merge.choices(pano, maxPixels: maxPixels) {
            print(c.projection.rawValue + (c.own ? " (its own)" : "") + ": "
                  + String(format: "%d × %d, %.2f times smaller than its frames, %.1f %% left out", c.width, c.height, c.smaller, c.leaves * 100))
        }
    }
    if let again {
        let outcome = try Merge.again(folder, as: again, maxPixels: maxPixels, progress: { stage, _ in stages.say(stage) })
        for line in outcome.notes { print(line) }
        print(String(format: "%@ in %.1f s", outcome.url.path, Date().timeIntervalSince(started)))
        exit(0)
    }
    let developed = try Merge.develop(folder, progress: { stage, _ in stages.say(stage) })
    if let pictures {
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        for f in developed.frames {
            var head = Data()
            for v in [UInt32(f.picture.width), UInt32(f.picture.height)] { withUnsafeBytes(of: v.littleEndian) { head.append(contentsOf: $0) } }
            // The codes as this machine keeps them: the low byte first on every machine the engine builds for.
            let url = pictures.appendingPathComponent(f.name + ".rgb16")
            let codes = f.picture.pixels
            try (head + Data(bytes: codes.baseAddress!, count: codes.count * MemoryLayout<UInt16>.stride)).write(to: url)
        }
    }
    var outcome: Merge.Outcome
    if let decided {
        let made = try JSONDecoder().decode(Merge.Decided.self, from: Data(contentsOf: decided))
        outcome = try Merge.panorama(developed, as: made, progress: { stage, _ in stages.say(stage) })
        print("drawn as \(decided.lastPathComponent) says a merge decided")
    } else {
        outcome = try Merge.panorama(developed, projection: projection, smoothTones: tones, cutSeams: seams, adjust: adjust, maxPixels: maxPixels,
                                     progress: { stage, _ in stages.say(stage) })
    }
    Merge.keep(&outcome, in: folder)
    for line in outcome.notes { print(line) }
    print(String(format: "%@ in %.1f s", outcome.url.path, Date().timeIntervalSince(started)))
    if let solution, let numbers = outcome.solution {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Merge.Decided(notes: outcome.notes, solution: numbers)).write(to: solution)
    }
} catch {
    fail("\(error)")
}
