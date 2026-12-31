// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The user's own Tonalité server, paired (docs/DESIGN.md, "Your own server"): the address and this device's id kept in
// the app's settings, the token in the Keychain, on this device only. The server's side of the same pairing is
// tonality-editor's web/src/lib/modules/devices/Devices.svelte (Settings → Devices) and crates/api/src/devices.rs.

import Foundation
import Observation
import Security
import Server

@MainActor @Observable
final class YourServer {
    static let shared = YourServer()

    struct Pairing: Codable, Equatable {
        var server: URL
        var deviceId: String
        var name: String
        var pairedAt: Date
    }

    enum State: Equatable {
        case notPaired
        case checking
        case ready(Capabilities)
        case unreachable(String)
        /// Removed in the server's Settings → Devices: its token no longer works.
        case removed
    }

    private(set) var pairing: Pairing?
    private(set) var state: State = .notPaired

    /// What a request to the server needs: its address and this device's token; nil until paired.
    var credentials: (server: URL, token: String)? {
        guard let pairing, let token = Keychain.token(for: pairing.deviceId) else { return nil }
        return (pairing.server, token)
    }

    /// The server lets this device browse and edit its photos (DEVICES.md, "Library mode": the `library` grant).
    var hasLibrary: Bool {
        if case .ready(let capabilities) = state { return capabilities.device.grants.contains(libraryGrant) }
        return false
    }

    /// The server makes masks for this iPhone's own photos (Server's DeviceAssets.swift).
    var masksForOwnPhotos: Bool {
        if case .ready(let capabilities) = state { return capabilities.masksForOwnPhotos }
        return false
    }

    /// The server sends a photo's mosaic as its LibRaw unpacked it (its S-23): a server photo is then developed here
    /// from the server's samples, at full resolution (EditorModel's `openServer`).
    var sendsMosaics: Bool {
        if case .ready(let capabilities) = state { return capabilities.sendsMosaics }
        return false
    }

    /// The server sends a photo's own file (its S-23): a server photo with no mosaic brings it for the loupe and the
    /// focus measure (EditorModel's `bringOriginal`).
    var sendsOriginals: Bool {
        if case .ready(let capabilities) = state { return capabilities.sendsOriginals }
        return false
    }

    /// The server takes a panorama's package and merges it (Server's Panoramas.swift; ServerPanoramas.swift).
    var mergesPanoramas: Bool {
        if case .ready(let capabilities) = state { return capabilities.mergesPanoramas }
        return false
    }

    /// The server files photos this phone sends among its own (Send footage's device routes, in library mode; its docs/VIDEO.md,
    /// "Send footage"). One with no folder for photos says so when it is asked.
    var takesPhotos: Bool {
        if case .ready(let capabilities) = state { return capabilities.takesPhotos }
        return false
    }

    /// The server takes a panorama this phone merged in place of its frames.
    var takesFinishedPanoramas: Bool {
        if case .ready(let capabilities) = state { return capabilities.takesFinishedPanoramas }
        return false
    }

    /// "Remove from Recent", asked by the person: off the phone's Recent, and a photo on your server off the server's
    /// Recent too, which the browser and every device share (its S-16, 2026-12-19). A server without the route, or not
    /// reached, leaves its own list as it was.
    static func removeFromRecent(_ key: String) {
        RecentStore.shared.forget(key)
        guard key.hasPrefix(ServerPhoto.recentPrefix), let (server, token) = shared.credentials else { return }
        let asset = String(key.dropFirst(ServerPhoto.recentPrefix.count))
        Task { _ = try? await ServerClient().removeFromRecent(server: server, token: token, keys: [asset]) }
    }

    /// The server's event stream (Server's ServerEvents.swift): nil on a server without it.
    var events: Capabilities.Events? {
        if case .ready(let capabilities) = state { return capabilities.events }
        return nil
    }

    /// The server exports a timeline the phone sends it (TimelineOnServer.swift).
    var exportsTimelines: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.timelines == true }
        return false
    }

    /// The server's export places a timeline's pictures by their transforms, and composes its overlays.
    var placesPictures: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.transform == true }
        return false
    }
    var composesOverlays: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.overlays == true }
        return false
    }
    var playsSpeeds: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.speed == true }
        return false
    }
    var drawsFades: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.fades == true }
        return false
    }
    var storylinePictures: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.storylinePictures == true }
        return false
    }
    var lanesBelow: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.lanesBelow == true }
        return false
    }
    var laneSpeeds: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.laneSpeeds == true }
        return false
    }
    var laneGrades: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.laneGrades == true }
        return false
    }
    var drawsTitles: Bool {
        if case .ready(let capabilities) = state { return capabilities.video?.titles == true }
        return false
    }

    /// The server has clips, and lets this device browse and edit them (ServerVideos.swift).
    var hasVideoLibrary: Bool {
        if case .ready(let capabilities) = state { return capabilities.hasVideoLibrary }
        return false
    }

    /// The server has clips, but this device hasn't the `library` grant: its Settings → Devices gives it.
    var videoLibraryNeedsGrant: Bool {
        if case .ready(let capabilities) = state { return capabilities.video != nil && !capabilities.hasVideoLibrary }
        return false
    }

    /// Where the server files what it is sent (Server's WhereFilesGo.swift), as it last answered: by the day asked
    /// for, "" for today. Shown on the sheet a send opens (WhereFilesGoView.swift), which reads it.
    private var filed: [String: WhereFilesGo] = [:]
    /// The revision `filed` was read at: read again as a server is connected, and when its folders are set another way.
    @ObservationIgnored private var filedRevision: Int?

    /// The server says where files go; `revision` moves when that was changed there.
    var saysWhereFilesGo: Capabilities.Storage? {
        if case .ready(let capabilities) = state { return capabilities.storage }
        return nil
    }

    /// Its answer for `day` (`yyyy-mm-dd`; nil, today); nil until it is read, and from a server that doesn't say.
    func whereFilesGo(_ day: String? = nil) -> WhereFilesGo? {
        saysWhereFilesGo == nil ? nil : filed[day ?? ""]
    }

    /// Read again, before a send is offered: an answer that hasn't changed costs a `304`. One that can't be had leaves
    /// the last as it was; what goes is filed by the server whatever is shown.
    func readWhereFilesGo(_ day: String? = nil) async {
        guard saysWhereFilesGo != nil, let device = pairing?.deviceId, let (server, token) = credentials else { return }
        let answer = try? await client.whereFilesGo(server: server, token: token, day: day, kept: filed[day ?? ""])
        // Another server paired meanwhile: its answers are its own.
        if let answer, pairing?.deviceId == device { filed[day ?? ""] = answer }
    }

    /// A link opened from the editor's QR code, waiting for the person to say yes: a link never pairs on its own.
    var offered: PairLink?

    /// Plain HTTP to this machine, for a development server in the simulator. Never in a release.
    static var allowLoopbackHTTP: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    private let client = ServerClient()
    private static let key = "yourServer"

    private init() {
        #if DEBUG
        // The crawl against a real server (App/TonaliteCrawl/ServerVideosCrawl.swift): `-TonaliteDevice <device.json>
        // -TonaliteServer <address>` pairs the simulator as the Mac's own device, {"deviceId", "token"} from POST
        // /api/device/pair, with no pairing code to type. Never in a release.
        let defaults = UserDefaults.standard
        // On a stand-in library (the stress test, Storage.swift): no server, whatever the simulator is paired with.
        if defaults.string(forKey: "TonaliteLibrary") != nil { return }
        if let path = defaults.string(forKey: "TonaliteDevice"), let address = defaults.string(forKey: "TonaliteServer"),
           let server = URL(string: address), let data = FileManager.default.contents(atPath: path),
           let device = try? JSONDecoder().decode([String: String].self, from: data),
           let id = device["deviceId"], let token = device["token"], (try? Keychain.save(token, for: id)) != nil {
            pairing = Pairing(server: server, deviceId: id, name: "Crawl", pairedAt: Date())
            return
        }
        #endif
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Pairing.self, from: data),
           Keychain.token(for: saved.deviceId) != nil {
            pairing = saved
        }
    }

    /// `tonalite://pair?server=…&code=…`, from the camera or a link: offered, not paired.
    func open(_ url: URL) -> Bool {
        guard let link = PairLink(url: url, allowLoopbackHTTP: Self.allowLoopbackHTTP) else { return false }
        offered = link
        return true
    }

    /// A link read as text (Tonalité Lab's own scanner, which compiles this file too), or nil if it is not one.
    func link(_ text: String) -> PairLink? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return PairLink(url: url, allowLoopbackHTTP: Self.allowLoopbackHTTP)
    }

    /// Trades the code for this device's token. A server paired before is unpaired first.
    func pair(_ link: PairLink, name: String) async throws {
        let paired = try await client.pair(link, name: name)
        if let old = pairing { await forget(old) }
        (filed, filedRevision) = ([:], nil)
        try Keychain.save(paired.token, for: paired.deviceId)
        pairing = Pairing(server: link.server, deviceId: paired.deviceId, name: name, pairedAt: .now)
        save()
        await refresh()
    }

    /// Asks the server what it offers this device.
    /// When the server last answered `refresh`, or failed to.
    private var checkedAt: Date?

    /// What the diary last said of the server.
    @ObservationIgnored private var said = ""

    /// `refresh`, unless the server was asked less than a minute ago and answered, or is being asked now: for the
    /// app's opening and its coming back.
    func refreshIfStale() async {
        if state == .checking { return }
        if case .ready = state, let checkedAt, Date().timeIntervalSince(checkedAt) < 60 { return }
        await refresh(quietly: true)
    }

    /// Asks the server what it offers now. `quietly`: a server already known keeps what it offers showing until the
    /// answer comes, rather than "Checking…".
    func refresh(quietly: Bool = false) async {
        guard let pairing, let token = Keychain.token(for: pairing.deviceId) else {
            state = .notPaired
            return
        }
        defer {
            checkedAt = Date()
            // Only when it changed: the app asks each time it comes back.
            let now = switch state {
            case .ready: "answers"
            case .removed: "no longer knows this phone"
            default: "is not reached"
            }
            if now != said { Diagnostics.note("the server \(now)") }
            said = now
        }
        if case .ready = state, quietly {} else { state = .checking }
        do {
            state = .ready(try await client.capabilities(server: pairing.server, token: token))
            // The event stream (photo edits, timelines) opens once there is a server to hear: the app's `listen` at
            // its opening may have run before a pairing or this answer arrived (a phone paired with the app open
            // heard nothing until it came back to the front). `listen` asks whether the app is in front.
            TimelineSync.shared.listen()
            // Where this server files each kind, from the start (the owner, 2026-12-30: "upon connecting to a new server it
            // pulls that server's storage layout information"), and again once that was changed there.
            if let says = saysWhereFilesGo, filed.isEmpty || says.revision != filedRevision {
                filedRevision = says.revision
                Task { await readWhereFilesGo() }
            }
        } catch let error as ServerError where error.unpaired {
            state = .removed
        } catch {
            state = .unreachable("\(error)")
        }
    }

    /// Forgotten here and, if it can be reached, on the server too.
    func unpair() async {
        guard let pairing else { return }
        TimelineSync.shared.stopListening()
        await forget(pairing)
        self.pairing = nil
        (filed, filedRevision) = ([:], nil)
        save()
        state = .notPaired
    }

    private func forget(_ pairing: Pairing) async {
        if let token = Keychain.token(for: pairing.deviceId) {
            try? await client.forget(server: pairing.server, token: token)
        }
        Keychain.delete(pairing.deviceId)
    }

    private func save() {
        if let pairing, let data = try? JSONEncoder().encode(pairing) {
            UserDefaults.standard.set(data, forKey: Self.key)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.key)
        }
    }
}

/// The device token, as a generic password: readable after the first unlock (uploads will run in the background),
/// and never leaving this device, in a backup or iCloud Keychain. Each device pairs on its own.
enum Keychain {
    private static let service = "com.leosavard.tonalite.server"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func save(_ token: String, for account: String) throws {
        delete(account)
        var add = query(account)
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Couldn’t keep the server’s token in the Keychain (\(status))."])
        }
    }

    static func token(for account: String) -> String? {
        var read = query(account)
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
