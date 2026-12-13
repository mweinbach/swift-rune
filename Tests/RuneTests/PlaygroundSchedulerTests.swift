import Testing
@testable import Rune

@Suite("Playground stage scheduling")
struct PlaygroundSchedulerTests {
    @Test func aLatePollRunsDueStepsInStableOrderBeforeTheHook() {
        let stage = PlaygroundStaged<[String]>()
        var tx = Tx()
        var state: [String] = []
        var keys: [KeyEvent] = []
        stage.queueTrigger(at: 10) { _, play in
            #expect(play.tx.askedMotion && play.now() == 10)
            play.after(0.5) { log, play in
                #expect(play.tx.askedMotion)
                #expect(play.now() == 10.5)
                log.append("first")
                play.after(0.25) { log, step in
                    #expect(step.now() == 10.75)
                    log.append("nested")
                }
            }
            play.after(0.5) { log, _ in log.append("second") }
            play.after(1.0) { log, _ in log.append("future") }
        }
        #expect(!stage.isEmpty && state.isEmpty && !tx.askedMotion)
        _ = stage.poll(at: 10, state: &state, hook: nil, tx: &tx, pressed: &keys)
        #expect(state.isEmpty && tx.askedMotion)
        tx = Tx()
        let result = stage.poll(at: 10.75 - 0.5e-6, state: &state, hook: { log, clock, play in
            #expect(clock == play.now())
            log.append("poll")
            play.after(0) { log, _ in log.append("added") }
            return false
        }, tx: &tx, pressed: &keys)
        #expect(result.changed && tx.askedMotion)
        #expect(state == ["first", "second", "nested", "poll", "added"])
        #expect(abs((result.wakeAfter ?? 0) - 0.2499995) < 1e-10)
        let end = stage.poll(at: 11, state: &state, hook: nil, tx: &tx, pressed: &keys)
        #expect(end.changed && end.wakeAfter == nil)
        #expect(state.last == "future")
    }

    @Test func clearCancelsFutureStepsWithoutRecallingInputOrSpendingItsBudget() {
        let stage = PlaygroundStaged<Int>()
        var tx = Tx()
        var state = 0
        var keys: [KeyEvent] = []
        stage.queueTrigger(at: 0) { _, play in
            play.press(after: 1, .escape)
            play.after(0) { count, _ in count = -1 }
            for _ in 0..<70 { play.press(.space) }
            play.clear()
            play.press(.tab)
            play.after(0) { count, _ in count += 1 }
        }
        #expect(state == 0 && keys.isEmpty)
        _ = stage.poll(at: 0, state: &state, hook: nil, tx: &tx, pressed: &keys)
        #expect(state == 1)
        #expect(stage.isEmpty && keys.count == 71)
        #expect(keys.dropLast().allSatisfy { $0.key == .space })
        #expect(keys.last?.key == .tab)
    }

    @Test func zeroDelayLoopsYieldAfterOneSharedFrameBudget() {
        let stage = PlaygroundStaged<Int>()
        var tx = Tx()
        var state = 0
        var keys: [KeyEvent] = []
        func again(_ value: inout Int, _ play: inout Play<Int>) {
            value += 1
            if value < 100 { play.after(0, again) }
        }
        stage.queueTrigger(at: 0) { _, play in play.after(1, again) }
        _ = stage.poll(at: 0, state: &state, hook: nil, tx: &tx, pressed: &keys)
        let first = stage.poll(at: 1, state: &state, hook: { _, _, play in
            play.after(0) { _, step in step.press(.tab) }
            return false
        }, tx: &tx, pressed: &keys)
        #expect(first.changed && first.wakeAfter == 0)
        #expect(state == 64 && keys.isEmpty)
        let last = stage.poll(at: 1, state: &state, hook: nil, tx: &tx, pressed: &keys)
        #expect(last.changed && last.wakeAfter == nil)
        #expect(state == 100 && keys.map(\.key) == [.tab])
    }

    @Test func replacingOrReplayingAStageDiscardsItsUnpolledTrigger() throws {
        var calls: [String] = []
        let story = Story(path: "Count", { 0 }) { _, _ in el() }
            .trigger("r", "Replay") { value, _ in
                calls.append("reset")
                value += 1
            }
            .trigger("a", "Add") { value, _ in
                calls.append("add")
                value += 10
            }
        let size = Vec2(900, 660)
        let host = Playground<Int>().enabled(true)
            .story(story)
            .trigger("Scene", "r", "Reset") { state, _ in
                calls.append("scene")
                state += 1
            }
        let rt = App<Int>("Queue", size: size, init: { 0 }, view: { _, _ in el() })
            .scene("Scene") { value, _ in value = 20 }
            .playground(host)
            .headlessRuntime(size: size, env: Env(systemDark: false, scale: 1))
        rt.update { _, tx in
            tx.openPlaygroundAt("Count")
            tx.playgroundTrigger("a")
            tx.replayPlayground()
        }
        _ = rt.frame(at: 0)
        #expect(calls.isEmpty)
        #expect(rt.playgroundState(as: Int.self) == 0)
        _ = rt.frame(at: 0)
        #expect(calls == ["reset"])
        #expect(rt.playgroundState(as: Int.self) == 1)
        rt.update { _, tx in
            tx.playgroundTrigger("a")
            tx.openPlaygroundAt("Scene")
        }
        _ = rt.frame(at: 0)
        #expect(calls == ["reset"])
        #expect(rt.playgroundState(as: Int.self) == 20)
        _ = rt.frame(at: 0)
        #expect(calls == ["reset", "scene"])
        #expect(rt.playgroundState(as: Int.self) == 21)
    }

    @Test func idleStoryTriggerUsesTheCurrentFrameClock() throws {
        struct Stamp {
            var now: Double?
            var txClock: Double?
            var due: Double?
        }
        let story = Story(path: "Idle", { Stamp() }) { _, _ in el() }
            .trigger("T", "Stamp") { stamp, play in
                stamp.now = play.now()
                stamp.txClock = play.tx.clock
                play.after(0.25) { stamp, step in stamp.due = step.now() }
            }
        let app = App<Int>("Idle", size: Vec2(900, 660), init: { 0 }, view: { _, _ in el() })
            .playground(PlaygroundHost<Int>().enabled(true).story(story))
        let rt = app.headlessRuntime(size: Vec2(900, 660), env: Env(systemDark: false, scale: 1))
        try rt.openPlayground(at: "Idle")
        _ = rt.frame(at: 2)
        try rt.playgroundTrigger("t")
        let stamp = try #require(rt.playgroundState(as: Stamp.self))
        #expect(stamp.now == 2 && stamp.txClock == 2)
        #expect(stamp.due == nil)
        _ = rt.frame(at: 2.25)
        #expect(rt.playgroundState(as: Stamp.self)?.due == 2.25)
    }
}
