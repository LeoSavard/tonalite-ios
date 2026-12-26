// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The thumb-first slider of Tonalité's style guide (docs/STYLE.md, "Slider"), native:
// - the whole row is the target; touching it never jumps the value, dragging moves it from where it is;
// - sliding the finger up off the row lowers the gain (full, ½, ¼) for fine adjustment;
// - the default is a detent: crossing it catches there (with a tap of haptics), and pushing on releases it without
//   a jump;
// - press and hold for fine mode: the row spans a fifth of the range around the value, in tenths of a step; hold
//   again to leave it, or touch anything else (the web's rule: fine mode ends when the person moves on);
// - only a sideways drag moves it: a swipe up or down scrolls the sheet it is in (Touches.swift);
// - double-tap resets; tap the value to type one;
// - an ⓘ beside the label opens its glossary entry (VoiceOver: the slider's action "What is …?").
// One row is always `Metrics.slider` tall: a 20-point line (label left, value right) and the track under it.

import SwiftUI

struct ToneSlider: View {
    let label: LocalizedStringKey
    let accessibilityName: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step = 1.0
    var defaultValue = 0.0
    var bipolar = false
    /// Drawn on the track instead of its plain fill (white balance).
    var gradient: [Color]?
    let format: (Double) -> String
    /// The glossary entry its ⓘ opens (Tonalité's `term`): precise terms stay, each explained a tap away.
    var term: String?
    /// A gesture ended: the value is one to keep (for undo).
    var onCommit: () -> Void = {}

    @State private var active = false
    @State private var explaining = false
    /// This slider, for fine mode, which one slider has at a time (`FineMode`).
    @State private var id = UUID()
    @State private var frame = CGRect.null
    @State private var windowLow = 0.0
    @State private var editing = false
    @State private var typed = ""
    @FocusState private var fieldFocused: Bool
    /// The drag in progress.
    @State private var drag = DragState()
    /// Bumped at each detent and each change of mode, for haptics.
    @State private var detents = 0
    @State private var modeChanges = 0

    private static let fineShare = 0.2

    private var fine: Bool { FineMode.shared.owner == id }

    private var span: Double { fine ? (range.upperBound - range.lowerBound) * Self.fineShare : range.upperBound - range.lowerBound }
    private var low: Double { fine ? windowLow : range.lowerBound }
    private var unit: Double { fine ? step / 10 : step }

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 20)
            GeometryReader { geometry in
                track(width: geometry.size.width)
                    .contentShape(Rectangle())
                    .gesture(HorizontalPan(
                        changed: { location, start in dragged(to: location, from: start, width: geometry.size.width) },
                        ended: dragEnded))
                    .simultaneousGesture(TapGesture(count: 2).onEnded { reset() })
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                        if !drag.moved { setFine(!fine) }
                    })
            }
        }
        .frame(height: Metrics.slider)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { f in
            frame = f
            if fine { FineMode.shared.frame = f }
        }
        .typingRow(fieldFocused)
        .onChange(of: fine) { _, on in if on { centreWindow(on: value) } }
        .onDisappear { FineMode.shared.release(id) }
        .sensoryFeedback(.selection, trigger: detents)
        .sensoryFeedback(.impact(weight: .light), trigger: modeChanges)
        .onChange(of: value) { _, v in
            if fine, v < windowLow || v > windowLow + span { centreWindow(on: v) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityName))
        .accessibilityValue(fine ? "\(format(value)), fine" : format(value))
        .identified("slider.\(accessibilityName)")
        .accessibilityActions {
            if term != nil {
                Button("What is \(accessibilityName)?") { explaining = true }
            }
        }
        .sheet(isPresented: $explaining) {
            if let term {
                GlossaryView(start: term).presentationDetents([.medium, .large])
            }
        }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = snap(value + step, step)
            case .decrement: value = snap(value - step, step)
            @unknown default: break
            }
            onCommit()
        }
    }

    // MARK: Drawing

    private var header: some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(Color.fg2).lineLimit(1).truncationMode(.tail)
            if term != nil {
                Button {
                    explaining = true
                } label: {
                    // Drawn small so the line stays 20 points, answering to a 44-point touch around it.
                    Image(systemName: "info.circle").font(.footnote).foregroundStyle(Color.fg2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .padding(-12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("What is \(accessibilityName)?")
                .identified("info.\(accessibilityName)")
            }
            if fine {
                Text("FINE")
                    .font(.caption2.weight(.medium)).tracking(0.5)
                    .foregroundStyle(Color.fg)
                    .padding(.horizontal, 4)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.badgeRadius, style: .continuous))
            }
            Spacer(minLength: 8)
            if editing {
                TextField("", text: $typed)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .foregroundStyle(Color.fg)
                    .frame(width: 80, height: 20)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.badgeRadius, style: .continuous))
                    .focused($fieldFocused)
                    .onSubmit { finishTyping() }
                    .onChange(of: fieldFocused) { _, focused in if !focused { finishTyping() } }
                    .accessibilityLabel("\(accessibilityName) value")
            } else {
                Button {
                    typed = String(value)
                    editing = true
                    fieldFocused = true
                } label: {
                    Text(format(value))
                        .monospacedDigit()
                        .foregroundStyle(Color.fg)
                        .frame(minWidth: 40, alignment: .trailing)
                        .contentShape(Rectangle().inset(by: -12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(accessibilityName): \(format(value)). Type a value")
            }
        }
        .font(.subheadline)
    }

    private func track(width: CGFloat) -> some View {
        let x = { (v: Double) in CGFloat(pct(v)) * width }
        let fillFrom = bipolar ? min(x(value), x(defaultValue)) : 0
        let fillTo = bipolar ? max(x(value), x(defaultValue)) : x(value)
        return ZStack(alignment: .leading) {
            Group {
                if let gradient, !fine {
                    Capsule().fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing))
                } else {
                    Capsule().fill(Color.raised)
                }
            }
            .frame(height: 4)
            Capsule().fill(Color.fg2)
                .opacity(gradient != nil && !fine ? 0.35 : 1)
                .frame(width: max(0, fillTo - fillFrom), height: 4)
                .offset(x: fillFrom)
            if defaultValue > low, defaultValue < low + span {
                Rectangle().fill(Color.muted).frame(width: 1, height: 12).offset(x: x(defaultValue) - 0.5)
            }
            Circle()
                .fill(Color.fg)
                .overlay(Circle().strokeBorder(Color.ground, lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .frame(width: 24, height: 24)
                .scaleEffect(active ? 1.1 : 1)
                .animation(.easeOut(duration: 0.1), value: active)
                .offset(x: x(value) - 12)
            if fine {
                HStack {
                    Text(format(snap(low, unit)))
                    Spacer()
                    Text(format(snap(low + span, unit)))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color.muted)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Behaviour

    private struct DragState {
        var lastX: CGFloat = 0
        var raw = 0.0
        var moved = false
        /// Caught in the default's detent, and how far the finger has pushed against it since.
        var caught = false
        var push = 0.0
        /// How far the finger is ahead of the thumb, in value units: travel a detent consumed, repaid by moving the
        /// thumb a little faster than the finger until it is under it again.
        var lag = 0.0
    }

    /// The finger at `location`, having come down at `start`: the value moves by the finger's sideways travel since the
    /// last call, at a gain that falls as the finger rises above the row.
    private func dragged(to location: CGPoint, from start: CGPoint, width: CGFloat) {
        if !active {
            active = true
            drag = DragState(lastX: start.x, raw: value)
        }
        let dx = location.x - drag.lastX
        drag.lastX = location.x
        guard dx != 0, width > 0 else { return }
        drag.moved = true
        let above = max(0, -location.y)
        let gain = above < 44 ? 1.0 : above < 88 ? 0.5 : 0.25
        var delta = Double(dx / width) * span * gain
        if drag.lag != 0, !drag.caught {
            let repay = (drag.lag < 0 ? -1.0 : 1.0) * min(abs(drag.lag), abs(delta) * 0.5)
            delta += repay
            drag.lag -= repay
        }
        let zone = span * 0.02
        if drag.caught {
            drag.push += delta
            guard abs(drag.push) > zone else { return }
            drag.caught = false
            let sign = drag.push < 0 ? -1.0 : 1.0
            drag.raw = defaultValue + drag.push - sign * zone
            drag.lag = sign * zone
        } else {
            let next = min(max(drag.raw + delta, range.lowerBound), range.upperBound)
            let from = drag.raw - defaultValue, to = next - defaultValue
            if from != 0, to == 0 || (to < 0) != (from < 0) {
                drag.caught = true
                drag.push = to
                drag.raw = defaultValue
                detents += 1
            } else {
                drag.raw = next
            }
        }
        let snapped = snap(drag.raw, unit)
        if snapped != value { value = snapped }
    }

    private func dragEnded() {
        active = false
        if drag.moved { onCommit() }
        drag = DragState()
    }

    private func reset() {
        value = defaultValue
        onCommit()
    }

    private func setFine(_ on: Bool) {
        if on { FineMode.shared.take(id, frame: frame) } else { FineMode.shared.release(id) }
        modeChanges += 1
    }

    private func centreWindow(on v: Double) {
        let width = (range.upperBound - range.lowerBound) * Self.fineShare
        windowLow = min(max(v - width / 2, range.lowerBound), range.upperBound - width)
    }

    private func finishTyping() {
        guard editing else { return }
        editing = false
        let cleaned = typed.replacingOccurrences(of: ",", with: ".")
            .filter { "0123456789.+-".contains($0) }
        if let v = Double(cleaned), v.isFinite {
            value = snap(v, step / 10)
            onCommit()
        }
    }

    private func pct(_ v: Double) -> Double { min(max((v - low) / span, 0), 1) }

    /// A multiple of `s` within the range; the default itself stays exact (it may not be a multiple: an as-shot
    /// temperature).
    private func snap(_ v: Double, _ s: Double) -> Double {
        if abs(v - defaultValue) < s / 2 { return defaultValue }
        let rounded = ((v / s).rounded() * s * 1e6).rounded() / 1e6
        return min(max(rounded, range.lowerBound), range.upperBound)
    }
}
