import Foundation
import Testing
@testable import Rune

@MainActor @Suite("Capped browser clocks and presentation decisions")
struct WebFramePacingTests {
    @Test func posePrecedesLoopAndEveryHostBlockerRequiresAFullFrame() {
        let idle = WebPoseGate(draw: .gpu, touch: .untouched, hasActiveRetained: false, runtimeAllowsPose: false)
        func path(_ pose: WebPoseGate, busy: Bool = false, focus: Bool = false) -> WebFrameDecision {
            WebMath.decideWebFramePathWithLoop(pose, hasBusyRetained: busy, hasPendingNativeViewFocus: focus)
        }
        #expect(path(idle) == .loopOnly)
        var ready = idle
        ready.hasActiveRetained = true
        ready.runtimeAllowsPose = true
        #expect(path(ready, busy: true) == .poseOnly)
        #expect(path(idle, busy: true) == .full)
        #expect(path(idle, focus: true) == .full)
        for draw: WebDrawMode in [.cpu(.pendingGpu), .handingOver, .contextLost, .terminalFailed, .moving] {
            var gate = idle
            gate.draw = draw
            #expect(path(gate) == .full)
        }
        for touch: WebFrameTouch in [.full, .scrollOnly] {
            var gate = idle
            gate.touch = touch
            #expect(path(gate) == .full)
        }
        for property in [\WebPoseGate.checkingGPU, \.compositorDrawsOwn, \.compositorAnimating, \.srgbMatches, \.inCanvasDirty] {
            var gate = idle
            gate[keyPath: property].toggle()
            #expect(path(gate) == .full)
        }
    }

    @Test func timersRespectCapsWithoutHidingRestOrOtherCanvasDeadlines() {
        var raf = WebRafState.idle
        var cap = FrameCap(ambientFps: 30, unfocusedFps: 10)
        #expect(WebMath.requestWebRedrawCapped(&raf, cap: &cap, at: 0) == .requestRedraw)
        WebMath.stepWebRaf(&raf, event: .redrawDelivered)
        cap.notePresented(frameStart: 0, submitted: 0)
        #expect(WebMath.requestWebRedrawCapped(&raf, cap: &cap, at: 0.008) == nil)
        #expect(raf == .idle && cap.deferred)
        func plan(_ state: WebRafState, at now: Double = 0.008, rest: Double? = nil) -> CanvasWakeAction {
            WebMath.planCanvasWakeWithCap(state, hidden: false, suspended: false, runtimeDeadline: 0.01,
                capDeadline: cap.deadline(now), restDeadline: rest, capNextAllowed: cap.nextAllowed(at: now),
                elapsed: now, polledAt: now)
        }
        #expect(plan(raf) == .waitUntil(0.033333333))
        #expect(plan(raf, rest: 0.02) == .waitUntil(0.02))
        #expect(plan(.armed, rest: 0.02) == .waitOnly)
        #expect(plan(raf, at: 1) == .requestRedraw)
        cap.setFocused(false)
        #expect(plan(raf) == .waitUntil(0.1))
        let interrupted = cap.noteInput(at: 0.012)
        #expect(interrupted)
        #expect(WebMath.requestWebRedrawCapped(&raf, cap: &cap, at: 0.012) == .requestRedraw)
    }

    @Test func timerAndAppWakePriorities() {
        for cap in [true, false] {
            for rest in [true, false] {
                for runtime in [true, false] {
                    for poll: Bool? in [nil, false, true] {
                        let result = WebMath.decideWebTimerWake(capDue: cap, restNeedsRedraw: rest,
                                                               runtimeDue: runtime, restingPoll: poll)
                        if cap { #expect(result == .requestRedrawUncapped) }
                        else if rest || (runtime && poll != false) { #expect(result == .requestRedrawCapped) }
                        else { #expect(result == .noRedraw) }
                    }
                }
            }
        }
        #expect(WebMath.planWebAppWake(.init()) == .tryQuietAppPoll)
        #expect(WebMath.planWebAppWake(.init(covered: true)) == .redraw(invalidate: false))
        #expect(WebMath.planWebAppWake(.init(hadUpdates: true)) == .quietNoOp)
        #expect(WebMath.planWebAppWake(.init(hadUpdates: true, explicitWake: true)) == .tryQuietAppPoll)
        #expect(WebMath.planWebAppWake(.init(hostChanged: true)) == .redraw(invalidate: true))
        #expect(WebMath.planWebAppWake(.init(hadUpdates: true, updatesChanged: true)) == .redraw(invalidate: false))
        #expect(WebMath.planWebAppWake(.init(compositorAnimating: true)) == .redraw(invalidate: false))
    }

    @Test func timerPollConsumesQuietWakesWithoutPaintingAndChangedWakesExactlyOnce() throws {
        let spec = AppSpec(size: Vec2(80, 24), state: 0, poll: { count, now, _ in
            count += 1
            return now >= 0.5
        }) { value, _ in text("\(value)").sizeFull() }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0)
        let initial = host.runtime.state
        host.runtime.wakeAt(0.25)
        #expect(session.pollVisible(at: 0.25) > 0)
        #expect(host.runtime.state == initial + 1)
        #expect(try session.renderFrame(at: 0.25) == nil)
        host.runtime.wakeAt(0.5)
        #expect(session.pollVisible(at: 0.5) == 0)
        #expect(host.runtime.state == initial + 2)
        #expect(session.pacing.quietOrigin == .timer)
        #expect(try session.renderFrame(at: 0.51) != nil)
        #expect(host.runtime.state == initial + 2)
    }

    @Test func explicitAppWakesAndNoChangeUpdatesStayQuiet() throws {
        let app = App(size: Vec2(60, 36), state: 0) { _, _ in el().sizeFull() }
            .poll { value, _, _ in value += 1; return false }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0)
        let initial = host.runtime.state
        let handle = app.handle()
        handle.updateIf { _, _ in false }
        host.appWakeGate.wake { true }
        #expect(session.pollVisible(at: 0.1) > 0)
        #expect(host.runtime.state == initial)
        handle.wake()
        host.appWakeGate.wake { true }
        #expect(session.pollVisible(at: 0.2) > 0)
        #expect(host.runtime.state == initial + 1)
        handle.update { state, _ in state += 10 }
        host.appWakeGate.wake { true }
        #expect(session.pollVisible(at: 0.3) == 0)
        #expect(host.runtime.state == initial + 11)
    }

    @Test func ambientAndUnfocusedFpsAreEnforcedUntilRealInput() throws {
        let app = App(size: Vec2(160, 36), state: 0) { _, _ in
            text("Running").looping(.rotation(period: 1))
        }.ambientFps(20).unfocusedFps(5)
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0)
        #expect(session.pacing.cap.enabled)
        #expect(abs(session.nextDelay(at: 0) - 0.05) < 1e-6)
        #expect(try session.renderFrame(at: 0.01) == nil)
        #expect(session.send(Data(#"{"kind":"focus","focused":false}"#.utf8), at: 0.012))
        #expect(try session.renderFrame(at: 0.06) == nil)
        #expect(abs(session.nextDelay(at: 0.06) - 0.14) < 1e-6)
        _ = session.send(Data(#"{"kind":"pointerdown","pointerId":1,"x":20,"y":10}"#.utf8), at: 0.07)
        #expect(try session.renderFrame(at: 0.07) != nil)
    }

    @Test func occlusionPreservesADeferredOrRequestedRedrawForOneReveal() {
        let app = App(size: Vec2(20, 15), state: ()) { _, _ in el().sizeFull() }.ambientFps(5)
        let host = WebAppHost(app: app)
        let pacing = host.browserPacing
        pacing.cap.notePresented(frameStart: 0, submitted: 0)
        #expect(pacing.cap.request(at: 0.01) == .defer(until: 0.2))
        #expect(!host.setCanvasOccluded(true))
        #expect(!pacing.cap.deferred)
        #expect(!host.setCanvasOccluded(true))
        #expect(host.setCanvasOccluded(false))
        #expect(!host.setCanvasOccluded(false))
        pacing.requested = true
        #expect(!host.setCanvasOccluded(true))
        #expect(host.setCanvasOccluded(false))
        #expect(!host.setCanvasOccluded(true))
        #expect(!host.setCanvasOccluded(false))
    }

    @Test func lateSubmissionBreaksSteeringButKeepsTheFrameStartForPacing() throws {
        let app = App(size: Vec2(40, 28), state: 0) { _, _ in el().sizeFull() }.ambientFps(5)
        let host = WebAppHost(app: app)
        let pacing = host.browserPacing
        pacing.cap.noteInput(at: 0)
        for ms in stride(from: 50, through: 590, by: 90) {
            let frame = Double(ms) / 1000
            pacing.cap.notePresented(frameStart: frame, submitted: frame)
        }
        #expect(pacing.cap.steering.isSteered(at: 0.615))
        #expect(pacing.admit(force: false, pending: true, at: 0.615))

        // The draw began 25 ms after the last submit. Another 85 ms of
        // rendering crosses the 100 ms gap that ends an input-driven run.
        let started = RuneExecutionContext.hostUptime - 0.085
        host.presentation.pendingReport = (started, started)
        host.finishCanvasDraw(success: true)
        #expect(pacing.cap.steering == .ambient)
        let deadline = try #require(pacing.cap.nextAllowed(at: 0.7))
        #expect(abs(deadline - 0.815) < 1e-6)
    }

    @Test func appSpecAndIndependentWindowRetainPacingAndMaintenanceHooks() throws {
        let app = App(size: Vec2(70, 40), state: [String]()) { _, _ in el().sizeFull() }
            .ambientFps(30).unfocusedFps(10)
            .onRest { events, _ in events.append("idle"); return true }
            .onActiveTrim { events, _ in events.append("active"); return false }
        let spec = app.intoSpec()
        let window = AppWindowSpec(key: "independent", app: spec)
        #expect(window.ambientFpsValue == 30 && window.unfocusedFpsValue == 10)
        #expect(window.onRest != nil && window.onActiveTrim != nil)
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        #expect(session.pacing.cap.enabled)
        for second in stride(from: 0, through: 30, by: 5) {
            _ = try session.renderFrame(at: Double(second), force: true)
        }
        #expect(host.runtime.state == ["active"])
        #expect(session.pollVisible(at: 40) == 0)
        #expect(host.runtime.state == ["active", "idle"])
        #expect(try session.renderFrame(at: 40) != nil)
    }

    @Test func quietColdTrimAndIdleGiveBackReachTheRendererOnce() throws {
        let app = App(size: Vec2(40, 28), state: 0) { _, _ in el().sizeFull() }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0)
        #expect(session.pacing.takeTrim() == .none)
        app.handle().updateIf { _, tx in tx.requestColdTrim(); return false }
        host.appWakeGate.wake { true }
        #expect(session.pollVisible(at: 1) > 0)
        #expect(session.pacing.takeTrim() == .cold)
        #expect(session.pacing.takeTrim() == .none)
        session.pacing.requestTrim(.active)
        #expect(session.pollVisible(at: 10) == .infinity)
        session.pacing.requestTrim(.cold)
        #expect(session.pacing.takeTrim() == .idle)
        #expect(session.pacing.takeTrim() == .none)
    }

    @Test func idleEvictionRepaintsACachedLayerWithoutAnInputWake() throws {
        let spec = AppSpec(size: Vec2(128, 96), state: 0) { _, _ in
            el().sizeFull().child(el().size(48, 32).cache().bg(.white)
                .child(el().size(20, 20).bg(.black)))
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        let paint = try #require(try session.renderFrame(at: 0, force: true))
        let layer = try #require(paint.instances.first { $0.params.y == KIND_LAYER && $0.params.w == 1 })
        let id = unpackFloat4ToU64(layer.radii), signature = unpackFloat4ToU64(layer.uv)
        session.publishCachedLayers([id: signature])
        session.requestPaint()
        let cached = try #require(try session.renderFrame(at: 0.01))
        #expect(cached.elidedLayers.count == 1)
        session.publishCachedLayers([:], afterTrim: true)
        #expect(session.nextDelay(at: 1) == 0)
        let restored = try #require(try session.renderFrame(at: 1))
        #expect(restored.elidedLayers.isEmpty)
        #expect(restored.instances.filter { $0.params.y == KIND_RECT }.count == 2)
    }

    @Test func visibleRestAndSustainedTrimsHaveIndependentClocks() throws {
        let app = App(size: Vec2(40, 28), state: [String]()) { _, _ in el().sizeFull() }
            .onRest { events, _ in events.append("rest"); return false }
            .onActiveTrim { events, _ in events.append("trim"); return false }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        for second in stride(from: 0, through: 30, by: 5) {
            _ = try session.renderFrame(at: Double(second), force: true)
        }
        #expect(host.runtime.state == ["trim"])
        #expect(session.pacing.takeTrim() == .active)
        #expect(session.nextDelay(at: 30) == 10)
        #expect(session.pollVisible(at: 40) == .infinity)
        #expect(host.runtime.state == ["trim", "rest"])
        #expect(session.pollVisible(at: 75) == .infinity)
        #expect(host.runtime.state == ["trim", "rest"])
    }
}
