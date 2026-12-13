import Testing
import Rune
@testable import RuneKit

@Suite
struct ShortcutMediaKeyTests {
    @Test func transportKeysUseChordNamesAndDisplayTheirOwnGlyphs() {
        let keys: [MediaKey] = [.playPause, .play, .pause, .next, .previous, .stop, .fastForward, .rewind]
        for key in keys {
            let event = ShortcutRecorder<Int>.mapKeyEvent(KeyEvent(key: .media(key), mods: Mods(shift: true)))
            #expect(event == .keyDown(key: key.canonicalName, modifiers: .shift, isRepeat: false))
            let chord = ShortcutChord(key: key.canonicalName, modifiers: .shift)
            #expect(chord.keycaps(on: .linux) == ["Shift", key.keycapLabel])
        }
        let pause = ShortcutRecorder<Int>.mapKeyEvent(KeyEvent(key: .pause))
        #expect(pause == .keyDown(key: "pause", modifiers: [], isRepeat: false))
    }
}
