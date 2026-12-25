// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Channels (tonality-editor, web/src/lib/ui/sections/ChannelsSection.svelte; the owner, 2026-12-24), in Effects: a column
// for each channel of the photo, holding the block that feeds it. A tap turns a block off or on; dragged to another
// column, it trades places with the block there. A RAW whose camera is known can have it done on its photosites instead
// of the finished picture. Under them, what shows where alpha makes the photo transparent: a colour, or nothing.

import Develop
import SwiftUI

struct ChannelsPanel: View {
    let model: EditorModel
    /// The block being dragged: its column, how far it has gone, and the column under the finger.
    @State private var drag: (from: Channel, by: CGSize, over: Channel)?

    private var channels: Channels { model.recipe.channels ?? Channels() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { g in
                HStack(spacing: 4) {
                    ForEach(Channels.columns, id: \.self) { column(for: $0, across: g.size.width) }
                }
            }
            .frame(height: Metrics.control + 32)
            .padding(.top, 6)
            HStack(spacing: 0) {
                Caption(text: channels.sentence.isEmpty ? "Every channel in its own place" : channels.sentence.joined(separator: ", "))
                    .accessibilityIdentifier("channels.sentence")
                InfoButton(term: "channel-swap", label: "Channels")
                Spacer(minLength: 8)
                // The whole tool as it was before it was touched: the blocks, the stage and the background.
                Button("Reset") { choose { $0 = Channels() } }
                    .chip()
                    .disabled(channels.isAtRest)
                    .accessibilityLabel("Reset channels")
                    .accessibilityIdentifier("channels.reset")
            }
            .padding(.vertical, 4)
            if model.knowsPhotosites {
                Wrap {
                    stageButton("Finished picture", .picture)
                    stageButton("Photosites", .photosites)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Where the channels change places")
                Caption(text: "Finished picture: after every other tool. Photosites: what the sensor recorded, before the light and colour tools.")
                    .padding(.vertical, 4)
            }
            SectionLabel(text: "Background")
            Wrap {
                fillButton("Colour", on: true)
                fillButton("No fill", on: false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Background")
            if channels.fill {
                ColorWheel(model: model, wheel: \.backdropWheel, name: "Background")
                    .frame(maxWidth: 160)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                ToneSlider(
                    label: "Luminance", accessibilityName: "Background luminance",
                    value: Binding(get: { channels.background.luminance }, set: { v in set { $0.background.luminance = v } }),
                    range: 0...100, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
                Caption(text: "Shows where Alpha makes the photo transparent.")
            } else {
                Caption(text: "Transparent where Alpha is: kept in a TIFF, black in a JPEG and in Photos.")
                    .padding(.top, 4)
            }
        }
    }

    // MARK: The columns

    private func column(for column: Channel, across width: CGFloat) -> some View {
        let block = channels[column], off = channels.off.contains(block)
        let held = drag?.from == column, target = drag?.over == column
        let shape = RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
        return VStack(spacing: 4) {
            Text(column.label).font(.caption).foregroundStyle(Color.fg2)
            BlockFace(channel: block, off: off)
                .offset(held ? drag?.by ?? .zero : .zero)
                .onTapGesture { choose { $0.toggle(block) } }
                // Up and down is the sheet's to scroll until the block has moved; then the finger holds it.
                .gesture(
                    DragGesture(minimumDistance: 8, coordinateSpace: .global)
                        .onChanged { v in
                            let step = width / CGFloat(Channels.columns.count)
                            let from = Channels.columns.firstIndex(of: column) ?? 0
                            let to = from + Int((v.translation.width / step).rounded())
                            drag = (column, v.translation, Channels.columns[min(max(to, 0), Channels.columns.count - 1)])
                        }
                        .onEnded { _ in
                            let over = drag?.over ?? column
                            withAnimation(.easeOut(duration: 0.18)) { drag = nil }
                            if over != column { choose { $0.trade(column, over) } }
                        })
                .accessibilityElement()
                .accessibilityAddTraits(off ? .isButton : [.isButton, .isSelected])
                .accessibilityLabel("\(block.label) block, in \(column.label)’s column")
                .accessibilityValue(off ? "Off" : "On")
                .accessibilityAction { choose { $0.toggle(block) } }
                .accessibilityAction(named: "Move left") { move(column, by: -1) }
                .accessibilityAction(named: "Move right") { move(column, by: 1) }
                .accessibilityIdentifier("channels.block.\(column.rawValue)")
        }
        .padding(4)
        .frame(maxWidth: .infinity)
        .background(target ? Color.pickGround : .clear, in: shape)
        .overlay(shape.strokeBorder(target ? Color.pick : Color.line, lineWidth: 1))
        .zIndex(held ? 1 : 0)
    }

    private func move(_ column: Channel, by step: Int) {
        guard let i = Channels.columns.firstIndex(of: column), Channels.columns.indices.contains(i + step) else { return }
        choose { $0.trade(column, Channels.columns[i + step]) }
    }

    // MARK: Choices

    private func stageButton(_ label: String, _ stage: ChannelStage) -> some View {
        Button(label) { choose { $0.stage = stage } }
            .chip(pressed: channels.stage == stage)
            .accessibilityAddTraits(channels.stage == stage ? .isSelected : [])
            .accessibilityIdentifier("channels.stage.\(stage.rawValue)")
    }

    private func fillButton(_ label: String, on: Bool) -> some View {
        Button(label) { choose { $0.fill = on } }
            .chip(pressed: channels.fill == on)
            .accessibilityAddTraits(channels.fill == on ? .isSelected : [])
            .accessibilityIdentifier(on ? "channels.fill.colour" : "channels.fill.none")
    }

    /// The tool at rest is no field, so the edit reads as one made before it existed.
    private func set(_ change: (inout Channels) -> Void) {
        var next = channels
        change(&next)
        model.recipe.channels = next.isAtRest ? nil : next
    }

    private func choose(_ change: (inout Channels) -> Void) {
        set(change)
        model.commit()
    }
}

/// A block: a squircle with its channel's name, and a mark in the channel's own colour, the only thing here that isn't
/// grey. Turned off, it is hollow and struck through.
private struct BlockFace: View {
    let channel: Channel
    let off: Bool

    private var mark: Color {
        switch channel {
        case .alpha: Color(hex: 0xC8C8C8)
        case .green: Color(hex: 0x4CAF50)
        case .red: Color(hex: 0xE54848)
        case .blue: Color(hex: 0x4A86E8)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
        HStack(spacing: 5) {
            Circle().fill(mark).frame(width: 8, height: 8).opacity(off ? 0.4 : 1)
            Text(channel.label).font(.subheadline).strikethrough(off).foregroundStyle(off ? Color.muted : Color.fg)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: Metrics.control)
        .background(off ? Color.clear : Color.raised, in: shape)
        .overlay(shape.strokeBorder(Color.line, style: StrokeStyle(lineWidth: 1, dash: off ? [4, 3] : [])))
        .contentShape(shape)
    }
}

private extension EditRecipe {
    /// The background as the grading wheels' wheel reads and writes one (`ColorWheel`).
    var backdropWheel: GradeWheel {
        get {
            let b = (channels ?? Channels()).background
            return GradeWheel(hue: b.hue, saturation: b.saturation, luminance: b.luminance)
        }
        set {
            var c = channels ?? Channels()
            c.background = Backdrop(hue: newValue.hue, saturation: newValue.saturation, luminance: newValue.luminance)
                .picked(over: c.background)
            channels = c.isAtRest ? nil : c
        }
    }
}
