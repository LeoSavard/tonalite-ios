// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the app's diary says of the server and of what fails (Library's Diary.swift; docs/DESIGN.md, "Report a
// problem"). A person sends the diary to someone else, so what goes in is what kind of thing happened, by its number
// where it has one, never the sentence the screen shows: the server's own sentences may name a file, a folder, an
// album or a person, and iOS's name the file or the address they are about. What an error was in full, the server's log
// has. No web counterpart: the web's server keeps its own log. Plain Foundation, tested on Linux.

import Foundation

public enum DiaryWords {
    /// Why something failed: its kind, and its number.
    public static func why(_ error: any Error) -> String {
        switch error {
        case is CancellationError: return "stopped"
        case let e as ServerError:
            return switch e {
            case .refused(let status, _): "the server refused (\(status))"
            case .unreachable(let why): "the server was not reached: \(unquoted(why))"
            case .notTonalite: "the answer was not a Tonalité server's"
            }
        case let e as FootageError:
            return switch e {
            case .damaged: "it arrived damaged"
            case .conflict: "the server has another file of that name"
            }
        case let e as FolderSendError:
            return switch e {
            case .gone: "the folder is no longer there"
            case .lost: "the connection was lost for good"
            }
        case let e as PanoramaSendError:
            return switch e {
            case .refused: "the server refused a file of it"
            case .missing: "a file of it is not on the phone"
            case .planGone: "the server lost track of it"
            }
        default:
            // Its domain and number, and those of what is under it: the words name files.
            let e = error as NSError
            let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { ", under it \($0.domain) \($0.code)" } ?? ""
            return "\(e.domain) \(e.code)\(under)"
        }
    }

    /// A sentence of iOS's without what it quotes: a name or an address stands between quotes in each of its languages.
    static func unquoted(_ sentence: String) -> String {
        let closing: [Character: Character] = ["“": "”", "«": "»", "„": "“", "\"": "\"", "‘": "’"]
        var out = "", until: Character?
        for c in sentence {
            if let end = until {
                if c == end { until = nil }
            } else if let end = closing[c] {
                until = end
                out += "…"
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// Bytes, the same in every language: "2.31 GB".
    public static func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.2f GB", Double(bytes) / 1e9) : String(format: "%.1f MB", Double(bytes) / 1e6)
    }

    static func seconds(since start: Date) -> String { String(format: "%.0f s", Date().timeIntervalSince(start)) }
}
