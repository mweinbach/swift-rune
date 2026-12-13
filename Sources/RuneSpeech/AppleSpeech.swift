#if os(macOS) || os(iOS)
import Foundation
@preconcurrency import AVFoundation

/// Creation, commands, and release belong to the main thread. Delegate callbacks
/// use the utterance identity to reject delayed callbacks from a stopped synth.
final class AppleSpeech: NSObject, SpeechBackend, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private struct Entry {
        let utterance: ObjectIdentifier
        let id: UtteranceID
        let offsets: SpeechOffsets
    }

    private let sink: SpeechSink
    private let lock = NSLock()
    private var current: Entry?
    private var voiceList = [SpeechVoice]()
    private var closed = false
    @MainActor private var synth: AVSpeechSynthesizer?
    let available = NSClassFromString("AVSpeechSynthesizer") != nil

    init(_ sink: SpeechSink) {
        self.sink = sink
        super.init()
        guard available else { return }
        let notify = !Thread.isMainThread
        onMain { [self] in
            guard !isClosed else { return }
            _ = ensureSynth()
            updateVoices(notify: notify)
        }
    }

    private var isClosed: Bool { lock.withLock { closed } }

    private func onMain(_ action: @MainActor @escaping @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { action() }
        } else {
            DispatchQueue.main.async(execute: action)
        }
    }

    @MainActor private func ensureSynth() -> AVSpeechSynthesizer {
        if let synth { return synth }
        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        self.synth = synth
        return synth
    }

    var voices: [SpeechVoice] { lock.withLock { voiceList } }

    func refreshVoices() {
        guard available else { return }
        onMain { [self] in if !isClosed { updateVoices(notify: true) } }
    }

    @MainActor private func updateVoices(notify: Bool) {
        let defaultID = AVSpeechSynthesisVoice(language: nil)?.identifier
        let voices = AVSpeechSynthesisVoice.speechVoices().compactMap { voice -> SpeechVoice? in
            guard !voice.identifier.isEmpty || !voice.name.isEmpty else { return nil }
            let quality: SpeechVoiceQuality = switch voice.quality {
            case .enhanced: .enhanced
            case .premium: .premium
            default: .standard
            }
            return SpeechVoice(id: voice.identifier, name: voice.name, language: voice.language,
                               quality: quality, isDefault: voice.identifier == defaultID)
        }
        lock.withLock { voiceList = voices }
        if notify && !isClosed { sink.emit(.voicesChanged) }
    }

    static func rate(_ value: Float) -> Float {
        let low = AVSpeechUtteranceMinimumSpeechRate
        let mid = AVSpeechUtteranceDefaultSpeechRate
        let high = AVSpeechUtteranceMaximumSpeechRate
        if value <= 1 { return low + max(0, (value - 0.1) / 0.9) * (mid - low) }
        return mid + min(1, log2(value) / 2) * (high - mid)
    }

    func start(_ request: SpeechRequest) throws(SpeechError) {
        guard available else { throw .unavailable("AVSpeechSynthesizer class is unavailable") }
        onMain { [self] in
            guard !isClosed else { return }
            let options = request.options
            let utterance = AVSpeechUtterance(string: request.text)
            utterance.rate = Self.rate(options.rateValue)
            utterance.pitchMultiplier = options.pitchValue
            utterance.volume = options.volumeValue
            if let id = options.voiceID {
                utterance.voice = AVSpeechSynthesisVoice(identifier: id)
            } else if let tag = options.languageTag {
                utterance.voice = AVSpeechSynthesisVoice(language: tag)
            }
            let entry = Entry(utterance: ObjectIdentifier(utterance), id: request.id,
                              offsets: SpeechOffsets(request.text))
            lock.withLock { current = entry }
            ensureSynth().speak(utterance)
        }
    }

    func pause() {
        onMain { [self] in _ = synth?.pauseSpeaking(at: .immediate) }
    }

    func resume() {
        onMain { [self] in _ = synth?.continueSpeaking() }
    }

    func stop() {
        onMain { [self] in
            lock.withLock { current = nil }
            _ = synth?.stopSpeaking(at: .immediate)
        }
    }

    func shutdown() {
        lock.withLock {
            closed = true
            current = nil
        }
        onMain { [self] in
            synth?.delegate = nil
            _ = synth?.stopSpeaking(at: .immediate)
            synth = nil
        }
    }

    private func entry(_ utterance: AVSpeechUtterance, end: Bool = false) -> Entry? {
        lock.withLock {
            guard let entry = current, !closed,
                  entry.utterance == ObjectIdentifier(utterance) else { return nil }
            if end { current = nil }
            return entry
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        if let entry = entry(utterance) { sink.emit(.started(id: entry.id)) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                           utterance: AVSpeechUtterance) {
        guard let entry = entry(utterance),
              let bytes = entry.offsets.checkedRange(range.location, range.length) else { return }
        sink.emit(.word(id: entry.id, byteRange: bytes))
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {
        if let entry = entry(utterance) { sink.emit(.paused(id: entry.id)) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didContinue utterance: AVSpeechUtterance) {
        if let entry = entry(utterance) { sink.emit(.resumed(id: entry.id)) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if let entry = entry(utterance, end: true) { sink.emit(.finished(id: entry.id)) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        if let entry = entry(utterance, end: true) { sink.emit(.cancelled(id: entry.id)) }
    }
}
#endif
