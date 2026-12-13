#if os(WASI) && RUNE_BROWSER_TEXT
import Foundation
import CRuneBrowserSpeech

private final class SpeechRegistry: @unchecked Sendable {
    private final class Weak {
        weak var backend: BrowserSpeech?
        init(_ backend: BrowserSpeech) { self.backend = backend }
    }
    static let shared = SpeechRegistry()
    private let lock = NSLock()
    private var next: UInt32 = 0
    private var entries: [UInt32: Weak] = [:]

    func insert(_ backend: BrowserSpeech) -> UInt32 {
        lock.withLock {
            repeat { next &+= 1 } while next == 0 || entries[next] != nil
            entries[next] = Weak(backend)
            return next
        }
    }

    func remove(_ key: UInt32) { _ = lock.withLock { entries.removeValue(forKey: key) } }
    func backend(_ key: UInt32) -> BrowserSpeech? { lock.withLock { entries[key]?.backend } }
}

final class BrowserSpeech: SpeechBackend, @unchecked Sendable {
    private struct Request: Encodable {
        let text: String
        let voice: String?
        let language: String?
        let rate: Float
        let pitch: Float
        let volume: Float
    }

    private struct Voice: Decodable {
        let id: String
        let name: String
        let language: String
        let isDefault: Bool
        let localService: Bool
    }

    private struct Active {
        let id: UtteranceID
        let text: String
        let offsets: SpeechOffsets
    }

    private enum Command: Int32 { case open, voices, speak, pause, resume, stop, dispose }
    private let lock = NSLock()
    private let sink: SpeechSink
    private var key: UInt32 = 0
    private(set) var available = false
    private var voiceList: [SpeechVoice] = []
    private var active: Active?

    init(_ sink: SpeechSink) {
        self.sink = sink
        key = SpeechRegistry.shared.insert(self)
        available = call(.open) != 0
        if available { updateVoices(replacing: true) }
    }

    @discardableResult private func call(_ command: Command, _ id: UInt64 = 0, payload: Data = Data()) -> Int32 {
        payload.withUnsafeBytes {
            rune_browser_speech(command.rawValue, key, UInt32(truncatingIfNeeded: id), UInt32(id >> 32),
                                $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
    }

    private func read(_ size: Int32) -> Data? {
        guard size > 0 && size <= 16 * 1024 * 1024 else { return nil }
        var data = Data(count: Int(size))
        let ok = data.withUnsafeMutableBytes {
            rune_browser_speech_read($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        return ok == 1 ? data : nil
    }

    private func updateVoices(replacing: Bool) {
        guard available, let data = read(call(.voices)),
              let list = try? JSONDecoder().decode([Voice].self, from: data),
              replacing || !list.isEmpty else { return }
        let snapshot = list.map {
            SpeechVoice(id: $0.id, name: $0.name, language: $0.language,
                        isDefault: $0.isDefault, localService: $0.localService)
        }
        lock.withLock { voiceList = snapshot }
    }

    var voices: [SpeechVoice] {
        updateVoices(replacing: false)
        return lock.withLock { voiceList }
    }

    func refreshVoices() {
        updateVoices(replacing: true)
        sink.emit(.voicesChanged)
    }

    func start(_ request: SpeechRequest) throws(SpeechError) {
        guard available else { throw .unavailable("Web Speech API is unavailable") }
        let options = request.options
        let input = Request(text: request.text, voice: options.voiceID, language: options.languageTag,
                            rate: options.rateValue, pitch: options.pitchValue, volume: options.volumeValue)
        guard let payload = try? JSONEncoder().encode(input) else { throw .backend("invalid speech request") }
        let pin = Active(id: request.id, text: request.text, offsets: SpeechOffsets(request.text))
        lock.withLock { active = pin }
        let result = call(.speak, request.id.rawValue, payload: payload)
        guard result != 1 else { return }
        lock.withLock { if active?.id == request.id { active = nil } }
        if result == 0 { throw .unavailable("SpeechSynthesisUtterance unavailable") }
        if result == -1 { throw .backend("failed to construct SpeechSynthesisUtterance") }
        throw .backend("speechSynthesis.speak threw")
    }

    func pause() { call(.pause) }
    func resume() { call(.resume) }
    func stop() {
        lock.withLock { active = nil }
        call(.stop)
    }

    func shutdown() {
        SpeechRegistry.shared.remove(key)
        lock.withLock { active = nil }
        call(.dispose)
    }

    fileprivate func receive(_ kind: Int32, _ rawID: UInt64, _ start: Int32, _ length: Int32) {
        if kind == 0 {
            refreshVoices()
            return
        }
        let pin = lock.withLock { () -> Active? in
            guard let pin = active, pin.id.rawValue == rawID else { return nil }
            if (6...8).contains(kind) { active = nil }
            return pin
        }
        guard let pin else { return }
        switch kind {
        case 1: sink.emit(.started(id: pin.id))
        case 2:
            let range = pin.offsets.wordRange(in: pin.text, Int(start), Int(length))
            sink.emit(.word(id: pin.id, byteRange: range))
        case 3 where length > 0:
            sink.emit(.sentence(id: pin.id, byteRange: pin.offsets.range(Int(start), Int(length))))
        case 4: sink.emit(.paused(id: pin.id))
        case 5: sink.emit(.resumed(id: pin.id))
        case 6: sink.emit(.finished(id: pin.id))
        case 7: sink.emit(.cancelled(id: pin.id))
        case 8:
            let reason = read(length).flatMap { String(data: $0, encoding: .utf8) } ?? "unknown"
            sink.emit(.failed(id: pin.id, error: .backend(reason)))
        default: return
        }
    }
}

@_cdecl("rune_web_speech_event")
public func runeWebSpeechEvent(_ key: UInt32, _ kind: Int32, _ low: UInt32, _ high: UInt32,
                               _ start: Int32, _ length: Int32) {
    let id = UInt64(low) | (UInt64(high) << 32)
    SpeechRegistry.shared.backend(key)?.receive(kind, id, start, length)
}
#endif
