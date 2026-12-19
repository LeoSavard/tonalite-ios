// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A long piece of work watched with the screen on: a merge, a develop (the owner, 2026-12-19: "exit the capture mode
// and let the phone run the merge whilst keeping the screen turned on, but not the camera", and for those long steps
// "a colour palette to reduce energy consumption and still display the useful information in a gentle-on-the-eyes
// colour scheme"). No web counterpart.
//
// The palette (`Working`): black ground, which an OLED screen leaves dark, so most of the screen draws nothing; text
// in dim warm greys and the bar in a dim amber, never white or blue, nothing that moves but the bar and the numbers.
// The owner's call by eye (CLAUDE.md): proposed 2026-12-19.

import Capture
import SwiftUI

/// The low-energy colours.
enum Working {
    static let ground = Color.black
    /// The one line that matters: what is being done, and how far.
    static let text = Color(hex: 0x9A9082)
    /// Everything else.
    static let quiet = Color(hex: 0x645D53)
    static let track = Color(hex: 0x1C1A17)
    static let bar = Color(hex: 0x7A6440)
    static let danger = Color(hex: 0x9A5A52)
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
    /// What to do once it has ended: open the result, go back.
    @ViewBuilder let done: () -> Done

    @State private var started = Date()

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
                    .accessibilityIdentifier("working.failed")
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
                        Text(Self.times(since: started, now: context.date, fraction: fraction))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Working.quiet)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("working.progress")
                Text(note).font(.footnote).foregroundStyle(Working.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Done.").foregroundStyle(Working.text).accessibilityIdentifier("working.done")
            }
            if step == nil || failed != nil {
                done().tint(Working.text)
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Working.ground.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .keepsScreenOn("working", while: step != nil && failed == nil)
    }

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
