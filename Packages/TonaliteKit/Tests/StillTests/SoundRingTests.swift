// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The sound from the microphone to the headphones (Still's SoundRing).

import Still
import Testing

private func read(_ r: SoundRing, _ n: Int) -> (l: [Float], r: [Float]) {
    var l = [Float](repeating: -9, count: n), rr = l
    l.withUnsafeMutableBufferPointer { a in rr.withUnsafeMutableBufferPointer { b in r.read(a.baseAddress!, b.baseAddress!, frames: n) } }
    return (l, rr)
}

@Test func soundComesOutInOrderOnceEnoughIsHeld() {
    let ring = SoundRing(capacity: 4096)
    #expect(read(ring, 256).l.allSatisfy { $0 == 0 }, "silence before any")
    var next: Float = 1, heard: [Float] = []
    for _ in 0..<40 {
        // A microphone in stereo, 256 frames at a time: the right is the left's negative.
        let block = (0..<256).flatMap { i -> [Float] in [next + Float(i), -(next + Float(i))] }
        next += 256
        ring.write(block, frames: 256, channels: 2)
        let out = read(ring, 256)
        #expect(zip(out.l, out.r).allSatisfy { $0 == -$1 })
        heard += out.l
    }
    let sound = Array(heard.drop { $0 == 0 })
    #expect(sound.first == 1 && sound == (0..<sound.count).map { Float($0 + 1) }, "nothing lost, nothing twice")
    #expect(ring.dry == 0 && ring.dropped == 0)
    #expect(heard.count - sound.count <= 1024, "a short wait: \(heard.count - sound.count) frames")
}

@Test func aMonoMicrophoneIsHeardInBothEarsAndADelayIsLetGo() {
    let ring = SoundRing(capacity: 8192)
    // Ten blocks come before the headphones ask: only the newest are kept waiting.
    for k in 0..<10 { ring.write([Float](repeating: Float(k + 1), count: 256), frames: 256, channels: 1) }
    let out = read(ring, 256)
    #expect(out.l == out.r && out.l[0] >= 8, "from the newest: \(out.l[0])")
    #expect(ring.dropped > 0)
    // Dry: silence, then the wait again.
    _ = read(ring, 256)
    #expect(read(ring, 256).l.allSatisfy { $0 == 0 } && ring.dry == 1)
}
