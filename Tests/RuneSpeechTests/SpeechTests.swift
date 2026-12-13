import Foundation
import Testing
@testable import RuneSpeech

struct SpeechTests {
    @Test func optionsAreValueTypesAndIgnoreNonFiniteOverrides() {
        let original = SpeechOptions()
        let voice = original.voice("alex").language("fr-BE").rate(9).pitch(0).volume(-2)
        #expect(original.rateValue == 1 && original.volumeValue == 1 && original.voiceID == nil)
        #expect(voice.voiceID == "alex" && voice.languageTag == "fr-BE")
        #expect(voice.rateValue == 4 && voice.pitchValue == 0.5 && voice.volumeValue == 0)
        #expect(voice.pitch(.infinity).volume(.nan).rate(-.infinity) == voice)
        let reset = voice.voice("").language("").rate(0).pitch(3).volume(1.5)
        #expect(reset.voiceID == nil && reset.languageTag == nil)
        #expect(reset.rateValue == 0.1 && reset.pitchValue == 2 && reset.volumeValue == 1)
    }

    @Test func deterministicVoicesAndUTF16Boundaries() {
        let fake = FakeSpeech()
        let speech = Speech.fake(fake)
        #expect(speech.isAvailable)
        let voice = SpeechVoice.new("en-us-1", "Alex", "en-US").quality(.enhanced).isDefault(true)
        fake.setVoices([voice])
        #expect(speech.voices == [voice] && voice.localService)
        #expect(speech.takeEvents() == [.voicesChanged])
        let options = SpeechOptions().voice(voice.id).rate(1.25).pitch(1.1).volume(0.8)
        let text = "Hello 😀 world"
        let id = speech.speak(text, options: options)
        #expect(speech.isSpeaking && speech.isActive && id.get() > 0)
        #expect(fake.spoken == [FakeUtterance(id: id, text: text, options: options)])
        #expect(fake.stepWord() == 0..<5)
        #expect(speech.activeWord?.id == id)
        #expect(fake.stepWord() == 6..<10)
        speech.pause()
        speech.pause()
        #expect(speech.isPaused)
        speech.resume()
        speech.resume()
        #expect(speech.isSpeaking)
        #expect(fake.emitWordUTF16(9, 5))
        #expect(speech.activeWord?.byteRange == 11..<16)
        #expect(fake.emitSentence(0..<text.utf8.count))
        #expect(speech.activeSentence?.byteRange == 0..<16)
        #expect(fake.stepWord() == 11..<16)
        #expect(fake.stepWord() == nil)
        #expect(fake.finishActive())
        #expect(speech.state == .idle && speech.activeWord == nil && speech.activeSentence == nil)
        #expect(speech.takeEvents() == [
            .started(id: id), .word(id: id, byteRange: 0..<5), .word(id: id, byteRange: 6..<10),
            .paused(id: id), .resumed(id: id), .word(id: id, byteRange: 11..<16),
            .sentence(id: id, byteRange: 0..<16), .word(id: id, byteRange: 11..<16), .finished(id: id)
        ])
    }

    @Test func replaceQueueCancelAndRecoverAfterFailure() {
        let fake = FakeSpeech()
        let speech = Speech.fake(fake)
        let a = speech.enqueue("A")
        let b = speech.enqueue("B")
        let c = speech.speak("C")
        #expect(a < b && b < c)
        #expect(fake.stopCount == 1)
        #expect(speech.takeEvents() == [.cancelled(id: a), .cancelled(id: b)])
        let blank = speech.enqueue("\n ")
        let d = speech.enqueue("D")
        let e = speech.enqueue("E")
        let f = speech.enqueue("F")
        #expect(speech.queuedCount == 4)
        #expect(speech.cancel(e))
        #expect(!speech.cancel(e))
        #expect(speech.cancel(c))
        #expect(speech.activeUtterance == d && speech.queuedCount == 1)
        #expect(fake.failActive(.backend("interrupted")))
        #expect(speech.activeUtterance == f)
        #expect(fake.finishActive())
        #expect(speech.takeEvents() == [
            .cancelled(id: e), .cancelled(id: c), .finished(id: blank),
            .failed(id: d, error: .backend("interrupted")), .finished(id: f)
        ])
        #expect(fake.spoken.map(\.text) == ["A", "C", "D", "F"])
        #expect(speech.state == .idle && !speech.isActive)
    }

    @Test func emptyTextAndByteLimitApplyBeforeEnqueue() {
        let fake = FakeSpeech()
        let speech = Speech.fake(fake)
        let empty = speech.speak("\t \n")
        #expect(speech.takeEvents() == [.finished(id: empty)])
        #expect(fake.spoken.isEmpty)
        let atLimit = String(repeating: "é", count: MAX_UTTERANCE_BYTES / 2)
        let first = speech.speak(atLimit)
        let rejected = speech.enqueue(atLimit + "x")
        #expect(speech.queuedCount == 0 && speech.activeUtterance == first)
        #expect(speech.takeEvents() == [
            .failed(id: rejected, error: .invalidInput("utterance length 1048577 bytes exceeds maximum 1048576 bytes"))
        ])
        speech.stop()
        #expect(speech.takeEvents() == [.cancelled(id: first)])
    }

    @Test func staleAndMalformedBoundaryCallbacksAreIgnoredAndEndIsClamped() {
        let speech = Speech.fake(FakeSpeech())
        let sink = SpeechSink(speech)
        let a = speech.speak("before")
        let b = speech.speak("界x")
        _ = speech.takeEvents()
        sink.emit(.finished(id: a))
        sink.emit(.word(id: a, byteRange: 0..<4))
        sink.emit(.word(id: b, byteRange: 1..<4))
        sink.emit(.sentence(id: b, byteRange: 0..<2))
        sink.emit(.started(id: b))
        sink.emit(.started(id: b))
        sink.emit(.word(id: b, byteRange: 3..<Int.max))
        #expect(speech.takeEvents() == [.started(id: b), .word(id: b, byteRange: 3..<4)])
        #expect(speech.activeUtterance == b)
    }

    @Test func boundedEventsPreferLifecycleRecords() {
        let fake = FakeSpeech()
        let speech = Speech.fake(fake)
        let id = speech.speak("hello world")
        fake.emitStarted()
        for i in 0..<(Speech.maxEvents + 40) { fake.emitWord(i.isMultiple(of: 2) ? 0..<5 : 6..<11) }
        fake.finishActive()
        let events = speech.takeEvents()
        #expect(events.count == 256)
        #expect(events.first == .started(id: id) && events.last == .finished(id: id))
    }

    @Test func wakeCanReenterAndFinalReferenceStopsTheBackend() {
        let fake = FakeSpeech()
        var first: Speech? = .fake(fake)
        var retained = first
        first?.setWaker { [weak first] in
            if first?.activeWord != nil { first?.stop() }
        }
        let id = first!.speak("stop")
        first = nil
        #expect(fake.stopCount == 0)
        fake.stepWord()
        #expect(retained?.takeEvents().last == .cancelled(id: id))
        #expect(fake.stopCount == 1)
        retained = nil
        #expect(fake.stopCount == 2)
    }

    @Test func deepSynchronousFailureQueueIsDrainedIteratively() {
        let fake = FakeSpeech()
        let speech = Speech.fake(fake)
        speech.speak("first")
        var last: UtteranceID?
        for i in 0..<10_000 { last = speech.enqueue("queued \(i)") }
        fake.setAvailable(false)
        fake.finishActive()
        #expect(speech.state == .idle && speech.queuedCount == 0)
        #expect(speech.takeEvents().last == .failed(id: last!, error: .unavailable("fake speech unavailable")))
    }

    @Test func concurrentCommandsRemainSerialized() async {
        let fake = FakeSpeech()
        let speech = Speech.fake(fake)
        await withTaskGroup(of: Void.self) { group in
            for t in 0..<4 {
                group.addTask {
                    for i in 0..<50 {
                        let id = speech.speak("t\(t)-\(i)")
                        if i.isMultiple(of: 7) { speech.cancel(id) }
                    }
                }
            }
        }
        speech.stop()
        #expect(speech.state == .idle && speech.queuedCount == 0 && speech.activeUtterance == nil)
        #expect(!fake.finishActive())
    }

    @Test func unsupportedBackendStillFinishesWhitespaceAndReportsFailures() {
        let speech = Speech { _ in UnsupportedSpeech() }
        #expect(!speech.isAvailable && speech.voices.isEmpty)
        let a = speech.speak("speak")
        let b = speech.enqueue("")
        #expect(speech.takeEvents() == [.failed(id: a, error: .unsupported), .finished(id: b)])
    }
}
