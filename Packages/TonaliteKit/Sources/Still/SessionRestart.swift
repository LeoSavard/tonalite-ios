// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Bringing a camera back after it stopped (docs/PHOTO-MODE.md, "The cameras back after the depth"): start it, wait
// for it to run and for a frame, and if none comes, stop it, pause, and start it again. What happened, in words, for
// the shot's notes and the camera's log. Plain Swift, tested on Linux: the camera itself is given as what it does
// (`Hooks`), Capture's StillCamera gives an AVCaptureSession's.
//
// Why (the owner's phone, 2026-12-23): with Depth lit the cameras' session stops for the LiDAR camera alone and was
// started again with nothing to check it came back; once it did not, the picture stood still and the next shutter
// waited for a frame that never came.

public enum SessionRestart {
    /// What the camera does, and the clock it is timed by.
    public struct Hooks {
        public var start: () -> Void
        public var stop: () -> Void
        public var isRunning: () -> Bool
        /// The frames the camera has handed over so far (any count that only goes up).
        public var frames: () -> Int
        /// Seconds, on any clock that goes forward.
        public var clock: () -> Double
        public var sleep: (Double) -> Void

        public init(start: @escaping () -> Void, stop: @escaping () -> Void, isRunning: @escaping () -> Bool,
                    frames: @escaping () -> Int, clock: @escaping () -> Double, sleep: @escaping (Double) -> Void) {
            (self.start, self.stop, self.isRunning, self.frames, self.clock, self.sleep) = (start, stop, isRunning, frames, clock, sleep)
        }
    }

    public struct Outcome: Equatable, Sendable {
        /// A frame came: the camera is back.
        public var back: Bool
        /// The starts it took (1: the first did it).
        public var tries: Int
        /// From the first start to the frame, or to giving up.
        public var seconds: Double
        /// One line, for the shot's notes and the log.
        public var note: String
    }

    /// Starts the camera and waits up to `wait` seconds for it to run and hand over a frame; if none comes, stops it,
    /// pauses `pause` seconds and starts it again, `tries` starts in all. Blocks: call it off the main thread.
    public static func run(_ h: Hooks, wait: Double = 1.5, pause: Double = 0.3, tries: Int = 2, poll: Double = 0.02) -> Outcome {
        let began = h.clock()
        var said: [String] = []
        for k in 1...max(tries, 1) {
            if k > 1 {
                h.stop()
                h.sleep(pause)
            }
            let before = h.frames()
            let started = h.clock()
            h.start()
            while true {
                if h.isRunning(), h.frames() > before {
                    let ms = Int(((h.clock() - began) * 1000).rounded())
                    let note = said.isEmpty ? "the cameras back in \(ms) ms"
                        : said.joined(separator: "; ") + "; then back in \(ms) ms, at start \(k)"
                    return Outcome(back: true, tries: k, seconds: h.clock() - began, note: note)
                }
                if h.clock() - started >= wait { break }
                h.sleep(poll)
            }
            said.append("start \(k): " + (h.isRunning() ? "running, but no frame" : "not running")
                        + " in \(format(wait)) s")
        }
        let seconds = h.clock() - began
        return Outcome(back: false, tries: max(tries, 1), seconds: seconds,
                       note: "the cameras did not come back: " + said.joined(separator: "; "))
    }

    /// Whether a camera that was running has stopped handing frames over: none for `stale` seconds.
    public static func stalled(newest: Double?, now: Double, stale: Double) -> Bool {
        guard let newest else { return true }
        return now - newest > stale
    }

    private static func format(_ s: Double) -> String {
        let tenths = Int((s * 10).rounded())
        return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
    }
}
