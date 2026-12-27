// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Match the camera on the device: the camera's own rendering of a RAW against this app's, both 240 pixels wide, the
// app's developed on the GPU for every look the fit tries (Match/MatchCamera.swift does the fitting).

#if canImport(CoreImage) && canImport(Metal)
import ColorScience
import Decode
import Develop
import Foundation
import Match
import Metal
import Render

public enum CameraMatch {
    public enum Failure: Error, CustomStringConvertible {
        case notRAW

        public var description: String {
            switch self {
            case .notRAW: "Match the camera needs a RAW photo: other files already are the camera's rendering."
            }
        }
    }

    public struct Outcome: Sendable {
        public let fit: MatchCamera.Result
        public let from: ImageDecoder.CameraRendering
    }

    /// Fits a look to `url`'s camera rendering, starting from `start` with its white balance as shot; a ProRAW with its
    /// own tone map as `start` says (`EditRecipe.cameraToneMap`), as it is shown.
    public static func run(
        url: URL, start: EditRecipe, gpu: GPU, decoder: ImageDecoder,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> Outcome {
        guard ImageDecoder.isRAW(url) else { throw Failure.notRAW }
        // The proxy: 240 pixels across, whichever way up the photo is.
        let toneMap = start.cameraToneMap
        let probe = try decoder.decode(url, maxDimension: 64, toneMap: toneMap)
        let aspect = Double(probe.texture.width) / Double(max(probe.texture.height, 1))
        let longEdge = aspect >= 1 ? MatchCamera.compareWidth : Int((Double(MatchCamera.compareWidth) / aspect).rounded())
        let proxy = try decoder.decode(url, maxDimension: longEdge, toneMap: toneMap)
        let width = proxy.texture.width, height = proxy.texture.height
        guard let camera = try decoder.cameraRendering(url, width: width, height: height) else { throw Failure.notRAW }
        let develop = try OffscreenDevelop(gpu: gpu)
        var startLook = start
        startLook.whiteBalance = nil
        let fit = try await MatchCamera.fit(
            start: startLook, camera: MatchImage(width: width, height: height, data: camera.rgba),
            render: { recipe in
                let p = DevelopParameters(recipe, asShot: proxy.asShot, headroom: 1, isRAW: true)
                return MatchImage.fromLinear(
                    try develop.develop(proxy.texture, parameters: p), space: p.display.colorSpace, width: width, height: height)
            },
            progress: progress)
        return Outcome(fit: fit, from: camera.from)
    }
}
#endif
