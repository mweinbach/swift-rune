import Testing
@testable import Rune

@Suite("Off-draw desktop input dispatch")
@MainActor
struct ImmediateInputTests {
    struct Model {
        var edit = TextEdit("hello")
        var events = [String]()
        var stamps = [Double?]()
        var polls = [Bool]()
    }

    private func keyboard(_ mode: KeyboardDispatch = .immediate) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(300, 100), pixelScale: 1) { _, _ in
            let editor: El<Model> = textInput(key: "editor", \.edit)
            return editor.size(240, 40)
        }
        rt.sync2921.inputDispatch.configure(keyboard: mode, pointer: .batched, environment: [:])
        rt.globalOnKey = { state, event, tx in
            guard case .text(let text) = event.key else { return false }
            state.events.append(tx.keyRepeat() ? "repeat:" + text : text)
            state.stamps.append(tx.inputTime())
            switch text {
            case "a": tx.sendKey(KeyEvent(key: .text("b")))
            case "spin": tx.sendKey(KeyEvent(key: .text(text)))
            case "copy":
                tx.copy("copied-now")
                tx.setTitle("Updated Title")
                tx.requestUrgentFrame()
                tx.focus("editor")
            default: break
            }
            return true
        }
        rt.onKeyUpCapture = { state, _, _ in state.events.append("up"); return true }
        rt.poll = { state, _, tx in state.polls.append(tx.inputWaiting()); return false }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func modesAndWindowForwarding() {
        var mode = NativeInputDispatch()
        #expect(mode.keyboard == .batched && mode.pointer == .batched)
        mode.configure(keyboard: .batched, pointer: .immediate, environment: [
            "RUNE_KEYBOARD_DISPATCH": " TrUE ", "RUNE_POINTER_DISPATCH": "oFf"
        ])
        #expect(mode.permits(.keyboard))
        #expect(!mode.permits(.pointer) && !mode.permits(.injectedPointer))
        mode.configure(keyboard: .immediate, pointer: .immediate, environment: [
            "RUNE_KEYBOARD_DISPATCH": "sometimes", "RUNE_POINTER_DISPATCH": ""
        ])
        #expect(mode.permits(.keyboard) && mode.permits(.pointer) && mode.permits(.injectedPointer))
        let app = App(title: "Dispatch", size: Vec2(80, 40), state: 0) { _, _ in el() }
            .keyboardDispatch(.immediate).pointerDispatch(.immediate)
        #expect(app.keyboardDispatchMode == .immediate && app.pointerDispatchMode == .immediate)
        let shared = SharedWindowSpec<Int>("child", title: "Child", size: Vec2(1, 1)) { _, _ in el() }
            .keyboardDispatch(.immediate).pointerDispatch(.immediate)
        #expect(shared.keyboardDispatch == .immediate && shared.pointerDispatch == .immediate)
    }

    @Test func batchedLeavesTheQueueForTheDrawable() {
        let rt = keyboard(.batched)
        rt.update(at: 0.1) { _, tx in tx.sendKey(KeyEvent(key: .text("a"))) }
        #expect(!rt.stepImmediateInput(.keyboard, at: 0.2))
        #expect(rt.state.events.isEmpty && rt.hasPendingInput)
        _ = rt.frame(at: 0.3)
        #expect(rt.state.events == ["a", "b"])
        #expect(!rt.hasPendingInput)
    }

    @Test func pressRepeatReleaseAndChainedKeysRunExactlyOnceWithTheSameStamp() throws {
        let rt = keyboard()
        let key = KeyEvent(key: .text("a"))
        rt.hostInput(.keyPress) { _ = rt.keyDown(key, at: 0.001) }
        let stamp = try #require(rt.state.stamps.first ?? nil)
        #expect(!rt.stepImmediateInput(.pointer, at: 0.001))
        #expect(rt.stepImmediateInput(.keyboard, at: 0.001))
        #expect(rt.state.events == ["a", "b"])
        #expect(rt.state.stamps == [stamp, stamp])
        #expect(rt.state.polls.contains(true))
        rt.hostInput(.keyPress) { _ = rt.keyDown(key, isRepeat: true, at: 0.002) }
        #expect(rt.stepImmediateInput(.keyboard, at: 0.002))
        rt.hostInput(.keyRelease) { _ = rt.keyUp(key, at: 0.003) }
        #expect(rt.stepImmediateInput(.keyboard, at: 0.003))
        #expect(!rt.stepImmediateInput(.keyboard, at: 0.004))
        _ = rt.frame(at: 0.01)
        #expect(rt.state.events == ["a", "b", "repeat:a", "b", "up"])
    }

    @Test func shellClipboardAndIMEArePublishedBeforePresentation() {
        let rt = keyboard()
        let memory = Clipboard.memory()
        rt.useClipboard(memory)
        #expect(rt.imeArea == nil)
        rt.update(at: 0.001) { _, tx in tx.sendKey(KeyEvent(key: .text("copy"))) }
        let before = rt.t
        #expect(rt.stepImmediateInput(.keyboard, at: 0.002))
        #expect(rt.t == before)
        #expect(rt.windowTitle == "Updated Title")
        #expect(memory.readRich().content.text == "copied-now")
        #expect(rt.takeUrgentFrame() && !rt.takeUrgentFrame())
        #expect(rt.imeArea != nil)
        #expect(!rt.hasPendingInput)
    }

    @Test func selfRequeueIsBoundedAndContinuationIsScheduled() {
        let rt = keyboard()
        rt.hostInput(.keyPress) { _ = rt.keyDown(KeyEvent(key: .text("spin")), at: 0.01) }
        #expect(rt.stepImmediateInput(.keyboard, at: 0.01))
        #expect(rt.state.events.count == 1 + requestedPollMaxRounds)
        #expect(rt.hasPendingInput && rt.inputPollCapped)
        #expect(rt.nextWakeDeadline(after: 0.01) != nil)
    }

    @Test func pointerAndTouchDrainFollowupsWithoutMovingTheAnimationClock() {
        for touch in [false, true] {
            let rt = Runtime(state: Model(), viewport: Vec2(120, 80), pixelScale: 1) { _, _ in
                el().size(120, 80).onClick { state, tx in
                    state.events.append("click")
                    tx.sendKey(KeyEvent(key: .text("done")))
                }
            }
            rt.globalOnKey = { state, _, _ in state.events.append("follow-up"); return true }
            rt.sync2921.inputDispatch.configure(keyboard: .batched, pointer: .immediate, environment: [:])
            _ = rt.frame(at: 0)
            let point = Vec2(18, 22)
            rt.hostInput(.pointer) {
                if touch { rt.touchDown(id: 1, at: point, time: 0.01) }
                else { rt.pointerDown(at: point, at: 0.01) }
            }
            _ = rt.stepImmediateInput(.pointer, at: 0.01)
            let before = rt.t
            rt.hostInput(.pointer) {
                if touch { rt.touchUp(id: 1, at: point, time: 0.02) }
                else { rt.pointerUp(at: point, at: 0.02) }
            }
            #expect(rt.stepImmediateInput(.pointer, at: 0.02))
            #expect(rt.t == before)
            #expect(rt.state.events == ["click", "follow-up"])
            #expect(!rt.pointerCaptured)
            _ = rt.frame(at: 0.05)
            #expect(rt.state.events == ["click", "follow-up"])
        }
    }

    @Test func runningMotionKeepsItsHostIntervalAfterZeroAdvance() {
        let rt = keyboard()
        rt.isAnimating = true
        rt.update(at: 0.2) { _, tx in tx.sendKey(KeyEvent(key: .text("plain"))) }
        let before = rt.cxSettings.scaledTime(at: 0.25)
        let clock = FrameClock(start: 0)
        #expect(rt.stepImmediateInput(.keyboard, at: 0.25, compositing: true, clock: clock))
        #expect(rt.cxSettings.scaledTime(at: 0.25) == before)
        #expect(clock.lastTarget == 0)
    }

    #if !os(iOS) && !os(WASI)
    @Test func shortestNonzeroHoldWinsAndNewInputReleases() {
        let rt = keyboard()
        rt.update(at: 1) { _, tx in
            tx.holdFrame(maxSeconds: 7)
            tx.holdFrame(.milliseconds(150))
            tx.holdFrame(.zero)
            tx.holdFrame(maxSeconds: .nan)
        }
        rt.update(at: 1) { _, tx in tx.holdFrame(maxSeconds: 0.5) }
        #expect(rt.takeHoldFrame() == 0.15)
        rt.update(at: 1) { _, tx in tx.holdFrame(maxSeconds: 3) }
        #expect(rt.armInputHold(canHold: true, at: 10))
        #expect(rt.inputHoldRemaining(at: 10.75) == 0.25)
        #expect(rt.inputHoldRemaining(at: 11) == nil)
        rt.update(at: 1) { _, tx in tx.holdFrame(maxSeconds: 0.125) }
        #expect(rt.armInputHold(canHold: true, at: 11))
        rt.beginNativeInput()
        #expect(rt.inputHoldRemaining(at: 11.01) == nil)
        rt.update(at: 1) { _, tx in tx.holdFrame(maxSeconds: 0.25) }
        #expect(!rt.armInputHold(canHold: false, at: 12))
        #expect(rt.takeHoldFrame() == nil)
    }
    #endif
}
