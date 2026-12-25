// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What is kept of how panoramas lie around the camera (PlaceBook.swift), and what a merge's notes say of one.

import Foundation
@testable import Still
import Testing

@Test func howAPanoramaLiesIsKeptApartFromItsFolder() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("places-\(UUID().uuidString)/PanoramaPlaces.json")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let sphere = try #require(PanoramaPlace(projection: "sphere", left: -3, top: -1, right: 3, bottom: 1))
    let flat = try #require(PanoramaPlace(projection: "flat", left: -1.2, top: -1, right: 1.2, bottom: 1))
    let book = PlaceBook(file: file)
    #expect(book.merge("merged_a.dng", width: 60, height: 20) == nil && book.photo("k") == nil)
    book.remember(merges: [("merged_a.dng", 60, 20, sphere), ("merged_a-flat.dng", 24, 20, flat)])
    book.remember(.init(place: flat, byHand: true), of: "k")
    book.remember(.init(place: sphere, byHand: false), of: "l")
    book.remember(nil, of: "l")
    // Read back as the app starts again; of another size, the name says nothing.
    let again = PlaceBook(file: file)
    #expect(again.merge("merged_a.dng", width: 60, height: 20) == sphere && again.merge("merged_a-flat.dng", width: 24, height: 20) == flat)
    #expect(again.merge("merged_a.dng", width: 61, height: 20) == nil)
    #expect(again.photo("k") == .init(place: flat, byHand: true) && again.photo("l") == nil)
    // What is no book is an empty one, and one that holds a place no picture has is too.
    for text in ["", "[]", #"{"merges":{"x 1x1":{"projection":"cone","left":-1,"top":-1,"right":1,"bottom":1}},"photos":{}}"#] {
        try Data(text.utf8).write(to: file)
        #expect(PlaceBook(file: file).merge("x", width: 1, height: 1) == nil)
    }
}

@Test func aMergesNotesSayItsLensAndWhetherItIsAPanorama() {
    let main = "panorama of 21 frames, main, exposure held; aligned from 001-main.dng: turned 1 deg (0.80)"
    #expect(PanoramaNotes.arePanoramas(main) && PanoramaNotes.focal(main, width: 15000, height: 8000) == 2815)
    #expect(PanoramaNotes.focal("panorama of 3 frames, telephoto; aligned from a", width: 7000, height: 5000) == 11750)
    // Made smaller to keep to the most pixels a merge has, another lens, or somebody's photos: not known.
    #expect(PanoramaNotes.focal(main, width: 14796, height: 10138) == nil)
    #expect(PanoramaNotes.focal("panorama of 3 frames, ultrawide; aligned from a", width: 7000, height: 5000) == nil)
    #expect(PanoramaNotes.focal("from A.DNG, B.DNG; aligned from A.DNG", width: 7000, height: 5000) == nil && PanoramaNotes.arePanoramas("from A.DNG; aligned from A.DNG"))
    #expect(!PanoramaNotes.arePanoramas("HDR merge of 3 frames") && PanoramaNotes.focal("", width: 1, height: 1) == nil)
}
