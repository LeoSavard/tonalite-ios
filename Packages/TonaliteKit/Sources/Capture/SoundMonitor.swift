// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Hearing what the video camera records, in headphones, and choosing which microphone it records (the owner,
// 2026-12-24: a DJI Mic's receiver on the phone's USB-C, AirPods or a Sony WH-1000XM5 to listen). iOS gives an app one
// microphone at a time ("only one AVCaptureDevice of type AVCaptureDeviceTypeMicrophone is exposed to the system",
// AVCaptureDevice.h), routed by the audio session: a choice here is that session's preferred input.
//
// The capture session sets the audio session up for recording by itself, as before; listening adds Bluetooth
// headphones to its outputs once it runs. Nothing is played on the phone's own speaker, which the microphones would
// hear. Bluetooth is late by about a fifth of a second: for noise and dropouts, not for lips.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import AVFoundation
import Still

/// A microphone the phone can record now.
public struct Microphone: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// The phone's own.
    public let builtIn: Bool
}

public final class SoundMonitor: @unchecked Sendable {
    public static let listenKey = "camera.listen", microphoneKey = "camera.microphone"

    private let ring = SoundRing()
    private let say: (String) -> Void
    /// The engine and the converter are touched on this queue alone.
    private let queue = DispatchQueue(label: "sound.monitor", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var rate = 0.0
    private let lock = NSLock()
    private var wanted = false
    private var session: AVAudioSession { .sharedInstance() }

    public init(say: @escaping (String) -> Void) { self.say = say }

    // MARK: Headphones

    /// The headphones sound goes to now; nil where it would be the phone's speaker.
    public static var headphones: String? {
        let kinds: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .usbAudio, .lineOut]
        return AVAudioSession.sharedInstance().currentRoute.outputs.first { kinds.contains($0.portType) }?.portName
    }

    /// Listening on or off, the capture session running.
    public func listen(_ on: Bool) {
        lock.withLock { wanted = on }
        queue.async { [self] in
            if on { openBluetooth() }
            follow()
        }
    }

    /// The route changed (headphones came or went, another microphone): play on, or stop.
    public func routeChanged() { queue.async { [self] in follow() } }

    /// Bluetooth headphones among the outputs, the microphone left as it is.
    private func openBluetooth() {
        guard session.category == .playAndRecord, !session.categoryOptions.contains(.allowBluetoothA2DP) else { return }
        let input = session.preferredInput
        do {
            // Not their microphone (HFP), which would take the recording over at telephone quality.
            try session.setCategory(.playAndRecord, mode: session.mode, options: session.categoryOptions.subtracting(.allowBluetoothHFP).union(.allowBluetoothA2DP))
            try session.setActive(true)
            if let input { try session.setPreferredInput(input) }
        } catch {
            say("listening: Bluetooth headphones cannot be used (\(error.localizedDescription))")
        }
        say("listening: \(Self.route())")
    }

    private func follow() {
        let on = lock.withLock { wanted } && Self.headphones != nil && rate > 0
        if !on {
            guard engine != nil else { return }
            engine?.stop()
            engine = nil
            say("listening: stopped (\(ring.dry) times dry, \(ring.dropped) frames let go)")
            ring.clear()
            return
        }
        if let engine, engine.isRunning { return }
        engine?.stop()
        ring.clear()
        let e = AVAudioEngine()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        let ring = ring
        let source = AVAudioSourceNode(format: format) { _, _, frames, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count == 2, let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            ring.read(l, r, frames: Int(frames))
            return noErr
        }
        e.attach(source)
        e.connect(source, to: e.mainMixerNode, format: format)
        do {
            try e.start()
            engine = e
            say(String(format: "listening: on %@, %.0f Hz, %.0f ms of output delay", Self.headphones ?? "?", rate, session.outputLatency * 1000))
        } catch {
            say("listening: cannot play (\(error.localizedDescription))")
        }
    }

    /// The microphone's sound as it is captured, on the capture's sound queue.
    public func hear(_ sb: CMSampleBuffer) {
        guard lock.withLock({ wanted }) else { return }
        queue.async { [self] in
            guard let description = CMSampleBufferGetFormatDescription(sb) else { return }
            let from = AVAudioFormat(cmAudioFormatDescription: description)
            if from.sampleRate != rate {
                rate = from.sampleRate
                engine?.stop()
                engine = nil
                follow()
            }
            guard engine != nil else { return follow() }
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
            guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: frames) else { return }
            input.frameLength = frames
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList) == noErr,
                  let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: from.sampleRate, channels: from.channelCount, interleaved: true) else { return }
            if converter?.inputFormat != from { converter = AVAudioConverter(from: from, to: to) }
            guard let converter, let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: frames),
                  (try? converter.convert(to: output, from: input)) != nil, let data = output.floatChannelData?[0] else { return }
            ring.write(data, frames: Int(output.frameLength), channels: Int(from.channelCount))
        }
    }

    /// The camera closed: the app's sound as it was, for playing.
    public func close() {
        lock.withLock { wanted = false }
        queue.sync {
            engine?.stop()
            engine = nil
        }
        try? session.setPreferredInput(nil)
        try? session.setCategory(.playback, mode: .moviePlayback)
    }

    // MARK: The microphone

    public static var microphones: [Microphone] {
        (AVAudioSession.sharedInstance().availableInputs ?? []).map { .init(id: $0.uid, name: $0.portName, builtIn: $0.portType == .builtInMic) }
    }

    /// The one recorded now.
    public static var current: Microphone? {
        AVAudioSession.sharedInstance().currentRoute.inputs.first.map { .init(id: $0.uid, name: $0.portName, builtIn: $0.portType == .builtInMic) }
    }

    /// Records `id`; nil, the one iOS picks (the last connected). False where it is not there or iOS refuses.
    @discardableResult
    public func choose(_ id: String?) -> Bool {
        let port = id.flatMap { id in session.availableInputs?.first { $0.uid == id } }
        if id != nil, port == nil { return false }
        do {
            try session.setPreferredInput(port)
            say("microphone: \(port?.portName ?? "iOS's choice") asked for; \(Self.route())")
            return true
        } catch {
            say("microphone: \(port?.portName ?? "iOS's choice") refused (\(error.localizedDescription))")
            return false
        }
    }

    /// Records the phone's own microphones, the one chosen gone: until `choose` again.
    @discardableResult
    public func fallBack() -> Bool {
        guard let own = Self.microphones.first(where: \.builtIn) else { return false }
        return choose(own.id)
    }

    /// What the sound comes from and goes to, for the log.
    public static func route() -> String {
        let s = AVAudioSession.sharedInstance()
        func list(_ p: [AVAudioSessionPortDescription]) -> String {
            p.isEmpty ? "nothing" : p.map { "\($0.portName) (\($0.portType.rawValue), \($0.channels?.count ?? 0) channels)" }.joined(separator: ", ")
        }
        return String(format: "from %@ to %@, %.0f Hz, %d in", list(s.currentRoute.inputs), list(s.currentRoute.outputs), s.sampleRate, s.inputNumberOfChannels)
    }
}
#endif
#endif
