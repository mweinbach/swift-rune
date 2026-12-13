import Foundation

internal typealias VoiceSignal = @Sendable (VoiceMachine.Event) -> Void

/// All device operations run serially on the control worker. A non-nil result describes
/// an open or rebuild failure and is published to the client through the lifecycle.
internal protocol VoiceDevice: AnyObject, Sendable {
    func start() -> String?
    func stop()
    func rebuild() -> String?
    func applyMute(_ muted: Bool)
    func applyEcho(_ enabled: Bool)
    func dispose()
}

internal final class VoiceWorker: @unchecked Sendable {
    let streams: VoiceStreams
    private let condition = NSCondition()
    private var machine: VoiceMachine
    private var inbox: ArraySlice<VoiceMachine.Event> = []
    private var published = VoiceState.stopped
    private var events: [VoiceEvent] = []
    private var waker: Waker?
    private var stopping = false
    #if os(WASI)
    private var inline: (any VoiceDevice)?
    #else
    private weak var thread: Thread?
    private var finished = false
    #endif

    init(streams: VoiceStreams, settleDelay: Double, waker: Waker?) {
        self.streams = streams
        self.machine = VoiceMachine(settleDelay: settleDelay)
        self.waker = waker
    }

    func launch(_ device: any VoiceDevice) {
        #if os(WASI)
        inline = device
        #else
        let worker = Thread { [self] in
            while let event = next() {
                process(event, device: device)
                if case .shutdown = event { break }
            }
            condition.withLock {
                finished = true
                condition.broadcast()
            }
        }
        worker.name = "rune-voice"
        thread = worker
        worker.start()
        #endif
    }

    func send(_ event: VoiceMachine.Event) {
        condition.withLock {
            guard !stopping else { return }
            if case .shutdown = event { stopping = true }
            inbox.append(event)
            condition.signal()
        }
        pump()
    }

    func shutdown() {
        streams.close()
        send(.shutdown)
        #if !os(WASI)
        // A client may release its final session reference inside a wake callback.
        if Thread.current !== thread {
            condition.withLock {
                while !finished { condition.wait() }
            }
        }
        #endif
    }

    var state: VoiceState {
        pump()
        return condition.withLock { published }
    }

    func takeEvents() -> [VoiceEvent] {
        pump()
        return condition.withLock {
            defer { events.removeAll(keepingCapacity: true) }
            return events
        }
    }

    func setWaker(_ replacement: Waker?) {
        let old = condition.withLock {
            defer { waker = replacement }
            return waker
        }
        withExtendedLifetime(old) {}
    }

    private func pump() {
        #if os(WASI)
        // Single-threaded web callers drive the same machine, including timeout events.
        guard let device = inline else { return }
        inline = nil
        defer { if !stopping { inline = device } }
        while let event = next() {
            process(event, device: device)
            if case .shutdown = event { break }
        }
        #endif
    }

    private func next() -> VoiceMachine.Event? {
        condition.withLock {
            while true {
                if let event = inbox.popFirst() {
                    if inbox.isEmpty { inbox = [] }
                    return event
                }
                if stopping { return nil }
                if let deadline = machine.deadline {
                    let now = defaultAudioMonotonicNow()
                    if now >= deadline.due { return .settleDue(deadline.attempt, now: now) }
                    #if os(WASI)
                    return nil
                    #else
                    _ = condition.wait(until: Date(timeIntervalSinceNow: min(60, deadline.due - now)))
                    #endif
                } else {
                    #if os(WASI)
                    return nil
                    #else
                    condition.wait()
                    #endif
                }
            }
        }
    }

    private func process(_ event: VoiceMachine.Event, device: any VoiceDevice) {
        let before = machine.state
        let effects = machine.step(event)
        if machine.state == .starting || machine.state == .rebuilding {
            condition.withLock { published = machine.state }
        }
        var emitted: VoiceEvent?
        var completion: VoiceMachine.Event?
        for effect in effects {
            switch effect {
            case .startDevice:
                completion = device.start().map(VoiceMachine.Event.startFailed) ?? .startSucceeded
            case .rebuildDevice:
                completion = device.rebuild().map(VoiceMachine.Event.startFailed) ?? .startSucceeded
            case .stopDevice: device.stop()
            case .disposeDevice: device.dispose()
            case .applyEcho: device.applyEcho(streams.echoCancellation)
            case .applyMute: device.applyMute(streams.muted)
            case .emit(let event): emitted = event
            case .waitUntil: break
            }
        }
        let notify: Waker? = condition.withLock {
            published = machine.state
            if let emitted {
                if events.count >= 64 { events.removeFirst() }
                events.append(emitted)
            }
            guard !stopping else { return nil }
            if let completion { inbox.insert(completion, at: inbox.startIndex) }
            return before != published || emitted != nil ? waker : nil
        }
        notify?.wake()
    }
}
