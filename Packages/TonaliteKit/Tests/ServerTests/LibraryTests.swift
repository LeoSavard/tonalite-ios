// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Library mode's shapes (Library.swift), as the server's routes answer them (tonality-editor, crates/api/src/lib.rs
// `get_edit`, `get_history`, `meta`; crates/api/src/folders.rs).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Develop
@testable import Server
import Testing

@Suite("Library mode")
struct LibraryTests {
    @Test("A listing and the roots read")
    func listing() throws {
        let roots = try JSONDecoder().decode([ServerFolderRoot].self, from: Data(#"[{"index":0,"name":"Photos"},{"index":1,"name":"Scans"}]"#.utf8))
        #expect(roots.map(\.name) == ["Photos", "Scans"])
        let listing = try JSONDecoder().decode(ServerListing.self, from: Data("""
        {"root":"Photos","dir":"2026/2026-12-14","folders":["raw"],"files":[{"name":"DSC_0001.NEF","size":41000000,"modified":1765700000,"edited":true}],"truncated":false}
        """.utf8))
        #expect(listing.folders == ["raw"])
        #expect(listing.files.first?.edited == true)
        #expect(listing.files.first?.name == "DSC_0001.NEF")
    }

    @Test("A photo's metadata reads its camera colour and kind")
    func meta() throws {
        let meta = try JSONDecoder().decode(ServerPhotoMeta.self, from: Data("""
        {"assetKey":"abc","fileName":"DSC_0001.NEF","processVersion":12,"generation":3,"revision":2,
         "info":{"make":"Nikon","model":"D850","lens":"","width":8256,"height":5504,"orientationFlip":0,"sensor":"bayer",
                 "iso":100,"shutterS":0.01,"aperture":5.6,"focalLengthMm":50,"capturedUnix":0,
                 "color":{"asShotMul":[2.0996,1,1.4453],"calibrations":[{"temperatureK":6504,"xyzToCamera":[[1,0,0],[0,1,0],[0,0,1]]}]},
                 "sourceKind":"raw"}}
        """.utf8))
        #expect(meta.info.isRAW)
        #expect(meta.info.color.asShotMul == [2.0996, 1, 1.4453])
        #expect(meta.info.width == 8256)
        let developed = try JSONDecoder().decode(ServerPhotoMeta.self, from: Data("""
        {"assetKey":"abc","fileName":"IMG_1.HEIC","processVersion":12,
         "info":{"width":4032,"height":3024,"color":{"asShotMul":[1,1,1],"calibrations":[]},"sourceKind":"developed","sourceSpace":"display-p3"}}
        """.utf8))
        #expect(!developed.info.isRAW)
        #expect(developed.info.sourceSpace == "display-p3")
        #expect(meta.info.fileProfile == nil && developed.info.fileProfile == nil)
        #expect(meta.info.userCrop == nil && developed.info.userCrop == nil)
        // A merged panorama's file says where its picture is whole (the server's S-52): the crop it opens with.
        let merge = try JSONDecoder().decode(ServerPhotoMeta.self, from: Data("""
        {"assetKey":"abc","fileName":"merged_pano-20261220-101010.dng","processVersion":14,
         "info":{"width":12828,"height":8260,"color":{"asShotMul":[1,1,1],"calibrations":[]},"sourceKind":"raw",
                 "userCrop":{"left":0.03,"top":0.08,"right":0.98,"bottom":0.94}}}
        """.utf8))
        #expect(merge.info.userCrop == Crop(left: 0.03, top: 0.08, right: 0.98, bottom: 0.94))
        #expect(try JSONDecoder().decode(ServerPhotoMeta.self, from: JSONEncoder().encode(merge)) == merge)
    }

    @Test("The name of the camera profile a file carries is read from the meta's colour, and kept under its own key")
    func metaProfileName() throws {
        let meta = try JSONDecoder().decode(ServerPhotoMeta.self, from: Data("""
        {"assetKey":"abc","fileName":"_D5N8587.dng","processVersion":12,
         "info":{"width":5584,"height":3728,"sourceKind":"raw",
                 "color":{"asShotMul":[2,1,1.5],"calibrations":[],"baselineExposure":0.5,
                          "profile":{"name":"Adobe Standard","forward":[[2856.0,[[0.6,0.2,0.1],[0.3,0.7,0.0],[0.0,0.1,0.7]]]],"hueSat":[],"look":null}}}}
        """.utf8))
        #expect(meta.info.fileProfile == "Adobe Standard")
        #expect(meta.info.color.baselineExposure == 0.5)
        // Written back and read again (the phone's own copy) it is kept.
        let again = try JSONDecoder().decode(ServerPhotoMeta.self, from: JSONEncoder().encode(meta))
        #expect(again == meta)
    }

    @Test("The edit state and the history read, with their defaults")
    func editAndHistory() throws {
        let state = try JSONDecoder().decode(ServerEditState.self, from: Data("""
        {"edit":{"processVersion":12,"exposure":{"ev":0.5}},"etag":"e1","head":"n2","readOnly":false,"writable":true,"write":"sidecar","exports":[]}
        """.utf8))
        #expect(state.head == "n2" && !state.forked && state.writable)
        #expect(state.edit.recipe.exposure == 0.5)
        let forked = try JSONDecoder().decode(ServerEditState.self, from: Data(#"{"edit":{},"etag":"e","head":"n3","readOnly":false,"writable":true,"write":"sidecar","exports":[],"forked":true}"#.utf8))
        #expect(forked.forked)
        let history = try JSONDecoder().decode(ServerHistory.self, from: Data("""
        {"head":"n2","photoHead":"n2","copies":[],"nodes":[
          {"id":"original","etag":"e0","created":"2026-12-14T10:00:00Z","kind":"original","delta":{},"edit":{"processVersion":12},"exports":[]},
          {"id":"n2","parent":"original","etag":"e1","created":"2026-12-14T10:01:00Z","kind":"auto","session":"s1","delta":{"exposure":{"ev":0.5}},"edit":{"processVersion":12,"exposure":{"ev":0.5}},"exports":[{"file":"x.jpg"}]}
        ]}
        """.utf8))
        #expect(history.nodes.count == 2)
        #expect(history.nodes[1].parent == "original" && history.nodes[1].kind == "auto")
        #expect(history.nodes[1].edit.recipe.exposure == 0.5)
        #expect(history.nodes[1].exported && !history.nodes[0].exported)
    }

    @Test("A merged save and a conflict read, and a conflict resolves from theirs with the chosen settings of yours")
    func mergeAndConflict() throws {
        let merged = try JSONDecoder().decode(ServerEditState.self, from: Data("""
        {"edit":{"processVersion":12,"exposure":{"ev":0.5},"tone":{"contrast":1.1}},"etag":"m","head":"n9","readOnly":false,"writable":true,"write":"sidecar","exports":[],
         "merged":{"node":{"id":"n9","parent":"n7","etag":"m","created":"2026-12-15T10:00:00Z","kind":"save","label":"Merged","delta":{},"edit":{"processVersion":12},"exports":[]},"from":["n7","n8"]}}
        """.utf8))
        #expect(merged.merged?.from == ["n7", "n8"] && merged.conflict == nil && !merged.forked && merged.head == "n9")
        #expect(merged.merged?.node == "n9")
        // As the server sends it: the node's id.
        let byId = try JSONDecoder().decode(ServerEditState.self, from: Data(#"{"edit":{},"etag":"m","head":"n9","readOnly":false,"writable":true,"write":"sidecar","exports":[],"copies":[],"merged":{"node":"n9","from":["n7","n8"]}}"#.utf8))
        #expect(byId.merged?.node == "n9" && byId.merged?.from == ["n7", "n8"])
        let conflicted = try JSONDecoder().decode(ServerEditState.self, from: Data("""
        {"edit":{"processVersion":12,"exposure":{"ev":1.0}},"etag":"y","head":"n8","readOnly":false,"writable":true,"write":"sidecar","exports":[],"forked":true,
         "conflict":{"base":"n5","theirs":"n7","yours":"n8","settings":[
            {"path":"exposure.ev","base":0,"theirs":0.5,"yours":1.0},
            {"path":"tone.curve","base":null,"theirs":[[0,0],[1,1]],"yours":null}]}}
        """.utf8))
        let c = try #require(conflicted.conflict)
        #expect(conflicted.forked && c.theirs == "n7" && c.yours == "n8" && c.settings.count == 2)
        #expect(c.settings[1].base == nil && c.settings[1].yours == nil && c.settings[1].theirs?.array?.count == 2)
        let theirs = ServerEdit(tree: ["processVersion": .number(12), "exposure": .object(["ev": .number(0.5)]), "tone": .object(["curve": .array([]), "contrast": .number(1.2)])])
        // Exposure from yours, the curve from theirs.
        let one = ServerEdit.resolved(theirs: theirs, conflict: c, yours: ["exposure.ev"])
        #expect(one.value(at: "exposure.ev")?.number == 1.0 && one.value(at: "tone.curve") != nil && one.value(at: "tone.contrast")?.number == 1.2)
        // Both from yours: the curve goes (yours has it at its default).
        let both = ServerEdit.resolved(theirs: theirs, conflict: c, yours: ["exposure.ev", "tone.curve"])
        #expect(both.value(at: "tone.curve") == nil && both.value(at: "tone.contrast")?.number == 1.2)
        // A setting made where nothing was.
        #expect(ServerEdit().setting("mixer.orange.saturation", to: .number(10)).value(at: "mixer.orange.saturation")?.number == 10)
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ServerSave(edit: both, base: "n7", checkpoint: false, session: "s", resolves: "n8"))) as? [String: Any]
        #expect(body?["resolves"] as? String == "n8" && body?["base"] as? String == "n7")
    }

    @Test("A proxy is read from its headers, and refused when they don't fit")
    func proxy() throws {
        let url = URL(string: "https://example.test/api/device/library/assets/abc/proxy")!
        let pixels = Data(count: 4 * 2 * 8)
        let good = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": ServerProxy.contentType, "X-Width": "4", "X-Height": "2", "X-Process-Version": "12",
        ])!
        let proxy = try #require(ServerProxy.parse(good, pixels))
        #expect(proxy.width == 4 && proxy.height == 2 && proxy.processVersion == 12)
        let short = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": ServerProxy.contentType, "X-Width": "4", "X-Height": "3",
        ])!
        #expect(ServerProxy.parse(short, pixels) == nil)
        let html = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        #expect(ServerProxy.parse(html, pixels) == nil)
    }

    @Test("Requests go under the device prefix's library part, with the token")
    func requests() {
        let client = ServerClient()
        let server = URL(string: "https://sidecar.example")!
        let r = client.libraryRequest(server, "folders/1/list", token: "t0k", query: ["dir": "2026/2026-12-14"])
        #expect(r.url?.absoluteString == "https://sidecar.example/api/device/library/folders/1/list?dir=2026/2026-12-14")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer t0k")
        let p = client.libraryRequest(server, "assets/abc/proxy", token: "t", query: ["long_edge": "2560"])
        #expect(p.url?.absoluteString == "https://sidecar.example/api/device/library/assets/abc/proxy?long_edge=2560")
    }
}

/// In the Requests suite: the stub's answer is shared, one test at a time.
extension Requests {
    @Test func theServersStocksAreListedWithTheirKinds() async throws {
        let server = URL(string: "https://photos.example.com")!
        let session = Stub.session(200, """
        [{"id":"hp5-plus","name":"HP5 PLUS","maker":"ILFORD","kind":"black-and-white","sheet":{"title":"HP5","date":"2018-11"}},
         {"id":"e100","name":"E100","maker":"Kodak","kind":"colour","sheet":{"title":"E100","publication":"E-4000","date":"2019-01"}}]
        """)
        let stocks = try await ServerClient(session: session).stocks(server: server, token: "t")
        #expect(stocks.map(\.kind) == ["black-and-white", "colour"])
        #expect(stocks.last?.sheet.publication == "E-4000")
        #expect(Stub.lock.withLock { Stub.seen.first }?.url?.absoluteString == "https://photos.example.com/api/device/library/stocks")
        _ = try await ServerClient(session: Stub.session(200, "{}")).stockFile(server: server, token: "t", id: "e100")
        #expect(Stub.lock.withLock { Stub.seen.first }?.url?.absoluteString == "https://photos.example.com/api/device/library/stocks/e100/file")
    }

    @Test func aPhotosMasksAreAskedOfTheLibraryAndRead() async throws {
        let server = URL(string: "https://photos.example.com")!
        let session = Stub.session(200, """
        {"available":true,"names":["subject","sky","hair"],"faces":[{"score":0.98,"bounds":[0.4,0.2,0.1,0.15],
         "landmarks":[[0.42,0.25],[0.47,0.25],[0.45,0.28],[0.43,0.31],[0.47,0.31]]}],"airlight":null,
         "madeBy":{"subject":"birefnet","sky":"skyseg","hair":"mediapipe"},"refined":false,"refinable":true}
        """)
        let set = try await ServerClient(session: session).masks(server: server, token: "t", key: "abc")
        #expect(set.available && set.names == ["subject", "sky", "hair"])
        #expect(set.madeBy["sky"] == "skyseg" && set.faces.first?.landmarks.count == 5 && set.airlight == nil)
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.url?.absoluteString == "https://photos.example.com/api/device/library/assets/abc/masks")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer t")

        let none = try JSONDecoder().decode(ServerMaskSet.self, from: Data(#"{"available":false}"#.utf8))
        #expect(!none.available && none.names.isEmpty && none.madeBy.isEmpty)

        _ = try await ServerClient(session: Stub.session(200, "png")).mask(server: server, token: "t", key: "abc", name: "face-skin")
        let one = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(one.url?.absoluteString == "https://photos.example.com/api/device/library/assets/abc/masks/face-skin")
    }

    @Test func aPhotosCameraProfileIsAskedByItsRouteAndRead() async throws {
        let server = URL(string: "https://photos.example.com")!
        let session = Stub.session(200, """
        {"name":"Camera Standard","forward":[[2856.0,[[0.6,0.2,0.1],[0.3,0.7,0.0],[0.0,0.1,0.7]]]],
         "hueSat":[[2856.0,{"dims":[1,2,1],"data":[0,1,1,5,1.5,1],"srgb":false}]],"look":null}
        """)
        let route = "/api/device/library/assets/abc/camera-profile"
        let profile = try #require(try await ServerClient(session: session).cameraProfile(server: server, token: "t", route: route))
        #expect(profile.name == "Camera Standard" && profile.forward.count == 1 && profile.hueSat.first?.table.dims == [1, 2, 1])
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.url?.absoluteString == "https://photos.example.com" + route)
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        // By the photo's key: the same route.
        _ = try await ServerClient(session: Stub.session(200, #"{"name":"x"}"#)).cameraProfile(server: server, token: "t", key: "abc")
        #expect(Stub.lock.withLock { Stub.seen.first }?.url?.absoluteString == "https://photos.example.com" + route)
        // A file that carries none; a route that isn't the server's own.
        #expect(try await ServerClient(session: Stub.session(404, "")).cameraProfile(server: server, token: "t", route: route) == nil)
        await #expect(throws: ServerError.notTonalite) {
            try await ServerClient(session: session).cameraProfile(server: server, token: "t", route: "https://elsewhere.example/profile")
        }
    }

    @Test func aServerWithoutTheGrantSaysSo() async {
        let server = URL(string: "https://photos.example.com")!
        let session = Stub.session(403, "This device may not browse the library.")
        await #expect(throws: ServerError.refused(status: 403, message: "This device may not browse the library.")) {
            try await ServerClient(session: session).masks(server: server, token: "t", key: "abc")
        }
    }
}
