// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: an export through a film stock (tonality-editor, crates/color/src/stock.rs and the worker's
// crates/worker/src/stocks.rs `for_edit`: an export renders with the stock its edit names), against the reference.
// The develop kernel itself is held to the reference by the evidence case `develop.raw-sdr-stock-64x64`.

#if canImport(Metal)
import ColorScience
import CoreGraphics
import Develop
import Evidence
import Export
import Foundation
import ImageIO
import Render
import Testing

@Suite("A film stock, exported")
struct StockRenderTests {
    @Test("An export takes the stock it is given, and renders as panchromatic film without it")
    func export() throws {
        let gpu = try GPU()
        let (w, h) = (32, 24)
        // A red the synthetic stock and the panchromatic class see differently.
        let pixel: [UInt8] = [200, 40, 30, 255]
        let source = try writePNG((0..<(w * h)).flatMap { _ in pixel }, width: w, height: h)
        defer { try? FileManager.default.removeItem(at: source) }
        let exporter = try Exporter(gpu: gpu)
        let model = EvidenceCatalog.stockModel
        var recipe = EditRecipe()
        recipe.monochrome = Monochrome(film: model.id)

        func exported(_ stock: StockModel?) throws -> Int {
            let tiff = FileManager.default.temporaryDirectory.appendingPathComponent("stock-\(UUID()).tif")
            defer { try? FileManager.default.removeItem(at: tiff) }
            try exporter.render(source: source, recipe: recipe, settings: ExportSettings(format: .tiff), to: tiff, stock: stock)
            let t = try #require(CGImageSourceCreateWithURL(tiff as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(t, 0, nil))
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = try #require(CGContext(
                data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return Int(rgba[4 * (h / 2 * w + w / 2)])
        }
        func expected(_ stock: StockModel?) -> Int {
            let linear = RGB(SRGB.decode(200.0 / 255), SRGB.decode(40.0 / 255), SRGB.decode(30.0 / 255))
            // The export develops into the file's space, sRGB here: the reference does the same.
            let p = DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: 1, isRAW: false, stock: stock, display: .srgb)
            let out = Develop.apply(RGBColorSpace.sRGB.conversion(to: .rec2020) * linear, p)
            return Int((SRGB.encode(out.x) * 255).rounded())
        }
        let (with, without) = (try exported(model), try exported(nil))
        #expect(abs(with - expected(model)) <= 1, "with the stock: \(with), expected \(expected(model))")
        #expect(abs(without - expected(nil)) <= 1, "without it: \(without), expected \(expected(nil))")
        #expect(abs(expected(model) - expected(nil)) > 4, "the stock sees this red as the class does")
        // Another stock's model is not the edit's.
        var other = model
        other.id = "another"
        #expect(try exported(other) == without)
    }
}
#endif
