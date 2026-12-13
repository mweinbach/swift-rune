// crates/rune/src/platform/ime_tests.rs
import Testing
@testable import Rune
#if os(macOS)
import AppKit
#endif

@Suite("Custom editor Option keys")
struct MacOSIMEParityTests {
    @Test func modifiersRequireBothTheDeviceSideAndOption() {
        for pressed in [false, true] {
            for (flags, left, right): (UInt, Bool, Bool) in [
                (0, false, false), (0x20, true, false), (0x40, false, true), (0x60, true, true),
                (0x0008_0020, true, false), (0x0008_0040, false, true), (0x0008_0080, false, false)
            ] {
                #expect(!OptionAsAlt.none.matches(pressed: pressed, flags: flags))
                #expect(OptionAsAlt.left.matches(pressed: pressed, flags: flags) == (pressed && left))
                #expect(OptionAsAlt.right.matches(pressed: pressed, flags: flags) == (pressed && right))
                #expect(OptionAsAlt.both.matches(pressed: pressed, flags: flags) == pressed)
            }
        }
    }

    @Test func booleanShorthandAndSideSpecificModesShareOneValue() {
        let rt = Runtime(state: 0) { _, _ in el() }
        let left: El<Int> = el().imeCursor().imeOptionAsAltMode(.left)
        let both = left.imeOptionAsAlt()
        let right = both.imeOptionAsAltMode(.right)
        let off = right.imeOptionAsAlt(false)
        #expect(left.isImeOptionAsAlt && both.isImeOptionAsAlt && right.isImeOptionAsAlt)
        #expect(!off.isImeOptionAsAlt)
        #expect(rt.effectiveOptionAsAlt(for: left) == .left)
        #expect(rt.effectiveOptionAsAlt(for: both) == .both)
        #expect(rt.effectiveOptionAsAlt(for: right) == .right)
        #expect(rt.effectiveOptionAsAlt(for: off) == .none)
    }

    @Test func liveAppCaretAndHostedWindowTrackTheSelectedSide() throws {
        let app = App<OptionAsAlt>(title: "Terminal", size: Vec2(200, 80), state: .left) { mode, _ in
            col().sizeFull()
                .child(el().inert().size(5, 20).imeCursor().imeOptionAsAlt())
                .child(el().key("target").size(2, 20).imeCursor().imeOptionAsAltMode(mode)
                    .imePurpose(.terminal).opacity(0))
                .child(el().size(6, 20).imeCursor().imeOptionAsAlt())
        }
        let entry: any HostedWindowEntry = TypedHostedWindowEntry(
            spec: AppWindowSpec(app: app), handle: WindowHandle(title: "Terminal"), secondary: true)
        let runtime = try #require(entry.createRuntime(pixelScale: 2, systemDark: false,
            reducedMotion: false, waker: Waker()) as? Runtime<OptionAsAlt>)
        let modes: [OptionAsAlt] = [.left, .right, .both, .none, .left]
        for (index, mode) in modes.enumerated() {
            let time = Double(index) / 10
            runtime.update(at: time) { state, _ in state = mode }
            _ = runtime.frame(at: time)
            #expect(runtime.imeCursorArea == [0, 20, 2, 20])
            #expect(runtime.imeArea == runtime.imeCursorArea)
            #expect(runtime.hasImeTarget)
            #expect(runtime.effectiveImePurpose == .terminal)
            #expect(entry.imeOptionAsAltMode(runtimeObj: runtime) == mode)
            #expect(entry.imeOptionAsAlt(runtimeObj: runtime) == (mode != .none))
        }
    }

    @Test func fieldAndInertSubtreeReleaseTheCustomEditor() {
        struct Model {
            var edit = TextEdit("")
            var inactive = false
        }
        let rt = Runtime(state: Model(), viewport: Vec2(220, 90)) { state, _ in
            col().sizeFull()
                .child(el().size(2, 20).imeCursor().imeOptionAsAltMode(.right).inert(state.inactive))
                .child(textInput(key: "field", \Model.edit).size(210, 28))
        }
        _ = rt.frame(at: 0)
        #expect(rt.effectiveImeOptionAsAltMode == .right)
        rt.update(at: 0.1) { state, _ in state.inactive = true }
        _ = rt.frame(at: 0.1)
        #expect(!rt.hasImeTarget && rt.imeArea == nil && rt.imeCursorArea == nil)
        #expect(rt.effectiveImeOptionAsAltMode == .none)
        rt.update(at: 0.2) { state, tx in
            state.inactive = false
            tx.focus("field")
        }
        _ = rt.frame(at: 0.2)
        #expect(rt.hasFocusedTextInput && rt.hasImeTarget && rt.imeCursorArea == nil)
        #expect(!rt.imeOptionAsAlt && rt.effectiveImeOptionAsAltMode == .none)
    }

    @Test @MainActor func insertedMacroAndDeadKeyRunSelectorsWithoutSynthesizingKeys() {
        struct Model {
            var edit = TextEdit("")
            var keys = 0
        }
        let rt = Runtime(state: Model(), viewport: Vec2(300, 50)) { _, _ in
            textInput(key: "i", \Model.edit).sizeFull().autofocus(true).onInputKey { state, _, _ in
                state.keys += 1
                return true
            }
        }
        rt.setKeyPlatform(.mac)
        _ = rt.frame(at: 0)
        let back = KeyCommands.fromMacosSelectors(["moveBackward:"])
        let erase = KeyCommands.fromMacosSelectors(["deleteBackward:"])
        #expect(rt.dispatchImeEvent(.commit("()"), at: 0.01))
        #expect(rt.dispatchEditCommands(back, at: 0.01))
        #expect(rt.state.edit.cursor == 1)
        let physical = PhysicalInput.key(key: .keyX, mods: .none, pressed: true, repeat: false)
        #expect(rt.physicalInput(physical, fallbackKey: nil, editingCommands: erase, at: 0.02))
        #expect(rt.state.edit.text == ")" && rt.state.keys == 0)
        _ = rt.dispatchImeEvent(.preedit("ü", cursorUTF8: 2..<2, clauses: []), at: 0.03)
        #expect(!rt.dispatchEditCommands(erase, at: 0.03))
        _ = rt.dispatchImeEvent(.commit("ü"), at: 0.04)
        #expect(rt.state.edit.text == "ü)" && rt.state.keys == 0)
    }

    #if os(macOS)
    @MainActor private final class KeyView: NSView {
        var interpret: () -> Void = {}
        override func interpretKeyEvents(_ eventArray: [NSEvent]) { interpret() }
    }

    @Test @MainActor func nativeInterpretationScopesNestedInsertsAndForwardsReleases() throws {
        var commits: [String] = []
        let bridge = MacOSTextInputBridge { event in
            if case .commit(let text) = event { commits.append(text) }
        }
        let view = KeyView(frame: .zero)
        defer { view.interpret = {} }
        bridge.sync(imeText: .init(text: "", selectionUTF8: 0..<0), caretScreenRect: .zero)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: ",", charactersIgnoringModifiers: ",",
            isARepeat: false, keyCode: 43))
        let none = NSRange(location: NSNotFound, length: 0)
        view.interpret = {
            bridge.insertText("「", replacementRange: none)
            view.interpret = { bridge.insertText("，", replacementRange: none) }
            #expect(bridge.processKeyDown(key, in: view) == .handledByIME)
            bridge.insertText("」", replacementRange: none)
            bridge.doCommand(by: NSSelectorFromString("moveBackward:"))
        }
        #expect(bridge.processKeyDown(key, in: view) == .handledByIME)
        #expect(commits == ["，", "「」"])
        #expect(bridge.editingCommands.cmds == [.moveBackward(extend: false)])
        bridge.insertText("🙂", replacementRange: none)
        view.interpret = { bridge.insertText(",", replacementRange: none) }
        #expect(bridge.processKeyDown(key, in: view) == .forwardKeyDown)
        #expect(commits.last == "🙂" && commits.count == 3)
        #expect(bridge.editingCommands.isEmpty && !bridge.isTrackingKeyEvent)
        bridge.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        #expect(bridge.suppressesKeyUp)
        view.interpret = { bridge.doCommand(by: NSSelectorFromString("moveBackward:")) }
        #expect(bridge.processKeyDown(key, in: view) == .forwardKeyDown)
        #expect(bridge.isComposing && !bridge.suppressesKeyUp)
    }

    @Test @MainActor func oppositeSidePreservesLayoutText() throws {
        for (flag, chosen): (UInt, OptionAsAlt) in [(0x20, .left), (0x40, .right)] {
            let flags = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | flag)
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "∫",
                charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11))
            for mode in [OptionAsAlt.left, .right] {
                let alt = mode.matches(key.modifierFlags)
                let mapped = MacOSKeyMapper.makeKeyEvent(from: key, optionAsAlt: alt)
                #expect(mapped?.key == .text(mode == chosen ? "b" : "∫"))
            }
        }
    }
    #endif
}
