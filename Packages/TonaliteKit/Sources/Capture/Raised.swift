// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What Apple's camera framework raises. It says no to a change of a session (an input, an output, a format, a start
// while another camera still holds the lens) by raising an Objective-C exception, which Swift cannot catch: the app
// stops there (the owner's report, 2026-12-30, as the front camera was opened). Each such call is made through here:
// what it raised is said in the diary, and is an error to the caller or nothing more than those words, never the end
// of the app. One call of the framework at a time (Catching.h says why). No web counterpart.

#if canImport(ObjectiveC)
import Catching
import Foundation

public enum Raised {
    /// Runs one call of the framework: what it raised is said, then thrown as an error whose words are `what` and the
    /// framework's reason.
    public static func caught(_ what: String, _ say: (String) -> Void, _ body: () -> Void) throws {
        guard let why = raised(what, say, body) else { return }
        throw NSError(domain: "Capture.Raised", code: 2, userInfo: [NSLocalizedDescriptionKey: why])
    }

    /// The same where there is nothing to do about it but to say it and go on (a camera being put back as it was, or
    /// let go of): whether the call went through.
    @discardableResult
    public static func tried(_ what: String, _ say: (String) -> Void, _ body: () -> Void) -> Bool {
        raised(what, say, body) == nil
    }

    private static func raised(_ what: String, _ say: (String) -> Void, _ body: () -> Void) -> String? {
        guard let e = TonaliteCaught(body) else { return nil }
        let why = "\(what): \(e.name.rawValue): \(e.reason ?? "no reason given")"
        say("RAISED, " + why)
        return why
    }
}
#endif
