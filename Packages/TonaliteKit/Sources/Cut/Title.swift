// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Titles over the storyline (the owner, 2026-12-16: "Ready-made styles first, then plain text too. Make the pre-made
// styles as objects that can be moved on the canvas"): an overlay of kind `title` holding its text and how it looks,
// placed by its transform like any overlay, at its own size (a size relative to the frame's height, not fitted to the
// frame). Saved on the overlay as `"title": {text, style, size, colour, box, bold, align}`. The compositor draws it
// (Export's TitleRenderer); the web's timeline page has no titles yet. Colour and tone are the owner's call by eye:
// these presets are a start. Plain Swift, tested on Linux.

import Foundation

extension Project {
    public struct Title: Codable, Equatable, Hashable, Sendable {
        public enum Style: String, Codable, CaseIterable, Sendable {
            case lowerThird = "lower-third", centred, caption, plain

            public var label: String {
                switch self {
                case .lowerThird: "Lower third"
                case .centred: "Centred title"
                case .caption: "Caption"
                case .plain: "Plain text"
                }
            }
        }

        public enum Align: String, Codable, CaseIterable, Sendable {
            case leading, centre, trailing
        }

        public var text: String
        public var style: Style
        /// The text's height, a fraction of the frame's.
        public var size: Double
        /// `#rrggbb`.
        public var colour: String
        /// A dark box behind the text.
        public var box: Bool
        public var bold: Bool
        public var align: Align

        public init(text: String, style: Style, size: Double, colour: String = "#ffffff", box: Bool = false,
                    bold: Bool = false, align: Align = .centre) {
            (self.text, self.style, self.size, self.colour, self.box, self.bold, self.align) = (text, style, size, colour, box, bold, align)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
            style = (try? c.decodeIfPresent(Style.self, forKey: .style)) ?? .plain
            size = min(max(try c.decodeIfPresent(Double.self, forKey: .size) ?? 0.06, 0.01), 0.5)
            colour = try c.decodeIfPresent(String.self, forKey: .colour) ?? "#ffffff"
            box = try c.decodeIfPresent(Bool.self, forKey: .box) ?? false
            bold = try c.decodeIfPresent(Bool.self, forKey: .bold) ?? false
            align = (try? c.decodeIfPresent(Align.self, forKey: .align)) ?? .centre
        }

        /// A style as it comes: its words, size, box and place in the frame.
        public static func preset(_ style: Style) -> (title: Title, place: Transform) {
            switch style {
            case .lowerThird:
                (Title(text: "Name\nWhat they do", style: style, size: 0.045, box: true, bold: true, align: .leading),
                 Transform(x: -0.22, y: 0.3))
            case .centred:
                (Title(text: "Title", style: style, size: 0.1, bold: true), Transform())
            case .caption:
                (Title(text: "Caption", style: style, size: 0.04, box: true), Transform(y: 0.38))
            case .plain:
                (Title(text: "Text", style: style, size: 0.06), Transform())
            }
        }

        /// Its colour as red, green and blue from 0 to 1; white where it can't be read.
        public var rgb: (Double, Double, Double) {
            let hex = colour.hasPrefix("#") ? String(colour.dropFirst()) : colour
            guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return (1, 1, 1) }
            return (Double(v >> 16 & 0xff) / 255, Double(v >> 8 & 0xff) / 255, Double(v & 0xff) / 255)
        }

        /// Its first line, as the timeline names it.
        public var name: String {
            let first = text.split(separator: "\n").first.map(String.init) ?? ""
            return first.isEmpty ? style.label : first
        }
    }

    /// A title laid over the storyline from `atS`, as its style comes, on the lowest free lane from `lane`. Its index.
    @discardableResult
    public mutating func addTitle(_ style: Title.Style, at atS: Double, lane: Int = 0, title: Title? = nil) -> Int {
        let preset = Title.preset(style)
        let k = addOverlay(.title, key: "title", outS: Self.pictureSeconds, at: atS, lane: lane)
        overlays[k].title = title ?? preset.title
        overlays[k].transform = preset.place.isIdentity ? nil : preset.place
        return k
    }
}
