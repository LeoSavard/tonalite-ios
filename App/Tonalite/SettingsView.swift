// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Settings, as Tonalité's page (tonality-editor, web/src/routes/settings/+page.svelte): the output space, the clipping
// warnings a photo starts with, and the hand. Saved as they change. Then the phone's own: the server it is paired with
// (ServerSettings.swift), where the web page has Settings → Devices on the server's side; then Credits, as the web's.

import Export
import UniformTypeIdentifiers
import Library
import SwiftUI

struct SettingsView: View {
    @Bindable private var settings = AppSettings.shared
    @State private var server = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                // Which build is on this phone (the owner, 2026-12-19: "so I know what I'm working with").
                Text(Self.build)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Color.fg2)
                    .textSelection(.enabled)
                    .identified("settings.build")
                section("Output space", info: "colour-space") {
                    Text("New exports use this.")
                    HStack(spacing: 8) {
                        choice(settings.outputSpace == .srgb, "sRGB", "The safe choice. Every screen and app shows it the same way.") {
                            settings.outputSpace = .srgb
                        }
                        choice(settings.outputSpace == .displayP3, "Display P3", "Wider reds and greens. Apple screens show it correctly; older apps may not.") {
                            settings.outputSpace = .displayP3
                        }
                    }
                }
                section("Clipping warnings") {
                    Text("Red marks lost highlights, blue lost shadows. Toggle them per photo on the histogram.")
                    VStack(spacing: 8) {
                        toggle("Start with highlight warnings on", $settings.clipHighlights)
                        toggle("Start with shadow warnings on", $settings.clipShadows)
                    }
                }
                section("Hand") {
                    Text("Puts the tools, and the strip that scrolls them, on your thumb’s side.")
                    // Each choice on its own side (the owner, 2026-12-08).
                    HStack(spacing: 8) {
                        choice(settings.hand == .left, "Left-handed", "Strip and tools on the left") { settings.hand = .left }
                        choice(settings.hand == .right, "Right-handed", "Strip and tools on the right") { settings.hand = .right }
                    }
                }
                section("Camera") {
                    Text("What the camera records, and what Develop makes of it in Takes.")
                    NavigationLink { CameraSettingsView() } label: { Text("Camera settings").padding(.horizontal, 12) }
                        .controlButton()
                        .identified("settings.camera")
                    NavigationLink { PhotoSettingsView() } label: { Text("Photo camera settings").padding(.horizontal, 12) }
                        .controlButton()
                        .identified("settings.photoCamera")
                }
                LibrarySection()
                YourServerSection()
                UsageSection()
                section("Test this phone") {
                    Text("The camera tries itself, then you say what you see. Answers go in the report.")
                    NavigationLink { PhoneTestView() } label: { Text("Test this phone").padding(.horizontal, 12) }
                        .controlButton()
                        .identified("settings.test")
                }
                ReportSection()
                #if DEBUG
                // Debug builds alone: docs/SHADER-COMPARISON.md step 3, the generated develop against the hand-written one.
                section("Debug") {
                    Text("For development builds: the develop kernel tonality-editor generates from its WGSL against the one this app renders with, on a photo from Recent. The editor's picture does not change.")
                    NavigationLink { GeneratedDevelopDebugView() } label: { Text("Generated develop").padding(.horizontal, 12) }
                        .controlButton()
                        .identified("settings.debug.generated")
                }
                #endif
                // The projects Tonalité is built on, as the first start showed them (CreditsView.swift).
                NavigationLink { CreditsView() } label: {
                    HStack(spacing: 12) {
                        Text("Credits").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
                        Spacer(minLength: 0)
                        Text("The projects Tonalité is built on, and their licences ›")
                            .font(.caption).foregroundStyle(Color.muted).multilineTextAlignment(.trailing)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: Metrics.control)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).strokeBorder(Color.line, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .identified("settings.credits")
            }
            .padding(16)
        }
        .background(Color.ground)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// "Version 0.2.2 (15) · commit 3f9c2ab · Xcode Cloud": the version, the build number, the commit and what built
    /// it (App/Signing.xcconfig); "a development build" where nothing stamped it (a build from Xcode).
    static var build: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let number = info["CFBundleVersion"] as? String ?? "?"
        let commit = (info["TonaliteCommit"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let by = (info["TonaliteBuiltBy"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        var parts = ["Version \(version) (\(number))"]
        if !commit.isEmpty { parts.append("commit \(commit)") }
        parts.append(by.isEmpty ? "a development build" : by)
        return parts.joined(separator: " · ")
    }

    private func section(_ title: String, info: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
                if let info { InfoButton(term: info, label: title) }
            }
            content().font(.subheadline).foregroundStyle(Color.fg2)
        }
    }

    private func choice(_ on: Bool, _ label: String, _ blurb: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.subheadline.weight(.medium))
                Text(blurb).font(.caption).foregroundStyle(Color.fg2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .foregroundStyle(Color.fg)
            .background {
                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                    .fill(on ? Color.pickGround : Color.raised).strokeBorder(on ? Color.pick : Color.line, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func toggle(_ label: String, _ value: Binding<Bool>) -> some View {
        Toggle(label, isOn: value)
            .font(.subheadline)
            .foregroundStyle(Color.fg)
            .padding(.horizontal, 12)
            .frame(minHeight: 56)
            .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
    }
}

/// Tonalité's ⓘ: the glossary's entry for a term, in a sheet.
struct InfoButton: View {
    let term: String
    let label: String
    @State private var open = false

    var body: some View {
        Button {
            open = true
        } label: {
            // As Tonalité's: a small mark, answering to a 44-point touch around it.
            Image(systemName: "info.circle").font(.footnote).foregroundStyle(Color.fg2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .padding(-8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("What is \(label)?")
        .identified("info.\(term)")
        .sheet(isPresented: $open) {
            GlossaryView(start: term)
                .presentationDetents([.medium, .large])
        }
    }
}

/// Where the library is (Storage.swift; the owner, 2026-12-17): this iPhone, or a folder of a drive chosen in Files.
struct LibrarySection: View {
    @State private var choosing = false
    @State private var sentence = Storage.shared.sentence
    @State private var room: String?
    @State private var hasDrive = Storage.shared.hasDrive
    @State private var problem: String?
    @State private var onPhone: Int64 = 0
    @State private var moving: Int64?
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Library").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
            Group {
                Hint("Keep takes, videos, pictures and exports on a drive in the iPhone’s port.",
                     more: "An SSD, for long takes and large sets. What is on this iPhone stays here; the clips on the drive are there whenever it is plugged in.",
                     font: .subheadline)
                Text(sentence).identified("settings.library.where")
                if let room { Text(room).monospacedDigit().identified("settings.library.room") }
                if let problem { Text(problem).foregroundStyle(Color.warning) }
            }
            .font(.subheadline).foregroundStyle(Color.fg2)
            HStack(spacing: 8) {
                Button { choosing = true } label: {
                    Text(hasDrive ? "Choose another folder" : "Choose a folder on a drive").padding(.horizontal, 12)
                }
                .controlButton()
                .identified("settings.library.choose")
                if hasDrive {
                    Button { Storage.shared.forget(); update() } label: { Text("Use this iPhone").padding(.horizontal, 12) }
                        .controlButton()
                        .identified("settings.library.phone")
                }
            }
            // What is already on the phone, moved to the drive: the same keys, so every timeline finds it there.
            if Storage.shared.driveFolder != nil, onPhone > 0 {
                Button { confirming = true } label: {
                    Text(moving.map { "Moving… \(Self.size($0))" } ?? "Move this iPhone's \(Self.size(onPhone)) to the drive").padding(.horizontal, 12)
                }
                .controlButton()
                .disabled(moving != nil)
                .identified("settings.library.move")
            }
        }
        .confirmationDialog("Move this iPhone's takes, videos, pictures, shots and exports to the drive?", isPresented: $confirming,
                            titleVisibility: .visible) {
            Button("Move \(Self.size(onPhone))") { move() }
        } message: {
            Text("Each is copied to the drive, then removed from this iPhone. Timelines find them there while the drive is plugged in.")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { problem = Storage.shared.choose(url) }
            update()
            Task { await VideoLibrary.shared.rescan() }
        }
        .onAppear {
            Storage.shared.refresh()
            update()
        }
    }

    private func update() {
        sentence = Storage.shared.sentence
        hasDrive = Storage.shared.hasDrive
        Task.detached(priority: .utility) {
            let left = Storage.shared.room()
            await MainActor.run { room = left }
            let bytes = Storage.shared.phoneBytes()
            await MainActor.run { onPhone = bytes }
        }
    }

    private func move() {
        moving = 0
        Task {
            // Each photo's picture is kept here first, to be shown without the drive (ShotPreviews.swift).
            await ShotLibrary.shared.refresh()
            await ShotPreviews.makeLarge(of: ShotLibrary.shared.items.filter { $0.standing == .phone }.map(\.picture))
            let result = await Storage.shared.moveToDrive(busy: MergeQueue.shared.paths.union(Takes.developing)) { bytes in Task { @MainActor in moving = bytes } }
            moving = nil
            problem = result.problem
            update()
            await VideoLibrary.shared.rescan()
            VideoLibrary.shared.scanPictures()
            await ShotLibrary.shared.refresh()
        }
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}
