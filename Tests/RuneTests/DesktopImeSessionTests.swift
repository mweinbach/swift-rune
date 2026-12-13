import Testing
@testable import Rune

@Suite("Desktop IME association and composition")
struct DesktopImeSessionTests {
    private struct Fields {
        var first = TextEdit("alpha")
        var second = TextEdit("beta")
        var secure = TextEdit("secret")
    }

    private final class Session {
        let runtime = Runtime(state: Fields(), viewport: Vec2(320, 210)) { _, _ in
            El<Fields>(direction: .column)
                .child(textInput(key: "first", \Fields.first).size(220, 40))
                .child(textInput(key: "second", \Fields.second).size(220, 40))
                .child(textInput(key: "secure", \Fields.secure).size(220, 40).secure())
        }
        var binding = LayerShellTextInput.HostImeSync()
        var now = 0.0
        init() {
            runtime.dispatchFocus(true, at: now)
            _ = runtime.frame(at: now)
        }
        func tap(_ key: String) throws {
            let point = try #require(runtime.find(key))
            now += 0.04
            runtime.pointerDown(at: point, at: now)
            runtime.pointerUp(at: point, at: now + 0.01)
            _ = runtime.frame(at: now + 0.02)
        }
        func sync(focused: Bool = true, native: Bool = false) -> LayerShellTextInput.ImeSyncStep {
            binding.sync(runtime, area: runtime.imeCursorArea ?? runtime.imeArea, focused: focused,
                         scale: runtime.pixelScale, nativeComposeActive: native)
        }
    }

    @Test func idleFieldSwitchUpdatesOnlyCaretAndSecureFocusDisables() throws {
        let session = Session()
        try session.tap("first")
        let first = session.sync()
        #expect(first.setAllowed == true && first.cursorArea != nil)
        try session.tap("second")
        let next = session.sync()
        #if os(Android) || os(iOS)
        #expect(next.cancel && next.setAllowed == true)
        #else
        #expect(!next.cancel && next.setAllowed == nil)
        #expect(next.cursorArea != nil && next.cursorArea != first.cursorArea)
        #endif
        #expect(session.sync() == .init())
        try session.tap("secure")
        #expect(session.sync().setAllowed == false)
        #expect(!session.binding.isOsAssociated)
        try session.tap("first")
        #expect(session.sync().setAllowed == true)
        #expect(session.sync(focused: false).setAllowed == false)
        #expect(!session.binding.isOsAssociated)
    }

    @Test func x11StartIsDistinctFromAnIdleWaylandClear() throws {
        for x11 in [false, true] {
            let session = Session()
            try session.tap("first")
            _ = session.sync()
            for _ in 0..<2 {
                let dispatched = session.runtime.dispatchLinuxPreedit("", cursor: 0..<0, x11: x11, at: session.now)
                #expect(!dispatched)
                #expect(session.sync() == .init())
            }
            try session.tap("second")
            let next = session.sync()
            #if !os(Android) && !os(iOS)
            #expect(next.cancel == x11)
            #expect(next.setAllowed == (x11 ? true : nil))
            #endif
            #expect(!session.runtime.inputMachines.hostIme.emptyPreedit)
            #expect(session.sync() == .init())
        }
    }

    @Test func compositionEndClearsTheMarkerEvenIfTheFieldDidNotHandleText() throws {
        let session = Session()
        try session.tap("first")
        _ = session.sync()
        _ = session.runtime.dispatchLinuxPreedit("", cursor: 0..<0, x11: true, at: session.now)
        _ = session.sync()
        #expect(session.runtime.inputMachines.hostIme.emptyPreedit)
        _ = session.runtime.dispatchImeEvent(.commit(""), at: session.now)
        _ = session.sync()
        #expect(!session.runtime.inputMachines.hostIme.emptyPreedit)
        _ = session.runtime.dispatchLinuxPreedit("し", cursor: 0..<3, x11: true, at: session.now)
        _ = session.sync()
        #expect(session.runtime.isAnyImeComposing)
        _ = session.runtime.dispatchLinuxPreedit("", cursor: 0..<0, x11: true, at: session.now)
        #expect(!session.runtime.inputMachines.hostIme.emptyPreedit)
        #expect(!session.runtime.isAnyImeComposing)
    }

    @Test func pendingDeadKeyCancelsAcrossCaretClickAndProgrammaticMove() throws {
        let session = Session()
        try session.tap("first")
        _ = session.sync()
        _ = session.binding.stepKeysym(0xfe51, pressed: true, repeated: false)
        _ = session.binding.stepKeysym(0xffe1, pressed: true, repeated: false)
        #expect(session.binding.deadKeyPending)
        try session.tap("first")
        let click = session.sync()
        #expect(click.cancel && click.setAllowed == nil)
        #expect(!session.binding.deadKeyPending)
        #expect(!session.sync().cancel)
        session.runtime.update { _, tx in tx.focus("second") }
        _ = session.runtime.frame(at: 0.3)
        #expect(session.runtime.focusedKey == "second")
        let moved = session.sync(native: true)
        #if !os(Android) && !os(iOS)
        #expect(moved.cancel && moved.setAllowed == nil)
        #endif
        #expect(!session.sync().cancel)
        let blur = session.sync(focused: false, native: true)
        #expect(blur.cancel && blur.setAllowed == false)
    }

    @Test func swallowOnlyTheEscapeThatCancelsCompose() {
        var ime = LayerShellTextInput.HostImeSync()
        func press(_ keysym: UInt32, repeated: Bool = false) -> Bool {
            ime.stepKeysym(keysym, pressed: true, repeated: repeated)
        }
        #expect(!press(0xff20))
        #expect(press(0xff1b))
        #expect(press(0xff1b, repeated: true))
        let released = ime.stepKeysym(0xff1b, pressed: false, repeated: false)
        #expect(released)
        #expect(!press(0xff1b))
        #expect(!press(0xfe50))
        ime.clear()
        #expect(!press(0xff1b))
    }
}
