import Testing
@testable import RuneSpeech

struct WindowsSpeechTests {
    @Test func windowsVoicePreferenceAndTextMapping() {
        let voices: [SpeechVoice] = [.new("first", "Local", "en-GB"), .new("second", "English", "en-US")]
        let raw = SapiRequest("a<b", .init().voice("first").language("en-US"), voices: voices)
        #expect(!raw.xml && raw.text == "a<b" && raw.voiceID == "first")
        #expect(raw.rate == 0 && raw.volume == 100)
        let pitched = SapiRequest("a<b", .init().voice("gone").language("EN-US").rate(3).pitch(2).volume(0.25),
                                  voices: voices)
        #expect(pitched.voiceID == "second" && pitched.rate == 10 && pitched.volume == 25)
        #expect(pitched.xml && pitched.text == "<pitch absmiddle=\"10\">a&lt;b</pitch>")
        #expect(SapiRequest("", .init().language("en_AU"), voices: voices).voiceID == "first")
        #expect(SapiRequest("", .init().language("fr"), voices: voices).voiceID == "")
    }

    #if os(Windows)
    @Test func silentSpeechAndShutdown() {
        let speech = Speech()
        guard speech.isAvailable else { return }
        _ = speech.voices
        speech.refreshVoices()
        let id = speech.speak("silent", options: .init().volume(0))
        speech.stop()
        #expect(speech.takeEvents().contains(.cancelled(id: id)))
    }
    #endif
}
