// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A phone timeline in the server's terms, for its export (docs/TIMELINES-ON-SERVER.md, "Export on your server";
// tonality-editor `POST /api/device/video/timelines/export` and crates/video/src/timeline.rs): each clip named by the
// server's key, each item's grade as the server's `EditParams` (`ServerEdit`, as a clip's render sends it), the phone's
// own `grade_from` left out (a still only the phone has), every other field as the phone writes it (the sounds apart
// with their keys mapped too). Plain Foundation.

import Cut
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ServerTimeline {
    public enum Problem: Error, Equatable, CustomStringConvertible {
        /// A clip of the timeline with no key on the server.
        case noKey(String)

        public var description: String {
            switch self {
            case .noKey(let k): "the clip \(k) isn't on your server"
            }
        }
    }

    /// `project` with each clip's key swapped by `keys` (the phone's key to the server's), its items' grades
    /// translated and their `grade_from` dropped.
    public static func project(_ p: Project, keys: [String: String]) throws -> JSONValue {
        guard case .object(var top) = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(p)) else {
            return .null
        }
        if case .array(let items) = top["items"] {
            top["items"] = .array(try items.enumerated().map { i, v in
                guard case .object(var o) = v else { return v }
                let key = p.items[i].key
                guard let server = keys[key] else { throw Problem.noKey(key) }
                o["key"] = .string(server)
                o["grade_from"] = nil
                if let g = p.items[i].grade {
                    o["grade"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(ServerEdit(g)))
                } else {
                    o["grade"] = nil
                }
                return .object(o)
            })
        }
        if case .array(let sounds) = top["audio"] {
            top["audio"] = .array(try sounds.enumerated().map { j, v in
                guard case .object(var o) = v else { return v }
                let key = p.sounds[j].key
                guard let server = keys[key] else { throw Problem.noKey(key) }
                o["key"] = .string(server)
                return .object(o)
            })
        }
        return .object(top)
    }
}

extension ServerClient {
    /// A timeline exported on the server (`POST video/timelines/export`): `project` as `ServerTimeline.project` makes
    /// it, `edits` each clip's own edit by the server's key, `codec` as a render's. The job.
    public func exportTimeline(server: URL, token: String, project: JSONValue, edits: [String: ServerClipEdit], codec: String? = nil) async throws -> JobStarted {
        struct Body: Encodable { let project: JSONValue, edits: [String: ServerClipEdit], codec: String? }
        var request = authorized(server, "video/timelines/export", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(project: project, edits: edits, codec: codec))
        let (http, data) = try await exchange(request, timeout: 60)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }
}
