// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The external drive tried on the phone, with the person who pulls it out (the owner, 2027-01-02: "Add a test to the on-device suite
// that tests the external drive discovery, failure recovery after disconnecting the drive whilst its working, and any other relevant
// tests"; docs/PHONE-TEST.md, "The drive, with you"): found, written and read, photos moved to it and back, merged on it; then pulled out at
// rest, while photos move and while they merge, and plugged back in after each. It goes by the app's own ways (Storage's `move`, the
// library, the merges' queue), on photos it makes up itself, each file's sum written down as it is made; they are deleted after.
//
// In the simulator a folder stands in for the drive and pulls itself out (Storage's `standIn(plugged:)`): PhoneTestCrawl.

import Capture
import CryptoKit
import Foundation
import ImageIO
import Library
import QuartzCore
import Still
import UIKit

/// The photos of one run, made up, and what each file of them was.
private final class DrivePhotos: @unchecked Sendable {
    struct Made: Sendable {
        let name: String
        let files: [String: (sum: String, changed: Date)]
    }

    let short = UserDefaults.standard.bool(forKey: "phoneTest.short")
    private let stamp: String
    private var count = 0
    /// Single ones, each with a large file beside it, as a shot's DNGs are large; and bursts, to merge.
    var singles: [Made] = []
    var bursts: [Made] = []

    init() {
        let f = DateFormatter()
        (f.locale, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyyMMdd-HHmmss")
        stamp = f.string(from: Date())
    }

    /// The names it will use, to be written down before the first is made.
    func names(_ n: Int) -> [String] {
        defer { count += n }
        return (count..<(count + n)).map { "test-\(stamp)-\($0)" }
    }

    static func sum(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // From the drive, not from what the phone remembers of it.
        _ = fcntl(file.fileDescriptor, F_NOCACHE, 1)
        var hash = SHA256()
        while let part = try file.read(upToCount: 8 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// A photo made in `top`. Two days old, so that a date not kept shows.
    func make(_ name: String, burst: Bool, in top: URL) throws -> Made {
        let folder = top.appendingPathComponent(name, isDirectory: true), then = Date().addingTimeInterval(-172_800)
        if burst { try TestChart.series(.burst, into: folder, date: then) } else {
            _ = try TestChart.shot(into: folder, date: then, threeCameras: false, depth: false)
            let block = Data((0..<(1 << 20)).map { _ in UInt8.random(in: 0...255) })
            let url = folder.appendingPathComponent("beside.bin")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let file = try FileHandle(forWritingTo: url)
            for _ in 0..<(short ? 4 : 200) { try file.write(contentsOf: block) }
            try file.close()
        }
        var files: [String: (String, Date)] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try FileManager.default.setAttributes([.creationDate: then, .modificationDate: then], ofItemAtPath: url.path)
            files[url.lastPathComponent] = (try Self.sum(url), then)
        }
        return Made(name: name, files: files)
    }

    /// What is wrong with a photo in `top`; nil, whole.
    static func wrong(_ made: Made, in top: URL) -> String? {
        let folder = top.appendingPathComponent(made.name, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return "it is not there" }
        for (name, was) in made.files {
            let url = folder.appendingPathComponent(name)
            guard let sum = try? sum(url) else { return "\(name.hasSuffix("dng") ? "a frame" : name) is missing or cannot be read" }
            guard sum == was.sum else { return "\(name.hasSuffix("dng") ? "a frame" : name) is not as it was" }
            // A drive may keep its times to two seconds.
            let changed = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            guard let changed, abs(changed.timeIntervalSince(was.changed)) < 3 else { return "a date was not kept" }
        }
        return nil
    }
}

extension PhoneTestRun {
    private static let phone = Storage.shared.phone.appendingPathComponent("Shots", isDirectory: true)
    private static func drive() throws -> URL {
        guard let d = Storage.shared.driveFolder else { throw Wrong("the drive is not there") }
        return d.appendingPathComponent("Shots", isDirectory: true)
    }

    func beginDrive() {
        guard !active, Storage.shared.driveFolder != nil else { return }
        let photos = DrivePhotos()
        begin("drive", said: "the drive begins") { [self] in
            ScreenAwake.set("drive test", true)
            return driveJobs(photos)
        } after: {
            ScreenAwake.set("drive test", false)
            #if DEBUG
            if UserDefaults.standard.string(forKey: "TonaliteDrive") != nil, Storage.shared.driveFolder == nil { Storage.shared.standIn(plugged: true) }
            #endif
            _ = await Storage.shared.changed()
            await ShotLibrary.shared.refresh()
        }
    }

    private func driveJobs(_ photos: DrivePhotos) -> [Job] {
        var all: [Job] = []
        func add(_ name: String, _ what: String, _ body: @escaping @MainActor () async throws -> (Double?, String)) { all.append(Job(name: name, what: what, body: body)) }

        add("Finding the drive", "as it is now") {
            await Task.detached { Storage.shared.refresh() }.value
            guard let d = Storage.shared.driveFolder else { throw Wrong("the drive is not there") }
            let format = (try? d.resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey]))?.volumeLocalizedFormatDescription
            let room = await Task.detached { Storage.shared.room() }.value
            guard let room else { throw Wrong("its room cannot be read") }
            return (nil, [format, room].compactMap { $0 }.joined(separator: ", "))
        }
        add("Writing and reading", photos.short ? "16 MB" : "1 GB") {
            guard let d = Storage.shared.driveFolder else { throw Wrong("the drive is not there") }
            let said = try await Task.detached { try Self.speed(d.appendingPathComponent(".tonalite-test"), blocks: photos.short ? 2 : 128) }.value
            return (nil, said)
        }
        add("Making photos", "to move and to merge") { [self] in
            let names = photos.names(7)
            run.shots += names
            write()
            let top = Self.phone
            (photos.singles, photos.bursts) = try await Task.detached {
                try FileManager.default.createDirectory(at: top, withIntermediateDirectories: true)
                return (try names.prefix(4).map { try photos.make($0, burst: false, in: top) }, try names.dropFirst(4).map { try photos.make($0, burst: true, in: top) })
            }.value
            await ShotLibrary.shared.refresh()
            try stand(photos.singles + photos.bursts, .phone)
            return (nil, "")
        }
        add("Moving photos", "to the drive") { [self] in
            let took = try await move(photos.singles + photos.bursts, toDrive: true)
            return (took, "")
        }
        add("Moving photos", "back to the phone") { [self] in (try await move(photos.singles, toDrive: false), "") }
        add("Merging on the drive", "a burst") { [self] in
            let began = CACurrentMediaTime()
            try await merge(Array(photos.bursts.prefix(1)))
            return (CACurrentMediaTime() - began, "")
        }

        add("Pulled out", "at rest") { [self] in
            _ = try await move(photos.singles, toDrive: true)
            let pictures = ShotLibrary.shared.items.filter { i in photos.singles.contains { $0.name == i.id } }.map(\.picture)
            await ShotPreviews.makeLarge(of: pictures)
            try await pulled("Pull the drive out now.")
            await ShotLibrary.shared.refresh()
            try stand(photos.singles + photos.bursts, .away)
            guard pictures.allSatisfy({ ShotPreviews.shared.shown(of: $0) != nil }) else { throw Wrong("a photo has no picture without the drive") }
            guard Storage.shared.folder("Shots").standardizedFileURL == Self.phone.standardizedFileURL else { throw Wrong("new photos still go to the drive") }
            return (nil, "")
        }
        add("Plugged back in", "after a rest") { [self] in
            try await plugged()
            try stand(photos.singles + photos.bursts, .drive)
            try await whole(photos.singles + photos.bursts, in: try Self.drive())
            return (nil, "")
        }

        add("Pulled out", "while photos move") { [self] in
            // To the phone and to the drive again until it is pulled out.
            let singles = photos.singles, going = Task { () -> (moves: Int, why: String?) in
                var moves = 0
                while stopping == nil {
                    let out = moves % 2 == 1, top = out ? Self.phone : (try? Self.drive())
                    guard let top else { return (moves, nil) }
                    let moved = await Storage.shared.move(singles.map { top.appendingPathComponent($0.name, isDirectory: true) }, toDrive: out)
                    if let why = moved.problem { return (moves, why) }
                    moves += 1
                }
                return (moves, nil)
            }
            try await pulled("Pull the drive out now, while photos move.")
            let (ended, moves, why) = await Self.within(20, going)
            guard ended else { throw Wrong("the move did not end in 20 seconds") }
            await ShotLibrary.shared.refresh()
            let there = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.phone.path)) ?? [])
            let here = singles.filter { there.contains($0.name) }
            try await whole(here, in: Self.phone)
            return (nil, "after \(moves) move(s), \(here.count) of \(singles.count) on the phone: \(why ?? "nothing said")")
        }
        add("Plugged back in", "after the move") { [self] in
            try await plugged()
            // Each whole in one place at least, and nothing left half moved.
            let drive = try Self.drive(), phone = Self.phone
            let lost = await Task.detached { photos.singles.filter { DrivePhotos.wrong($0, in: drive) != nil && DrivePhotos.wrong($0, in: phone) != nil }.count }.value
            guard lost == 0 else { throw Wrong("\(lost) of \(photos.singles.count) photos are whole nowhere") }
            let halves = [drive, phone].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }.filter { $0.hasPrefix(Storage.halfway) }
            guard halves.isEmpty else { throw Wrong("\(halves.count) left half moved") }
            return (nil, String(format: "moved again in %.1f s", try await move(photos.singles, toDrive: true)))
        }

        add("Pulled out", "while photos merge") { [self] in
            let bursts = photos.bursts, top = try Self.drive(), going = Task { () -> (moves: Int, why: String?) in
                var times = 0
                while stopping == nil, Storage.shared.driveFolder != nil {
                    for b in bursts {
                        try? FileManager.default.removeItem(at: top.appendingPathComponent(b.name).appendingPathComponent(Shot.mergedName(in: top.appendingPathComponent(b.name))))
                        MergeQueue.shared.add(top.appendingPathComponent(b.name, isDirectory: true), kind: .burst)
                    }
                    while bursts.contains(where: { MergeQueue.shared.has(top.appendingPathComponent($0.name)) }) { try? await Task.sleep(for: .milliseconds(100)) }
                    if let why = bursts.compactMap({ MergeQueue.shared.failures[$0.name] }).first { return (times, why) }
                    times += 1
                }
                return (times, nil)
            }
            try await pulled("Pull the drive out now, while photos merge.")
            let (ended, rounds, why) = await Self.within(90, going)
            guard ended else { throw Wrong("the merges did not end in a minute and a half") }
            return (nil, "after \(rounds * bursts.count) merge(s): \(why ?? "nothing said")")
        }
        add("Plugged back in", "after the merges") { [self] in
            try await plugged()
            let drive = try Self.drive()
            try await whole(photos.bursts, in: drive)
            let halves = await Task.detached { photos.bursts.filter { b in
                let folder = drive.appendingPathComponent(b.name), merge = folder.appendingPathComponent(Shot.mergedName(in: folder))
                guard FileManager.default.fileExists(atPath: merge.path) else { return false }
                return (try? LinearDNGWriter.pixel(merge, x: 8, y: 8)) == nil
            }.count }.value
            guard halves == 0 else { throw Wrong("\(halves) merge(s) were left half written") }
            let began = CACurrentMediaTime()
            try await merge(photos.bursts)
            return (nil, String(format: "merged again in %.1f s", CACurrentMediaTime() - began))
        }

        add("Gone from the drive", "one photo deleted on it") { [self] in
            guard let one = photos.singles.first else { throw Wrong("no photo") }
            try FileManager.default.removeItem(at: try Self.drive().appendingPathComponent(one.name, isDirectory: true))
            await ShotLibrary.shared.refresh()
            try stand([one], .missing)
            ShotLibrary.shared.forget([one.name])
            await ShotLibrary.shared.refresh()
            guard !ShotLibrary.shared.items.contains(where: { $0.id == one.name }) else { throw Wrong("it is still in the library") }
            return (nil, "")
        }
        add("Deleting photos", "all of the test’s") {
            let names = Set((photos.singles + photos.bursts).map(\.name))
            await ShotLibrary.shared.delete(ShotLibrary.shared.items.filter { names.contains($0.id) })
            let left = Storage.shared.folders("Shots").flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }.filter { f in names.contains { f.hasSuffix($0) } }
            guard left.isEmpty, !ShotLibrary.shared.items.contains(where: { names.contains($0.id) }) else { throw Wrong("\(left.count) left") }
            return (nil, "")
        }
        return all
    }

    // MARK: What the person does

    /// Asks for the drive to be pulled out, and waits until the app knows it, two minutes at most.
    private func pulled(_ words: String) async throws { try await hand(words, plugged: false, otherwise: "the drive was not pulled out, or the app did not notice") }
    private func plugged() async throws {
        try await hand("Plug it back in.", plugged: true, otherwise: "the drive was not found again")
        await ShotLibrary.shared.refresh()
    }

    private func hand(_ words: String, plugged: Bool, otherwise: String) async throws {
        prompt = words
        defer { prompt = nil }
        let haptic = UINotificationFeedbackGenerator()
        haptic.notificationOccurred(.warning)
        #if DEBUG
        if UserDefaults.standard.string(forKey: "TonaliteDrive") != nil {
            try? await Task.sleep(for: .seconds(1))
            Storage.shared.standIn(plugged: plugged)
        }
        #endif
        let end = CACurrentMediaTime() + 120
        while (Storage.shared.driveFolder != nil) != plugged {
            if stopping != nil { throw Wrong("stopped") }
            guard CACurrentMediaTime() < end else { throw Wrong(otherwise) }
            try? await Task.sleep(for: .milliseconds(200))
            _ = await Storage.shared.changed()
        }
    }

    // MARK: What the app does

    /// Moved as the library moves them, whole on the other side and gone from this one, and the library knows it: the seconds of the move.
    private func move(_ made: [DrivePhotos.Made], toDrive: Bool) async throws -> Double {
        let drive = try Self.drive(), from = toDrive ? Self.phone : drive, to = toDrive ? drive : Self.phone
        let here = made.filter { FileManager.default.fileExists(atPath: from.appendingPathComponent($0.name).path) }
        let began = CACurrentMediaTime()
        let moved = await Storage.shared.move(here.map { from.appendingPathComponent($0.name, isDirectory: true) }, toDrive: toDrive)
        let took = CACurrentMediaTime() - began
        if let why = moved.problem { throw Wrong(why) }
        try await whole(made, in: to)
        guard !made.contains(where: { FileManager.default.fileExists(atPath: from.appendingPathComponent($0.name).path) }) else { throw Wrong("a photo is on both sides") }
        await ShotLibrary.shared.refresh()
        try stand(made, toDrive ? .drive : .phone)
        return took
    }

    private func whole(_ made: [DrivePhotos.Made], in top: URL) async throws {
        if let why = await Task.detached(operation: { made.lazy.compactMap { DrivePhotos.wrong($0, in: top) }.first }).value { throw Wrong(why) }
    }

    /// The library says so of each.
    private func stand(_ made: [DrivePhotos.Made], _ standing: ShotIndex.Standing) throws {
        for m in made {
            guard let item = ShotLibrary.shared.items.first(where: { $0.id == m.name }) else { throw Wrong("a photo is not in the library") }
            guard item.standing == standing else { throw Wrong("the library says “\(item.standing.rawValue)” of a photo, not “\(standing.rawValue)”") }
        }
    }

    private func merge(_ bursts: [DrivePhotos.Made]) async throws {
        let top = try Self.drive()
        for b in bursts { MergeQueue.shared.add(top.appendingPathComponent(b.name, isDirectory: true), kind: .burst) }
        try await until(180, "the merge did not end in three minutes", each: .milliseconds(100)) { !bursts.contains { MergeQueue.shared.has(top.appendingPathComponent($0.name)) } }
        if let why = bursts.compactMap({ MergeQueue.shared.failures[$0.name] }).first { throw Wrong(why) }
        await ShotLibrary.shared.refresh()
        for b in bursts { guard ShotLibrary.shared.items.first(where: { $0.id == b.name })?.merged == true else { throw Wrong("the library does not say it is merged") } }
    }

    /// What `going` came to, where it ends within `seconds`.
    private static func within(_ seconds: Double, _ going: Task<(moves: Int, why: String?), Never>) async -> (ended: Bool, count: Int, why: String?) {
        await withCheckedContinuation { told in
            var said = false
            Task {
                let (n, why) = await going.value
                if !said { said = true; told.resume(returning: (true, n, why)) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if !said { said = true; told.resume(returning: (false, 0, nil)) }
            }
        }
    }

    /// Writes `blocks` of 8 MB, has them on the drive itself, reads them back from it, and says how fast.
    nonisolated private static func speed(_ url: URL, blocks: Int) throws -> String {
        defer { try? FileManager.default.removeItem(at: url) }
        let block = Data((0..<(8 << 20)).map { _ in UInt8.random(in: 0...255) })
        FileManager.default.createFile(atPath: url.path, contents: nil)
        var file = try FileHandle(forWritingTo: url), began = CACurrentMediaTime(), hash = SHA256()
        for _ in 0..<blocks {
            try file.write(contentsOf: block)
            hash.update(data: block)
        }
        _ = fcntl(file.fileDescriptor, F_FULLFSYNC)
        try file.close()
        let bytes = Double(blocks * block.count) / 1e6, wrote = bytes / (CACurrentMediaTime() - began)
        file = try FileHandle(forReadingFrom: url)
        _ = fcntl(file.fileDescriptor, F_NOCACHE, 1)
        began = CACurrentMediaTime()
        var back = SHA256()
        while let part = try file.read(upToCount: block.count), !part.isEmpty { back.update(data: part) }
        let read = bytes / (CACurrentMediaTime() - began)
        try file.close()
        guard hash.finalize() == back.finalize() else { throw Wrong("what was read is not what was written") }
        return String(format: "%.0f MB/s written, %.0f read", wrote, read)
    }
}
