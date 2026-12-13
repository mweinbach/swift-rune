#if os(macOS) || os(iOS)
import AVFoundation
import Testing
@testable import RuneSpeech

struct AppleSpeechTests {
    @Test @MainActor func rateCurveAndSilentCancellation() {
        #expect(abs(AppleSpeech.rate(1) - AVSpeechUtteranceDefaultSpeechRate) < 0.00001)
        #expect(abs(AppleSpeech.rate(0.1) - AVSpeechUtteranceMinimumSpeechRate) < 0.00001)
        #expect(abs(AppleSpeech.rate(4) - AVSpeechUtteranceMaximumSpeechRate) < 0.00001)
        let speech = Speech()
        guard speech.isAvailable else { return }
        speech.refreshVoices()
        let id = speech.speak("silent", options: .init().volume(0))
        speech.stop()
        let events = speech.takeEvents()
        #expect(events.contains(.voicesChanged))
        #expect(events.contains(.cancelled(id: id)))
        #expect(speech.state == .idle)
    }
}
#endif
