// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@Suite("Overlay producer wakes, hidden timers and live patches")
@MainActor
struct OverlayWakeTests {
    private struct State {
        var starts = 0
        var polls = 0
        var rows = 1
    }

    private func configured(prewarm: Bool = false) -> ConfiguredOverlay<State> {
        var options = OverlayOptions()
        options.prewarm = prewarm
        return OverlaySpec(name: "wakes", size: Vec2(80, 30), makeState: { State() }) { state, _ in
            el().size(Float(state.rows), 20)
        }.configured(options).setup { state, _ in state.starts += 1 }
    }

    @Test func aPatchRunsSetupBeforeRebuildingTheView() {
        let panel = OverlayHandle(configured: configured(), inCanvas: true)
        defer { panel.close() }
        let hub = HotPatchHub()
        panel.runtime.enableHotPatches(from: hub)
        #expect(panel.runtime.hasHotSetup)
        #expect(panel.runtime.state.starts == 1)
        hub.patched()
        hub.patched()
        #expect(panel.runtime.patchPending)
        panel.show()
        _ = panel.runtime.frame(at: 0.1)
        #expect(!panel.runtime.patchPending)
        #expect(panel.runtime.state.starts == 2)
        _ = panel.runtime.frame(at: 0.2)
        #expect(panel.runtime.state.starts == 2)
    }

    #if os(Linux) || os(Windows)
    @Test func coldOverlayPollsBeforeItsFirstSurfaceButBuildsNothing() {
        let panel = configured().poll { state, _, tx in
            state.polls += 1
            if state.polls == 1 { tx.wakeAfter(0.25) }
            return true
        }.makeHandle()
        defer { panel.close() }
        #expect(panel.serviceFramelessWake(at: 10, woken: true) == 10.25)
        #expect(panel.runtime.state.polls == 1)
        #expect(panel.serviceFramelessWake(at: 10.2, woken: false) == 10.25)
        #expect(panel.runtime.state.polls == 1)
        #expect(panel.serviceFramelessWake(at: 10.25, woken: false) == nil)
        #expect(panel.runtime.state.polls == 2)
        #expect(panel.runtime.viewCommitCount == 0)
        #expect(panel.windowNumber == nil)
        panel.show()
        #expect(panel.serviceFramelessWake(at: 10.5, woken: true) == nil)
        #expect(panel.runtime.state.polls == 2)
    }

    @Test func aRetainedHiddenPanelCoalescesBuildsAcrossItsRefreshPeriod() {
        let panel = configured(prewarm: true).makeHandle()
        defer { panel.close() }
        _ = panel.serviceFramelessWake(at: 1, woken: true)
        let commits = panel.runtime.viewCommitCount
        #expect(commits == 1)
        panel.update { $0.rows = 3 }
        let deadline = 1 + HiddenPace.refresh
        #expect(panel.serviceFramelessWake(at: 1.03, woken: true) == deadline)
        panel.update { $0.rows = 5 }
        #expect(panel.serviceFramelessWake(at: 1.06, woken: true) == deadline)
        #expect(panel.runtime.viewCommitCount == commits)
        _ = panel.serviceFramelessWake(at: deadline, woken: false)
        #expect(panel.runtime.viewCommitCount == commits + 1)
        #expect(panel.runtime.flatNodes.first?.targetRect.width == 5)
        #expect(panel.surfaceStats.frameCount == 0)
    }
    #endif
}
