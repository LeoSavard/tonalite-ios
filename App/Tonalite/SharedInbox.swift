// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo another app shared to Tonalité (Immich's share menu, Files, Mail), on its way to the editor: the platform's
// stand-in for the web editor opening a file from a folder or from Immich. iOS copies the file into the app's
// Documents/Inbox and opens the app with its URL; the editor keeps it (ReceivedFiles) and opens it.

import Foundation
import Observation

@MainActor @Observable
final class SharedInbox {
    static let shared = SharedInbox()

    /// The file waiting for the editor.
    var pending: URL?

    /// Takes a URL the app was opened with, if it is a file: the editor opens it.
    func take(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        pending = url
        return true
    }

    /// The copy iOS made for the app, once kept or refused. Only the app's own inbox: a file opened in place (or a
    /// test's file) is never removed.
    nonisolated static func discard(_ url: URL) {
        guard let documents = try? FileManager.default
                .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        else { return }
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(inbox) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
