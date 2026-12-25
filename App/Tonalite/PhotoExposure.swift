// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's exposure by hand (docs/PHOTO-MODE.md, "Exposure by hand"). No web counterpart. Two chips, Shutter and
// ISO, each opening its row of values, as Final Cut Camera's two-tap menus do; a value tapped again is the camera's
// own again, and so is Auto, the first of each row (the owner, 2026-12-24: "it's not as obvious in this context"). A shutter alone keeps the brightness the camera had by its ISO, an ISO alone by the
// shutter. A shutter longer than one frame may be is a long exposure: its frames are added while the picture shows the
// sum growing brighter, and the shutter button stops it short. A chip at the row's far end, Mode, says what the shutter
// takes: a single photo, HDR (a bracket) or a burst ("Brackets and bursts"). One of the three always is, so none is
// tapped again to leave it (the owner, 2026-12-25).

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
    /// What the shutter takes in a photo's place, a bracket or a burst. Nil where neither is offered (a panorama, Three
    /// cameras): the chip is then not shown.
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
    /// `column` and `scope`: the row in two parts, for the column beside the picture held sideways.
    enum Part { case row, column, scope, menu, both }

    var body: some View {
        VStack(spacing: 8) {
            if part == .column { column } else if part == .scope { scopeChip } else if part != .menu { row }
            if part == .menu || part == .both { menu }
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
                    // One is always lit: what is chosen is itself an optional, nil for a single photo.
                    values(Self.modes, chosen: .some(series.wrappedValue), label: Self.title, id: Self.id(mode:), name: Self.name) { kind in
                        series.wrappedValue = kind
                        open = nil
                    }
                    Text("Single: one photo. HDR: a few photos, some brighter and some darker, merged into one. "
                         + "Burst: \(Bracketing.burstFrames) photos merged for less grain. One lens at a time.")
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

    /// Shutter, ISO and Mode at one width, filling the column.
    private var column: some View {
        HStack(spacing: 8) {
            hand
            seriesChip
        }
    }

    @ViewBuilder private var own: some View {
        hand
        scopeChip
    }

    /// Shutter and ISO, each opening its values.
    @ViewBuilder private var hand: some View {
        stacked("Shutter", seconds.map { HandExposure.label(seconds: $0) } ?? "auto", on: open == .shutter || seconds != nil) {
            open = open == .shutter ? nil : .shutter
        }
        .identified("photo.shutterSpeed")
        stacked("ISO", iso.map { HandExposure.label(iso: $0) } ?? "auto", on: open == .iso || iso != nil) {
            open = open == .iso ? nil : .iso
        }
        .identified("photo.iso")
    }

    private var scopeChip: some View {
        Button { open = open == .scope ? nil : .scope } label: {
            Image(systemName: "waveform.path.ecg.rectangle").padding(.horizontal, 6)
        }
        .buttonStyle(ControlButtonStyle(tone: .panel, pressed: open == .scope || scope != nil, chip: true))
        .accessibilityLabel("Histogram and waveform")
        .accessibilityValue(scope?.label ?? "None")
        .accessibilityAddTraits(scope != nil ? .isSelected : [])
        .identified("photo.scopes")
    }

    /// What the shutter takes, over its name: it opens the three.
    @ViewBuilder private var seriesChip: some View {
        if let series {
            let lit = series.wrappedValue
            stacked("Mode", Self.title(lit), on: open == .series || lit != nil) {
                open = open == .series ? nil : .series
            }
            .identified("photo.series")
        }
    }

    private static let modes: [Shot.Series?] = [nil, .bracket, .burst]

    private static func id(mode: Shot.Series?) -> String {
        switch mode {
        case .bracket: "photo.hdr"
        case .burst: "photo.burst"
        case nil: "photo.single"
        }
    }

    static func title(_ series: Shot.Series?) -> String { series == nil ? "Single" : series == .bracket ? "HDR" : "Burst" }

    /// A series as VoiceOver says it.
    static func name(_ series: Shot.Series?) -> String {
        series == nil ? "Single, one photo" : series == .bracket ? "HDR, a few photos brighter and darker" : "a burst of \(Bracketing.burstFrames) photos"
    }

    private func values<V: Equatable & Hashable>(_ all: [V], chosen: V?, label: @escaping (V) -> String, id: @escaping (V) -> String,
                                                 name: ((V) -> String)? = nil, auto: (id: String, pick: () -> Void)? = nil, pick: @escaping (V) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let auto {
                    chip("Auto", on: chosen == nil, action: auto.pick)
                        .accessibilityLabel("Auto, the camera's own")
                        .identified(auto.id)
                }
                ForEach(all, id: \.self) { v in
                    chip(label(v), on: v == chosen) { pick(v) }
                        .accessibilityLabel(name?(v) ?? label(v))
                        .identified(id(v))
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
            .lineLimit(1).fixedSize(horizontal: part != .column, vertical: true).minimumScaleFactor(0.7)
            .frame(minWidth: 52, maxWidth: part == .column ? .infinity : nil).padding(.horizontal, part == .column ? 0 : 6)
        }
        .buttonStyle(ControlButtonStyle(tone: .panel, pressed: on, chip: part != .column))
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
