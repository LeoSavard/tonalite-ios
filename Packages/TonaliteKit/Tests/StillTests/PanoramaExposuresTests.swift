// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still

private let limits = Bracketing.Limits(iso: 50...3200, shortest: 1.0 / 8000, longest: 1.0 / 15)
/// The main lens's, whose pixel of blur is 1/57 s.
private let focal = 2840.0

@Test func aDirectionIsGivenWhatTheCameraChoseWithinTwoStopsOfItsNeighbours() {
    var e = PanoramaExposures()
    func at(_ yaw: Double) -> Rotation { .camera(yaw: yaw, pitch: 0) }
    // The first: the camera's own.
    #expect(e.light(metered: 7, looking: at(0), reach: 1) == 7)
    e.add(at(0), light: 1)
    #expect(e.light(metered: 2, looking: at(0.6), reach: 1) == 2)
    #expect(e.light(metered: 50, looking: at(0.6), reach: 1) == 4)
    #expect(e.light(metered: 0.01, looking: at(0.6), reach: 1) == 0.25)
    // One further along is held to its own neighbour, and not to the first.
    e.add(at(0.6), light: 4)
    #expect(e.light(metered: 50, looking: at(1.2), reach: 1) == 16)
    // Between two: within two stops of both; where that cannot be, half way.
    var two = PanoramaExposures()
    two.add(at(-0.6), light: 1)
    two.add(at(0.6), light: 8)
    #expect(two.light(metered: 100, looking: at(0), reach: 1) == 4)
    #expect(two.light(metered: 0.1, looking: at(0), reach: 1) == 2)
    two.add(at(0.5), light: 64)
    #expect(two.light(metered: 100, looking: at(0), reach: 1) == 8)
    // Nothing a camera could not have said is kept.
    two.add(at(0), light: 0)
    two.add(at(0), light: .infinity)
    #expect(two.given.count == 3)
}

@Test func aDirectionsLightIsSplitForAHandHeldStill() {
    // A room at 1/15 s, ISO 400: the same light at a pixel of blur, more frames of it.
    let room = PanoramaExposures.split(light: 400.0 / 15, own: 1.0 / 15, limits: limits, focal: focal, frames: 4)
    #expect(abs(room.exposureSeconds * room.iso - 400.0 / 15) < 1e-9 && abs(room.blurPixels - 1) < 1e-9)
    #expect(room.burst == 8)
    // As the panorama's first frame is split (`PanoramaSurvey.split`).
    let first = PanoramaSurvey.split(seconds: 1.0 / 15, iso: 400, limits: limits, focal: focal, frames: 4)
    #expect(abs(first.exposureSeconds - room.exposureSeconds) < 1e-9 && abs(first.iso - room.iso) < 1e-6 && first.burst == room.burst)
    // Daylight: the lowest ISO, shorter than the hand asks for; no more frames than usual.
    let day = PanoramaExposures.split(light: 50.0 / 1000, own: 1.0 / 1000, limits: limits, focal: focal, frames: 4)
    #expect(day.iso == 50 && abs(day.exposureSeconds - 1.0 / 1000) < 1e-9 && day.burst == 4)
    // Darker than the highest ISO holds at a pixel of blur: longer, up to four pixels or the longest frame; no brighter.
    let dark = PanoramaExposures.split(light: 3200.0 / 20, own: 1.0 / 15, limits: limits, focal: focal, frames: 4)
    #expect(dark.iso == 3200 && abs(dark.exposureSeconds - 1.0 / 20) < 1e-9)
    let night = PanoramaExposures.split(light: 3200, own: 1.0 / 15, limits: limits, focal: focal, frames: 4)
    #expect(night.iso == 3200 && abs(night.exposureSeconds - 1.0 / 15) < 1e-9 && night.burst == 4)
}
