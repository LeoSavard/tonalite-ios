// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// "Where files go on <server>": before something is sent, where your server will file it, in the server's own words
// (tonality-editor's docs/UI.md, "Storage: where files go", its S-72; the owner, 2026-12-26). Each server is set its own
// way, on the web (Settings → Storage): the phone shows its label and example as they come, files nothing by them and
// sets nothing. A server older than that shows nothing here.

import Server
import SwiftUI

struct WhereFilesGoView: View {
    /// The kinds about to go (`WhereFilesGo.takes`…); nil for every kind the server takes.
    var kinds: [String]?
    /// The day of what goes, `yyyy-mm-dd`: the server files by it. Nil for today.
    var day: String?
    @State private var server = YourServer.shared

    private var shown: [WhereFilesGo.Kind] {
        guard let answer = server.whereFilesGo(day) else { return [] }
        return kinds.map { $0.compactMap(answer.kind) } ?? answer.kinds
    }

    var body: some View {
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Where files go on \(server.pairing?.server.host() ?? "your server")")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.fg2)
                    .accessibilityAddTraits(.isHeader)
                ForEach(shown) { k in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(k.label).font(.caption).foregroundStyle(Color.fg2)
                        Text(k.example).font(.footnote).foregroundStyle(Color.fg)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .identified("storage.\(k.kind)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension View {
    /// On what offers a send: where it would go is read again as it is offered, for another day, from another server, and
    /// after another save of its settings.
    func readsWhereFilesGo(_ day: String? = nil) -> some View { modifier(ReadsWhereFilesGo(day: day)) }
}

private struct ReadsWhereFilesGo: ViewModifier {
    let day: String?
    @State private var server = YourServer.shared

    private struct Asked: Equatable {
        let device: String?
        let day: String?
        let says: Capabilities.Storage?
    }

    func body(content: Content) -> some View {
        content.task(id: Asked(device: server.pairing?.deviceId, day: day, says: server.saysWhereFilesGo)) {
            await server.readWhereFilesGo(day)
        }
    }
}
