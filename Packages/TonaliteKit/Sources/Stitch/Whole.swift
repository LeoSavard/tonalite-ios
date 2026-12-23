// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where a merged picture is whole (docs/PANORAMA.md, "Write"): the largest rectangle every pixel of which some frame
// saw. A merge keeps all it drew, the parts no frame saw black around it; its file says this rectangle as the crop
// an editor starts with (DNG's DefaultUserCrop, `LinearDNGWriter`), so that the picture opens whole and a person
// who wants the rest undoes the crop (the owner, 2026-12-23). The server's port finds the same rectangle of the same
// picture (tonality-editor, crates/merge/src/stitch/whole.rs), and the contract holds the two together.
//
// Found a row at a time, as the picture is drawn in bands and never held: for each column, how many rows up from
// this one were seen; under that skyline the largest rectangle standing on this row, by a stack of the columns
// still rising (the classic largest rectangle in a histogram). Of several as large the first met is kept: the one
// that ends highest, and of those ending on one row the first the stack gives up. The server's is the same loop, so
// the two keep the same one (the tests on both sides sum what they find of the same masks).

extension Stitcher {
    /// A rectangle of a picture in its pixels; `x1` and `y1` are past its last ones.
    public struct Rectangle: Sendable, Equatable {
        public var x0: Int
        public var y0: Int
        public var x1: Int
        public var y1: Int

        public init(x0: Int, y0: Int, x1: Int, y1: Int) {
            (self.x0, self.y0, self.x1, self.y1) = (x0, y0, x1, y1)
        }

        public var width: Int { x1 - x0 }
        public var height: Int { y1 - y0 }
    }

    /// The largest rectangle of seen pixels, given the picture's rows from the top.
    struct Whole {
        let width: Int
        private var heights: [Int]
        private var stack: [Int] = []
        private var rows = 0
        private var area = 0
        private var best = Rectangle(x0: 0, y0: 0, x1: 0, y1: 0)

        init(width: Int) {
            self.width = width
            heights = [Int](repeating: 0, count: width)
            stack.reserveCapacity(width + 1)
        }

        /// The next row down: for each of its pixels, whether a frame saw it (not 0).
        mutating func add(_ seen: UnsafeBufferPointer<UInt8>) {
            precondition(seen.count >= width, "a row of the picture's width")
            let y = rows
            rows += 1
            heights.withUnsafeMutableBufferPointer { h in
                for x in 0..<width { h[x] = seen[x] != 0 ? h[x] + 1 : 0 }
                stack.removeAll(keepingCapacity: true)
                for x in 0...width {
                    let here = x < width ? h[x] : 0
                    while let top = stack.last, h[top] > here {
                        stack.removeLast()
                        let left = stack.last.map { $0 + 1 } ?? 0
                        let a = h[top] * (x - left)
                        if a > area {
                            area = a
                            best = Rectangle(x0: left, y0: y + 1 - h[top], x1: x, y1: y + 1)
                        }
                    }
                    stack.append(x)
                }
            }
        }

        /// The rectangle, once every row is given: nil where it is all of the picture, or nothing was seen.
        var rectangle: Rectangle? {
            area == 0 || area == width * rows ? nil : best
        }
    }
}
