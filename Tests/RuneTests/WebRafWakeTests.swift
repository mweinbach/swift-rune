import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Browser display and covered timer scheduling")
struct WebRafWakeTests {
    @Test func aDisplayRequestOnlySuppressesItsOwnVisibleCanvasTimer() {
        var primary = WebMath.initialWebRafState(occluded: false, hidden: false)
        let peer = WebMath.initialWebRafState(occluded: false, hidden: false)
        func plan(_ state: WebRafState, _ deadline: Double? = 2) -> CanvasWakeAction {
            WebMath.planCanvasWake(state, hidden: false, suspended: false, deadline: deadline,
                                   elapsed: 1, polledAt: 1)
        }
        for _ in 0..<120 {
            #expect(WebMath.stepWebRaf(&primary, event: .requestRedraw) == .requestRedraw)
            #expect(plan(primary) == .waitOnly)
            #expect(plan(primary, 0) == .waitOnly)
            #expect(plan(peer) == .waitUntil(2))
            #expect(plan(peer, 1) == .requestRedraw)
            WebMath.stepWebRaf(&primary, event: .redrawDelivered)
        }
        #expect(plan(primary) == .waitUntil(2))
        #expect(plan(primary, nil) == .waitOnly)
        WebMath.stepWebRaf(&primary, event: .requestRedraw)
        WebMath.stepWebRaf(&primary, event: .reset)
        #expect(primary == .idle)
    }

    @Test func coveredCanvasAlwaysServicesTimersWithBoundedRetries() {
        for hidden in [false, true] {
            for occluded in [false, true] {
                var state = WebMath.initialWebRafState(occluded: occluded, hidden: hidden)
                WebMath.stepWebRaf(&state, event: .requestRedraw)
                #expect(state == (occluded || hidden ? .occluded : .armed))
                for suspended in [false, true] where suspended || hidden || occluded {
                    let overdue = WebMath.planCanvasWake(state, hidden: hidden, suspended: suspended,
                                                          deadline: 0, elapsed: 2, polledAt: 1)
                    #expect(overdue == .waitUntil(1 + WebMath.timerFrameSeconds))
                    #expect(WebMath.planCanvasWake(state, hidden: hidden, suspended: suspended,
                                                   deadline: 3, elapsed: 2, polledAt: 1) == .waitUntil(3))
                }
                WebMath.stepWebRaf(&state, event: .occluded(true))
                WebMath.stepWebRaf(&state, event: .redrawDelivered)
                #expect(state == .occluded)
                WebMath.stepWebRaf(&state, event: .occluded(false))
                #expect(state == .idle)
            }
        }
    }

    @Test func hiddenTimerDoesNotNeedAFrameToPollOrReturnToSleep() throws {
        for gpu in [false, true] {
            var hiddenTimes: [Double] = []
            let app = App(title: "Covered canvas", size: Vec2(80, 60), state: 0) { _, _ in
                el().sizeFull()
            }.poll { _, clock, tx in
                guard !tx.windowVisible() else { return false }
                hiddenTimes.append(clock)
                if hiddenTimes.count == 1 { tx.wakeAfter(0.25) }
                return false
            }
            let host = WebAppHost(app: app)
            let session = WebBrowserSession(host)
            if gpu { session.enableGPUPose() }
            _ = try session.renderFrame(at: 0, force: true)
            if gpu { session.finishGPU(true) }
            _ = session.send(Data(#"{"kind":"visibility","visible":false,"focused":false}"#.utf8), at: 1)
            #expect(!host.runtime.liveVisible)
            let before = host.runtime.viewCommitCount
            let delay = session.pollHidden(1)
            #expect(delay == 0.25)
            #expect(hiddenTimes == [1])
            let next = session.pollHidden(1.25)
            #expect(hiddenTimes == [1, 1.25])
            // The second wake shares the sweep armed by the initial hidden poll.
            #expect(next == WindowRestMachine.sustainedTrimAfter - 0.25)
            #expect(session.pollHidden(1.25 + next) == .infinity)
            #expect(hiddenTimes == [1, 1.25])
            #expect(host.runtime.viewCommitCount == before)
            let reveal = 2 + next
            _ = session.send(Data(#"{"kind":"visibility","visible":true,"focused":true}"#.utf8), at: reveal)
            #expect(host.runtime.liveVisible)
            #expect(session.nextDelay(at: reveal) == 0)
            _ = try #require(try session.renderFrame(at: reveal))
            if gpu { session.finishGPU(true) }
        }
    }
}

extension WebRafWakeTests {
    @Test func occlusionKeepsDirtyAcrossRedundantEventsAndConsumesItExactlyOnce() {
        for start in [WebRafState.idle, .armed] {
            var raf = start
            #expect(WebMath.stepWebRaf(&raf, event: .coveredDirty) == nil)
            #expect(raf == start)
            WebMath.stepWebRaf(&raf, event: .occluded(true))
            #expect(WebMath.stepWebRaf(&raf, event: .occluded(false)) == nil)
            WebMath.stepWebRaf(&raf, event: .occluded(true))
            WebMath.stepWebRaf(&raf, event: .coveredDirty)
            WebMath.stepWebRaf(&raf, event: .occluded(true))
            #expect(raf == .occludedDirty)
            #expect(WebMath.webCanvasWakeCovered(raf, hidden: false, suspended: false))
            #expect(WebMath.stepWebRaf(&raf, event: .requestRedraw) == .requestRedraw)
            #expect(WebMath.stepWebRaf(&raf, event: .occluded(false)) == .needsRedraw)
            #expect(WebMath.stepWebRaf(&raf, event: .occluded(false)) == nil)
            #expect(raf == .idle)
            WebMath.stepWebRaf(&raf, event: .occluded(true))
            WebMath.stepWebRaf(&raf, event: .coveredDirty)
            WebMath.stepWebRaf(&raf, event: .redrawDelivered)
            #expect(raf == .occluded)
            #expect(WebMath.stepWebRaf(&raf, event: .occluded(false)) == nil)
        }
    }

    @Test func offscreenUpdatesProgressWithoutAFrameAndRevealOnce() throws {
        var views: [Int] = []
        let app = App(title: "Offscreen", size: Vec2(64, 64), state: 1) { value, _ in
            views.append(value)
            return el().sizeFull()
        }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        defer { session.closeCanvas() }
        _ = try session.renderFrame(at: 0, force: true)
        let before = views.count
        #expect(!session.noteOccluded(true))
        app.handle().update { value, tx in
            value += 2
            tx.wakeAfter(0.25)
        }
        let delay = session.pollHidden(1)
        #expect(host.runtime.state == 3)
        #expect(views.count == before)
        #expect(delay == 0.25)
        _ = session.pollHidden(1.25)
        #expect(!session.noteOccluded(true))
        #expect(session.noteOccluded(false))
        #expect(!session.noteOccluded(false))
        #expect(session.nextDelay(at: 2) == 0)
        _ = try #require(try session.renderFrame(at: 2))
        #expect(views.last == 3)
        #expect(views.count == before + 1)
        #expect(!session.noteOccluded(true))
        #expect(!session.noteOccluded(false))
    }
}

extension WebRafWakeTests {
    @Test func coveredWakeBurstsTrimWithoutDrawingAndReleaseOnce() throws {
        var views = 0
        let app = App(size: Vec2(120, 80), state: [String]()) { _, _ in
            views += 1
            return el().sizeFull()
        }
        .onRest { events, _ in events.append("rest"); return false }
        .onActiveTrim { events, _ in events.append("trim"); return false }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        defer { session.closeCanvas() }
        _ = try session.renderFrame(at: 0, force: true)
        let baseline = views
        _ = session.pacing.takeTrim()
        _ = session.noteOccluded(true)
        _ = session.pollHidden(0)
        #expect(host.runtime.state == ["rest"])
        #expect(session.pacing.takeTrim() == .all)
        _ = session.noteOccluded(true)
        _ = session.pollHidden(0)
        #expect(host.runtime.state == ["rest"])
        #expect(session.pacing.takeTrim() == .none)
        for second in stride(from: 0, through: 95, by: 5) {
            app.handle().update { _, _ in }
            _ = session.pollHidden(Double(second))
        }
        #expect(host.runtime.state == ["rest", "trim", "trim", "trim"])
        #expect(session.pacing.takeTrim() == .active)
        #expect(views == baseline)
    }
}
