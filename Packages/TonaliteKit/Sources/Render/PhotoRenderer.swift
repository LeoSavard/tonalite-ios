// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Draws the photo being edited into an MTKView, on demand, in extended dynamic range.

#if canImport(MetalKit)
import ColorScience
import Metal
import MetalKit
import QuartzCore

/// Owns the view's drawing. The view draws only when something changes (`setNeedsDisplay`), not every frame.
@MainActor
public final class PhotoRenderer: NSObject, MTKViewDelegate {
    public let gpu: GPU
    private let present: PresentKernel

    /// The photo, linear Rec. 2020.
    public var image: MTLTexture? { didSet { view?.requestDraw() } }
    /// Exposure for viewing, in stops.
    public var stops: Float = 0 { didSet { view?.requestDraw() } }

    private weak var view: MTKView?

    public init(gpu: GPU) throws {
        self.gpu = gpu
        present = try PresentKernel(gpu: gpu)
    }

    /// Sets the view up for linear, extended-range output in Display P3, and takes over its drawing.
    public func attach(to view: MTKView) {
        view.device = gpu.device
        view.colorPixelFormat = .rgba16Float
        view.framebufferOnly = false  // the present kernel writes the drawable from a compute pass
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.autoResizeDrawable = true
        if let layer = view.layer as? CAMetalLayer {
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            layer.wantsExtendedDynamicRangeContent = true
        }
        view.delegate = self
        self.view = view
        view.requestDraw()
    }

    public nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { view.requestDraw() }
    }

    public nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { render(view) }
    }

    private func render(_ view: MTKView) {
        guard let drawable = view.currentDrawable, let commands = gpu.queue.makeCommandBuffer() else { return }
        commands.label = "photo view"
        let target = drawable.texture
        if let image {
            let placement = PresentKernel.fit(
                CGSize(width: image.width, height: image.height),
                in: CGSize(width: target.width, height: target.height))
            present.encode(into: commands, source: image, destination: target, placement: placement, stops: stops)
        } else {
            present.encode(into: commands, source: blank, destination: target, placement: .zero)
        }
        commands.present(drawable)
        commands.commit()
    }

    /// A 1×1 texture to bind when there is no photo; the kernel draws only the background then.
    private lazy var blank: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        return gpu.device.makeTexture(descriptor: d)!
    }()
}
#endif

#if canImport(MetalKit)
extension MTKView {
    /// Asks for one draw, on iOS and macOS alike.
    func requestDraw() {
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }
}
#endif
