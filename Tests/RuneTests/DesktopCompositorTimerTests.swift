import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Desktop timer polls and compositor rest")
@MainActor
struct DesktopCompositorTimerTests {
    private final class Probe: Compositor {
        typealias State = Int
        var isAnimating = false
        func render(frame: CompositorFrame<Int>) { frame.drawUI() }
    }

    /// A native host without an OS drawable. Polling, rendering, rest
    /// admission and frame reporting use the same methods as a real window.
    private final class Host {
        let runtime: Runtime<Int>
        let probe: Probe?
        let compositor: AnyCompositor<Int>?
        private var snapshot: DesktopRestingFrame?
        private var clock: Double = 0
        private let surface = PresentedSurface(swap: 1)
        private(set) var frames = 0
        private(set) var reports = FrameReports<Int>()
        private(set) var outcomes: [FrameOutcome] = []
        var afterBuild: (() -> Void)?
        var visible = true
        var blocked = false

        var settled: Bool { snapshot != nil }
        var moving: Bool { compositor?.isAnimating == true }
        var comparable: Bool { snapshot?.comparable == true }

        init(composed: Bool = true, moving: Bool = false, every change: Int = 0, scheduled: Bool = true) {
            probe = composed ? Probe() : nil
            probe?.isAnimating = moving
            compositor = probe.map(AnyCompositor.init)
            runtime = Runtime(state: 0, viewport: Vec2(20, 20)) { _, _ in
                el().key("box").size(20, 20).bg(.white).instantChanges()
            }
            runtime.setLiveVisible(true)
            _ = frame(quiet: false)
            runtime.poll = { polls, _, tx in
                polls += 1
                if scheduled { tx.wakeAfter(5) }
                return change > 0 && polls.isMultiple(of: change)
            }
            _ = frame(quiet: false)
        }

        func report() {
            reports = FrameReports(onFrameEncoded: { [weak self] in self?.outcomes.append($0.outcome) },
                                   windowKey: "main")
        }

        @discardableResult
        func frame(quiet: Bool) -> Bool {
            clock += 1.0 / 60
            let start = RuneExecutionContext.hostUptime
            let frame = runtime.renderFrame(at: clock)
            let candidate = moving ? nil : runtime.desktopRestingFrame(
                frame, surface: surface, composed: compositor != nil)
            if quiet, candidate?.unchanged(since: snapshot) == true {
                reports.unchanged()
                return false
            }
            afterBuild?()
            snapshot = candidate?.submitted(runtime, compositorAnimating: moving)
            frames += 1
            reports.drawn(at: reports.stamp(), started: start, updateMs: 0)
            return true
        }

        func timer() throws -> Bool {
            let due = try #require(runtime.pollWakeDeadline())
            return wake(at: max(clock, due))
        }

        func wake(at now: Double, pollFallback: Bool = false) -> Bool {
            clock = now
            let asked = runtime.pollWindowWake(
                at: now, wake: .timer, blocked: blocked, resting: settled, pollFallback: pollFallback,
                compositorAnimating: { moving }, flushShell: { visible })
            return asked && frame(quiet: true)
        }
    }

    @Test func noChangePollsKeepAStillCompositorParked() throws {
        let host = Host()
        #expect(host.settled && !host.comparable)
        let commits = host.runtime.commitCount
        let polls = host.runtime.state
        for _ in 0..<8 { #expect(try !host.timer()) }
        #expect(host.frames == 2)
        #expect(host.runtime.commitCount == commits)
        #expect(host.runtime.state == polls + 8)
    }

    @Test func compositorSeesExactlyOneFrameForEachChangedPoll() throws {
        let host = Host(every: 3)
        let polls = host.runtime.state
        var presented = 0
        for _ in 0..<6 where try host.timer() { presented += 1 }
        #expect(presented == 2 && host.frames == 4)
        #expect(host.runtime.state == polls + 6)
        #expect(host.settled && !host.comparable)
    }

    @Test func animationTakesEveryTimerAndReturnsToRestAfterAnIdleFrame() throws {
        let host = Host(moving: true)
        #expect(!host.settled)
        let polls = host.runtime.state
        for _ in 0..<5 { #expect(try host.timer()) }
        #expect(host.frames == 7 && host.runtime.state == polls + 5)
        host.probe?.isAnimating = false
        #expect(try host.timer())
        #expect(host.settled)
        #expect(try !host.timer())
        host.probe?.isAnimating = true
        #expect(try host.timer())
        #expect(!host.settled)
    }

    @Test func matchingUIDoesNotImplyMatchingCompositorOutput() throws {
        let composed = Host(every: 1)
        #expect(try composed.timer())
        let ui = Host(composed: false, every: 1)
        #expect(ui.comparable)
        #expect(try !ui.timer())
        #expect(ui.frames == 2 && ui.runtime.state == 2)
    }

    @Test func invalidationWhileDrawingDiscardsTheSettledFrame() {
        let host = Host()
        #expect(host.settled)
        host.afterBuild = { [weak host] in host?.runtime.markNeedsCommit() }
        host.frame(quiet: false)
        #expect(!host.settled)
        host.afterBuild = nil
        host.frame(quiet: false)
        #expect(host.settled)
    }

    @Test func aClosingPollDoesNotAskForOneLastFrameOrConsumeANewWake() throws {
        let host = Host(every: 1)
        host.visible = false
        let due = try #require(host.runtime.pollWakeDeadline())
        #expect(try !host.timer())
        #expect(host.frames == 2)
        #expect(host.runtime.pollWakeDeadline() == due + 5)
        #expect(!host.runtime.timerWake.isAsked)
    }

    @Test func encodedFrameReportsObserveExactlyTheSameDecisions() throws {
        func run(hook: Bool) throws -> Host {
            let host = Host(composed: false, every: 3)
            if hook { host.report() }
            for i in 0..<12 {
                if i.isMultiple(of: 5) { host.frame(quiet: false) }
                else { _ = try host.timer() }
            }
            return host
        }
        let bare = try run(hook: false)
        let hooked = try run(hook: true)
        #expect(bare.frames == hooked.frames)
        #expect(bare.runtime.state == hooked.runtime.state)
        #expect(bare.runtime.commitCount == hooked.runtime.commitCount)
        #expect(bare.outcomes.isEmpty)
        #expect(hooked.outcomes.contains(.unchanged))
        #expect(hooked.outcomes.filter { $0 == .drawn }.count == hooked.frames - 2)
    }

    @Test func windowsFallbackOnlyPollsClientsWithoutTheirOwnDeadline() throws {
        let legacy = Host(scheduled: false)
        let due = try #require(legacy.runtime.windowsPollDeadline(nil, at: 1, timeScale: 2))
        #expect(due == 1.032)
        #expect(legacy.runtime.windowsPollDeadline(1.005, at: 1, timeScale: 2) == 1.005)
        let commits = legacy.runtime.commitCount
        #expect(!legacy.wake(at: due, pollFallback: true))
        #expect(legacy.runtime.state == 2)
        #expect(legacy.frames == 2 && legacy.runtime.commitCount == commits)

        let explicit = Host()
        let requested = try #require(explicit.runtime.pollWakeDeadline())
        #expect(explicit.runtime.windowsPollDeadline(requested, at: 0, timeScale: 1) == requested)
        #expect(explicit.runtime.windowsPollDeadline(nil, at: 0, timeScale: 1) == nil)
        let polls = explicit.runtime.state
        #expect(!explicit.wake(at: requested, pollFallback: true))
        #expect(explicit.runtime.state == polls + 1)
        explicit.runtime.poll = nil
        #expect(explicit.runtime.windowsPollDeadline(nil, at: 0, timeScale: 1) == nil)
    }
}
