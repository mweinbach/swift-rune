import CRuneVoice
import Foundation

/// Injectable voice endpoint for headless hosts and tests. Capture and render can run
/// concurrently, including while route and interruption notifications are in flight.
public final class FakeVoice: @unchecked Sendable {
    private let lock = NSLock()
    private let micProducer = NSLock()
    private let speakerConsumer = NSLock()
    private var streams: VoiceStreams?
    private var signal: VoiceSignal?
    private var delay = 0.01
    private var running = false
    private var mute = false
    private var echo = true
    private var starts = 0
    private var stops = 0
    private var rebuilds = 0
    private var disposals = 0
    private var startErrors: [String] = []
    private var rebuildErrors: [String] = []

    public init() {}

    @discardableResult
    public func withSettleDelay(_ delay: Duration) -> Self {
        withSettleDelay(MediaDuration.requestedSeconds(delay))
    }

    @discardableResult
    public func withSettleDelay(_ seconds: Double) -> Self {
        lock.withLock { delay = seconds }
        return self
    }

    internal var settleDelay: Double { lock.withLock { delay } }

    internal func connect(streams: VoiceStreams, signal: @escaping VoiceSignal) -> any VoiceDevice {
        lock.withLock {
            self.streams = streams
            self.signal = signal
            running = false
            mute = streams.muted
            echo = streams.echoCancellation
        }
        return self
    }

    public func failNextStart(_ reason: String) { lock.withLock { startErrors.append(reason) } }
    public func failNextRebuild(_ reason: String) { lock.withLock { rebuildErrors.append(reason) } }

    @discardableResult
    public func pushMic(_ samples: [Float]) -> Int {
        micProducer.withLock {
            guard let streams = lock.withLock({ streams }) else { return 0 }
            return samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return 0 }
                if !streams.muted { return rune_voice_capture(streams.raw, base, samples.count) }
                // Hardware mute still advances the capture timeline, including an overrun.
                var offset = 0, written = 0
                while offset < samples.count {
                    let count = min(256, samples.count - offset)
                    written += rune_voice_capture(streams.raw, base.advanced(by: offset), count)
                    offset += count
                }
                return written
            }
        }
    }

    @discardableResult
    public func drainSpeaker(_ destination: inout [Float]) -> Int {
        speakerConsumer.withLock {
            guard let streams = lock.withLock({ streams }) else {
                for i in destination.indices { destination[i] = 0 }
                return 0
            }
            return destination.withUnsafeMutableBufferPointer { rune_voice_render(streams.raw, $0.baseAddress, $0.count) }
        }
    }

    private func send(_ event: VoiceMachine.Event) {
        let callback = lock.withLock { signal }
        callback?(event)
    }

    public func triggerDeviceChange() { send(.deviceChanged(now: defaultAudioMonotonicNow())) }
    public func beginInterruption() { send(.interruptionBegan) }
    public func endInterruption(shouldResume: Bool) { send(.interruptionEnded(shouldResume: shouldResume)) }
    public func triggerMediaServerReset() { send(.mediaServerReset) }
    public func enterBackground() { send(.enterBackground) }
    public func enterForeground() { send(.enterForeground) }
    public var isRunning: Bool { lock.withLock { running } }
    public var muted: Bool { lock.withLock { mute } }
    public var echoCancellation: Bool { lock.withLock { echo } }
    public var startCount: Int { lock.withLock { starts } }
    public var stopCount: Int { lock.withLock { stops } }
    public var rebuildCount: Int { lock.withLock { rebuilds } }
    public var disposeCount: Int { lock.withLock { disposals } }
}

extension FakeVoice: VoiceDevice {
    func start() -> String? {
        lock.withLock {
            starts += 1
            running = startErrors.isEmpty
            mute = streams?.muted ?? mute
            echo = streams?.echoCancellation ?? echo
            return running ? nil : startErrors.removeFirst()
        }
    }

    func stop() {
        lock.withLock {
            stops += 1
            running = false
        }
    }

    func rebuild() -> String? {
        lock.withLock {
            rebuilds += 1
            running = rebuildErrors.isEmpty
            mute = streams?.muted ?? mute
            echo = streams?.echoCancellation ?? echo
            return running ? nil : rebuildErrors.removeFirst()
        }
    }

    func applyMute(_ muted: Bool) { lock.withLock { mute = muted } }
    func applyEcho(_ enabled: Bool) { lock.withLock { echo = enabled } }

    func dispose() {
        lock.withLock {
            disposals += 1
            running = false
        }
    }
}
