// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The Metal view the photo is drawn in, for SwiftUI.

import MetalKit
import Render
import SwiftUI

struct PhotoCanvas: UIViewRepresentable {
    let renderer: PhotoRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero)
        view.backgroundColor = .black
        renderer.attach(to: view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
