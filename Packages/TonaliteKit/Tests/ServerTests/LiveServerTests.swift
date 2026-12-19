// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's video work against a real Tonalité server, as the app does it (Footage.swift, Video.swift): a take
// sent, developed there at half size, its film brought back; a film of it rendered through an edit, brought back.
// Runs only with a paired device's token and a take to send:
//
//   TONALITE_LIVE_DEVICE=~/.config/tonalite/device.json   {"deviceId", "token"} from POST /api/device/pair
//   TONALITE_LIVE_SERVER=https://photos.example.com
//   TONALITE_LIVE_TAKE=/path/to/run-…/take-01              a take folder holding its mosaic (sent once; a take the
//                                                          server has already is checked, not sent again)
//
// Skipped otherwise, so it never runs on the Beelink or by accident. Prints what each step took.

import Cut
import Develop
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Server
import Testing

private struct Live {
    let server: URL
    let token: String
    let take: URL

    static var fromEnvironment: Live? {
        let env = ProcessInfo.processInfo.environment
        guard let device = env["TONALITE_LIVE_DEVICE"], let s = env["TONALITE_LIVE_SERVER"], let t = env["TONALITE_LIVE_TAKE"],
              let server = URL(string: s),
              let data = try? Data(contentsOf: URL(fileURLWithPath: (device as NSString).expandingTildeInPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let token = json["token"] as? String
        else { return nil }
        return Live(server: server, token: token, take: URL(fileURLWithPath: (t as NSString).expandingTildeInPath))
    }
}

/// The job polled every two seconds until done, as the app does; failed or too slow is an issue.
private func finished(_ client: ServerClient, _ live: Live, job id: String, within seconds: Double) async throws -> Job {
    let start = Date()
    var last: Job?
    while Date().timeIntervalSince(start) < seconds {
        let j = try await client.job(server: live.server, token: live.token, id: id)
        if j != last { print("  job \(id): \(j.state)\(j.stage.map { " \($0)" } ?? "") \(Int((j.done ?? 0) * 100)) %"); last = j }
        if j.state == .done || j.state == .failed { return j }
        try await Task.sleep(for: .seconds(2))
    }
    throw ServerError.unreachable("the job didn't finish within \(Int(seconds)) s")
}

/// The job's film brought back to a temporary file, as the app's background download brings it.
private func fetch(_ client: ServerClient, _ live: Live, job id: String) async throws -> (URL, Int64) {
    let (file, response) = try await URLSession.shared.download(for: client.jobFileRequest(server: live.server, token: live.token, id: id))
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    #expect((200..<300).contains(status))
    let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
    let head = try FileHandle(forReadingFrom: file).read(upToCount: 12) ?? Data()
    #expect(String(decoding: head.dropFirst(4).prefix(4), as: UTF8.self) == "ftyp", "an MP4, not \(head as NSData)")
    return (file, size)
}

@Test(.enabled(if: Live.fromEnvironment != nil))
func aTakeIsSentDevelopedAndRenderedOnTheServer() async throws {
    let live = Live.fromEnvironment!
    let client = ServerClient()
    let caps = try await client.capabilities(server: live.server, token: live.token)
    print("server \(caps.server) \(caps.version): modules \(caps.modules.joined(separator: ", ")); video \(String(describing: caps.video))")
    #expect(caps.takesFootage && caps.developsTakes && caps.rendersClips)

    // The take, as the queue sends it (Takes → Send), under a root of its own so the take's name is the run's.
    let root = live.take.deletingLastPathComponent().deletingLastPathComponent()
    let footage = try #require(FootageTake(folder: live.take, root: root))
    print("take \(footage.take), day \(footage.day), files \(footage.files)")
    let state = FileManager.default.temporaryDirectory.appendingPathComponent("live-footage-\(UUID().uuidString).json")
    let queue = FootageQueue(root: root, stateURL: state)
    _ = await queue.add(live.take)
    var started = Date()
    try await queue.run(client: client, server: live.server, token: live.token) { p in
        if p.doing == "sending", p.sent == 0 || p.sent == p.size { print("  \(p.file): \(p.doing) \(p.sent)/\(p.size)") }
    }
    let entry = try #require(await queue.entries.first)
    #expect(entry.isOnServer, Comment(rawValue: entry.problem ?? ""))
    print("sent in \(Int(Date().timeIntervalSince(started))) s")
    let filed = try await client.footageOnServer(server: live.server, token: live.token, day: footage.day, take: footage.take)
    #expect(filed.files.map(\.name).contains("mosaic.json"))

    // Developed there at half size: the job, then its film.
    started = Date()
    let develop = try await client.developTake(server: live.server, token: live.token, day: footage.day, take: footage.take, size: .half, force: true)
    print("develop job \(develop.jobId), file \(develop.file ?? "?")")
    let developed = try await finished(client, live, job: develop.jobId, within: 1200)
    #expect(developed.state == .done, Comment(rawValue: developed.error ?? ""))
    print("developed in \(Int(Date().timeIntervalSince(started))) s: \(developed.file ?? "?"), \(developed.bytes ?? 0) bytes, clip \(developed.key ?? "?")")
    let (film, bytes) = try await fetch(client, live, job: develop.jobId)
    #expect(bytes > 0 && bytes == (developed.bytes ?? bytes))
    print("brought back \(film.lastPathComponent), \(bytes) bytes")

    // Listed as a clip of the take, by its file.
    let clips = try await client.takeClips(server: live.server, token: live.token, day: footage.day, take: footage.take)
    print("clips: \(clips.clips)")
    let file = try #require(clips.clips.first { $0.file == (developed.file ?? "developed-half.mp4") }?.file)

    // Rendered through an edit: a stop up, −6 dB, and the phone's own steadying by the take's motion where the server
    // steadies (field for field).
    var edit = ClipEdit()
    var recipe = EditRecipe()
    recipe.exposure = 1
    edit.grade = recipe
    edit.volumeDB = -6
    if caps.steadiesClips {
        edit.steady = Steadying(times: [0, 1], dx: [0.01, -0.01], dy: [0, 0], zoom: 1.02)
    }
    started = Date()
    let render = try await client.renderClip(server: live.server, token: live.token, day: footage.day, take: footage.take, file: file, edit: ServerClipEdit(edit))
    print("render job \(render.jobId), file \(render.file ?? "?")")
    let rendered = try await finished(client, live, job: render.jobId, within: 1200)
    #expect(rendered.state == .done, Comment(rawValue: rendered.error ?? ""))
    let (graded, gradedBytes) = try await fetch(client, live, job: render.jobId)
    print("rendered in \(Int(Date().timeIntervalSince(started))) s: \(graded.lastPathComponent), \(gradedBytes) bytes")
    #expect(gradedBytes > 0)
}

// MARK: - Library mode

/// Library mode against the real server (Library.swift): the roots, a folder, a photo's metadata, proxy and history.
/// Needs the device's `library` grant; skipped, with a note, when the server hasn't given it.
@Suite("Library mode, live", .serialized)
struct LiveLibraryTests {
    @Test("Folders are browsed, and a photo's metadata, proxy and history read")
    func browseAndRead() async throws {
        guard let live = Live.fromEnvironment else { return }
        let client = ServerClient()
        let capabilities = try await client.capabilities(server: live.server, token: live.token)
        guard capabilities.device.grants.contains(libraryGrant) else {
            print("  library mode: the server hasn't granted it to this device; skipped")
            return
        }
        let start = Date()
        let roots = try await client.folders(server: live.server, token: live.token)
        print("  \(roots.count) root(s) in \(Int(Date().timeIntervalSince(start) * 1000)) ms: \(roots.map(\.name))")
        guard let root = roots.first else { return }
        // The first photo found, a few folders deep at most.
        var dir = ""
        var found: String?
        for _ in 0..<4 {
            let listing = try await client.list(server: live.server, token: live.token, root: root.index, dir: dir)
            if let file = listing.files.first { found = (dir.isEmpty ? "" : dir + "/") + file.name; break }
            guard let next = listing.folders.first else { break }
            dir = dir.isEmpty ? next : dir + "/" + next
        }
        guard let path = found else { print("  no photo under \(root.name)"); return }
        let key = try await client.open(server: live.server, token: live.token, root: root.index, path: path)
        #expect(key.count == 40)
        let meta = try await client.meta(server: live.server, token: live.token, key: key)
        #expect(meta.info.width > 0 && meta.info.height > 0)
        let t = Date()
        let proxy = try await client.proxy(server: live.server, token: live.token, key: key, longEdge: 1024)
        print("  \(meta.fileName): proxy \(proxy.width)×\(proxy.height), \(proxy.pixels.count / 1024) KiB in \(Int(Date().timeIntervalSince(t) * 1000)) ms; RAW \(meta.info.isRAW)")
        #expect(max(proxy.width, proxy.height) <= 1024)
        let history = try await client.history(server: live.server, token: live.token, key: key)
        #expect(history.nodes.contains { $0.id == history.head })
        let state = try await client.edit(server: live.server, token: live.token, key: key)
        #expect(state.head == history.head)
        let recent = try await client.recent(server: live.server, token: live.token)
        #expect(recent.contains { $0.assetKey == key })
    }
}

/// The merge rule, live (docs/SYNC.md, "The owner's calls"; the server's `PUT …/edit` with `merged` and `conflict`):
/// two saves from one base that set exposure two ways conflict on `exposure.ev` alone, and the resolution lands as a
/// merge. The photo's edit ends as it began; the versions stay in its history.
@Suite("The merge rule, live", .serialized)
struct LiveMergeTests {
    @Test("Two saves of exposure from one base conflict; the resolution merges and restores the edit")
    func conflictAndResolution() async throws {
        guard let live = Live.fromEnvironment else { return }
        let client = ServerClient()
        let capabilities = try await client.capabilities(server: live.server, token: live.token)
        guard capabilities.device.grants.contains(libraryGrant) else {
            print("  library mode: the server hasn't granted it to this device; skipped")
            return
        }
        let roots = try await client.folders(server: live.server, token: live.token)
        guard let root = roots.first else { return }
        var dir = ""
        var found: String?
        for _ in 0..<4 {
            let listing = try await client.list(server: live.server, token: live.token, root: root.index, dir: dir)
            if let file = listing.files.first { found = (dir.isEmpty ? "" : dir + "/") + file.name; break }
            guard let next = listing.folders.first else { break }
            dir = dir.isEmpty ? next : dir + "/" + next
        }
        guard let path = found else { print("  no photo under \(root.name)"); return }
        let key = try await client.open(server: live.server, token: live.token, root: root.index, path: path)
        let start = try await client.edit(server: live.server, token: live.token, key: key)
        let base = start.head
        let ev = start.edit.value(at: "exposure.ev")?.number ?? 0
        print("  \(path): head \(base), exposure \(ev)")
        // A: +1 from the base.
        let a = try await client.save(
            server: live.server, token: live.token, key: key, edit: start.edit.setting("exposure.ev", to: .number(ev + 1)),
            base: base, checkpoint: false, session: "live-a")
        #expect(a.conflict == nil && a.head != base)
        // B: −1 from the same base, another session: the same setting set two ways.
        let b = try await client.save(
            server: live.server, token: live.token, key: key, edit: start.edit.setting("exposure.ev", to: .number(ev - 1)),
            base: base, checkpoint: false, session: "live-b")
        let conflict = try #require(b.conflict, "the second save should conflict")
        print("  conflict on \(conflict.settings.map(\.path)); theirs \(conflict.theirs), yours \(conflict.yours)")
        #expect(b.forked && conflict.theirs == a.head && conflict.yours == b.head)
        #expect(conflict.settings.map(\.path) == ["exposure.ev"])
        #expect(conflict.settings.first?.theirs?.number == ev + 1 && conflict.settings.first?.yours?.number == ev - 1)
        // Resolved: the exposure as it was, on top of theirs.
        let theirs = try await client.history(server: live.server, token: live.token, key: key).nodes.first { $0.id == conflict.theirs }?.edit ?? a.edit
        let resolved = ServerEdit.resolved(theirs: theirs, conflict: conflict, yours: []).setting("exposure.ev", to: ev == 0 ? nil : .number(ev))
        let r = try await client.save(
            server: live.server, token: live.token, key: key, edit: resolved, base: conflict.theirs, checkpoint: false,
            session: "live-b", resolves: conflict.yours)
        print("  resolved: merged \(r.merged?.from ?? []), head \(r.head), exposure \(r.edit.value(at: "exposure.ev")?.number ?? 0)")
        #expect(r.conflict == nil && r.merged?.from == [conflict.theirs, conflict.yours])
        #expect((r.edit.value(at: "exposure.ev")?.number ?? 0) == ev)
    }
}
