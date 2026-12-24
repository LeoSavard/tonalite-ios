// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Looking around a panorama, and the pane it is cropped with there (Pane.swift).

import ColorScience
@testable import Develop
import Foundation
import Testing

@Suite("A pane before a panorama")
struct PaneTests {
    static let deg = Double.pi / 180
    /// A turn all the way round, a wide cylinder and a wide flat one.
    static let sphere = Surround(projection: .sphere, left: -.pi, top: -70 * deg, right: .pi, bottom: 60 * deg)
    static let cylinder = Surround(projection: .cylinder, left: -110 * deg, top: -0.9, right: 95 * deg, bottom: 0.7)
    static let flat = Surround(projection: .flat, left: -1.8, top: -0.8, right: 1.6, bottom: 0.7)
    static let all = [sphere, cylinder, flat]

    static func pane(_ around: Surround = sphere, yaw: Double = 20, across: Double = 70, top: Double = 20, bottom: Double = -15) -> Pane {
        Pane(around: around, yaw: yaw, across: across, top: top, bottom: bottom)
    }

    static func near(_ a: SIMD2<Double>?, _ b: SIMD2<Double>, _ e: Double = 1e-9) -> Bool {
        guard let a else { return false }
        return abs(a.x - b.x) < e && abs(a.y - b.y) < e
    }

    static func angle(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        func unit(_ v: SIMD3<Double>) -> SIMD3<Double> { v / (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot() }
        let (u, v) = (unit(a), unit(b)), d = u - v
        return 2 * asin(min(1, (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot() / 2)) / deg
    }

    /// How far the middle of three or more points is from the line through the first and the last, for its length.
    static func bend(_ p: [SIMD2<Double>]) -> Double {
        let (a, b) = (p.first!, p.last!), d = b - a
        let long = (d.x * d.x + d.y * d.y).squareRoot()
        return p.map { abs(d.x * ($0.y - a.y) - d.y * ($0.x - a.x)) / long / long }.max()!
    }

    @Test("A direction and its place in the picture are each other's, for each projection, and a merge's plan gives its edges")
    func surround() throws {
        for s in Self.all {
            for u in stride(from: 0.02, through: 0.98, by: 0.16) { for v in [0.0, 0.3, 1.0] {
                #expect(Self.near(s.point(s.direction(SIMD2(u, v))), SIMD2(u, v)), "\(s.projection) \(u) \(v)")
            } }
        }
        #expect(Self.sphere.isRound && !Self.cylinder.isRound && !Self.flat.isRound)
        #expect(Self.flat.point(SIMD3(0, 0, -1)) == nil && Self.cylinder.point(SIMD3(0, 1, 0)) == nil)
        let p = try #require(Surround(projection: .cylinder, focal: 1000, origin: SIMD2(2000, 500), width: 3500, height: 1200))
        #expect(p.left == -2 && p.right == 1.5 && p.top == -0.5 && p.bottom == 0.7)
        #expect(Surround(projection: .flat, focal: 0, origin: .zero, width: 10, height: 10) == nil)
    }

    @Test("The pane's map goes both ways, flat, curved, upright and leaning")
    func bothWays() {
        for around in Self.all {
            for pane in [Self.pane(around), Self.pane(around, across: 150), Self.pane(around, across: 60, top: 80, bottom: 30),
                         Self.pane(around, yaw: 170, across: 40, top: -20, bottom: -70)] {
                let m = pane.map
                for x in [-0.2, 0, 0.31, 0.5, 1, 1.1] { for y in [0, 0.44, 1.0] {
                    let d = m.direction(SIMD2(x, y))
                    #expect(Self.near(m.point(d), SIMD2(x, y), 1e-8), "\(pane) \(x) \(y)")
                } }
            }
        }
        // Straight ahead of its middle is where it says; its edges are as far as it says.
        let p = Self.pane(), m = p.map
        #expect(Self.angle(m.direction(SIMD2(0, 0.5)), m.direction(SIMD2(1, 0.5))) - 70 < 0.5)
        let top = m.direction(SIMD2(0.5, 0)), bottom = m.direction(SIMD2(0.5, 1))
        #expect(abs(atan2(-top.y, (top.x * top.x + top.z * top.z).squareRoot()) / Self.deg - 20) < 1e-9)
        #expect(abs(atan2(-bottom.y, (bottom.x * bottom.x + bottom.z * bottom.z).squareRoot()) / Self.deg + 15) < 1e-9)
        #expect(abs(atan2(top.x, top.z) / Self.deg - 20) < 1e-9)
    }

    @Test("Through a flat pane a straight line of the scene is straight; curved, uprights and lines to the middle still are")
    func straight() throws {
        // A level line on a wall ahead and to the left, and an upright.
        let level = (0...20).map { SIMD3(-2 + 4 * Double($0) / 20, -0.7, 2) }
        let upright = (0...20).map { SIMD3(1.5, -1 + 2 * Double($0) / 20, 1) }
        let deep = (0...20).map { SIMD3(1, 0.6, 0.7 + 4 * Double($0) / 20) }
        let flat = Pane(around: Self.sphere, yaw: 0, across: 105, top: 35, bottom: -35)
        #expect(flat.curve == 0 && flat.lean == 0)
        for line in [level, upright, deep] {
            #expect(Self.bend(try line.map { try #require(flat.map.point($0)) }) < 1e-9)
            // The panorama itself bends them.
            if line != upright { #expect(Self.bend(try line.map { try #require(Self.sphere.point($0)) }) > 0.02) }
        }
        let round = Surround(projection: .cylinder, left: -.pi, top: -1, right: .pi, bottom: 1)
        let wide = Pane(around: round, yaw: 0, across: 190, top: 30, bottom: -30)
        #expect(wide.curve == 1)
        #expect(Self.bend(try upright.map { try #require(wide.map.point($0)) }) < 1e-9)
        #expect(Self.bend(try deep.map { try #require(wide.map.point($0)) }) < 1e-9)
        #expect(Self.bend(try level.map { try #require(wide.map.point($0)) }) > 0.01)
    }

    @Test("Before a cylinder it curves from side to side; before a sphere up and down as well, as much, and small things keep their shape")
    func bothAxes() throws {
        let round = Surround(projection: .cylinder, left: -.pi, top: -1, right: .pi, bottom: 1)
        let level = (0...20).map { SIMD3(-2 + 4 * Double($0) / 20, -0.8, 1) }
        let upright = level.map { SIMD3($0.y, $0.x, $0.z) }
        let (c, s) = (Pane(around: round, yaw: 0, across: 80, top: 40, bottom: -40, arc: 100), Pane(around: Self.sphere, yaw: 0, across: 80, top: 40, bottom: -40, arc: 100))
        func bend(_ p: Pane, _ line: [SIMD3<Double>]) throws -> Double { Self.bend(try line.map { try #require(p.map.point($0)) }) }
        #expect(!c.curvesBothWays && s.curvesBothWays)
        #expect(try bend(c, upright) < 1e-9 && bend(c, level) > 0.03)
        #expect(try bend(s, upright) > 0.03 && abs(bend(s, level) - bend(s, upright)) < 1e-9)
        #expect(abs(s.aspect - 1) < 1e-9)
        // All of its curve: a small square looks square wherever it is.
        let m = s.map
        for (x, y) in [(0.1, 0.1), (0.5, 0.9), (0.9, 0.4)] {
            let e = 1e-4, at = m.direction(SIMD2(x, y))
            #expect(abs(Self.angle(at, m.direction(SIMD2(x + e, y))) / Self.angle(at, m.direction(SIMD2(x, y + e))) - 1) < 1e-3)
        }
        // Without a curve the two are one flat pane.
        let (a, b) = (c.flattened().map, s.flattened().map)
        for p in [SIMD2(0.1, 0.2), SIMD2(0.8, 0.9)] { #expect(Self.angle(a.direction(p), b.direction(p)) < 1e-6) }
        // Its height asks for a curve as its width does, and then it goes higher than a flat one, and leans less.
        let dome = Surround(projection: .sphere, left: -.pi, top: -.pi / 2, right: .pi, bottom: .pi / 2)
        let high = Pane(around: dome, yaw: 0, across: 60, top: 85, bottom: -85)
        #expect(high.curve > 0.5 && high.isSound && high.lean == 0 && high.fits())
        #expect(high.flattened().curve == 0 && abs(high.flattened().top - high.flattened().bottom - 140) < 1e-6 && high.leastArc > 0)
        #expect(!Pane(around: round, yaw: 0, across: 60, top: 85, bottom: -85).isSound)
    }

    @Test("Its curve and its lean come by themselves, smoothly, and it widens as it covers more")
    func byItself() {
        var last = 0.0
        for a in stride(from: 5.0, through: 200, by: 1) {
            let p = Self.pane(across: a, top: 10, bottom: -10)
            #expect(p.isSound, "\(a)")
            #expect(p.map.size.x > last)
            last = p.map.size.x
        }
        #expect(Self.pane(across: 109).curve == 0 && Self.pane(across: 191).curve == 1)
        #expect(!Self.pane(across: 215).isSound)
        var set = Self.pane(across: 150)
        set.arc = 0
        #expect(!set.isSound)
        #expect(Self.pane(top: 50, bottom: -50).lean == 0 && Self.pane(top: 60, bottom: 10).lean == 10)
        #expect(Self.pane(top: -20, bottom: -75).lean == -25 && Self.pane(top: 60, bottom: -60).lean == 0)
        #expect(abs(Self.pane(top: 55.001, bottom: -45).lean - 5) < 0.01)
    }

    @Test("Its curve set by hand is never less than what it covers needs, and covers less where the picture ends")
    func curved() {
        let wide = Self.pane(across: 160)
        #expect(abs(wide.leastArc - 100 * 10 / 35) < 1e-9 && Self.pane().leastArc == 0)
        #expect(wide.curved(0).arc == wide.leastArc && wide.curved(0).fits() && wide.curved(80).arc == 80)
        #expect(Self.pane().curved(60).curve == 0.6 && Self.pane().curved(60).across == 70 && Self.pane().curved(60).curved(nil) == Self.pane())
        let held = Self.pane().shaped(1.5).curved(100, ratio: 1.5)
        #expect(held.curve == 1 && abs(held.aspect - 1.5) < 1e-6)
        // Flat and curved are each a choice at any width: a flat one stays flat, and is as wide as a flat one can be.
        let flat = wide.flattened()
        #expect(flat.arc == 0 && flat.curve == 0 && flat.across == 140 && flat.fits())
        #expect(Self.pane().flattened().across == 70 && Self.pane().curved(100).curve == 1)
        #expect(flat.dragged(.e, to: flat.map.direction(SIMD2(1.3, 0.5)))?.curve == 0)
    }

    @Test("Its picture has the panorama's pixels to a degree at its middle, and never more than there are or a texture holds")
    func pixels() {
        let around = Self.sphere, size = SIMD2(6283, Int((around.height * 1000).rounded()))
        let small = Self.pane(across: 60, top: 15, bottom: -15)
        let p = small.pixels(size)
        #expect(abs(Double(p.x) - 2 * tan(30 * Self.deg) * 1000) < 2 && abs(Double(p.y) - 2 * tan(15 * Self.deg) * 1000) < 2)
        let most = Pane(around: around, yaw: 0, across: 200, top: 60, bottom: -60).pixels(size)
        #expect(most.x * most.y <= size.x * size.y + most.x + most.y)
        let long = Pane(around: around, yaw: 0, across: 200, top: 3, bottom: -3).pixels(SIMD2(40000, 14000))
        #expect(long.x == Pane.longestSide)
    }

    @Test("It fits where all it shows is in the picture: not past an edge, nor over a pole a ring leaves out; all the way round it goes anywhere")
    func fits() {
        #expect(Self.pane().fits() && Self.pane(yaw: 179).fits() && Self.pane(yaw: -178).fits())
        #expect(!Self.pane(top: 75, bottom: 0).fits())
        // Straight up: its outline is in a ring that reaches up to 45° or so, its middle is not.
        let ring = Surround(projection: .sphere, left: -.pi, top: -70 * Self.deg, right: .pi, bottom: 0)
        let up = Pane(around: ring, yaw: 0, across: 70, top: 125, bottom: 55, tilt: 90)
        #expect(up.isSound && !up.fits())
        let c = Self.cylinder
        #expect(Self.pane(c, yaw: 0).fits() && !Self.pane(c, yaw: 90).fits() && !Self.pane(c, yaw: 180).fits())
        #expect(Self.pane(Self.flat, yaw: 0).fits() && !Self.pane(Self.flat, yaw: 0, across: 130).fits())
        #expect(!Self.pane(yaw: 0).fits(within: Crop(left: 0.5, top: 0, right: 1, bottom: 1)))
    }

    @Test("Dragged by an edge or a corner, the other side stays; the finger's side goes to the finger")
    func dragged() throws {
        let p = Self.pane(top: 25, bottom: -20), m = p.map
        for (grip, place) in [(Pane.Grip.e, SIMD2(1.2, 0.5)), (.w, SIMD2(0.2, 0.5)), (.n, SIMD2(0.5, 0.2)), (.s, SIMD2(0.5, 1.1)),
                              (.ne, SIMD2(1.1, -0.1)), (.sw, SIMD2(0.1, 0.8))] {
            let to = m.direction(place)
            let q = try #require(p.dragged(grip, to: to)), n = q.map
            #expect(q.isSound)
            // The corner across, and the finger's.
            let g = Pane.place(of: grip), across = SIMD2(1 - g.x, 1 - g.y)
            func side(_ d: SIMD3<Double>) -> Double { atan2(d.x, d.z) / Self.deg }
            for (now, was) in [(n.direction(across), m.direction(across)), (n.direction(g), to)] {
                // To the side exactly; up and down a little of what a pane turned another way has at its sides.
                #expect(abs(side(now) - side(was)) < 1e-6 && Self.angle(now, was) < 1, "\(grip)")
            }
        }
        // On a bowl too, curved, high up and leaning.
        for p in [Self.pane(across: 150, top: 40, bottom: -30), Self.pane(across: 90, top: 60, bottom: -20).curved(100), Self.pane(across: 60, top: 65, bottom: 10)] {
            let m = p.map
            for (grip, place) in [(Pane.Grip.e, SIMD2(1.05, 0.5)), (.w, SIMD2(0.2, 0.5)), (.n, SIMD2(0.5, 0.2)), (.s, SIMD2(0.5, 1.05)), (.ne, SIMD2(0.9, 0.1)), (.sw, SIMD2(0.1, 0.8))] {
                let to = m.direction(place), q = try #require(p.dragged(grip, to: to)), n = q.map
                let at = try #require(n.point(to)), g = Pane.place(of: grip)
                let name = grip.rawValue
                if name.contains("e") || name.contains("w") { #expect(abs(at.x - g.x) < 0.005, "\(grip) \(p) \(at)") }
                if name.contains("n") || name.contains("s") { #expect(abs(at.y - g.y) < 0.005, "\(grip) \(p) \(at)") }
                let across = SIMD2(1 - g.x, 1 - g.y)
                #expect(Self.angle(n.direction(across), m.direction(across)) < 6, "\(grip) \(p)")
            }
        }
        // Taken where it is and not moved, it is what it was.
        for grip in Pane.Grip.allCases {
            let q = try #require(p.dragged(grip, to: grip == .move ? p.aim : m.direction(Pane.place(of: grip))))
            #expect(abs(q.yaw - p.yaw) < 1e-6 && abs(q.across - p.across) < 1e-6 && abs(q.top - p.top) < 1e-6 && abs(q.bottom - p.bottom) < 1e-6)
        }
        // Moved, it covers what it did, elsewhere.
        let there = try #require(p.dragged(.move, to: SIMD3(-1, -0.1, 0.2)))
        #expect(abs(there.across - 70) < 1e-9 && abs(there.top - there.bottom - 45) < 1e-9 && there.yaw < -70)
        // Behind it there is nothing to go to.
        #expect(p.dragged(.e, to: m.direction(SIMD2(0.5, 0.5)) * -1) == nil)
    }

    @Test("Held to a shape it keeps it, whichever part is dragged, and whatever it is reshaped to")
    func ratio() throws {
        for r in [1.5, 1, 4.0 / 5, 16.0 / 9] {
            let p = Self.pane(top: 25, bottom: -20).shaped(r)
            #expect(abs(p.aspect - r) < 1e-6 && p.fits() && abs(p.middle - 2.5) < 1e-9)
            let m = p.map
            for (grip, place) in [(Pane.Grip.e, SIMD2(1.1, 0.5)), (.w, SIMD2(0.2, 0.5)), (.n, SIMD2(0.5, 0.2)), (.s, SIMD2(0.5, 1.1)),
                                  (.ne, SIMD2(1.1, -0.1)), (.sw, SIMD2(0.1, 0.8)), (.move, SIMD2(0.7, 0.6))] {
                let q = try #require(p.dragged(grip, to: m.direction(place), ratio: r))
                #expect(abs(q.aspect - r) < 1e-6, "\(grip) \(r)")
            }
        }
        // As large as it was, where there is room.
        let p = Self.pane(across: 50, top: 12, bottom: -12), q = p.shaped(1)
        #expect(abs(p.map.size.x * p.map.size.y - q.map.size.x * q.map.size.y) < 1e-6)
    }

    @Test("Pulled past the picture's edge it stops there, and slides along it")
    func pulled() {
        let c = Self.cylinder, p = Self.pane(c, yaw: 0, across: 60, top: 20, bottom: -15), m = p.map
        for grip in Pane.Grip.allCases {
            let from = grip == .move ? p.aim : m.direction(Pane.place(of: grip))
            for to in [SIMD3(1.0, -3, 0.5), SIMD3(-3, 2, 0.1), SIMD3(2, 0.1, -1.0), SIMD3(0.1, 0, -1)] {
                for ratio in [0, p.aspect] {
                    #expect(p.pulled(grip, from: from, to: to, ratio: ratio).fits(), "\(grip) \(to)")
                }
            }
        }
        // Up and to the right: up is stopped by the picture's top, right goes on.
        let slid = p.pulled(.move, from: p.aim, to: SIMD3(0.5, -5, 0.8))
        #expect(slid.yaw > 25 && slid.top > 30 && slid.fits())
        // A free corner, one of whose edges has to stop.
        let q = p.pulled(.ne, from: m.direction(SIMD2(1, 0)), to: m.direction(SIMD2(1.2, -3)))
        #expect(q.across > 63 && q.top > 30)
        // All the way round there is no side to stop at.
        let round = Self.pane(yaw: 170, across: 40)
        let on = round.pulled(.move, from: round.aim, to: SIMD3(-1, 0, -0.2))
        #expect(abs(on.across - 40) < 1e-9 && abs(on.yaw + 101.3) < 0.1)
    }

    @Test("Asked for, it is put where one looks, in the picture and in the part of it that is whole")
    func placed() throws {
        for around in Self.all {
            for (yaw, pitch) in [(0.0, 0.0), (85, 30), (-100, -35), (179, 0)] {
                for ratio in [0, 1.5] {
                    let look = Gaze(yaw: yaw, pitch: pitch).kept(around).pane(around, aspect: 0.6)
                    let whole = Crop(left: 0.05, top: 0.1, right: 0.93, bottom: 0.9)
                    let p = try #require(Pane.placed(in: look, ratio: ratio, whole: whole), "\(around.projection) \(yaw)")
                    #expect(p.fits(within: whole) && p.across > 10, "\(around.projection) \(yaw) \(p)")
                    if ratio > 0 { #expect(abs(p.aspect - ratio) < 1e-6) }
                }
            }
        }
    }

    @Test("Looking around: what is under the finger stays under it, a pinch widens and narrows, and neither leaves the picture")
    func looking() throws {
        let around = Self.sphere, look = Gaze(yaw: 10, pitch: 5, field: 70), aspect = 0.55
        let held = look.pane(around, aspect: aspect).map.direction(SIMD2(0.5, 0.5))
        let to = look.dragged(by: SIMD2(0.1, -0.05), around, aspect: aspect)
        let q = try #require(to.pane(around, aspect: aspect).map.point(held))
        #expect(Self.near(q, SIMD2(0.6, 0.45), 0.004))
        #expect(abs(look.pane(around, aspect: aspect).aspect - aspect) < 1e-9 && abs(look.pane(around, aspect: 2).aspect - 2) < 1e-9)
        #expect(look.pane(around, aspect: 0.5).top - look.pane(around, aspect: 0.5).bottom == 70)
        #expect(abs(look.pane(around, aspect: 2).across - 70) < 1e-9)
        #expect(look.zoomed(by: 2, around).field < 40 && look.zoomed(by: 0.01, around).field == 110 && look.zoomed(by: 100, around).field == 12)
        #expect(Gaze(yaw: 190, pitch: 80).kept(around) == Gaze(yaw: -170, pitch: 70))
        let side = Gaze(yaw: 170, pitch: -60).kept(Self.cylinder)
        #expect(abs(side.yaw - 95) < 1e-9 && abs(side.pitch + atan(0.7) / Self.deg) < 1e-9)
    }

    @Test("Its outline over a view: four straight sides when flat, curved when wide, cut where it goes behind, gone behind")
    func overlay() {
        let view = Gaze(yaw: 0, pitch: 0, field: 90).pane(Self.sphere, aspect: 1).map
        let flat = Self.pane(yaw: 10, across: 40, top: 15, bottom: -15).map
        let o = view.shown(outline: flat.outline(steps: 10))
        #expect(o.count == 40)
        for side in 0..<4 { #expect(Self.bend((side * 10...side * 10 + 10).map { o[$0 % 40] }) < 1e-9) }
        let wide = Self.pane(yaw: 0, across: 190, top: 20, bottom: -20).map
        let cut = view.shown(outline: wide.outline())
        #expect(!cut.isEmpty && cut.map(\.x).max()! > 5 && cut.map(\.x).min()! < -4)
        let top = view.shown(line: wide.line(SIMD2(0, 0), SIMD2(1, 0)))
        #expect(top.count == 1 && Self.bend(top[0].filter { $0.x > 0 && $0.x < 1 }) > 0.001)
        let behind = Self.pane(yaw: 180, across: 40).map
        #expect(view.shown(outline: behind.outline()).isEmpty && view.shown(line: behind.line(SIMD2(0, 0), SIMD2(1, 1))).isEmpty)
    }

    @Test("A geometry with a pane: its size and shape are the pane's, points go through both, and the first pane starts with all of itself")
    func geometry() throws {
        let size = SIMD2(6283, 2269), pane = Self.pane()
        var tilted = Geometry()
        tilted.angle = 3
        tilted.crop = Crop(left: 0.1, top: 0.2, right: 0.8, bottom: 0.9)
        var g = tilted.with(pane: pane)
        #expect(!g.isIdentity && g.isResettable && g.angle == 0 && g.crop == Crop())
        #expect(g.outputSize(size) == pane.pixels(size) && g.seenAspect(size) == pane.aspect)
        let p = SIMD2(0.3, 0.6)
        #expect(Self.near(g.picturePoint(p, size), try #require(pane.map.toPicture(p))))
        // Cropped, turned and straightened within it, there and back.
        g.crop = Crop(left: 0.2, top: 0.2, right: 0.7, bottom: 0.8)
        g.angle = 4
        g.rotate = 1
        #expect(Self.near(g.shownPoint(try #require(g.picturePoint(p, size)), size), p))
        // The warp starts from the output's pixels and ends on the pane.
        let out = g.outputSize(size), m = g.warpMatrix(picture: size, output: out)
        #expect(Self.near(pane.map.toPicture(Geometry.map(m, SIMD2(p.x * Double(out.x), p.y * Double(out.y)))), try #require(g.picturePoint(p, size))))
        // Another pane: the crop within it follows. None: the crop is the file's again.
        var wider = pane
        wider.across = 90
        #expect(g.with(pane: wider).crop.width > 0.3 && g.with(pane: wider).pane == wider)
        let whole = Crop(left: 0.1, top: 0, right: 0.9, bottom: 1)
        #expect(Geometry().with(pane: pane).with(pane: nil, whole: whole).crop == whole && Geometry().with(pane: pane).with(pane: nil).isIdentity)
        g.ratio = 1.5
        #expect(abs(g.paneRatio - 1 / 1.5) < 1e-12)
        // Kept in an edit as it is, and absent from every edit without one.
        #expect(try JSONDecoder().decode(Geometry.self, from: JSONEncoder().encode(g)) == g)
        #expect(!String(decoding: try JSONEncoder().encode(tilted), as: UTF8.self).contains("pane"))
        // The proportions chosen: the pane has them already, so all of it is kept.
        var held = Geometry().with(pane: pane.shaped(1.5))
        held.ratio = 1.5
        #expect(held.fitted(from: Geometry().with(pane: pane), held.seenAspect(size)).crop.near(Crop()))
    }

    @Test("Copied to another photo a pane stays behind, and a photo with one keeps it")
    func copied() {
        var cropped = Geometry()
        cropped.crop = Crop(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9)
        var (a, b, plain) = (EditRecipe(), EditRecipe(), EditRecipe())
        a.geometry = Geometry().with(pane: Self.pane())
        b.geometry = cropped
        EditSection.geometry.take(from: a, into: &b)
        #expect(b.geometry == cropped)
        plain.geometry = cropped
        let was = a
        EditSection.geometry.take(from: plain, into: &a)
        #expect(a == was)
    }

    @Test("What a renderer is given says the same as the map")
    func numbers() {
        let m = Self.pane(across: 140).map, n = m.numbers.map(Double.init)
        #expect(n.count == 24)
        let l = SIMD3(0.2, -0.1, 1.0), d = m.turn * l
        #expect(abs(n[0] * l.x + n[4] * l.y + n[8] * l.z - d.x) < 1e-6 && abs(n[2] * l.x + n[6] * l.y + n[10] * l.z - d.z) < 1e-6)
        #expect(n[20] == 2 && n[21] == 1 && abs(n[23] - m.curve) < 1e-6)
    }
}
