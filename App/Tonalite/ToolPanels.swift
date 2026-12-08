// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The open tool's controls: a column of sliders for most, and the panels that are more than sliders, as Tonalité draws
// them (tonality-editor, web/src/lib/ui: TonePad, CurveEditor, ColorMixer, ColorWheel and the sections).

import ColorScience
import Develop
import SwiftUI

struct ToolPanel: View {
    let model: EditorModel
    let tool: Tool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch tool {
            case .rendering: RenderingPanel(model: model)
            case .curve: CurvePanel(model: model)
            case .mixer: MixerPanel(model: model)
            case .grading: GradingPanel(model: model)
            case .history: HistoryPanel(model: model)
            case .light, .whiteBalance:
                if tool == .light, model.carriesToneMap { CameraToneMapRow(model: model) }
                ForEach(tool.sliders(developed: model.isDeveloped)) { SliderRow(model: model, adjustment: $0) }
            }
        }
    }
}

/// Apple's ProRAW carries the tone map the iPhone made for it: on for a new photo, saved with each one (the owner's
/// choice, 2026-12-08), as the web's Light section offers it (web/src/lib/ui/sections/LightSection.svelte).
private struct CameraToneMapRow: View {
    let model: EditorModel

    var body: some View {
        Wrap {
            Text("ProRAW tone map").font(.subheadline).foregroundStyle(Color.fg2)
            ForEach([false, true], id: \.self) { on in
                Button(on ? "On" : "Off") { model.setCameraToneMap(on) }
                    .chip(pressed: model.cameraToneMap == on)
                    .accessibilityAddTraits(model.cameraToneMap == on ? .isSelected : [])
                    .accessibilityIdentifier(on ? "toneMap.on" : "toneMap.off")
            }
            InfoButton(term: "camera-tone-map", label: "ProRAW tone map")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("ProRAW tone map")
        .padding(.vertical, 6)
    }
}

/// One of the recipe's numbers on a Tonalité slider.
struct SliderRow: View {
    let model: EditorModel
    let adjustment: Adjustment
    var disabled = false

    var body: some View {
        @Bindable var model = model
        let a = adjustment
        let value = Binding(
            get: { a.get(model.recipe, model.asShot) },
            set: { a.set($0, &model.recipe, model.asShot) })
        ToneSlider(
            label: LocalizedStringKey(a.label), accessibilityName: a.spoken ?? a.label, value: value, range: a.range,
            step: a.step, defaultValue: a.defaultValue(model.asShot), bipolar: a.bipolar,
            gradient: a.gradient, format: a.format, onCommit: model.commit)
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1)
    }
}

private struct Caption: View {
    let text: String
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(Color.fg2).fixedSize(horizontal: false, vertical: true)
    }
}

private struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.caption.weight(.medium)).tracking(0.6).foregroundStyle(Color.muted)
            .padding(.top, 8).padding(.bottom, 2)
    }
}

// MARK: Tone rendering

/// The pad that chooses the math of the tone stage: X where the curves act (each pixel's brightness, colour ratios
/// kept → red, green and blue apart, hue held), Y where bright colours go (keep their colour → toward white).
struct RenderingPanel: View {
    let model: EditorModel

    var body: some View {
        let developed = model.isDeveloped
        if developed {
            Caption(text: "A JPEG, HEIC or other developed file keeps the tones it was given. Tone rendering is for RAW files.")
                .padding(.top, 4)
        } else {
            raw
        }
    }

    private var raw: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                TonePad(model: model)
                    .frame(maxWidth: 260)
                    .fittingSheet()
                VStack(alignment: .leading, spacing: 8) {
                    axis("X", model.recipe.perChannel)
                    axis("Y", model.recipe.toWhite)
                }
                .frame(width: 64, alignment: .leading)
            }
            SliderRow(model: model, adjustment: .gamutMap)
        }
        .padding(.top, 4)
    }

    private func axis(_ name: String, _ v: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(Color.fg2)
            Text("\(Int(v.rounded()))").font(.body.monospacedDigit()).foregroundStyle(Color.fg)
        }
    }
}

struct TonePad: View {
    let model: EditorModel
    @State private var dragging = false

    var body: some View {
        @Bindable var model = model
        GeometryReader { g in
            let side = g.size.width
            let x = model.recipe.perChannel / 100, y = model.recipe.toWhite / 100
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.ground)
                Canvas { context, size in
                    for i in 1...9 {
                        let v = Double(i) / 10
                        var path = Path()
                        path.move(to: CGPoint(x: v * size.width, y: 0))
                        path.addLine(to: CGPoint(x: v * size.width, y: size.height))
                        path.move(to: CGPoint(x: 0, y: v * size.height))
                        path.addLine(to: CGPoint(x: size.width, y: v * size.height))
                        context.stroke(path, with: .color(Color.line), lineWidth: i == 5 ? 1 : 0.5)
                    }
                    // Where a new photo starts: the cameras' average.
                    let start = CGRect(x: 0.5 * size.width - 5, y: 0.25 * size.height - 5, width: 10, height: 10)
                    context.stroke(Path(ellipseIn: start), with: .color(Color.fg2), lineWidth: 1.2)
                }
                Text("↑ To white").font(.caption2).foregroundStyle(Color.fg2).padding(6)
                Text("Brightness").font(.caption2).foregroundStyle(Color.fg2).padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                Text("Channels →").font(.caption2).foregroundStyle(Color.fg2).padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                Circle()
                    .fill(Color.pick)
                    .stroke(Color.white, lineWidth: 2)
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .position(x: x * side, y: (1 - y) * side)
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        dragging = true
                        let nx = (v.location.x / side * 100).rounded(), ny = ((1 - v.location.y / side) * 100).rounded()
                        let cx = min(max(nx, 0), 100), cy = min(max(ny, 0), 100)
                        if cx != model.recipe.perChannel { model.recipe.perChannel = cx }
                        if cy != model.recipe.toWhite { model.recipe.toWhite = cy }
                    }
                    .onEnded { _ in
                        dragging = false
                        model.commit()
                    })
        }
        .aspectRatio(1, contentMode: .fit)
        .sensoryFeedback(.selection, trigger: dragging)
        .accessibilityElement()
        .accessibilityLabel("Tone rendering: X where the curves act, Y where bright colours go")
        .accessibilityValue("X \(Int(model.recipe.perChannel)), Y \(Int(model.recipe.toWhite))")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 : -1.0
            model.recipe.perChannel = min(max(model.recipe.perChannel + step, 0), 100)
            model.commit()
        }
    }
}

// MARK: Curve

/// The tone curve over display-encoded values. The line drawn is the curve the develop step uses (a monotone cubic).
/// Tap empty space to add a point; drag a point; double-tap a point to remove it.
struct CurvePanel: View {
    let model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CurveEditor(model: model)
                .frame(maxWidth: 320)
                .fittingSheet()
                .frame(maxWidth: .infinity)
            HStack {
                Caption(text: "Tap to add a point, drag to move it, double-tap to remove it.")
                Spacer()
                Button("Reset") {
                    model.recipe.curve = CurvePoint.identity
                    model.commit()
                }
                .chip()
                .disabled(model.recipe.curve == CurvePoint.identity)
            }
        }
        .padding(.top, 4)
    }
}

struct CurveEditor: View {
    let model: EditorModel
    @State private var dragging: Int?
    @State private var lastTap: (index: Int, at: Date)?
    private let margin: CGFloat = 10

    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 2 * margin, h = g.size.height - 2 * margin
            let points = model.recipe.curve
            let toView = { (p: CurvePoint) in CGPoint(x: margin + p.x * w, y: margin + (1 - p.y) * h) }
            Canvas { context, _ in
                var grid = Path()
                grid.addRect(CGRect(x: margin, y: margin, width: w, height: h))
                for v in [0.25, 0.5, 0.75] {
                    grid.move(to: toView(CurvePoint(v, 0)))
                    grid.addLine(to: toView(CurvePoint(v, 1)))
                    grid.move(to: toView(CurvePoint(0, v)))
                    grid.addLine(to: toView(CurvePoint(1, v)))
                }
                context.stroke(grid, with: .color(Color(hex: 0x393939)), lineWidth: 1)
                var diagonal = Path()
                diagonal.move(to: toView(CurvePoint(0, 0)))
                diagonal.addLine(to: toView(CurvePoint(1, 1)))
                context.stroke(diagonal, with: .color(Color(hex: 0x393939)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                if let spline = MonotoneCubic(points) {
                    var line = Path()
                    for i in 0...96 {
                        let x = Double(i) / 96
                        let p = toView(CurvePoint(x, min(max(spline.value(x), 0), 1)))
                        if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
                    }
                    context.stroke(line, with: .color(Color(hex: 0xF4F4F4)), lineWidth: 2)
                }
                for p in points {
                    let c = toView(p)
                    let dot = Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
                    context.fill(dot, with: .color(Color(hex: 0x161616)))
                    context.stroke(dot, with: .color(Color(hex: 0xF4F4F4)), lineWidth: 2)
                }
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.ground))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let x = min(max((v.location.x - margin) / w, 0), 1)
                        let y = min(max(1 - (v.location.y - margin) / h, 0), 1)
                        if dragging == nil { begin(at: v.startLocation, x: x, y: y, w: w, h: h, toView: toView) }
                        guard let i = dragging else { return }
                        var next = model.recipe.curve
                        let endpoint = i == 0 || i == next.count - 1
                        let lo = i == 0 ? 0 : next[i - 1].x + 0.01
                        let hi = i == next.count - 1 ? 1 : next[i + 1].x - 0.01
                        next[i] = CurvePoint(endpoint ? next[i].x : min(max(x, lo), hi), y)
                        model.recipe.curve = next
                    }
                    .onEnded { _ in
                        if dragging != nil { model.commit() }
                        dragging = nil
                    })
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Tone curve with \(model.recipe.curve.count) points")
    }

    /// A touch: on a point, take it (a second tap soon after removes it); elsewhere, add one there.
    private func begin(
        at location: CGPoint, x: Double, y: Double, w: Double, h: Double, toView: (CurvePoint) -> CGPoint
    ) {
        let points = model.recipe.curve
        let hit = points.indices.first { i in
            let p = toView(points[i])
            return hypot(p.x - location.x, p.y - location.y) < 22
        }
        if let hit {
            if let last = lastTap, last.index == hit, Date().timeIntervalSince(last.at) < 0.32,
                hit > 0, hit < points.count - 1
            {
                model.recipe.curve.remove(at: hit)
                model.commit()
                lastTap = nil
                dragging = -1
                return
            }
            lastTap = (hit, Date())
            dragging = hit
            return
        }
        let next = (points + [CurvePoint(x, y)]).sorted { $0.x < $1.x }
        model.recipe.curve = next
        dragging = next.firstIndex { $0.x == x && $0.y == y }
    }
}

// MARK: Mixer

struct MixerPanel: View {
    let model: EditorModel
    @State private var selected = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: "All colours")
            SliderRow(model: model, adjustment: .saturation)
            SliderRow(model: model, adjustment: .vibrance)
            SectionLabel(text: "Colour band")
            HStack(spacing: 4) {
                ForEach(0..<8, id: \.self) { i in
                    let edited = !model.recipe.mixer.bands[i].isZero
                    Button {
                        selected = i
                    } label: {
                        Circle()
                            .fill(MixerBands.swatches[i])
                            .padding(6)
                            .overlay(alignment: .topTrailing) {
                                if edited { Circle().fill(Color.fg).frame(width: 7, height: 7).padding(4) }
                            }
                            .overlay { if selected == i { Circle().stroke(Color.fg, lineWidth: 2) } }
                            .frame(maxWidth: 44)
                            .aspectRatio(1, contentMode: .fit)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(MixerBands.names[i])
                    .accessibilityAddTraits(selected == i ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            let name = MixerBands.names[selected]
            Group {
                SliderRow(model: model, adjustment: .band(selected, \.hue, name: name))
                SliderRow(model: model, adjustment: .band(selected, \.saturation, name: name))
                SliderRow(model: model, adjustment: .band(selected, \.luminance, name: name))
            }
            .id(selected)
        }
    }
}

// MARK: Colour grading

/// The shadows, midtones and highlights each pushed toward a colour, and one wheel for all of it. A wheel's colour
/// moves only colour and its luminance only lightness (the grade runs in OKLab).
struct GradingPanel: View {
    let model: EditorModel
    private static let grading: WritableKeyPath<EditRecipe, ColorGrading> = \.grading
    private static let wheels: [(WritableKeyPath<ColorGrading, GradeWheel>, String)] = [
        (\.shadows, "Shadows"), (\.midtones, "Midtones"), (\.highlights, "Highlights"), (\.global, "Global"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 12) {
                ForEach(Self.wheels, id: \.1) { path, name in
                    VStack(spacing: 4) {
                        Text(name).font(.caption).foregroundStyle(Color.fg2)
                        ColorWheel(model: model, wheel: Self.grading.appending(path: path), name: name)
                            .frame(maxWidth: 112)
                        SliderRow(model: model, adjustment: .gradeLuminance(path, name: name))
                    }
                }
            }
            .padding(.top, 4)
            SliderRow(model: model, adjustment: .blending)
            SliderRow(model: model, adjustment: .balance)
        }
    }
}

/// A point on a hue circle: the angle is OKLCh's hue, as the grade applies it; the distance from the centre the
/// saturation. The ring shows the hue a point pushes toward. Double-tap to put it back at rest.
struct ColorWheel: View {
    let model: EditorModel
    let wheel: WritableKeyPath<EditRecipe, GradeWheel>
    let name: String
    /// Where the point was when the finger came down, across and up from the centre (−1…1).
    @State private var start: CGPoint?

    /// OKLCh(0.74, 0.13, h), as Tonalité's ring, every 30°: hue rises counter-clockwise from the right.
    private static let ring: AngularGradient = {
        let toP3 = RGBColorSpace.rec2020.conversion(to: .displayP3)
        let stops = (0...12).map { k -> Gradient.Stop in
            let h = Double((360 - k * 30) % 360) * .pi / 180
            let p3 = toP3 * OKLab.to(SIMD3(0.74, 0.13 * cos(h), 0.13 * sin(h)))
            let e = { (v: Double) in Tone.encode(min(max(v, 0), 1)) }
            return .init(color: Color(.displayP3, red: e(p3.x), green: e(p3.y), blue: e(p3.z)), location: Double(k) / 12)
        }
        return AngularGradient(stops: stops, center: .center, startAngle: .zero, endAngle: .degrees(360))
    }()

    var body: some View {
        @Bindable var model = model
        let w = model.recipe[keyPath: wheel]
        GeometryReader { g in
            let r = g.size.width / 2
            let s = w.saturation / 100, h = w.hue * .pi / 180
            ZStack {
                Circle().fill(Self.ring)
                Circle().fill(RadialGradient(
                    colors: [Color(white: 0.5), Color(white: 0.5).opacity(0)], center: .center, startRadius: 0,
                    endRadius: r * 1.4))
                Circle()
                    .stroke(Color.white, lineWidth: 2)
                    .frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .position(x: r + r * s * cos(h), y: r - r * s * sin(h))
            }
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        // As Tonalité's sliders: the point doesn't jump under the finger, it follows the finger
                        // from where it was.
                        let from = start ?? CGPoint(x: s * cos(h), y: s * sin(h))
                        start = from
                        let x = from.x + v.translation.width / r, y = from.y - v.translation.height / r
                        var hue = atan2(y, x) * 180 / .pi
                        if hue < 0 { hue += 360 }
                        model.recipe[keyPath: wheel].hue = hue.rounded()
                        model.recipe[keyPath: wheel].saturation = (min(1, hypot(x, y)) * 100).rounded()
                    }
                    .onEnded { _ in
                        if start != nil { model.commit() }
                        start = nil
                    })
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                model.recipe[keyPath: wheel].hue = 0
                model.recipe[keyPath: wheel].saturation = 0
                model.commit()
            })
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("\(name) colour")
        .accessibilityValue("hue \(Int(w.hue)) degrees, saturation \(Int(w.saturation))")
    }
}

extension View {
    /// No taller than the sheet it scrolls in, less a row for what comes under it: a square control (the curve, the
    /// tone pad) is seen whole at every sheet height.
    func fittingSheet() -> some View {
        containerRelativeFrame(.vertical, alignment: .top) { height, _ in max(height - 56, 120) }
    }
}
