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
            case .crop: CropPanel(model: model)
            case .rendering: RenderingPanel(model: model)
            case .curve: CurvePanel(model: model)
            case .mixer: MixerPanel(model: model)
            case .grading: GradingPanel(model: model)
            case .film: MonoPanel(model: model)
            case .depth: DepthPanel(model: model)
            case .channels: ChannelsPanel(model: model)
            case .history: HistoryPanel(model: model)
            case .lens: LensPanel(model: model)
            case .retouch: RetouchPanel(model: model)
            case .masks: MasksPanel(model: model)
            case .lut: LutPanel(model: model)
            case .light, .presence, .whiteBalance, .detail:
                if tool == .light, model.carriesToneMap { CameraToneMapRow(model: model) }
                ForEach(tool.sliders(developed: model.isDeveloped)) { SliderRow(model: model, adjustment: $0) }
                if tool == .whiteBalance { CameraProfileRow(model: model) }
                if tool == .detail {
                    // Sharpening shows at full size only, as the web's section says under its sliders.
                    Caption(text: "Sharpening shows in the loupe and exports. Tap the photo to move the loupe.")
                        .padding(.top, 6)
                }
            }
        }
    }
}

/// White balance from the photo itself: the eyedropper, then a tap on something grey or white (the owner, 2026-12-26; the
/// web's WhiteBalanceSection.svelte). On the sheet's title line, in reach whatever the sheet's height and never under its
/// foot; what to tap, and why a spot was no good, are said over the photo (`WhitePickHint`). One pick and it is put away;
/// tapped again it is put away unused.
struct WhitePickButton: View {
    let model: EditorModel

    var body: some View {
        Button("Pick a grey", systemImage: "eyedropper") { model.pickingWhite.toggle() }
            .controlButton(pressed: model.pickingWhite)
            .accessibilityAddTraits(model.pickingWhite ? .isSelected : [])
            .accessibilityHint("Then tap something grey or white in the photo")
            .identified("whiteBalance.pick")
            .onDisappear { model.pickingWhite = false }
    }
}

/// What the eyedropper waits for, or why the spot tapped gave nothing, at the photo's foot.
struct WhitePickHint: View {
    let model: EditorModel

    var body: some View {
        Text(model.whiteTrouble ?? "Tap something that should be grey or white.")
            .font(.footnote).foregroundStyle(model.whiteTrouble == nil ? Color.fg : Color.warning)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.ground.opacity(0.85), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .identified(model.whiteTrouble == nil ? "whiteBalance.hint" : "whiteBalance.trouble")
            // Over the zoom's reading, in the same corner.
            .padding(.horizontal, 16).padding(.bottom, 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
    }
}

/// Apple's ProRAW carries the tone map the iPhone made for it: on for a new photo, saved with each one (the owner's
/// choice, 2026-12-08), as the web's Light section offers it (web/src/lib/ui/sections/LightSection.svelte).
private struct CameraToneMapRow: View {
    let model: EditorModel

    var body: some View {
        Wrap {
            // A switch: one chip, lit while it is on (docs/UX-REVIEW.md, "Switches and choices").
            let on = model.cameraToneMap
            Button("ProRAW tone map") { model.setCameraToneMap(!on) }
                .chip(pressed: on)
                .accessibilityAddTraits(on ? .isSelected : [])
                .identified("toneMap")
            InfoButton(term: "camera-tone-map", label: "ProRAW tone map")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("ProRAW tone map")
        .padding(.vertical, 6)
    }
}

// MARK: Retouch

/// Heal, clone and red-eye spots, as the web's Retouch section offers them (web/src/lib/ui/sections/
/// RetouchSection.svelte): arm a tool, tap the photo; a spot's source can be dragged elsewhere (RetouchOverlay).
/// The steps, in the words of the web's text pass (2026-12-17); what each tool does to the pixels is the glossary's,
/// behind Size's ⓘ.
struct RetouchPanel: View {
    let model: EditorModel

    var body: some View {
        let tool = model.retouchTool
        let spots = model.recipe.spots
        Wrap {
            ForEach(SpotKind.allCases, id: \.self) { kind in
                Button(kind.label) { model.retouchTool = tool == kind ? nil : kind }
                    .chip(pressed: tool == kind)
                    .accessibilityAddTraits(tool == kind ? .isSelected : [])
                    .identified("retouch.\(kind.rawValue)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Retouch tool")
        .padding(.vertical, 6)
        VStack(alignment: .leading, spacing: 6) {
            switch tool {
            case nil:
                // The rest a tap away, not gone: a line alone was too vague (the owner, 2026-11-19).
                Hint("Removes dust, blemishes or red eye. Choose a tool, then tap the spot.",
                     more: "Heal covers the spot with texture from nearby and matches its light and colour, so it blends in. Clone copies nearby pixels exactly, for a hard edge or a pattern. Red eye turns a red pupil dark. Each tap adds a spot.")
            case .redEye:
                Caption(text: "Tap the middle of each red pupil.")
                Caption(text: "Set Size to about the pupil before tapping; for the selected spot, Size changes it.")
            case .heal, .clone:
                Hint("Tap what to remove. The dashed circle shows where the patch comes from.",
                     more: "It is chosen for you, where the surroundings look most alike. Drag the dashed circle to take from somewhere else, the solid one to move the spot. "
                        + (tool == .heal ? "The texture is taken from there, its light and colour matched to the edge." : "The pixels are copied from there as they are, light and colour included."))
                Caption(text: "Tap the tool again when done.")
            }
            Hint("Size, feather and opacity set the next or selected spot\(spots.isEmpty ? "." : "; × removes one.")",
                 more: "Size is the circle, as a share of the photo's long side. Feather is how gradually the fix fades out at its edge. Opacity is how much of it shows.")
        }
        .padding(.bottom, 4)
        if model.grading != nil { StaysInFrame(what: "A spot") }
        let shown = model.shownSpotSettings
        ToneSlider(
            label: "Size", accessibilityName: "Size", value: Binding(get: { Spot.sizeValue(shown.radius) }, set: { model.setSpotSettings(radius: Spot.radius(sizeValue: $0)) }),
            range: 0...100, step: 0.5, defaultValue: Spot.sizeValue(0.02), format: { String(format: "%.1f %%", Spot.radius(sizeValue: $0) * 100) }, term: "retouch", onCommit: model.commit)
        ToneSlider(
            label: "Feather", accessibilityName: "Feather", value: Binding(get: { shown.feather }, set: { model.setSpotSettings(feather: $0) }),
            range: 0...100, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
        ToneSlider(
            label: "Opacity", accessibilityName: "Opacity", value: Binding(get: { shown.opacity }, set: { model.setSpotSettings(opacity: $0) }),
            range: 0...100, defaultValue: 100, format: { "\(Int($0.rounded())) %" }, onCommit: model.commit)
        if !spots.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(spots.enumerated()), id: \.offset) { i, s in
                    HStack(spacing: 8) {
                        Button("\(s.kind.label) \(i + 1)") { model.spotSelected = model.spotSelected == i ? nil : i }
                            .chip(pressed: model.spotSelected == i)
                            .accessibilityAddTraits(model.spotSelected == i ? .isSelected : [])
                            .identified("spot.\(i)")
                        Spacer(minLength: 0)
                        Button { model.removeSpot(i) } label: { Image(systemName: "xmark").font(.footnote.weight(.medium)) }
                            .chip()
                            .accessibilityLabel("Remove \(s.kind.label) \(i + 1)")
                            .identified("spot.\(i).remove")
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Spots")
            .padding(.top, 6)
        }
    }
}

/// On a film's frame: what is put somewhere on the picture stays there while the film moves.
struct StaysInFrame: View {
    let what: String

    var body: some View {
        Caption(text: "\(what) stays at its place in the frame; it doesn't follow what moves.")
            .padding(.vertical, 2)
            .identified("film.stays")
    }
}

// MARK: Lens

/// Lens correction from the file's own profile, and the defringe, as the web's Lens section offers them
/// (web/src/lib/ui/sections/LensSection.svelte): On and Off, then a strength for each curve the profile has.
struct LensPanel: View {
    let model: EditorModel

    var body: some View {
        let on = model.recipe.lens != nil
        if let profile = model.lensProfile {
            Wrap {
                Button("Lens correction") { model.setLens(!on) }
                    .chip(pressed: on)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .identified("lens.correction")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Lens correction")
            .padding(.vertical, 6)
            Caption(text: profile.label)
            if on {
                if profile.distortion != nil { SliderRow(model: model, adjustment: .lensDistortion) }
                if profile.hasChromatic { SliderRow(model: model, adjustment: .lensChromatic) }
                if profile.vignetting != nil { SliderRow(model: model, adjustment: .lensVignetting) }
                Caption(text: "100 % is the profile's correction; the frame zooms to stay filled.")
                    .padding(.top, 6)
            } else if profile.required {
                Caption(text: "This lens needs software correction; without it, the frame is distorted.")
            }
        } else if model.isDeveloped {
            Caption(text: "This picture was already developed, lens and all.")
        } else {
            Hint("No lens profile in this file.", more: "The phone reads a DNG's own corrections. Sony's and Fujifilm's tables, and the lensfun database, are on the server.")
        }
        SectionLabel(text: "Defringe")
        let d = model.recipe.defringe ?? Defringe()
        SliderRow(model: model, adjustment: .defringePurple)
        if d.purple > 0 {
            SliderRow(model: model, adjustment: .defringeHue("defringe-purple-from", "Purple from", \.purpleHue[0], defaultValue: 280))
            SliderRow(model: model, adjustment: .defringeHue("defringe-purple-to", "Purple to", \.purpleHue[1], defaultValue: 345))
        }
        SliderRow(model: model, adjustment: .defringeGreen)
        if d.green > 0 {
            SliderRow(model: model, adjustment: .defringeHue("defringe-green-from", "Green from", \.greenHue[0], defaultValue: 120))
            SliderRow(model: model, adjustment: .defringeHue("defringe-green-to", "Green to", \.greenHue[1], defaultValue: 165))
        }
        Caption(text: "Removes purple and green fringes on contrasty edges, not purple or green things.",
                term: "chromatic-aberration", about: "a colour fringe")
            .padding(.top, 6)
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
            gradient: a.gradient, format: a.format, term: a.term, onCommit: model.commit)
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1)
    }
}

/// What a control does, in a line of fifteen words at most (docs/UX-REVIEW-2.md of the web, "Text"); with a `term`, the
/// ⓘ beside it opens the glossary's entry for the rest, as the web's `Help` with an `Info` in it.
struct Caption: View {
    let text: String
    var term: String? = nil
    /// What the ⓘ is about, as VoiceOver asks it: "What is a filter?".
    var about = ""
    var font: Font = .footnote

    var body: some View {
        if let term {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                line
                InfoButton(term: term, label: about)
            }
        } else {
            line
        }
    }

    private var line: some View {
        Text(text).font(font).foregroundStyle(Color.fg2).fixedSize(horizontal: false, vertical: true)
    }
}

/// A few words, and the rest behind a glyph beside them, as the cameras' screens explain themselves (docs/UX-REVIEW.md,
/// "Words"): for what no glossary entry says. What a term means is the glossary's: an `InfoButton` beside the control.
struct Hint: View {
    let text: String
    let more: String
    let font: Font
    @State private var open = false

    /// `font`: of the words around it, where they are not a panel's captions (Settings, Export).
    init(_ text: String, more: String, font: Font = .footnote) { (self.text, self.more, self.font) = (text, more, font) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                    Image(systemName: open ? "info.circle.fill" : "info.circle")
                        .frame(width: 44, height: 44).contentShape(Rectangle()).padding(-12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Less about this" : "More about this")
            }
            if open { Text(more).fixedSize(horizontal: false, vertical: true) }
        }
        .font(font).foregroundStyle(Color.fg2)
    }
}

struct SectionLabel: View {
    let text: String
    /// The glossary's entry an ⓘ beside the heading opens, and what it is about.
    var term: String? = nil
    var about = ""

    var body: some View {
        if let term {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                heading
                InfoButton(term: term, label: about)
            }
        } else {
            heading
        }
    }

    private var heading: some View {
        Text(text.uppercased()).font(.caption.weight(.medium)).tracking(0.6).foregroundStyle(Color.muted)
            .padding(.top, 8).padding(.bottom, 2)
    }
}

// MARK: Tone rendering

/// The pad that chooses the math of the tone stage: X where the curves act (each pixel's brightness, colour ratios
/// kept → red, green and blue apart, hue held), Y where bright colours go (keep their colour → toward white). X and Y
/// beside it take a typed value, as the web's fields do; Fine shows a fifth of the pad around the marker, one line per
/// step, so a chosen point is easy to land on (the owner, 2026-12-08).
struct RenderingPanel: View {
    let model: EditorModel
    @State private var fine = false

    var body: some View {
        let developed = model.isDeveloped
        if developed {
            Caption(text: "A JPEG or HEIC keeps its tones; tone rendering acts on RAWs.", term: "tone-rendering", about: "tone rendering")
                .padding(.top, 4)
        } else {
            raw
        }
    }

    private var raw: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                TonePad(model: model, fine: fine)
                    .frame(maxWidth: 260)
                    .fittingSheet()
                VStack(alignment: .leading, spacing: 8) {
                    PadField(name: "X", spoken: "X, where the curves act", value: $model.recipe.perChannel, commit: model.commit)
                    PadField(name: "Y", spoken: "Y, toward white", value: $model.recipe.toWhite, commit: model.commit)
                    Button("Fine") { fine.toggle() }
                        .chip(pressed: fine)
                        .accessibilityLabel("Fine: a fifth of the pad, one line per step")
                        .accessibilityAddTraits(fine ? .isSelected : [])
                        .identified("pad.fine")
                }
                .frame(width: 64, alignment: .leading)
            }
            SliderRow(model: model, adjustment: .gamutMap)
        }
        .padding(.top, 4)
    }
}

/// One of the pad's axes as a number to type, 0 to 100 in whole steps (the web's `<input type="number">`).
private struct PadField: View {
    let name: String
    let spoken: String
    @Binding var value: Double
    let commit: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(Color.fg2)
            // The web's `<input type="number">`: on an iPhone, the keyboard's numbers, with its own key to finish
            // (a number pad's Done floats over the field above the keyboard, on iOS 26).
            TextField("", text: $text)
                .keyboardType(.numbersAndPunctuation)
                .submitLabel(.done)
                .autocorrectionDisabled()
                .monospacedDigit()
                .foregroundStyle(Color.fg)
                .padding(.horizontal, 8)
                .frame(width: 64, height: Metrics.control)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                        .strokeBorder(focused ? Color.pick : Color.line, lineWidth: 1)
                }
                .focused($focused)
                .onSubmit(finish)
                .onChange(of: focused) { _, on in if !on { finish() } }
                .onChange(of: value, initial: true) { _, v in if !focused { text = "\(Int(v.rounded()))" } }
                .accessibilityLabel(spoken)
                .identified("pad.\(name)")
        }
        .typingRow(focused)
    }

    private func finish() {
        if let typed = Double(text.filter(\.isNumber)), typed.isFinite {
            let v = min(max(typed.rounded(), 0), 100)
            if v != value {
                value = v
                commit()
            }
        }
        text = "\(Int(value.rounded()))"
    }
}

struct TonePad: View {
    let model: EditorModel
    /// A fifth of the pad around the marker, with a line at every step.
    var fine = false
    @State private var dragging = false
    /// Fine's window: its lower-left corner, in the pad's units; it follows the marker when it is pushed past an edge.
    @State private var corner = CGPoint.zero
    private static let window = 20.0

    var body: some View {
        @Bindable var model = model
        GeometryReader { g in
            let side = g.size.width
            let span = fine ? Self.window : 100
            let lo = fine ? corner : .zero
            let px = (model.recipe.perChannel - lo.x) / span, py = (model.recipe.toWhite - lo.y) / span
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(Color.ground)
                Canvas { context, size in
                    // A line every ten (every step in fine, every five and ten stronger).
                    let lines = fine ? Array(stride(from: lo.x.rounded(.up), through: lo.x + span, by: 1)) : (1...9).map { Double($0) * 10 }
                    let rows = fine ? Array(stride(from: lo.y.rounded(.up), through: lo.y + span, by: 1)) : lines
                    for v in lines {
                        let x = (v - lo.x) / span * size.width
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(path, with: .color(Color.line), lineWidth: Self.weight(v, fine: fine))
                    }
                    for v in rows {
                        let y = (1 - (v - lo.y) / span) * size.height
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(path, with: .color(Color.line), lineWidth: Self.weight(v, fine: fine))
                    }
                    // Where a new photo starts: the cameras' average.
                    let sx = (50 - lo.x) / span * size.width, sy = (1 - (25 - lo.y) / span) * size.height
                    let start = CGRect(x: sx - 5, y: sy - 5, width: 10, height: 10)
                    context.stroke(Path(ellipseIn: start), with: .color(Color.fg2), lineWidth: 1.2)
                }
                .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                if fine {
                    Text("FINE · \(Int(lo.x))–\(Int(lo.x + span)) × \(Int(lo.y))–\(Int(lo.y + span))")
                        .font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(Color.fg).padding(6)
                } else {
                    Text("↑ To white").font(.caption2).foregroundStyle(Color.fg2).padding(6)
                    Text("Brightness").font(.caption2).foregroundStyle(Color.fg2).padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    Text("Channels →").font(.caption2).foregroundStyle(Color.fg2).padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
                Circle()
                    .fill(Color.pick)
                    .stroke(Color.white, lineWidth: 2)
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .position(x: px * side, y: (1 - py) * side)
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        dragging = true
                        let nx = (lo.x + v.location.x / side * span).rounded()
                        let ny = (lo.y + (1 - v.location.y / side) * span).rounded()
                        let cx = min(max(nx, 0), 100), cy = min(max(ny, 0), 100)
                        if cx != model.recipe.perChannel { model.recipe.perChannel = cx }
                        if cy != model.recipe.toWhite { model.recipe.toWhite = cy }
                    }
                    .onEnded { _ in
                        dragging = false
                        model.commit()
                        if fine { follow() }
                    })
        }
        .aspectRatio(1, contentMode: .fit)
        .onChange(of: fine, initial: true) { _, on in if on { centre() } }
        .onChange(of: model.recipe.perChannel) { _, _ in if fine, !dragging { follow() } }
        .onChange(of: model.recipe.toWhite) { _, _ in if fine, !dragging { follow() } }
        .sensoryFeedback(.selection, trigger: model.recipe.perChannel) { _, _ in fine && dragging }
        .sensoryFeedback(.selection, trigger: model.recipe.toWhite) { _, _ in fine && dragging }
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

    private static func weight(_ v: Double, fine: Bool) -> CGFloat {
        guard fine else { return v == 50 ? 1 : 0.5 }
        return v.truncatingRemainder(dividingBy: 10) == 0 ? 1.2 : v.truncatingRemainder(dividingBy: 5) == 0 ? 0.7 : 0.3
    }

    /// Fine's window centred on the marker, inside the pad.
    private func centre() {
        let half = Self.window / 2
        corner = CGPoint(
            x: min(max(model.recipe.perChannel - half, 0), 100 - Self.window),
            y: min(max(model.recipe.toWhite - half, 0), 100 - Self.window))
    }

    /// The window comes along when the marker has reached or left its edge (a value typed, undone, or dragged there).
    private func follow() {
        let x = model.recipe.perChannel, y = model.recipe.toWhite
        if x <= corner.x || x >= corner.x + Self.window || y <= corner.y || y >= corner.y + Self.window { centre() }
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
    /// The curve it edits: the edit's, or a mask layer's.
    @Binding var points: [CurvePoint]
    var onCommit: () -> Void
    @State private var dragging: Int?
    @State private var lastTap: (index: Int, at: Date)?
    private let margin: CGFloat = 10

    init(points: Binding<[CurvePoint]>, onCommit: @escaping () -> Void) {
        _points = points
        self.onCommit = onCommit
    }

    /// The edit's own curve.
    init(model: EditorModel) {
        self.init(points: Binding(get: { model.recipe.curve }, set: { model.recipe.curve = $0 }), onCommit: model.commit)
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 2 * margin, h = g.size.height - 2 * margin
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
            .background(RoundedRectangle(cornerRadius: Metrics.photoRadius).fill(Color.ground))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let x = min(max((v.location.x - margin) / w, 0), 1)
                        let y = min(max(1 - (v.location.y - margin) / h, 0), 1)
                        if dragging == nil { begin(at: v.startLocation, x: x, y: y, w: w, h: h, toView: toView) }
                        // -1: this touch removed a point and moves nothing (the web's `dragging < 0`).
                        guard let i = dragging, i >= 0, i < points.count else { return }
                        var next = points
                        let endpoint = i == 0 || i == next.count - 1
                        let lo = i == 0 ? 0 : next[i - 1].x + 0.01
                        let hi = i == next.count - 1 ? 1 : next[i + 1].x - 0.01
                        next[i] = CurvePoint(endpoint ? next[i].x : min(max(x, lo), hi), y)
                        points = next
                    }
                    .onEnded { _ in
                        // A removal was committed when it happened.
                        if let i = dragging, i >= 0 { onCommit() }
                        dragging = nil
                    })
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Tone curve with \(points.count) points")
    }

    /// A touch: on a point, take it (a second tap soon after removes it); elsewhere, add one there.
    private func begin(
        at location: CGPoint, x: Double, y: Double, w: Double, h: Double, toView: (CurvePoint) -> CGPoint
    ) {
        let hit = points.indices.first { i in
            let p = toView(points[i])
            return hypot(p.x - location.x, p.y - location.y) < 22
        }
        if let hit {
            if let last = lastTap, last.index == hit, Date().timeIntervalSince(last.at) < 0.32,
                hit > 0, hit < points.count - 1
            {
                points.remove(at: hit)
                onCommit()
                lastTap = nil
                dragging = -1
                return
            }
            lastTap = (hit, Date())
            dragging = hit
            return
        }
        let next = (points + [CurvePoint(x, y)]).sorted { $0.x < $1.x }
        points = next
        dragging = next.firstIndex { $0.x == x && $0.y == y }
    }
}

// MARK: Film

/// The look, and colour film's controls (tonality-editor web/src/lib/ui/sections/MonoSection.svelte's Look, and
/// web/src/lib/modules/film/FilmRendering.svelte): each colour through its own tone curve, as a colour film's layers
/// each have theirs, with interlayer effects. For a RAW: a developed file was already rendered. Black and white, the
/// stocks a person imports, halation and grain are Tonalité's and not here yet (docs/PORT.md).
/// The look a photo is rendered in (Tonalité's `look`, MonoSection.svelte).
enum Look: Equatable {
    case colour, film, mono
}

/// B&W and film's Medium menu (the owner, 2026-12-21; named Medium, and black and white's film classes Emulsion, the
/// same day): the look, or a negative over one.
enum FilmType: Equatable, CaseIterable {
    case none, film, mono, negative

    var label: String {
        switch self {
        case .none: "No film"
        case .film: "Colour film"
        case .mono: "Black & white"
        case .negative: "Film negative"
        }
    }

    /// The identifiers the look's chips had (`look.colour`, …), kept for VoiceOver's rotor and the crawl's tests.
    var id: String {
        switch self {
        case .none: "look.colour"
        case .film: "look.film"
        case .mono: "look.mono"
        case .negative: "negative"
        }
    }
}

/// Black and white, and grain, with colour film as a third look (Tonalité's MonoSection.svelte, with its film module's
/// developer and print from StockControls.svelte): the light as a film type sees it, through a filter on the lens, under
/// the scene's light; what the developer makes of the negative; what it is printed as; and grain, in colour or not.
/// Tonalité's stocks (a film's datasheet as a file) are not here yet (docs/PORT.md).
struct MonoPanel: View {
    let model: EditorModel

    /// The film types `Spectral` knows, and what each does to colours.
    static let films: [(id: String, label: String, note: String)] = [
        ("panchromatic", "Panchromatic", "Sees every colour, reds a little dark."),
        ("panchromatic-extended", "Extended red", "Sees further into red: skin lighter."),
        ("orthochromatic", "Orthochromatic", "Blind to red: reds and lips go dark, skies stay bright, skin shows every freckle."),
        ("blue-sensitive", "Blue-sensitive", "Blue only: warm colours go black."),
    ]
    static let filters: [(id: String, label: String)] = [
        ("none", "None"), ("yellow", "Yellow"), ("orange", "Orange"), ("red", "Red"), ("green", "Green"),
    ]
    /// The scene's light, as `Spectral.light` knows it.
    static let lights: [(id: String, label: String)] = [
        ("daylight", "Daylight"), ("tungsten", "Tungsten"), ("white-balance", "From white balance"),
    ]
    /// The developers `Developer` knows, and what each does. Generic, as developers are.
    static let developers: [(id: String, label: String, note: String)] = [
        ("standard", "Standard", "A general-purpose developer: the film as its datasheet shows it."),
        ("fine-grain", "Fine grain", "A solvent developer: smaller, smoother grain."),
        ("acutance", "High acutance", "A dilute sharp developer: crisp edges, grain shown off."),
        ("compensating", "Compensating", "Two-bath or stand development: highlights held back, broad halos of local contrast at edges."),
        ("staining", "Staining", "A pyro developer: highlights held, grain hidden, edges sharper."),
    ]
    /// Black and white printed or made as (`ProcessTones`).
    static let processes: [(id: String, label: String, note: String)] = [
        ("", "Silver gelatin", "A black-and-white print on paper, as the film renders it."),
        ("cyanotype", "Cyanotype", "Prussian blue on cotton paper."),
        ("tintype", "Tintype", "Warm grey on black. Pair with Blue-sensitive film."),
    ]

    var body: some View {
        let look = model.look
        let developed = model.isDeveloped
        VStack(alignment: .leading, spacing: 0) {
            filmTypeMenu(developed: developed)
            // A negative's own controls, and the look it is rendered in, under its option.
            if model.filmType == .negative { NegativeSection(model: model) }
            if let mono = model.recipe.monochrome {
                monoControls(mono)
            } else if look == .film {
                if developed {
                    Caption(text: "Film rendering acts on RAW files; this one is developed.")
                } else if let film = model.recipe.film {
                    // The web's FilmRendering.svelte: the colour stock, Amount, and the light or the curves' sliders.
                    ColourStockSection(model: model, film: film)
                }
            } else if developed {
                Caption(text: "Colour film acts on RAW files; this one is developed.")
            }
            SectionLabel(text: "Grain")
            SliderRow(model: model, adjustment: .grainAmount)
            SliderRow(model: model, adjustment: .grainSize)
            Caption(text: "Zoom in to see grain as exported; the preview softens it.")
                .padding(.top, 6)
            // The web's LayeredGrain.svelte: shown while the rendering is colour film.
            if model.recipe.grain != nil, model.recipe.film != nil, model.recipe.monochrome == nil {
                let on = model.recipe.grain?.layered == true
                Button("Dye layers") {
                    model.recipe.grain?.layered = !on
                    model.commit()
                }
                .chip(pressed: on)
                .accessibilityAddTraits(on ? .isSelected : [])
                .identified("grain.layers")
                .padding(.top, 6)
                Caption(text: "Dye layers: each colour gets its own grain, as on film.")
            }
        }
    }

    /// Film type (the owner, 2026-12-21): one menu where the web has the Colour, Colour film and Black & white chips and
    /// the Film negative chip apart; it opens with a tap and closes with a second, or with a choice. The chosen option
    /// is on its label. A negative is inverted from the camera's raw light, and colour film works on it too: neither is
    /// offered for a developed file (Colour film stays shown, unchosen, where the edit already has it).
    private func filmTypeMenu(developed: Bool) -> some View {
        let chosen = model.filmType
        let types = FilmType.allCases.filter { t in
            switch t {
            case .none, .mono: true
            case .film: !developed || model.look == .film
            case .negative: !developed
            }
        }
        return HStack(spacing: 6) {
            Menu {
                ForEach(types, id: \.self) { t in
                    Button {
                        model.setFilmType(t)
                    } label: {
                        if t == chosen { Label(t.label, systemImage: "checkmark") } else { Text(t.label) }
                    }
                    .disabled(developed && t == .film)
                    .identified(t.id)
                }
            } label: {
                HStack(spacing: 6) {
                    Text("Medium").foregroundStyle(Color.fg2)
                    Text(chosen.label).foregroundStyle(Color.fg).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote)
                }
                .frame(maxWidth: .infinity)
            }
            .chip()
            .accessibilityLabel("Medium")
            .accessibilityValue(chosen.label)
            .identified("look.menu")
            InfoButton(term: chosen == .negative ? "negative" : model.look == .film ? "characteristic-curve" : "black-and-white", label: "Medium")
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private func monoControls(_ mono: Monochrome) -> some View {
        SectionLabel(text: "Emulsion", term: "spectral-sensitivity", about: "an emulsion")
        options(Self.films, chosen: mono.film, name: "Emulsion", id: "film") { id in model.setMonochrome { $0.film = id } }
        SectionLabel(text: "Filter")
        chips(Self.filters, chosen: mono.filter, name: "Filter", id: "filter") { id in
            model.setMonochrome { $0.filter = id }
        }
        Caption(text: "Yellow to red darken skies; green lightens foliage.", term: "black-and-white", about: "a filter")
        SectionLabel(text: "Light")
        chips(Self.lights, chosen: mono.light, name: "Light", id: "light") { id in
            model.setMonochrome { $0.light = id }
        }
        Caption(text: "Film has no white balance: pick the scene's light, or use the photo's white balance.")
        StockSection(model: model, mono: mono)
        SectionLabel(text: "Developer")
        options(Self.developers, chosen: mono.developer, name: "Developer", id: "developer") { id in
            model.setMonochrome { $0.developer = id }
        }
        SliderRow(model: model, adjustment: .development)
        Caption(text: "N+: more contrast and grain. N−: less, for contrasty scenes.")
        SectionLabel(text: "Print", term: "alternative-processes", about: "a print process")
        chips(Self.processes.map { ($0.id, $0.label) }, chosen: mono.process, name: "Print", id: "print") { id in
            model.setMonochrome { $0.process = id }
        }
        Caption(text: Self.processes.first { $0.id == mono.process }?.note ?? "")
    }

    private func chip(_ name: String, on: Bool, id: String, choose: @escaping () -> Void) -> some View {
        Button(name, action: choose)
            .chip(pressed: on)
            .accessibilityAddTraits(on ? .isSelected : [])
            .identified(id)
    }

    /// One of several words (Tonalité's radiogroup of chips).
    private func chips(
        _ items: [(id: String, label: String)], chosen: String, name: String, id: String,
        choose: @escaping (String) -> Void
    ) -> some View {
        Wrap {
            ForEach(items, id: \.id) { item in
                chip(item.label, on: item.id == chosen, id: "\(id).\(item.id.isEmpty ? "none" : item.id)") {
                    choose(item.id)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .padding(.vertical, 4)
    }

    /// One of several named choices, the chosen one's note under its name (Tonalité's film type and developer lists).
    private func options(
        _ items: [(id: String, label: String, note: String)], chosen: String, name: String, id: String,
        choose: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items, id: \.id) { item in
                let on = item.id == chosen
                Button { choose(item.id) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.label).font(.subheadline.weight(.medium))
                        if on {
                            Divider().overlay(Color.line)
                            Text(item.note).font(.footnote).foregroundStyle(Color.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .foregroundStyle(on ? Color.fg : Color.fg2)
                    .frame(maxWidth: .infinity, minHeight: Metrics.control, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(on ? Color.raised : Color.clear, in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .identified("\(id).\(item.id)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .padding(.vertical, 4)
    }
}

// MARK: Mixer

struct MixerPanel: View {
    let model: EditorModel
    @State private var selected = 1
    @State private var primariesOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: "All colours")
            SliderRow(model: model, adjustment: .saturation)
            SliderRow(model: model, adjustment: .vibrance)
            SectionLabel(text: "Colour band")
            BandSwatches(selected: $selected) { !model.recipe.mixer.bands[$0].isZero }
            let name = MixerBands.names[selected]
            Group {
                SliderRow(model: model, adjustment: .band(selected, \.hue, name: name))
                SliderRow(model: model, adjustment: .band(selected, \.saturation, name: name))
                SliderRow(model: model, adjustment: .band(selected, \.luminance, name: name))
            }
            .id(selected)
            // The working space's own red, green and blue, turned and scaled (the web's "Primaries", folded).
            DisclosureGroup(isExpanded: $primariesOpen) {
                ForEach(Adjustment.primaries, id: \.id) { SliderRow(model: model, adjustment: $0) }
            } label: {
                Text(model.recipe.primaries == nil ? "Primaries" : "Primaries · edited").font(.footnote).foregroundStyle(Color.fg2)
            }
            .padding(.top, 8)
            .identified("mixer.primaries")
        }
    }
}

/// The mixer's eight bands as swatches, one chosen; a dot on each band that is edited.
struct BandSwatches: View {
    @Binding var selected: Int
    let edited: (Int) -> Bool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<8, id: \.self) { i in
                let marked = edited(i)
                Button {
                    selected = i
                } label: {
                    Circle()
                        .fill(MixerBands.swatches[i])
                        .padding(6)
                        .overlay(alignment: .topTrailing) {
                            if marked { Circle().fill(Color.fg).frame(width: 7, height: 7).padding(4) }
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
