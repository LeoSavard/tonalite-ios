// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A take framed on its people (Cut's Framing.swift), on takes made up here.

import Foundation
import Testing
@testable import Cut

@Suite struct FramingTests {
    /// Frames at 30 a second for `seconds`, the host clock 1000 s ahead of the movie's.
    static func frames(seconds: Double = 6) -> String {
        var s = "n,t,movie,status\n"
        for n in 0..<Int(seconds * 30) { s += "\(n),\(1000 + Double(n) / 30),\(Double(n) / 30),ok\n" }
        return s
    }

    /// The detector's file: `who` says what is found at each time into the movie (none: nobody), fifteen times a second.
    static func people(seconds: Double = 6, _ who: (Double) -> [(String, Double, Double, Double, Double)]) -> String {
        var s = "# Tonalité, people\nt,kind,id,x,y,w,h,roll,yaw\n"
        for n in 0..<Int(seconds * 15) {
            let t = Double(n) / 15
            let found = who(t)
            if found.isEmpty { s += "\(1000 + t),,,,,,,,\n" }
            for (kind, x, y, w, h) in found { s += "\(1000 + t),\(kind),1,\(x),\(y),\(w),\(h),,\n" }
        }
        return s
    }

    @Test func theFileIsReadOnTheMoviesClock() throws {
        let p = try TakePeople(people: Self.people { $0 < 3 ? [("body", 0.1, 0.2, 0.2, 0.4)] : [] }, frames: Self.frames())
        #expect(p.times.count == 90)
        #expect(abs(p.times[15] - 1) < 1e-6)
        #expect(p.timesWithSomeone == 45)
        #expect(p.found[0] == [TakePeople.Box(kind: "body", x: 0.1, y: 0.2, w: 0.2, h: 0.4)])
        #expect(p.found[80].isEmpty)
    }

    @Test func aTakeWithNobodyHasNoFraming() throws {
        let p = try TakePeople(people: Self.people { _ in [] }, frames: Self.frames())
        #expect(Framing.from(people: p, length: 6, film: (4224, 3024), sensor: (4224, 3024)) == nil)
    }

    @Test func someoneStillIsFramedAtTheClosenessAsked() throws {
        // A body 0.2 wide and 0.33 high, centred at (0.3, 0.5).
        let p = try TakePeople(people: Self.people { _ in [("body", 0.2, 0.335, 0.2, 0.33)] }, frames: Self.frames())
        let f = try #require(Framing.from(people: p, length: 6, film: (4224, 3024), sensor: (4224, 3024), closeness: 0.55))
        let w = f.window(at: 3)
        #expect(abs(w.size - 0.6) < 0.01)
        #expect(abs(w.cx - 0.3) < 0.01)
        #expect(abs(w.cy - 0.5) < 0.01)
        #expect(abs(f.mostEnlarged - 1 / 0.6) < 0.05)
        // Closer asked: a smaller window.
        let closer = try #require(Framing.from(people: p, length: 6, film: (4224, 3024), sensor: (4224, 3024), closeness: 0.8))
        #expect(closer.window(at: 3).size < w.size)
    }

    @Test func theWindowStaysOnThePictureAndIsNeverSmallerThanTheLeast() throws {
        // A small face in the corner.
        let p = try TakePeople(people: Self.people { _ in [("face", 0.01, 0.01, 0.03, 0.04)] }, frames: Self.frames())
        let f = try #require(Framing.from(people: p, length: 6, film: (4224, 3024), sensor: (4224, 3024)))
        for i in f.times.indices {
            let (c, d, s) = (Double(f.cx[i]), Double(f.cy[i]), Double(f.size[i]))
            #expect(s >= Framing.least - 1e-6 && s <= 1 + 1e-6)
            #expect(c - s / 2 >= -1e-6 && c + s / 2 <= 1 + 1e-6)
            #expect(d - s / 2 >= -1e-6 && d + s / 2 <= 1 + 1e-6)
        }
        #expect(abs(f.window(at: 3).size - Framing.least) < 1e-3)
    }

    @Test func someoneWalkingIsFollowedWithoutAJump() throws {
        // Across the frame in six seconds, with the detector's jitter on top.
        let p = try TakePeople(people: Self.people { t in [("body", 0.1 + 0.1 * t + 0.01 * sin(40 * t), 0.3, 0.15, 0.4)] },
                               frames: Self.frames())
        let f = try #require(Framing.from(people: p, length: 6, film: (4224, 3024), sensor: (4224, 3024)))
        #expect(f.window(at: 4.5).cx - f.window(at: 1.5).cx > 0.2)
        // From sample to sample the centre moves by about its walk (0.1 a second), the jitter gone.
        let steps = zip(f.cx.dropFirst(), f.cx).map { abs(Double($0 - $1)) }
        #expect((steps.max() ?? 1) < 0.1 / Framing.rate * 1.5)
    }

    @Test func whenThePeopleLeaveTheWindowHoldsThenOpens() throws {
        let p = try TakePeople(people: Self.people(seconds: 10) { $0 < 3 ? [("body", 0.6, 0.3, 0.2, 0.4)] : [] },
                               frames: Self.frames(seconds: 10))
        let f = try #require(Framing.from(people: p, length: 10, film: (4224, 3024), sensor: (4224, 3024)))
        #expect(f.window(at: 1.5).size < 0.8)
        #expect(f.window(at: 9.5).size > 0.99)
        #expect(abs(f.window(at: 9.5).cx - 0.5) < 0.01)
        // Opening is a glide.
        let steps = zip(f.size.dropFirst(), f.size).map { abs(Double($0 - $1)) }
        #expect((steps.max() ?? 1) < 0.03)
    }

    @Test func aFilmCroppedFromTheSensorMovesTheBoxes() throws {
        // The film is the sensor's middle half across: a body centred at 0.4 of the sensor is at 0.3 of the film.
        let p = try TakePeople(people: Self.people { _ in [("body", 0.35, 0.3, 0.1, 0.4)] }, frames: Self.frames())
        let f = try #require(Framing.from(people: p, length: 6, film: (3168, 3024), sensor: (4224, 3024)))
        #expect(abs(f.window(at: 3).cx - (0.5 - 0.1 * 4224 / 3168)) < 0.01)
    }

    @Test func itIsKeptInTheClipsEdit() throws {
        var e = ClipEdit()
        e.framing = Framing(times: [0, 1], cx: [0.5, 0.4], cy: [0.5, 0.5], size: [1, 0.5])
        let back = try JSONDecoder().decode(ClipEdit.self, from: JSONEncoder().encode(e))
        #expect(back == e)
        #expect(!e.isEmpty)
        #expect(abs(e.framing!.window(at: 0.5).size - 0.75) < 1e-6)
    }
}
