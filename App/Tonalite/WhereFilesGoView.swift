// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Before anything a person sends goes to your server: what, how much, and where the server will file each kind of it,
// then Send or not (the owner, 2026-12-28: paths "shown only when transferring files to the server to keep the page light
// […] the path for each type of file is shown before the confirmation step"). One sheet, for takes, videos and panoramas;
// what goes by itself (Settings → Camera) asks nothing, as it was asked for once.
//
// The places are the server's own words (tonality-editor's docs/UI.md, "Storage: where files go", its S-72; the owner,
// 2026-12-26), read as the sheet opens. Each server is set its own way, on the web (Settings → Storage): the phone shows
// its label and example as they come, files nothing by them and sets nothing. A server older than that has none to show.

import Server
import SwiftUI

/// What is about to go, and what sends it.
struct ToSend: Identifiable {
    let id = UUID()
    /// "3 takes", a video's name.
    let what: String
    let bytes: Int64?
    /// As the server names what goes (`WhereFilesGo.takes`…).
    let kinds: [String]
    /// The day of what goes, `yyyy-mm-dd`: the server files by it. Nil for today.
    let day: String?
    let send: () -> Void
}

extension View {
    func sendSheet(_ asked: Binding<ToSend?>) -> some View { sheet(item: asked) { SendSheet(asked: $0) } }
}

private struct SendSheet: View {
    let asked: ToSend
    @State private var server = YourServer.shared
    @State private var reading = true
    @Environment(\.dismiss) private var dismiss

    private var places: [WhereFilesGo.Kind] {
        guard let answer = server.whereFilesGo(asked.day) else { return [] }
        return asked.kinds.compactMap(answer.kind)
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        LabeledContent(asked.what, value: asked.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
                            .identified("send.what")
                    } footer: {
                        if !Conditions.shared.onWiFi {
                            Text("This iPhone isn’t on Wi-Fi: this may use mobile data.").font(.footnote).foregroundStyle(Color.warning)
                                .identified("send.mobileData")
                        }
                    }
                    if !places.isEmpty {
                        Section("Where files go on \(server.pairing?.server.host() ?? "your server")") {
                            ForEach(places) { k in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(k.label).font(.caption).foregroundStyle(Color.fg2)
                                    Text(k.example).font(.footnote).foregroundStyle(Color.fg)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .accessibilityElement(children: .combine)
                                .identified("storage.\(k.kind)")
                            }
                        }
                    } else if reading, server.saysWhereFilesGo != nil {
                        Section("Where files go") { ProgressView().accessibilityLabel("Asking your server") }
                    }
                }
                .listRowBackground(Color.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Send to your server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.tint(Color.fg).identified("send.cancel") }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                        asked.send()
                    } label: { Text("Send").fontWeight(.semibold).foregroundStyle(Color.ground) }
                        .buttonStyle(.glassProminent)
                        .tint(Color.fg)
                        .identified("send.start")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
        .task {
            await server.readWhereFilesGo(asked.day)
            reading = false
        }
    }
}
