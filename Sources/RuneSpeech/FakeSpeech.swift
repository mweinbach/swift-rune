import Foundation

/// A manually stepped backend. Attach one instance to one queue via Speech.fake(_:).
public final class FakeSpeech: SpeechBackend, @unchecked Sendable {
    private struct Active {
        let id: UtteranceID
        let text: String
        let offsets: SpeechOffsets
        var started = false
        var cursor = 0
    }

    private let lock = NSLock()
    private var ready = true
    private var voiceList: [SpeechVoice] = []
    private var recorded: [FakeUtterance] = []
    private var stops = 0
    private var active: Active?
    private var sink: SpeechSink?

    public init() {}
    public static func new() -> FakeSpeech { FakeSpeech() }

    public func setAvailable(_ available: Bool) { lock.withLock { ready = available } }

    public func setVoices(_ voices: [SpeechVoice]) {
        let callback = lock.withLock {
            voiceList = voices
            return sink
        }
        callback?.emit(.voicesChanged)
    }

    public var spoken: [FakeUtterance] { lock.withLock { recorded } }
    public var stopCount: Int { lock.withLock { stops } }

    @discardableResult public func emitStarted() -> Bool {
        send { active in
            active.started = true
            return .started(id: active.id)
        }
    }

    @discardableResult public func emitWord(_ byteRange: Range<Int>) -> Bool {
        send { .word(id: $0.id, byteRange: byteRange) }
    }

    @discardableResult public func emitWordUTF16(_ start: Int, _ length: Int) -> Bool {
        send { .word(id: $0.id, byteRange: $0.offsets.range(start, length)) }
    }

    @discardableResult public func emitSentence(_ byteRange: Range<Int>) -> Bool {
        send { .sentence(id: $0.id, byteRange: byteRange) }
    }

    /// Step by a word or a single punctuation/emoji scalar and publish the first start.
    @discardableResult public func stepWord() -> Range<Int>? {
        let next: (SpeechSink, UtteranceID, Bool, Range<Int>)? = lock.withLock {
            guard let sink, var current = active,
                  let range = SpeechOffsets.nextWord(in: current.text, after: current.cursor) else {
                return nil
            }
            let start = !current.started
            current.cursor = range.upperBound
            current.started = true
            active = current
            return (sink, current.id, start, range)
        }
        guard let (sink, id, start, range) = next else { return nil }
        if start { sink.emit(.started(id: id)) }
        sink.emit(.word(id: id, byteRange: range))
        return range
    }

    @discardableResult public func finishActive() -> Bool {
        send(terminal: true) { .finished(id: $0.id) }
    }

    @discardableResult public func failActive(_ error: SpeechError) -> Bool {
        send(terminal: true) { .failed(id: $0.id, error: error) }
    }

    private func send(terminal: Bool = false, _ make: (inout Active) -> SpeechEvent) -> Bool {
        let next: (SpeechSink, SpeechEvent)? = lock.withLock {
            guard let sink, var current = active else { return nil }
            let event = make(&current)
            active = terminal ? nil : current
            return (sink, event)
        }
        guard let (sink, event) = next else { return false }
        sink.emit(event)
        return true
    }

    func attach(_ sink: SpeechSink) -> FakeSpeech {
        lock.withLock { self.sink = sink }
        return self
    }

    var available: Bool { lock.withLock { ready } }
    var voices: [SpeechVoice] { lock.withLock { voiceList } }

    func refreshVoices() {
        let callback = lock.withLock { sink }
        callback?.emit(.voicesChanged)
    }

    func start(_ request: SpeechRequest) throws(SpeechError) {
        let started = lock.withLock {
            guard ready else { return false }
            recorded.append(request)
            active = Active(id: request.id, text: request.text, offsets: SpeechOffsets(request.text))
            return true
        }
        if !started { throw .unavailable("fake speech unavailable") }
    }

    func pause() { _ = send { .paused(id: $0.id) } }
    func resume() { _ = send { .resumed(id: $0.id) } }
    func stop() {
        lock.withLock {
            active = nil
            stops += 1
        }
    }
}
