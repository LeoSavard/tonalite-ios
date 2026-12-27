// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The camera and the microphone, given back by iOS (the owner, 2026-12-27: "When I swipe down from the top in video mode,
// the control centre starts coming over the app. When I release, there's a flash of exposure being read by the waveform and
// an increase in sound displayed by the meter, but it seems to be an internal reading rather than coming from the
// environment"). It was: iOS takes both from the app as Control Centre comes over it (an interruption of the capture
// session, 0.12 s after the app stops being active) and gives them back as it goes, 0.2 to 0.4 s later, the camera at its
// own exposure whatever was held by hand (the owner's phone: ISO 2414 to 5180 at 1/60 s where 640 at 1/120 s was set), the
// microphone from nothing. So, after an interruption:
//
// - what was held is set again on the first frame back, not at the control's next step (a fifth of a second later), and the
//   frames until the camera says they have it are neither shown nor recorded;
// - the sound's level is not shown until the microphone has settled, and the peak its start left is not held.
//
// When to do which, without a camera, so that it can be tested; Recorder and CameraControl act on it.

import Foundation

/// The frames after an interruption: which may be shown and recorded.
struct Settling {
    enum Answer: Equatable {
        /// As ever.
        case show
        /// The first frame back: what was held is to be set again, and this frame let go. The number goes back with `settled`.
        case restore(Int)
        /// Not there yet.
        case hold
    }

    /// The longest frames are let go of after the first one back, in seconds: then they are shown as they are.
    static let longest = 0.6

    private var taken: Double?
    private var first: Double?
    private var from: Double?
    /// Which interruption this is: what an earlier one asked for says nothing of this one.
    private var number = 0

    /// iOS took the camera at `t`, seconds of the host's clock, as the frames' times are.
    mutating func interrupted(at t: Double) {
        number += 1
        (taken, first, from) = (t, nil, nil)
    }

    /// A frame of time `t` came.
    mutating func frame(at t: Double) -> Answer {
        // One from before the camera was taken, still on its way.
        guard let taken, t > taken else { return .show }
        guard let first else {
            self.first = t
            return .restore(number)
        }
        if t >= from ?? .infinity || t - first >= Self.longest {
            self.taken = nil
            return .show
        }
        return .hold
    }

    /// The camera has what was held again, for the frames from `t` on.
    mutating func settled(from t: Double, for asked: Int) {
        if asked == number { from = t }
    }
}

/// The sound's level after an interruption: what the meter may show.
struct SoundSettling {
    /// How long after the microphone is given back its level says nothing: its start alone is loud, and iOS's reading of it
    /// falls over most of a second.
    static let quiet = 1.0
    /// How long after that iOS's held peak may still be the start's: the peak heard since is shown instead.
    static let peaks = 6.0
    /// How fast the peak heard since falls, dB a second: about as iOS's does.
    static let fall = 12.0

    private var back: Double?
    private var away = false
    private var heard: (at: Double, db: Float)?

    mutating func interrupted() { (away, back, heard) = (true, nil, nil) }
    mutating func givenBack(at t: Double) { if away { (away, back) = (false, t) } }

    /// The loudest sample of a moment of sound at `t`, dB under full scale.
    mutating func hear(peak db: Float, at t: Double) {
        guard let back, t >= back + Self.quiet else { return }
        heard = (t, max(db, held(at: t)))
    }

    private func held(at t: Double) -> Float {
        heard.map { $0.db - Float((t - $0.at) * Self.fall) } ?? -120
    }

    /// iOS's levels as they may be shown at `t`; nil where nothing may be.
    mutating func shown(_ levels: [(average: Float, peak: Float)], at t: Double) -> [(average: Float, peak: Float)]? {
        if away { return nil }
        guard let back else { return levels }
        if t < back + Self.quiet { return nil }
        if t > back + Self.quiet + Self.peaks {
            (self.back, heard) = (nil, nil)
            return levels
        }
        let peak = held(at: t)
        return levels.map { ($0.average, min($0.peak, max(peak, $0.average))) }
    }
}
