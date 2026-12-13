import Testing
@testable import Rune

@Suite("Drawable acquisition accounting and quiet origins")
struct SurfaceAcquisitionTests {
    @Test func onlySuccessfulOutdatedReconfigurationsCount() throws {
        for (attempts, succeeds) in [(0, false), (2, false), (1, true)] {
            let meter = SurfaceMeter(name: "redraw")
            var calls = 0
            let result: Result<Int, WindowMissed> = acquireSurfaceCheckedWith(
                gpuLost: false, width: 160, height: 90, configured: true, reconfigures: UInt32(attempts),
                meter: meter, occluded: false,
                getTexture: {
                    calls += 1
                    return succeeds && calls > 1 ? .success(calls) : .failure(.outdated)
                },
                reconfigure: { .success(()) })
            let counts = meter.totalsSnapshot()
            #expect(calls == attempts + 1)
            #expect(counts.configures == UInt64(succeeds ? 1 : calls))
            #expect(counts.outdated == counts.configures)
            if succeeds { #expect(try result.get() == calls) }
            else { #expect(result == .failure(.outdated)) }
        }
        let meter = SurfaceMeter(name: "refusal")
        let result: Result<Int, WindowMissed> = acquireSurfaceCheckedWith(
            gpuLost: false, width: 20, height: 40, configured: true, reconfigures: 1,
            meter: meter, occluded: false, getTexture: { .failure(.outdated) },
            reconfigure: { .failure(SurfaceConfigureError(kind: .refused, message: "unsupported")) })
        #expect(result == .failure(.unconfigured))
        #expect(meter.totalsSnapshot().configures == 0)
        #expect(meter.totalsSnapshot().outdated == 1)
    }

    @Test func metalBackpressureAndOcclusionAreSkippedWithoutHidingRealTimeouts() {
        let meter = SurfaceMeter(name: "pressure")
        var reasons: [SurfaceTimeoutCause] = []
        let events: [(WindowMissed, SurfaceTimeoutCause)] = [
            (.occluded, .other), (.timeout, .slotBusy), (.timeout, .nextDrawableNil), (.timeout, .other)
        ]
        for (miss, cause) in events {
            let result: Result<Int, WindowMissed> = acquireSurfaceCheckedWith(
                gpuLost: false, width: 50, height: 40, configured: true, reconfigures: 1,
                meter: meter, occluded: false, skipOccludedFailure: true,
                classifyTimeout: { cause }, onTimeout: { reasons.append($0) },
                getTexture: { .failure(miss) }, reconfigure: {
                    Issue.record("Only outdated frames should trigger a reconfiguration")
                    return .success(())
                })
            #expect(result == .failure(miss))
        }
        #expect(reasons == [.slotBusy, .nextDrawableNil, .other])
        let counts = meter.totalsSnapshot()
        #expect(counts.skipped == 2 && counts.timeouts == 2 && counts.occluded == 0)
    }

    @Test func originSurvivesAnEarlyDrawAndIsConsumedOnlyOnce() {
        for app in [false, true] {
            var state = WindowTimerFrame()
            #expect(state.isIdle)
            if app { state.askedQuietApp() } else { state.askedQuiet(now: 2) }
            state.drawn()
            #expect(state.isQuiet && state.owed == nil)
            let origin = state.takeQuietOrigin()
            #expect(origin == (app ? .app : .timer))
            #expect(state.isIdle)
            let exhausted = state.takeQuietOrigin()
            #expect(exhausted == nil)
        }
    }

    @Test func appAndTimerWakesInvalidateQuietComparisonWithoutErasingTimerDebt() {
        var state = WindowTimerFrame()
        state.askedQuietApp()
        state.askedQuietApp()
        #expect(state.isIdle)
        state.askedQuietApp()
        state.askedQuiet(now: 5)
        #expect(!state.isQuiet && state.owed == 5)
        state.drawn()
        state.askedQuiet(now: 6)
        state.askedQuietApp()
        #expect(!state.isQuiet && state.owed == 6)
        state.drawn()
        state.askedQuietApp()
        state.stalledAgain(now: 7)
        #expect(!state.isQuiet && state.owed == 7)
        state.drawn()
        state.askedQuietApp()
        state.noLongerQuiet()
        #expect(state.isIdle)
    }
}
