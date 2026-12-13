import Foundation

/// Voice resolution and offset mapping are kept independent of the COM apartment.
struct SapiRequest {
    let text: String
    let offsets: SpeechOffsets
    let xml: Bool
    let voiceID: String
    let rate: Int32
    let volume: UInt16

    init(_ source: String, _ options: SpeechOptions, voices: [SpeechVoice]) {
        let pitch = options.pitchValue
        xml = abs(pitch - 1) > 0.001
        if xml {
            let markup = SpeechOffsets.sapiXML(source, pitch: Int((10 * log2(pitch)).rounded()))
            text = markup.text
            offsets = markup.offsets
        } else {
            text = source
            offsets = SpeechOffsets(source)
        }

        rate = Int32(max(-10, min(10, (10 * log(options.rateValue) / log(Float(3))).rounded())))
        volume = UInt16((options.volumeValue * 100).rounded())
        if let id = options.voiceID, voices.contains(where: { $0.id.utf8.elementsEqual(id.utf8) }) {
            voiceID = id
        } else if let tag = options.languageTag?.lowercased() {
            func primary(_ value: String) -> Substring { value.prefix { $0 != "-" && $0 != "_" } }
            let exact = voices.first { $0.language.lowercased() == tag }
            let match = exact ?? voices.first { primary($0.language.lowercased()) == primary(tag) }
            voiceID = match?.id ?? ""
        } else {
            voiceID = ""
        }
    }
}

#if os(Windows)
import CRuneWindowsSpeech

/// One dedicated STA owns the synthesizer, voice tokens and notification handle.
/// The public queue and the worker only share commands and immutable snapshots.
final class WindowsSpeech: SpeechBackend, @unchecked Sendable {
    private enum Status { case dormant, starting, ready, failed, stopped }
    private enum Command {
        case refresh, pause, resume, stop, shutdown
        case speak(SpeechRequest)
    }
    private struct Current {
        let id: UtteranceID
        let stream: UInt32
        let offsets: SpeechOffsets
    }

    private let sink: SpeechSink
    private let condition = NSCondition()
    private let signal = rune_sapi_signal_create()
    private var status = Status.dormant
    private var commands = [Command]()
    private var snapshot = [SpeechVoice]()
    private var owner: Thread?

    init(_ sink: SpeechSink) { self.sink = sink }
    deinit { if let signal { rune_sapi_signal_free(signal) } }

    var available: Bool {
        guard signal != nil else { return false }
        condition.lock()
        defer { condition.unlock() }
        if status == .dormant {
            status = .starting
            Thread.detachNewThread { [self] in run() }
        }
        while status == .starting { condition.wait() }
        return status == .ready
    }

    var voices: [SpeechVoice] {
        guard available else { return [] }
        return condition.withLock { snapshot }
    }

    func refreshVoices() { if available { send(.refresh) } }
    func pause() { send(.pause) }
    func resume() { send(.resume) }
    func stop() { send(.stop) }

    func start(_ request: SpeechRequest) throws(SpeechError) {
        guard available else { throw .unavailable("Windows SAPI 5 is unavailable") }
        guard send(.speak(request)) else { throw .unavailable("Windows SAPI 5 worker is unavailable") }
    }

    func shutdown() {
        guard send(.shutdown) else { return }
        condition.lock()
        defer { condition.unlock() }
        if Thread.current === owner { return }
        while status == .ready { condition.wait() }
    }

    @discardableResult
    private func send(_ command: Command) -> Bool {
        condition.withLock {
            guard status == .ready, let signal else { return false }
            commands.append(command)
            rune_sapi_signal_set(signal)
            return true
        }
    }

    private func update(_ status: Status, voices: [SpeechVoice] = []) {
        condition.withLock {
            snapshot = voices
            self.status = status
            owner = status == .ready ? Thread.current : nil
            condition.broadcast()
        }
    }

    private func enumerate(_ context: OpaquePointer) -> [SpeechVoice] {
        var list = [SpeechVoice]()
        withUnsafeMutablePointer(to: &list) { output in
            rune_sapi_voices(context, output) { raw, id, name, language, isDefault in
                guard let raw, let id, let name, let language else { return }
                let list = raw.assumingMemoryBound(to: [SpeechVoice].self)
                list.pointee.append(.init(id: String(decodingCString: id, as: UTF16.self),
                                          name: String(decodingCString: name, as: UTF16.self),
                                          language: String(decodingCString: language, as: UTF16.self),
                                          isDefault: isDefault != 0))
            }
        }
        return list
    }

    private func run() {
        guard let signal, let context = rune_sapi_create() else {
            update(.failed)
            return
        }
        defer {
            rune_sapi_destroy(context)
            update(.stopped)
        }
        var voices = enumerate(context)
        update(.ready, voices: voices)
        var active: Current?
        var paused = false
        while rune_sapi_wait(context, signal) != 0 {
            var event = RuneSapiEvent()
            while rune_sapi_event(context, &event) != 0 {
                guard let item = active, item.stream == event.stream else { continue }
                switch event.kind {
                case 1: sink.emit(.started(id: item.id))
                case 2:
                    active = nil
                    paused = false
                    sink.emit(.finished(id: item.id))
                case 5, 7:
                    let range = item.offsets.range(Int(event.start), Int(event.length))
                    sink.emit(event.kind == 5 ? .word(id: item.id, byteRange: range) :
                                                .sentence(id: item.id, byteRange: range))
                default: break
                }
            }
            let work = condition.withLock {
                let work = commands
                commands = []
                return work
            }
            for command in work {
                switch command {
                case .refresh:
                    voices = enumerate(context)
                    condition.withLock { snapshot = voices }
                    sink.emit(.voicesChanged)
                case .pause:
                    if let item = active, rune_sapi_pause(context) != 0 {
                        paused = true
                        sink.emit(.paused(id: item.id))
                    }
                case .resume:
                    if let item = active, rune_sapi_resume(context) != 0 {
                        paused = false
                        sink.emit(.resumed(id: item.id))
                    }
                case .stop, .shutdown:
                    active = nil
                    if paused { _ = rune_sapi_resume(context) }
                    paused = false
                    rune_sapi_stop(context)
                    if case .shutdown = command { return }
                case .speak(let request):
                    if paused { _ = rune_sapi_resume(context) }
                    paused = false
                    let input = SapiRequest(request.text, request.options, voices: voices)
                    var stream: UInt32 = 0
                    let status = input.text.withCString(encodedAs: UTF16.self) { text in
                        input.voiceID.withCString(encodedAs: UTF16.self) { id in
                            rune_sapi_start(context, text, input.xml ? 1 : 0, id, input.rate, input.volume, &stream)
                        }
                    }
                    if status < 0 {
                        active = nil
                        sink.emit(.failed(id: request.id, error: .backend("ISpVoice::Speak failed (\(status))")))
                    } else {
                        active = Current(id: request.id, stream: stream, offsets: input.offsets)
                    }
                }
            }
        }
        update(.failed)
        if let active {
            sink.emit(.failed(id: active.id, error: .unavailable("Windows SAPI 5 worker stopped")))
        }
    }
}
#endif
