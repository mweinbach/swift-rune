import Testing
@testable import Rune

@Suite("Native surface format and presentation lifecycle")
struct WindowPresentModeTests {
    @Test func vsyncOptOutTakesPrecedenceOnlyOnAllowedPlatforms() {
        for vsync in [false, true] {
            for allowed in [false, true] {
                for callback in [false, true] {
                    for mailbox in [false, true] {
                        let offered: [WindowPresentMode] = mailbox ? [.fifo, .mailbox] : [.fifo]
                        let mode = WindowPresentMode.select(offered, frameCallbackPaced: callback,
                                                            vsync: vsync, allowNoVsync: allowed)
                        if allowed && !vsync { #expect(mode == .autoNoVsync) }
                        else if callback && mailbox { #expect(mode == .mailbox) }
                        else { #expect(mode == .autoVsync) }
                    }
                }
            }
        }
    }

    @Test func stillWindowsAreIdleAndFifoAloneTracksDrain() {
        for mode in WindowPresentMode.allCases {
            #expect(mode.pacing(moving: false) == .idle)
            let unpaced = mode == .autoNoVsync || mode == .immediate
            #expect(mode.pacing(moving: true) == (unpaced ? .unpaced : .vsync))
            #expect(mode.tracksFifoDrain == (mode == .fifo || mode == .autoVsync))
        }
    }

    @Test func defaultLatencyIsStableAndSupportedHostsClampAnOverride() {
        #expect(WindowPresentMode.frameLatency(requested: nil, honorsRequest: true, fallback: 2) == 2)
        for n in [UInt32(0), 1, 2, 3, .max] {
            #expect(WindowPresentMode.frameLatency(requested: n, honorsRequest: false, fallback: 1) == 1)
            #expect(WindowPresentMode.frameLatency(requested: n, honorsRequest: false, fallback: 2) == 2)
            #expect(WindowPresentMode.frameLatency(requested: n, honorsRequest: true, fallback: 2) == (n <= 1 ? 1 : 2))
        }
    }

    @Test func hiddenLauncherWaitsForTheNewSizeWithoutExtendingItsRevealDeadline() throws {
        var first = WindowFirstFrame.drawnNotified()
        let showNow = first.requestReveal(stale: true, visible: false, now: 10)
        #expect(!showNow)
        let deadline = try #require(first.deadline)
        first.gpuDone()
        #expect(first.pending)
        // The hidden layout requested a fit-height resize. The previously
        // completed GPU work belongs to the old drawable dimensions.
        first.missed()
        #expect(!first.pending && !first.ready && first.revealing)
        let afterMiss = try #require(first.deadline)
        #expect(afterMiss.0 == deadline.0 && afterMiss.1 == deadline.1)
        first.gpuDone()
        #expect(first.pending)
        let showResized = first.complete()
        #expect(showResized)
        #expect(first.deadline == nil && !first.revealing)
    }

    @Test func generationChangesOnceAtSuccessfulConfigurationAndCannotBeReused() {
        var state = WindowSurfaceGeneration()
        let initial = state.stage(width: 200, height: 150, srgb: true)
        #expect(initial > 0 && state.generation == 0)
        let changed = state.presented()
        #expect(changed && state.generation == initial)
        let same = state.stage(width: 200, height: 150, srgb: true)
        let unchanged = state.presented()
        #expect(same == initial && !unchanged)
        let failed = state.stage(width: 400, height: 200, srgb: true)
        state.failed()
        #expect(failed > initial && state.generation == initial)
        let resized = state.stage(width: 400, height: 200, srgb: true)
        state.presented()
        #expect(resized > failed && state.generation == resized)
        let linear = state.stage(width: 400, height: 200, srgb: false)
        state.presented()
        #expect(linear > resized)
        let replaced = state.stage(width: 400, height: 200, srgb: false, epoch: 7)
        state.presented()
        #expect(replaced > linear)
        let zero = state.stage(width: 400, height: 0, srgb: true)
        state.presented()
        #expect(zero == 0 && state.generation == replaced)
        state.invalidate()
        let reopened = state.stage(width: 400, height: 200, srgb: false, epoch: 7)
        #expect(reopened > replaced && state.generation == 0)
    }

    @Test func surfaceStartupMarksDescribeRealSuccessAndLeaveFailureOpen() {
        enum Failure: Error { case refused }
        let scope = LaunchMarks.testScope()
        defer { scope.end() }
        #expect(throws: Failure.self) {
            _ = try WindowRendererLaunch.build({ () throws -> String in throw Failure.refused }, shader: { $0 })
        }
        #expect(LaunchMarks.marks().map(\.name) == ["gpu.surface", "renderer.begin"])
        #expect(!LaunchMarks.noted("uber"))
        let shader = WindowRendererLaunch.build({ "classic" }, shader: { $0 })
        #expect(shader == "classic")
        #expect(LaunchMarks.marks().map(\.name) == ["gpu.surface", "renderer.begin", "renderer.ready"])
        #expect(LaunchMarks.notes().contains { $0.name == "uber" && $0.value == "classic" })
    }

    @Test func configurationErrorsPreserveDriverContextWithoutEmptyCauses() {
        let diagnostic = SurfaceConfigureError.diagnostic("Window configuration\n\n Caused by:\n  Out of memory \n",
            width: 320, height: 200, format: "Bgra8Unorm", alpha: "Opaque", present: "AutoVsync")
        #expect(diagnostic == "Window configuration: Out of memory (320x200, Bgra8Unorm, Opaque, AutoVsync)")
    }
}
