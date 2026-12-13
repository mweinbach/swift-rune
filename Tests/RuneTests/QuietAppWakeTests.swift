import Testing
@testable import Rune

@Suite("Producer wakes and late drawable publications", .serialized)
struct QuietAppWakeTests {
    @Test func onlyAnUninterruptedIdleProducerWakeCanSkipAndX11AlwaysRepaints() {
        for bits in 0..<256 {
            func flag(_ bit: Int) -> Bool { bits & (1 << bit) != 0 }
            let gate = QuietAppWake(producerOnly: flag(0), rested: flag(1), clean: flag(2), x11: flag(3))
            let actual = gate.admit(.app, pollOnly: flag(4), pending: flag(5), clean: flag(6), urgent: flag(7))
            #expect((actual == .app) == (bits == 87))
            #expect(gate.admit(.redraw, pollOnly: true, pending: false, clean: true) == .redraw)
            #expect(gate.admit(.timer, pollOnly: false, pending: true, clean: false) == .timer)
        }

        var timer = WindowTimerFrame()
        timer.askedQuietApp()
        let origin = timer.takeQuietOrigin()
        #expect(origin == .app)
        #expect(timer.isIdle)
        timer.askedQuietApp()
        timer.noLongerQuiet()
        #expect(timer.takeQuietOrigin() == nil)
    }

    @Test func pollOnlyExcludesShellRequestsAndUrgentActions() {
        var request = AppDrainedRequests<Int>()
        request.updates = [{ _, _ in }]
        #expect(request.pollOnly)
        request.urgent = true
        #expect(!request.pollOnly)
        request.urgent = false
        request.window = .show
        #expect(!request.pollOnly)
        request.window = .none
        request.colorScheme = .dark
        #expect(!request.pollOnly)
        request.colorScheme = nil
        request.hotDidDrain = true
        #expect(!request.pollOnly)
    }

    @Test func onlyAProducerWakePollsBeforeDrawingAndAChangedPollIsConsumedOnce() {
        let runtime = Runtime(state: 0, viewport: Vec2(160, 60)) { value, _ in
            el().sizeFull().bg(value >= 2 ? .white : .black).instantChanges()
        }
        runtime.setLiveVisible(true)
        let original = runtime.renderFrame(at: 0)
        runtime.poll = { polls, _, _ in polls += 1; return polls == 2 }
        let commits = runtime.commitCount
        #expect(runtime.pollProducer(at: 1, wake: .timer, blocked: false))
        #expect(runtime.pollProducer(at: 1, wake: .redraw, blocked: false))
        #expect(runtime.pollProducer(at: 1, wake: .app, blocked: true))
        #expect(runtime.state == 0)
        #expect(!runtime.pollProducer(at: 1, wake: .app, blocked: false))
        #expect(runtime.state == 1 && runtime.commitCount == commits)
        #expect(runtime.pollProducer(at: 2, wake: .app, blocked: false))
        #expect(runtime.state == 2)
        let changed = runtime.renderFrame(at: 2)
        #expect(runtime.state == 2 && runtime.commitCount > commits)
        #expect(original.instances.first?.fill.x == 0)
        #expect((changed.instances.first?.fill.x ?? 0) > 0.99)
        #expect(changed.instances != original.instances)
    }

    @Test func animatedProducerChangeAdvancesBeyondThePollTimestamp() {
        let runtime = Runtime(state: false, viewport: Vec2(160, 60)) { value, _ in
            el().sizeFull().bg(value ? .white : .black)
        }
        runtime.setLiveVisible(true)
        let original = runtime.renderFrame(at: 0)
        runtime.poll = { changed, _, _ in
            guard !changed else { return false }
            changed = true
            return true
        }
        #expect(runtime.pollProducer(at: 1, wake: .app, blocked: false))
        let initial = runtime.renderFrame(at: 1)
        #expect(runtime.isAnimating)
        #expect(initial.clearColor != original.clearColor)
        let advanced = runtime.renderFrame(at: 1.03)
        #expect(advanced.instances != original.instances)
        #expect((advanced.instances.first?.fill.x ?? 0) > 0)
    }

    @Test func passiveRevisionBumpedDuringNoOpPollStillPaints() {
        let revision = ShapeRevision()
        let chart = El<Int>().size(100, 20).shapeWithRev(revision) { _, _, buffer in
            buffer.rect([0, 0, 10 + Float(revision.get()), 20], color: .white)
        }
        let runtime = Runtime(state: 0, viewport: Vec2(160, 60)) { _, _ in chart }
        runtime.setLiveVisible(true)
        let original = runtime.renderFrame(at: 0)
        runtime.poll = { polls, _, _ in polls += 1; revision.bump(); return false }
        #expect(runtime.pollProducer(at: 1, wake: .app, blocked: false))
        let changed = runtime.renderFrame(at: 1)
        #expect(runtime.state == 1 && changed.instances != original.instances)
    }

    @Test func eligibilityRequiresAnUnchangedSurfaceWithNoIncomingWork() throws {
        let runtime = Runtime(state: false, viewport: Vec2(130, 40)) { value, _ in
            el().sizeFull().bg(value ? .white : .black)
        }
        runtime.setLiveVisible(true)
        let first = runtime.renderFrame(at: 0)
        let surface = PresentedSurface(swap: 1)
        let base = try #require(runtime.restingWindowFrame(first, surface: surface))
        #expect(runtime.quietAppEligible)
        let identical = runtime.renderFrame(at: 1)
        #expect(runtime.canReuseWindowFrame(identical, wake: .app))
        #expect(base == runtime.restingWindowFrame(identical, surface: surface))
        #expect(base != runtime.restingWindowFrame(identical, surface: .init(swap: 2)))
        var marked = identical
        marked.marks = [1]
        #expect(!runtime.canReuseWindowFrame(marked, wake: .app))
        runtime.update(at: 2) { state, tx in state = true; tx.instant() }
        #expect(!runtime.quietAppEligible)
        #expect(!runtime.canReuseWindowFrame(identical, wake: .app))
        let changed = runtime.renderFrame(at: 2)
        #expect(base != runtime.restingWindowFrame(changed, surface: surface))
    }

    @Test func passiveRevisionForcesARealPaintOnAppWake() {
        let revision = ShapeRevision()
        let chart = El<Int>().size(100, 20).shapeWithRev(revision) { _, _, buffer in
            buffer.rect([0, 0, 10 + Float(revision.get()), 20], color: .white)
        }
        let runtime = Runtime(state: 0, viewport: Vec2(200, 60)) { _, _ in chart }
        runtime.setLiveVisible(true)
        let before = runtime.renderFrame(at: 0)
        #expect(runtime.quietAppEligible)
        revision.bump()
        #expect(!runtime.livePending)
        #expect(!runtime.quietAppEligible)
        #expect(!runtime.canReuseWindowFrame(before, wake: .app))
        let after = runtime.renderFrame(at: 0.01)
        #expect(after.instances != before.instances)
        #expect(!runtime.hasDirtyVersionedShape())
    }

    @Test func acquisitionAndReacquisitionLatchLatestPaintWithoutCallingPollTwice() throws {
        let shape = LiveShape(Shape().rect([0, 0, 10, 20], color: .white))
        let runtime = Runtime(state: 0, viewport: Vec2(80, 40)) { _, _ in
            canvasLive(shape).size(40, 40)
        }
        runtime.setLiveVisible(true)
        runtime.poll = { state, _, _ in state += 1; return false }
        let pre = runtime.renderFrame(at: 1)
        var latch = PostAcquireLive()
        latch.acquired()
        #expect(runtime.state == 1)
        #expect(shape.set(Shape().rect([0, 0, 20, 20], color: .white)))
        #expect(runtime.livePending && !runtime.quietAppEligible)
        #expect(latch.latch(quietStepped: false, refresh: runtime.latchPostAcquireLive) == nil)
        let firstResult = latch.latch(quietStepped: true, refresh: runtime.latchPostAcquireLive)
        let first = try #require(firstResult)
        #expect(first.instances != pre.instances)
        #expect(!runtime.livePending && runtime.state == 1)
        #expect(shape.set(Shape().rect([0, 0, 30, 20], color: .white)))
        #expect(latch.latch(quietStepped: true, refresh: runtime.latchPostAcquireLive) == nil)
        #expect(runtime.livePending)
        latch.acquired()
        let secondResult = latch.latch(quietStepped: true, refresh: runtime.latchPostAcquireLive)
        let second = try #require(secondResult)
        #expect(second.instances != first.instances)
        #expect(!runtime.livePending && runtime.state == 1 && runtime.currentTime == 1)
    }

    @Test func livePixelsReconcileTheirNewAspectBeforeTheFramePresents() throws {
        let pixels = Pixels.fromRGBA(width: 2, height: 1, rgba: [UInt8](repeating: 255, count: 8))
        let runtime = Runtime(state: 0, viewport: Vec2(260, 300), pixelScale: 2) { _, _ in
            col().sizeFull().child(el().pixelsFit(pixels, .fit).key("autoH").w(100))
        }
        runtime.setLiveVisible(true)
        runtime.poll = { count, _, _ in count += 1; return false }
        let before = runtime.renderFrame(at: 3)
        #expect(runtime.element(byKey: "autoH")?.rect[3] == 50)
        pixels.set(width: 1, height: 2, rgba: [UInt8](repeating: 127, count: 8))
        #expect(runtime.livePending)
        let refreshed = try #require(runtime.latchPostAcquireLive())
        let picture = try #require(runtime.element(byKey: "autoH"))
        #expect(picture.rect[3] == 200 && picture.target[3] == 200)
        #expect(refreshed.instances != before.instances)
        #expect(runtime.state == 1 && runtime.currentTime == 3)
        #expect(!runtime.livePending)
        #expect(runtime.latchPostAcquireLive() == nil)
    }
}
