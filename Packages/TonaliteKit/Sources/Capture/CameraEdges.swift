// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the two cameras' screens, photo and video, keep what they share: to the screen's edges, the way back in the same
// place beside the Dynamic Island, the shutter's row at the same height (the owner, 2026-12-25).

#if os(iOS)  // the cameras' screens: the iPhone only (on Linux there is no SwiftUI, docs/CI.md)
import SwiftUI
import UIKit

public enum CameraEdges {
    /// The way back, a 44-point button: its middle 38 points in and 34 down, level with the Dynamic Island and inside the
    /// curve of the screen's corner.
    public static let backLeading: CGFloat = 16
    public static let backTop: CGFloat = 12
    /// Under the shutter's row: clear of the Home indicator and of the corners.
    public static let bottom: CGFloat = 24
    /// Where what is under the island and the way back begins.
    public static func top(_ edges: EdgeInsets) -> CGFloat { max(edges.top, backTop + 44) + 2 }
    /// The edges as the cameras' screens keep them. Held sideways, iOS leaves as much clear at the edge without the island as at the
    /// one with it: at the right, that strip is taken back, clear only of the corners' curve (the owner, 2026-12-25: "not making
    /// great use of the extra space to the right"); at the left the way back stands in it.
    @MainActor public static func used(_ edges: EdgeInsets) -> EdgeInsets {
        guard topAtLeft else { return edges }
        var e = edges
        e.trailing = min(e.trailing, 24)
        return e
    }

    /// How the screen is held now.
    @MainActor static var held: UIInterfaceOrientation {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.effectiveGeometry.interfaceOrientation ?? .portrait
    }

    /// Held sideways, the phone's top, and the island with it, at the screen's left: so when the Home indicator's edge is at the right.
    @MainActor static var topAtLeft: Bool { held == .landscapeRight }

    /// The edges a screen of one's own layout keeps held sideways, `top` where the phone's top, and the island with it, is: iOS leaves
    /// as much clear at the other end, where there is nothing but the corners' curve to be clear of (the owner, 2026-12-29, of the photo
    /// editor: "poor use of space […] in landscape").
    public static func sideways(_ edges: EdgeInsets, held: UIInterfaceOrientation) -> EdgeInsets {
        var e = edges
        if held == .landscapeRight { e.trailing = min(e.trailing, bottom) } else { e.leading = min(e.leading, bottom) }
        return e
    }

    /// How far in the sound's level stands, held sideways, from the end of the screen opposite the controls (the owner, 2026-12-28:
    /// "put it on the end of the screen opposite the controls"): beside the island where that end is the phone's top; at the
    /// phone's foot, where nothing is in the way, nearer the edge, on the way back's own line. `safe`: the screen's own insets.
    @MainActor static func level(_ safe: EdgeInsets, atLeft: Bool) -> CGFloat {
        let clear = atLeft ? safe.leading : safe.trailing
        return topAtLeft == atLeft && clear >= 40 ? clear - 8 : backLeading + 14
    }

    /// The foot of the island or the notch, where there is one, from which free ground begins.
    public static func islandFoot(_ edges: EdgeInsets) -> CGFloat { edges.top >= 40 ? edges.top - 10 : 0 }
}

/// The ground around the cameras' way back, which goes back too: from the screen's corner down to the picture, laid under the
/// button, at the corner. Every other screen has its own some 45 points lower, and a thumb coming from there taps under this
/// one: twice in a row, in the owner's own use (28 December 2026). Nothing else stands there. The button itself is as it was,
/// for VoiceOver too: a shape given to its label moved its frame in one camera and did nothing in the other.
public struct BackArea: View {
    let back: () -> Void

    public init(perform back: @escaping () -> Void) { self.back = back }

    public var body: some View {
        Color.clear.frame(width: 64, height: 84).contentShape(Rectangle()).onTapGesture(perform: back)
            .identified("camera.close.around").accessibilityHidden(true)
    }
}
#endif
