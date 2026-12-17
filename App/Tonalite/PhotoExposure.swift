// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's exposure by hand (docs/PHOTO-MODE.md, "Exposure by hand"). No web counterpart. Two chips, Shutter and
// ISO, each opening its row of values, as Final Cut Camera's two-tap menus do; a value tapped again is the camera's
// own again (no Auto chip). A shutter alone keeps the brightness the camera had by its ISO, an ISO alone by the
// shutter. A shutter longer than one frame may be is a long exposure: its frames are added while the picture shows the
// sum growing brighter, and the shutter button stops it short. The row's far end is the screen's: photo mode puts
// HDR and Burst there (on a second row where the first has no room).

import SwiftUI

/// The shutters and ISOs offered.
enum HandExposure {
    static let shutters: [Double] = [1.0 / 1000, 1.0 / 500, 1.0 / 250, 1.0 / 125, 1.0 / 60, 1.0 / 30, 1.0 / 15, 1.0 / 8,
                                     1.0 / 4, 1.0 / 2, 1, 2, 4, 8, 15, 30]
    static let isos: [Float] = [25, 50, 100, 200, 400, 800, 1600, 3200, 6400, 12800]

    static func label(seconds s: Double) -> String {
        s >= 1 ? "\(Int(s.rounded())) s" : "1/\(Int((1 / s).rounded()))"
    }

    static func label(iso: Float) -> String { "\(Int(iso))" }
}

/// The two chips and, when one is open, its values; `trailing` at the row's far end.
struct ExposureControls<Trailing: View>: View {
    @Binding var seconds: Double?
    @Binding var iso: Float?
    /// The longest one frame may be: longer shutters are long exposures (marked so).
    let longestFrame: Double
    let isoRange: ClosedRange<Float>
    @ViewBuilder var trailing: () -> Trailing
    @State private var open: ExposureMenu?

    var body: some View {
        VStack(spacing: 8) {
            // One row where it fits; else the screen's chips on a row of their own.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    own
                    Spacer(minLength: 0)
                    trailing()
                }
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        own
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        trailing()
                    }
                }
            }
            switch open {
            case .shutter:
                values(HandExposure.shutters, chosen: seconds, label: { s in
                    HandExposure.label(seconds: s) + (s > longestFrame * 1.01 ? " ⧗" : "")
                }, id: { "photo.shutterSpeed." + HandExposure.label(seconds: $0) }) { s in
                    seconds = seconds == s ? nil : s
                    open = nil
                }
                if let s = seconds, s > longestFrame * 1.01 {
                    Text("A long exposure: frames of \(HandExposure.label(seconds: longestFrame)) added up to \(HandExposure.label(seconds: s)).")
                        .font(.caption).foregroundStyle(Color.muted).frame(maxWidth: .infinity, alignment: .leading)
                }
            case .iso:
                values(HandExposure.isos.filter { isoRange.contains($0) }, chosen: iso, label: HandExposure.label(iso:),
                       id: { "photo.iso." + HandExposure.label(iso: $0) }) { i in
                    iso = iso == i ? nil : i
                    open = nil
                }
            case nil:
                EmptyView()
            }
        }
    }

    /// Shutter and ISO, each opening its values.
    @ViewBuilder private var own: some View {
        chip("Shutter " + (seconds.map { HandExposure.label(seconds: $0) } ?? "auto"), on: open == .shutter || seconds != nil) {
            open = open == .shutter ? nil : .shutter
        }
        .accessibilityIdentifier("photo.shutterSpeed")
        chip("ISO " + (iso.map { HandExposure.label(iso: $0) } ?? "auto"), on: open == .iso || iso != nil) {
            open = open == .iso ? nil : .iso
        }
        .accessibilityIdentifier("photo.iso")
    }

    private func values<V: Equatable & Hashable>(_ all: [V], chosen: V?, label: @escaping (V) -> String, id: @escaping (V) -> String,
                                                 pick: @escaping (V) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(all, id: \.self) { v in
                    chip(label(v), on: v == chosen) { pick(v) }
                        .accessibilityIdentifier(id(v))
                }
            }
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).lineLimit(1).fixedSize().padding(.horizontal, 10) }
            .buttonStyle(ControlButtonStyle(tone: .panel, pressed: on, chip: true))
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Which of the exposure's two menus is open.
enum ExposureMenu { case shutter, iso }

/// Whether a long exposure should stop: set on the main thread, read on the camera's.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var value: Bool {
        get { lock.withLock { stopped } }
        set { lock.withLock { stopped = newValue } }
    }
}
