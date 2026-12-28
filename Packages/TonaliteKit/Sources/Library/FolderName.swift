// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A folder chosen in Files, named as Files names it: its drive, then the folders to it ("iOS-drive/Tonalité"; the owner,
// 2026-12-28: "The path for the external folder should be shown"). iOS mounts what isn't its own under a code that is no
// name, `…/LiveFiles/<what mounts it>/<the drive's code>/Tonalité` (read on the owner's phone, 2026-12-28); the drive's
// name is its volume's. Plain Foundation, tested on Linux.

import Foundation

public enum FolderName {
    /// `path` of a folder, `volume` its volume's name where it has one. A folder of the iPhone's own, or of an app's, is
    /// its own name alone: the way to it says nothing to a person.
    public static func shown(path: String, volume: String?) -> String {
        let parts = path.split(separator: "/").map(String.init)
        let own = parts.last ?? path
        guard let i = parts.firstIndex(of: "LiveFiles"), parts.count > i + 2, let volume, !volume.isEmpty else { return own }
        return ([volume] + parts[(i + 3)...]).joined(separator: "/")
    }

    /// "1.2 TB free of 2 TB"; nil where the drive doesn't say.
    public static func room(free: Int64?, of total: Int64?) -> String? {
        guard let free, free >= 0 else { return nil }
        let size = { (n: Int64) in ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        guard let total, total >= free, total > 0 else { return "\(size(free)) free" }
        return "\(size(free)) free of \(size(total))"
    }
}
