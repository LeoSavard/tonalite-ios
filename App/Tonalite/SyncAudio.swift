// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sync audio on the timeline (tonality-editor web/src/lib/modules/video/cut/editor.svelte.ts, `sync`, and its
// SyncSheet.svelte; its docs/VIDEO.md, "Sync audio"): a clip and a sound chosen, their two files run through the
// series of checks that finds where one was recorded in the other (Cut's SoundMatch.swift, the server's method), and
// the sound moved, whole, to line up with the clip (Cut's SyncSound.swift). Done on the phone, on the files it plays: nothing is sent.
// The web asks its server for the same checks (`POST /api/video/sync`).

import AVFoundation
import Cut
import Foundation
import SwiftUI

/// A film's sound and what the file says of itself, for the checks.
enum SoundFile {
    /// The longest sound read: four hours, as the server's.
    static let longest = 4.0 * 3600

    struct Read: Sendable {
        /// Mono at `SoundMatch.rate`, 16-bit; nil where the film has no sound.
        var sound: [Int16]?
        var about: SoundMatch.About
    }

    enum Problem: Error { case tooLong, unreadable }

    /// The film at `url` read: its first sound in mono at 8 kHz, its timecode's first frame as a time of day, and
    /// when it says it was made. Off the main thread.
    nonisolated static func read(_ url: URL) async throws -> Read {
        let asset = AVURLAsset(url: url)
        var about = SoundMatch.About()
        if let made = try? await asset.load(.creationDate), let date = try? await made.load(.dateValue) {
            about.createdS = date.timeIntervalSince1970
        }
        about.timecodeS = await timecode(asset)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return Read(sound: nil, about: about) }
        if let length = try? await asset.load(.duration), length.seconds > longest { throw Problem.tooLong }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw Problem.unreadable }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(SoundMatch.rate), AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Problem.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw Problem.unreadable }
        var sound = [Int16]()
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let from = sound.count
            sound.append(contentsOf: repeatElement(0, count: length / 2))
            let status = sound.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: (length / 2) * 2, destination: bytes.baseAddress! + from * 2)
            }
            if status != noErr { throw Problem.unreadable }
        }
        // Half a sound would be matched as if it were whole: a read that stopped is an error.
        guard reader.status == .completed else { throw Problem.unreadable }
        about.seconds = Double(sound.count) / Double(SoundMatch.rate)
        return Read(sound: sound, about: about)
    }

    /// The film's timecode at its first frame, in seconds since its midnight: the timecode track's first sample is
    /// a frame count (QuickTime File Format, "Timecode Sample Data": a 32-bit big-endian number), each frame as
    /// long as the track's format says.
    private nonisolated static func timecode(_ asset: AVURLAsset) async -> Double? {
        guard let track = try? await asset.loadTracks(withMediaType: .timecode).first,
              let format = try? await track.load(.formatDescriptions).first,
              CMFormatDescriptionGetMediaSubType(format) == kCMTimeCodeFormatType_TimeCode32,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading(), let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample),
              CMBlockBufferGetDataLength(block) >= 4 else { return nil }
        var raw: UInt32 = 0
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 4, destination: &raw) == noErr else { return nil }
        let frames = Int32(bitPattern: UInt32(bigEndian: raw))
        let frame = CMTimeCodeFormatDescriptionGetFrameDuration(format).seconds
        guard frames >= 0, frame.isFinite, frame > 0 else { return nil }
        return Double(frames) * frame
    }
}

/// What Sync audio found for one clip (the web's `SyncLine`): its report, and whether the sound was laid under it
/// (`laid`), waits for a yes (`unsure`), or couldn't be (`failed`, `why`).
struct SyncLine: Identifiable {
    enum State { case laid, unsure, failed }

    let id = UUID()
    /// The clip's piece, by its id, and the sound's.
    var video: String
    var sound: String
    var name: String
    var report: SoundMatch.Report?
    var state = State.failed
    var why = ""
}

extension VideoModel.Selection {
    var piece: Project.Piece {
        switch self {
        case .item(let i): .item(i)
        case .sound(let j): .sound(j)
        case .overlay(let k): .overlay(k)
        }
    }
}

extension VideoModel {
    /// What is chosen, as Sync audio takes it: one sound and the clips to lay it under (a box's choice).
    var syncPair: (videos: [Project.Piece], sound: Int)? {
        project.syncPair(chosen.map(\.piece))
    }

    /// The one piece chosen that could be half of a pair, the other half being somewhere on the timeline.
    private var syncHalf: Selection? {
        guard let s = selection else { return nil }
        let clips = project.items.contains { $0.kind == .video } || project.overlays.contains { $0.kind == .video }
        switch s {
        case .sound(let j): return project.sounds.indices.contains(j) && clips ? s : nil
        default: return project.isClip(s.piece) && !project.sounds.isEmpty ? s : nil
        }
    }

    var canSync: Bool { !syncing && !take && (syncPair != nil || syncHalf != nil) }

    /// What the Sync button will do, for VoiceOver.
    var syncLabel: String {
        if syncing { return "Matching the sounds" }
        if let p = syncPair { return p.videos.count > 1 ? "Sync the sound to the \(p.videos.count) clips" : "Sync the sound to the clip" }
        if syncFrom != nil { return "Now choose its other half" }
        if case .sound = syncHalf { return "Sync this sound: then choose its clip" }
        if syncHalf != nil { return "Sync audio: then choose the sound recorded with this clip" }
        return "Sync audio"
    }

    /// The line under the transport while Sync audio waits or works.
    var syncLine: String? {
        if syncing { return "Sync audio: matching the two sounds…" }
        guard let from = syncFrom else { return nil }
        return from.sound ? "Sync audio: now choose the clip this sound was recorded with"
                          : "Sync audio: now choose the sound recorded with this clip"
    }

    private func id(of p: Project.Piece) -> String? {
        switch p {
        case .item(let i): project.items[safe: i]?.id
        case .sound(let j): project.sounds[safe: j]?.id
        case .overlay(let k): project.overlays[safe: k]?.id
        }
    }

    private func clip(_ id: String) -> Project.Piece? {
        if let i = project.items.firstIndex(where: { $0.id == id }) { return .item(i) }
        if let k = project.overlays.firstIndex(where: { $0.id == id }) { return .overlay(k) }
        return nil
    }

    /// Sync pressed. A clip and a sound chosen by a box: matched. One piece chosen: it waits for its other half,
    /// the next piece chosen (`picked`).
    func sync() {
        guard !syncing else { return }
        if let pair = syncPair {
            Task { await sync(pair.videos, sound: pair.sound) }
        } else if let half = syncHalf, let id = id(of: half.piece) {
            if case .sound = half { syncFrom = (id, true) } else { syncFrom = (id, false) }
        } else {
            syncFrom = nil
        }
    }

    /// A piece chosen while Sync audio waits for its other half: where it is that half, the two are matched.
    func picked(_ s: Selection?) {
        guard let from = syncFrom else { return }
        syncFrom = nil
        guard let s else { return }
        if from.sound, project.isClip(s.piece), let j = project.sounds.firstIndex(where: { $0.id == from.id }) {
            Task { await sync([s.piece], sound: j) }
        } else if !from.sound, case .sound(let j) = s, let first = clip(from.id) {
            Task { await sync([first], sound: j) }
        }
    }

    /// Each clip's file and the sound's run through the checks, one after the other, and every match that is sure
    /// or likely laid (one step of undo); the rest are listed to be looked at.
    private func sync(_ videos: [Project.Piece], sound index: Int) async {
        guard let sound = project.sounds[safe: index] else { return }
        let pieces: [(id: String, key: String)] = videos.compactMap { v in
            switch v {
            case .item(let i): project.items[safe: i].map { ($0.id, $0.key) }
            case .overlay(let k): project.overlays[safe: k].map { ($0.id, $0.key) }
            case .sound: nil
            }
        }
        syncing = true
        defer { syncing = false }
        var lines = [SyncLine]()
        var files: [String: SoundFile.Read] = [:]
        func read(_ key: String) async -> (SoundFile.Read?, String) {
            if let f = files[key] { return (f, "") }
            guard let url = library.clip(key)?.url else { return (nil, "Its film isn’t on this iPhone yet.") }
            do {
                let f = try await Task.detached(priority: .userInitiated) { try await SoundFile.read(url) }.value
                files[key] = f
                return (f, "")
            } catch SoundFile.Problem.tooLong {
                return (nil, "It is over four hours long: too long to match here.")
            } catch {
                return (nil, "Its sound couldn’t be read.")
            }
        }
        for piece in pieces {
            var line = SyncLine(video: piece.id, sound: sound.id, name: library.clip(piece.key)?.name ?? "A clip")
            defer { lines.append(line) }
            if piece.key == sound.key {
                line.why = "This sound is the clip’s own: choose one from another recording."
                continue
            }
            let (a, whyA) = await read(piece.key)
            let (b, whyB) = await read(sound.key)
            guard let a, let b else {
                line.why = a == nil ? whyA : "The recording: \(whyB.prefix(1).lowercased() + whyB.dropFirst())"
                continue
            }
            let (sa, sb, aboutA, aboutB) = (a.sound, b.sound, a.about, b.about)
            let report = await Task.detached(priority: .userInitiated) { SoundMatch.check(sa, aboutA, sb, aboutB).report }.value
            line.report = report
            if report.offsetS == nil || report.verdict == nil {
                line.why = report.checks.first { $0.pass == false }?.words ?? "The two couldn’t be matched."
            } else if report.verdict == .unsure {
                line.state = .unsure
            } else {
                line.state = .laid
            }
        }
        // Laid on the timeline as it is now: it may have changed while the checks ran.
        var changed = false
        for i in lines.indices where lines[i].state == .laid {
            if lay(&lines[i]) { changed = true }
        }
        if changed {
            selection = project.sounds.firstIndex { $0.id == sound.id }.map { Selection.sound($0) }
            committed()
        }
        synced = lines
    }

    /// A line's match laid on the timeline; the line says why where it can't be.
    private func lay(_ line: inout SyncLine) -> Bool {
        guard let r = line.report, let offset = r.offsetS, let method = r.method, let verdict = r.verdict,
              let video = clip(line.video), let j = project.sounds.firstIndex(where: { $0.id == line.sound }) else {
            (line.state, line.why) = (.failed, "The clip or the sound is no longer on the timeline.")
            return false
        }
        let seconds = library.clip(project.sounds[j].key)?.duration ?? .infinity
        guard project.syncSound(video, sound: j, offsetS: offset, rate: r.rate, method: method, verdict: verdict,
                                soundSeconds: seconds) != nil else {
            (line.state, line.why) = (.failed, "The recording was running, but not while this part of the clip was shot.")
            return false
        }
        line.state = .laid
        return true
    }

    /// A match the checks weren't sure of, laid all the same (the review's "Use it"): to be judged by ear.
    func useSynced(_ id: UUID) {
        guard var lines = synced, let i = lines.firstIndex(where: { $0.id == id }), lines[i].state == .unsure else { return }
        if lay(&lines[i]) { committed() }
        synced = lines
    }
}

/// What Sync audio found (the web's SyncSheet.svelte): a line a clip, how sure the match is in a plain word, each
/// check of the series with what it found, and, for a match the checks weren't sure of, a button that lays it all
/// the same. Sure and likely matches are laid already; Undo takes them back.
struct SyncSheet: View {
    let model: VideoModel
    @Environment(\.dismiss) private var dismiss

    private func word(_ l: SyncLine) -> String {
        if l.state == .failed { return "Not synced" }
        return (l.report?.verdict?.label ?? "Unsure") + (l.state == .laid ? " · synced" : "")
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.synced ?? []) { line in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(line.name).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(word(line)).font(.footnote)
                                .foregroundStyle(line.state == .failed ? Color.danger : line.state == .unsure ? Color.warning : Color.fg2)
                        }
                        if !line.why.isEmpty { Text(line.why).font(.footnote).foregroundStyle(Color.fg2) }
                        ForEach(line.report?.checks ?? []) { check in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: check.pass == nil ? "minus" : check.pass == true ? "checkmark" : "xmark")
                                    .font(.caption2.weight(.semibold)).frame(width: 12)
                                    .foregroundStyle(check.pass == false ? Color.warning : Color.fg2)
                                    .accessibilityLabel(check.pass == nil ? "Not checked" : check.pass == true ? "Passed" : "Failed")
                                Text(check.words).font(.caption).foregroundStyle(Color.fg2)
                            }
                            .accessibilityElement(children: .combine)
                        }
                        if line.state == .unsure {
                            HStack {
                                Text("Not sure enough to lay it without asking.").font(.caption).foregroundStyle(Color.fg2)
                                Spacer()
                                Button("Use it") { model.useSynced(line.id) }.buttonStyle(ControlButtonStyle(tone: .quiet))
                                    .accessibilityIdentifier("sync.use")
                            }
                        }
                    }
                    .listRowBackground(Color.raised)
                    .accessibilityIdentifier("sync.line")
                }
                Text("A synced sound is moved, whole, to line up with its clip; the clip’s own sound stays, muted. A sound already lined up with one clip stays for the next: that clip moves to it, onto a lane if it was in the storyline. Undo takes it back.")
                    .font(.caption).foregroundStyle(Color.fg2).listRowBackground(Color.clear)
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Sync audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

// MARK: The wire (Cut/Wire.swift)

extension VideoModel {
    /// What is chosen is on a wire: a clip synced with a sound, or a sound with clips wired to it.
    var selectionWired: Bool { selection.map { project.isWired($0.piece) } ?? false }
    var selectionIsSound: Bool { if case .sound = selection { true } else { false } }

    /// The wire of what is chosen taken off: the clip and the sound stay where they are, and move apart from then on.
    func unwire() {
        guard let selection, selectionWired else { return }
        project.unwire(selection.piece)
        committed()
    }
}
