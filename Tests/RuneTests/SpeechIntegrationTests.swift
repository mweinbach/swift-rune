#if Speech
import Foundation
import Testing
import Rune

struct SpeechIntegrationTests {
    private final class WakeCounter: @unchecked Sendable {
        let lock = NSLock()
        private var value = 0
        func signal() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    @Test func steppedWordsAppearInTheRuntimeUsingOriginalUTF8Offsets() throws {
        let counter = WakeCounter()
        let fake = FakeSpeech()
        let speech = Speech.fake(fake)
        speech.setWaker(Waker { counter.signal() })
        let body = "Hello café world"
        let id = speech.speak(body)
        let runtime = Runtime(state: speech, viewport: Vec2(320, 200), pixelScale: 1) { state, _ in
            var article: El<Speech> = text(body).key("article").wrap().wFull()
            if let mark = state.activeWord {
                article = article.textHighlight(TextHighlight(mark.byteRange, bg: .srgb(0xffe640), key: "spoken-word"))
            }
            return col().wFull().hFull().p(16).child(article)
        }
        _ = runtime.renderFrame(at: 0)
        #expect(!runtime.elements().contains { $0.key == "spoken-word" })
        var x: Float = -1
        for (index, word) in ["Hello", "café", "world"].enumerated() {
            let range = try #require(fake.stepWord())
            #expect(String(decoding: Array(body.utf8)[range], as: UTF8.self) == word)
            #expect(speech.activeWord?.id == id && speech.activeWord?.byteRange == range)
            let time = Double(index + 1) / 60
            runtime.update(at: time) { _, _ in }
            _ = runtime.renderFrame(at: time)
            let mark = try #require(runtime.elements().first { $0.key == "spoken-word" })
            #expect(mark.rect[2] > 0 && mark.rect[3] > 0 && mark.rect[0] > x)
            x = mark.rect[0]
        }
        fake.finishActive()
        #expect(speech.state == .idle && counter.count > 0)
        #expect(speech.takeEvents().last == .finished(id: id))
        runtime.update(at: 1) { _, _ in }
        _ = runtime.renderFrame(at: 1)
        #expect(!runtime.elements().contains { $0.key == "spoken-word" })
    }
}
#endif
