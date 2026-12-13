#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("macOS system appearance observation")
struct MacSystemAppearanceWatchTests {
    @MainActor private final class Display {
        var dark = false
        var reads = 0
        func sample() -> Bool { reads += 1; return dark }
    }

    @Test func notificationAndViewRefreshShareOneValuePerWindow() {
        let center = NotificationCenter()
        let display = Display()
        var a: [Bool] = []
        var b: [Bool] = []
        var first: MacSystemAppearanceWatch? = MacSystemAppearanceWatch(
            center: center, read: { display.sample() }, refresh: { a.append($0) }
        )
        let second = MacSystemAppearanceWatch(center: center, read: { display.sample() }, refresh: { b.append($0) })
        let changed = MacSystemAppearanceWatch.changed
        center.post(name: changed, object: nil)
        #expect(a.isEmpty && b.isEmpty)
        display.dark = true
        first?.refresh()
        center.post(name: changed, object: nil)
        center.post(name: changed, object: nil)
        #expect(a == [true] && b == [true])
        first = nil
        display.dark = false
        let reads = display.reads
        center.post(name: changed, object: nil)
        #expect(display.reads == reads + 1)
        #expect(a == [true] && b == [true, false])
        withExtendedLifetime(second) {}
    }
}
#endif
