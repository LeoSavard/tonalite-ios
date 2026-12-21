// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The stress test's fingers (Stress.swift; docs/TESTING.md, "The app's screens"). XCUITest's own gestures are one
// finger at a time, wait for the app to be idle before each, and return only when done: a second finger, a tap while
// another finger drags, five taps in a third of a second, or a turn of the phone in the middle of a drag can't be made
// with them. XCTest's own event records can: each finger a path of points in time, played together by the same daemon
// that plays a `tap()`. They are XCTest's private classes (XCPointerEventPath, XCSynthesizedEventRecord), found by
// name: where a later Xcode has moved them, `available` is false and the stress falls back to XCUITest's gestures.

import XCTest

@MainActor
enum Touches {
    /// One finger: down at the first point, through the others, up at the last; each with its time from the start.
    struct Finger {
        var points: [(at: CGPoint, time: TimeInterval)]

        /// Down and up in one place.
        static func tap(_ p: CGPoint, at time: TimeInterval = 0, held: TimeInterval = 0.05) -> Finger {
            Finger(points: [(p, time), (p, time + held)])
        }

        /// Down at `from`, held, then to `to` in `steps` moves over `seconds`, held again, up.
        static func drag(_ from: CGPoint, _ to: CGPoint, at time: TimeInterval = 0, hold: TimeInterval = 0, over seconds: TimeInterval = 0.3,
                         thenHold: TimeInterval = 0, steps: Int = 12) -> Finger {
            var points: [(CGPoint, TimeInterval)] = [(from, time)]
            if hold > 0 { points.append((from, time + hold)) }
            for n in 1...max(steps, 1) {
                let f = CGFloat(n) / CGFloat(max(steps, 1))
                points.append((CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f),
                               time + hold + seconds * Double(f)))
            }
            if thenHold > 0 { points.append((to, time + hold + seconds + thenHold)) }
            return Finger(points: points)
        }

        var end: TimeInterval { points.last?.time ?? 0 }
    }

    private static let pathClass: AnyClass? = NSClassFromString("XCPointerEventPath")
    private static let recordClass: AnyClass? = NSClassFromString("XCSynthesizedEventRecord")
    private static let initPath = NSSelectorFromString("initForTouchAtPoint:offset:")
    private static let moveTo = NSSelectorFromString("moveToPoint:atOffset:")
    private static let liftUp = NSSelectorFromString("liftUpAtOffset:")
    private static let initRecord = NSSelectorFromString("initWithName:interfaceOrientation:")
    private static let addPath = NSSelectorFromString("addPointerEventPath:")
    private static let synthesize = NSSelectorFromString("synthesizeWithError:")

    /// XCTest still has the classes and methods used here.
    static let available: Bool = {
        guard let pathClass, let recordClass else { return false }
        return [initPath, moveTo, liftUp].allSatisfy { class_getInstanceMethod(pathClass, $0) != nil }
            && [initRecord, addPath, synthesize].allSatisfy { class_getInstanceMethod(recordClass, $0) != nil }
    }()

    private typealias InitPath = @convention(c) (AnyObject, Selector, CGPoint, TimeInterval) -> Unmanaged<AnyObject>?
    private typealias MoveTo = @convention(c) (AnyObject, Selector, CGPoint, TimeInterval) -> Void
    private typealias LiftUp = @convention(c) (AnyObject, Selector, TimeInterval) -> Void
    private typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> Unmanaged<AnyObject>?
    private typealias AddPath = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias Synthesize = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Bool

    private static func allocated(_ c: AnyClass) -> AnyObject? {
        (c as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
    }

    /// A play under way on another thread.
    final class Playing: @unchecked Sendable {
        private let lock = NSLock()
        private var ended = false
        private var played = false
        let seconds: TimeInterval

        init(seconds: TimeInterval) { self.seconds = seconds }
        func end(_ ok: Bool) { lock.withLock { (ended, played) = (true, ok) } }
        var isOver: Bool { lock.withLock { ended } }
        var succeeded: Bool { lock.withLock { played } }
    }

    private struct Record: @unchecked Sendable { let object: AnyObject }

    /// The fingers begun together, on a screen held as `orientation` says (the points are the screen's, as an element's
    /// frame is), played from another thread so this one can do something meanwhile (turn the phone, send the app
    /// away). Nil where it couldn't be begun.
    /// `screen`: the app's window, its size either way round (unused upright).
    static func begin(_ fingers: [Finger], named name: String, orientation: UIInterfaceOrientation, screen: CGSize = .zero) -> Playing? {
        guard available, let pathClass, let recordClass, !fingers.isEmpty else { return nil }
        // The record is played on the upright screen whatever orientation it is given (Xcode 26: a tap at a button's
        // middle on a screen on its side missed it, and the stress test found Back to Tonalité dead), so the points
        // are turned to the upright screen's here and the record made upright.
        let fingers = fingers.map { Finger(points: $0.points.map { (upright($0.at, from: orientation, screen: screen), $0.time) }) }
        guard let blank = allocated(recordClass),
              let record = unsafeBitCast(class_getMethodImplementation(recordClass, initRecord), to: InitRecord.self)(
                blank, initRecord, name as NSString, UIInterfaceOrientation.portrait.rawValue)?.takeRetainedValue() else { return nil }
        let move = unsafeBitCast(class_getMethodImplementation(pathClass, moveTo), to: MoveTo.self)
        let lift = unsafeBitCast(class_getMethodImplementation(pathClass, liftUp), to: LiftUp.self)
        let add = unsafeBitCast(class_getMethodImplementation(recordClass, addPath), to: AddPath.self)
        var longest: TimeInterval = 0
        for finger in fingers {
            guard let first = finger.points.first, let blank = allocated(pathClass),
                  let path = unsafeBitCast(class_getMethodImplementation(pathClass, initPath), to: InitPath.self)(
                    blank, initPath, first.at, first.time)?.takeRetainedValue() else { return nil }
            var last = first.time
            for p in finger.points.dropFirst() {
                // Each later than the one before: a path can't go back in time.
                last = max(p.time, last + 0.001)
                move(path, moveTo, p.at, last)
            }
            lift(path, liftUp, last + 0.01)
            longest = max(longest, last)
            add(record, addPath, path)
        }
        let playing = Playing(seconds: longest)
        let boxed = Record(object: record)
        let play = unsafeBitCast(class_getMethodImplementation(recordClass, synthesize), to: Synthesize.self)
        let selector = synthesize
        DispatchQueue.global(qos: .userInitiated).async {
            playing.end(play(boxed.object, selector, nil))
        }
        return playing
    }

    /// A point on the screen as held (`orientation`), as the same place on the upright screen.
    /// (The test runner's own UIScreen is no help: it is a 320 × 480 screen of its own.)
    static func upright(_ p: CGPoint, from orientation: UIInterfaceOrientation, screen: CGSize) -> CGPoint {
        let w = min(screen.width, screen.height), h = max(screen.width, screen.height)
        switch orientation {
        case .landscapeLeft: return CGPoint(x: p.y, y: h - p.x)
        case .landscapeRight: return CGPoint(x: w - p.y, y: p.x)
        case .portraitUpsideDown: return CGPoint(x: w - p.x, y: h - p.y)
        default: return p
        }
    }

    /// Waits for the last finger to be up. False where the play failed or never ended.
    @discardableResult
    static func finish(_ playing: Playing) -> Bool {
        let end = Date().addingTimeInterval(playing.seconds + 20)
        while !playing.isOver, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        return playing.isOver && playing.succeeded
    }

    /// The fingers played together; returns when the last is up. False where they couldn't be played.
    @discardableResult
    static func play(_ fingers: [Finger], named name: String, orientation: UIInterfaceOrientation, screen: CGSize = .zero) -> Bool {
        guard let playing = begin(fingers, named: name, orientation: orientation, screen: screen) else { return false }
        return finish(playing)
    }
}
