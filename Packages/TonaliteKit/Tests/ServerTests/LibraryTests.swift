// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Library mode's shapes (Library.swift), as the server's routes answer them (tonality-editor, crates/api/src/lib.rs
// `get_edit`, `get_history`, `meta`; crates/api/src/folders.rs).

import Foundation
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
