// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A project's storyline as AVFoundation plays and exports it: the clips cut by their in and out points, one after
// another, each frame through the grading pass (VideoGrade.swift) with its clip's recipe and fitted into the
// project's frame at the project's rate, as the web's export conforms each clip (tonality-nle crates/nle/src/project.rs,
// `segment_args`: the rate by timestamps, the frame fitted, HLG out). The sound follows its picture; a clip without
// sound is silence.

#if canImport(Metal) && canImport(AVFoundation)
import AVFoundation
import Cut

public struct StorylineComposition {
    public let composition: AVMutableComposition
    public let videoComposition: AVMutableVideoComposition

    public enum Failure: Error, CustomStringConvertible {
        case noClip(String)
        case noPicture(String)
        case empty

        public var description: String {
            switch self {
            case .noClip(let k): "the clip \(k) is not on this phone"
            case .noPicture(let k): "the clip \(k) has no picture"
            case .empty: "the storyline is empty"
            }
        }
    }

    /// The storyline of `project`, its clips found by key in `clips`; `scale` shrinks the frame (for the screen).
    public static func make(_ project: Project, clips: [String: URL], scale: Double = 1) async throws -> StorylineComposition {
        guard !project.items.isEmpty else { throw Failure.empty }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.empty }
        var instructions: [GradeInstruction] = []
        var cursor = CMTime.zero
        var sounded = false
        let timescale: CMTimeScale = 600
        for item in project.items {
            guard let url = clips[item.key] else { throw Failure.noClip(item.key) }
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noPicture(item.key) }
            let range = CMTimeRange(start: CMTime(seconds: item.inS, preferredTimescale: timescale),
                                    end: CMTime(seconds: item.outS, preferredTimescale: timescale))
            try video.insertTimeRange(range, of: source, at: cursor)
            if let sound = try await asset.loadTracks(withMediaType: .audio).first {
                try audio.insertTimeRange(range, of: sound, at: cursor)
                sounded = true
            } else {
                audio.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: range.duration))
            }
            let turn = try await source.load(.preferredTransform)
            instructions.append(GradeInstruction(timeRange: CMTimeRange(start: cursor, duration: range.duration),
                                                 track: video.trackID, recipe: item.grade, transform: turn))
            cursor = cursor + range.duration
        }
        // No clip with sound: no sound track, rather than one of silence alone (which an export refuses).
        if !sounded { composition.removeTrack(audio) }
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = GradeCompositor.self
        vc.instructions = instructions
        vc.frameDuration = CMTime(value: CMTimeValue(project.fpsDen), timescale: CMTimeScale(project.fpsNum))
        let w = max(16, Int((Double(project.width) * scale / 2).rounded()) * 2)
        let h = max(16, Int((Double(project.height) * scale / 2).rounded()) * 2)
        vc.renderSize = CGSize(width: w, height: h)
        // HLG, which the export's file is tagged with. A source in another colour reaches the compositor already
        // converted by AVFoundation: an SDR clip's mid-grey comes out darker (about its level to the power 1.2), its
        // white where it was. How SDR sits in an HLG storyline is the owner's call (docs/VIDEO-EDITOR.md); the phone's
        // own clips are HLG and pass unconverted.
        vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_2020
        vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_2100_HLG
        vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_2020
        return StorylineComposition(composition: composition, videoComposition: vc)
    }

    /// The storyline into a movie at `url`: HEVC, 10-bit HLG, as the web's export (the sound AAC).
    public func export(to url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            throw Failure.empty
        }
        session.videoComposition = videoComposition
        try? FileManager.default.removeItem(at: url)
        nonisolated(unsafe) let watched = session  // only its states are read
        let watch = Task {
            for await state in watched.states(updateInterval: 0.5) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watch.cancel() }
        try await session.export(to: url, as: .mov)
        progress(1)
    }
}
#endif
