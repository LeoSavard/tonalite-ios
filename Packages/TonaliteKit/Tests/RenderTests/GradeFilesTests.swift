// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's grade with the files it names (VideoGrade.swift's `provide`): a black-and-white stock renders through its
// own model and curve, as a photo's does (Exporter's `stock:`), once the app hands the grader its model.

#if canImport(Metal) && canImport(AVFoundation)
import ColorScience
import CoreImage
import Develop
import Evidence
import Export
import Foundation
import Render
import Testing

/// The frame graded, read back at its middle: linear Rec. 2020.
private func middle(_ grader: FrameGrader, _ frame: CIImage, _ recipe: EditRecipe) throws -> SIMD3<Float> {
    let image = try grader.graded(frame, recipe: recipe, headroom: 1)
    let context = CIContext(options: [.workingColorSpace: NSNull()])
    var px = [Float](repeating: 0, count: 4)
    let e = image.extent
    context.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: e.midX, y: e.midY, width: 1, height: 1),
                   format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020))
    return SIMD3(px[0], px[1], px[2])
}

@Test func aClipsGradeTakesItsStockOnceTheGraderHasIt() throws {
    let grader = try FrameGrader(gpu: GPU())
    var recipe = EditRecipe()
    recipe.monochrome = Monochrome(film: EvidenceCatalog.stockModel.id)
    let id = try #require(recipe.monochrome?.stock)
    // A warm light: the stock's own sensitivity sees it otherwise than panchromatic film.
    let frame = CIImage(color: CIColor(red: 0.30, green: 0.16, blue: 0.05, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
    #expect(!grader.has(filesFor: recipe))
    let without = try middle(grader, frame, recipe)
    grader.provide(stock: id, EvidenceCatalog.stockModel)
    #expect(grader.has(filesFor: recipe))
    let with = try middle(grader, frame, recipe)
    // As the reference develops it with the stock, and not as without.
    // The grader develops into Rec. 2020 (the frame goes on to HLG), as the reference does here.
    let reference = Develop.apply(SIMD3(0.30, 0.16, 0.05), DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: 1, isRAW: false, stock: EvidenceCatalog.stockModel, display: .rec2020))
    #expect(abs(Double(with.x) - reference.x) < 0.01, "graded \(with), reference \(reference)")
    let plain = Develop.apply(SIMD3(0.30, 0.16, 0.05), DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: 1, isRAW: false, display: .rec2020))
    #expect(abs(with.x - without.x) > 0.01, "the stock changed nothing: \(with) against \(without); reference \(reference) plain \(plain)")
    grader.provide(stock: id, nil)
    #expect(!grader.has(filesFor: recipe))
}
#endif
