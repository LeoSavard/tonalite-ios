// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//
// Where the people are, frame by frame, beside a take: `people.csv`. The take keeps the whole frame; a framing that
// follows someone (what Center Stage does inside the system, where its path cannot be read: docs/SENSORS.md) is then
// made when editing, from this file: on or off, tighter or wider, slower or quicker, after the fact.
// The camera's own detector says where faces and bodies are (AVCaptureMetadataOutput); nothing is done with them here.

#if canImport(Metal)
#if os(iOS)
import AVFoundation
import Foundation

final class PeopleLog: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    static let fileName = "people.csv"
    static let columns = ["t", "kind", "id", "x", "y", "w", "h", "roll", "yaw"]
    static let header = [
        "Tonalité, people: the faces and bodies the camera's own detector finds, as often as it says, while the take records.",
        "t: seconds on the host clock, the frames' clock (frames.csv's t).",
        "kind: face, body (head and shoulders up), fullBody, cat, dog; id: the detector's number for one of them, kept",
        "  from frame to frame while it follows it (faces and bodies are numbered apart).",
        "x, y, w, h: its box in the sensor's frame as recorded (not turned, not mirrored), 0 to 1, from the top left.",
        "roll, yaw: a face's, in degrees, where the detector gives them.",
        "A time with nothing found has one row with an empty kind, so that 'nobody' is told from 'not looked'.",
    ]
    /// What is asked for, of what the camera offers.
    static let wanted: [AVMetadataObject.ObjectType: String] = [
        .face: "face", .humanBody: "body", .humanFullBody: "fullBody", .catBody: "cat", .dogBody: "dog",
    ]

    let output = AVCaptureMetadataOutput()
    private let queue = DispatchQueue(label: "people", qos: .utility)
    private let lock = NSLock()
    private var file: CSVFile?
    private var rows = 0, times = 0, withSomeone = 0

    /// After the output is in the session: asks for what there is, and says what that is.
    func ask() -> [String] {
        let kinds = output.availableMetadataObjectTypes.filter { PeopleLog.wanted[$0] != nil }
        output.metadataObjectTypes = kinds
        output.setMetadataObjectsDelegate(self, queue: queue)
        return kinds.compactMap { PeopleLog.wanted[$0] }.sorted()
    }

    func begin(in folder: URL) {
        let f = CSVFile(url: folder.appendingPathComponent(PeopleLog.fileName), header: PeopleLog.header, columns: PeopleLog.columns)
        lock.withLock { (file, rows, times, withSomeone) = (f, 0, 0, 0) }
    }

    func end() -> [String: Any] {
        let (f, out) = lock.withLock { () -> (CSVFile?, [String: Any]) in
            defer { file = nil }
            return (file, ["rows": rows, "times": times, "timesWithSomeone": withSomeone])
        }
        f?.close()
        return f == nil ? [:] : out
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let f = lock.withLock({ file }) else { return }
        var lines: [String] = []
        var t = CACurrentMediaTime()
        for o in objects {
            guard let kind = PeopleLog.wanted[o.type] else { continue }
            if o.time.isNumeric { t = CMTimeGetSeconds(o.time) }
            let b = o.bounds
            var id = "", roll = "", yaw = ""
            if let face = o as? AVMetadataFaceObject {
                id = "\(face.faceID)"
                if face.hasRollAngle { roll = String(format: "%.1f", face.rollAngle) }
                if face.hasYawAngle { yaw = String(format: "%.1f", face.yawAngle) }
            } else if let body = o as? AVMetadataBodyObject {
                id = "\(body.bodyID)"
            }
            lines.append(String(format: "%.6f,%@,%@,%.5f,%.5f,%.5f,%.5f,%@,%@", t, kind, id, b.minX, b.minY, b.width, b.height, roll, yaw))
        }
        if lines.isEmpty { lines = [String(format: "%.6f,,,,,,,,", t)] }
        lock.withLock {
            times += 1
            rows += lines.count
            if !objects.isEmpty { withSomeone += 1 }
        }
        lines.forEach(f.write)
    }
}
#endif
#endif
