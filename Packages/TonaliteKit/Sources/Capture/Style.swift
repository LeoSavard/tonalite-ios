// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The look: Tonalité's style guide (LeoSavard/tonality-editor, docs/STYLE.md), as Tonalité for iPhone builds it in
// SwiftUI (LeoSavard/tonalite-ios, App/Tonalite/Style.swift, from which these tokens are taken), so that the camera
// looks and behaves like the editors. Neutral greys with no tint and a mid-grey around the picture (a tinted or very
// dark surround changes how the eye reads white balance and contrast), one soft blue for what is selected, and no
// other saturated colour but the warnings, the errors and the recording mark; one size per kind of control (36
// points, 44 to touch); rounded rectangles for controls, round only for marks; nothing smaller than 12 points.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only (the package also builds for the Mac, for opengate-develop)
import SwiftUI

extension Color {
    /// Around the picture; pages.
    public static let ground = Color(hex: 0x3A3A3A)
    /// Bars, sheets, cards.
    public static let panel = Color(hex: 0x444444)
    /// A control's fill; a slider's track.
    public static let raised = Color(hex: 0x333333)
    /// A control's border; separators.
    public static let line = Color(hex: 0x5A5A5A)
    /// Text and icons.
    public static let fg = Color(hex: 0xEEEEEE)
    /// Secondary text, idle icons.
    public static let fg2 = Color(hex: 0xC8C8C8)
    /// Hints, units.
    public static let muted = Color(hex: 0xB4B4B4)
    /// The selected thing's border, text or indicator.
    public static let pick = Color(hex: 0x8FB3E8)
    /// The selected control's fill.
    public static let pickGround = Color(hex: 0x2F3F55)
    /// Errors; the recording mark.
    public static let danger = Color(hex: 0xFF9DA2)
    /// Half done, not failed: a take stopped short, a held setting the camera could not keep.
    public static let warning = Color(hex: 0xF1C21B)

    public init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

public enum Metrics {
    /// The visible height of every button, chip and choice; an icon button is a square of it. Touch reaches 44.
    public static let control: CGFloat = 36
    /// One slider row: its 20-point label line and its track.
    public static let slider: CGFloat = 56
    public static let icon: CGFloat = 18
    public static let controlRadius: CGFloat = 8
    public static let cardRadius: CGFloat = 10
    /// Thumbnails, and marks as small.
    public static let photoRadius: CGFloat = 6
    /// A word's own ground: a badge, a field's.
    public static let badgeRadius: CGFloat = 4
}

/// A button of the control height (Tonalité's Button and Chip). `quiet` in a bar; `panel` on a sheet; `overPicture`
/// on the picture, letting it through; `primary` the one strong action on a screen.
public struct ControlButtonStyle: ButtonStyle {
    public enum Tone { case quiet, panel, overPicture, primary }
    public var tone: Tone = .panel
    public var pressed = false
    public var chip = false
    @Environment(\.isEnabled) private var isEnabled

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(tone == .primary ? .subheadline.weight(.medium) : .subheadline)
            .lineLimit(1)
            .fixedSize(horizontal: chip, vertical: false)
            .padding(.horizontal, chip ? 12 : 0)
            .foregroundStyle(tone == .primary && !pressed ? Color.ground : Color.fg)
            .frame(minWidth: Metrics.control, minHeight: Metrics.control)
            .background {
                let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                if pressed {
                    shape.fill(Color.pickGround).strokeBorder(Color.pick, lineWidth: 1)
                } else {
                    switch tone {
                    case .quiet: Color.clear
                    case .panel: shape.fill(Color.raised).strokeBorder(Color.line, lineWidth: 1)
                    case .overPicture: shape.fill(Color.ground.opacity(0.55)).background(.ultraThinMaterial, in: shape)
                    // White is what to press, the blue only what is chosen (the owner, 2026-12-25).
                    case .primary: shape.fill(Color.fg)
                    }
                }
            }
            .contentShape(Rectangle().inset(by: -4))  // the 44-point target around a 36-point control
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

extension View {
    public func controlButton(_ tone: ControlButtonStyle.Tone = .panel, pressed: Bool = false) -> some View {
        buttonStyle(ControlButtonStyle(tone: tone, pressed: pressed))
    }

    /// Tonalité's Chip: a word button, pressed (a toggle) or chosen (one of several).
    public func chip(_ tone: ControlButtonStyle.Tone = .panel, pressed: Bool = false) -> some View {
        buttonStyle(ControlButtonStyle(tone: tone, pressed: pressed, chip: true))
    }

    /// A list on the guide's greys: the page `ground`, its rows `panel`, the blue for what is chosen.
    public func neutralList() -> some View {
        scrollContentBackground(.hidden).background(Color.ground)
    }

    /// Something shown over the picture: on `ground` at 55 % with a blur behind it, so that it reads over any picture.
    public func overPicture() -> some View {
        padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.ground.opacity(0.55), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
    }
}

/// One of a few, always one: equal chips side by side, the lit one in the one blue (docs/STYLE.md, "Selected, or on"), as
/// every chosen thing is. In the place of iOS's segmented control, whose chosen part is a grey among greys.
struct ChoiceRow<Value: Hashable>: View {
    let name: String
    let all: [Value]
    let chosen: Value
    let label: (Value) -> String
    var id: ((Value) -> String)?
    let pick: (Value) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(all, id: \.self) { v in
                Button { pick(v) } label: { Text(label(v)).minimumScaleFactor(0.8).padding(.horizontal, 4).frame(maxWidth: .infinity) }
                    .controlButton(pressed: v == chosen)
                    .accessibilityAddTraits(v == chosen ? .isSelected : [])
                    .identified(id?(v) ?? name + "." + label(v))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

/// A control's identifier, and the same name behind it while the app records how it is used (Settings → Usage recording;
/// the app's UsageLog.swift reads it): an empty view whose layer has the name.
struct Identified: ViewModifier {
    let id: String
    @AppStorage("usage.record") private var recording = false

    func body(content: Content) -> some View {
        content.accessibilityIdentifier(id).background { if recording { Mark(id: id).accessibilityHidden(true) } }
    }

    private struct Mark: UIViewRepresentable {
        let id: String

        func makeUIView(context: Context) -> UIView {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.isAccessibilityElement = false
            return v
        }

        func updateUIView(_ v: UIView, context: Context) { v.layer.name = "usage:" + id }
    }
}

extension View {
    func identified(_ id: String) -> some View { modifier(Identified(id: id)) }
}
#endif
#endif
