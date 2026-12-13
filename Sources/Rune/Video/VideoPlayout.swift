import Foundation

/// The audio cursor belongs to the render stream. The decoder keeps the
/// unheard tail until the device clock confirms it can no longer be needed.
internal enum VideoPlayout {
    static let ahead = 1.0
    static let retainTail = 0.30
    static let slop = 0.04
    static let nudge = 0.004
    static let smooth = 0.1
    static let settleSeconds = 1.0
    static let positionSlack = 0.5
    static let rampSeconds = 0.008

    static func sanitizeGain(_ gain: Float) -> Float {
        gain.isFinite ? min(1, max(0, gain)) : 0
    }

    static func rampFrames(_ rate: Double) -> Int {
        guard rate.isFinite, rate > 0 else { return 1 }
        let frames = (rate * rampSeconds).rounded()
        return frames >= Double(Int.max) ? .max : max(1, Int(frames))
    }

    private static func cosine(_ step: Int, _ length: Int) -> Float {
        guard step < length, length > 0 else { return 1 }
        return 0.5 * (1 - cosf(Float(Double.pi) * (Float(step) / Float(length))))
    }

    struct GainRamp {
        private(set) var current: Float = 0
        private var start: Float = 0
        private var target: Float = 0
        private var position = 0
        private var length = 0
        var isActive: Bool { position < length }

        mutating func resetToZero() { self = GainRamp() }

        mutating func setTarget(_ value: Float, frames: Int) {
            let value = sanitizeGain(value)
            guard abs(value - target) > Float.ulpOfOne else { return }
            target = value
            position = 0
            if abs(value - current) <= Float.ulpOfOne {
                current = value
                length = 0
            } else {
                length = max(1, frames)
            }
            start = current
        }

        mutating func nextFrame() -> Float {
            if position < length { position += 1 }
            current = position >= length ? target : start + (target - start) * cosine(position, length)
            return current
        }
    }

    /// Owned by one render stream. Allocate the frame scratch space once
    /// and share the same fade weight across every channel in a frame.
    final class Render {
        let channels: Int
        let rate: Double
        private let rampLength: Int
        private var ramp = GainRamp()
        private var last, prior: [Float]
        private var fadeIndex = 0
        private var fadeLength = 0
        private var silent = true

        init(channels: Int, rate: Double) {
            self.channels = max(0, channels)
            self.rate = rate
            rampLength = rampFrames(rate)
            last = [Float](repeating: 0, count: self.channels)
            prior = [Float](repeating: 0, count: self.channels)
        }

        func resetForStart() {
            ramp.resetToZero()
            for c in 0..<channels { last[c] = 0; prior[c] = 0 }
            fadeIndex = 0
            fadeLength = 0
            silent = true
        }

        #if canImport(CRuneMedia)
        /// Leave a short cosine tail on the old endpoint before stopping it.
        /// A failed or stalled device must never delay teardown indefinitely.
        func fadeOut(to device: any AudioSinkDevice) {
            guard !silent, channels > 0, rampLength <= 8_192 else { return }
            var tail = [Float](repeating: 0, count: rampLength * channels)
            tail.withUnsafeMutableBufferPointer { writeSilence(to: $0) }
            let deadline = defaultAudioMonotonicNow() + 0.075
            var offset = 0
            while offset < rampLength && defaultAudioMonotonicNow() < deadline {
                let result = tail.withUnsafeBytes { bytes in
                    let rest = UnsafeRawBufferPointer(rebasing: bytes[(offset * channels * 4)...])
                    return device.write(rest.bindMemory(to: UInt8.self))
                }
                guard case .success(let n) = result, n >= 0 else { return }
                if n == 0 { Thread.sleep(forTimeInterval: 0.001) }
                offset += n
            }
            while defaultAudioMonotonicNow() < deadline, case .success(let frames) = device.latencyFrames(), frames > 0 {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        #endif

        private func holdLastFrame() {
            for c in 0..<channels { prior[c] = last[c] }
            fadeIndex = 0
            fadeLength = rampLength
        }

        fileprivate func discontinuity() {
            if silent { ramp.resetToZero() } else { holdLastFrame() }
        }

        fileprivate func writeSilence(to dst: UnsafeMutableBufferPointer<Float>) {
            guard channels > 0, dst.count >= channels else { return }
            if !silent {
                holdLastFrame()
                silent = true
                ramp.resetToZero()
            }
            let frames = dst.count / channels
            let decayFrames = min(frames, fadeLength - fadeIndex)
            for f in 0..<decayFrames {
                fadeIndex += 1
                let decay = 1 - cosine(fadeIndex, fadeLength)
                for c in 0..<channels {
                    let value = prior[c] * decay
                    dst[f * channels + c] = value
                    last[c] = value
                }
            }
            if decayFrames < frames {
                dst[(decayFrames * channels)...].update(repeating: 0)
                for c in 0..<channels { last[c] = 0 }
            }
        }

        fileprivate func writeAudio(_ samples: [Float], offset: Int, to dst: UnsafeMutableBufferPointer<Float>,
                                    gain: Float) {
            guard channels > 0, dst.count >= channels else { return }
            if silent {
                silent = false
                if fadeIndex < fadeLength { holdLastFrame() }
            }
            ramp.setTarget(gain, frames: rampLength)
            if !ramp.isActive, fadeIndex >= fadeLength {
                let level = ramp.current
                for i in dst.indices { dst[i] = samples[offset + i] * level }
            } else {
                for frame in 0..<(dst.count / channels) {
                    let level = ramp.nextFrame()
                    let base = frame * channels
                    if fadeIndex < fadeLength {
                        fadeIndex += 1
                        let w = cosine(fadeIndex, fadeLength)
                        for c in 0..<channels {
                            dst[base + c] = prior[c] * (1 - w) + (samples[offset + base + c] * level) * w
                        }
                    } else {
                        for c in 0..<channels { dst[base + c] = samples[offset + base + c] * level }
                    }
                }
            }
            let base = dst.count - channels
            for c in 0..<channels { last[c] = dst[base + c] }
        }
    }

    /// Serialized by the owner's audio lock. Only the decoder appends or
    /// compacts the backing storage. The render callback consumes by index.
    final class Feed {
        private struct Chunk {
            let pts: Double
            let samples: [Float]
        }

        private var storage: [Chunk?] = []
        private var head = 0
        private(set) var samples = 0
        private(set) var gain: Float = 1
        private(set) var flushGeneration: UInt64 = 0
        var stream: UInt64 = 0
        var cursor: Double?
        var firstPTS: Double? { head < storage.count ? storage[head]?.pts : nil }
        var chunkCount: Int { storage.count - head }

        @discardableResult
        func pushPCM(pts: Double, samples pcm: [Float], channels: Int, rate: Double, skipBefore: Double) -> Double? {
            guard channels > 0, rate.isFinite, rate > 0, pts.isFinite, pcm.count >= channels else { return nil }
            let end = pts + Double(pcm.count / channels) / rate
            guard end.isFinite, end > skipBefore else { return nil }
            if head == storage.count || (head >= 32 && head >= storage.count / 2) {
                storage.removeFirst(head)
                head = 0
            }
            samples += pcm.count
            storage.append(Chunk(pts: pts, samples: pcm))
            return end
        }

        func flush() {
            storage.removeAll(keepingCapacity: true)
            head = 0
            samples = 0
            cursor = nil
            flushGeneration &+= 1
        }

        func discard(before position: Double, channels: Int, rate: Double) {
            guard channels > 0, rate.isFinite, rate > 0, position.isFinite else { return }
            while head < storage.count, let chunk = storage[head] {
                let end = chunk.pts + Double(chunk.samples.count / channels) / rate
                if end > position { break }
                samples -= chunk.samples.count
                storage[head] = nil
                head += 1
            }
        }

        func setGain(_ value: Float) { gain = sanitizeGain(value) }

        func aheadSamples(channels: Int, rate: Double) -> Int {
            guard channels > 0, rate.isFinite, rate > 0 else { return 0 }
            guard let cursor, cursor.isFinite else { return samples }
            var total = 0
            for index in head..<storage.count {
                guard let chunk = storage[index] else { continue }
                let frames = chunk.samples.count / channels
                let end = chunk.pts + Double(frames) / rate
                if end <= cursor || frames == 0 { continue }
                let used = max(0, ((cursor - chunk.pts) * rate).rounded())
                if used < Double(frames) { total += (frames - Int(used)) * channels }
            }
            return total
        }

        func isFull(channels: Int, rate: Double) -> Bool {
            let perSecond = rate * Double(channels)
            return perSecond > 0 && Double(aheadSamples(channels: channels, rate: rate)) >= ahead * perSecond
        }

        /// Fill for the desired presentation time. Small offsets keep the
        /// existing sample cursor and return drift to the clock controller.
        /// Reanchors crossfade from the last frame actually submitted.
        @discardableResult
        func fill(_ output: UnsafeMutableBufferPointer<Float>, render: Render,
                  want: Double, heard: Double) -> Double? {
            let ch = render.channels, rate = render.rate
            guard ch > 0, rate.isFinite, rate > 0, want.isFinite else {
                output.update(repeating: 0)
                return nil
            }
            let drift: Double?
            var position: Double
            if let cursor, abs(cursor - want) < slop {
                position = cursor
                drift = cursor - want
            } else {
                position = want
                drift = nil
                render.discontinuity()
            }
            let start = position, frames = output.count / ch
            var written = 0, index = head
            while written < frames {
                while index < storage.count, let chunk = storage[index] {
                    let end = chunk.pts + Double(chunk.samples.count / ch) / rate
                    if end > position + 0.5 / rate { break }
                    index += 1
                }
                let remaining = frames - written
                guard index < storage.count, let chunk = storage[index] else {
                    render.writeSilence(to: .init(rebasing: output[(written * ch)..<(frames * ch)]))
                    position += Double(remaining) / rate
                    break
                }
                let delta = ((position - chunk.pts) * rate).rounded()
                guard delta.isFinite else {
                    render.writeSilence(to: .init(rebasing: output[(written * ch)..<(frames * ch)]))
                    break
                }
                let count: Int
                if delta < 0 {
                    count = -delta >= Double(remaining) ? remaining : Int(-delta)
                    render.writeSilence(to: .init(rebasing: output[(written * ch)..<((written + count) * ch)]))
                } else {
                    let available = chunk.samples.count / ch
                    guard delta < Double(available) else { index += 1; continue }
                    let offset = Int(delta)
                    count = min(remaining, available - offset)
                    let dst = UnsafeMutableBufferPointer(rebasing: output[(written * ch)..<((written + count) * ch)])
                    render.writeAudio(chunk.samples, offset: offset * ch, to: dst, gain: gain)
                }
                written += count
                position += Double(count) / rate
            }
            if frames * ch < output.count { output[(frames * ch)...].update(repeating: 0) }
            cursor = position
            discard(before: min(heard, start) - retainTail, channels: ch, rate: rate)
            return drift
        }
    }

    struct Drift {
        private(set) var average: Double = 0
        private(set) var bias: Double = 0

        mutating func reset() { average = 0 }

        mutating func observe(_ offset: Double?, sinceStart: Double?) -> Double? {
            guard let offset, offset.isFinite else { reset(); return nil }
            average += (offset - average) * smooth
            guard abs(average) > nudge else { return nil }
            let correction = average
            if let sinceStart, sinceStart < settleSeconds {
                bias = min(positionSlack, max(-positionSlack, bias - correction))
            }
            reset()
            return correction
        }
    }

    /// WASAPI's position timestamp is already in 100 ns units. The
    /// process performance counter may have an unrelated frequency.
    static func heardWait(latency: Double, padding: UInt32, rate: Double, bias: Double, written: UInt64,
                          reading: (position: UInt64, frequency: UInt64, qpc100ns: UInt64)?,
                          qpc: (now: Int64, frequency: Int64)?) -> Double {
        guard rate.isFinite && rate > 0 else { return 0 }
        let buffered = max(0, latency + Double(padding) / rate + bias)
        guard let reading, let qpc, reading.frequency > 0, qpc.frequency > 0 else { return buffered }
        let played = Double(reading.position) / Double(reading.frequency)
        // Convert before subtracting to retain individual 100 ns ticks at
        // high uptimes. A counter outside WASAPI's timestamp range is stale.
        let scaled = qpc.now.magnitude.multipliedFullWidth(by: 10_000_000)
        let frequency = UInt64(qpc.frequency)
        guard scaled.high < frequency else { return buffered }
        let ticks = frequency.dividingFullWidth(scaled).quotient
        let delta: Double
        if qpc.now < 0 {
            delta = -Double(ticks) - Double(reading.qpc100ns)
        } else if ticks >= reading.qpc100ns {
            delta = Double(ticks - reading.qpc100ns)
        } else {
            delta = -Double(reading.qpc100ns - ticks)
        }
        let age = delta / 10_000_000
        let wait = Double(written) / rate - played - age
        return wait >= 0 && wait <= buffered + positionSlack ? wait : buffered
    }
}
