// crates/rune/src/runtime/input/press_repeat_tests.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Held drag repeats, selector rechecks and capture ownership")
struct HeldDragRecheckTests {
    private struct Sample: Equatable {
        var phase: DragPhase
        var repeated: Bool
        var localY: Float
        var cancelled: Bool
        var escaped: Bool
        var data: Float
        var mods: Mods
        var button: PointerButton

        init(_ d: Drag, _ tx: Tx) {
            phase = d.phase
            repeated = tx.dragRepeat()
            localY = d.local.y
            cancelled = d.isCancelled
            escaped = d.isEscaped
            data = d.data
            mods = d.pressMods()
            button = tx.button
        }
    }

    private struct State {
        var samples: [Sample] = []
        var height: Float = 0
        var present = true
        var count = 0
        var polls: [Bool] = []
    }

    private let dt = 1.0 / 60

    @Test func aDueRepeatIsInputWhileThePointerStaysStill() {
        let rt = Runtime(state: State(), viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            el().key("handle").size(60, 40).onDrag { state, sample, tx in
                state.samples.append(Sample(sample, tx))
                if sample.phase == .down { tx.dragRepeatAfter(.milliseconds(500)) }
                tx.liveOnly()
            }
        }
        rt.checkLiveOnly(false)
        rt.poll = { state, _, tx in state.polls.append(tx.inputWaiting()); return false }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(20, 15), at: 0)
        _ = rt.frame(at: dt)
        rt.state.polls.removeAll()
        _ = rt.frame(at: 0.40)
        #expect(rt.state.polls.first == false)
        rt.state.polls.removeAll()
        _ = rt.frame(at: 0.50)
        #expect(rt.state.polls.first == true)
        #expect(rt.state.samples.last?.repeated == true)
        rt.state.polls.removeAll()
        _ = rt.frame(at: 0.60)
        #expect(rt.state.polls.first == false)
    }

    @Test func nextFrameRepeatsStayLiveOnlyAndLeaveNoTimerBehind() {
        let rt = Runtime(state: State(), viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            el().key("arrow").size(60, 40).onDrag { state, d, tx in
                state.samples.append(Sample(d, tx))
                tx.liveOnly()
                if d.phase == .down || tx.dragRepeat() { tx.dragRepeatNextFrame() }
            }
        }
        rt.checkLiveOnly(false)
        _ = rt.frame(at: 0)
        let commits = rt.commitCount
        rt.pointerDown(at: Vec2(20, 15), at: 0)
        _ = rt.frame(at: dt)
        #expect(rt.state.samples.map(\.phase) == [.down])
        #expect(!rt.rests() && rt.nextWakeDeadline(after: dt) != nil)
        #expect(rt.wakeDeadlines.isEmpty)
        for tick in 2...5 {
            _ = rt.frame(at: Double(tick) * dt)
            #expect(rt.state.samples.count == tick)
            #expect(rt.state.samples.last?.phase == .move)
            #expect(rt.state.samples.last?.repeated == true)
            #expect(rt.state.samples.last?.localY == 15)
        }
        #expect(rt.wakeDeadlines.isEmpty && rt.commitCount == commits)
        rt.pointerUp(at: Vec2(20, 15), at: 5 * dt)
        #expect(rt.nextWakeDeadline(after: 5 * dt) == nil)
        for tick in 6...10 { _ = rt.frame(at: Double(tick) * dt) }
        #expect(rt.state.samples.count == 6 && rt.state.samples.last?.phase == .up)
        #expect(rt.rests())
    }

    @Test func releaseAlsoCancelsALongerDeadline() {
        let rt = Runtime(state: (), viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            el().key("button").size(60, 40).onDrag { _, d, tx in
                if d.phase == .down { tx.dragRepeatAfter(.milliseconds(500)) }
            }
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(10, 10), at: 0)
        _ = rt.frame(at: dt)
        #expect(rt.nextWakeDeadline(after: dt) == 0.5 && rt.wakeDeadlines.isEmpty)
        rt.pointerUp(at: Vec2(10, 10), at: dt)
        #expect(rt.nextWakeDeadline(after: dt) == nil)
        _ = rt.frame(at: 2 * dt)
        #expect(rt.rests())
    }

    @Test(arguments: ["escape", "blur", "cancel", "unmount"])
    func cancellationRetiresTheRepeatAndDeliversOneTerminalSample(_ via: String) {
        let rt = Runtime(state: State(), viewport: Vec2(120, 120), pixelScale: 1) { state, _ in
            var root: El<State> = col().sizeFull()
            if state.present {
                root = root.child(el().key("knob").size(60, 40).onDrag { state, d, tx in
                    state.samples.append(Sample(d, tx))
                    if d.phase == .down || tx.dragRepeat() {
                        tx.dragRepeatNextFrame()
                        if via == "cancel" { tx.cancelPointer() }
                    }
                })
            }
            return root
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(10, 10), at: 0)
        _ = rt.frame(at: dt)
        switch via {
        case "escape": _ = rt.physicalInput(.key(key: .escape, mods: .none, pressed: true, repeat: false), at: dt)
        case "blur": rt.windowFocus(false, at: dt)
        case "cancel": #expect(rt.state.samples.map(\.phase) == [.down, .up])
        default:
            rt.update { state, _ in state.present = false }
            _ = rt.frame(at: 2 * dt)
        }
        #expect(rt.nextWakeDeadline(after: 2 * dt) == nil)
        _ = rt.frame(at: 3 * dt)
        #expect(rt.state.samples.last?.phase == .up)
        #expect(rt.state.samples.last?.repeated == false && rt.state.samples.last?.cancelled == true)
        #expect(rt.state.samples.last?.escaped == (via == "escape"))
        let count = rt.state.samples.count
        for tick in 4...8 { _ = rt.frame(at: Double(tick) * dt) }
        #expect(rt.state.samples.count == count && rt.rests())
    }

    @Test func updateIfMatchesOnlyTheHeldControlAndCarriesPressState() throws {
        let rt = Runtime(state: State(), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(el().key("pane").size(100, 80).child(
                    el().key("track").size(100, 80).pointerButtons([.primary, .secondary])
                        .onDragMut { state, d, tx in
                            if d.phase == .down { d.data = 42 }
                            state.samples.append(Sample(d, tx))
                        }))
                .child(el().key("plain").size(100, 40).onClick { state, _ in state.count += 1 })
        }
        _ = rt.frame(at: 0)
        func check(_ selector: String) -> Bool {
            rt.updateIf { _, tx in tx.recheckHeldDrag(selector); return false }
        }
        #expect(!check("track"))
        #expect(rt.nextWakeDeadline(after: 0) == nil)
        rt.pointerDown(at: Vec2(20, 95), at: 0)
        _ = rt.frame(at: dt)
        #expect(!check("plain"))
        #expect(rt.nextWakeDeadline(after: dt) == nil)
        rt.pointerUp(at: Vec2(20, 95), at: dt)
        _ = rt.frame(at: 2 * dt)
        let shift = Mods(shift: true)
        rt.pointerDown(at: Vec2(20, 30), mods: shift, at: 2 * dt)
        _ = rt.physicalInput(.modifiers(.none), at: 2 * dt)
        _ = rt.frame(at: 3 * dt)
        #expect(!check("other"))
        #expect(rt.nextWakeDeadline(after: 3 * dt) == nil)
        #expect(check("pane/track"))
        #expect(rt.nextWakeDeadline(after: 3 * dt) != nil && !rt.rests())
        _ = rt.frame(at: 4 * dt)
        let primary = try #require(rt.state.samples.last)
        #expect(primary.phase == .move && primary.repeated && primary.data == 42)
        #expect(primary.mods == shift && primary.button == .primary)
        #expect(rt.nextWakeDeadline(after: 4 * dt) == nil && rt.rests())
        rt.pointerUp(at: Vec2(20, 30), at: 4 * dt)
        _ = rt.frame(at: 5 * dt)
        rt.secondaryDown(at: Vec2(20, 30), at: 5 * dt)
        _ = rt.frame(at: 6 * dt)
        #expect(check("track"))
        _ = rt.frame(at: 7 * dt)
        let secondary = try #require(rt.state.samples.last)
        #expect(secondary.phase == .move && secondary.repeated && secondary.data == 42)
        #expect(secondary.mods == .none && secondary.button == .secondary)
        rt.secondaryUp(at: Vec2(20, 30), at: 7 * dt)
        _ = rt.frame(at: 8 * dt)
        #expect(rt.nextWakeDeadline(after: 8 * dt) == nil && rt.rests())
    }

    @Test func recheckWaitsForNewLayoutAndKeepsThePressAcrossAnUnkeyedSiblingShift() throws {
        let rt = Runtime(state: State(), viewport: Vec2(200, 300), pixelScale: 1) { state, _ in
            var root: El<State> = col().sizeFull()
            if state.height > 0 { root = root.child(el().h(state.height)) }
            return root.child(col().child(el().key("track").size(100, 120).onDrag { state, d, tx in
                if d.phase == .move && tx.dragRepeat() { state.samples.append(Sample(d, tx)) }
            }))
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(20, 90), at: 0)
        _ = rt.frame(at: dt)
        let original = try #require(rt.pressedPath)
        rt.update { state, tx in
            state.height = 40
            tx.instant()
            tx.recheckHeldDrag("track")
        }
        _ = rt.frame(at: 2 * dt)
        #expect(rt.state.samples.isEmpty)
        #expect(rt.pressedPath != original && rt.pressedPath != nil)
        #expect(rt.nextWakeDeadline(after: 2 * dt) != nil)
        _ = rt.frame(at: 3 * dt)
        #expect(rt.state.samples.map(\.localY) == [50])
        #expect(rt.nextWakeDeadline(after: 3 * dt) == nil && rt.rests())
        rt.update { state, tx in
            state.height = 60
            tx.recheckHeldDrag("track")
        }
        _ = rt.frame(at: 4 * dt)
        #expect(rt.nextWakeDeadline(after: 4 * dt) != nil)
        rt.pointerUp(at: Vec2(20, 90), at: 4 * dt)
        #expect(rt.nextWakeDeadline(after: 4 * dt) == nil)
        _ = rt.frame(at: 5 * dt)
        #expect(rt.state.samples.map(\.localY) == [50])
    }

    @Test func layoutObserverPreemptsTheLongerRepeat() {
        let rt = Runtime(state: State(height: 50), viewport: Vec2(200, 200), pixelScale: 1) { state, _ in
            col().sizeFull().child(el().key("content").size(100, state.height).onLayoutTx { _, _, tx in
                tx.recheckHeldDrag("track")
            }).child(el().key("track").size(100, 60).onDrag { state, d, tx in
                if d.phase == .down {
                    tx.dragRepeatAfter(.milliseconds(500))
                } else if tx.dragRepeat() {
                    state.count += 1
                }
            })
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: dt)
        rt.pointerDown(at: Vec2(20, 70), at: dt)
        _ = rt.frame(at: 2 * dt)
        #expect(rt.state.count == 0)
        rt.update { state, tx in state.height = 80; tx.instant() }
        for tick in 3...5 { _ = rt.frame(at: Double(tick) * dt) }
        #expect(rt.state.count == 1)
        _ = rt.frame(at: 0.6)
        #expect(rt.state.count == 1 && rt.rests())
    }

    @Test func mergingRequestsAndRebindingAnArmedRepeatPreserveOrderAndDeadline() {
        var a = Tx(), b = Tx()
        a.recheckHeldDrag("a")
        b.recheckHeldDrag("b")
        b.recheckHeldDrag("c")
        a.merge(b)
        #expect(a.heldDragRechecks == ["a", "b", "c"])
        var machine = PressRepeatMachine()
        _ = machine.step(.arm(path: "old", due: 2.5))
        let attempt = machine.attempt
        machine.rebind(from: "other", to: "wrong")
        machine.rebind(from: "old", to: "new")
        #expect(machine.deadline == 2.5 && machine.attempt == attempt)
        if let attempt {
            #expect(machine.step(.due(attempt: attempt, now: 3)) == [.fire("new")])
        }
    }
}
