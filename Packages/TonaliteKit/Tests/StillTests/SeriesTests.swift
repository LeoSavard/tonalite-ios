// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's brackets and bursts as files (docs/PHOTO-MODE.md, "Brackets and bursts"): how a bracket's frames are
// exposed, a series' DNGs and its `shot.json`, and the simulator's made-up ones.

import Foundation
import Testing
@testable import Still

@Test func aBracketsFramesKeepTheMostLightTheyCan() {
    let limits = Bracketing.Limits(iso: 50...6400, shortest: 1.0 / 8000, longest: 1.0 / 15)
    func near(_ a: (seconds: Double, iso: Double), _ s: Double, _ i: Double) -> Bool { abs(a.seconds / s - 1) < 1e-9 && abs(a.iso / i - 1) < 1e-9 }
    // In a room, 1/60 s at ISO 400. Two stops under: the ISO alone, the same light let in. Two over: the shutter
    // alone, four times the light.
    #expect(near(Bracketing.exposure(seconds: 1.0 / 60, iso: 400, stops: -2, limits: limits), 1.0 / 60, 100))
    #expect(near(Bracketing.exposure(seconds: 1.0 / 60, iso: 400, stops: 2, limits: limits), 1.0 / 15, 400))
    #expect(near(Bracketing.exposure(seconds: 1.0 / 60, iso: 400, stops: 0, limits: limits), 1.0 / 60, 400))
    // In daylight, 1/2000 s at the lowest ISO: under by the shutter, which is all that is left.
    #expect(near(Bracketing.exposure(seconds: 1.0 / 2000, iso: 50, stops: -2, limits: limits), 1.0 / 8000, 50))
    #expect(near(Bracketing.exposure(seconds: 1.0 / 2000, iso: 50, stops: 2, limits: limits), 1.0 / 500, 50))
    // Part by one, the rest by the other.
    #expect(near(Bracketing.exposure(seconds: 1.0 / 250, iso: 100, stops: -2, limits: limits), 1.0 / 500, 50))
    #expect(near(Bracketing.exposure(seconds: 1.0 / 30, iso: 800, stops: 2, limits: limits), 1.0 / 15, 1600))
    // In the dark, already as long as a frame may be: over by the ISO. A shutter set by hand longer than that
    // is not shortened.
    #expect(near(Bracketing.exposure(seconds: 1.0 / 15, iso: 1600, stops: 2, limits: limits), 1.0 / 15, 6400))
    #expect(near(Bracketing.exposure(seconds: 0.5, iso: 100, stops: 2, limits: limits), 0.5, 400))
    // Against the limits, what can be reached: a stop of the two.
    #expect(near(Bracketing.exposure(seconds: 1.0 / 15, iso: 3200, stops: 2, limits: limits), 1.0 / 15, 6400))
    #expect(near(Bracketing.exposure(seconds: 1.0 / 4000, iso: 50, stops: -2, limits: limits), 1.0 / 8000, 50))
    // The steps are the shot's own exposure first, and what is asked is what the light then is.
    #expect(Bracketing.steps == [0, -2, 2] && Bracketing.burstFrames == 8)
    for stops in [-2.0, 2] {
        let e = Bracketing.exposure(seconds: 1.0 / 100, iso: 200, stops: stops, limits: limits)
        #expect(abs(log2(e.seconds * e.iso / (200.0 / 100)) - stops) < 1e-9)
    }
    // A frame's metadata shows the exposure asked: within a sixth of a stop each, an ISO written whole.
    #expect(Bracketing.shows(seconds: 0.01666, iso: 101, asked: (1.0 / 60, 100)))
    #expect(!Bracketing.shows(seconds: 1.0 / 60, iso: 400, asked: (1.0 / 60, 100)))
    #expect(!Bracketing.shows(seconds: 1.0 / 30, iso: 100, asked: (1.0 / 15, 100)))
    #expect(!Bracketing.shows(seconds: nil, iso: 100, asked: (1.0 / 15, 100)))
}

@Test func aSeriesIsADNGAFrameAndTheirTimesAndExposures() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    let date = Date(timeIntervalSince1970: 1_797_157_730)  // 2026-12-13 10:28:50 UTC
    func frame(_ k: Int, seconds: Double, iso: Double) -> ShotWriter.Frame {
        var camera = Shot.Camera(name: "main", file: "", width: 16, height: 8, time: 100 + Double(k) / 30)
        (camera.exposureSeconds, camera.iso) = (seconds, iso)
        return ShotWriter.Frame(camera: camera, packed: Data(Btp2.pack([UInt16](repeating: UInt16(300 + k), count: 16 * 8), width: 16, height: 8)),
                                bytesPerRow: 24, pattern: [2, 1, 1, 0], black: 256, white: 4095, cameraToXYZ: TestChart.cameraToXYZ, gain: 1)
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bracket-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    var writer = try ShotWriter.Series(.bracket, into: dir, date: date, orientation: 6, timeZone: utc)
    try writer.add(frame(0, seconds: 1.0 / 60, iso: 400), step: 0)
    try writer.add(frame(1, seconds: 1.0 / 60, iso: 100), step: -2)
    try writer.add(frame(2, seconds: 1.0 / 15, iso: 400), step: 2)
    let shot = try writer.finish(notes: ["a note"])
    #expect(shot.series == .bracket && shot.together == .single)
    let frames = try #require(shot.frames)
    #expect(frames.map(\.file) == ["20261213-102850-main-1.dng", "20261213-102850-main-2.dng", "20261213-102850-main-3.dng"])
    #expect(frames.map(\.step) == [0, -2, 2])
    let seconds: [Double?] = [1.0 / 60, 1.0 / 60, 1.0 / 15]
    let times: [Double] = [100, 100 + 1.0 / 30, 100 + 2.0 / 30]
    #expect(frames.map(\.iso) == [400, 100, 400])
    #expect(frames.map(\.exposureSeconds) == seconds)
    #expect(frames.map(\.time) == times)
    // The shot's own frame, until it is merged: the first.
    #expect(shot.cameras == [frames[0]] && shot.main?.file == "20261213-102850-main-1.dng")
    #expect(try Shot.read(dir) == shot)
    for f in frames {
        let data = try Data(contentsOf: dir.appendingPathComponent(f.file))
        #expect(data.count > 16 * 8 * 2)
    }
    // A frame of the wrong size is refused, and a series of none.
    var short = frame(3, seconds: 1, iso: 100)
    short.packed.removeLast(30)
    #expect(throws: MosaicDNG.Failure.self) { try writer.add(short) }
    #expect(throws: MosaicDNG.Failure.self) { try ShotWriter.Series(.burst, into: dir, date: date, orientation: 1).finish() }

    // A shot written before there were series reads as it did.
    let old = #"{"cameras":[{"file":"a-main.dng","height":8,"name":"main","time":1,"width":16}],"notes":[],"taken":"2026-12-13T10:28:50Z","together":"single","version":1}"#
    let before = try JSONDecoder().decode(Shot.self, from: Data(old.utf8))
    #expect(before.series == nil && before.frames == nil && before.cameras.count == 1)
}

@Test func theTestChartsBracketAndBurstAreAsTheCamerasWouldBe() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chart-series-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    var said: [[Int]] = []
    let bracket = try TestChart.series(.bracket, into: dir.appendingPathComponent("bracket"), date: Date(), width: 128, height: 96) {
        said.append([$0, $1, $2])
    }
    #expect(said == [[1, 0, 3], [1, 1, 3], [2, 1, 3], [2, 2, 3], [3, 2, 3], [3, 3, 3]])
    let frames = try #require(bracket.frames)
    #expect(bracket.series == .bracket && frames.map(\.step) == [0, -2, 2])
    // Two stops under by the ISO, two over by the shutter.
    #expect(frames.map(\.iso) == [100, 25, 100])
    let shutters: [Double] = frames.map { (1 / ($0.exposureSeconds ?? 1)).rounded() }
    #expect(shutters == [60, 60, 15])
    // The sensels follow: a patch of the chart four times lower, and four times higher or clipped.
    func sensels(_ shot: Shot, _ k: Int, in folder: String) throws -> [UInt16] {
        let r = try TIFF.Reader(Data(contentsOf: dir.appendingPathComponent(folder).appendingPathComponent(shot.frames![k].file)))
        let ifd0 = try r.directory(r.first)
        let raw = try r.directory(Int(r.numbers(ifd0[330])[0]))
        let at = Int(r.numbers(raw[273])[0])
        return (0..<(128 * 96)).map { UInt16(r.data[r.data.startIndex + at + 2 * $0]) | UInt16(r.data[r.data.startIndex + at + 2 * $0 + 1]) << 8 }
    }
    let (own, under, over) = (try sensels(bracket, 0, in: "bracket"), try sensels(bracket, 1, in: "bracket"), try sensels(bracket, 2, in: "bracket"))
    func mean(_ s: [UInt16]) -> Double { s.reduce(0.0) { $0 + Double($1) } / Double(s.count) - 256 }
    #expect(abs(mean(under) / mean(own) - 0.25) < 0.02, "\(mean(under) / mean(own))")
    func clipped(_ s: [UInt16]) -> Int { s.filter { $0 == 4095 }.count }
    #expect(clipped(over) > 20 * max(clipped(own), 1) && clipped(under) == 0, "\(clipped(over)) and \(clipped(own)) clipped")
    // A third of them clip two stops over, so the whole is 2.3 times the light, not 4.
    #expect(mean(over) > 2 * mean(own), "\(mean(over) / mean(own))")

    let burst = try TestChart.series(.burst, into: dir.appendingPathComponent("burst"), date: Date(), width: 128, height: 96)
    let eight = try #require(burst.frames)
    #expect(burst.series == .burst && eight.count == 8 && eight.allSatisfy { $0.step == nil && $0.iso == 100 })
    #expect(Set(eight.map(\.file)).count == 8 && burst.cameras == [eight[0]])
    // One exposure, each frame its own noise.
    let (a, b) = (try sensels(burst, 0, in: "burst"), try sensels(burst, 1, in: "burst"))
    #expect(a != b && abs(mean(a) / mean(b) - 1) < 0.05, "\(mean(a) / mean(b))")
    #expect(try Shot.read(dir.appendingPathComponent("burst")) == burst)
}

@Test func aMergeIsNamedForWhatItWasMadeOf() {
    // Photos taken before: the first and the last, the last by its number where only numbers differ.
    #expect(Shot.mergedName(of: ["IMG_0412.DNG", "IMG_0413.DNG", "IMG_0419.DNG"]) == "merged_IMG_0412-0419.dng")
    #expect(Shot.mergedName(of: ["DSC01234.ARW", "IMG_0419.HEIC"]) == "merged_DSC01234-IMG_0419.dng")
    #expect(Shot.mergedName(of: ["IMG_0412.DNG", "IMG_0412.DNG"]) == "merged_IMG_0412.dng")
    #expect(Shot.mergedName(of: ["a/b.jpg", "sunset.jpg"]) == "merged_a_b-sunset.dng")
    #expect(Shot.mergedName(of: ["12.jpg", "15.jpg"]) == "merged_12-15.dng")
    #expect(Shot.mergedName(of: []) == "merged.dng")
    // A shot's own frames: its folder, which says what and when.
    #expect(Shot.mergedName(in: URL(fileURLWithPath: "/tmp/Shots/panorama-20261218-093015", isDirectory: true)) == "merged_panorama-20261218-093015.dng")
}
