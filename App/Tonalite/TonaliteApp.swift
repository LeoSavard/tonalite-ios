// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import SwiftUI

@main
struct TonaliteApp: App {
    @Bindable private var server = YourServer.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                // The editor's pairing QR code, read by the camera: `tonalite://pair?server=…&code=…`.
                .onOpenURL { _ = server.open($0) }
                .sheet(isPresented: Binding(get: { server.offered != nil }, set: { if !$0 { server.offered = nil } })) {
                    if let link = server.offered { PairSheet(link: link) }
                }
        }
    }
}
