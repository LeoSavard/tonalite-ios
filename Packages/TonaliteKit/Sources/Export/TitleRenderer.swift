// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A title's picture (Cut/Title.swift; the owner, 2026-12-16): its words drawn by Core Text in the frame's own pixels, in
// Inter Display (the owner, 2026-12-17: one open font on every device; the server draws with the same files, OFL-1.1),
// its text as high as its size says of the frame's height, at most nine tenths of the frame wide, a dark box behind
// where it has one; drawn once for each look and frame size, then laid over the storyline by the compositor at its own
// size (Transform's `natural`). White is the picture's white, reference white in an HDR timeline, as a photo's is.

#if canImport(CoreText) && canImport(CoreImage)
import CoreGraphics
import CoreImage
import CoreText
import Cut
import Foundation

public final class TitleRenderer: @unchecked Sendable {
    public static let shared = TitleRenderer()
    private let lock = NSLock()
    private var drawn: [Key: CIImage] = [:]

    private struct Key: Hashable {
        let title: Project.Title
        let width: Int
        let height: Int
    }

    /// Inter Display's two faces, read once from the package's own files. (A font descriptor is immutable, safe to
    /// share between threads.)
    nonisolated(unsafe) private static let faces: (regular: CTFontDescriptor?, bold: CTFontDescriptor?) = {
        func face(_ name: String) -> CTFontDescriptor? {
            guard let url = Bundle.module.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return CTFontManagerCreateFontDescriptorFromData(data as CFData)
        }
        return (face("InterDisplay-Regular"), face("InterDisplay-Bold"))
    }()

    /// Inter Display at `size` points, bold or regular; the system's font where the file can't be read.
    public static func font(bold: Bool, size: CGFloat) -> CTFont {
        if let face = bold ? faces.bold : faces.regular { return CTFontCreateWithFontDescriptor(face, size, nil) }
        let system = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        guard bold else { return system }
        return CTFontCreateCopyWithSymbolicTraits(system, size, nil, .traitBold, .traitBold) ?? system
    }

    /// The words laid out for a frame of `frame`: the text, its size, and the room around it.
    private static func layout(_ t: Project.Title, frame: CGSize) -> (framesetter: CTFramesetter, text: CGSize, pad: CGFloat) {
        let points = max(CGFloat(t.size) * frame.height, 4)
        let font = font(bold: t.bold, size: points)
        var alignment: CTTextAlignment = switch t.align {
        case .leading: .left
        case .centre: .center
        case .trailing: .right
        }
        let paragraph = withUnsafeBytes(of: &alignment) { raw in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: raw.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let (r, g, b) = t.rgb
        let colour = CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: colour,
                                           kCTParagraphStyleAttributeName: paragraph]
        let text = CFAttributedStringCreate(nil, (t.text.isEmpty ? " " : t.text) as CFString, attributes as CFDictionary)!
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let pad = t.box ? points * 0.45 : points * 0.15
        let most = CGSize(width: max(frame.width * 0.9 - 2 * pad, points), height: .greatestFiniteMagnitude)
        let fits = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil, most, nil)
        return (framesetter, CGSize(width: ceil(fits.width), height: ceil(fits.height)), pad)
    }

    /// How large the title is drawn in a frame of `frame`, in its pixels: the outline the viewer draws.
    public static func size(_ t: Project.Title, frame: CGSize) -> CGSize {
        let l = layout(t, frame: frame)
        return CGSize(width: l.text.width + 2 * l.pad, height: l.text.height + 2 * l.pad)
    }

    /// The title drawn for a frame of `frame`.
    public func image(_ t: Project.Title, frame: CGSize) -> CIImage {
        let key = Key(title: t, width: Int(frame.width), height: Int(frame.height))
        return lock.withLock {
            if let i = drawn[key] { return i }
            let i = Self.draw(t, frame: frame)
            if drawn.count > 32 { drawn.removeAll() }
            drawn[key] = i
            return i
        }
    }

    private static func draw(_ t: Project.Title, frame: CGSize) -> CIImage {
        let l = layout(t, frame: frame)
        let w = Int(l.text.width + 2 * l.pad), h = Int(l.text.height + 2 * l.pad)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        if t.box {
            let radius = l.pad * 0.6
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55))
            context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        let path = CGPath(rect: CGRect(x: l.pad, y: l.pad, width: l.text.width, height: l.text.height), transform: nil)
        let laid = CTFramesetterCreateFrame(l.framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(laid, context)
        guard let image = context.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: image)
    }
}
#endif
