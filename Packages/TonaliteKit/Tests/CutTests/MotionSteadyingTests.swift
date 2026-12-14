// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The steadying by the phone's motion (Cut's MotionSteadying.swift), on takes made up here: a pan with a shake on it.

import Foundation
import Testing
@testable import Cut

@Suite struct MotionSteadyingTests {
    /// A take's files: the phone panning about its x axis (the picture's up, so the picture pans sideways) at
    /// `pan` degrees a second, a shake of `shake` degrees at 7 Hz about its y axis (the picture tilting up and down)
    /// on top, for four seconds; frames at 30 a second, the host clock 1000 s ahead of the movie's.
    static func take(pan: Double = 5, shake: Double = 0.3, still: Bool = false) -> (motion: String, frames: String) {
        var motion = "# from Capture's Motion.swift\nt,qw,qx,qy,qz,roll,pitch,yaw\n"
        for k in 0...400 {
            let t = Double(k) / 100
            let a = still ? 0 : pan * t * .pi / 180, b = still ? 0 : shake * sin(2 * .pi * 7 * t) * .pi / 180
            // About x by a, then about y by b.
            let qa = Quaternion(w: cos(a / 2), x: sin(a / 2), y: 0, z: 0), qb = Quaternion(w: cos(b / 2), x: 0, y: sin(b / 2), z: 0)
            let q = Quaternion(matrix: M3.mul(qa.matrix, qb.matrix))
            motion += "\(1000 + t),\(q.w),\(q.x),\(q.y),\(q.z),0,0,0\n"
        }
        var frames = "n,t,movie,status,exposure_ms,agc,lux,lens,fx,fy,cx,cy,apple\n"
        for n in 0..<120 {
            let m = Double(n) / 30
            frames += "\(n),\(1000 + m),\(m),ok,8,1,100,wide,3000,3000,2112,1512,1\n"
        }
        return (motion, frames)
    }

    /// Where the steadied picture's middle looks at each frame (a direction in the world), through the frame's
    /// homography and where the camera looked.
    static func middles(_ s: Steadying, _ take: TakeMotion, width: Int, height: Int) -> [(Double, Double, Double)] {
        let scale = Double(width) / Double(take.sensor.0)
        let f = take.focal * scale
        let c = (take.centre.0 * scale - (Double(take.sensor.0) * scale - Double(width)) / 2,
                 take.centre.1 * scale - (Double(take.sensor.1) * scale - Double(height)) / 2)
        return s.times.map { t in
            let h = s.homography(at: t)!.map(Double.init)
            let p = M3.apply(h, (Double(width) / 2, Double(height) / 2, 1))
            let d = ((p.0 / p.2 - c.0) / f, (p.1 / p.2 - c.1) / f, 1.0)
            let w = M3.apply(take.camera(atMovie: t), d)
            let n = (w.0 * w.0 + w.1 * w.1 + w.2 * w.2).squareRoot()
            return (w.0 / n, w.1 / n, w.2 / n)
        }
    }

    /// How much a path of directions shakes: the mean size of its second differences.
    static func shaking(_ v: [(Double, Double, Double)]) -> Double {
        var sum = 0.0
        for i in 1..<(v.count - 1) {
            let a = v[i - 1], b = v[i], c = v[i + 1]
            let d = (a.0 - 2 * b.0 + c.0, a.1 - 2 * b.1 + c.1, a.2 - 2 * b.2 + c.2)
            sum += (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()
        }
        return sum / Double(v.count - 2)
    }

    @Test func aTakesFilesAreRead() throws {
        let files = Self.take()
        let take = try TakeMotion(motion: files.motion, frames: files.frames, sensor: (4224, 3024))
        #expect(take.times.count == 401)
        #expect(take.movieTimes.count == 120)
        #expect(take.focal == 3000)
        #expect(take.centre == (2112, 1512))
        #expect(abs(take.host(1.5) - 1001.5) < 1e-9)
        #expect(throws: TakeMotion.Failure.self) { try TakeMotion(motion: "t,qw\n1,1\n", frames: files.frames, sensor: (4224, 3024)) }
    }

    @Test func aStillPhoneLeavesThePictureAsItIs() throws {
        let files = Self.take(still: true)
        let take = try TakeMotion(motion: files.motion, frames: files.frames, sensor: (4224, 3024))
        let s = Steadying.from(motion: take, movieTimes: take.movieTimes, width: 1920, height: 1080)
        #expect(s.zoom == 1)
        #expect(s.byMotion)
        #expect(s.size == [1920, 1080])
        // The film is the sensor's picture scaled by 1920/4224, its middle where the sensor's is.
        let h = s.homography(at: 2)!
        let identity: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        for (a, b) in zip(h, identity) { #expect(abs(a / h[8] - b) < 1e-3) }
    }

    @Test func aPanKeepsGoingAndItsShakeIsTakenOut() throws {
        let files = Self.take()
        let take = try TakeMotion(motion: files.motion, frames: files.frames, sensor: (4224, 3024))
        let s = Steadying.from(motion: take, movieTimes: take.movieTimes, width: 1920, height: 1080)
        #expect(s.zoom > 1 && s.zoom <= 1 + 2 * Steadying.margin)
        let steadied = Self.middles(s, take, width: 1920, height: 1080)
        // Unsteadied (a smoothing too short to do anything), the middle shakes; steadied, a tenth as much or less.
        let shaken = Self.middles(Steadying.from(motion: take, movieTimes: take.movieTimes, width: 1920, height: 1080, seconds: 0.01),
                                  take, width: 1920, height: 1080)
        #expect(Self.shaking(steadied) < Self.shaking(shaken) / 10)
        // And the pan is still there: the steadied middle turns as far, over the take, as the camera did, within a
        // degree.
        func angle(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
            acos(min(1, a.0 * b.0 + a.1 * b.1 + a.2 * b.2)) * 180 / .pi
        }
        #expect(abs(angle(steadied[20], steadied[100]) - 5 * 80 / 30) < 1)
    }

    @Test func aSteadyingByMotionIsKeptAndReadBack() throws {
        let files = Self.take()
        let take = try TakeMotion(motion: files.motion, frames: files.frames, sensor: (4224, 3024))
        var edit = ClipEdit()
        edit.steady = Steadying.from(motion: take, movieTimes: take.movieTimes, width: 1920, height: 1080)
        let back = try JSONDecoder().decode(ClipEdit.self, from: JSONEncoder().encode(edit))
        #expect(back == edit)
        #expect(back.steady?.homographies?.count == 120 * 9)
        // A steadying by shifts, as kept before, reads as one.
        let old = #"{"steady":{"times":[0,1],"dx":[0,0.01],"dy":[0,0],"zoom":1.02}}"#
        let read = try JSONDecoder().decode(ClipEdit.self, from: Data(old.utf8))
        #expect(read.steady?.byMotion == false)
        #expect(read.steady?.homography(at: 0.5) == nil)
    }
}
