import Foundation
import Testing
@testable import Rune

/// Upstream 0f9556bf4 (`platform/android/ime_window_tests.rs`): `finishComposingText` on a
/// committed window must keep the current byte origin so a same-batch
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

        // The desktop paragraph feed now starts at byte six. Android keeps
        // both lines in one window, with its origin at the document start.
        #expect(AndroidInput.applyTextInput(
            .keyDown(event: AndroidMappedKeyEvent(runeKey: .enter, mods: Mods(shift: true)), repeat: false),
            to: h.rt,
            at: h.tick()
        ))
        h.stepFrame()
        #expect(h.rt.focusedImeSnapshot()?.startUTF8 == 6)
        #expect(h.window.origin == 0)
        #expect(h.window.windowText() == "line1\n")
        #expect(h.window.selectionState()?.selStart == 6)

        // Compose "😀helo" (UTF-16: 😀=0..2, h=2, e=3, l=4, o=5), then in one batch:
        // finishComposingText -> redundant finishComposingText -> setSelection(5, 6) -> commitText("lo ").
        #expect(h.imeEdit(.setComposingText(text: "😀helo", newCursorPosition: 1)))
        #expect(h.window.isComposing)
        #expect(h.imeEdit(.finishComposingText))
        #expect(h.window.isActive)
        #expect(!h.window.isComposing)

        // A redundant finish must leave both the text and the origin intact.
        #expect(h.imeEdit(.finishComposingText))
        #expect(h.window.isActive)
        #expect(h.window.windowText() == "line1\n😀helo")

        #expect(h.imeEdit(.setSelection(start: 11, end: 12)))
        #expect(h.window.selectedText() == "o")
        #expect(h.imeEdit(.commitText("lo ")))

        let sync = h.stepFrame()
        #expect(!sync.restartInput)
        #expect(h.rt.state.edit.text == "line1\n😀hello ")
        #expect(h.rt.focusedPreedit() == nil)
        // First line + newline (6), 😀 (2 UTF-16 units), "hello " (6).
        #expect(sync.updateSelection == AndroidImeSelectionState(selStart: 14, selEnd: 14, composingStart: -1, composingEnd: -1))
    }

    @Test func nonzeroWindowOriginSurvivesComposingReplaceBatch() throws {
        let prefix = String(repeating: "a", count: 4296) + "\n"
        let h = Host(prefix, multiline: true)
        h.focus()
        h.rt.update(at: h.tick()) { state, _ in
            state.edit.setSelection(anchor: prefix.utf8.count, focus: prefix.utf8.count)
        }
        h.stepFrame()
        let origin = try #require(h.window.origin)
        let base = try #require(h.window.selectionState()?.selStart)
        #expect(origin > 0 && origin + Int(base) == prefix.utf8.count)
        #expect(h.imeEdit(.setComposingText(text: "😀helo", newCursorPosition: 1)))
        #expect(h.imeEdit(.finishComposingText))
        #expect(h.imeEdit(.finishComposingText))
        #expect(h.window.origin == origin)
        #expect(h.imeEdit(.setSelection(start: base + 5, end: base + 6)))
        #expect(h.window.selectedText() == "o")
        #expect(h.imeEdit(.commitText("lo ")))
        let sync = h.stepFrame()
        #expect(!sync.restartInput && h.window.origin == origin)
        #expect(h.rt.state.edit.text == prefix + "😀hello ")
        #expect(h.rt.focusedPreedit() == nil)
        #expect(sync.updateSelection?.toArray() == [base + 8, base + 8, -1, -1])
    }

    @Test func originMovesOnlyAfterCrossingTheSelectionMargin() throws {
        let h = Host(String(repeating: "line123456\n", count: 1000), multiline: true)
        h.focus()
        h.rt.update(at: h.tick()) { state, _ in state.edit.setSelection(anchor: 0, focus: 0) }
        h.stepFrame()
        for byte: Int32 in [11, 55, 550, 1650, 3584] {
            #expect(h.imeEdit(.setSelection(start: byte, end: byte)))
            let sync = h.stepFrame()
            #expect(!sync.restartInput && h.window.origin == 0)
        }
        #expect(h.imeEdit(.setSelection(start: 3585, end: 3585)))
        let moved = h.stepFrame()
        #expect(moved.restartInput && moved.updateSelection == nil)
        let origin = try #require(h.window.origin)
        #expect(origin > 0 && h.rt.state.edit.cursor == 3585)
        let back = Int32(3584 - origin)
        #expect(h.imeEdit(.setSelection(start: back, end: back)))
        let stable = h.stepFrame()
        #expect(!stable.restartInput && h.window.origin == origin)
        #expect(h.rt.state.edit.cursor == 3584)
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
