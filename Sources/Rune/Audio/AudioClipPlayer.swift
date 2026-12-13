import Foundation

/// Clocked, gapless playback of an immutable audio clip. Positions and bounds use source frames
/// even if device negotiation changes the output's sample rate or channel count.
public final class AudioClipPlayer: Sendable {
    private final class Playback: @unchecked Sendable {
        private let lock = NSLock()
        private var cursor: AudioPlaybackCursor
        private weak var sink: AudioOutputShared?

        init(clip: AudioClip, rate: UInt32) { cursor = .init(clip: clip, outputRate: rate) }

        func attach(_ output: AudioOutput) {
            let shared = output.engine?.shared
            let rate = output.sampleRate
            lock.withLock {
                sink = shared
                cursor.reset(to: 0, outputRate: rate, awaitingFlush: false)
            }
        }

        func withCursor<T>(_ action: (inout AudioPlaybackCursor) throws -> T) rethrows -> T {
            try lock.withLock { try action(&cursor) }
        }

        func render(clip: AudioClip, buffer: UnsafeMutableBufferPointer<Float>, info: AudioRenderInfo) -> Int {
            let (result, sink) = lock.withLock {
                (cursor.render(clip, into: buffer, info: info), self.sink)
            }
            // Finish outside the cursor lock. Finishing may synchronously wake client code.
            if result.eof { sink?.finish() }
            return result.frames
        }
    }

    public let clip: AudioClip
    public let output: AudioOutput
    private let playback: Playback

    internal init(_ clip: AudioClip, spec: AudioOutputSpec?, open: (AudioOutputSpec) throws -> AudioOutput) throws {
        self.clip = clip
        let config = spec ?? AudioOutputSpec(format: .f32, sampleRate: clip.sampleRate, channels: clip.channels)
        let playback = Playback(clip: clip, rate: config.sampleRate)
        self.playback = playback
        output = try open(config.onRender { buffer, info in
            playback.render(clip: clip, buffer: buffer, info: info)
        })
        playback.attach(output)
    }

    public static func open(_ clip: AudioClip, spec: AudioOutputSpec? = nil) throws -> AudioClipPlayer {
        try .init(clip, spec: spec, open: AudioOutput.open)
    }

    public static func openSilent(_ clip: AudioClip, spec: AudioOutputSpec? = nil,
                                  clock: @escaping AudioClock = defaultAudioMonotonicNow) throws -> AudioClipPlayer {
        try .init(clip, spec: spec) { try AudioOutput.openSilent($0, clock: clock) }
    }

    private func resetToStart() {
        let rate = output.sampleRate
        playback.withCursor { $0.reset(to: $0.playableRange.lowerBound, outputRate: rate, awaitingFlush: true) }
        output.flush()
    }

    public func play() {
        if output.state == .ended { resetToStart() }
        output.play()
    }

    public func pause() { output.pause() }

    public func stop() {
        output.pause()
        resetToStart()
    }

    public func seekFrame(_ frame: UInt64) {
        let draining = output.state == .draining
        let rate = output.sampleRate
        playback.withCursor { cursor in
            let range = cursor.playableRange
            let target = min(range.upperBound - 1, max(frame, range.lowerBound))
            cursor.reset(to: target, outputRate: rate, awaitingFlush: true)
        }
        output.flush()
        if draining { output.play() }
    }

    /// Seek to the whole source frame at the requested nanosecond timestamp.
    public func seek(_ position: Duration) {
        seekFrame(AudioMachine.durationToFrames(position, sampleRate: clip.sampleRate))
    }

    public func seek(_ seconds: Double) {
        seekFrame(AudioMachine.secondsToFrames(seconds, sampleRate: clip.sampleRate))
    }

    public func setLooping(_ looping: Bool) {
        let draining = output.state == .draining
        let pos = output.currentPosition()
        if looping && draining {
            let rate = output.sampleRate
            playback.withCursor { cursor in
                let (frame, loops) = cursor.position(at: pos.heardFrames)
                let next = frame >= cursor.playableRange.upperBound ? cursor.loopRange.lowerBound : frame
                cursor.reset(to: next, outputRate: rate, awaitingFlush: true, looping: true, loops: loops)
            }
            output.flush()
            output.play()
        } else {
            playback.withCursor { $0.setLooping(looping, at: pos) }
        }
    }

    public var isLooping: Bool { playback.withCursor { $0.isLooping } }
    public var bounds: AudioLoopBounds { playback.withCursor { $0.bounds } }
    public var loopRange: Range<UInt64>? { bounds.loopRange }
    public var playableRange: Range<UInt64>? { bounds.playableRange }
    public var effectiveLoopRange: Range<UInt64> { playback.withCursor { $0.loopRange } }
    public var effectivePlayableRange: Range<UInt64> { playback.withCursor { $0.playableRange } }

    private func editBounds(_ action: (inout AudioLoopBounds) -> Void) throws {
        let pos = output.currentPosition()
        try playback.withCursor { cursor in
            var bounds = cursor.bounds
            action(&bounds)
            try cursor.setBounds(bounds, at: pos)
        }
    }

    public func setLoopRange(_ range: Range<UInt64>?) throws { try editBounds { $0.loopRange = range } }
    public func setPlayableRange(_ range: Range<UInt64>?) throws { try editBounds { $0.playableRange = range } }
    public func setBounds(_ bounds: AudioLoopBounds) throws { try editBounds { $0 = bounds } }
    public func setVolume(_ value: Float) { output.setVolume(value) }
    public var volume: Float { output.volume }
    public func setMuted(_ value: Bool) { output.setMuted(value) }
    public var muted: Bool { output.muted }
    public func setWaker(_ waker: Waker?) { output.setWaker(waker) }
    public func takeEvents() -> [AudioEvent] { output.takeEvents() }
    public var sampleRate: UInt32 { clip.sampleRate }
    public var channels: UInt16 { clip.channels }
    public var totalFrames: UInt64 { clip.totalFrames }
    public var playbackDuration: Duration { clip.playbackDuration }
    public var duration: Double { clip.duration }
    public var outputSampleRate: UInt32 { output.sampleRate }
    public var outputChannels: UInt16 { output.channels }
    public var backend: AudioBackend { output.backend }
    public var state: AudioOutputState { output.state }
    public var isPlaying: Bool { output.isPlaying }
    public var position: AudioPosition { output.currentPosition() }

    public var framePosition: UInt64 {
        let heard = output.heardFrames
        return playback.withCursor { $0.position(at: heard).frame }
    }

    public var loopCount: UInt64 {
        let heard = output.heardFrames
        return playback.withCursor { $0.position(at: heard).loops }
    }
}
