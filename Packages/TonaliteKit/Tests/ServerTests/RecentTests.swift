// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The server's Recent, with who edited a photo last and without.

import Foundation
import Server
import Testing

@Test func recentReadsWhoEditedLastWhereTheServerSays() throws {
    let json = """
    [{"assetKey":"a","fileName":"a.dng","openedAt":"2026-12-24T19:00:00Z"},
     {"assetKey":"b","fileName":"b.dng","openedAt":"2026-12-24T19:00:00Z","lastEdit":{"at":"2026-12-24T18:00:00Z","by":{"kind":"device","name":"iPhone","self":true}}},
     {"assetKey":"c","fileName":"c.dng","openedAt":"2026-12-24T19:00:00Z","lastEdit":{"at":"2026-12-24T18:00:00Z"}},
     {"assetKey":"d","fileName":"d.dng","openedAt":"2026-12-24T19:00:00Z","lastEdit":"in a form not known"}]
    """
    let r = try JSONDecoder().decode([ServerRecent].self, from: Data(json.utf8))
    #expect(r.count == 4 && r[0].lastEdit == nil && r[3].lastEdit == nil)
    #expect(r[1].lastEdit?.by?.isSelf == true && r[1].lastEdit?.by?.kind == "device")
    #expect(r[2].lastEdit?.at == "2026-12-24T18:00:00Z" && r[2].lastEdit?.by == nil)
}
