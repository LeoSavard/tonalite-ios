// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the diary says of what fails (Sources/Server/DiaryWords.swift): its kind and number, and no name or address,
// since a person sends the diary to someone else.

import Foundation
import Testing

@testable import Server

@Suite("The diary's words for what fails")
struct DiaryWordsTests {
    @Test func aRefusalIsItsNumberNotTheServersSentence() {
        let e = ServerError.refused(status: 403, message: "Marie's album at /photos/2026 is not yours")
        #expect(DiaryWords.why(e) == "the server refused (403)")
        #expect(DiaryWords.why(ServerError.notTonalite) == "the answer was not a Tonalité server's")
        #expect(DiaryWords.why(FootageError.conflict("holiday.mov is there")) == "the server has another file of that name")
        #expect(DiaryWords.why(PanoramaSendError.missing("holiday.dng")) == "a file of it is not on the phone")
        #expect(DiaryWords.why(CancellationError()) == "stopped")
    }

    @Test func whatIOSQuotesIsLeftOut() {
        #expect(DiaryWords.why(ServerError.unreachable("Could not connect to the server.")) == "the server was not reached: Could not connect to the server.")
        // iOS's words for a certificate it does not trust name the address.
        let certificate = "You might be connecting to a server that is pretending to be “photos.example.org” which could put your information at risk."
        #expect(DiaryWords.unquoted(certificate) == "You might be connecting to a server that is pretending to be … which could put your information at risk.")
        #expect(DiaryWords.unquoted("se fait passer pour « photos.example.org », ce qui") == "se fait passer pour …, ce qui")
        #expect(DiaryWords.unquoted("„photos.example.org“ ist") == "… ist")
        #expect(DiaryWords.unquoted("The network connection was lost.") == "The network connection was lost.")
        // A quote never closed: nothing after it.
        #expect(DiaryWords.unquoted("a “photos.example.org") == "a …")
    }

    @Test func anErrorOfTheSystemIsItsDomainAndNumber() {
        let under = NSError(domain: NSPOSIXErrorDomain, code: 28)
        let e = NSError(domain: "NSCocoaErrorDomain", code: 640, userInfo: [NSUnderlyingErrorKey: under, NSLocalizedDescriptionKey: "“holiday.mov” couldn’t be copied"])
        #expect(DiaryWords.why(e) == "NSCocoaErrorDomain 640, under it \(NSPOSIXErrorDomain) 28")
    }

    @Test func sizes() {
        #expect(DiaryWords.size(2_312_000_000) == "2.31 GB")
        #expect(DiaryWords.size(3_400_000) == "3.4 MB")
    }
}
