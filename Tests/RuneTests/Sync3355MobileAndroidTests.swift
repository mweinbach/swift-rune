import Foundation
import Testing
@testable import Rune

/// Upstream 0f9556bf4 (`platform/android/ime_window_tests.rs`): `finishComposingText` on a
/// committed window must keep the paragraph anchor so a same-batch
/// `finishComposingText -> setSelection -> commitText` (Gboard suggestion chip, API 34+
/// `InputConnection.replaceText`) resolves offsets against it.
@Suite("Sync 3355 Mobile Android IME window")
@MainActor
struct Sync3355MobileAndroidTests {
    private struct EdState { var edit: TextEdit }

    /// Mirrors upstream `TestHost`: a `Runtime<TextEdit>` with a focused multiline field and an
    /// `AndroidImeWindow` reconciled after every frame.
    private final class Host {
        let rt: Runtime<EdState>
        var window = AndroidImeWindow()
        var time = 0.0

        init(_ text: String, multiline: Bool = false) {
            let edit = multiline ? TextEdit(text, multiline: true) : TextEdit(text)
            rt = Runtime<EdState>(state: EdState(edit: edit), viewport: Vec2(320, 200), pixelScale: 2) { _, _ in
                col().size(320, 200).child(textInput(key: "ed", \EdState.edit).size(280, 60))
            }
            _ = rt.frame(at: tick())
        }

        func tick() -> Double {
            time += 0.01
            return time
        }

        @discardableResult
        func focus() -> AndroidImeWindowSync {
            if let pos = rt.find("ed") {
                rt.pointerMove(to: pos, at: tick())
                rt.pointerDown(at: pos, at: tick())
                rt.pointerUp(at: pos, at: tick())
            }
            return stepFrame()
        }

        @discardableResult
        func stepFrame() -> AndroidImeWindowSync {
            _ = rt.frame(at: tick())
            return window.syncAfterFrame(from: rt, editor: AndroidEditor.sample(from: rt))
        }

        @discardableResult
        func imeEdit(_ edit: AndroidImeEdit) -> Bool {
            window.apply(edit, to: rt, at: tick())
        }
    }

    @Test("finishComposingText on a committed window preserves the anchor for same-batch autocorrect")
    func finishComposingOnCommittedWindowPreservesAnchor() {
        let h = Host("helo")
        h.focus()
        // Ensure the caret sits at the end of "helo" regardless of where the tap landed.
        _ = h.imeEdit(.setSelection(start: 4, end: 4))
        h.stepFrame()
        #expect(h.window.isActive)
        #expect(!h.window.isComposing)
        #expect(h.window.windowText() == "helo")

        // 1. finishComposingText on a Committed window must NOT drop the window to Inactive.
        #expect(h.imeEdit(.finishComposingText))
        #expect(h.window.isActive)
        #expect(h.window.windowText() == "helo")

        // 2. Same-batch setSelection(3, 4) selects "o".
        #expect(h.imeEdit(.setSelection(start: 3, end: 4)))
        #expect(h.window.selectedText() == "o")

        // 3. Same-batch commitText("lo ") replaces "o" -> "hello " (not "helolo ").
        #expect(h.imeEdit(.commitText("lo ")))
        #expect(h.window.windowText() == "hello ")

        let sync = h.stepFrame()
        #expect(!sync.restartInput)
        #expect(h.rt.state.edit.text == "hello ")
        #expect(h.rt.focusedPreedit() == nil)
        #expect(sync.updateSelection == AndroidImeSelectionState(selStart: 6, selEnd: 6, composingStart: -1, composingEnd: -1))
    }

    @Test("finishComposingText preserves a multiline paragraph anchor across a composing replace batch")
    func finishComposingPreservesMultilineParagraphAnchor() {
        let h = Host("line1", multiline: true)
        h.focus()
        _ = h.imeEdit(.setSelection(start: 5, end: 5))
        h.stepFrame()

        // Move to paragraph 2 so the ImeText start is non-zero (6). Swift text inputs insert a line
        // break on Shift+Enter (plain Enter is the field's submit chord).
        #expect(AndroidInput.applyTextInput(
            .keyDown(event: AndroidMappedKeyEvent(runeKey: .enter, mods: Mods(shift: true)), repeat: false),
            to: h.rt,
            at: h.tick()
        ))
        h.stepFrame()
        #expect(h.rt.focusedImeSnapshot()?.startUTF8 == 6)

        // Compose "😀helo" (UTF-16: 😀=0..2, h=2, e=3, l=4, o=5), then in one batch:
        // finishComposingText -> redundant finishComposingText -> setSelection(5, 6) -> commitText("lo ").
        #expect(h.imeEdit(.setComposingText(text: "😀helo", newCursorPosition: 1)))
        #expect(h.window.isComposing)
        #expect(h.imeEdit(.finishComposingText))
        #expect(h.window.isActive)
        #expect(!h.window.isComposing)

        // Second finishComposingText while already Committed keeps the paragraph-2 anchor.
        #expect(h.imeEdit(.finishComposingText))
        #expect(h.window.isActive)
        #expect(h.window.windowText() == "😀helo")

        #expect(h.imeEdit(.setSelection(start: 5, end: 6)))
        #expect(h.window.selectedText() == "o")
        #expect(h.imeEdit(.commitText("lo ")))

        let sync = h.stepFrame()
        #expect(!sync.restartInput)
        #expect(h.rt.state.edit.text == "line1\n😀hello ")
        #expect(h.rt.focusedPreedit() == nil)
        // 😀 (2 UTF-16 units) + "hello " (6).
        #expect(sync.updateSelection == AndroidImeSelectionState(selStart: 8, selEnd: 8, composingStart: -1, composingEnd: -1))
    }

    @Test("finishComposingText on an inactive window stays inactive and still emits finish")
    func finishComposingOnInactiveWindow() {
        var w = AndroidImeWindow()
        #expect(!w.isActive)
        let actions = w.applyEdit(.finishComposingText)
        #expect(actions == [.finishCompositionFromIme])
        #expect(!w.isActive)
    }

    /// Upstream f3e914e86: `TypedPage::take_haptics` drains the page runtime's host haptic queue.
    @Test("Android page take_haptics drains Tx haptics queued by the top page runtime")
    func pageTakeHapticsDrainsRuntimeQueue() throws {
        struct S { var taps = 0 }
        let app = App(title: "haptics", size: Vec2(360, 800), state: S()) { _, _ in
            col().size(360, 800).child(
                el().key("buzz").size(120, 48).onClick { (s: inout S, tx: inout Tx) in
                    s.taps += 1
                    tx.haptic(.selection)
                    tx.haptic(.impact(.medium))
                }
            )
        }
        let stack = AndroidPageStack()
        stack.setInitial([AppWindowSpec.fromApp("main", app).boxed()])
        _ = stack.stepTopFrame()
        #expect(stack.tapTop("buzz"))
        _ = stack.stepTopFrame()
        let page = try #require(stack.topPage)
        let drained = page.takeHaptics()
        #expect(drained == [.selection, .impact(.medium)])
        #expect(page.takeHaptics().isEmpty)

        var played: [Int32] = []
        AndroidHaptics.flushWith(drained, apiLevel: 35, play: true) { played.append($0) }
        #expect(played == drained.map { AndroidHaptics.feedbackConstant(for: $0, apiLevel: 35) })
    }
}
