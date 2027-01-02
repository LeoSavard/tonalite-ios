// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// An exposure set by hand, and what must not take it away (docs/PHOTO-MODE.md, "Exposure by hand", "Long exposures"). The owner's
// long exposures of 2026-12-29, 2 to 8 s at ISO 400: after a tap on the picture the camera was exposing by itself again, under the
// hand's numbers still on the screen. Two photos then had a frame of 1/3 s at ISO 5000 added as one of 1 s at ISO 400, and three
// times iOS's camera service hung at the press and was started again ten seconds later. The nine photos with no tap before
// them were as asked.

import Foundation

public enum ExposureByHand {
    /// What a tap on the picture does to the exposure.
    public enum Tap: Equatable, Sendable {
        /// The camera's own: it exposes for that place.
        case camera
        /// The shutter or the ISO by hand: the camera meters that place, and the hand's is set again, the other keeping that light.
        case meters
        /// Both by hand: nothing, there is nothing left to choose.
        case nothing
    }

    public static func tap(seconds: Double?, iso: Double?) -> Tap {
        switch (seconds, iso) {
        case (nil, nil): .camera
        case (_?, _?): .nothing
        default: .meters
        }
    }

    /// Whether a frame is one of a long exposure's: `from` some time on, once the shutter was pressed, and of the exposure asked for by its own
    /// metadata. One that states none is taken on the camera's word, from when it says the exposure is in place.
    public static func counts(seconds: Double?, iso: Double?, at time: Double, asked: (seconds: Double, iso: Double), from: Double,
                              placed: Double?) -> Bool {
        guard time >= from else { return false }
        if let seconds, let iso, seconds > 0, iso > 0 { return Bracketing.shows(seconds: seconds, iso: iso, asked: asked) }
        return placed.map { time >= $0 } ?? false
    }

    /// The longest a frame of the picture on the screen is while a shot is set up: longer, it follows the phone in jumps (the owner,
    /// 2027-01-02: "The preview in single with a long shutter speed is very difficult to use, it should be possible to set up the shot
    /// smoothly, and if someone wanted to, they could switch to a preview of the slow shutter below 1/15s").
    public static let smooth = 1.0 / 15

    /// What the screen's frames are exposed at for a shot of `light` (its seconds times its ISO) that takes longer than `smooth`: as
    /// short as the camera's ISO allows, and how many stops brighter they are to be shown, for what the ISO does not reach.
    public static func preview(light: Double, isos: ClosedRange<Double>) -> (seconds: Double, iso: Double, lift: Double) {
        let light = max(light, 1e-9)
        for seconds in [smooth / 2, smooth] where light / seconds <= isos.upperBound {
            // So little light that the lowest ISO is too much: a shorter frame.
            return light / seconds >= isos.lowerBound ? (seconds, light / seconds, 0) : (light / isos.lowerBound, isos.lowerBound, 0)
        }
        return (smooth, isos.upperBound, min(log2(light / smooth / isos.upperBound), 5))
    }

    /// How many stops brighter than its frames a low light shot will be, and its picture is shown: the stops the camera falls short of
    /// its aim, the compensation counted, once it is at the end of its time and its ISO; its frames of a quarter of a second
    /// reach two of them. (The compensation changed the photo and not the picture: the owner, 2027-01-02.)
    public static func lowLightLift(offset: Double, atItsEnd: Bool) -> Double {
        atItsEnd && offset.isFinite ? min(max(-offset, 0), 2) : 0
    }

    /// How long without a frame, of any exposure, the camera has stopped: three of the frames asked for, and what a change takes.
    public static func patience(frameSeconds: Double) -> Double { 3 * max(frameSeconds, 1.0 / 30) + 2 }

    /// The note of a long exposure the camera stopped giving frames for, and what the screen says of it.
    public static func stoppedNote(frames: Int, of all: Int) -> String { "the camera stopped after \(frames) of \(all) frames" }

    public static func words(ofNotes notes: [String]) -> String? {
        guard let note = notes.first(where: { $0.hasPrefix("the camera stopped after ") }) else { return nil }
        return "T" + note.dropFirst() + ". The photo has those; try again for all of it."
    }
}
