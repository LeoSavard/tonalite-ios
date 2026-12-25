// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's exposure by hand (docs/PHOTO-MODE.md, "Exposure by hand"). No web counterpart. Two chips, Shutter and
// ISO, each opening its row of values, as Final Cut Camera's two-tap menus do; a value tapped again is the camera's
// own again, and so is Auto, the first of each row (the owner, 2026-12-24: "it's not as obvious in this context"). A shutter alone keeps the brightness the camera had by its ISO, an ISO alone by the
// shutter. A shutter longer than one frame may be is a long exposure: its frames are added while the picture shows the
// sum growing brighter, and the shutter button stops it short. A third chip, at the row's far end, says what the
// shutter takes, a single photo unless one of its two values is lit: HDR, a bracket, or Burst ("Brackets and bursts").

import Still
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

/// The chips and, when one is open, its values.
struct ExposureControls: View {
    @Binding var seconds: Double?
    @Binding var iso: Float?
    /// What the shutter takes in a photo's place, a bracket or a burst. Nil where neither is offered (a panorama):
    /// the chip is then not shown.
    var series: Binding<Shot.Series?>?
    /// The longest one frame may be: longer shutters are long exposures (marked so).
    let longestFrame: Double
    let isoRange: ClosedRange<Float>
    /// The menu open, the screen's: a tap outside closes it.
    @Binding var open: Menu?
    /// The histogram or the waveform over the picture, or neither.
    @Binding var scope: ScopeTool?

    /// The row of chips alone, the open menu alone (over the picture, which keeps its size), or both, one under the other.
    var part = Part.both

    enum Menu { case shutter, iso, series, scope }
    enum Part { case row, menu, both }

    var body: some View {
        VStack(spacing: 8) {
            if part != .menu { row }
            if part != .row { menu }
        }
    }

    @ViewBuilder private var row: some View {
            // One row where it fits (it does, but for the longest shutter beside the highest ISO on a narrow
            // phone); else the third chip on a row of its own.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    own
                    Spacer(minLength: 0)
                    seriesChip
                }
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        own
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        seriesChip
                    }
                }
            }
    }

    @ViewBuilder private var menu: some View {
            switch open {
            case .shutter:
                values(HandExposure.shutters, chosen: seconds, label: { s in
                    HandExposure.label(seconds: s) + (s > longestFrame * 1.01 ? " ⧗" : "")
                }, id: { "photo.shutterSpeed." + HandExposure.label(seconds: $0) }, auto: ("photo.shutterSpeed.auto", { seconds = nil; open = nil })) { s in
                    seconds = seconds == s ? nil : s
                    open = nil
                }
                if let s = seconds, s > longestFrame * 1.01 {
                    Text("A long exposure: frames of \(HandExposure.label(seconds: longestFrame)) added up to \(HandExposure.label(seconds: s)).")
                        .font(.caption).foregroundStyle(Color.muted).frame(maxWidth: .infinity, alignment: .leading)
                }
            case .iso:
                values(HandExposure.isos.filter { isoRange.contains($0) }, chosen: iso, label: HandExposure.label(iso:),
                       id: { "photo.iso." + HandExposure.label(iso: $0) }, auto: ("photo.iso.auto", { iso = nil; open = nil })) { i in
                    iso = iso == i ? nil : i
                    open = nil
                }
            case .series:
                if let series {
                    // The lit one tapped again: a single photo as before.
                    values([Shot.Series.bracket, .burst], chosen: series.wrappedValue, label: Self.title,
                           id: { $0 == .bracket ? "photo.hdr" : "photo.burst" }, name: Self.name) { kind in
                        series.wrappedValue = series.wrappedValue == kind ? nil : kind
                        open = nil
                    }
                    Text("HDR: a few photos, some brighter and some darker, merged into one. "
                         + "Burst: \(Bracketing.burstFrames) photos merged for less grain. The main camera alone.")
                        .font(.caption).foregroundStyle(Color.muted).frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .scope:
                // The lit one tapped again: neither, and nothing is read for them.
                values(ScopeTool.allCases, chosen: scope, label: \.label, id: { "photo.scope." + $0.rawValue }) { t in
                    scope = scope == t ? nil : t
                    open = nil
                }
            case nil:
                EmptyView()
            }
    }

    /// Shutter and ISO, each opening its values.
    @ViewBuilder private var own: some View {
        stacked("Shutter", seconds.map { HandExposure.label(seconds: $0) } ?? "auto", on: open == .shutter || seconds != nil) {
            open = open == .shutter ? nil : .shutter
        }
        .accessibilityIdentifier("photo.shutterSpeed")
        stacked("ISO", iso.map { HandExposure.label(iso: $0) } ?? "auto", on: open == .iso || iso != nil) {
            open = open == .iso ? nil : .iso
        }
        .accessibilityIdentifier("photo.iso")
        Button { open = open == .scope ? nil : .scope } label: {
            Image(systemName: "waveform.path.ecg.rectangle").padding(.horizontal, 6)
        }
        .buttonStyle(ControlButtonStyle(tone: .panel, pressed: open == .scope || scope != nil, chip: true))
        .accessibilityLabel("Histogram and waveform")
        .accessibilityValue(scope?.label ?? "None")
        .accessibilityAddTraits(scope != nil ? .isSelected : [])
        .accessibilityIdentifier("photo.scopes")
    }

    /// What the shutter takes: "Single", or the series lit. It opens HDR and Burst.
    @ViewBuilder private var seriesChip: some View {
        if let series {
            let lit = series.wrappedValue
            chip(lit.map(Self.title) ?? "Single", on: open == .series || lit != nil) {
                open = open == .series ? nil : .series
            }
            .accessibilityLabel("The shutter takes " + (lit.map(Self.name) ?? "a single photo"))
            .accessibilityIdentifier("photo.series")
        }
    }

    static func title(_ series: Shot.Series) -> String { series == .bracket ? "HDR" : "Burst" }

    /// A series as VoiceOver says it.
    static func name(_ series: Shot.Series) -> String {
        series == .bracket ? "HDR, a few photos brighter and darker" : "a burst of \(Bracketing.burstFrames) photos"
    }

    private func values<V: Equatable & Hashable>(_ all: [V], chosen: V?, label: @escaping (V) -> String, id: @escaping (V) -> String,
                                                 name: ((V) -> String)? = nil, auto: (id: String, pick: () -> Void)? = nil, pick: @escaping (V) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let auto {
                    chip("Auto", on: chosen == nil, action: auto.pick)
                        .accessibilityLabel("Auto, the camera's own")
                        .accessibilityIdentifier(auto.id)
                }
                ForEach(all, id: \.self) { v in
                    chip(label(v), on: v == chosen) { pick(v) }
                        .accessibilityLabel(name?(v) ?? label(v))
                        .accessibilityIdentifier(id(v))
                }
            }
        }
    }

    /// A control over its value, small, as the top row's chips and the video camera's are: four fit in one row, the picture
    /// keeping its size.
    private func stacked(_ title: String, _ value: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title).font(.caption2).foregroundStyle(Color.fg2)
                Text(value).font(.subheadline.weight(.medium).monospacedDigit())
            }
            .lineLimit(1).fixedSize().frame(minWidth: 52).padding(.horizontal, 6)
        }
        .buttonStyle(ControlButtonStyle(tone: .panel, pressed: on, chip: true))
        .accessibilityLabel(title + " " + value)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).lineLimit(1).fixedSize().padding(.horizontal, 10) }
            .buttonStyle(ControlButtonStyle(tone: .panel, pressed: on, chip: true))
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Whether a long exposure should stop: set on the main thread, read on the camera's.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var value: Bool {
        get { lock.withLock { stopped } }
        set { lock.withLock { stopped = newValue } }
    }
}
