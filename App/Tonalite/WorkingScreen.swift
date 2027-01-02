// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A long piece of work watched with the screen on: a merge, a develop (the owner, 2026-12-19: "exit the capture mode
// and let the phone run the merge whilst keeping the screen turned on, but not the camera", and for those long steps
// "a colour palette to reduce energy consumption and still display the useful information in a gentle-on-the-eyes
// colour scheme"). No web counterpart.
//
// The palette (`Working`): black ground, which an OLED screen leaves dark, so most of the screen draws nothing; text
// in warm greys that read well on a lit screen and the bar in amber, never white or blue, nothing that moves but the
// bar and the numbers. The energy is saved by the screen itself: it dims a few seconds after the last touch, and a
// touch brings it back (`Dimmer`). The owner's choice, 2026-12-19: "having the colours read well on a lit screen and
// having the screen dim after a few seconds is a good compromise".

import Capture
import SwiftUI
import UIKit

/// The low-energy colours.
enum Working {
    static let ground = Color.black
    /// The one line that matters: what is being done, and how far.
    static let text = Color(hex: 0xDCD3C5)
    /// Everything else.
    static let quiet = Color(hex: 0xA59C8E)
    static let track = Color(hex: 0x2A2723)
    static let bar = Color(hex: 0xC9A25E)
    static let danger = Color(hex: 0xE39488)
}

/// The screen's brightness lowered a few seconds after the last touch while the work goes on, and put back as the
/// person had it at a touch, when the work ends, when the screen goes and when the app leaves the front.
@MainActor @Observable
final class Dimmer {
    static let after: Duration = .seconds(8)
    /// The share of the person's own brightness the screen dims to.
    static let dimmed = 0.15

    private var screen: UIScreen?
    private var own: CGFloat?
    private var task: Task<Void, Never>?
    private(set) var dim = false

    /// The work goes on: dim after a while without a touch.
    func arm(_ screen: UIScreen?) {
        self.screen = screen
        wake()
    }

    /// A touch: as bright as the person had it, and dim again later.
    func wake() {
        restore()
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: Self.after)
            guard !Task.isCancelled, let self, let screen = self.screen else { return }
            self.own = screen.brightness
            screen.brightness = max(0.02, screen.brightness * Self.dimmed)
            self.dim = true
        }
    }

    /// Back as the person had it, and no more dimming.
    func disarm() {
        task?.cancel()
        task = nil
        restore()
    }

    private func restore() {
        if let own, let screen { screen.brightness = own }
        own = nil
        dim = false
    }
}

/// Keeps the screen on while `on` and the view is shown, for `reason` (ScreenAwake).
struct KeepsScreenOn: ViewModifier {
    let reason: String
    let on: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { ScreenAwake.set(reason, on) }
            .onChange(of: on) { ScreenAwake.set(reason, on) }
            .onDisappear { ScreenAwake.set(reason, false) }
    }
}

extension View {
    func keepsScreenOn(_ reason: String, while on: Bool = true) -> some View {
        modifier(KeepsScreenOn(reason: reason, on: on))
    }
}

/// The screen while the work goes on, then what came of it.
struct WorkingScreen<Done: View>: View {
    /// "Merging the panorama".
    let title: String
    /// The step now ("Aligning"), nil once it has ended.
    let step: String?
    /// 0…1, nil where it can't say.
    let fraction: Double?
    /// Why it failed, once it has.
    var failed: String?
    /// Under the bar: what is left as it is (the camera is off, the files stay).
    var note: String = "The camera is off. The screen stays on until this ends; keep Tonalité open."
    /// When the work began, where that was before this screen was opened.
    var since: Date?
    /// The way back while it works, where the work goes on without this screen (a develop); nil, none: the work is
    /// this screen's, and leaving would lose it (the owner, 2026-12-27: "there is no way back from the dark rendering
    /// screens"). It stays once the work has ended: the result can wait to be opened (the owner, 2026-12-31: "I couldn't go
    /// back from the merge screen in the printed photo without opening the merged take").
    var back: (() -> Void)?
    /// What to do once it has ended: open the result, go back.
    @ViewBuilder let done: () -> Done

    @State private var started = Date()
    @State private var dimmer = Dimmer()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 0)
            Text(title)
                .font(.title2.weight(.regular))
                .foregroundStyle(Working.text)
                .accessibilityAddTraits(.isHeader)
            if let failed {
                Text(failed).font(.body).foregroundStyle(Working.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .identified("working.failed")
            } else if let step {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(step + "…").foregroundStyle(Working.text)
                        Spacer()
                        if let fraction {
                            Text("\(Int((fraction * 100).rounded())) %")
                                .font(.system(size: 34, weight: .light).monospacedDigit())
                                .foregroundStyle(Working.text)
                        }
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Working.track)
                            Capsule().fill(Working.bar).frame(width: g.size.width * min(max(fraction ?? 0, 0), 1))
                        }
                    }
                    .frame(height: 6)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(Self.times(since: since ?? started, now: context.date, fraction: fraction))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Working.quiet)
                    }
                }
                .accessibilityElement(children: .combine)
                .identified("working.progress")
                Text(note).font(.footnote).foregroundStyle(Working.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Done.").foregroundStyle(Working.text).identified("working.done")
            }
            if step == nil || failed != nil {
                done().tint(Working.text)
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .topLeading) {
            if let back {
                Button(action: back) {
                    Label("Back", systemImage: "chevron.backward").labelStyle(.iconOnly)
                        .font(.system(size: 20, weight: .semibold)).foregroundStyle(Working.text)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(working ? "The work goes on" : "")
                .identified("working.leave")
                .padding(.leading, 12).padding(.top, 8)
            }
        }
        .background(Working.ground.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .keepsScreenOn("working", while: step != nil && failed == nil)
        // Dimmed a few seconds after the last touch while it works; any touch brings the screen back.
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { if working { dimmer.wake() } })
        .backSwipe(back != nil) { back?() }
        .background(ScreenReader { screen in if working { dimmer.arm(screen) } })
        .onChange(of: working) { if working { dimmer.wake() } else { dimmer.disarm() } }
        .onChange(of: phase) { if phase != .active { dimmer.disarm() } else if working { dimmer.wake() } }
        .onDisappear { dimmer.disarm() }
        .accessibilityHint(dimmer.dim ? "The screen is dimmed to save energy; touch it to brighten it" : "")
    }

    private var working: Bool { step != nil && failed == nil }

    /// "4 min 10 s so far · about 2 min left": the time left from the share done so far, once there is enough of it.
    static func times(since start: Date, now: Date, fraction: Double?) -> String {
        let elapsed = now.timeIntervalSince(start)
        var out = Self.duration(elapsed) + " so far"
        if let f = fraction, f > 0.05, f < 1, elapsed > 10 {
            out += " · about " + Self.duration(elapsed * (1 - f) / f) + " left"
        }
        return out
    }

    static func duration(_ s: Double) -> String {
        let s = Int(s.rounded())
        return s >= 60 ? "\(s / 60) min \(s % 60) s" : "\(s) s"
    }
}

/// Done buttons in the working screen's colours: larger, low, quiet.
struct WorkingButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) { (self.title, self.action) = (title, action) }

    var body: some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity, minHeight: 48)
        }
        .foregroundStyle(Working.text)
        .background(Working.track, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
    }
}

/// The screen the view is on (its window's), for its brightness.
private struct ScreenReader: UIViewRepresentable {
    let found: (UIScreen?) -> Void

    func makeUIView(context: Context) -> UIView { Probe(found: found) }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Probe: UIView {
        let found: (UIScreen?) -> Void
        init(found: @escaping (UIScreen?) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let screen = window?.windowScene?.screen { found(screen) }
        }
    }
}
