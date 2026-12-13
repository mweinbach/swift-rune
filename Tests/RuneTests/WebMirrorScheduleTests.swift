import Testing
import RuneMotion
@testable import Rune

@Suite("Web accessibility scheduling and retained mirror inputs")
struct WebMirrorScheduleTests {
    private final class Scheduler {
        var attempts = Seq()
        var state = WebA11yScheduleState.clean
        func send(_ event: WebA11yScheduleEvent) -> [WebA11yScheduleEffect] {
            WebA11yScheduler.step(seq: &attempts, state: &state, event: event).array
        }
        func frame(_ now: Double, scroll: Bool = false, commit: Bool = false) -> [WebA11yScheduleEffect] {
            send(.frame(now: now, document: false, dirty: true, scrolling: scroll, nonVirtualCommit: commit))
        }
    }

    @Test func deadlineSurvivesScrollIdleHandoffsAndStaleAttempts() {
        let host = Scheduler()
        guard case let .scheduleSettle(first, _) = host.frame(0, scroll: true).first,
              case let .scheduleIdle(idle, _) = host.send(.settleDue(attempt: first, now: 0.16, scrolling: false)).first,
              case let .scheduleSettle(next, _) = host.frame(0.20, scroll: true).first else {
            Issue.record("Expected settle, idle, then a new scroll attempt")
            return
        }
        #expect(host.send(.idleDue(attempt: idle, now: 0.21, scrolling: false)).isEmpty)
        #expect(host.send(.settleDue(attempt: first, now: 0.22, scrolling: false)).isEmpty)
        #expect(host.frame(0.29, scroll: true).isEmpty)
        guard case .scheduleSettle(let last, let delay) =
                host.send(.settleDue(attempt: next, now: 0.36, scrolling: false)).first else {
            Issue.record("The first timer must rearm for the extended deadline")
            return
        }
        #expect(abs(delay - 0.08) < 0.00001)
        guard case .scheduleIdle(let late, _) = host.send(.settleDue(attempt: last, now: 0.45, scrolling: false)).first,
              case .scheduleSettle(let timer, _) = host.frame(0.55, scroll: true).first,
              case .scheduleSettle(let capped, let remaining) =
                host.send(.settleDue(attempt: timer, now: 0.70, scrolling: true)).first else {
            Issue.record("The second burst must share the original deadline")
            return
        }
        #expect(abs(remaining - 0.05) < 0.00001)
        #expect(host.send(.idleDue(attempt: late, now: 0.71, scrolling: true)).isEmpty)
        guard case .scheduleIdle(let forced, _) = host.send(.settleDue(attempt: capped, now: 0.75, scrolling: true)).first else {
            Issue.record("The cap must force an idle pull")
            return
        }
        #expect(host.frame(0.76, scroll: true).isEmpty)
        #expect(host.send(.idleDue(attempt: forced, now: 0.77, scrolling: true)) == [.flushNow])
        #expect(host.send(.idleDue(attempt: forced, now: 0.78, scrolling: true)).isEmpty)
    }

    @Test func streamingCommitsCoalesceAndDemandWins() {
        let host = Scheduler()
        guard case .scheduleIdle(let startup, let timeout) = host.frame(1).first else {
            Issue.record("An initial app mirror should build off the display frame")
            return
        }
        #expect(timeout == 0.25)
        #expect(host.send(.idleDue(attempt: startup, now: 1.01, scrolling: false)) == [.flushNow])
        guard case .scheduleSettle(let timer, let wait) = host.frame(1.02, commit: true).first else {
            Issue.record("A commit within the cooldown must schedule one timer")
            return
        }
        #expect(abs(wait - 0.24) < 0.00001)
        for i in 3...25 {
            #expect(host.frame(1 + Double(i) / 100, commit: true).isEmpty)
        }
        guard case .scheduleIdle(let idle, _) = host.send(.settleDue(attempt: timer, now: 1.26, scrolling: false)).first else {
            Issue.record("The timer should schedule one idle flush")
            return
        }
        #expect(host.send(.consumerDemand) == [.cancelTimers, .flushNow])
        #expect(host.send(.idleDue(attempt: idle, now: 1.28, scrolling: false)).isEmpty)
        #expect(host.send(.frame(now: 1.29, document: true, dirty: true, scrolling: true, nonVirtualCommit: true)) == [.flushNow])
    }

    @Test func visualLoopsDoNotRebuildTheMirror() throws {
        let rt = Runtime(state: (), viewport: Vec2(390, 400)) { _, _ in
            col().sizeFull()
                .child(text("Working").key("status").looping(.opacity(period: 1, low: 0.3, high: 1)))
                .child(el().key("spinner").size(16, 16).looping(.rotation(period: 1)))
        }
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        _ = rt.frame(at: 0)
        #expect(mirror.deferredPull(rt, at: 0) == -2)
        #expect(mirror.scheduledPull(rt, at: 0.01) == 0)
        _ = try #require(mirror.update(rt))
        for i in 1...60 {
            let now = Double(i) / 60
            _ = rt.frame(at: now)
            #expect(!WebMirrorInputs.spatialMotion(rt))
            #expect(mirror.deferredPull(rt, at: now) == -4)
        }
        #expect(rt.isAnimating)
        #expect(mirror.update(rt) == nil)
    }

    @Test func spatialLoopFollowsMotionAndPublishesSettledPose() throws {
        let rt = Runtime(state: false, viewport: Vec2(390, 400)) { stopped, _ in
            let label: El<Bool> = text("Moving").key("slider").size(100, 24)
            let motion = LoopSpec.slide(period: 1, from: .zero, to: Vec2(1, 0)).easing(.linear)
            return col().sizeFull().child(stopped ? label : label.looping(motion))
        }
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        _ = rt.frame(at: 0)
        _ = try #require(mirror.update(rt))
        _ = rt.frame(at: 0.05)
        #expect(WebMirrorInputs.spatialMotion(rt))
        #expect(mirror.deferredPull(rt) == -4)
        _ = rt.frame(at: 0.15)
        #expect(mirror.deferredPull(rt) == -2)
        #expect(mirror.scheduledPull(rt, at: 0.16) == 0)
        _ = try #require(mirror.update(rt))
        rt.update { state, _ in state = true }
        _ = rt.frame(at: 1.5)
        _ = rt.frame(at: 2)
        #expect(!WebMirrorInputs.spatialMotion(rt))
        _ = try #require(mirror.update(rt))
        #expect(mirror.update(rt) == nil)
    }

    @Test func scrollDigestPreservesWideOffsetsAndIgnoresInsertionOrder() {
        let rt = Runtime(state: (), viewport: Vec2(100, 100)) { _, _ in el() }
        #expect(rt.webScrollDigest() == 0)
        rt.scrollOffsets = ["tall": Vec2(0, 20_000_000), "short": Vec2(3, 1)]
        let digest = rt.webScrollDigest()
        rt.scrollOffsets = ["short": Vec2(3, 1), "tall": Vec2(0, 20_000_000)]
        #expect(rt.webScrollDigest() == digest)
        rt.scrollCommands.wideOffsets["tall"] = SIMD2(0, 20_000_000.25)
        let wide = rt.webScrollDigest()
        #expect(wide != digest)
        rt.slice2State.pixelHolds["tall"] = .holding(drawn: 20_000_000.5, dir: 1)
        #expect(rt.webScrollDigest() != wide)
    }

    @Test func duplicateKeepsOnlyItsFinalValueAndParent() throws {
        var patch = WebA11yPatchState()
        let left = WebA11yMirrorItem(kind: "group", path: "left", rect: [0, 0, 80, 20])
        let right = WebA11yMirrorItem(kind: "group", path: "right", rect: [80, 0, 80, 20])
        var final = WebA11yMirrorItem(kind: "button", path: "item", rect: [85, 0, 60, 20])
        final.text = "Ready"
        final.parent = 1
        var first = final
        first.parent = 0
        first.text = "Stale"
        let firstPatch = patch.diff(items: [left, right, first, final])
        let initial = try #require(firstPatch)
        let upserts = try #require(initial["u"] as? [[String: Any]])
        #expect(upserts.count == 3)
        let order = try #require(initial["o"] as? [String: [String]])
        #expect(order[left.domKey] == [])
        #expect(order[right.domKey] == [final.domKey])
        #expect(patch.diff(items: [left, right, first, final]) == nil)
        first.text = "Even older"
        #expect(patch.diff(items: [left, right, first, final]) == nil)
        #expect(patch.diff(items: [left, right, final]) == nil)
        let finalPatch = patch.diff(items: [left, right])
        let removed = try #require(finalPatch)
        #expect(removed["d"] as? [String] == [final.domKey])
    }
}
