// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The note the editor shows under "Opening the photo" while a RAW's kernels are compiled for the first time with this
// build of the app (docs/DESIGN.md, "The camera's kernels": the note on the first open). The kernels the phone's RAW
// decode runs are compiled on the device when first used; iOS keeps them in its own cache, which a new install or an
// update of the app starts cold. So the first RAW opened with each build is slow, and every one after is fast. Once a
// photo is shown with its kernels made, the build is recorded and the note is not shown again until the next build.
// Plain Foundation, no GPU: the decision is tested on its own (RenderTests' FirstOpenNoteTests).

import Foundation

public struct FirstOpenNote {
    /// The owner's words, 2026-12-23.
    public static let text = "The first time opening a photo is longer. It will be faster every time after."
    /// Where the build that last compiled the kernels is kept. A launch argument `-TonaliteFirstOpenSeen ""` clears it
    /// for that launch (the crawl's FirstOpenCrawl).
    public static let key = "TonaliteFirstOpenSeen"

    private let defaults: UserDefaults
    /// The app's build, as Settings shows it (version, build number, commit).
    public let build: String

    public init(build: String, defaults: UserDefaults = .standard) {
        self.build = build
        self.defaults = defaults
    }

    /// Whether to show the note for a photo about to be decoded: a RAW (the only decode that runs the kernels), while
    /// this process has not made them yet (`kernelsReady`), with a build that has not been recorded.
    public func shows(raw: Bool, kernelsReady: Bool) -> Bool {
        raw && !kernelsReady && defaults.string(forKey: Self.key) != build
    }

    /// Records the build once a photo is shown with the kernels made: the note is not shown again for it.
    public func record() {
        defaults.set(build, forKey: Self.key)
    }
}
