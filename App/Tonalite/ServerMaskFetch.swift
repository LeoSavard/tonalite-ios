// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Your server's masks for the iPhone's own photo, read whole (no web counterpart: the device's side of DEVICES.md
// step 2): the photo held by the server (claimed by its SHA-1, sent only where the person asked and the server hasn't
// it), the set, and each mask the editor uses, the refined subject under its own address. For the editor
// (EditorModel's `readOwnPhotoServerMasks`) and the batch export (BatchExport.swift).

import Decode
import Develop
import Foundation
import Server

enum ServerMaskFetch {
    struct Read: Sendable {
        let key: String
        let set: ServerMaskSet
        /// By name; the depth mask left out where `keepDepth`.
        let masks: [String: ModelMask]
    }

    /// `upload`: send the photo where the server hasn't it (only when the person asked; else `DeviceAssetMissing`).
    /// `keepDepth`: the photo has its own depth, so the server's isn't fetched. `sending` is told before an upload.
    static func own(
        client: ServerClient, server: URL, token: String, file: URL, name: String, upload: Bool, keepDepth: Bool,
        sending: @escaping @Sendable () -> Void = {}
    ) async throws -> Read {
        let key = try await client.hold(server: server, token: token, file: file, name: name, upload: upload, sending: sending)
        let set = try await client.deviceMasks(server: server, token: token, key: key)
        guard set.available else {
            throw ServerMaskError("Your server has no models to make masks with. Its Settings → Models installs them.")
        }
        let wanted = set.names.filter { MaskLayer.modelNames.contains($0) && !(keepDepth && $0 == "depth") }
        let masks = try await fetch(wanted) { try await client.deviceMask(server: server, token: token, key: key, name: $0, refined: set.refined) }
        return Read(key: key, set: set, masks: masks)
    }

    /// Each of `names` read by `png`, side by side; one that isn't a PNG is left out.
    static func fetch(_ names: [String], png: @escaping @Sendable (String) async throws -> Data) async throws -> [String: ModelMask] {
        try await withThrowingTaskGroup(of: (String, ModelMask?).self) { group in
            for name in names { group.addTask { (name, ModelMask(png: try await png(name))) } }
            var made: [String: ModelMask] = [:]
            for try await (name, mask) in group { made[name] = mask }
            return made
        }
    }

    /// What the person reads when the masks couldn't be had.
    static func why(_ error: Error) -> String {
        switch error as? ServerError {
        case .refused(413, _)?: return "The photo is larger than your server takes from this iPhone."
        case .refused(507, _)?: return "Your server has no room left for this iPhone's photos."
        case let e?: return e.description
        case nil: return (error as? DeviceAssetMissing)?.description ?? error.localizedDescription
        }
    }
}
