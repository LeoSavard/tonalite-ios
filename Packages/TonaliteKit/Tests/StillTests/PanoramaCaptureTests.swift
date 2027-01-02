// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still

private let deg = Double.pi / 180

/// A phone held upright, its back camera looking along the world's +x turned by `yaw`, tilted up by `pitch`.
private func phone(yaw: Double, pitch: Double = 0) -> Rotation {
    Rotation.phoneToBackCamera.transposed * Rotation.camera(yaw: yaw, pitch: pitch, roll: .pi / 2)
}

@Test func aTurnAndItsVectorAreEachOthersInverse() {
    for v in [(0.1, -0.2, 0.3), (0, 0, 1e-9), (2.5, 0.4, -1.1), (.pi, 0, 0), (0, -.pi * 0.999, 0)] {
        let r = Rotation.turn(v)
        let back = Rotation.turn(r.vector)
        #expect((back * r.transposed).angle < 1e-6, "\(v)")
    }
    let a = Rotation.camera(yaw: 0.2, pitch: 0.1), b = Rotation.camera(yaw: 0.5, pitch: -0.2, roll: 0.1)
    #expect((a.towards(b, 0) * a.transposed).angle < 1e-12 && (a.towards(b, 1) * b.transposed).angle < 1e-9)
    let half = a.towards(b, 0.5)
    #expect(abs((half * a.transposed).angle - (b * half.transposed).angle) < 1e-9)
}

@Test func thePhonesMotionFileSaysWhereTheCameraLookedAtAnyTime() throws {
    // A phone turning left at 10° a second, a sample a hundredth of a second, as motion.csv keeps it.
    var text = "# a comment\n" + MotionTrack.columns.joined(separator: ",") + "\n"
    for i in 0...200 {
        let t = 100 + Double(i) / 100
        text += MotionTrack.row(time: t, worldToPhone: phone(yaw: 10 * deg * (t - 100)), rate: (0, 10 * deg, 0)) + "\n"
    }
    let track = MotionTrack.parse(text)
    #expect(track.samples.count == 201)
    let at = try #require(track.rotation(at: 100.755))
    #expect(abs(at.yawPitch.yaw - 7.55 * deg) < 1e-6 && abs(at.yawPitch.pitch) < 1e-6, "yaw \(at.yawPitch.yaw / deg)°")
    // Held upright, the sensor's frame turns a quarter clockwise.
    #expect(abs(PanoramaGuide.roll(at) - .pi / 2) < 1e-6)
    #expect(abs(try #require(track.speed(from: 100.5, to: 100.6)) - 10 * deg) < 1e-6)
    #expect(abs(try #require(track.turned(from: 100.5, to: 100.6)) - 1 * deg) < 1e-6)
    #expect(track.rotation(at: 99) == nil && track.rotation(at: 102.05) != nil && track.rotation(at: 103) == nil)
    // While a panorama is taken, only the last samples are kept.
    var live = MotionTrack(capacity: 50)
    for s in track.samples { live.add(s) }
    #expect(live.samples.count == 50 && live.rotation(at: 100.2) == nil && live.rotation(at: 101.9) != nil)
}

@Test func whatIsDrawnOverThePreviewIsForTheFrameItShows() throws {
    // A phone turning left at 30° a second; the camera hands over a frame a thirtieth of a second, each 60 ms after
    // its exposure began (1/100 s).
    var track = MotionTrack()
    for i in 0...100 {
        let t = 100 + Double(i) / 100
        track.add(MotionTrack.Sample(time: t, rotation: Rotation.camera(yaw: 30 * deg * (t - 100), pitch: 0), speed: 30 * deg))
    }
    let now = 100.9
    let frame = (time: 100.84, exposureSeconds: 0.01)
    let moment = MotionTrack.shownMoment(now: now, frame: frame)
    #expect(abs(moment - 100.845) < 1e-9)
    // Drawn for the newest reading, a point would stand 1.65° ahead of the picture: 10 points of a screen 390 wide
    // showing 65°.
    let shown = try #require(track.rotation(at: moment)), newest = try #require(track.rotation(at: now))
    #expect(abs((newest * shown.transposed).angle - 1.65 * deg) < 1e-6)
    // Set by eye, later or sooner.
    #expect(abs(MotionTrack.shownMoment(now: now, frame: frame, later: -0.01) - 100.835) < 1e-9)
    // No frame, a frame from long ago (the camera busy) or one whose time is not on this clock: the usual delay.
    #expect(abs(MotionTrack.shownMoment(now: now, frame: nil) - 100.83) < 1e-9)
    #expect(abs(MotionTrack.shownMoment(now: now, frame: (time: 100.5, exposureSeconds: 0.01)) - 100.83) < 1e-9)
    #expect(abs(MotionTrack.shownMoment(now: now, frame: (time: 250, exposureSeconds: 0.01), usual: 0.05) - 100.85) < 1e-9)
}

@Test func theSpheresPointsCoverItAndAreSpacedByTheLens() {
    // The main lens upright (50° across, 65° up) and on its side, and a long lens: every direction of the sphere is
    // inside a frame, and farther from a frame's edge than a twentieth of it almost everywhere.
    for (across, up, overlap) in [(50.0, 65.0, 0.35), (65.0, 50.0, 0.35), (25.0, 33.0, 0.5), (100.0, 80.0, 0.3)] {
        let guide = PanoramaGuide(across: across * deg, up: up * deg, start: .init(yaw: 0.3, pitch: 5 * deg), overlap: overlap)
        let targets = guide.targets()
        var missed = 0, thin = 0, all = 0
        for i in 0..<4000 {
            // Points spread evenly over the sphere (a spiral).
            let z = 1 - 2 * (Double(i) + 0.5) / 4000, yaw = Double(i) * 2.399963
            let pitch = asin(z)
            all += 1
            if !targets.contains(where: { guide.sees($0, yaw: yaw, pitch: pitch) }) { missed += 1 }
            if !targets.contains(where: { guide.sees($0, yaw: yaw, pitch: pitch, shrink: 0.1) }) { thin += 1 }
        }
        #expect(missed == 0, "\(across)° × \(up)°: \(missed) of \(all) directions in no frame, \(targets.count) frames")
        #expect(Double(thin) / Double(all) < 0.01, "\(across)° × \(up)°: \(thin) of \(all) directions at a frame's very edge")
    }
    // A longer lens, more points.
    let wide = PanoramaGuide(across: 50 * deg, up: 65 * deg, start: .init(yaw: 0, pitch: 0)).targets().count
    let long = PanoramaGuide(across: 25 * deg, up: 33 * deg, start: .init(yaw: 0, pitch: 0)).targets().count
    #expect(long > 3 * wide, "\(long) points for the long lens, \(wide) for the main one")
    // Only the part asked for.
    let extent = PanoramaGuide.Extent(yaw: 0, halfAcross: 60 * deg, low: -20 * deg, high: 40 * deg)
    let part = PanoramaGuide(across: 50 * deg, up: 65 * deg, start: .init(yaw: 0, pitch: 0), extent: extent)
    #expect(part.targets().count < wide / 2 && part.targets().allSatisfy { abs($0.yaw) < 100 * deg && $0.pitch < 70 * deg })
    // Before any frame, the nearest point to where the camera looks; and the points as the camera sees them.
    let looking = Rotation.camera(yaw: 0.1, pitch: 0.05)
    #expect(part.next(looking: looking, frames: []) != nil)
    #expect(PanoramaGuide.Points(part, frames: [looking]).taken.count == 1)
}

@Test func aSurveyGivesOneExposureAFocusAndThePartOfTheSphereLookedAt() throws {
    let limits = Bracketing.Limits(iso: 50...6400, shortest: 1.0 / 20000, longest: 1.0 / 30)
    // A sweep of a room with a window: 120° across, 30° up and down. The camera exposes each moment by itself: the
    // window (16 times the room's light) at 1/2000 s, the room at 1/125 s, both at ISO 50.
    var survey = PanoramaSurvey()
    for i in 0...40 {
        let yaw = (-60 + 3 * Double(i)) * deg
        let window = abs(yaw) < 15 * deg
        var s = PanoramaSurvey.Sample(time: Double(i) / 10, yaw: yaw, pitch: (i % 2 == 0 ? 15 : -15) * deg,
                                      exposureSeconds: window ? 1.0 / 2000 : 1.0 / 125, iso: 50,
                                      highlight: 0.7, clipped: 0, shadow: window ? 0.004 : 0.02)
        s.lensPosition = window ? 0.9 : 0.5
        s.near = window ? 4 : 1.2
        s.far = window ? 30 : 3
        survey.add(s)
    }
    let focal = 3000.0
    let plan = try #require(survey.plan(limits: limits, focal: focal, across: 50 * deg, up: 65 * deg, overlap: 0.35))
    // The window just under white: the sample that saw it read 0.7 at 1/2000 s, so 0.8 is 1/1750 s at ISO 50.
    #expect(abs(plan.exposureSeconds - 0.8 / 0.7 / 2000) < 1e-6 && plan.iso == 50, "\(plan.exposureSeconds) s at ISO \(plan.iso)")
    // The camera's own exposure of the scene is the room's, most of the sweep: the plan is 3.8 stops under it for
    // the window, and says so (the screen goes that much darker when the survey ends).
    #expect(abs(try #require(plan.metered) - 50.0 / 125) < 1e-9)
    #expect(plan.notes.contains { $0.contains("3.8 stops under the camera's own exposure, to keep the brightest parts") }, "\(plan.notes)")
    // The room's shadows are then far down: several frames a direction.
    #expect(plan.burst > 1 && plan.burst <= Bracketing.burstFrames, "\(plan.burst) frames")
    #expect(plan.sceneStops > 8)
    // The focus half way between the nearest and the farthest the lens went.
    #expect(abs(try #require(plan.lensPosition) - 0.7) < 1e-9)
    #expect(plan.notes.contains { $0.contains("one focus") })
    // What was looked at, a frame around.
    let extent = try #require(plan.extent)
    #expect(abs(extent.yaw) < 1 * deg && abs(extent.halfAcross - 85 * deg) < 1 * deg, "\(extent.yaw / deg)° ± \(extent.halfAcross / deg)°")
    #expect(abs(extent.low + 47.5 * deg) < 1e-9 && abs(extent.high - 47.5 * deg) < 1e-9)
    // Things 1.2 m away move against the far ones: more shared between frames, and the person told.
    #expect(try #require(plan.parallaxPixels) > 8 && plan.overlap > 0.35)
    // With no survey, by what the first photo is focused on: the owner's depth photos and panoramas of 2027-01-02, the main lens, which
    // focuses from 24 cm.
    #expect(abs(try #require(PanoramaSurvey.focused(lensPosition: 0.639, nearest: 0.24)) - 0.87) < 0.08)
    #expect(PanoramaSurvey.focused(lensPosition: 0.85, nearest: 0.24) == nil && PanoramaSurvey.focused(lensPosition: 0.5, nearest: 0) == nil)
    let near = try #require(PanoramaSurvey.focused(lensPosition: 0.69, nearest: 0.24)), close = PanoramaSurvey.overlap(0.35, near: near, focal: 2900, across: 0.95)
    #expect(near > 1 && near < 1.5 && close.pixels > 40 && abs(close.overlap - 0.55) < 1e-9, "\(near) m, \(close)")
    #expect(PanoramaSurvey.overlap(0.35, near: 8, focal: 2900, across: 0.95).overlap == 0.35)
    #expect(plan.notes.contains { $0.contains("turn the phone about its camera") })
    // A dim room: the exposure stops where a hand blurs it by a pixel, and the ISO rises instead.
    var dim = PanoramaSurvey()
    dim.add(.init(time: 0, yaw: 0, pitch: 0, exposureSeconds: 1.0 / 30, iso: 1600, highlight: 0.5, clipped: 0, shadow: 0.01))
    let night = try #require(dim.plan(limits: limits, focal: focal, across: 50 * deg, up: 65 * deg, overlap: 0.35))
    #expect(abs(night.exposureSeconds - 1 / (0.02 * focal)) < 1e-9 && night.iso > 1600 && abs(night.blurPixels - 1) < 1e-9)
    #expect(night.burst == Bracketing.burstFrames)
    #expect(abs(PanoramaSurvey.gate(seconds: night.exposureSeconds, focal: focal) - 0.02) < 1e-9)
    // A dark room, as the owner's of 2026-12-23: the camera by itself at 1/15 s and its highest ISO, the brightest
    // thing at 3 % of the sensor's range. The highest ISO at a pixel of blur (1/57 s) is two stops under the camera's
    // own exposure and seven under the sensor's white: the frame lengthens to the camera's own instead, 3.8 pixels of
    // blur in a hand held still, and says so; it is no darker than the screen was.
    let phone = Bracketing.Limits(iso: 50...5184, shortest: 1.0 / 20000, longest: 1.0 / 15)
    var dark = PanoramaSurvey()
    for i in 0..<9 {
        dark.add(.init(time: Double(i), yaw: Double(i) * 0.2, pitch: 0, exposureSeconds: 1.0 / 15, iso: 5184,
                       highlight: 0.03, clipped: 0, shadow: 0.002))
    }
    let room = try #require(dark.plan(limits: phone, focal: 2863, across: 57 * deg, up: 75 * deg, overlap: 0.35))
    #expect(abs(room.exposureSeconds - 1.0 / 15) < 1e-9 && room.iso == 5184, "\(room.exposureSeconds) s at ISO \(room.iso)")
    #expect(abs(room.blurPixels - 0.02 * 2863 / 15) < 1e-9)
    #expect(abs(try #require(room.metered) - 5184.0 / 15) < 1e-9)
    #expect(room.notes.contains { $0.contains("little light: frames of 3.8 pixels of blur") }, "\(room.notes)")
    #expect(!room.notes.contains { $0.contains("darker than") }, "\(room.notes)")
    // As it was (one pixel of blur and no more): two stops darker than the camera's own, said in those words.
    let strict = try #require(dark.plan(limits: phone, focal: 2863, across: 57 * deg, up: 75 * deg, overlap: 0.35, loosest: 1))
    #expect(abs(strict.exposureSeconds - 1 / (0.02 * 2863)) < 1e-9 && strict.iso == 5184)
    #expect(strict.notes.contains { $0.contains("1.9 stops darker than the camera's own exposure") }, "\(strict.notes)")
    // A long lens there: four pixels of blur are a shorter frame, and it stays darker than the camera's own.
    let long = try #require(dark.plan(limits: phone, focal: 8000, across: 20 * deg, up: 27 * deg, overlap: 0.5))
    #expect(abs(long.exposureSeconds - 4 / (0.02 * 8000)) < 1e-9 && abs(long.blurPixels - 4) < 1e-9)
    #expect(long.notes.contains { $0.contains("1.4 stops darker than the camera's own exposure") }, "\(long.notes)")
    // A frame that clipped was brighter than it read.
    var bright = PanoramaSurvey()
    bright.add(.init(time: 0, yaw: 0, pitch: 0, exposureSeconds: 1.0 / 100, iso: 50, highlight: 1, clipped: 0.05, shadow: 0.1))
    let held = try #require(bright.plan(limits: limits, focal: focal, across: 50 * deg, up: 65 * deg, overlap: 0.35))
    #expect(abs(held.exposureSeconds - 0.4 / 100) < 1e-9 && held.notes.contains { $0.contains("clipped") })
    #expect(PanoramaSurvey().plan(limits: limits, focal: focal, across: 1, up: 1, overlap: 0.3) == nil)
}

@Test func withNoSurveyTheCamerasOwnExposureIsSplitAgainForAHand() throws {
    let phone = Bracketing.Limits(iso: 50...5184, shortest: 1.0 / 20000, longest: 1.0 / 15)
    let focal = 2792.0
    let pixel = 1 / (0.02 * focal)
    // A room, as the owner's capture of 2026-12-23 with no survey: the camera by itself at 1/15 s and ISO 640. The
    // same light in a frame a hand blurs by a pixel, 1/56 s, at ISO 2383, and eight frames a direction for four.
    let room = PanoramaSurvey.split(seconds: 1.0 / 15, iso: 640, limits: phone, focal: focal, frames: 4)
    #expect(abs(room.exposureSeconds - pixel) < 1e-12 && abs(room.iso - 640 / 15 / pixel) < 1e-6, "\(room)")
    #expect(abs(room.exposureSeconds * room.iso - 640.0 / 15) < 1e-9 && abs(room.blurPixels - 1) < 1e-9 && room.burst == 8)
    let roomNote = try #require(room.note)
    #expect(roomNote == "the camera's own exposure split again: 1/56 s at ISO 2383 where it chose 1/15 s at ISO 640, 1.0 pixels of blur in a hand held still where it was 3.7; 8 frames a direction")
    // Daylight: the camera's own frame is short already, and stays.
    let day = PanoramaSurvey.split(seconds: 1.0 / 1000, iso: 50, limits: phone, focal: focal, frames: 4)
    #expect(day.exposureSeconds == 1.0 / 1000 && day.iso == 50 && day.burst == 4 && day.note == nil)
    // A little shorter than the camera's own is not worth a change: 1/60 s stays, where a pixel is 1/56 s.
    let near = PanoramaSurvey.split(seconds: 1.0 / 53.5, iso: 400, limits: phone, focal: focal, frames: 4)
    #expect(near.exposureSeconds == 1.0 / 53.5 && near.note == nil)
    // Dimmer: the ISO ends before a pixel of blur is reached. The frame is as long as the light then asks, the
    // picture as bright as the camera's own.
    let dim = PanoramaSurvey.split(seconds: 1.0 / 15, iso: 2000, limits: phone, focal: focal, frames: 4)
    #expect(dim.iso == 5184 && abs(dim.exposureSeconds - 2000.0 / 15 / 5184) < 1e-12 && dim.burst == 8, "\(dim)")
    #expect(abs(dim.blurPixels - 0.02 * focal * 2000 / 15 / 5184) < 1e-9)
    let dimNote = try #require(dim.note)
    #expect(!dimNote.contains("darker"), "\(dimNote)")
    // Dark, the camera at its highest ISO already: nothing to split.
    let dark = PanoramaSurvey.split(seconds: 1.0 / 15, iso: 5184, limits: phone, focal: focal, frames: 4)
    #expect(dark.exposureSeconds == 1.0 / 15 && dark.iso == 5184 && dark.burst == 4 && dark.note == nil)
    // A long lens there: four pixels of blur are 1/40 s, and the frames are darker than the camera's own, said.
    let long = PanoramaSurvey.split(seconds: 1.0 / 15, iso: 5184, limits: phone, focal: 8000, frames: 4)
    #expect(abs(long.exposureSeconds - 4 / (0.02 * 8000)) < 1e-12 && long.iso == 5184 && abs(long.blurPixels - 4) < 1e-9)
    let longNote = try #require(long.note)
    #expect(longNote.contains("1.4 stops darker than the camera's own exposure"), "\(longNote)")
    // Never longer than the camera's own, and never under the camera's shortest.
    let quick = Bracketing.Limits(iso: 50...5184, shortest: 1.0 / 30, longest: 1.0 / 15)
    let held = PanoramaSurvey.split(seconds: 1.0 / 15, iso: 640, limits: quick, focal: focal, frames: 4)
    #expect(abs(held.exposureSeconds - 1.0 / 30) < 1e-12 && abs(held.iso - 1280) < 1e-9 && held.burst == 8)
}

@Test func aFramesLevelsAreReadFromItsSensels() {
    // Half the frame at a tenth of the range, half at white.
    let (w, h) = (64, 48)
    var s = [UInt16](repeating: 256 + 384, count: w * h)
    for y in 0..<h { for x in (w / 2)..<w { s[y * w + x] = 4095 } }
    let l = s.withUnsafeBufferPointer { PanoramaSurvey.levels($0, width: w, height: h, black: 256, white: 4095, step: 1) }
    #expect(abs(l.clipped - 0.5) < 0.01 && l.highlight > 0.99 && abs(l.shadow - 0.1) < 0.005)
}

@Test func aPanoramasPackageNamesEveryFileAndAnOlderOneStillReads() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pano-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var p = Panorama(taken: "2026-12-22T10:00:00Z", lens: "main", exposureHeld: true)
    var held = Panorama.Held(from: "survey")
    (held.exposureSeconds, held.iso, held.lensPosition) = (1.0 / 250, 50, 0.7)
    p.held = held
    p.motion = Panorama.Motion()
    p.guide = Panorama.Guide(PanoramaGuide(across: 50 * deg, up: 65 * deg, start: .init(yaw: 0, pitch: 0), overlap: 0.35))
    var f = Panorama.Frame(file: Panorama.fileName(1, lens: "main"), width: 64, height: 48, time: 10, rotation: .camera(yaw: 0, pitch: 0))
    f.target = 0
    f.burst = (1...3).map { k in
        var b = Panorama.BurstFrame(file: Panorama.fileName(1, lens: "main", burst: k), time: 10 + Double(k) / 30)
        b.rotation = .camera(yaw: 0.001 * Double(k), pitch: 0)
        return b
    }
    f.merged = Panorama.Merged(frames: 3, reference: 1, effective: 2.9, noise: [0.5, 9])
    p.frames.append(f)
    try p.write(dir)
    let back = try Panorama.read(dir)
    #expect(back == p && back.version == 2)
    #expect(back.files == ["panorama.json", "motion.csv", "001-main.dng", "001-main-b01.dng", "001-main-b02.dng", "001-main-b03.dng"])
    // Once merged, what the merge decided is in the folder and goes with the package.
    #expect(back.files(in: dir) == back.files)
    try Data("{}".utf8).write(to: dir.appendingPathComponent(Panorama.decidedName))
    #expect(back.files(in: dir) == back.files + ["merge.json"])
    // What a merge needs: not the burst's kept frames, which the direction's own file was merged from.
    #expect(back.needed == ["panorama.json", "motion.csv", "001-main.dng"])
    #expect(back.frames(in: dir) == back.needed + ["merge.json"])
    // Merged here, the picture goes in place of the frames, the record last.
    #expect(Panorama.finished(in: dir) == nil)
    let picture = Shot.mergedName(in: dir)
    try Data("DNG".utf8).write(to: dir.appendingPathComponent(picture))
    #expect(Panorama.finished(in: dir) == [picture, "merge.json", "panorama.json"])
    // A version 1 file: none of what version 2 added.
    let old = #"{"version":1,"taken":"2026-12-13T12:00:00Z","lens":"main","exposureHeld":false,"notes":[],"frames":[{"file":"001-main.dng","width":64,"height":48,"time":1,"rotation":{"m":[1,0,0,0,1,0,0,0,1]},"yaw":0,"pitch":0}]}"#
    try Data(old.utf8).write(to: dir.appendingPathComponent(Panorama.fileName))
    let one = try Panorama.read(dir)
    #expect(one.version == 1 && one.frames.count == 1 && one.held == nil && one.frames[0].burst == nil)
}

@Test func aDirectionsFramesAreMergedWrittenAndGivenTheMotionsRotations() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("direction-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let looking = Rotation.camera(yaw: 0.4, pitch: 0.1)
    // The phone's motion: turning slowly about the camera's y over the burst, a sample every hundredth of a second.
    var track = MotionTrack()
    for i in 0...60 {
        let t = 100 + Double(i) / 100
        track.add(MotionTrack.Sample(time: t, rotation: Rotation.turn((0, 0.02 * (t - 100), 0)) * looking, speed: 0.02))
    }
    let frames = (0..<4).map { i -> ShotWriter.Frame in
        let time = 100.1 + Double(i) / 30
        // The same picture each time (a fifth of a pixel's turn between frames is nothing the merge should see as
        // movement, but frames without noise leave it no noise to tell that by).
        var f = TestWorld.frame(name: "main", rotation: looking, camera: k, width: 320, height: 240, time: time)
        f.camera.exposureSeconds = 1.0 / 100
        f.camera.lensPosition = 0.7
        return f
    }
    let one = try PanoramaCapture.write([frames[0]], index: 1, lens: "main", orientation: 6, looking: looking, track: track,
                                        target: 3, fieldOfView: 60, folder: dir, date: Date())
    #expect(one.merged == nil && one.burst == nil && one.target == 3)
    #expect(one.lensPosition == 0.7)
    // The frame as it came, small, for the screen: brightened to a middle grey, and the next by as much; one given half
    // the light, by twice as much, so that the two are as bright.
    let glance = PanoramaCapture.glance(frames[0], edge: 80)
    #expect(glance.width == 80 && glance.height == 60 && glance.rgb.count == 80 * 60 * 3)
    let light = try #require(frames[0].light)
    #expect(glance.level / light >= 1 && glance.level / light <= 64)
    #expect(PanoramaCapture.glance(frames[1], level: glance.level, edge: 80) == PanoramaCapture.glance(frames[1], edge: 80))
    func brightness(_ g: PanoramaCapture.Glance) -> Double { g.rgb.reduce(0.0) { $0 + Double($1) } / Double(g.rgb.count) }
    #expect(brightness(PanoramaCapture.glance(frames[0], level: 2 * glance.level, edge: 80)) > 1.1 * brightness(glance))
    var less = TestWorld.frame(name: "main", rotation: looking, camera: k, width: 320, height: 240, exposure: 0.8 / 2)
    less.camera.exposureSeconds = 1.0 / 200
    #expect(abs(brightness(PanoramaCapture.glance(less, level: glance.level, edge: 80)) / brightness(glance) - 1) < 0.02)
    // As much light by its shutter and its ISO, half of it left to a gain: as bright too.
    less.camera.exposureSeconds = 1.0 / 100
    less.gain = 2 * frames[0].gain
    #expect(abs(brightness(PanoramaCapture.glance(less, level: glance.level, edge: 80)) / brightness(glance) - 1) < 0.02)
    let single = try MosaicDNG.read(dir.appendingPathComponent(one.file))
    #expect(single.white == 4095)

    let four = try PanoramaCapture.write(frames, index: 2, lens: "main", orientation: 6, looking: looking, track: track,
                                         fieldOfView: 60, keep: true, folder: dir, date: Date())
    #expect(four.file == "002-main.dng")
    #expect(four.merged?.frames == 4)
    #expect((four.merged?.effective ?? 0) > 2.5, "\(four.merged?.effective ?? 0) frames' light")
    #expect(four.burst?.count == 4)
    #expect(four.burst?.compactMap(\.file) == (1...4).map { Panorama.fileName(2, lens: "main", burst: $0) })
    // The merge holds sixteen times the sensor's levels; the frames kept are the sensor's own.
    #expect(try MosaicDNG.read(dir.appendingPathComponent(four.file)).white == 4095 * 16)
    #expect(try MosaicDNG.read(dir.appendingPathComponent("002-main-b03.dng")).white == 4095)
    // Each frame's rotation is the motion's at the middle of its exposure; the direction's, its reference frame's.
    let reference = four.merged!.reference
    for (i, b) in four.burst!.enumerated() {
        let middle = track.rotation(at: frames[i].camera.time + 0.005)!
        #expect((b.rotation! * middle.transposed).angle < 1e-9)
        #expect(abs((b.angularSpeed ?? 0) - 0.02) < 1e-9)
        if i == reference { #expect((four.rotation * middle.transposed).angle < 1e-9) }
    }
    // The blur the gyroscope measured: 0.02 rad/s over a hundredth of a second through the lens.
    #expect(abs((four.blurPixels ?? 0) - 0.02 * 0.01 * k.focal) < 1e-6)
    // Without the motion, the frame is where the shutter found the camera.
    let blind = try PanoramaCapture.write([frames[0]], index: 3, lens: "main", orientation: 6, looking: looking, track: nil,
                                          fieldOfView: 60, folder: dir, date: Date())
    #expect(blind.rotation == looking && blind.blurPixels == nil)

    // A frame of the survey: its exposure, where it looked and how bright the scene read.
    let s = try #require(PanoramaCapture.sample(frames[0], looking: looking))
    #expect(abs(s.yaw - 0.4) < 1e-9 && abs(s.pitch - 0.1) < 1e-9 && s.exposureSeconds == 0.01 && s.lensPosition == 0.7)
    #expect(s.highlight > 0.3 && s.highlight < 0.9 && s.clipped == 0, "highlight \(s.highlight), clipped \(s.clipped)")
}

// MARK: The contract (docs/PEER.md, "The rule"): what a server reads of a panorama's package

private let contract = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("contract/phone", isDirectory: true)

/// A panorama's record with everything version 2 writes, its numbers written out (none worked out by a sine, which
/// may differ in its last digit from one machine to the next): two directions, the first a burst kept and merged.
private func everyField() -> Panorama {
    // The phone upright, its camera looking along the world's x (the sensor's rows run down); then turned a quarter
    // to the left, looking along y.
    let ahead = Rotation([0, 0, -1, 0, 1, 0, 1, 0, 0]), left = Rotation([0, 0, -1, -1, 0, 0, 0, 1, 0])
    var p = Panorama(taken: "2026-12-22T10:00:00Z", lens: "main", exposureHeld: true)
    p.device = "iPhone18,1"
    p.notes = ["the frames' rotations from the phone's motion (Core Motion) at the middle of each exposure, refined by the merge"]
    var held = Panorama.Held(from: "survey")
    (held.exposureSeconds, held.iso, held.lensPosition, held.whiteBalanceGains) = (0.004, 50, 0.7, [2.25, 1, 1.5])
    p.held = held
    var motion = Panorama.Motion()
    (motion.samples, motion.rate) = (1200, 100)
    p.motion = motion
    p.survey = PanoramaSurvey.Plan(exposureSeconds: 0.004, iso: 50, lensPosition: 0.7, burst: 3, overlap: 0.35,
                                   extent: PanoramaGuide.Extent(yaw: 0.5, halfAcross: 1.25, low: -0.5, high: 0.75),
                                   sceneStops: 9.5, blurPixels: 0.25, parallaxPixels: 12, notes: ["near and far things: one focus cannot hold both sharp"])
    var guide = Panorama.Guide(PanoramaGuide(across: 0.875, up: 1.125, start: .init(yaw: 0, pitch: 0), overlap: 0.35))
    (guide.across, guide.up) = (50.125, 64.5)
    (guide.yaw, guide.halfAcross, guide.low, guide.high) = (28.5, 71.5, -28.5, 43)
    guide.targets = [[0, 0], [32.5, 0], [65, 0], [0, 42], [45, 42]]
    p.guide = guide
    var one = Panorama.Frame(file: Panorama.fileName(1, lens: "main"), width: 4224, height: 3024, time: 1000.5, rotation: ahead)
    (one.exposureSeconds, one.iso, one.focalLength35, one.fieldOfView, one.lensPosition) = (0.004, 50, 24, 69.5, 0.7)
    one.intrinsics = [3050, 0, 2112, 0, 3050, 1512, 0, 0, 1]
    (one.angularSpeed, one.blurPixels, one.target) = (0.0125, 0.15, 0)
    one.burst = (1...3).map { k in
        var b = Panorama.BurstFrame(file: Panorama.fileName(1, lens: "main", burst: k), time: 1000.25 + Double(k) * 0.125)
        (b.exposureSeconds, b.iso, b.rotation, b.angularSpeed) = (0.004, 50, ahead, 0.0125)
        return b
    }
    one.merged = Panorama.Merged(frames: 3, reference: 1, effective: 2.75, noise: [0.5, 9])
    var two = Panorama.Frame(file: Panorama.fileName(2, lens: "main"), width: 4224, height: 3024, time: 1004.5, rotation: left)
    (two.exposureSeconds, two.iso, two.yaw, two.target) = (0.004, 50, 90, 2)
    p.frames = [one, two]
    return p
}

/// The motion's file as Capture's MotionLog writes it: comments, the columns, a row a sample (here the phone upright
/// and still, its screen facing the world's −x: the back camera looks along x).
private func motionFile() -> String {
    let phone = Rotation([0, -1, 0, 0, 0, 1, -1, 0, 0])
    return (["# Core Motion's device motion (reference frame xArbitraryZVertical); t: seconds on the host clock, the frames' clock",
             MotionTrack.columns.joined(separator: ",")]
        + (0..<5).map { MotionTrack.row(time: 1000 + Double($0) * 0.25, worldToPhone: phone) }).joined(separator: "\n") + "\n"
}

@Test func thePanoramasPackageIsTheOneInTheContract() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pano-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try everyField().write(dir)
    let now = [("panorama.json", try String(contentsOf: dir.appendingPathComponent(Panorama.fileName), encoding: .utf8) + "\n"),
               ("panorama-motion.csv", motionFile())]
    for (name, text) in now {
        let url = contract.appendingPathComponent(name)
        if ProcessInfo.processInfo.environment["TONALITE_CONTRACT_WRITE"] == "1" {
            try text.write(to: url, atomically: true, encoding: .utf8)
            continue
        }
        let kept = try String(contentsOf: url, encoding: .utf8)
        #expect(kept == text, """
            what a panorama's package holds changed: if meant, run this test with TONALITE_CONTRACT_WRITE=1, commit \
            contract/phone/\(name) and add a line to docs/PEER.md
            """)
    }
    // And it reads back: the record as written, the motion saying where the camera looked.
    #expect(try JSONDecoder().decode(Panorama.self, from: Data(now[0].1.utf8)) == everyField())
    let track = MotionTrack.parse(now[1].1)
    #expect(track.samples.count == 5)
    let looked = try #require(track.rotation(at: 1000.5))
    #expect((looked * everyField().frames[0].rotation.transposed).angle < 1e-9)
}
