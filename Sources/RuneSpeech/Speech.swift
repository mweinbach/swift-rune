import Foundation

/// An application wake handle. A standalone client may also supply a closure.
public protocol SpeechWaker: Sendable {
    func wake()
}

public struct FakeUtterance: Sendable, Equatable {
    public let id: UtteranceID
    public let text: String
    public let options: SpeechOptions
}

typealias SpeechRequest = FakeUtterance

protocol SpeechBackend: AnyObject, Sendable {
    var available: Bool { get }
    var voices: [SpeechVoice] { get }
    func refreshVoices()
    func start(_ request: SpeechRequest) throws(SpeechError)
    func pause()
    func resume()
    func stop()
    func shutdown()
}

extension SpeechBackend {
    func shutdown() { stop() }
}

/// A backend may retain the callback target, including after a cancellation.
/// Weak ownership ensures dropping the last queue owner shuts down playback.
struct SpeechSink: Sendable {
    let emit: @Sendable (SpeechEvent) -> Void
    init(_ owner: Speech) {
        emit = { [weak owner] event in owner?.accept(event) }
    }
}

final class UnsupportedSpeech: SpeechBackend {
    let available = false
    let voices: [SpeechVoice] = []
    func refreshVoices() {}
    func start(_ request: SpeechRequest) throws(SpeechError) { throw .unsupported }
    func pause() {}
    func resume() {}
    func stop() {}
}

private func systemSpeech(_ sink: SpeechSink) -> any SpeechBackend {
    #if os(macOS) || os(iOS)
    return AppleSpeech(sink)
    #elseif os(Windows)
    return WindowsSpeech(sink)
    #elseif os(Linux)
    return LinuxSpeech(sink)
    #elseif os(WASI) && RUNE_BROWSER_TEXT
    return BrowserSpeech(sink)
    #else
    return UnsupportedSpeech()
    #endif
}

/// A shared speech queue. Commands are serialized, including synchronous callbacks
/// from a backend. No backend call or application callback runs under the state lock.
public final class Speech: @unchecked Sendable {
    public typealias Wake = @Sendable () -> Void
    static let maxEvents = 256

    private struct Active {
        let id: UtteranceID
        let text: String
        var started = false
        var word: Range<Int>?
        var sentence: Range<Int>?

        func validated(_ range: Range<Int>) -> Range<Int>? {
            guard range.lowerBound >= 0 else { return nil }
            let bytes = text.utf8
            let count = bytes.count
            let start = min(range.lowerBound, count)
            let end = min(range.upperBound, count)
            func boundary(_ offset: Int) -> Bool {
                offset == count || bytes[bytes.index(bytes.startIndex, offsetBy: offset)] & 0xc0 != 0x80
            }
            return boundary(start) && boundary(end) ? start..<end : nil
        }
    }

    private enum Command {
        case stop, pause, resume
        case start(SpeechRequest)
    }

    private struct Queue {
        var nextID: UInt64 = 1
        var state = SpeechState.idle
        var active: Active?
        var pending: [SpeechRequest?] = []
        var first = 0
        var events: [SpeechEvent] = []
        var commands: [Command] = []
        var draining = false
        var wake: Wake?

        mutating func push(_ event: SpeechEvent) {
            if events.count == Speech.maxEvents {
                if let i = events.firstIndex(where: \.isBoundary) {
                    events.remove(at: i)
                } else if event.isBoundary {
                    return
                } else {
                    events.removeFirst()
                }
            }
            events.append(event)
        }

        mutating func stopAll() {
            if let active {
                push(.cancelled(id: active.id))
                self.active = nil
                commands.append(.stop)
            }
            for index in first..<pending.count {
                if let queued = pending[index] { push(.cancelled(id: queued.id)) }
            }
            first = 0
            pending.removeAll()
            state = .idle
        }

        mutating func advance() {
            state = .idle
            active = nil
            while first < pending.count {
                let request = pending[first]
                pending[first] = nil
                first += 1
                guard let request else { continue }
                guard request.text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else {
                    push(.finished(id: request.id))
                    continue
                }
                active = Active(id: request.id, text: request.text)
                state = .speaking
                commands.append(.start(request))
                break
            }
            if first == pending.count || (first > 64 && first >= pending.count / 2) {
                pending.removeFirst(first)
                first = 0
            }
        }

        mutating func accept(_ event: SpeechEvent) -> Bool {
            switch event {
            case .voicesChanged:
                break
            case .started(let id):
                guard active?.id == id, active?.started == false else { return false }
                active?.started = true
                state = .speaking
            case .paused(let id):
                guard active?.id == id, state != .paused else { return false }
                state = .paused
            case .resumed(let id):
                guard active?.id == id, state == .paused else { return false }
                state = .speaking
            case .word(let id, let range), .sentence(let id, let range):
                guard active?.id == id, let valid = active?.validated(range) else { return false }
                if case .word = event {
                    active?.word = valid
                    push(.word(id: id, byteRange: valid))
                } else {
                    active?.sentence = valid
                    push(.sentence(id: id, byteRange: valid))
                }
                return true
            case .finished(let id), .cancelled(let id), .failed(let id, _):
                guard active?.id == id else { return false }
                push(event)
                advance()
                return true
            }
            push(event)
            return true
        }
    }

    private let lock = NSLock()
    private var queue = Queue()
    private var backend: any SpeechBackend = UnsupportedSpeech()

    init(wake: Wake? = nil, backend makeBackend: (SpeechSink) -> any SpeechBackend) {
        queue.wake = wake
        backend = makeBackend(SpeechSink(self))
    }

    deinit { backend.shutdown() }

    public convenience init() { self.init(backend: systemSpeech) }
    public static func new() -> Speech { Speech() }

    public static func withWaker(_ wake: @escaping Wake) -> Speech {
        Speech(wake: wake, backend: systemSpeech)
    }

    public static func withWaker(_ waker: some SpeechWaker) -> Speech {
        withWaker { waker.wake() }
    }

    public static func fake(_ fake: FakeSpeech) -> Speech {
        Speech { sink in fake.attach(sink) }
    }

    public func setWaker(_ callback: @escaping Wake) {
        let previous = lock.withLock {
            let previous = queue.wake
            queue.wake = callback
            return previous
        }
        withExtendedLifetime(previous) {}
    }

    public func setWaker(_ waker: some SpeechWaker) {
        setWaker { waker.wake() }
    }

    public var isAvailable: Bool { backend.available }
    public var voices: [SpeechVoice] { backend.voices }
    public func refreshVoices() { backend.refreshVoices() }

    /// Cancels the current and queued utterances before starting this one.
    @discardableResult
    public func speak(_ text: String, options: SpeechOptions = .init()) -> UtteranceID {
        submit(text, options: options, replacing: true)
    }

    /// Appends after all previously queued utterances.
    @discardableResult
    public func enqueue(_ text: String, options: SpeechOptions = .init()) -> UtteranceID {
        submit(text, options: options, replacing: false)
    }

    private func submit(_ text: String, options: SpeechOptions, replacing: Bool) -> UtteranceID {
        update { queue in
            let id = UtteranceID(queue.nextID)
            queue.nextID &+= 1
            if queue.nextID == 0 { queue.nextID = 1 }
            if replacing { queue.stopAll() }
            if text.utf8.count > MAX_UTTERANCE_BYTES {
                let message = "utterance length \(text.utf8.count) bytes exceeds maximum \(MAX_UTTERANCE_BYTES) bytes"
                queue.push(.failed(id: id, error: .invalidInput(message)))
                return (id, true)
            }
            queue.pending.append(SpeechRequest(id: id, text: text, options: options))
            guard queue.active == nil else { return (id, false) }
            queue.advance()
            return (id, true)
        }
    }

    public func pause() {
        update { queue in
            if queue.state == .speaking { queue.commands.append(.pause) }
            return ((), false)
        }
    }

    public func resume() {
        update { queue in
            if queue.state == .paused { queue.commands.append(.resume) }
            return ((), false)
        }
    }

    public func stop() {
        update { queue in
            let notify = queue.active != nil
            queue.stopAll()
            return ((), notify)
        }
    }

    @discardableResult
    public func cancel(_ id: UtteranceID) -> Bool {
        update { queue in
            if queue.active?.id == id {
                queue.commands.append(.stop)
                queue.push(.cancelled(id: id))
                queue.advance()
            } else if let i = queue.pending[queue.first...].firstIndex(where: { $0?.id == id }) {
                queue.pending.remove(at: i)
                queue.push(.cancelled(id: id))
            } else {
                return (false, false)
            }
            return (true, true)
        }
    }

    public var state: SpeechState { lock.withLock { queue.state } }
    public var isSpeaking: Bool { state == .speaking }
    public var isPaused: Bool { state == .paused }
    public var isActive: Bool { activeUtterance != nil }
    public var queuedCount: Int { lock.withLock { queue.pending.count - queue.first } }
    public var activeUtterance: UtteranceID? { lock.withLock { queue.active?.id } }
    public var activeWord: (id: UtteranceID, byteRange: Range<Int>)? {
        lock.withLock {
            guard let active = queue.active, let range = active.word else { return nil }
            return (active.id, range)
        }
    }
    public var activeSentence: (id: UtteranceID, byteRange: Range<Int>)? {
        lock.withLock {
            guard let active = queue.active, let range = active.sentence else { return nil }
            return (active.id, range)
        }
    }

    public func takeEvents() -> [SpeechEvent] {
        lock.withLock {
            let events = queue.events
            queue.events = []
            return events
        }
    }

    fileprivate func accept(_ event: SpeechEvent) {
        update { queue in ((), queue.accept(event)) }
    }

    /// Exactly one caller owns the drain. Reentrant replies append commands for that
    /// caller, so a chain of immediately failed utterances never grows the call stack.
    private func update<T>(_ edit: (inout Queue) -> (T, Bool)) -> T {
        let (result, drain, wake): (T, Bool, Wake?) = lock.withLock {
            let (result, notify) = edit(&queue)
            let drain = !queue.draining && !queue.commands.isEmpty
            if drain { queue.draining = true }
            return (result, drain, notify ? queue.wake : nil)
        }
        let deferred = drain ? drainCommands() : nil
        (wake ?? deferred)?()
        return result
    }

    private func drainCommands() -> Wake? {
        var deferred: Wake?
        while true {
            let command: Command? = lock.withLock {
                guard !queue.commands.isEmpty else {
                    queue.draining = false
                    return nil
                }
                return queue.commands.removeFirst()
            }
            guard let command else { return deferred }
            switch command {
            case .stop: backend.stop()
            case .pause: backend.pause()
            case .resume: backend.resume()
            case .start(let request):
                guard activeUtterance == request.id else { continue }
                do {
                    try backend.start(request)
                } catch {
                    lock.withLock {
                        if queue.accept(.failed(id: request.id, error: error)), deferred == nil {
                            deferred = queue.wake
                        }
                    }
                }
            }
        }
    }
}
