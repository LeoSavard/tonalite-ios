// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's video work on your server (tonality-editor, docs/VIDEO.md "Running the phone's compute here";
// crates/api/src/video.rs `device`; the app's docs/SERVER-OFFLOAD.md): a take the phone sent developed there, a
// clip of it rendered through its edit, a job polled, its film brought back. All under `/api/device/video/`.

import Cut
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension Capabilities {
    /// The video work the server takes (`video` in its capabilities): missing from a server older than
    /// tonality-editor's #46, `nil` on one built without module `video`.
    public struct Video: Codable, Equatable, Sendable {
        /// A clip rendered through its edit (`POST clips/render`).
        public let render: Bool
        /// A take developed beside its mosaic (`POST takes/develop`).
        public let develop: Bool
        /// A steadying rendered; until then an edit with one is refused.
        public let steady: Bool
        /// A timeline exported (`POST timelines/export`).
        public let timelines: Bool
        /// Formats beyond the server's own (HEVC).
        public let formats: Bool
        /// The codecs a render, a develop or an export may ask for (`av1`, `hevc`; tonality-editor's `video-formats`,
        /// #53). The server's own is AV1; missing on a server without the module.
        public let codecs: [String]?
        /// A timeline's pictures placed by each item's `transform` (the server's answer, 2026-12-16); missing on an
        /// older server.
        public let transform: Bool?
        /// A timeline's `overlays` composed over its storyline; missing until the server does.
        public let overlays: Bool?
        /// Its titles (overlays of kind `title`) drawn; missing until the server does.
        public let titles: Bool?
        /// A clip's `speed` and the `fade_in` and `fade_out` of clips, sounds and overlays; missing until the server.
        public let speed: Bool?
        public let fades: Bool?
        /// A picture as a storyline item (`kind: "picture"`), and lanes under the storyline (`lane` below 0).
        public let storylinePictures: Bool?
        public let lanesBelow: Bool?
        /// A lane's clip at its own `speed`, and silent where its `sound_apart` (its sound playing from the sounds).
        public let laneSpeeds: Bool?
        /// A lane's clip drawn with its own `grade` (an overlay's, as an item's); missing until the server does.
        public let laneGrades: Bool?

        public init(render: Bool, develop: Bool, steady: Bool = false, timelines: Bool = false, formats: Bool = false, codecs: [String]? = nil,
                    transform: Bool? = nil, overlays: Bool? = nil, titles: Bool? = nil, speed: Bool? = nil, fades: Bool? = nil,
                    storylinePictures: Bool? = nil, lanesBelow: Bool? = nil, laneSpeeds: Bool? = nil, laneGrades: Bool? = nil) {
            self.render = render
            self.develop = develop
            self.steady = steady
            self.timelines = timelines
            self.formats = formats
            self.codecs = codecs
            self.transform = transform
            self.overlays = overlays
            self.titles = titles
            self.speed = speed
            self.fades = fades
            self.storylinePictures = storylinePictures
            self.lanesBelow = lanesBelow
            self.laneSpeeds = laneSpeeds
            self.laneGrades = laneGrades
        }
    }

    /// The codec to ask the server for: HEVC whenever it offers it (a film every phone plays, `hvc1` Main 10 HLG in
    /// a QuickTime file), else nothing, which is the server's own AV1.
    public var preferredCodec: String? { video?.codecs?.contains("hevc") == true ? "hevc" : nil }

    public var rendersClips: Bool { video?.render == true }
    public var developsTakes: Bool { video?.develop == true }
    public var steadiesClips: Bool { video?.steady == true }
}

/// A clip's edit as the server reads it (tonality-video's `ClipEdit`, camelCase): the grade translated, the sound
/// as it is. A field left out is the clip as it came.
public struct ServerClipEdit: Codable, Equatable, Sendable {
    public var grade: ServerEdit?
    public var volumeDb: Double = 0
    public var muted = false
    /// Seconds into the file; nil is the whole clip.
    public var inS: Double?
    public var outS: Double?
    /// Quarter turns clockwise, 0…3, on top of the film's own rotation: 0 for a take as recorded.
    public var turns = 0
    /// The phone's steadying, field for field (the server's `Steadying` is its port): rendered where the server has
    /// module `video-steady`, refused (`422`) where it hasn't, never rendered unsteadied.
    public var steady: Steadying?

    public init(_ edit: ClipEdit) {
        grade = edit.grade.map { ServerEdit($0) }
        volumeDb = edit.volumeDB
        muted = edit.muted
        steady = edit.steady
    }

    /// Why the server can't render `edit` as the phone would, if it can't: a steadying, on a server without
    /// `video.steady`.
    public static func notYet(_ edit: ClipEdit, on caps: Capabilities) -> String? {
        if edit.steady != nil, !caps.steadiesClips { return "Your server can’t steady a clip: the render would not be this clip. Turn Steady the picture off to render it there." }
        // No server frames a clip on its people yet (docs/PEER.md, P-90).
        if edit.framing != nil { return "Your server can’t follow the people in a clip yet: the render would not be this clip. Turn Follow the people off to render it there." }
        return nil
    }
}

/// A film of a take on the server, as `GET clips?day&take` lists it: named by its file in the take.
public struct ClipOnServer: Codable, Equatable, Sendable {
    public let key: String
    public let file: String?

    public init(key: String, file: String?) {
        self.key = key
        self.file = file
    }
}

public struct TakeClips: Codable, Equatable, Sendable {
    public let day: String
    public let take: String
    public let clips: [ClipOnServer]
}

/// A job the server took: answered at once.
public struct JobStarted: Codable, Equatable, Sendable {
    public let jobId: String
    /// The film it writes, by name.
    public let file: String?

    public init(jobId: String, file: String?) {
        self.jobId = jobId
        self.file = file
    }
}

/// Where a job stands, as polled.
public struct Job: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case queued, running, done, failed }
    public let jobId: String
    public let state: State
    public let stage: String?
    /// 0…1 while it runs.
    public let done: Double?
    public let file: String?
    public let bytes: Int64?
    public let error: String?
    /// Done developing: the film as a clip, to render.
    public let key: String?
}

public enum DevelopSizeOnServer: String, Codable, Sendable { case full, half }

extension ServerClient {
    /// The films of a take the server has, as clips.
    public func takeClips(server: URL, token: String, day: String, take: String) async throws -> TakeClips {
        var request = authorized(server, "video/clips", token: token)
        var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "day", value: day), URLQueryItem(name: "take", value: take)]
        request.url = parts.url
        return try await decode(sendJSON(request))
    }

    /// A film of a take rendered through `edit` on the server, in `codec` (`Capabilities.preferredCodec`; nil for
    /// the server's own): the job.
    public func renderClip(server: URL, token: String, day: String, take: String, file: String, edit: ServerClipEdit, codec: String? = nil) async throws -> JobStarted {
        struct Body: Encodable { let day: String, take: String, file: String, edit: ServerClipEdit, codec: String? }
        return try await decode(sendJSON(post(server, "video/clips/render", token: token, body: Body(day: day, take: take, file: file, edit: edit, codec: codec))))
    }

    /// A take the phone sent, developed beside its mosaic on the server: the job. `force` develops again over a film
    /// already there; without it a take developed before answers at once.
    public func developTake(server: URL, token: String, day: String, take: String, size: DevelopSizeOnServer, force: Bool = false, codec: String? = nil) async throws -> JobStarted {
        struct Body: Encodable { let day: String, take: String, size: DevelopSizeOnServer, force: Bool, codec: String? }
        return try await decode(sendJSON(post(server, "video/takes/develop", token: token, body: Body(day: day, take: take, size: size, force: force, codec: codec))))
    }

    public func job(server: URL, token: String, id: String) async throws -> Job {
        try await decode(sendJSON(authorized(server, "video/jobs/\(id)", token: token)))
    }

    /// The request that fetches a finished job's film: for a download task, in the background.
    public func jobFileRequest(server: URL, token: String, id: String) -> URLRequest {
        authorized(server, "video/jobs/\(id)/file", token: token)
    }

    private func post<B: Encodable>(_ server: URL, _ path: String, token: String, body: B) throws -> URLRequest {
        var request = authorized(server, path, token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    /// Sent; any success (a job is `202`). A refusal is the server's sentence (a `422` names what it can't render).
    private func sendJSON(_ request: URLRequest) async throws -> Data {
        let (http, data) = try await exchange(request)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return data
    }
}
