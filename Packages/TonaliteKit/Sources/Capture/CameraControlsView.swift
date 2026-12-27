// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The camera screen's controls (CameraControl.swift), two taps deep as in Final Cut Camera: a grid of what each is now
// (the shutter, ISO, white balance, focus, exposure compensation, the take's rates and turn, the tools, the settings);
// tapped, its choices open over the bottom of the picture and stay open while values are tapped there.
// The shutter, ISO, white balance and focus change the camera at once, during a take too; the orientation and the
// rate a take plays at count from the next take; the rate it records at opens the camera again, between takes.
// Drawn to Tonalité's style guide (Style.swift): controls of the control height, the open one and the chosen values in
// the one blue, one panel open at a time, one line of help in it.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only (the package also builds for the Mac, for opengate-develop)
import SwiftUI

/// The camera's controls, two-tap as Final Cut Camera's: a grid of what each is now; tapped, one opens its choices over
/// the picture (`CameraControlPanel`), open until the button is tapped again.
public enum ControlPanel: String, Identifiable {
    case shutter, iso, whiteBalance, focus, exposure, take, tools, light
    public var id: String { rawValue }
}

public struct CameraControlsGrid: View {
    @ObservedObject var model: CameraModel
    @Binding var open: ControlPanel?
    /// The settings sheet, or nil where it may not open (a plan runs the screen).
    public var onSettings: (() -> Void)?
    /// Four across (under the picture), or two (beside it, held sideways: smaller, the label over the value).
    public var columns = 4

    public init(model: CameraModel, open: Binding<ControlPanel?>, onSettings: (() -> Void)?, columns: Int = 4) {
        (self.model, self._open, self.onSettings, self.columns) = (model, open, onSettings, columns)
    }

    private var compact: Bool { columns < 4 }

    public var body: some View {
        let cells: [AnyView] = [
            AnyView(cell(.shutter, "Shutter", shutterText)), AnyView(cell(.iso, "ISO", isoText)),
            AnyView(cell(.whiteBalance, "WB", whiteBalanceText)), AnyView(cell(.focus, "Focus", focusText)),
            AnyView(cell(.exposure, "Exposure", String(format: "%+.1f", model.bias))), AnyView(cell(.take, "Take", rateText)),
            AnyView(cell(.tools, "Tools", toolsText)), AnyView(moreButton),
        ]
        let across = max(1, columns)
        VStack(spacing: 6) {
            ForEach(Array(stride(from: 0, to: cells.count, by: across)), id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row..<min(row + across, cells.count), id: \.self) { cells[$0] }
                }
            }
        }
    }

    private var moreButton: some View {
        Button { onSettings?() } label: {
            VStack(spacing: compact ? 0 : 1) {
                Text("More").font(.caption2).foregroundStyle(Color.muted)
                Image(systemName: "gearshape").font(.system(size: compact ? 13 : 16))
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 38 : 44)
        }
        .controlButton()
        .disabled(onSettings == nil || !model.canOpenAgain)
        .accessibilityLabel("Settings")
        .accessibilityHint("Recording, this screen's picture, the developed movie; the camera opens again if they change")
    }

    // MARK: What each is now

    private var c: CameraControls { model.controls }
    private var s: Recorder.Status { model.status }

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
        case .auto: return String(format: "A %.0f", (s.kelvin / 50).rounded() * 50)
        case .kelvin: return "\(c.kelvin)" + (c.tint == 0 ? "" : String(format: " %+d", c.tint))
        }
    }

    private var focusText: String { (c.focus == .auto ? (s.held ? "AF held" : "AF") : String(format: "MF %.2f", s.lensPosition)) }

    private var rateText: String {
        let rate = c.playsAt(model.fps) == model.fps ? "\(model.fps) fps" : "\(model.fps)→\(c.playsAt(model.fps))"
        return model.lens == .main ? rate : "\(model.lens.short) · \(rate)"
    }

    private var toolsText: String {
        guard model.monitoring else { return model.previewMode == .developed && model.waveformsOn ? "wave" : "off" }
        switch model.overlay {
        case .zebras: return "zebras"
        case .falseColour: return "false col."
        case .none: return model.waveformsOn ? "wave" : "off"
        }
    }

    /// A control's name, small, over what it is now; tapped, its choices open (one at a time).
    private func cell(_ p: ControlPanel, _ title: String, _ value: String) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { open = open == p ? nil : p }
        } label: {
            VStack(spacing: compact ? 0 : 1) {
                Text(title).font(.caption2).foregroundStyle(Color.muted)
                Text(value).font(compact ? .footnote.monospacedDigit() : .subheadline.monospacedDigit()).foregroundStyle(Color.fg)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 38 : 44)
        }
        .controlButton(pressed: open == p)
        .accessibilityLabel("\(title), \(value)")
    }
}

/// The choices of one of the camera's controls, shown over the picture; they stay open as values are tapped (the
/// control's button closes them). The take's rates are folded to what they are, unfolded by a tap until one is chosen.
public struct CameraControlPanel: View {
    @ObservedObject var model: CameraModel
    public let panel: ControlPanel
    /// Whether the recording rate may be changed here: not while a plan runs the screen.
    public var canChangeRate: Bool
    /// A new recording rate: the camera is opened again with it.
    public var onRate: (Int) -> Void
    /// Another lens: the camera is opened again with it.
    public var onLens: (CaptureCamera) -> Void
    public var close: () -> Void

    public var body: some View {
        VStack(spacing: 6) { content }
            .padding(12)
            .background(Color.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .contentShape(Rectangle())
            .tint(Color.pick)
    }

    private var c: CameraControls { model.controls }
    private var s: Recorder.Status { model.status }
    /// The folded row open, if one is: its values show under it until one is tapped.
    @State private var fold: String?

    /// A setting folded to its name and value; tapped, its values unfold under it, and fold again once one is chosen.
    private func folded<V: View>(_ id: String, _ title: String, _ value: String, @ViewBuilder _ choices: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { fold = fold == id ? nil : id }
            } label: {
                HStack {
                    Text(title).foregroundStyle(Color.fg2)
                    Spacer()
                    Text(value).monospacedDigit().foregroundStyle(Color.fg)
                    Image(systemName: fold == id ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(Color.muted)
                }
                .font(.subheadline)
                .frame(minHeight: Metrics.control)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if fold == id { choices() }
        }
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
                HStack(spacing: 8) {
                    ForEach(list, id: \.self) { v in
                        Button { pick(v) } label: { Text(label(v)).monospacedDigit() }
                            .chip(pressed: v == chosen)
                            .id(v)
                    }
                }
                .padding(.vertical, 4)
            }
            .onAppear { if let chosen { proxy.scrollTo(chosen, anchor: .center) } }
        }
    }

    /// What the camera reads now, beside what sets it. What a setting does is said over the picture (`CameraNotes`).
    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Color.muted).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
            switch panel {
            case .shutter:
                ChoiceRow(name: "Shutter", all: [ShutterMode.auto, .angle, .speed], chosen: c.shutter,
                          label: { $0 == .auto ? "Auto" : $0 == .angle ? "Angle" : "Speed" }) { m in set { $0.shutter = m } }
                switch c.shutter {
                case .auto:
                    EmptyView()
                case .angle:
                    values(CameraControls.angles, chosen: c.shutterAngle, label: CameraControls.angleLabel) { a in set { $0.shutterAngle = a } }
                    note(String(format: "%@ at %d fps is 1/%.0f s", CameraControls.angleLabel(c.shutterAngle), model.fps,
                                360 * Double(model.fps) / c.shutterAngle))
                case .speed:
                    values(CameraControls.speeds, chosen: c.shutterSpeed, label: { "1/\($0)" }) { v in set { $0.shutterSpeed = v } }
                    note(String(format: "1/%d s at %d fps is %.0f°", c.shutterSpeed, model.fps,
                                360 * Double(model.fps) / Double(c.shutterSpeed)))
                }
            case .iso:
                values([0] + CameraControls.isos, chosen: c.iso, label: { $0 == 0 ? "auto" : "\($0)" }) { v in set { $0.iso = v } }
                if (c.iso > 0) == (c.shutter != .auto) { note(String(format: "The meter is %+.1f stops from its target", s.offset)) }
            case .whiteBalance:
                ChoiceRow(name: "White balance", all: [WhiteBalanceMode.auto, .kelvin], chosen: c.whiteBalance,
                          label: { $0 == .auto ? "Auto" : "Manual" }) { m in set { $0.whiteBalance = m } }
                if c.whiteBalance == .kelvin {
                    values(CameraControls.kelvins, chosen: c.kelvin, label: { "\($0)" }) { k in set { $0.kelvin = k } }
                    HStack {
                        Text("K").font(.subheadline).foregroundStyle(Color.fg2).frame(width: 40, alignment: .leading)
                        Slider(value: Binding(get: { Double(c.kelvin) }, set: { v in set { $0.kelvin = Int((v / 50).rounded()) * 50 } }),
                               in: 2000...10000)
                        Text("\(c.kelvin)").font(.subheadline.monospacedDigit()).frame(width: 52)
                    }
                    HStack {
                        Text("Tint").font(.subheadline).foregroundStyle(Color.fg2).frame(width: 40, alignment: .leading)
                        Slider(value: Binding(get: { Double(c.tint) }, set: { v in set { $0.tint = Int(v.rounded()) } }), in: -150...150)
                        Text(String(format: "%+d", c.tint)).font(.subheadline.monospacedDigit()).frame(width: 52)
                    }
                } else {
                    HStack {
                        note(String(format: "Now %.0f K, tint %+.0f", s.kelvin, s.tint))
                        Button("Hold") { model.holdWhiteBalance() }.chip()
                    }
                }
            case .focus:
                ChoiceRow(name: "Focus", all: [FocusMode.auto, .manual], chosen: c.focus,
                          label: { $0 == .auto ? "Auto" : "Manual" }) { m in set { $0.focus = m } }
                if c.focus == .manual {
                    HStack {
                        Text("near").font(.subheadline).foregroundStyle(Color.fg2)
                        Slider(value: binding(\.lensPosition), in: 0...1)
                        Text("far").font(.subheadline).foregroundStyle(Color.fg2)
                    }
                    note(String(format: "Lens at %.2f", c.lensPosition))
                } else {
                    HStack {
                        Spacer(minLength: 0)
                        Button("Hold here") { set { $0.focus = .manual; $0.lensPosition = s.lensPosition } }.chip()
                    }
                }
            case .take:
                HStack {
                    Text("Lens").font(.subheadline).foregroundStyle(Color.fg2).frame(width: 64, alignment: .leading)
                    values(CaptureCamera.shown, chosen: model.lens, label: { $0.label }) { v in
                        if v != model.lens { onLens(v) }
                    }
                    .disabled(!canChangeRate || !model.canOpenAgain)
                    .opacity(canChangeRate && model.canOpenAgain ? 1 : 0.4)
                }
                .accessibilityIdentifier("camera.lens")
                folded("records", "Records", "\(model.fps) fps") {
                    values(CameraControls.rates, chosen: model.fps, label: { "\($0)" }) { v in
                        if v != model.fps { onRate(v) }
                        fold = nil
                    }
                    .disabled(!canChangeRate || !model.canOpenAgain)
                    .opacity(canChangeRate && model.canOpenAgain ? 1 : 0.4)
                }
                folded("plays", "Plays at", c.playbackFps == 0 ? "as recorded" : "\(c.playbackFps) fps") {
                    values([0] + CameraControls.playbackRates, chosen: c.playbackFps, label: { $0 == 0 ? "same" : "\($0)" }) { v in
                        set { $0.playbackFps = v }
                        fold = nil
                    }
                }
                HStack {
                    Text("Turned").font(.subheadline).foregroundStyle(Color.fg2).frame(width: 64, alignment: .leading)
                    values(CameraControls.orientations, chosen: c.orientation, label: { $0 < 0 ? "as held" : "\($0)°" }) { v in set { $0.orientation = v } }
                }
            case .exposure:
                HStack {
                    Text("Exposure").font(.subheadline).foregroundStyle(Color.fg)
                    Spacer()
                    Text(String(format: "%+.1f EV", model.bias)).font(.subheadline.monospacedDigit()).foregroundStyle(Color.fg2)
                    Button("0") { model.setBias(0) }.chip()
                }
                Slider(value: Binding(get: { model.bias }, set: { model.setBias(($0 * 3).rounded() / 3) }), in: model.biasRange)
            case .light:
                HStack {
                    Text("Light").font(.subheadline).foregroundStyle(Color.fg)
                    Spacer()
                    Button("Off") { set { $0.light = 0 } }.chip(pressed: c.light == 0).identified("camera.light.off")
                    ForEach([Float(0.1), 0.25, 0.5, 1], id: \.self) { v in
                        Button(v == 1 ? "Full" : String(format: "%.0f %%", v * 100)) { setLight(v) }.chip(pressed: c.light == v)
                    }
                }
                HStack {
                    Image(systemName: "flashlight.off.fill").foregroundStyle(Color.fg2)
                    Slider(value: Binding(get: { c.light > 0 ? c.light : Float(level) }, set: { setLight(($0 * 100).rounded() / 100) }), in: 0.01...1)
                        .accessibilityLabel("How bright").identified("camera.light.level")
                    Text(c.light > 0 ? c.lightLabel : "off").font(.subheadline.monospacedDigit()).frame(width: 52)
                }
                if let lightNote { note(lightNote) }
            case .tools:
                EmptyView()  // the camera screen's own (CameraScreen.swift)
            }
    }

    /// How bright the light was last, for the next time it is lit.
    @AppStorage("camera.light") private var level: Double = 0.5

    private func setLight(_ v: Float) {
        level = Double(v)
        set { $0.light = v }
    }

    /// What the light does not do as asked; nil while it does.
    private var lightNote: String? {
        if !s.hasLight { return "This camera has no light." }
        if !s.lightAllowed { return "The phone keeps its light off until it has cooled." }
        if c.light > 0, s.light > 0, s.light < c.light - 0.05 { return String(format: "The phone is warm: it gives %.0f %% now.", s.light * 100) }
        return nil
    }
}

/// What each of the camera's settings does, as they are set now: said over the picture once chosen (`SettingNotes`).
@MainActor enum CameraNotes {
    static func now(_ model: CameraModel) -> [SettingNote] {
        let c = model.controls
        var all: [SettingNote] = []
        switch c.shutter {
        case .auto: break
        case .angle: all.append(.init("shutter.angle.\(c.shutterAngle)", topic: "shutter", "Shutter angle", "a share of the frame’s time; an automatic ISO follows the meter."))
        case .speed: all.append(.init("shutter.speed.\(c.shutterSpeed)", topic: "shutter", "Shutter speed", "never longer than a frame; an automatic ISO follows the meter."))
        }
        if c.iso > 0, c.shutter == .auto { all.append(.init("iso.\(c.iso)", topic: "iso", "ISO", "held; the shutter follows the meter, within a frame’s time.")) }
        all.append(c.whiteBalance == .auto
            ? .init("wb.auto", "White balance", "the camera’s, held for each take as it begins.")
            : .init("wb.\(c.kelvin).\(c.tint)", topic: "wb.manual", "White balance", "held at your temperature and tint until you choose Auto."))
        all.append(c.focus == .manual
            ? .init("focus.manual", "Manual focus", "a tap on the picture still sets where it exposes.")
            : .init("focus.auto", "Auto focus", "tap to focus and expose there, hold to keep both, double-tap for the centre."))
        let plays = c.playsAt(model.fps)
        if plays != model.fps {
            all.append(.init("plays.\(plays)", topic: "plays", "Plays at \(plays) fps", String(
                format: "%.2g× as fast from the next take, without sound; the mosaic keeps the sound.", Double(plays) / Double(model.fps))))
        }
        if c.orientation >= 0 { all.append(.init("turned.\(c.orientation)", topic: "turned", "Turned", "how a player turns the take, from the next one.")) }
        if model.bias != 0 { all.append(.init("bias.\(model.bias)", topic: "bias", "Exposure", "what the automatic shutter or ISO aims at.")) }
        return all + tools(model)
    }

    /// The Tools menu's: what the screen shows to judge the picture by.
    private static func tools(_ model: CameraModel) -> [SettingNote] {
        guard model.monitoring else {
            guard model.previewMode == .developed else {
                return [.init("picture.camera", "The camera’s picture", "the waveform, zebras and false colour are on ours.")]
            }
            return model.waveformsOn ? [.init("waveform.\(model.waveform)", topic: "waveform.recorded", "Waveform", "of what is recorded.")] : []
        }
        var all: [SettingNote] = []
        if model.waveformsOn { all.append(.init("waveform.\(model.waveform)", topic: "waveform", "Waveform", "in stops under the clip, middle grey in green.")) }
        switch model.overlay {
        case .zebras: all.append(.init("zebras", "Zebras", "stripes where the sensor clips, thin ones within half a stop of it."))
        case .falseColour: all.append(.init("falseColour", "False colour", "red is clipped, green middle grey, purple noise."))
        default: break
        }
        if model.look == .rendered { all.append(.init("look.final", "Final", "about a finished picture, on this screen; the recording keeps the sensor’s.")) }
        return all
    }
}
#endif
#endif
