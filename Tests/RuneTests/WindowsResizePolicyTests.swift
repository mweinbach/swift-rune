import Testing
@testable import Rune

@Suite("Windows drag resize synchronization")
struct WindowsResizePolicyTests {
    private typealias Sync = Win32ResizeSync

    @Test func builderAndEnvironment() {
        #expect(!ResizeSync.default.enabled && ResizeSync.on.enabled && !ResizeSync.off.enabled)
        for raw in ["1", " YES ", "TRUE", "on\n"] {
            #expect(ResizeSync.off.resolved(environment: raw) == .on)
        }
        for raw in ["0", " nO ", "false", "\tOFF"] {
            #expect(ResizeSync.on.resolved(environment: raw) == .off)
        }
        #expect(ResizeSync.on.resolved(environment: "Auto") == .auto)
        #expect(ResizeSync.on.resolved(environment: "unknown") == .on)
        #expect(ResizeSync.on.resolved(environment: nil) == .on)
        let app = App("test", size: Vec2(320, 240), init: { 0 }) { _, _ in text("test") }.resizeSync(.on)
        let spec = AppWindowSpec(app: app)
        let peer = spec.resizeSync(.off)
        #expect(peer.resizeSync == .off && spec.resizeSync == .on)
        #if os(Windows) || os(Linux) || os(macOS)
        #expect(peer.desktopBuilder?.resizeSyncMode == .off)
        #expect(spec.desktopBuilder?.resizeSyncMode == .on)
        #endif
        let shared = SharedWindowSpec<Int>("peer", title: "peer", size: Vec2(320, 240)) { _, _ in text("peer") }
        #expect(shared.resizeSync(.on).resizeSync == .on)
        #expect(shared.resizeSync == .auto)
    }

    @Test func preprimeOnlyWithAnEligibleSizeCommandAndExactClient() {
        for bits in 0..<128 {
            let size: (UInt32, UInt32) = (bits & 32 == 0 ? 600 : 0, 400)
            let target = Sync.preprimeTarget(
                allowed: bits & 1 == 0, sizing: bits & 2 == 0, exited: bits & 4 != 0,
                inSizeMove: bits & 8 == 0, drawable: bits & 16 == 0, configured: size,
                client: (size.0, bits & 64 == 0 ? 400 : 401)
            )
            #expect((target != nil) == (bits == 0))
        }
    }

    @Test func moveWaitsForResizeAndFastRepeatReleasesOnce() throws {
        var seq = Seq()
        var state = Sync.State.idle
        let eligible = Sync.Eligibility(optIn: true)
        let prime = Sync.Event.preprimeResize(width: 640, height: 480, eligibility: eligible)
        func step(_ event: Sync.Event) -> [Sync.Effect] { Sync.step(seq: &seq, state: &state, event: event).array }
        #expect(step(.enterSizeMove(eligibility: eligible)).isEmpty)
        #expect(step(.redraw).isEmpty)
        #expect(step(.exitSizeMove(now: 1)).isEmpty)
        #expect(state == .idle)
        #expect(step(prime) == [.beginDrag(width: 640, height: 480)])
        #expect(step(.dragStarted(width: 640, height: 480, dwmFrame: 71)).isEmpty)
        #expect(step(prime).isEmpty)
        #expect(step(.dragFramePresented(dwmFrame: 72)).isEmpty)
        #expect(step(.dragFramePresented(dwmFrame: 73)) == [.detachDcomp])
        #expect(step(.resize(width: 640, height: 490, eligibility: eligible)) == [.renderDragFrame(width: 640, height: 490)])
        #expect(step(.exitSizeMove(now: 10)) == [.requestExitFrame, .wakeAt(10.5)])
        let old = try #require(state.leavingAttempt)
        #expect(step(prime) == [.attachDcomp, .releaseDragResources, .beginDrag(width: 640, height: 480)])
        #expect(step(.timerDue(attempt: old, now: 11)).isEmpty)
        #expect(state == .entering)
        #expect(step(.dragFailed) == [.attachDcomp, .releaseDragResources])
        #expect(state == .idle)
    }

    @Test func zeroSizeIneligibleFailureAndCounterReset() {
        var seq = Seq()
        var state = Sync.State.idle
        let eligible = Sync.Eligibility(optIn: true)
        func step(_ event: Sync.Event) -> [Sync.Effect] { Sync.step(seq: &seq, state: &state, event: event).array }
        #expect(step(.preprimeResize(width: 0, height: 480, eligibility: eligible)).isEmpty)
        #expect(state == .entering)
        #expect(step(.preprimeResize(width: 640, height: 0, eligibility: eligible)).isEmpty)
        #expect(state == .entering)
        #expect(step(.preprimeResize(width: 640, height: 480, eligibility: .init(optIn: true, opaque: false))).isEmpty)
        #expect(state == .idle)
        #expect(step(.preprimeResize(width: 640, height: 480, eligibility: eligible)) == [.beginDrag(width: 640, height: 480)])
        _ = step(.dragStarted(width: 640, height: 480, dwmFrame: 100))
        #expect(step(.dragFramePresented(dwmFrame: 30)).isEmpty)
        #expect(state == .dragging(width: 640, height: 480, dcomp: .priming(presentedAt: 30)))
        #expect(step(.dragFramePresented(dwmFrame: nil)) == [.attachDcomp, .releaseDragResources])
        #expect(Sync.primingAction(needsFrame: false, presentedAt: 100, dwmFrame: nil) == .abortUnavailable)
        #expect(Sync.primingAction(needsFrame: false, presentedAt: 100, dwmFrame: 30) == .renderAndPoll)
        #expect(Sync.primingAction(needsFrame: false, presentedAt: 100, dwmFrame: 102) == .detachWithoutRender)
        #expect(Sync.primingAction(needsFrame: true, presentedAt: 100, dwmFrame: 102) == .renderAndPoll)
    }
}
