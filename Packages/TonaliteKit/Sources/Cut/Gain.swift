// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A piece's own level on the timeline (tonality-editor web/src/lib/modules/video/cut/gain.ts; the owner, 2026-12-21:
// "make the level per piece"; the server's S-27). Each storyline item, sound apart and lane clip may carry `gain_db`
// (dB) and `muted`, left out at 0 and false: the piece is heard at its clip's own level (`ClipEdit.volumeDB`, `muted`,
// the clip's page's, wherever the clip is used) with its own added, silent where either is muted (`heard`). The
// timeline's Level slider runs from the clip level's least to its most, with one step past the least that is Off: the
// piece muted. Several pieces chosen move together (`moved`). Plain Swift, tested on Linux.

import Foundation

/// A level and its mute: a piece's own (`gain_db`, `muted`), or its clip's (`ClipEdit`).
public struct SoundLevel: Equatable, Sendable {
    public var db: Double
    public var muted: Bool

    public init(db: Double = 0, muted: Bool = false) { (self.db, self.muted) = (db, muted) }

    /// The level's range, dB: `ClipEdit.volumeRange`, the server's `edit::VOLUME_DB`.
    public static let range = ClipEdit.volumeRange
    /// The slider's step, dB, and its least position: Off.
    public static let step = 0.5
    public static let off = range.lowerBound - 1

    /// What a piece keeps, as read: kept to `range` (0 where it isn't a number), muted only where `true` (the server's
    /// `Gain::of`).
    public static func read(_ db: Double?, _ muted: Bool?) -> SoundLevel {
        let v = db.flatMap { $0.isFinite ? $0 : nil } ?? 0
        return SoundLevel(db: range.clamp(v), muted: muted == true)
    }

    /// To the slider's step, without float noise.
    static func stepped(_ v: Double) -> Double { ((v / step).rounded() * step * 100).rounded() / 100 }

    /// Where the slider stands for it: Off where it is muted.
    public var slider: Double { muted ? Self.off : Self.range.clamp(db) }

    /// The level for where the slider stands; muted, its level is kept as it was (`was`), so leaving Off brings back
    /// what it had.
    public static func at(_ v: Double, was: SoundLevel? = nil) -> SoundLevel {
        if v < range.lowerBound { return SoundLevel(db: was?.db ?? range.lowerBound, muted: true) }
        return SoundLevel(db: stepped(range.clamp(v)), muted: false)
    }

    /// The slider's words: Off, 0 dB, or the level signed, to a half dB.
    public static func words(_ v: Double) -> String {
        if v < range.lowerBound { return "Off" }
        let r = stepped(v)
        if r == 0 { return "0 dB" }
        let n = abs(r).truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", abs(r)) : String(format: "%.1f", abs(r))
        return "\(r < 0 ? "−" : "+")\(n) dB"
    }

    /// The same as the upright slider's figure, in its narrow column: Off, or the number alone (its name says dB; the web's
    /// `levelFigure`).
    public static func figure(_ v: Double) -> String { words(v).replacingOccurrences(of: " dB", with: "") }

    /// The gain it is heard at: 0 where it is muted.
    public var gain: Float { muted ? 0 : Float(pow(10, db / 20)) }

    /// What a piece is heard at: its clip's level with its own added, muted where either is. The sum isn't kept to
    /// the range (the server's rule).
    public static func heard(_ clip: ClipEdit, _ piece: SoundLevel) -> SoundLevel {
        SoundLevel(db: (clip.volumeDB.isFinite ? clip.volumeDB : 0) + piece.db, muted: clip.muted || piece.muted)
    }

    /// The note beside the slider where the clip itself has a level of its own (its page's): "File −6 dB", "File
    /// off"; none at 0 dB.
    public static func fileNote(_ clip: ClipEdit?) -> String? {
        guard let clip else { return nil }
        if clip.muted { return "File off" }
        return clip.volumeDB == 0 ? nil : "File " + words(clip.volumeDB)
    }

    /// Several pieces' levels with the slider moved to `v`: the first (`lead`) to `v`, each other by as many dB as
    /// the first moved from where it was (`base`), kept in range. Off mutes all; leaving Off (the first was muted)
    /// brings all back; otherwise each keeps its own mute.
    public static func moved(_ base: [SoundLevel], lead: Int = 0, to v: Double) -> [SoundLevel] {
        guard base.indices.contains(lead) else { return base }
        let first = base[lead]
        let off = v < range.lowerBound
        let by = off ? 0 : at(v).db - first.db
        return base.enumerated().map { i, e in
            if i == lead { return at(v, was: e) }
            if off { return SoundLevel(db: e.db, muted: true) }
            return SoundLevel(db: stepped(range.clamp(e.db + by)), muted: first.muted ? false : e.muted)
        }
    }
}

extension ClipEdit {
    /// The gain a piece of this clip with its own `level` is heard at (`SoundLevel.heard`).
    public func volume(with level: SoundLevel) -> Float { SoundLevel.heard(self, level).gain }
}

extension Project.Item {
    /// Its own level (`gain_db`, `muted`).
    public var level: SoundLevel {
        get { SoundLevel(db: gainDB, muted: muted) }
        set { (gainDB, muted) = (newValue.db, newValue.muted) }
    }
}

extension Project.Sound {
    public var level: SoundLevel {
        get { SoundLevel(db: gainDB, muted: muted) }
        set { (gainDB, muted) = (newValue.db, newValue.muted) }
    }
}

extension Project.Overlay {
    public var level: SoundLevel {
        get { SoundLevel(db: gainDB, muted: muted) }
        set { (gainDB, muted) = (newValue.db, newValue.muted) }
    }
}
