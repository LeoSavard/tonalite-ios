// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A camera's handler holds neither the camera nor the screen's model (Capture's Handler.swift): on 2026-12-30 the photo
// camera's fast flash handler held both, and no photo camera was ever freed.

import Capture
import Foundation
import Testing

private final class Model: @unchecked Sendable {
    var said: [Int] = []
}

/// Keeps its handler, as a camera does.
private final class Camera: @unchecked Sendable {
    var on: (@Sendable (Int) -> Void)?
}

@Test @MainActor func aCameraThatKeepsItsHandlerIsFreed() async {
    let model = Model()
    weak var freed: Camera?
    do {
        let camera = Camera()
        camera.on = Handler.weakly(model, camera) { model, _, v in model.said.append(v) }
        freed = camera
        // From another thread, as the camera calls: the model hears it on the main thread.
        let on = camera.on
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            Thread {
                on?(7)
                c.resume()
            }.start()
        }
        for _ in 0..<200 where model.said.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.said == [7])
    }
    #expect(freed == nil, "the camera is kept by its own handler")
}

@Test @MainActor func aHandlerCalledAfterItsCameraIsGoneDoesNothing() async {
    let model = Model()
    var camera: Camera? = Camera()
    let on = Handler.weakly(model, camera!) { model, _, v in model.said.append(v) }
    camera = nil
    on(1)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(model.said.isEmpty)
    // And the model is not kept either.
    weak var gone: Model?
    let kept: @Sendable (Int) -> Void
    do {
        let other = Model(), cam = Camera()
        gone = other
        kept = Handler.weakly(other, cam) { _, _, _ in }
    }
    #expect(gone == nil, "the model is kept by a camera's handler")
    kept(2)
}
