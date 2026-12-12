// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The camera screen's controls (CameraControl.swift): a row of what each is now, and, tapped, its choices beneath.
// The shutter, ISO, white balance and focus change the camera at once, during a take too; the orientation and the
// rate a take plays at count from the next take; the rate it records at opens the camera again, between takes.

import SwiftUI

struct CameraControlsBar: View {
    @ObservedObject var model: CameraModel
    /// Whether the recording rate may be changed here: not while a plan runs the screen.
    var canChangeRate: Bool
    /// A new recording rate: the camera is opened again with it.
    var onRate: (Int) -> Void

    enum Panel: String, Identifiable { case shutter, iso, whiteBalance, focus, rate, orientation; var id: String { rawValue } }
    @State private var open: Panel?

    var body: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip(.shutter, "SHUTTER", shutterText)
                    chip(.iso, "ISO", isoText)
                    chip(.whiteBalance, "WB", whiteBalanceText)
                    chip(.focus, "FOCUS", focusText)
                    chip(.rate, "FPS", rateText)
                    chip(.orientation, "TURN", orientationText)
                }
            }
            if let open { panel(open).transition(.opacity) }
        }
    }

    // MARK: What each is now

    private var c: CameraControls { model.controls }
    private var s: Record.Status { model.status }

    /// The shutter now, as an angle of the frame's time.
    private var angleNow: Double { s.exposureMs / 1000 * Double(model.fps) * 360 }

    private var shutterText: String {
        let speed = s.exposureMs > 0 ? String(format: "1/%.0f", 1000 / s.exposureMs) : "–"
        switch c.shutter {
        case .auto: return "A \(speed)"
        case .angle: return CameraControls.angleLabel(c.shutterAngle) + (abs(angleNow - c.shutterAngle) > 1 && s.exposureMs > 0 ? String(format: " (%.0f°)", angleNow) : "")
        case .speed: return "1/\(c.shutterSpeed)"
        }
    }

    private var isoText: String { c.iso > 0 ? "\(c.iso)" : String(format: "A %.0f", s.iso) }

    private var whiteBalanceText: String {
        switch c.whiteBalance {
        case .auto: return String(format: "A %.0f K", (s.kelvin / 50).rounded() * 50)
        case .kelvin: return "\(c.kelvin) K" + (c.tint == 0 ? "" : String(format: " %+d", c.tint))
        }
    }

    private var focusText: String { (c.focus == .auto ? (s.held ? "AF held " : "AF ") : "MF ") + String(format: "%.2f", s.lensPosition) }

    private var rateText: String { c.playsAt(model.fps) == model.fps ? "\(model.fps)" : "\(model.fps) → \(c.playsAt(model.fps))" }

    private var orientationText: String { c.orientation < 0 ? "auto" : "\(c.orientation)°" }

    private func chip(_ p: Panel, _ title: String, _ value: String) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { open = open == p ? nil : p }
        } label: {
            VStack(spacing: 1) {
                Text(title).font(.system(size: 9, weight: .semibold))
                Text(value).font(.system(size: 12, design: .monospaced)).lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(minWidth: 58)
            .background(open == p ? Color.white.opacity(0.25) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    // MARK: The choices

    private func binding<T>(_ path: WritableKeyPath<CameraControls, T>) -> Binding<T> {
        Binding(get: { model.controls[keyPath: path] }, set: { v in
            var n = model.controls
            n[keyPath: path] = v
            model.setControls(n)
        })
    }

    private func set(_ change: (inout CameraControls) -> Void) {
        var n = model.controls
        change(&n)
        model.setControls(n)
    }

    /// A row of values, the one chosen lit.
    private func values<T: Hashable>(_ list: [T], chosen: T?, label: @escaping (T) -> String, pick: @escaping (T) -> Void) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(list, id: \.self) { v in
                        Button { pick(v) } label: {
                            Text(label(v)).font(.system(size: 13, design: .monospaced))
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(v == chosen ? Color.yellow.opacity(0.85) : Color.white.opacity(0.08),
                                            in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(v == chosen ? Color.black : Color.white)
                        }
                        .buttonStyle(.plain)
                        .id(v)
                    }
                }
            }
            .onAppear { if let chosen { proxy.scrollTo(chosen, anchor: .center) } }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func panel(_ p: Panel) -> some View {
        VStack(spacing: 6) {
            switch p {
            case .shutter:
                Picker("Shutter", selection: binding(\.shutter)) {
                    Text("Auto").tag(ShutterMode.auto); Text("Angle").tag(ShutterMode.angle); Text("Speed").tag(ShutterMode.speed)
                }
                .pickerStyle(.segmented)
                switch c.shutter {
                case .auto:
                    note("The camera's choice. Hold the shutter at an angle of the frame's time, or at a speed; with the ISO on auto, it then follows the meter.")
                case .angle:
                    values(CameraControls.angles, chosen: c.shutterAngle, label: CameraControls.angleLabel) { a in set { $0.shutterAngle = a } }
                    note(String(format: "%@ at %d fps is 1/%.0f s; never longer than a frame.", CameraControls.angleLabel(c.shutterAngle), model.fps,
                                360 * Double(model.fps) / c.shutterAngle))
                case .speed:
                    values(CameraControls.speeds, chosen: c.shutterSpeed, label: { "1/\($0)" }) { v in set { $0.shutterSpeed = v } }
                    note(String(format: "1/%d s at %d fps is %.0f°; never longer than a frame.", c.shutterSpeed, model.fps,
                                360 * Double(model.fps) / Double(c.shutterSpeed)))
                }
            case .iso:
                values([0] + CameraControls.isos, chosen: c.iso, label: { $0 == 0 ? "auto" : "\($0)" }) { v in set { $0.iso = v } }
                note(c.iso > 0 && c.shutter == .auto ? "ISO held: the shutter follows the meter, within a frame's time."
                     : c.iso == 0 && c.shutter != .auto ? "Shutter held: the ISO follows the meter, exposure compensation and all."
                     : String(format: "The meter is %+.1f stops from its target.", s.offset))
            case .whiteBalance:
                Picker("White balance", selection: binding(\.whiteBalance)) {
                    Text("Auto").tag(WhiteBalanceMode.auto); Text("Kelvin").tag(WhiteBalanceMode.kelvin)
                }
                .pickerStyle(.segmented)
                if c.whiteBalance == .kelvin {
                    values(CameraControls.kelvins, chosen: c.kelvin, label: { "\($0)" }) { k in set { $0.kelvin = k } }
                    HStack {
                        Text("K").font(.footnote).frame(width: 34, alignment: .leading)
                        Slider(value: Binding(get: { Double(c.kelvin) }, set: { v in set { $0.kelvin = Int((v / 50).rounded()) * 50 } }),
                               in: 2000...10000)
                        Text("\(c.kelvin)").font(.system(.footnote, design: .monospaced)).frame(width: 44)
                    }
                    HStack {
                        Text("Tint").font(.footnote).frame(width: 34, alignment: .leading)
                        Slider(value: Binding(get: { Double(c.tint) }, set: { v in set { $0.tint = Int(v.rounded()) } }), in: -150...150)
                        Text(String(format: "%+d", c.tint)).font(.system(.footnote, design: .monospaced)).frame(width: 44)
                    }
                } else {
                    HStack {
                        note(String(format: "The camera's, now %.0f K, tint %+.0f; held for each take as it begins.", s.kelvin, s.tint))
                        Button("Hold") { model.holdWhiteBalance() }.buttonStyle(.bordered).font(.footnote)
                    }
                }
            case .focus:
                Picker("Focus", selection: binding(\.focus)) {
                    Text("Auto").tag(FocusMode.auto); Text("Manual").tag(FocusMode.manual)
                }
                .pickerStyle(.segmented)
                if c.focus == .manual {
                    HStack {
                        Text("near").font(.footnote)
                        Slider(value: binding(\.lensPosition), in: 0...1)
                        Text("far").font(.footnote)
                    }
                    note(String(format: "Lens at %.2f (0 the nearest it focuses, 1 the farthest). A tap still sets where it exposes.", c.lensPosition))
                } else {
                    HStack {
                        note("Tap to focus and expose there; hold to keep both; double-tap for the centre.")
                        Button("Hold here") { set { $0.focus = .manual; $0.lensPosition = s.lensPosition } }
                            .buttonStyle(.bordered).font(.footnote)
                    }
                }
            case .rate:
                HStack {
                    Text("Records").font(.footnote).frame(width: 58, alignment: .leading)
                    values(CameraControls.rates, chosen: model.fps, label: { "\($0)" }) { v in
                        if v != model.fps { onRate(v) }
                    }
                    .disabled(!canChangeRate || model.state != .standby)
                    .opacity(canChangeRate && model.state == .standby ? 1 : 0.4)
                }
                HStack {
                    Text("Plays at").font(.footnote).frame(width: 58, alignment: .leading)
                    values([0] + CameraControls.playbackRates, chosen: c.playbackFps, label: { $0 == 0 ? "same" : "\($0)" }) { v in
                        set { $0.playbackFps = v }
                    }
                }
                note(rateNote)
            case .orientation:
                values(CameraControls.orientations, chosen: c.orientation, label: { $0 < 0 ? "as held" : "\($0)°" }) { v in set { $0.orientation = v } }
                note("Turned " + CameraControls.orientationLabel(c.orientation) + ": how a player turns the take, from the next one.")
            }
        }
        .padding(8)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private var rateNote: String {
        let plays = c.playsAt(model.fps)
        var t = canChangeRate ? "A new recording rate opens the camera again (between takes). " : ""
        if plays == model.fps {
            t += "Plays as recorded, with sound."
        } else {
            let speed = Double(plays) / Double(model.fps)
            t += String(format: "Undercranked or overcranked: what moves goes %@ (%.2g×). From the next take; the movie is without sound, which the mosaic keeps.",
                        speed > 1 ? "faster" : "slower", speed)
        }
        return t
    }
}
