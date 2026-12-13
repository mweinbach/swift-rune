import Testing
import RuneMotion
@testable import Rune

struct FrameLandedTests {
    private let start: [Float] = [100, 100, 400, 300]
    private let first: [Float] = [700, 400, 800, 600]
    private let second: [Float] = [250, 180, 520, 360]
    private let dt = 1.0 / 60.0

    private struct State {
        var events: [FrameLanded] = []
        var next: [Float]?
        var rows = 1
    }

    private func panel(hook: Bool = true) -> App<State> {
        let app = App(title: "panel", size: Vec2(400, 300), state: State()) { _, _ in
            el().key("root").size(100, 100)
        }.windowOptions(WindowOptions(position: (100, 100)))
        guard hook else { return app }
        return app.onFrameLanded { state, landed, tx in
            state.events.append(landed)
            if !landed.superseded, let next = state.next {
                state.next = nil
                tx.instant()
                tx.setWindowFrame(next)
            }
        }
    }

    private func open(_ app: App<State>, handle: WindowHandle? = nil) throws -> (DesktopWindow<State>, VirtualDesktop) {
        let desktop = try VirtualDesktop.fromScript(jsonData: nil, scale: 1)
        let panel = DesktopWindow(key: "panel", app: app, scale: 1)
        panel.hostHandle = handle
        panel.start(desktop: desktop)
        panel.advance(dt: 0)
        return (panel, desktop)
    }

    @Test func allFourComponentsAnimateAndCommitOnTheLandingFrame() throws {
        let (panel, _) = try open(panel())
        #expect(panel.frame == start)
        panel.runtime.update { _, tx in tx.setWindowFrame(first) }
        var intermediate = 0
        for _ in 0..<480 {
            let before = panel.runtime.viewCommitCount
            panel.advance(dt: dt)
            if panel.frame != start && panel.frame != first {
                intermediate += 1
                #expect(zip(panel.frame, start).allSatisfy { $0 > $1 })
                #expect(panel.runtime.state.events.isEmpty)
            }
            if !panel.runtime.state.events.isEmpty {
                #expect(panel.frame == first)
                #expect(panel.runtime.viewCommitCount > before)
                break
            }
        }
        #expect(intermediate >= 5)
        for _ in 0..<20 { panel.advance(dt: dt) }
        #expect(panel.runtime.state.events == [FrameLanded(frame: first, superseded: false)])
    }

    @Test func retargetKeepsMomentumAndEmitsExactlyOneSupersededEvent() throws {
        let (panel, _) = try open(panel())
        panel.runtime.update { _, tx in tx.setWindowFrame(first) }
        for _ in 0..<6 { panel.advance(dt: dt) }
        let mid = panel.frame
        #expect(mid != start && mid != first)
        #expect(panel.runtime.state.events.isEmpty)
        panel.runtime.update { _, tx in tx.setWindowFrame(second) }
        panel.advance(dt: dt)
        let replaced = try #require(panel.runtime.state.events.first)
        #expect(replaced.superseded)
        #expect(replaced.frame == panel.frame)
        for _ in 0..<480 { panel.advance(dt: dt) }
        #expect(panel.frame == second)
        #expect(panel.runtime.state.events == [replaced, FrameLanded(frame: second, superseded: false)])
    }

    @Test func instantReducedMotionAndChainingUseTheNextStep() throws {
        let (panel, _) = try open(panel())
        panel.runtime.update { state, tx in
            state.next = second
            tx.instant()
            tx.setWindowFrame(first)
        }
        panel.advance(dt: dt)
        #expect(panel.frame == first)
        for _ in 0..<4 { panel.advance(dt: dt) }
        #expect(panel.frame == second)
        panel.runtime.setSystemReducedMotion(true)
        panel.advance(dt: dt)
        panel.runtime.update { _, tx in tx.setWindowFrame(start) }
        panel.advance(dt: dt)
        #expect(panel.frame == start)
        let expected = [first, second, start].map { FrameLanded(frame: $0, superseded: false) }
        #expect(panel.runtime.state.events == expected)
    }

    @Test func handleSanitizesClampsAndPreservesCustomSpring() throws {
        let handle = WindowHandle(key: "panel")
        let (panel, desktop) = try open(panel(), handle: handle)
        handle.setFrame([.nan, 0, 400, 300], spring: .default)
        handle.setFrame([100, 100, 0, 300])
        #expect(!handle.headlessPending)
        _ = panel.drain(desktop: desktop, t: 0.01)
        panel.advance(dt: dt)
        #expect(panel.frame == start)
        #expect(panel.runtime.state.events.isEmpty)
        let target: [Float] = [500, 250, 640, 420]
        let spring = Spring(duration: 0.25)
        handle.setFrame(target, spring: spring)
        _ = panel.drain(desktop: desktop, t: 0.02)
        #expect(panel.runtime.pendingWindowFrame?.spring == spring)
        for _ in 0..<2 { panel.advance(dt: dt) }
        #expect(panel.frame != target)
        for _ in 0..<180 { panel.advance(dt: dt) }
        #expect(panel.frame == target)
        handle.setFrame([1700, 900, 600, 400])
        _ = panel.drain(desktop: desktop, t: 4)
        panel.advance(dt: dt)
        #expect(panel.frame == [1320, 680, 600, 400])
        #expect(panel.runtime.state.events == [
            FrameLanded(frame: target, superseded: false), FrameLanded(frame: panel.frame, superseded: false)
        ])
    }

    @Test func automaticFitIsSilentAndExplicitNoOpStillNotifies() throws {
        let app = App(title: "fit", size: Vec2(300, 400), state: State()) { state, _ in
            col().key("root").wFull().children((0..<state.rows).map { row in
                el().key("r\(row)").size(100, 40)
            })
        }.fitContentHeight().onFrameLanded { state, landed, _ in
            state.events.append(landed)
        }
        let (window, _) = try open(app)
        window.runtime.update { state, _ in state.rows = 3 }
        for _ in 0..<120 { window.advance(dt: dt) }
        #expect(Array(window.frame[2...3]) == [300, 120])
        #expect(window.runtime.state.events.isEmpty)
        window.runtime.update { _, tx in tx.resizeWindowInstant((360, 120)) }
        for _ in 0..<2 { window.advance(dt: dt) }
        window.runtime.update { _, tx in tx.centerWindow() }
        for _ in 0..<2 { window.advance(dt: dt) }
        let current = window.frame
        window.runtime.update { _, tx in tx.setWindowFrame(current) }
        for _ in 0..<2 { window.advance(dt: dt) }
        let events = window.runtime.state.events
        #expect(events.count == 3)
        #expect(events.allSatisfy { !$0.superseded })
        #expect(events.last?.frame == current)
    }

    @Test func unsetHookHasNoQueuedActionAndSharedWindowReceivesLandings() throws {
        let (panel, _) = try open(panel(hook: false))
        #expect(panel.runtime.onFrameLanded == nil)
        panel.runtime.update { _, tx in
            tx.instant()
            tx.setWindowFrame(second)
        }
        panel.advance(dt: dt)
        panel.advance(dt: dt)
        #expect(panel.frame == second)
        #expect(panel.runtime.pendingFrameLandings.isEmpty)
        #expect(!panel.isStale)

        var app = self.panel(hook: false)
        let peer = SharedWindowSpec<State>("peer", title: "peer", size: Vec2(320, 240)) { _, _ in el() }
            .onFrameLanded { state, landed, _ in state.events.append(landed) }
        let handle = app.sharedWindow(peer)
        let runtime = app.headlessRuntime()
        handle.setFrame([40, 50, 320, 240])
        _ = runtime.frame(at: 0)
        let child = try #require(runtime.headlessLifecycle?.window("peer")?.runtime)
        _ = child.frame(at: 0)
        #expect(child.state.events == [FrameLanded(frame: [40, 50, 320, 240], superseded: false)])
    }

    @Test func headlessWithoutScreenAnimatesOriginAndDoesNotClampNegativeCoordinates() throws {
        let runtime = panel().headlessRuntime()
        var motion = HeadlessWindowFrameMotion()
        var limits: HeadlessWindowFrameMotion.Limits = ((120, 110), (640, 480))
        runtime.update { _, tx in tx.setWindowFrame((-220, -50, 800, 600)) }
        motion.take(runtime, at: 0, limits: &limits, scale: 2)
        #expect(motion.moving)
        motion.step(runtime, at: 0.1, scale: 2)
        #expect(runtime.windowOrigin.x < 0 && runtime.windowOrigin.x > -220)
        motion.step(runtime, at: 5, scale: 2)
        _ = runtime.frame(at: 5)
        #expect(runtime.state.events == [FrameLanded(frame: [-220, -50, 640, 480], superseded: false)])
        #expect(!motion.moving)
    }
}
