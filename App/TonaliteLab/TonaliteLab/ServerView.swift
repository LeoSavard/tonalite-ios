// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité Lab, the test app (docs/LAB.md), which began as Tonalité NLE's OpenGateLab.
//
// Your server: the phone's half of Tonalité's Settings → Devices (docs/APP.md, "The server connection"; modelled on
// Tonalité for iPhone's ServerSettings.swift). The pairing code arrives as the editor's QR code, read here by the app's
// own scanner (the app does not claim the `tonalite://` links, which Tonalité for iPhone opens), or typed. Either way
// the person says yes before anything is sent. Once paired, the screen says what the server offers: above all whether
// it takes footage into its videos folder. Uploads come next (docs/APP.md, step 5).

import AVFoundation
import Capture
import Server
import SwiftUI
import UIKit

struct ServerView: View {
    @Bindable private var server = YourServer.shared
    @State private var scanning = false
    @State private var typing = false
    /// A link the scanner read, waiting for the person's yes.
    @State private var offered: PairLink?
    @State private var busy = false

    var body: some View {
        List {
            Group {
                if let paired = server.pairing {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(paired.server.host() ?? paired.server.absoluteString).font(.headline)
                            Text("This iPhone is “\(paired.name)” there, since \(paired.pairedAt.formatted(date: .abbreviated, time: .omitted)).")
                                .font(.footnote).foregroundStyle(Color.fg2)
                        }
                        Text(status).font(.footnote).foregroundStyle(warning ? Color.warning : Color.fg)
                            .accessibilityIdentifier("server.status")
                        if case let .ready(caps) = server.state { offers(caps) }
                    } header: {
                        Text("Paired")
                    }
                    Section {
                        if server.state == .removed {
                            Button("Pair again") { scanning = true }
                        } else {
                            Button("Check again") { Task { await server.refresh() } }
                                .disabled(server.state == .checking)
                        }
                        Button("Unpair", role: .destructive) {
                            busy = true
                            Task {
                                await server.unpair()
                                busy = false
                            }
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("server.unpair")
                    } footer: {
                        Text("Unpairing removes this iPhone from the server too, if it can be reached.")
                    }
                } else {
                    Section {
                        Text("Your own Tonalité server can take your takes into its videos folder and do the work the phone does slowly: the full develop, proxies and exports. Nothing is sent to it until you pair one.")
                            .font(.footnote)
                        Button { scanning = true } label: {
                            Label("Scan the server’s code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .controlButton(.primary)
                        .accessibilityIdentifier("server.scan")
                        Button("Type the address and code") { typing = true }
                            .accessibilityIdentifier("server.pair")
                    } footer: {
                        Text("On the server’s editor, open Settings → Devices → Connect a phone.")
                    }
                }
            }
            .listRowBackground(Color.panel)
        }
        .navigationTitle("Your server")
        .task(id: server.pairing?.deviceId) { if server.pairing != nil { await server.refresh() } }
        .sheet(isPresented: $scanning) {
            ScanSheet { text in
                if let link = server.link(text) {
                    scanning = false
                    offered = link
                    return true
                }
                return false
            }
        }
        .sheet(isPresented: $typing) { PairSheet(link: nil) }
        .sheet(item: $offered) { PairSheet(link: $0) }
    }

    @ViewBuilder private func offers(_ caps: Capabilities) -> some View {
        if caps.takesFootage {
            Label("Takes footage into its videos folder" + (caps.footage?.limit.map { ", files up to \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))" } ?? ""),
                  systemImage: "checkmark.circle")
                .font(.footnote)
        } else {
            Label(caps.footage == nil
                  ? "This server is older than the footage intake: update Tonalité to send it takes."
                  : "It has no videos folder yet: `[devices] videos` in its config names one.",
                  systemImage: "exclamationmark.circle")
                .font(.footnote).foregroundStyle(Color.warning)
        }
        Text("Tonalité \(caps.version) · modules: \(caps.modules.joined(separator: ", "))")
            .font(.caption).foregroundStyle(Color.muted)
    }

    private var status: String {
        switch server.state {
        case .notPaired, .checking: "Checking…"
        case .ready: "Ready."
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

extension PairLink: @retroactive Identifiable {
    public var id: String { server.absoluteString + code }
}

/// Pairing: a link from the editor's QR code, to say yes to, or the server and code typed in.
struct PairSheet: View {
    /// Offered by the scanner; nil to type them.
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
            Form {
                Group {
                    Section {
                        if let link {
                            Text("Pair with \(link.server.host() ?? link.server.absoluteString)?").font(.headline)
                            Text("This iPhone will be able to send that server its takes and ask it for the work the phone does slowly. Pair only with your own server. You can unpair here, or remove it in the server’s Settings → Devices.")
                                .font(.footnote)
                        } else {
                            TextField("Server", text: $address, prompt: Text("photos.example.com"))
                                .textContentType(.URL).keyboardType(.URL)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityIdentifier("pair.Server")
                            TextField("Code", text: $code, prompt: Text("32 letters and digits"))
                                .font(.body.monospaced())
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityIdentifier("pair.Code")
                        }
                    } footer: {
                        if link == nil { Text("From the server’s editor: Settings → Devices → Connect a phone shows these.") }
                    }
                    Section("This iPhone’s name there") {
                        TextField("Name", text: $name, prompt: Text("iPhone")).accessibilityIdentifier("pair.Name")
                    }
                    if let error {
                        Section { Text(error).foregroundStyle(Color.warning).accessibilityIdentifier("pair.error") }
                    }
                    Section {
                        Button {
                            Task { await pair() }
                        } label: {
                            Text(busy ? "Pairing…" : "Pair").frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .controlButton(.primary)
                        .disabled(busy || (link ?? typed) == nil)
                        .accessibilityIdentifier("pair.confirm")
                    }
                }
                .listRowBackground(Color.panel)
            }
            .neutralList()
            .navigationTitle("Your server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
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

/// The camera, reading QR codes until `found` takes one.
struct ScanSheet: View {
    /// Told each code read; true once it is the one wanted.
    let found: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var note = "Point the camera at the code on the server’s Settings → Devices."

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                QRScanner { text in
                    if !found(text) { note = "That code isn’t a Tonalité pairing code." }
                }
                .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
                .aspectRatio(1, contentMode: .fit)
                Text(note).font(.footnote).foregroundStyle(Color.fg2).multilineTextAlignment(.center)
                Spacer()
            }
            .padding()
            .background(Color.ground)
            .navigationTitle("Scan the code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// The back camera's picture, with each QR code it reads handed to `read` on the main thread.
struct QRScanner: UIViewRepresentable {
    let read: (String) -> Void

    func makeUIView(context: Context) -> ScannerView {
        let v = ScannerView()
        v.read = read
        v.start()
        return v
    }

    func updateUIView(_ v: ScannerView, context: Context) { v.read = read }

    static func dismantleUIView(_ v: ScannerView, coordinator: ()) { v.stop() }
}

final class ScannerView: UIView, AVCaptureMetadataOutputObjectsDelegate {
    var read: (String) -> Void = { _ in }
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "server.scanner")
    private var last: String?

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    private var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    func start() {
        preview.videoGravity = .resizeAspectFill
        preview.session = session
        queue.async { [self] in
            guard let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam),
                  session.canAddInput(input) else { return }
            let output = AVCaptureMetadataOutput()
            session.beginConfiguration()
            session.addInput(input)
            guard session.canAddOutput(output) else { session.commitConfiguration(); return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            session.commitConfiguration()
            session.startRunning()
        }
    }

    func stop() { queue.async { [session] in session.stopRunning() } }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
        last = text
        read(text)
    }
}
