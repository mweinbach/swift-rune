import CRuneVoice
import Foundation

/// A multitrack mix driven by the device clock. Control changes can use track handles directly.
/// Scheduling and seeking briefly lock the mix. A busy or failed source produces silence for the
/// current quantum, keeping the device timeline advancing.
public final class AudioMixerOutput: Sendable {
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var mixer: MultiTrackMixer
        private let timeline: OpaquePointer

        init(mixer: MultiTrackMixer) throws {
            guard let timeline = rune_mixer_timeline_new() else {
                throw AudioOutputError.openFailed("Unable to allocate mixer timeline")
            }
            self.mixer = mixer
            self.timeline = timeline
        }

        deinit { rune_mixer_timeline_dispose(timeline) }

        func render(_ dst: UnsafeMutableBufferPointer<Float>, _ info: AudioRenderInfo) -> Int {
            let frame = position(info.frameIndex)
            let frames = dst.count / Int(info.channels)
            guard lock.try() else { dst.update(repeating: 0); return frames }
            defer { lock.unlock() }
            if mixer.sampleRate == info.sampleRate, mixer.channels == info.channels,
               let mixed = try? mixer.mixBlock(startFrame: frame, into: dst) {
                return mixed
            }
            dst.update(repeating: 0)
            return frames
        }

        func seek(_ frame: UInt64) { rune_mixer_seek(timeline, frame) }
        func position(_ frame: UInt64) -> UInt64 {
            let base = rune_mixer_base(timeline)
            return base + min(UInt64.max - base, frame)
        }
        func schedule(_ event: MixerEvent) throws { try lock.withLock { try mixer.scheduleEvent(event) } }
    }

    private let state: State
    public let output: AudioOutput

    private init(mixer: MultiTrackMixer, spec: AudioOutputSpec, clock: AudioClock?) throws {
        guard spec.sampleRate == mixer.sampleRate, spec.channels == mixer.channels else {
            throw AudioOutputError.invalidSpec("Output format must match mixer sample rate and channel count")
        }
        let state = try State(mixer: mixer)
        self.state = state
        let configured = spec.onRender { samples, info in state.render(samples, info) }
        if let clock { output = try .openSilent(configured, clock: clock) }
        else { output = try .open(configured) }
    }

    public static func open(_ mixer: MultiTrackMixer, spec: AudioOutputSpec) throws -> AudioMixerOutput {
        try AudioMixerOutput(mixer: mixer, spec: spec, clock: nil)
    }

    public static func openSilent(_ mixer: MultiTrackMixer, spec: AudioOutputSpec,
                                  clock: @escaping AudioClock = defaultAudioMonotonicNow) throws -> AudioMixerOutput {
        try AudioMixerOutput(mixer: mixer, spec: spec, clock: clock)
    }

    public func play() { output.play() }
    public func pause() { output.pause() }
    public func seekFrame(_ frame: UInt64) {
        state.seek(frame)
        output.flush()
    }
    public var positionFrame: UInt64 { state.position(output.heardFrames) }
    public func scheduleEvent(_ event: MixerEvent) throws { try state.schedule(event) }
}
