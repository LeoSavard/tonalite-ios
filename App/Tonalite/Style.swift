// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The look: Tonalité's style guide (LeoSavard/tonality-editor, docs/STYLE.md), so the two editors look alike. Neutral
// greys with no tint and a mid-grey around the photo (a tinted or very dark surround changes how the eye reads white
// balance and contrast), one soft blue for what is selected, one size per kind of control, rounded rectangles.
// The typeface is the system's: IBM Plex, the web editor's, is under the OFL, which this app's licence rules leave out.

import SwiftUI

extension Color {
    /// Around the photo; pages.
    static let ground = Color(hex: 0x3A3A3A)
    /// Bars, sheets, cards.
    static let panel = Color(hex: 0x444444)
    /// The tool strip, darker than the rest.
    static let strip = Color(hex: 0x262626)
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
    static let danger = Color(hex: 0xFF9DA2)
    /// Half done, not failed.
    static let warning = Color(hex: 0xF1C21B)

    init(hex: UInt32) {
        self.init(
            .sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

enum Metrics {
    /// The visible height of every button, chip and tab; an icon button is a square of it. Touch targets reach 44.
    static let control: CGFloat = 36
    /// One slider row: its 20-point label line and its track.
    static let slider: CGFloat = 56
    /// The top bar, under the safe area.
    static let bar: CGFloat = 48
    /// The tool strip, over the safe area; each group is `stripItem` wide.
    static let strip: CGFloat = 60
    static let stripItem: CGFloat = 64
    static let icon: CGFloat = 18
    static let controlRadius: CGFloat = 8
    static let cardRadius: CGFloat = 10
}

/// A button of the control height. `quiet` in a bar; `panel` on a sheet; `overPhoto` on the photo, letting it through.
struct ControlButtonStyle: ButtonStyle {
    enum Tone { case quiet, panel, overPhoto }
    var tone: Tone = .panel
    var pressed = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .labelStyle(TonaliteIconLabelStyle())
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
                    case .overPhoto: shape.fill(Color.ground.opacity(0.55)).background(.ultraThinMaterial, in: shape)
                    }
                }
            }
            .contentShape(Rectangle().inset(by: -4))  // the 44-point target around a 36-point control
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// An icon at the guide's size; with a title, the word beside it.
struct TonaliteIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon.font(.system(size: Metrics.icon, weight: .regular))
    }
}

/// A word button of the control height: the icon and its word.
struct WordLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: Metrics.icon))
            configuration.title
        }
        .padding(.horizontal, 12)
    }
}

extension View {
    func controlButton(_ tone: ControlButtonStyle.Tone = .panel, pressed: Bool = false) -> some View {
        buttonStyle(ControlButtonStyle(tone: tone, pressed: pressed))
    }
}
