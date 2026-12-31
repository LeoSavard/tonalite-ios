// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The virtual horizon over the picture, in photo and in video (Still's Horizon has its numbers; the owner, 2026-12-31: a "visual
// aid to the other shooting modes […] Photo and video alike", like the Nikon D5's): a compass around the picture's middle, on
// whose marks the horizon's two ends show how the camera is rolled, and in it the level ground ahead, which comes up as the
// camera points down and sinks as it points up. Green where it is level. Looking straight down or up, a plane in a square
// that lies flat when the phone does, as over a print. Drawn from the phone's motion at each refresh; nothing is read while it
// is not shown. On or off in both cameras together, and kept.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import CoreMotion
import Still
import SwiftUI

/// Where the back camera looks, by the phone's motion, while somebody asks.
public final class LevelMotion: @unchecked Sendable {
    public static let shared = LevelMotion()
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var newest: Rotation?
    private var asking = 0

    private init() {
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
    }

    public var rotation: Rotation? { lock.withLock { newest } }

    public func start() {
        guard lock.withLock({ asking += 1; return asking == 1 }), manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 60
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] m, _ in
            guard let self, let m else { return }
            let q = m.attitude.quaternion
            var track = MotionTrack(capacity: 1)
            track.add(time: m.timestamp, quaternion: (q.w, q.x, q.y, q.z), gravity: (m.gravity.x, m.gravity.y, m.gravity.z),
                      rate: (m.rotationRate.x, m.rotationRate.y, m.rotationRate.z))
            lock.withLock { self.newest = track.samples.last?.rotation }
        }
    }

    public func stop() {
        guard lock.withLock({ asking = max(0, asking - 1); return asking == 0 }) else { return }
        manager.stopDeviceMotionUpdates()
        lock.withLock { newest = nil }
    }
}

public struct HorizonView: View {
    /// Whether it is shown, for both cameras.
    public static let key = "camera.horizon"
    let front: Bool

    public init(front: Bool) { self.front = front }

    private static let radius: CGFloat = 78
    private static let level = Color(red: 0.3, green: 0.85, blue: 0.4)

    public var body: some View {
        TimelineView(.animation) { _ in
            let now = HorizonView.now(front: front)
            VStack(spacing: 6) {
                Canvas { context, size in
                    guard let now else { return }
                    let middle = CGPoint(x: size.width / 2, y: size.height / 2)
                    if now.lean != nil { flat(context, middle, now) } else { dial(context, middle, now) }
                }
                .frame(width: 2 * Self.radius + 28, height: 2 * Self.radius + 28)
                if let now {
                    Text(HorizonView.words(now)).font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(now.rollIsLevel && now.pitchIsLevel || now.isFlat ? Self.level : Color.fg)
                        .shadow(color: .black.opacity(0.8), radius: 2)
                }
            }
        }
        .onAppear { LevelMotion.shared.start() }
        .onDisappear { LevelMotion.shared.stop() }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Virtual horizon")
        .identified("camera.horizon.shown")
    }

    @MainActor private static func now(front: Bool) -> Horizon? {
        #if targetEnvironment(simulator)
        // No motion there: `-horizon.roll <degrees> -horizon.pitch <degrees>`, under 0 written `m9`: iOS takes `-9` for another key.
        func told(_ key: String) -> Double { Double((UserDefaults.standard.string(forKey: key) ?? "").replacingOccurrences(of: "m", with: "-")) ?? 0 }
        let (roll, pitch) = (told("horizon.roll"), told("horizon.pitch"))
        return Horizon(roll: roll, pitch: pitch, lean: abs(pitch) > Horizon.steep ? (sin(roll * .pi / 180), cos(pitch * .pi / 180)) : nil)
        #else
        let held: Horizon.Held = switch CameraEdges.held {
        case .landscapeRight: .topAtLeft
        case .landscapeLeft: .topAtRight
        case .portraitUpsideDown: .upsideDown
        default: .upright
        }
        return LevelMotion.shared.rotation.map { Horizon($0, held: held, front: front) }
        #endif
    }

    /// "Roll 2° · Pitch −5°", what is level left out.
    static func words(_ h: Horizon) -> String {
        if let lean = h.lean {
            if h.isFlat { return "Flat" }
            return String(format: "Off flat by %.0f°", max(1, asin(min((lean.right * lean.right + lean.up * lean.up).squareRoot(), 1)) * 180 / .pi))
        }
        func degrees(_ v: Double) -> String { String(format: "%.0f°", abs(v)) }
        var parts: [String] = []
        if !h.rollIsLevel { parts.append("Roll " + degrees(max(h.offLevel, 1))) }
        if !h.pitchIsLevel { parts.append((h.pitch > 0 ? "Up " : "Down ") + degrees(max(abs(h.pitch), 1))) }
        return parts.isEmpty ? "Level" : parts.joined(separator: " · ")
    }

    // MARK: Drawn

    /// A line that shows over light and dark: black under the colour.
    private func line(_ context: GraphicsContext, _ path: Path, _ colour: Color, _ width: CGFloat) {
        context.stroke(path, with: .color(.black.opacity(0.4)), style: StrokeStyle(lineWidth: width + 2, lineCap: .round))
        context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }

    private func dial(_ context: GraphicsContext, _ middle: CGPoint, _ h: Horizon) {
        let r = Self.radius
        // The compass: a mark each ten degrees, longer each thirty, longest where level is.
        for k in stride(from: 0, to: 360, by: 10) {
            let a = Double(k) * .pi / 180, long: CGFloat = k % 90 == 0 ? 12 : k % 30 == 0 ? 8 : 4
            var p = Path()
            p.move(to: CGPoint(x: middle.x + cos(a) * r, y: middle.y + sin(a) * r))
            p.addLine(to: CGPoint(x: middle.x + cos(a) * (r + long), y: middle.y + sin(a) * (r + long)))
            line(context, p, Color.fg.opacity(k % 30 == 0 ? 0.95 : 0.6), k % 90 == 0 ? 2 : 1)
        }
        // The ground ahead, turned as the world is, in the compass.
        var inside = context
        inside.clip(to: Path(ellipseIn: CGRect(x: middle.x - r + 2, y: middle.y - r + 2, width: 2 * r - 4, height: 2 * r - 4)))
        inside.translateBy(x: middle.x, y: middle.y)
        inside.rotate(by: .degrees(h.roll))
        let y = CGFloat(h.drop) * r, far = 3 * r, both = h.rollIsLevel && h.pitchIsLevel
        inside.fill(Path(CGRect(x: -far, y: y, width: 2 * far, height: 4 * far)), with: .color(Color.pick.opacity(0.28)))
        for row in Horizon.rows {
            var p = Path()
            p.move(to: CGPoint(x: -far, y: y + CGFloat(row) * r))
            p.addLine(to: CGPoint(x: far, y: y + CGFloat(row) * r))
            inside.stroke(p, with: .color(Color.pick.opacity(0.35 + 0.4 * min(row, 1))), lineWidth: 1)
        }
        for k in -7...7 {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: CGFloat(k) * r * 0.9, y: y + 1.6 * r))
            inside.stroke(p, with: .color(Color.pick.opacity(0.5)), lineWidth: 1)
        }
        // The horizon, and its two ends on the compass.
        let colour = both || h.rollIsLevel ? Self.level : Color.fg
        var across = Path()
        across.move(to: CGPoint(x: -far, y: y))
        across.addLine(to: CGPoint(x: far, y: y))
        line(inside, across, colour, 2)
        var ends = context
        ends.translateBy(x: middle.x, y: middle.y)
        ends.rotate(by: .degrees(h.roll))
        for side in [-1.0, 1.0] {
            var p = Path()
            p.move(to: CGPoint(x: side * (r - 1), y: 0))
            p.addLine(to: CGPoint(x: side * (r + 12), y: -5))
            p.addLine(to: CGPoint(x: side * (r + 12), y: 5))
            p.closeSubpath()
            ends.fill(p, with: .color(colour))
            ends.stroke(p, with: .color(.black.opacity(0.4)), lineWidth: 1)
        }
        // The camera itself: still, its wings on the horizon when it points level.
        for side in [-1.0, 1.0] {
            var p = Path()
            p.move(to: CGPoint(x: middle.x + side * 9, y: middle.y))
            p.addLine(to: CGPoint(x: middle.x + side * 30, y: middle.y))
            line(context, p, h.pitchIsLevel ? Self.level : Color.warning, 3)
        }
        context.fill(Path(ellipseIn: CGRect(x: middle.x - 2.5, y: middle.y - 2.5, width: 5, height: 5)), with: .color(h.pitchIsLevel ? Self.level : Color.warning))
    }

    /// Straight down or up: a square, and the level plane in it, leaning out as the phone does.
    private func flat(_ context: GraphicsContext, _ middle: CGPoint, _ h: Horizon) {
        guard let lean = h.lean else { return }
        // On the screen, right and down, the way the plane comes nearer: that the world's up leans to, seen from over it.
        let side = (lean.right * lean.right + lean.up * lean.up).squareRoot(), turned = h.pitch < 0 ? 1.0 : -1.0
        func square(_ l: PrintLevel.Lean) -> Path {
            var p = Path()
            p.addLines(l.rectangle(across: 1, down: 1, tall: 1).map {
                CGPoint(x: middle.x + ($0.x - 0.5) * 1.25 * Self.radius, y: middle.y + ($0.y - 0.5) * 1.25 * Self.radius)
            })
            p.closeSubpath()
            return p
        }
        let now = PrintLevel.Lean(x: -lean.right * turned, y: lean.up * turned, z: max(1 - side * side, 0).squareRoot())
        if !h.isFlat {
            // Seen through at its bluest: what is under the phone is what is being framed (the owner, 2026-12-31: "a bit more
            // see-through whilst looking up or down").
            context.fill(square(now), with: .color(Color.pick.opacity(0.1 + 0.3 * now.shows)))
            context.stroke(square(now), with: .color(Color.pick), lineWidth: 1.5)
        }
        line(context, square(.init(x: 0, y: 0, z: 1)), h.isFlat ? Self.level : Color.fg, 2)
    }
}
#endif
#endif
