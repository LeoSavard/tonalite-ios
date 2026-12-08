// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the photo sits in its view, and how zooming and panning move it: Tonalité's web/src/lib/editor/viewport.ts,
// plain arithmetic kept apart from the view so it tests without a GPU, on Linux too. The web counts in canvas pixels;
// here the view's points, which the renderer scales to its drawable's pixels (the arithmetic doesn't change).

import Foundation

/// Zoom (1 = fit) and pan, in the view's points, of what is shown.
public struct Viewport: Equatable, Sendable {
    public var zoom: Double
    public var panX: Double
    public var panY: Double

    public init(zoom: Double = 1, panX: Double = 0, panY: Double = 0) {
        self.zoom = zoom
        self.panX = panX
        self.panY = panY
    }

    /// The whole photo, centred.
    public static let fit = Viewport()

    /// The most the editor zooms in, as a multiple of fit.
    public static let maxZoom = 16.0

    public var isZoomed: Bool { zoom > 1.001 }

    /// Where an image of `image` pixels sits in a view of `view` points: its rectangle, and its scale at zoom 1
    /// (`fit`, points per image pixel).
    public func placement(of image: CGSize, in view: CGSize) -> (rect: CGRect, fit: Double) {
        guard image.width > 0, image.height > 0 else { return (.zero, 1) }
        let fit = min(view.width / image.width, view.height / image.height)
        let w = image.width * fit * zoom, h = image.height * fit * zoom
        return (CGRect(x: (view.width - w) / 2 + panX, y: (view.height - h) / 2 + panY, width: w, height: h), fit)
    }

    /// Zoomed to `next` keeping the view's point `at` where it is. Clamped to 1…`maxZoom`; back at 1 the pan goes
    /// too, so fit is always centred.
    public func zoomed(to next: Double, around at: CGPoint, in view: CGSize) -> Viewport {
        let z = min(Self.maxZoom, max(1, next))
        if z == 1 { return .fit }
        let cx = view.width / 2, cy = view.height / 2
        let k = z / zoom
        return Viewport(zoom: z, panX: (at.x - cx) * (1 - k) + panX * k, panY: (at.y - cy) * (1 - k) + panY * k)
    }

    /// Moved by a finger, while zoomed.
    public func panned(by d: CGSize) -> Viewport {
        isZoomed ? Viewport(zoom: zoom, panX: panX + d.width, panY: panY + d.height) : self
    }

    /// What a double tap does, as Tonalité's: back to fit when zoomed, otherwise to 100 % — one screen pixel per
    /// image pixel (`pixelsPerPoint` of the screen) — and at least twice the fit, around the tapped point.
    public func doubleTapped(at: CGPoint, image: CGSize, in view: CGSize, pixelsPerPoint: Double) -> Viewport {
        let fit = placement(of: image, in: view).fit * pixelsPerPoint
        return zoomed(to: zoom > 1.01 ? 1 : max(2, 1 / fit), around: at, in: view)
    }

    /// The zoom readout: screen pixels per image pixel, in per cent, which is what a double tap's 100 % means. 0 at
    /// fit, where there is nothing to say.
    public func percent(image: CGSize, in view: CGSize, pixelsPerPoint: Double) -> Int {
        guard isZoomed else { return 0 }
        return Int((placement(of: image, in: view).fit * pixelsPerPoint * zoom * 100).rounded())
    }

    /// The point of the image under the view's point `p`, 0…1 across and down; nil off the image.
    public func imagePoint(_ p: CGPoint, image: CGSize, in view: CGSize) -> CGPoint? {
        let r = placement(of: image, in: view).rect
        guard r.width > 0, r.height > 0 else { return nil }
        let u = (p.x - r.minX) / r.width, v = (p.y - r.minY) / r.height
        return (0...1).contains(u) && (0...1).contains(v) ? CGPoint(x: u, y: v) : nil
    }
}
