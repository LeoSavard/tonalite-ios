// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The credits, as Tonalité's (tonality-editor, web/src/lib/credits/Credits.svelte, the page /credits, and
// startup.ts): Tonalité, then the projects it relies on by group, each with what it does here, its licence and, a tap
// away, the licence's text. The app's own list is Resources/credits.json (held to what the app ships by TonaliteKit's
// CreditsTests); a paired server's, from `GET /api/device/credits` (its S-29), follows under "Your server", with
// every library its build is made of, as the web lists them. Shown in Settings → Credits, and at start (`CreditsAtStart`)
// on the first start and once again after an update that changes the list, with a Continue.

import Server
import SwiftUI

/// When the credits show at start: on the first start, and again once an update changes the list (its hash, not its
/// version), then never until the next change (the web's startup.ts). Always in Settings → Credits.
enum CreditsAtStart {
    /// The hash of the list last shown, in UserDefaults (the web's `tonality.credits.seen`).
    static let seenKey = "credits.seen"
    /// A launch argument for the tests (`-TonaliteCreditsAtStart NO`, which the crawl passes to every launch, or
    /// `YES` to show them whatever was seen; the web's `tonality.credits.automated`).
    static let argumentKey = "TonaliteCreditsAtStart"

    static let own: Credits? = Bundle.main.url(forResource: "credits", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }
        .flatMap { try? Credits(json: $0) }

    static var due: Bool {
        guard let own else { return false }
        if UserDefaults.standard.object(forKey: argumentKey) != nil { return UserDefaults.standard.bool(forKey: argumentKey) }
        return UserDefaults.standard.string(forKey: seenKey) != own.hash
    }

    /// Shown and dismissed: not again until the list changes.
    static func seen() {
        if let own { UserDefaults.standard.set(own.hash, forKey: seenKey) }
    }
}

/// A licence text bundled with the app.
enum BundledText: String {
    case notice = "NOTICE", licence = "LICENSE"

    var text: String {
        Bundle.main.url(forResource: rawValue, withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }
}

struct CreditsView: View {
    var startup = false
    var onContinue: () -> Void = {}

    @State private var query = ""
    @State private var server: (host: String, address: URL, credits: Credits)?
    @State private var openLibraries: Set<String> = []

    private let own = CreditsAtStart.own

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let own { content(own, scroll) } else {
                        Text("The credits could not be read.").foregroundStyle(Color.warning)
                    }
                }
                .padding(16)
                .frame(maxWidth: 672, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("credits")
            .scrollDismissesKeyboard(.immediately)
        }
        .background(Color.ground)
        .navigationTitle("Credits")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { if startup { continueBar } }
        .task { await loadServer() }
    }

    // MARK: The page

    @ViewBuilder
    private func content(_ own: Credits, _ scroll: ScrollViewProxy) -> some View {
        appCard(own.app)
        Text("Tonalité is built on the work of the projects below: thank you to everyone who made them. Each names its licence and links to its site; tap one for its licence’s text. The full texts are in NOTICE.")
            .font(.subheadline).foregroundStyle(Color.fg2)
        if startup {
            Text("Shown once, and again when the list changes. Settings keeps it under Credits.")
                .font(.caption).foregroundStyle(Color.muted)
        }
        search
        if q.isEmpty {
            // The groups, as the web's row of links to them.
            Wrap {
                ForEach(own.grouped().map(\.name), id: \.self) { g in
                    Button(g) { withAnimation { scroll.scrollTo("group.\(g)", anchor: .top) } }
                        .chip()
                        .accessibilityHint("Goes to its projects")
                }
                if server != nil {
                    Button("Your server") { withAnimation { scroll.scrollTo("credits.server", anchor: .top) } }
                        .chip()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Groups")
        }
        let projects = own.projects.filter { matches($0, in: own) }
        ForEach(own.grouped(projects), id: \.name) { g in
            groupSection(g.name, g.projects, in: own, server: nil)
        }
        if let server { serverSection(server) }
        if !q.isEmpty, projects.isEmpty, serverMatchesNothing {
            Text("Nothing matches “\(query)”.").font(.subheadline).foregroundStyle(Color.fg2)
        }
        // The licence texts, as the web's foot.
        VStack(alignment: .leading, spacing: 8) {
            Text("Licence texts").font(.caption).foregroundStyle(Color.muted)
            HStack(spacing: 8) {
                NavigationLink { TextPage(title: "NOTICE", text: BundledText.notice.text) } label: { Text("NOTICE") }
                    .chip()
                    .accessibilityIdentifier("credits.notice")
                NavigationLink { TextPage(title: "Tonalité’s licence", text: BundledText.licence.text) } label: { Text("Tonalité’s licence") }
                    .chip()
                    .accessibilityIdentifier("credits.licence")
            }
        }
        .padding(.top, 16)
    }

    private func appCard(_ app: Credits.App) -> some View {
        NavigationLink {
            ProjectPage(name: app.name, by: app.by, licence: app.licence, url: app.url, what: app.line, marks: [],
                        texts: [("NOTICE", BundledText.notice.text), ("Apache License 2.0", BundledText.licence.text)])
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(app.name).font(.body.weight(.medium)).foregroundStyle(Color.fg)
                    Text(Self.version).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
                }
                Text("\(app.line): \(app.url.replacingOccurrences(of: "https://", with: ""))")
                    .font(.subheadline).foregroundStyle(Color.fg2)
                Text("\(app.licence) · Licence").font(.caption).foregroundStyle(Color.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows its notice and licence")
        .accessibilityIdentifier("credits.app")
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.muted).accessibilityHidden(true)
            TextField("Search projects, libraries and licences", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(Color.fg)
                .accessibilityLabel("Search the credits")
                .accessibilityIdentifier("credits.search")
            if !query.isEmpty {
                Button { query = "" } label: { Label("Clear the search", systemImage: "xmark.circle.fill") }
                    .labelStyle(.iconOnly).foregroundStyle(Color.muted)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).strokeBorder(Color.line, lineWidth: 1))
    }

    private func groupSection(_ name: String, _ projects: [Credits.Project], in list: Credits, server: URL?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.body.weight(.medium)).foregroundStyle(Color.fg)
                .accessibilityAddTraits(.isHeader)
            ForEach(projects) { p in projectRow(p, in: list, server: server) }
        }
        .padding(.top, 16)
        .id(server == nil ? "group.\(name)" : "server.group.\(name)")
    }

    private func projectRow(_ p: Credits.Project, in list: Credits, server: URL?) -> some View {
        let marks = list.marks(p)
        return NavigationLink {
            ProjectPage(name: p.name, by: p.by, licence: p.licence, url: p.url, what: p.what, marks: marks,
                        texts: texts(p, server: server), server: server)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(p.name).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
                    if let v = p.version { Text(v).font(.caption.monospacedDigit()).foregroundStyle(Color.muted) }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted).accessibilityHidden(true)
                }
                Text(p.what).font(.subheadline).foregroundStyle(Color.fg2)
                Text("\(p.by) · \(p.licence)").font(.caption).foregroundStyle(Color.muted)
                if !marks.isEmpty {
                    Wrap(spacing: 6) {
                        ForEach(marks, id: \.self) { m in
                            Text(m).font(.caption).foregroundStyle(Color.fg2)
                                .padding(.horizontal, 6)
                                .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius).strokeBorder(Color.line, lineWidth: 1))
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows its licence")
        .accessibilityIdentifier(server == nil ? "credits.project.\(p.id)" : "credits.server.project.\(p.id)")
    }

    /// The licence's text for a project's page: its own where the list carries it, the app's Apache-2.0 for one under
    /// Apache-2.0 alone; a server's project points to its server's notices.
    private func texts(_ p: Credits.Project, server: URL?) -> [(String, String)] {
        if server != nil { return [] }
        if let t = p.text { return [(p.licence, t)] }
        if p.licence == "Apache-2.0" { return [("Apache License 2.0", BundledText.licence.text)] }
        return []
    }

    // MARK: Your server

    private func serverSection(_ s: (host: String, address: URL, credits: Credits)) -> some View {
        let projects = s.credits.projects.filter { matches($0, in: s.credits) }
        let libraries = libraryLists(s.credits)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Your server").font(.title3.weight(.medium)).foregroundStyle(Color.fg)
                .accessibilityAddTraits(.isHeader)
            Text("\(s.credits.app.name) \(s.credits.app.version ?? "") at \(s.host) is built on these, as it lists them. A project marked with a module or an add-on is only in servers that have it.")
                .font(.subheadline).foregroundStyle(Color.fg2)
            ForEach(s.credits.grouped(projects), id: \.name) { g in
                groupSection(g.name, g.projects, in: s.credits, server: s.address)
            }
            Text("Every library").font(.body.weight(.medium)).foregroundStyle(Color.fg).padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            Text("What this version of the server is made of, read from its lock files when it was built.")
                .font(.subheadline).foregroundStyle(Color.fg2)
            ForEach(libraries, id: \.id) { l in libraryList(l, in: s.credits) }
            Wrap {
                ForEach(ServerClient.CreditsText.allCases, id: \.self) { which in
                    NavigationLink { ServerTextPage(server: s.address, which: which) } label: { Text(Self.title(which)) }
                        .chip()
                }
            }
            .padding(.top, 8)
        }
        .padding(.top, 24)
        .id("credits.server")
        .accessibilityIdentifier("credits.server")
    }

    private struct LibraryList {
        let id: String, title: String, about: String, all: [Credits.Library], shown: [Credits.Library]
    }

    private func libraryLists(_ c: Credits) -> [LibraryList] {
        [("rust", "Rust crates", "Compiled into the server, the worker and the models’ program.", c.rust ?? []),
         ("npm-app", "npm packages in the web app", "The framework of the pages, and what it brings.", (c.npm ?? []).filter { $0.app == true }),
         ("npm-tools", "npm tools", "Used to build and test the web app; not shipped.", (c.npm ?? []).filter { $0.app != true })]
            .filter { !$0.3.isEmpty }
            .map { LibraryList(id: $0.0, title: $0.1, about: $0.2, all: $0.3, shown: $0.3.filter { matches($0, in: c) }) }
    }

    private func libraryList(_ l: LibraryList, in c: Credits) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { !q.isEmpty || openLibraries.contains(l.id) },
                                            set: { if $0 { openLibraries.insert(l.id) } else { openLibraries.remove(l.id) } })) {
            VStack(alignment: .leading, spacing: 0) {
                Text(l.about).font(.caption).foregroundStyle(Color.muted).padding(.bottom, 4)
                ForEach(l.shown, id: \.self) { lib in
                    VStack(alignment: .leading, spacing: 2) {
                        Divider().overlay(Color.line)
                        if let url = URL(string: lib.url) {
                            Link(lib.name, destination: url).font(.subheadline).foregroundStyle(Color.fg).underline()
                        } else {
                            Text(lib.name).font(.subheadline).foregroundStyle(Color.fg)
                        }
                        Text(([lib.version, lib.licence] + c.marks(lib)).joined(separator: " · "))
                            .font(.caption.monospacedDigit()).foregroundStyle(Color.fg2)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 6) {
                Text(l.title).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
                Text(q.isEmpty ? "\(l.all.count)" : "\(l.shown.count) of \(l.all.count)")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
            }
        }
        .tint(Color.fg2)
        .padding(12)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityIdentifier("credits.server.libraries.\(l.id)")
    }

    private var serverMatchesNothing: Bool {
        guard let s = server?.credits else { return true }
        return !s.projects.contains { matches($0, in: s) } && libraryLists(s).allSatisfy { $0.shown.isEmpty }
    }

    /// The paired server's list, if it is paired and answers; nothing shown otherwise.
    private func loadServer() async {
        guard let (address, token) = YourServer.shared.credentials,
              let credits = try? await ServerClient().credits(server: address, token: token) else { return }
        server = (address.host() ?? address.absoluteString, address, credits)
    }

    static func title(_ which: ServerClient.CreditsText) -> String {
        switch which {
        case .notice: "NOTICE"
        case .thirdParty: "Third-party notices"
        case .licence: "Tonalité’s licence"
        }
    }

    // MARK: Search and the foot

    private var q: String { query.trimmingCharacters(in: .whitespaces).lowercased() }

    private func matches(_ fields: [String?]) -> Bool {
        q.isEmpty || fields.contains { $0?.lowercased().contains(q) == true }
    }

    private func matches(_ p: Credits.Project, in c: Credits) -> Bool {
        matches([p.name, p.what, p.by, p.licence] + c.marks(p))
    }

    private func matches(_ l: Credits.Library, in c: Credits) -> Bool {
        matches([l.name, l.licence] + c.marks(l))
    }

    private var continueBar: some View {
        HStack(spacing: 12) {
            Text("Tonalité \(Self.version), with thanks.").font(.caption).foregroundStyle(Color.muted)
            Spacer(minLength: 0)
            Button { onContinue() } label: { Text("Continue").frame(minWidth: 128) }
                .controlButton(.primary)
                .accessibilityIdentifier("credits.continue")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.panel)
        .overlay(alignment: .top) { Color.line.frame(height: 1) }
    }

    /// This app's version, as Settings shows it.
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }
}

/// One project: what it does here, who made it, its licence and site, and the licence's text.
struct ProjectPage: View {
    let name: String
    let by: String
    let licence: String
    let url: String
    let what: String
    let marks: [String]
    let texts: [(String, String)]
    var server: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(what).font(.subheadline).foregroundStyle(Color.fg2)
                Text("\(by) · \(licence)").font(.subheadline).foregroundStyle(Color.fg)
                    .accessibilityIdentifier("credits.page.licence")
                if !marks.isEmpty {
                    Text(marks.joined(separator: " · ")).font(.caption).foregroundStyle(Color.muted)
                }
                if let site = URL(string: url) {
                    Link(destination: site) {
                        Label(url.replacingOccurrences(of: "https://", with: ""), systemImage: "arrow.up.right.square")
                            .labelStyle(WordLabelStyle())
                    }
                    .controlButton()
                    .accessibilityHint("Opens its site")
                }
                ForEach(texts, id: \.0) { title, text in
                    Text(title).font(.body.weight(.medium)).foregroundStyle(Color.fg).padding(.top, 8)
                        .accessibilityAddTraits(.isHeader)
                    LicenceText(text: text)
                }
                if let server {
                    Text("Its licence’s text is in your server’s third-party notices.").font(.subheadline).foregroundStyle(Color.fg2)
                    NavigationLink { ServerTextPage(server: server, which: .thirdParty) } label: { Text("Third-party notices") }
                        .chip()
                } else if texts.isEmpty {
                    Text(licence.hasPrefix("Published")
                         ? "A published work, implemented from its text: nothing of its code is in the app."
                         : "Used to make the app; nothing of it is shipped, so no licence text goes with the app.")
                        .font(.subheadline).foregroundStyle(Color.fg2)
                }
            }
            .padding(16)
            .frame(maxWidth: 672, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.ground)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A licence's or notice's text, its paragraphs flowed to the screen's width: the files are wrapped at 120 columns.
struct LicenceText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.paragraphs(text).enumerated()), id: \.offset) { _, p in
                Text(p).font(.footnote).foregroundStyle(Color.fg2)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("credits.text")
    }

    /// Blank lines part paragraphs; a line starting a list item ("1.", "-", "(a)", a letter in brackets) starts a new
    /// line; any other line joins the one before.
    static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n").compactMap { block in
            var out = ""
            for raw in block.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                let starts = line.range(of: #"^(\d+\.|-|\*|\([a-z0-9]+\))\s"#, options: .regularExpression) != nil
                out += out.isEmpty ? line : (starts ? "\n" + line : " " + line)
            }
            return out.isEmpty ? nil : out
        }
    }
}

/// A plain text page: NOTICE or a licence.
struct TextPage: View {
    let title: String
    let text: String

    var body: some View {
        ScrollView {
            LicenceText(text: text)
                .padding(16)
                .frame(maxWidth: 672, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .background(Color.ground)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One of the server's licence texts, fetched when opened (they answer without a session).
struct ServerTextPage: View {
    let server: URL
    let which: ServerClient.CreditsText
    @State private var text: String?
    @State private var failed: String?

    var body: some View {
        Group {
            if let text {
                TextPage(title: CreditsView.title(which), text: text)
            } else {
                VStack(spacing: 8) {
                    if let failed { Text(failed).font(.subheadline).foregroundStyle(Color.warning) } else { ProgressView() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.ground)
                .navigationTitle(CreditsView.title(which))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            do { text = try await ServerClient().creditsText(server: server, which) } catch {
                failed = "Couldn’t reach your server: \(error.localizedDescription)"
            }
        }
    }
}

/// The credits at start, in a sheet of their own: dismissed by Continue or a swipe, then not again until the list
/// changes.
struct StartupCredits: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CreditsView(startup: true) { dismiss() }
        }
    }
}
