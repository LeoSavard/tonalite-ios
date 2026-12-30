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
    /// A clip chosen on the timeline, with the brackets that trim it (the owner, 2026-12-16: "its outline yellow").
    static let trim = Color(hex: 0xF1C21B)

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
    /// The photo editor's bar on its side with no tool open: its buttons one over the other.
    static let sideBar: CGFloat = 48
    static let icon: CGFloat = 18
    static let controlRadius: CGFloat = 8
    static let cardRadius: CGFloat = 10
    /// Thumbnails, and marks as small.
    static let photoRadius: CGFloat = 6
    /// A word's own ground: a badge, a field's.
    static let badgeRadius: CGFloat = 4
}

/// A button of the control height. `quiet` in a bar; `panel` on a sheet; `overPhoto` on the photo, letting it through;
/// `primary` the one strong action on a screen (web/src/lib/ui/kit/Button.svelte's variants).
/// `chip` is Tonalité's Chip (web/src/lib/ui/kit/Chip.svelte): a word, 12 points either side, on one line.
struct ControlButtonStyle: ButtonStyle {
    enum Tone { case quiet, panel, overPhoto, primary }
    var tone: Tone = .panel
    var pressed = false
    var chip = false
    /// Alone in a list's row, all of which takes the tap, as iOS's own does: a chip there answered on the chip only, and its
    /// element is the row (the walk, 2026-12-25).
    var row = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(tone == .primary ? .subheadline.weight(.medium) : .subheadline)
            .labelStyle(TonaliteIconLabelStyle())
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
                    case .overPhoto: shape.fill(Color.ground.opacity(0.55)).background(.ultraThinMaterial, in: shape)
                    // White is what to press, the blue only what is chosen (the owner, 2026-12-25).
                    case .primary: shape.fill(Color.fg)
                    }
                }
            }
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(maxWidth: row ? .infinity : nil, alignment: .leading)
            .contentShape(Rectangle().inset(by: -4))  // the 44-point target around a 36-point control
    }
}

/// An icon at the guide's size, its title kept as its name (what VoiceOver says, rather than the symbol's own name).
struct TonaliteIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration)
            .labelStyle(.iconOnly)
            .font(.system(size: Metrics.icon, weight: .regular))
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

    /// Tonalité's Chip: a word button, pressed (a toggle) or checked (one of several).
    func chip(_ tone: ControlButtonStyle.Tone = .panel, pressed: Bool = false) -> some View {
        buttonStyle(ControlButtonStyle(tone: tone, pressed: pressed, chip: true))
    }
}

/// A page's or a sheet's main action, as wide as its place and 44 points tall: white; `quiet`, outlined, beside one.
struct WideButton: View {
    let title: String
    let systemImage: String
    var quiet = false
    let action: () -> Void

    init(_ title: String, systemImage: String, quiet: Bool = false, action: @escaping () -> Void) {
        (self.title, self.systemImage, self.quiet, self.action) = (title, systemImage, quiet, action)
    }

    var body: some View {
        Button(action: action) { WideButtonLabel(title: title, systemImage: systemImage, quiet: quiet) }.buttonStyle(.plain)
    }
}

/// `WideButton`'s look, for a link that is one.
struct WideButtonLabel: View {
    let title: String
    let systemImage: String
    var quiet = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(quiet ? Color.fg : Color.ground)
            .background { shape.fill(quiet ? Color.clear : Color.fg).strokeBorder(quiet ? Color.line : Color.clear, lineWidth: 1) }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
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
    /// How many side by side, where all of them would not fit with their names whole; nil, all.
    var across: Int?
    let pick: (Value) -> Void

    var body: some View {
        let across = max(1, across ?? all.count)
        VStack(spacing: 6) {
            ForEach(Array(stride(from: 0, to: all.count, by: across)), id: \.self) { first in
                HStack(spacing: 6) {
                    ForEach(all[first..<min(first + across, all.count)], id: \.self) { v in
                        Button { pick(v) } label: { Text(label(v)).minimumScaleFactor(0.8).padding(.horizontal, 4).frame(maxWidth: .infinity) }
                            .controlButton(pressed: v == chosen)
                            .accessibilityAddTraits(v == chosen ? .isSelected : [])
                            .identified(id?(v) ?? name + "." + label(v))
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

/// Tonalité's `flex flex-wrap`: its views side by side, at their own widths, onto the next line when the row is full.
struct Wrap: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(i)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.items.isEmpty }
    }
}
