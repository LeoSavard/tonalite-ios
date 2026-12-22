// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The credits, in the shape of Tonalité's (tonality-editor, web/src/lib/credits/credits.json, made by
// web/scripts/credits.mjs; docs/PEER.md S-29): this app's own list (App/Tonalite/Resources/credits.json, held to what
// the app ships by CreditsTests) and a paired server's (`GET /api/device/credits`), read by one type so one page shows
// either. The phone's list adds `text` to a project: its licence's text, where that licence asks for it to go with
// the app.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct Credits: Codable, Equatable, Sendable {
    /// Tonalité itself, credited first.
    public struct App: Codable, Equatable, Sendable {
        public var name: String
        /// The server's build; the phone's list has none (the app's own version is the bundle's).
        public var version: String?
        public var by: String
        public var line: String
        public var url: String
        public var licence: String
    }

    /// One of the main projects, with what it does here.
    public struct Project: Codable, Equatable, Sendable, Identifiable, Hashable {
        public var id: String
        public var name: String
        public var group: String
        public var by: String
        public var licence: String
        public var url: String
        public var what: String
        public var version: String?
        public var modules: [String]?
        public var addOn: String?
        public var tool: Bool?
        public var program: Bool?
        public var fetched: Bool?
        public var model: String?
        /// The server's: its section's name in the third-party notices.
        public var notice: String?
        /// The phone's: the licence's text, where the licence asks for it to go with the app.
        public var text: String?
    }

    /// One library of the server's build: a crate (`rust`) or an npm package (`npm`).
    public struct Library: Codable, Equatable, Sendable, Hashable {
        public var name: String
        public var version: String
        public var licence: String
        public var url: String
        public var modules: [String]?
        public var addOns: [String]?
        public var buildOnly: Bool?
        /// npm's: `true` for the web app's framework and what it brings, `false` for a tool.
        public var app: Bool?
    }

    /// Changes when who or what is credited changes, not with a version: the list is shown again when it differs
    /// from the one last shown.
    public var hash: String
    public var app: App
    /// The order `projects` are shown in.
    public var groups: [String]
    public var moduleNames: [String: String]?
    public var projects: [Project]
    public var rust: [Library]?
    public var npm: [Library]?

    /// The hash as Tonalité's web/scripts/credits.mjs makes it: the first 16 hex digits of the SHA-256 of
    /// `JSON.stringify([projects as [id, name, licence], rust as [name, licence], npm as [name, licence]])`.
    public var computedHash: String {
        let lists: [[[String]]] = [
            projects.map { [$0.id, $0.name, $0.licence] },
            (rust ?? []).map { [$0.name, $0.licence] },
            (npm ?? []).map { [$0.name, $0.licence] },
        ]
        let json = "[" + lists.map { list in
            "[" + list.map { "[" + $0.map(Self.jsString).joined(separator: ",") + "]" }.joined(separator: ",") + "]"
        }.joined(separator: ",") + "]"
        return String(SHA256Hasher.hex(Data(json.utf8)).prefix(16))
    }

    /// A string as JavaScript's `JSON.stringify` writes it: quotes, backslashes and control characters escaped,
    /// everything else (é, ’, ²) as it is.
    static func jsString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where u.value < 0x20: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }

    /// The groups in their order, each with its projects, empty ones left out.
    public func grouped(_ shown: [Project]? = nil) -> [(name: String, projects: [Project])] {
        let all = shown ?? projects
        return groups.map { g in (g, all.filter { $0.group == g }) }.filter { !$0.projects.isEmpty }
    }

    /// What comes with a module, an add-on or nothing shipped, in the web's words (Credits.svelte's `marks`).
    public func marks(_ p: Project) -> [String] {
        marks(modules: p.modules, addOns: p.addOn.map { [$0] }, tool: p.tool, buildOnly: nil, program: p.program,
              fetched: p.fetched)
    }

    public func marks(_ l: Library) -> [String] {
        marks(modules: l.modules, addOns: l.addOns, tool: nil, buildOnly: l.buildOnly, program: nil, fetched: nil)
    }

    private func marks(modules: [String]?, addOns: [String]?, tool: Bool?, buildOnly: Bool?, program: Bool?,
                       fetched: Bool?) -> [String] {
        var out = (modules ?? []).map { "Module: \(moduleNames?[$0] ?? $0)" }
        out += (addOns ?? []).map { "Add-on: \($0), built on the server" }
        if tool == true { out.append("A tool: not shipped") }
        if buildOnly == true { out.append("Used while building") }
        if program == true { out.append("A separate program") }
        if fetched == true { out.append("Downloaded while running") }
        return out
    }
}

extension Credits {
    public init(json: Data) throws {
        self = try JSONDecoder().decode(Credits.self, from: json)
    }
}

extension ServerClient {
    /// The server's credits, this build's (`GET /api/device/credits`; docs/PEER.md S-29).
    public func credits(server: URL, token: String) async throws -> Credits {
        try await decode(send(authorized(server, "credits", token: token)))
    }

    /// The licence texts the server's list points to, which answer without a session (its crates/api/src/credits.rs).
    public enum CreditsText: String, Sendable, CaseIterable {
        case notice = "api/credits/notice"
        case thirdParty = "api/credits/third-party-notices"
        case licence = "api/credits/licence"
    }

    public func creditsText(server: URL, _ which: CreditsText) async throws -> String {
        String(decoding: try await send(URLRequest(url: server.appending(path: which.rawValue))), as: UTF8.self)
    }
}
