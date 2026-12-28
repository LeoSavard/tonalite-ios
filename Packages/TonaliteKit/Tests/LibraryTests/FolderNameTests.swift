// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A drive's folder named as Files names it (Library's FolderName).

import Library
import Testing

@Suite struct FolderNameTests {
    private static let mounts = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.userfsd/AE131178-9D81-3F43-8405-1DD8082DF946"

    @Test func aDrivesFolderHasTheDrivesName() {
        #expect(FolderName.shown(path: Self.mounts + "/Tonalité", volume: "iOS-drive") == "iOS-drive/Tonalité")
        #expect(FolderName.shown(path: Self.mounts + "/Films/2026/Tonalité/", volume: "iOS-drive") == "iOS-drive/Films/2026/Tonalité")
        // The drive itself.
        #expect(FolderName.shown(path: Self.mounts, volume: "iOS-drive") == "iOS-drive")
    }

    /// The code iOS mounts it under is never shown.
    @Test func aDriveWithoutANameIsItsFolder() {
        #expect(FolderName.shown(path: Self.mounts + "/Tonalité", volume: nil) == "Tonalité")
        #expect(FolderName.shown(path: Self.mounts + "/Tonalité", volume: "") == "Tonalité")
    }

    @Test func aFolderOfTheIPhonesIsItsName() {
        #expect(FolderName.shown(path: "/private/var/mobile/Containers/Shared/AppGroup/1/File Provider Storage/Tonalité", volume: "Data") == "Tonalité")
    }

    @Test func theRoomIsSaid() throws {
        let said = try #require(FolderName.room(free: 1_200_000_000_000, of: 2_000_000_000_000))
        #expect(said.contains(" free of ") && said.hasPrefix("1"))
        #expect(FolderName.room(free: 500_000_000, of: nil)?.hasSuffix(" free") == true)
        #expect(FolderName.room(free: nil, of: 5) == nil && FolderName.room(free: -1, of: 5) == nil)
    }
}
