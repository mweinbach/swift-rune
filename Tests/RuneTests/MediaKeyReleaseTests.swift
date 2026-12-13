import Testing
@testable import Rune
import RuneMotion

@Suite("Media transport key routing")
struct MediaKeyReleaseTests {
    private var keys: [MediaKey] { [.playPause, .play, .pause, .next, .previous, .stop, .fastForward, .rewind] }

    @Test func mediaNamesPreservePauseAndKeyboardAliases() throws {
        for media in keys {
            let name = media.w3cKeyName
            #expect(Key.named(name) == .media(media))
            #expect(WebKeyMap.translate(code: "", key: name) == .media(media))
            #expect(WebKeyMap.translate(code: name) == .media(media))
            let chord = try Chord.parse(name)
            #expect(chord.key == .media(media))
            #expect(chord.canonicalString == media.canonicalName)
            #expect(chord.matches(KeyEvent(key: .media(media))))
            #expect(chord.keycaps(on: .mac) == [media.keycapLabel])
            #expect(chord.keycaps(on: .linux) == [media.transportLabel])
        }
        #expect(Key.named("Pause") == .pause)
        #expect(Key.named("MediaPause") == .media(.pause))
        #expect(Key.named("MediaPrev") == .media(.previous))
        #expect(Key.named("MediaPrevious") == .media(.previous))
        #expect(Key.named("PlayPause") == .media(.playPause))
        #expect(Key.named("Stop") == nil)
        #expect(Key.named("play") == nil)
    }

    private func app() -> App<[Key]> {
        App(title: "Transport", size: Vec2(120, 120), state: [Key]()) { _, _ in el().wFull().hFull() }
            .onKeyCapture { state, ev, _ in state.append(ev.key); return true }
            .onKeyUpCapture { state, ev, _ in state.append(ev.key); return true }
    }

    @Test func mediaCaptureRequiresOptInOnPressRepeatAndRelease() {
        let rt = app().headlessRuntime()
        _ = rt.frame(at: 0)
        let ev = KeyEvent(key: .media(.playPause))
        #expect(!rt.keyDown(ev, at: 0.01))
        #expect(!rt.keyDown(ev, isRepeat: true, at: 0.02))
        #expect(!rt.keyUp(ev, at: 0.03))
        #expect(rt.state.isEmpty)
        rt.setMediaKeys(true)
        #expect(rt.keyDown(ev, at: 0.04))
        #expect(rt.keyDown(ev, isRepeat: true, at: 0.05))
        #expect(rt.keyUp(ev, at: 0.06))
        #expect(rt.state == Array(repeating: ev.key, count: 3))
        rt.setMediaKeys(false)
        #expect(!rt.keyDown(ev, at: 0.07))
        #expect(rt.keyDown(KeyEvent(key: .pause), at: 0.08))
        #expect(rt.state.last == .pause)
    }

    @MainActor @Test func webRoutesAllTransportKeysWithAppOptIn() {
        let off = WebAppHost(app: app())
        #expect(!off.handleKeyDown(code: "", key: "MediaPlayPause", at: 0))
        #expect(off.runtime.state.isEmpty)
        let web = WebAppHost(app: app().mediaKeys())
        #expect(web.runtime.mediaKeysEnabled)
        for (index, media) in keys.enumerated() {
            #expect(web.handleKeyDown(code: "", key: media.w3cKeyName, at: Double(index)))
            #expect(web.runtime.state.last == .media(media))
        }
        #expect(web.runtime.state.count == 8)
    }
}
