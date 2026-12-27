// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the server files each kind of footage it is sent (tonality-editor's docs/DEVICES.md, "Where files go", and
// crates/api/src/storage.rs; its S-72; the owner, 2026-12-26: "Different servers will have different storage
// configurations, and the clients must respect them"). Read to be shown before a send, in the server's own words.
// Nothing here is filed or named by it: every route that takes footage decides the path itself and answers it.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `GET /api/device/storage`: where each kind goes, with an example for a day.
public struct WhereFilesGo: Decodable, Equatable, Sendable {
    /// A kind the server takes. One missing from the answer has nowhere to go there. Its `template` and
    /// `monthLocale` are left unread: the phone never renders a template.
    public struct Kind: Decodable, Equatable, Sendable, Identifiable {
        /// `photos`, `clips`, `takes` or `imports`; whatever a later server adds is shown by its label.
        public let kind: String
        /// How both sides name it: "The phone's takes".
        public let label: String
        /// The folder by the server's name for it, never a path: "Videos", "Your Immich library".
        public let folder: String
        /// The folder and the place in it of a file such a kind sends: shown as it comes.
        public let example: String

        public var id: String { kind }
    }

    /// A photo; a panorama's merged picture.
    public static let photos = "photos"
    /// One of the phone's takes.
    public static let takes = "takes"
    /// The videos and pictures brought into the phone's library.
    public static let imports = "imports"

    /// The day the examples are for, `yyyy-mm-dd`.
    public let day: String
    public let kinds: [Kind]
    /// The answer's `ETag`, to ask again with; not in the body.
    public internal(set) var etag: String?

    enum CodingKeys: String, CodingKey { case day, kinds }

    public func kind(_ name: String) -> Kind? { kinds.first { $0.kind == name } }
}

extension Capabilities {
    /// `storage: { path, revision }`: the server says where files go.
    public struct Storage: Codable, Equatable, Sendable {
        /// Counts the saves of its Settings → Storage: another number, and the examples are to be read again.
        public let revision: Int?

        public init(revision: Int? = nil) { self.revision = revision }

        enum CodingKeys: String, CodingKey { case revision }

        /// Read leniently, as `Events`: a field of another shape is left out rather than failing the capabilities.
        public init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            revision = (try? c?.decodeIfPresent(Int.self, forKey: .revision)) ?? nil
        }
    }
}

extension ServerClient {
    /// Where each kind goes, its examples for `day` (`yyyy-mm-dd`; nil, today by the server's clock). `kept`: the
    /// answer had before for that day, given back when the server says nothing changed (`304` to its ETag).
    public func whereFilesGo(server: URL, token: String, day: String? = nil, kept: WhereFilesGo? = nil) async throws -> WhereFilesGo {
        var request = authorized(server, "storage", token: token)
        if let day, let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = [URLQueryItem(name: "day", value: day)]
            request.url = parts.url
        }
        if let etag = kept?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (http, data) = try await exchange(request)
        if http.statusCode == 304, let kept { return kept }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        var answer: WhereFilesGo = try decode(data)
        answer.etag = http.value(forHTTPHeaderField: "ETag")
        return answer
    }
}
