// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A file's bytes for a merge: mapped where the file is on the phone's own disk, read whole where it is on another volume. A drive pulled
// out while a file of it is mapped stops the app at the next byte it looks at (SIGBUS); read, it fails with an error that the merge
// says (the owner, 2027-01-02: "failure recovery after disconnecting the drive whilst its working").

import Foundation

public enum FileBytes {
    public static func of(_ url: URL) throws -> Data { try Data(contentsOf: url, options: canGo(url) ? [] : .mappedIfSafe) }

    /// It is on another volume than the app's own temporary files.
    static func canGo(_ url: URL) -> Bool {
        func volume(_ path: String) -> Int? { (try? FileManager.default.attributesOfItem(atPath: path))?[.systemNumber] as? Int }
        return volume(url.path) != volume(NSTemporaryDirectory())
    }
}
