// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import SwiftUI

@main
struct TonaliteApp: App {
    @Bindable private var server = YourServer.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                // A photo shared from another app (a file), or the editor's pairing QR code, read by the camera:
                // `tonalite://pair?server=…&code=…`.
                .onOpenURL { url in
                    if !SharedInbox.shared.take(url) { _ = server.open(url) }
                }
                .sheet(isPresented: Binding(get: { server.offered != nil }, set: { if !$0 { server.offered = nil } })) {
                    if let link = server.offered { PairSheet(link: link) }
                }
        }
    }
}
