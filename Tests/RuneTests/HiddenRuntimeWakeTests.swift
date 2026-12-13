import Testing
@testable import Rune

@Suite("Input, timers and accessibility while covered")
struct HiddenRuntimeWakeTests {
    private struct State {
        var polls: [Double] = []
        var presses: [Double] = []
        var queueFromPoll = false
        var remaining = 0
        var schedule = false
        var loop = false
    }

    private func runtime(visible: Bool = false) -> Runtime<State> {
        let onKey: (inout State, KeyEvent, inout Tx) -> Bool = { state, event, tx in
            guard event.key == .enter else { return false }
            state.presses.append(tx.clock)
            if state.schedule {
                state.schedule = false
                tx.wakeAfter(0)
                tx.wakeAfter(0.5)
            }
            if state.remaining > 0 || state.loop {
                state.remaining -= 1
                tx.sendKey(event)
            }
            return true
        }
        let rt = Runtime(state: State(), viewport: Vec2(240, 80), onKey: onKey) { state, _ in
            text("\(state.presses.count)").key("count").sizeFull()
        }
        rt.poll = { state, time, tx in
            state.polls.append(time)
            if state.queueFromPoll {
                state.queueFromPoll = false
                tx.sendKey(KeyEvent(key: .enter))
            }
            return false
        }
        // Visibility changes after the first commit wake an installed poll.
        // Start in the requested state so only the app wake drives these tests.
        rt.setLiveVisible(visible)
        _ = rt.frame(at: 0)
        rt.state.polls.removeAll()
        return rt
    }

    @Test func followUpPreservesThePollClockEvenWhenAnotherTimerIsDue() {
        var timer = TimerWake()
        timer.step(.followUp(at: 5))
        #expect(!timer.isAsked)
        #expect(timer.framePolled(due: true) == true)
        #expect(timer.takenPolledAt == 5)
        #expect(timer.framePolled(due: false) == false)
        timer.step(.followUp(at: 7))
        #expect(timer.cancelTimerFrame() == 7)
        #expect(timer.state == .idle)
    }

    @Test func aHiddenPollCanSendKeysAtTheSameClockWithoutSpendingNewTimers() {
        let rt = runtime()
        let initial = rt.commitCount
        #expect(!rt.hiddenWake(at: 1))
        #expect(rt.commitCount == initial && rt.state.polls == [1])
        rt.state.queueFromPoll = true
        rt.state.remaining = 1
        rt.state.schedule = true
        #expect(rt.hiddenWake(at: 2))
        #expect(rt.state.presses == [2, 2])
        #expect(rt.state.polls == [1, 2, 2, 2])
        #expect(!rt.hasPendingInput && rt.commitCount > initial)
        #expect(rt.wakeDeadlines == [2, 2.5])
        #expect(rt.element(byKey: "count")?.text == "2")
        #expect(!rt.hiddenWake(at: 2.25))
        #expect(rt.wakeDeadlines == [2.5])
        rt.setLiveVisible(true)
        _ = rt.frame(at: 2.4)
        #expect(rt.state.presses == [2, 2])
    }

    @Test func perpetualKeyChainStopsAfterFourFollowUpsAndRearms() {
        let rt = runtime()
        rt.state.queueFromPoll = true
        rt.state.loop = true
        #expect(rt.coveredWake(at: 6))
        #expect(rt.state.presses == Array(repeating: 6, count: 5))
        #expect(rt.state.polls == Array(repeating: 6, count: 5))
        #expect(rt.hasPendingInput && rt.pollWakeDeadline() == 6)
        rt.state.loop = false
        #expect(rt.coveredWake(at: 7))
        #expect(rt.state.presses.count == 6 && rt.state.presses.last == 7)
        #expect(!rt.hasPendingInput && rt.pollWakeDeadline() == nil)
    }

    @Test func appPollingCanRearmWithoutBuildingOrPainting() {
        let rt = runtime(visible: true)
        rt.poll = { state, time, tx in
            state.polls.append(time)
            tx.wakeAfter(5)
            return false
        }
        let initial = rt.commitCount
        for t in 1...10 {
            let time = Double(t * 5)
            #expect(rt.appWake(at: time) == false)
            #expect(rt.commitCount == initial)
            #expect(rt.pollWakeDeadline() == time + 5)
        }
        #expect(rt.state.polls.count == 10)
        rt.update { _, _ in }
        #expect(rt.appWake(at: 51) == nil)
        #expect(rt.state.polls.count == 10)
    }

    @Test(arguments: [1, 2, 3, 4])
    func requestedAppFrameReusesThePollOnce(action: Int) {
        let rt = runtime(visible: true)
        rt.poll = { state, time, tx in
            state.polls.append(time)
            switch action {
            case 1: return true
            case 2: tx.sendKey(KeyEvent(key: .space))
            case 3: tx.wakeAfter(0)
            default: tx.setWindowOpacity(0.5)
            }
            return false
        }
        #expect(rt.appWake(at: 2) == true)
        #expect(rt.state.polls == [2])
        _ = rt.frame(at: 2.01)
        #expect(rt.state.polls == [2])
        #expect(!rt.hasPendingInput)
    }

    @Test func activeReaderBuildsStaleContentOnActivationAndFocusButDefersOrdinaryEdits() {
        let rt = Runtime(state: 0, viewport: Vec2(180, 80)) { _, _ in
            el().key("trigger").sizeFull().focusable()
        }
        _ = rt.frame(at: 0)
        rt.setLiveVisible(false)
        let initial = rt.commitCount
        rt.update { n, _ in n += 1 }
        rt.setAccessibilityActive(true)
        rt.coveredWake(at: 1)
        #expect(rt.commitCount == initial + 1)
        rt.update { n, _ in n += 1 }
        rt.setAccessibilityActive(true)
        rt.coveredWake(at: 2)
        #expect(rt.commitCount == initial + 1 && rt.isStale)
        rt.update { _, tx in tx.focusWhenShown("trigger", ring: true) }
        rt.coveredWake(at: 3)
        #expect(rt.focusedKey == "trigger" && rt.commitCount == initial + 2)
        #expect(!rt.isStale)
    }

    @Test func aViewThatReadsReaderActivityUpdatesOncePerTransition() {
        var readings: [Bool] = []
        let rt = Runtime(state: (), viewport: Vec2(120, 80)) { _, cx in
            readings.append(cx.a11yActive())
            return el()
        }
        _ = rt.frame(at: 0)
        rt.setLiveVisible(false)
        var polls = 0
        rt.poll = { _, _, _ in polls += 1; return false }
        for active in [true, true, false, false] {
            rt.setAccessibilityActive(active)
            rt.coveredWake(at: Double(polls + 1))
        }
        #expect(readings == [false, true, false])
        #expect(polls == 4)
    }
}
