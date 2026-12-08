// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home, as Tonalité's (tonality-editor, web/src/routes/+page.svelte): the photos opened lately, as their edits render
// them, and the way to the rest — here the Photos library, where the web editor has its folders. The Glossary and
// Settings are in the header.

import SwiftUI

struct HomeView: View {
    let choose: () -> Void
    let open: (String) -> Void
    @State private var recent = RecentStore.shared
    @State private var glossary = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Develop your photos: open one from your library and edit it. The edit is kept as you work, and saved into the photo in Photos when you choose; the original is never lost.")
                        .font(.subheadline).foregroundStyle(Color.fg2)
                    Button(action: choose) {
                        Label("Open a photo", systemImage: "photo.on.rectangle")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(Color.ground)
                            .background(Color.fg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 16)
                    if !recent.entries.isEmpty {
                        Text("Recent").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                            .padding(.top, 32).padding(.bottom, 12)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(recent.entries) { entry in
                                Button { open(entry.key) } label: { tile(entry) }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("Remove from Recent", systemImage: "minus.circle") { recent.forget(entry.key) }
                                    }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Color.ground)
            .navigationTitle("Tonalité")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $glossary) { GlossaryView() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Glossary") { glossary = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink("Settings") { SettingsView() }
                }
            }
        }
    }

    private func tile(_ entry: RecentStore.Entry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.raised
                .aspectRatio(3 / 2, contentMode: .fit)
                .overlay {
                    if let url = recent.thumbnailURL(entry.key), let image = thumbnail(url) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .clipped()
            Text(entry.fileName).font(.subheadline).foregroundStyle(Color.fg)
                .lineLimit(1).truncationMode(.middle)
                .padding(8)
        }
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens it")
    }

    /// Read again when a thumbnail changes (`thumbnailVersion`).
    private func thumbnail(_ url: URL) -> UIImage? {
        _ = recent.thumbnailVersion
        return UIImage(contentsOfFile: url.path)
    }
}
