import Testing
import RuneRef
@testable import Rune

@MainActor
@Suite("Retained scroll in a focused window")
struct RetainedPoseFocusTests {
    private struct ListState {
        var draft = TextEdit("Search")
    }
    private let target = SIMD2<UInt32>(320, 280)

    private func list(retained: Bool, input: Bool = false) -> Runtime<ListState> {
        let runtime = Runtime<ListState>(state: ListState(), viewport: Vec2(320, 280), pixelScale: 1) { _, _ in
            var rows: [El<ListState>] = []
            for i in 0..<60 {
                let color = i % 2 == 0 ? Color(r: 0.5, g: 0.2, b: 0.3) : Color(r: 0.2, g: 0.4, b: 0.6)
                rows.append(el().key("row-\(i)").size(280, 32).bg(color)
                    .child(el().key("dot-\(i)").absolute(x: 8, y: 8).size(16, 16)
                        .bg(Color(r: 0.4, g: 0.9, b: 0.7)))
                    .child(el().key("label-\(i)").absolute(x: 32, y: 8)
                        .child(text("Item \(i) retained scroll row").color(.white))))
            }
            var scroll: El<ListState> = col().key("scroller").absolute(x: 20, y: 48).size(280, 200)
                .scroll().gap(4).children(rows)
            if retained {
                let limits = PopulatedRange.vertical(0, 2160)
                scroll = scroll.retainedLayer(RetainedLayerSpec(id: 1, scroll: .vertical(limits, initialY: 0)))
            }
            var root: El<ListState> = el().sizeFull().bg(.black)
                .child(el().key("header").absolute(x: 0, y: 0).size(320, 40).bg(Color(r: 0.1, g: 0.1, b: 0.2)))
                .child(scroll)
            if input {
                root = root.child(el().key("input-wrap").absolute(x: 10, y: 6).size(180, 28)
                    .child(textInput(key: "search", \ListState.draft).sizeFull().caretBlink(true)))
            }
            return root
        }
        runtime.setSystemCaretBlink((0.5, 0.5))
        runtime.dispatchFocus(true, at: 0)
        _ = runtime.renderFrame(at: 0)
        runtime.pointerMove(to: Vec2(100, 120), at: 0)
        wheel(runtime, -24, at: 0)
        _ = runtime.renderFrame(at: 0.016)
        return runtime
    }

    private func wheel(_ runtime: Runtime<ListState>, _ amount: Float, at now: Double) {
        runtime.currentTime = now
        runtime.wheelEvent(WheelEvent(dy: amount, precise: true, notch: false, phase: .changed,
                                      x: 100, y: 120), now: now)
    }

    @Test func handWakeSlidesWithoutClobberingAnEarlierLoopOrCaretDeadline() throws {
        let runtime = list(retained: true, input: true)
        _ = try runtime.presentArmPoseHeadless(target)
        let loopDue = runtime.currentTime + 0.02
        runtime.activePaintedLoopWake = loopDue
        wheel(runtime, -10, at: runtime.currentTime + 0.01)
        try runtime.canPoseOnlyFrame()
        let hold = try #require(runtime.scrollHoldWake)
        #expect(abs(hold - runtime.currentTime - ScrollNudge.handHold) < 1e-6)
        #expect(runtime.motionWakeDeadline() == loopDue)
        runtime.currentTime = loopDue + 0.001
        #expect(throws: PoseRejectReason.unrelatedDirtyOrCommit) { try runtime.canPoseOnlyFrame() }
        runtime.activePaintedLoopWake = nil
        let point = Vec2(40, 16)
        runtime.pointerMove(to: point, at: runtime.currentTime)
        runtime.pointerDown(at: point, at: runtime.currentTime)
        runtime.pointerUp(at: point, at: runtime.currentTime)
        _ = runtime.renderFrame(at: runtime.currentTime + 0.016)
        wheel(runtime, -10, at: runtime.currentTime)
        _ = runtime.renderFrame(at: runtime.currentTime + 0.016)
        _ = try runtime.presentArmPoseHeadless(target)
        let blink = try #require(runtime.caretBlinkWakeDeadline())
        wheel(runtime, -10, at: runtime.currentTime)
        try runtime.canPoseOnlyFrame()
        // Refresh the hold so only the hard-blink toggle is due.
        wheel(runtime, -10, at: blink - 0.02)
        try runtime.canPoseOnlyFrame()
        runtime.currentTime = blink + 0.001
        #expect(throws: PoseRejectReason.unrelatedDirtyOrCommit) { try runtime.canPoseOnlyFrame() }
    }

    @Test func olderScrollHandAttemptsCannotCancelTheCurrentHold() throws {
        var hand = ScrollNudge()
        let start = 100.0
        let arm = hand.armFor(start, hold: ScrollNudge.handHold)
        #expect(arm == .one(.wakeAt(start + 0.1)))
        guard case .held(let attempt, _) = hand.state else { Issue.record("Expected armed hand"); return }
        #expect(hand.holdAt(now: start + 0.099))
        hand.armFor(start + 0.055, hold: ScrollNudge.handHold)
        ScrollNudge.step(seq: &hand.seq, state: &hand.state, event: .due(attempt: attempt, now: start + 1))
        #expect(hand.holdAt(now: start + 0.14))
        hand.tick(now: start + 0.155)
        #expect(hand.due() == nil)
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @Test func sustainedWheelKeepsItsWakeAndMatchesAnOrdinaryListPixelForPixel() throws {
        let retained = list(retained: true)
        let plain = list(retained: false)
        let gpu = try OffscreenGPURenderer()
        let driver: any PoseRenderer
        #if canImport(Metal)
        driver = gpu.metal
        #else
        driver = gpu.gl
        #endif
        let bridge = try #require(retained.presentBridge)
        bridge.requestLazyPoseArm()
        let first = retained.retainedHostFrame(driver, at: 0.016, refreshHz: 60) { retained.renderFrame(at: 0.016) }
        var result = try gpu.renderOffscreen(first)
        retained.submittedWithoutClock()
        try #require(driver.isPoseArmed())
        let commits = retained.presentViewCommits()
        var ordinary = plain.renderFrame(at: 0.016)
        var full = 0
        for i in 2...21 {
            let time = Double(i) * 0.016
            wheel(retained, -18, at: time)
            wheel(plain, -18, at: time)
            ordinary = plain.renderFrame(at: time)
            try retained.canPoseOnlyFrame()
            let next = retained.retainedHostFrame(driver, at: time, refreshHz: 60) {
                full += 1
                return retained.renderFrame(at: time)
            }
            result = try gpu.renderOffscreen(next)
            retained.submittedWithoutClock()
        }
        let stats = retained.presentPoseTelemetry()
        #expect(full == 0)
        #expect(retained.presentViewCommits() == commits)
        #expect(stats.poseOnlyFrames == 20)
        #expect(stats.poseOnly16bWrites == 20)
        #expect(stats.rejectionCount(.unrelatedDirtyOrCommit) == 0)
        let wake = try #require(retained.nextWakeDeadline(after: retained.currentTime))
        #expect(wake > retained.currentTime)
        let reference = try OffscreenGPURenderer().renderOffscreen(ordinary)
        let changed = zip(result.rgba, reference.rgba).lazy.filter { $0 != $1 }.count
        #expect(result.rgba.count == reference.rgba.count)
        #expect(changed == 0)
    }
    #endif
}
