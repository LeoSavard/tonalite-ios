// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Zoom and pan (Viewport.swift, Tonalité's viewport.ts): plain arithmetic, tested on Linux too.

import Foundation
import Render
import Testing

@Suite("Zoom and pan")
struct ViewportTests {
    let view = CGSize(width: 400, height: 300)
    let image = CGSize(width: 2000, height: 1000)

    @Test("At fit the photo is whole and centred")
    func fit() {
        let (rect, fit) = Viewport.fit.placement(of: image, in: view)
        #expect(fit == 0.2)
        #expect(rect == CGRect(x: 0, y: 50, width: 400, height: 200))
    }

    @Test("Zooming keeps the point under the fingers where it is")
    func zoomAroundAPoint() {
        let at = CGPoint(x: 100, y: 120)
        let before = try! #require(Viewport.fit.imagePoint(at, image: image, in: view))
        let zoomed = Viewport.fit.zoomed(to: 3, around: at, in: view)
        let after = try! #require(zoomed.imagePoint(at, image: image, in: view))
        #expect(abs(after.x - before.x) < 1e-9 && abs(after.y - before.y) < 1e-9)
        // And again from there.
        let more = zoomed.zoomed(to: 7, around: CGPoint(x: 300, y: 80), in: view)
        let p = try! #require(zoomed.imagePoint(CGPoint(x: 300, y: 80), image: image, in: view))
        let q = try! #require(more.imagePoint(CGPoint(x: 300, y: 80), image: image, in: view))
        #expect(abs(p.x - q.x) < 1e-9 && abs(p.y - q.y) < 1e-9)
    }

    @Test("Zoom stays between fit and 16 times; back at fit, the pan goes")
    func clamped() {
        let at = CGPoint(x: 10, y: 10)
        #expect(Viewport.fit.zoomed(to: 100, around: at, in: view).zoom == Viewport.maxZoom)
        let zoomed = Viewport.fit.zoomed(to: 4, around: at, in: view)
        #expect(zoomed.zoomed(to: 0.5, around: at, in: view) == .fit)
    }

    @Test("A finger pans only while zoomed")
    func pan() {
        #expect(Viewport.fit.panned(by: CGSize(width: 30, height: 5)) == .fit)
        let z = Viewport(zoom: 2)
        #expect(z.panned(by: CGSize(width: 30, height: 5)) == Viewport(zoom: 2, panX: 30, panY: 5))
    }

    @Test("A double tap goes to 100 %, at least twice the fit, then back to fit")
    func doubleTap() {
        // 400 points at 3 pixels each across a 2000-pixel image: fit is 0.6 screen pixels per image pixel.
        let at = CGPoint(x: 200, y: 150)
        let in1 = Viewport.fit.doubleTapped(at: at, image: image, in: view, pixelsPerPoint: 3)
        #expect(in1.zoom == 2)  // 100 % would be 1/0.6 = 1.67 times the fit: at least 2
        #expect(in1.percent(image: image, in: view, pixelsPerPoint: 3) == 120)
        let big = CGSize(width: 8000, height: 4000)
        let in2 = Viewport.fit.doubleTapped(at: at, image: big, in: view, pixelsPerPoint: 3)
        #expect(in2.percent(image: big, in: view, pixelsPerPoint: 3) == 100)
        #expect(in2.doubleTapped(at: at, image: big, in: view, pixelsPerPoint: 3) == .fit)
        #expect(Viewport.fit.percent(image: big, in: view, pixelsPerPoint: 3) == 0)
    }
}
