import Testing
@testable import Rune

@Suite("iOS edit menu, selection handles and history gestures")
struct IOSSelectionHostTests {
    private func range(_ rect: SIMD4<Float> = SIMD4(40, 80, 140, 100), revision: UInt64 = 1) -> TouchSelectionSnapshot {
        TouchSelectionSnapshot(kind: .fieldRange,
            start: .init(x: 40, top: 80, bottom: 100, visible: true),
            end: .init(x: 140, top: 80, bottom: 100, visible: true), contentRect: rect,
            editable: true, canCopy: true, canSelectAll: true, revision: revision)
    }

    @Test func menuUsesTheVisibleBoxAndTheOriginAndSizeCaretFallback() {
        let viewport = Vec2(390, 844)
        let first = IOSEditMenuAnchor(snapshot: range(), caret: .zero, viewport: viewport)
        #expect(first.rect == SIMD4(40, 80, 100, 20))
        #expect(first.source == Vec2(90, 80))
        let clipped = IOSEditMenuAnchor(snapshot: range(SIMD4(-20, -10, 500, 30)), caret: .zero, viewport: viewport)
        #expect(clipped.rect == SIMD4(0, 0, 390, 30))
        #expect(clipped.source == Vec2(195, 0))
        let fallback = IOSEditMenuAnchor(snapshot: nil, caret: SIMD4(60, 120, 2, 20), viewport: viewport)
        #expect(fallback.rect == SIMD4(60, 120, 2, 20))
        #expect(fallback.source == Vec2(61, 120))
        let invalid = IOSEditMenuAnchor(snapshot: nil, caret: SIMD4(.nan, -.infinity, 0, -1), viewport: .zero)
        #expect(invalid.rect == SIMD4(0, 0, 2, 18))
    }

    @Test func popupCommandsAndDismissalResolveExactlyOnce() {
        let popup = PopupMenu().item("cut", "Cut", enabled: false).item("copy", "Copy")
            .item("paste", "Paste").item("select-all", "Select All")
        let mask = IOSEditMenuActions.fromPopup(popup, canSelectAll: true)
        #expect(mask.ordered == [.copy, .paste, .selectAll])
        #expect(IOSEditMenuActions.fromPopup(popup, canSelectAll: false).ordered == [.copy, .paste])
        let context = IOSEditContext(focusedInput: true, hasSelection: true, nonEmpty: true,
                                     hasPasteTarget: true, canUndo: true, canRedo: true)
        #expect(IOSEditMenuActions.live(context, history: true).ordered ==
                [.cut, .copy, .paste, .selectAll, .undo, .redo])
        func presentation(_ top: Float, _ actions: IOSEditMenuActions) -> IOSEditMenu.Presentation {
            let anchor = IOSEditMenuAnchor(snapshot: nil, caret: SIMD4(40, top, 100, 20), viewport: Vec2(390, 844))
            return .init(anchor: anchor, actions: actions)
        }
        var menu = IOSEditMenu()
        let shown = presentation(80, mask), moved = presentation(85, mask)
        #expect(menu.step(.show(shown, pendingPopup: true)).array == [.present(shown)])
        #expect(menu.step(.sync(presentation(81, mask))).isEmpty)
        #expect(menu.step(.sync(moved)).array == [.move(moved)])
        #expect(menu.step(.picked(.selectAll)).array == [.resolvePopup("select-all")])
        #expect(menu.step(.dismissed).isEmpty)
        #expect(menu.step(.show(shown, pendingPopup: true)).array == [.present(shown)])
        #expect(menu.step(.hide).array == [.resolvePopup(nil), .dismiss])
        #expect(menu.step(.show(presentation(80, []), pendingPopup: true)).array == [.resolvePopup(nil)])
        #expect(menu.step(.toggle(shown)).array == [.present(shown)])
        #expect(menu.step(.toggle(shown)).array == [.dismiss])
        _ = menu.step(.show(shown, pendingPopup: true))
        #expect(menu.step(.picked(.undo)).array == [.resolvePopup(nil), .perform(.undo)])
    }

    @Test func handlesTrackOneFingerAndLoupeAndCancelWhenContentsDisappear() {
        var field = IOSFieldTouch()
        let snap = range()
        #expect(IOSFieldTouch.hitTest(snap, at: Vec2(40, 53)) == .start)
        #expect(IOSFieldTouch.hitTest(snap, at: Vec2(40, 52)) == nil)
        #expect(IOSFieldTouch.hitTest(snap, at: Vec2(140, 127)) == .end)
        #expect(IOSFieldTouch.hitTest(snap, at: Vec2(.infinity, 75)) == nil)
        let sync = field.step(.sync(snap)).array
        #expect(sync == [.update(field.pose), .requestMenu])
        let start = field.step(.began(7, Vec2(140, 103))).array
        #expect(start == [.hideMenu, .grab(.end, Vec2(140, 103)), .update(field.pose)])
        #expect(field.claims(7) && !field.claims(8))
        #expect(field.step(.moved(8, .zero)).isEmpty)
        #expect(field.step(.moved(7, Vec2(.nan, 80))).isEmpty)
        let move = field.step(.moved(7, Vec2(172, 105))).array
        #expect(move == [.drag(Vec2(172, 105)), .update(field.pose)])
        #expect(field.pose.loupe == Vec2(172, 105))
        let release = field.step(.ended(7, Vec2(180, 105))).array
        #expect(release == [.drag(Vec2(180, 105)), .release, .update(field.pose), .requestMenu])
        #expect(!field.isManipulating && field.pose.loupe == nil)
        _ = field.step(.began(4, Vec2(40, 80)))
        #expect(field.step(.sync(nil)).array == [.release, .hideMenu, .update(IOSHandleOverlayPose())])
        #expect(!field.claims(4))
    }

    @Test func keyboardTrackpadMovesRelativeToTheOriginalCaret() {
        var field = IOSFieldTouch()
        _ = field.step(.beginFloating(Vec2(300, 400), caret: SIMD4(10, 20, 2, 22)))
        #expect(field.pose.loupe == Vec2(11, 31))
        let move = field.step(.updateFloating(Vec2(340, 395))).array
        #expect(move == [.moveFloating(Vec2(51, 26)), .update(field.pose)])
        #expect(field.step(.updateFloating(Vec2(.nan, 395))).isEmpty)
        _ = field.step(.updateFloating(Vec2(301, 403)))
        #expect(field.pose.loupe == Vec2(12, 34))
        #expect(field.step(.cancelAll).array == [.hideMenu, .update(IOSHandleOverlayPose())])
        #expect(field.step(.updateFloating(.zero)).isEmpty)
    }

    @Test func shakeChecksSubtypeHistoryCooldownAndPresentation() {
        var undo = IOSUndoGesture()
        #expect(undo.step(.motionEnded(subtype: 2, now: 1, undo: true, redo: false)).isEmpty)
        #expect(undo.step(.motionEnded(subtype: 1, now: 1, undo: false, redo: false)).isEmpty)
        #expect(undo.step(.motionEnded(subtype: 1, now: 2, undo: true, redo: false)).array ==
                [.presentShake(undo: true, redo: false)])
        #expect(undo.step(.motionEnded(subtype: 1, now: 3, undo: true, redo: false)).isEmpty)
        #expect(undo.step(.shakeResolved(.redo)).isEmpty)
        #expect(undo.step(.motionEnded(subtype: 1, now: 2.4, undo: true, redo: false)).isEmpty)
        _ = undo.step(.motionEnded(subtype: 1, now: 2.5, undo: false, redo: true))
        #expect(undo.step(.shakeResolved(.redo)).array == [.perform(.redo)])
        _ = undo.step(.motionEnded(subtype: 1, now: 3, undo: true, redo: true))
        #expect(undo.step(.cancelAll).array == [.dismissShake])
        #expect(undo.step(.shakeResolved(.undo)).isEmpty)
    }

    @Test func threeFingerSwipesFireOnceAndTapHasMovementAndDurationLimits() {
        var undo = IOSUndoGesture()
        func move(_ phase: TouchPhase, dx: Float = 0, dy: Float = 0, at time: Double) -> [IOSUndoGesture.Effect] {
            (1...3).flatMap { n in
                undo.step(.touch(UInt64(n), phase, Vec2(Float(n) * 30 + dx, 200 + dy), time)).array
            }
        }
        for delta: Float in [-60, 60] {
            #expect(move(.started, at: 0) == [.claimTouches])
            #expect(move(.moved, dx: delta, at: 0.1) == [.perform(delta < 0 ? .undo : .redo)])
            #expect(move(.moved, dx: delta * 2, at: 0.2).isEmpty)
            #expect(move(.ended, dx: delta, at: 0.3).isEmpty)
            #expect(!undo.claimsTouches)
        }
        _ = move(.started, at: 1)
        #expect(move(.ended, at: 1.1) == [.toggleMenu])
        _ = move(.started, at: 1.2)
        #expect(move(.ended, at: 1.3) == [.perform(.undo)])
        _ = move(.started, at: 2)
        #expect(move(.ended, at: 2.4).isEmpty)
        _ = move(.started, at: 3)
        #expect(move(.moved, dy: 25, at: 3.1).isEmpty)
        #expect(move(.ended, at: 3.2).isEmpty)
        _ = move(.started, at: 4)
        _ = undo.step(.touch(4, .started, .zero, 4))
        #expect(move(.moved, dx: -88, at: 4.1).isEmpty)
        _ = move(.ended, at: 4.2)
        #expect(undo.claimsTouches)
        _ = undo.step(.touch(4, .cancelled, .zero, 4.3))
        #expect(!undo.claimsTouches)
    }

    private struct Editor {
        var note = TextEdit("hello world today")
        var secure = false
        var readOnly = false
    }

    @MainActor
    private func editor() -> Runtime<Editor> {
        let rt = Runtime(state: Editor(), viewport: Vec2(320, 150), pixelScale: 2) { state, _ in
            var field: El<Editor> = textInput(key: "note", \Editor.note).size(280, 44)
            if state.secure { field = field.secure() }
            if state.readOnly { field = field.readOnly() }
            return col().sizeFull().child(field)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @MainActor @Test func longPressSelectionAndHandleDragResolveThePendingTextMenu() throws {
        let rt = editor()
        let driver = IOSSelectionDriver(runtime: rt)
        let point = Vec2(12, 11)
        #expect(!driver.routeTouch(id: 1, phase: .started, point: point, at: 0))
        rt.touchDown(id: 1, at: point, time: 0)
        _ = rt.frame(at: 0.55)
        driver.synchronize(at: 0.55)
        _ = driver.routeTouch(id: 1, phase: .ended, point: point, at: 0.6)
        rt.touchUp(id: 1, at: point, time: 0.6)
        _ = rt.frame(at: 0.6)
        driver.synchronize(at: 0.6)
        #expect(rt.state.note.selectedText == "hello")
        let display = driver.takeChanges()
        let end = try #require(display.overlay?.end)
        guard case .present(let menu) = display.menu else {
            Issue.record("The native edit menu did not open after a long press")
            return
        }
        #expect(menu.actions.contains(.copy) && menu.actions.contains(.cut))
        #expect(driver.routeTouch(id: 2, phase: .started, point: Vec2(end.x, end.bottom), at: 0.7))
        let hold = driver.takeChanges()
        #expect(hold.menu == .dismiss && !rt.hasPopup)
        #expect(driver.routeTouch(id: 2, phase: .moved, point: Vec2(220, 11), at: 0.8))
        #expect(rt.state.note.selectedText.count > 5)
        #expect(driver.routeTouch(id: 2, phase: .ended, point: Vec2(220, 11), at: 0.9))
        guard case .present = driver.takeChanges().menu else {
            Issue.record("The edit menu did not reopen after a range handle was released")
            return
        }
        driver.picked(.copy, at: 1)
        #expect(rt.clipboard.text == rt.state.note.selectedText)
        #expect(!rt.hasPopup)
    }

    @MainActor @Test func historyAndFloatingCursorRespectReadOnlyAndSecureEditors() {
        let rt = editor()
        let driver = IOSSelectionDriver(runtime: rt)
        rt.update { state, tx in
            state.note.setCaret(0)
            tx.focus("note")
        }
        _ = rt.frame(at: 0.1)
        #expect(!IOSEditActions.canPerform(.undo, in: rt))
        #expect(rt.keyDown(KeyEvent(key: .text("new ")), at: 0.2))
        _ = rt.frame(at: 0.25)
        #expect(IOSEditActions.canPerform(.undo, in: rt))
        driver.motionEnded(subtype: 1, at: 0.3)
        #expect(driver.takeChanges().shake == .present(undo: true, redo: false))
        driver.resolveShake(.undo, at: 0.4)
        #expect(rt.state.note.text == "hello world today")
        #expect(IOSEditActions.perform(.redo, in: rt, at: 0.5))
        #expect(rt.state.note.text == "new hello world today")
        _ = rt.frame(at: 0.6)
        driver.beginFloating(Vec2(33, 41), at: 0.7)
        driver.updateFloating(Vec2(333, 41), at: 0.8)
        driver.endFloating(at: 0.9)
        #expect(rt.state.note.cursor == rt.state.note.text.utf8.count)
        rt.update { state, _ in state.readOnly = true }
        _ = rt.frame(at: 1)
        #expect(!IOSEditActions.perform(.undo, in: rt, at: 1.1))
        rt.update { state, _ in state.secure = true; state.readOnly = false }
        _ = rt.frame(at: 1.2)
        #expect(!IOSEditActions.canPerform(.undo, in: rt))
        #expect(!IOSEditActions.perform(.undo, in: rt, at: 1.3))
    }
}
