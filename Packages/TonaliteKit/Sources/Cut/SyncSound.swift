// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sync audio on the timeline (tonality-editor web/src/lib/modules/video/cut/model.ts: `syncPair`, `syncSound`; its
// docs/VIDEO.md, "Sync audio"): a sound laid under the clip it was recorded with, where the checks (SoundMatch.swift,
// or the server's `POST /api/video/sync`) found the two were recorded together. Plain Swift, tested on Linux
// (SyncSoundTests, the web's scripts/cut.test.mjs).

import Foundation

extension Project.Sound {
    /// What Sync audio found for a sound (the web's `Synced`, storyline.ts): the piece it was laid under (`to`, its
    /// id); where in the sound's clip that piece's clip's first moment is heard (`offsetS`) and
    /// the sound's clock against the clip's (`rate`, left out at 1); how it was found and how sure.
    public struct Synced: Codable, Equatable, Sendable {
        public var to: String?
        public var offsetS: Double
        public var rate: Double?
        public var method: SoundMatch.Method
        public var verdict: SoundMatch.Verdict

        public init(to: String?, offsetS: Double, rate: Double? = nil, method: SoundMatch.Method,
                    verdict: SoundMatch.Verdict) {
            (self.to, self.offsetS, self.rate, self.method, self.verdict) = (to, offsetS, rate, method, verdict)
        }

        enum CodingKeys: String, CodingKey {
            case to, offsetS = "offset_s", rate, method, verdict
        }
    }
}

extension Project {
    /// A piece of the timeline, by its index in its list: what Sync audio is given (the app's `Selection`).
    public enum Piece: Hashable, Sendable {
        case item(Int)
        case sound(Int)
        case overlay(Int)
    }

    /// A drift that moves the sound less than this over the piece, in seconds, isn't played out: the sound keeps its
    /// own pace and is laid right at the piece's middle. Over it, the sound plays at the pace that keeps it under the
    /// picture to the end. Half a frame at 24 a second (the web's `DRIFT_PLAYED`).
    public static let driftPlayed = 0.02

    /// Whether `piece` has a picture and a clip of its own: a storyline clip, or a video on a lane.
    public func isClip(_ piece: Piece) -> Bool {
        switch piece {
        case .item(let i): return items.indices.contains(i) && items[i].kind == .video
        case .overlay(let k): return overlays.indices.contains(k) && overlays[k].kind == .video
        case .sound: return false
        }
    }

    /// What Sync audio works on among what is chosen: the clips and the one sound to lay under them. Nil unless
    /// there is exactly one sound and at least one clip, and nothing else.
    public func syncPair(_ chosen: [Piece]) -> (videos: [Piece], sound: Int)? {
        var sounds = [Int]()
        var videos = [Piece]()
        for p in chosen {
            if case .sound(let j) = p, self.sounds.indices.contains(j) { sounds.append(j) } else if isClip(p) { videos.append(p) }
        }
        guard sounds.count == 1, !videos.isEmpty, sounds.count + videos.count == chosen.count else { return nil }
        return (videos, sounds[0])
    }

    /// Sound `sound` lined up with the clip `video` where the two were recorded together: `offsetS` is where in the
    /// sound's clip the piece's clip begins, `rate` the sound's clock against it. **The sound is never cut** (the
    /// owner, 2026-12-23: one sound stays whole for every clip matched to it): it keeps its in and out, and is moved
    /// so that what the piece shows is heard under it, at the piece's speed (and at the drift's, where that matters:
    /// `driftPlayed`), before the timeline's start where that is where it falls (shown there, not exported). It says
    /// what it was lined up with (`Sound.synced`), the piece is wired to it (`wire`, Wire.swift: they move together
    /// from then on), and the piece's own sound is muted, kept under it.
    ///
    /// A sound already lined up with another piece that is still there is the one the others are matched to, and
    /// stays where it is: the clip is moved to it instead, to where the sound holds its first moment. A video on a
    /// lane moves along its lane (or the nearest free one); a storyline clip goes onto a lane there, the first over
    /// the storyline that is free (the owner, 2026-12-23: "The second clip simply goes into another lane"), the
    /// storyline closing up behind it. Only a clip whose first moment the sound's cut doesn't hold has nowhere to
    /// go: for it a second sound is laid, whole too, lined up with the piece.
    ///
    /// Nil where the recording has nothing of what the piece shows (`soundSeconds` its clip's length), or `video`
    /// isn't a clip. The index of the sound the piece now goes with. The web's `syncSound`.
    @discardableResult
    public mutating func syncSound(_ video: Piece, sound index: Int, offsetS: Double, rate found: Double = 1,
                                   method: SoundMatch.Method, verdict: SoundMatch.Verdict,
                                   soundSeconds: Double = .infinity) -> Int? {
        guard sounds.indices.contains(index), isClip(video) else { return nil }
        let was = sounds[index]
        let (id, pin, pout, speed, start): (String, Double, Double, Double, Double)
        switch video {
        case .item(let i): (id, pin, pout, speed, start) = (items[i].id, items[i].inS, items[i].outS, items[i].speed, starts[i])
        case .overlay(let k):
            let o = overlays[k]
            (id, pin, pout, speed, start) = (o.id, o.inS, o.outS, o.speed, o.atS)
        case .sound: return nil
        }
        let drift = found - 1
        // The drift played out, or the sound right at the piece's middle.
        let played = abs(drift) * (pout - pin) > Project.driftPlayed
        let rate = played ? 1 + drift : 1
        let offset = played ? offsetS : offsetS + drift * (pin + pout) / 2
        // The piece's first and last moments, in the sound's clip.
        let (from, to) = (offset + rate * pin, offset + rate * pout)
        guard min(to, soundSeconds) - max(from, 0) >= frame * speed else { return nil }
        // Taken: another piece that is still there was lined up with it (the one it names, or any wired to it).
        let other = { (p: String, wire: String?) in p != id && (p == was.synced?.to || wire == was.id) }
        let taken = was.synced?.to != id
            && (items.contains { other($0.id, $0.wire) } || overlays.contains { other($0.id, $0.wire) })
        var at = index
        if taken, from >= was.inS - 1e-9, from < was.outS {
            // The sound is where the others were matched to it: this clip goes to where it holds its first moment, a
            // lane's video along its lane, a storyline clip onto a lane (the owner, 2026-12-23).
            let to = was.atS + (from - was.inS) / was.speed
            // Off its old wire first, so that it alone moves; then wired to this sound, wherever that puts it.
            unwire(video)
            let k: Int
            switch video {
            case .overlay(let o):
                guard putOverlay(o, at: to, lane: overlays[o].lane) else { return nil }
                k = o
            case .item(let i):
                guard let o = itemToLane(i, at: to, lane: 0, anywhere: true) else { return nil }
                k = o
            case .sound: return nil
            }
            if !overlays[k].soundApart { overlays[k].muted = true }
            overlays[k].wire = was.id
            return index
        } else {
            // The sound moved, whole: its in at the timeline time the piece's lining up gives it.
            var s = was
            s.speed = Project.speeds.clamp(speed * rate)
            s.atS = start + (was.inS - from) / (rate * speed)
            Project.keepFades(&s.fadeIn, &s.fadeOut, within: s.duration)
            s.synced = Sound.Synced(to: id, offsetS: offsetS, rate: found == 1 ? nil : found, method: method, verdict: verdict)
            if taken {
                s.id = Project.newID()
                s.owner = nil
                sounds.append(s)
                at = sounds.count - 1
            } else {
                sounds[index] = s
                // The lane videos already on a sound that moves (lined up again with the clip it was first matched
                // to) move with it, as they were against it.
                let mine: Int? = if case .overlay(let k) = video { k } else { nil }
                for k in overlays.indices where overlays[k].wire == s.id && k != mine { overlays[k].atS += s.atS - was.atS }
            }
        }
        // The piece's own sound stays under it, muted, and the piece is wired to the sound.
        switch video {
        case .item(let i):
            if !items[i].soundApart { items[i].muted = true }
            items[i].wire = sounds[at].id
        case .overlay(let k):
            if !overlays[k].soundApart { overlays[k].muted = true }
            overlays[k].wire = sounds[at].id
        case .sound: break
        }
        return at
    }
}
