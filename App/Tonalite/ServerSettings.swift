// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Settings → Your server, and pairing: the phone's half of tonality-editor's Settings → Devices
// (web/src/lib/modules/devices/Devices.svelte), whose words it answers. A pairing code arrives as the editor's QR
// code, read by the camera (a `tonalite://pair` link), or typed; either way the person says yes before anything is
// sent.

import Server
import SwiftUI
import UIKit

struct YourServerSection: View {
    @Bindable private var server = YourServer.shared
    @State private var pairing = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your server").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
            Group {
                if let paired = server.pairing {
                    pairedView(paired)
                } else {
                    Text("Your own Tonalité server can make masks and full-size exports for this iPhone.")
                    Text("Nothing is sent to it until you pair one.")
                    Text("In the server’s editor, open Settings → Devices → Connect a phone.")
                    Text("Point this iPhone’s camera at the code there, or pair by hand:")
                    Button { pairing = true } label: { Text("Pair with a server").padding(.horizontal, 12) }
                        .controlButton(.primary)
                        .identified("server.pair")
                }
            }
            .font(.subheadline)
            .foregroundStyle(Color.fg2)
        }
        .sheet(isPresented: $pairing) { PairSheet(link: nil) }
        .task(id: server.pairing?.deviceId) { if server.pairing != nil { await server.refresh() } }
    }

    @ViewBuilder private func pairedView(_ paired: YourServer.Pairing) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(paired.server.host() ?? paired.server.absoluteString)
                .font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
            Text("This iPhone is “\(paired.name)” there.").font(.caption)
            Text(status).font(.caption).foregroundStyle(warning ? Color.warning : Color.fg2)
                .identified("server.status")
            // Which build the server runs, beside this iPhone's at the top of Settings (the owner, 2026-12-19).
            if case let .ready(caps) = server.state, let build = caps.build {
                Text("Tonalité \(build.version) · build \(build.revision)")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.fg2)
                    .textSelection(.enabled)
                    .identified("server.build")
            }
            if case .ready = server.state {
                Text(server.hasLibrary
                    ? "It may open and edit the photos on the server (Photos → From your server)."
                    : "To open the server’s photos from this iPhone, allow it in the server’s Settings → Devices.")
                    .font(.caption).foregroundStyle(Color.fg2)
                    .identified("server.library")
            }
            if server.whereFilesGo() != nil {
                WhereFilesGoView().padding(.top, 8)
                Text("Set on the server, in Settings → Storage.").font(.caption).foregroundStyle(Color.fg2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        HStack(spacing: 8) {
            if server.state == .removed {
                Button { pairing = true } label: { Text("Pair again").padding(.horizontal, 12) }.controlButton(.primary)
            } else {
                Button { Task { await server.refresh() } } label: { Text("Check again").padding(.horizontal, 12) }
                    .controlButton(.panel)
                    .disabled(server.state == .checking)
            }
            Button {
                busy = true
                Task {
                    await server.unpair()
                    busy = false
                }
            } label: {
                Text("Unpair").padding(.horizontal, 12)
            }
            .controlButton(.panel)
            .disabled(busy)
            .identified("server.unpair")
        }
    }

    private var status: String {
        switch server.state {
        case .notPaired, .checking: "Checking…"
        case let .ready(caps):
            caps.has("masks")
                ? "Ready. It has the model masks\(caps.has("depth") ? " and depth effects" : "")."
                : "Ready. It has no model masks: its installer adds them (Model masks)."
        case let .unreachable(why): why
        case .removed: "Removed in the server’s Settings → Devices. Pair again to use it."
        }
    }

    private var warning: Bool {
        switch server.state {
        case .unreachable, .removed: true
        default: false
        }
    }
}

/// Pairing: a link from the editor's QR code, to say yes to, or the server and code typed in.
struct PairSheet: View {
    /// Offered by a link; nil to type them.
    let link: PairLink?
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @State private var name = UIDevice.current.name
    @State private var error: String?
    @State private var busy = false

    private var typed: PairLink? {
        PairLink(server: address, code: code, allowLoopbackHTTP: YourServer.allowLoopbackHTTP)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let link {
                        Text("Pair with \(link.server.host() ?? link.server.absoluteString)?")
                            .font(.title3.weight(.medium)).foregroundStyle(Color.fg)
                        Text("Pair only with your own server: this iPhone will be able to send it work.")
                        Text("You can unpair here, or remove it in the server’s Settings → Devices.")
                    } else {
                        Text("From the server’s editor: Settings → Devices → Connect a phone shows these.")
                        field("Server", text: $address, prompt: "photos.example.com")
                            .textContentType(.URL)
                            .keyboardType(.URL)
                        field("Code", text: $code, prompt: "32 letters and digits")
                            .font(.subheadline.monospaced())
                    }
                    field("This iPhone’s name there", text: $name, prompt: "iPhone")
                    if let error {
                        Text(error).foregroundStyle(Color.warning).identified("pair.error")
                    }
                    Button {
                        Task { await pair() }
                    } label: {
                        Text(busy ? "Pairing…" : "Pair").frame(maxWidth: .infinity)
                    }
                    .controlButton(.primary)
                    .disabled(busy || (link ?? typed) == nil)
                    .identified("pair.confirm")
                }
                .font(.subheadline)
                .foregroundStyle(Color.fg2)
                .padding(16)
            }
            .background(Color.ground)
            .navigationTitle("Your server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.tint(Color.fg) }
            }
        }
        .presentationDetents([.large])
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption)
            TextField(label, text: text, prompt: Text(prompt))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Color.fg)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                .identified("pair.\(label)")
        }
    }

    private func pair() async {
        guard let target = link ?? typed else { return }
        busy = true
        error = nil
        do {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            try await YourServer.shared.pair(target, name: trimmed.isEmpty ? "iPhone" : trimmed)
            dismiss()
        } catch {
            self.error = "\(error)"
        }
        busy = false
    }
}
