// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The look: Tonalité's style guide (LeoSavard/tonality-editor, docs/STYLE.md), as Tonalité for iPhone builds it in
// SwiftUI (LeoSavard/tonalite-ios, App/Tonalite/Style.swift, from which these tokens are taken), so that the camera
// looks and behaves like the editors. Neutral greys with no tint and a mid-grey around the picture (a tinted or very
// dark surround changes how the eye reads white balance and contrast), one soft blue for what is selected, and no
// other saturated colour but the warnings, the errors and the recording mark; one size per kind of control (36
// points, 44 to touch); rounded rectangles for controls, round only for marks; nothing smaller than 12 points.

import SwiftUI

extension Color {
    /// Around the picture; pages.
    static let ground = Color(hex: 0x3A3A3A)
    /// Bars, sheets, cards.
    static let panel = Color(hex: 0x444444)
    /// A control's fill; a slider's track.
    static let raised = Color(hex: 0x333333)
    /// A control's border; separators.
    static let line = Color(hex: 0x5A5A5A)
    /// Text and icons.
    static let fg = Color(hex: 0xEEEEEE)
    /// Secondary text, idle icons.
    static let fg2 = Color(hex: 0xC8C8C8)
    /// Hints, units.
    static let muted = Color(hex: 0xB4B4B4)
    /// The selected thing's border, text or indicator.
    static let pick = Color(hex: 0x8FB3E8)
    /// The selected control's fill.
    static let pickGround = Color(hex: 0x2F3F55)
    /// Errors; the recording mark.
    static let danger = Color(hex: 0xFF9DA2)
    /// Half done, not failed: a take stopped short, a held setting the camera could not keep.
    static let warning = Color(hex: 0xF1C21B)

    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

enum Metrics {
    /// The visible height of every button, chip and choice; an icon button is a square of it. Touch reaches 44.
    static let control: CGFloat = 36
    /// One slider row: its 20-point label line and its track.
    static let slider: CGFloat = 56
    static let icon: CGFloat = 18
    static let controlRadius: CGFloat = 8
    static let cardRadius: CGFloat = 10
}

/// A button of the control height (Tonalité's Button and Chip). `quiet` in a bar; `panel` on a sheet; `overPicture`
/// on the picture, letting it through; `primary` the one strong action on a screen.
struct ControlButtonStyle: ButtonStyle {
    enum Tone { case quiet, panel, overPicture, primary }
    var tone: Tone = .panel
    var pressed = false
    var chip = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(tone == .primary ? .subheadline.weight(.medium) : .subheadline)
            .lineLimit(1)
            .fixedSize(horizontal: chip, vertical: false)
            .padding(.horizontal, chip ? 12 : 0)
            .foregroundStyle(Color.fg)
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
                    case .primary: shape.fill(Color.pickGround).strokeBorder(Color.pick, lineWidth: 1)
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
    func controlButton(_ tone: ControlButtonStyle.Tone = .panel, pressed: Bool = false) -> some View {
        buttonStyle(ControlButtonStyle(tone: tone, pressed: pressed))
    }

    /// Tonalité's Chip: a word button, pressed (a toggle) or chosen (one of several).
    func chip(_ tone: ControlButtonStyle.Tone = .panel, pressed: Bool = false) -> some View {
        buttonStyle(ControlButtonStyle(tone: tone, pressed: pressed, chip: true))
    }

    /// A list on the guide's greys: the page `ground`, its rows `panel`, the blue for what is chosen.
    func neutralList() -> some View {
        scrollContentBackground(.hidden).background(Color.ground)
    }

    /// Something shown over the picture: on `ground` at 55 % with a blur behind it, so that it reads over any picture.
    func overPicture() -> some View {
        padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.ground.opacity(0.55), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
    }
}
