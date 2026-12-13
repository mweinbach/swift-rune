import Foundation
import Testing
@testable import Rune

@Suite struct AndroidSpellingToolbarTests {
    private final class Target: AndroidSelectionTarget {
        var offered: PopupMenu?
        var picks: [String?] = []
        func touchSelectionSnapshot() -> TouchSelectionSnapshot? {
            .init(kind: .fieldRange, start: .init(x: 4, top: 10, bottom: 20, visible: true),
                  end: .init(x: 60, top: 10, bottom: 20, visible: true),
                  contentRect: SIMD4(4, 10, 60, 20),
                  editable: true, canCopy: true, canSelectAll: true, revision: 3)
        }
        func touchHandleGrab(_ handle: TouchSelectionHandle, windowX: Float, windowY: Float) -> Bool { false }
        func touchHandleDrag(windowX: Float, windowY: Float) -> Bool { false }
        func touchHandleRelease() {}
        func takeTextMenu() -> PopupMenu? { defer { offered = nil }; return offered }
        func resolveTextMenu(_ picked: String?) -> Bool { picks.append(picked); return true }
        func openSelectionTextMenu() -> Bool { false }
    }

    @Test func spellingCommandsAndReplacementsRoundTripThroughTheHost() {
        let menu = PopupMenu()
            .item("suggestion-0", "hello").item("suggestion-1", "help")
            .item("suggestion-2", "hell").item("suggestion-3", "hero")
            .item("suggestion-4", "held").item("suggestion-5", "overflow")
            .item("learn-spelling", "Im Wörterbuch hinzufügen")
            .item("cut", "Cut", enabled: false).item("copy", "Copy")
        let host = AndroidSelectionHost()
        let target = Target()
        target.offered = menu
        _ = host.synchronize(target, now: 1)
        let packet = AndroidSelectionPacket(host.presentation, scale: 2)
        #expect(packet.suggestions == ["hello", "help", "hell", "hero", "held"])
        #expect(packet.suggestionCodes == [100, 101, 102, 103, 104])
        #expect(packet.learnLabel == "Im Wörterbuch hinzufügen")
        #expect(packet.actions == 18)
        #expect(packet.start == [8, 20, 40])
        #expect(AndroidToolbarActions.actionId(forCode: 99) == nil)
        #expect(AndroidToolbarActions.actionId(forCode: 100) == "suggestion-0")
        #expect(AndroidToolbarActions.actionId(forCode: 104) == "suggestion-4")
        #expect(AndroidToolbarActions.actionId(forCode: 105) == nil)
        #expect(!host.handle(.toolbarAction(code: 105, now: 1), target: target, now: 1))
        #expect(host.handle(.toolbarAction(code: 101, now: 1), target: target, now: 1))
        #expect(host.presentation.toolbarSuggestions.isEmpty)
        #expect(host.presentation.toolbarLearnLabel == nil)
        #expect(!host.handle(.toolbarAction(code: 101, now: 1), target: target, now: 1))
        target.offered = menu
        _ = host.synchronize(target, now: 2)
        #expect(host.handle(.toolbarAction(code: 5, now: 2), target: target, now: 2))
        #expect(target.picks == ["suggestion-1", "learn-spelling"])
    }

    @Test func disabledAndMissingSlotsDoNotRenumberLiveSuggestions() {
        let host = AndroidSelectionHost()
        let target = Target()
        target.offered = PopupMenu().item("suggestion-0", "skip", enabled: false)
            .submenu("Disabled", PopupMenu().item("learn-spelling", "Learn"), enabled: false)
            .submenu("Nested", PopupMenu().item("suggestion-3", "entrée"))
        _ = host.synchronize(target, now: 1)
        #expect(host.presentation.toolbarActions.isEmpty)
        #expect(host.presentation.toolbarSuggestionCodes == [103])
        #expect(host.presentation.toolbarSuggestions == ["entrée"])
        let labels = AndroidSelectionPacket(host.presentation, scale: 1).guestLabels()
        #expect(labels.lengths == [0, 0, 0, 6, 0])
        #expect(String(decoding: labels.units, as: UTF16.self) == "entrée")
        #expect(!host.handle(.toolbarAction(code: 100, now: 1), target: target, now: 1))
        #expect(!host.handle(.toolbarAction(code: 5, now: 1), target: target, now: 1))
        target.offered = PopupMenu().item("suggestion-3", "entrées")
        _ = host.synchronize(target, now: 2)
        #expect(host.presentation.toolbarSuggestions == ["entrées"])
        #expect(host.handle(.toolbarAction(code: 103, now: 2), target: target, now: 2))
        #expect(target.picks == ["suggestion-3"])
    }
}
