// crates/rune/src/{runtime/cx/edr_headroom_tests,window/displays/edr_tests}.rs
import Testing
@testable import Rune

@Suite("Extended dynamic range")
struct EdrHeadroomTests {
    let active = EdrHeadroom(current: 4, potential: 16, reference: 10)

    @Test func sanitizeLimitsAndSentinels() {
        #expect(EdrHeadroom() == .sdr)
        #expect(!EdrHeadroom.sdr.isHdrActive && !EdrHeadroom.sdr.isHdrCapable)
        for bad in [Float.nan, .infinity, -.infinity, 0, -1] {
            #expect(EdrHeadroom(current: bad, potential: bad, reference: bad) == .sdr)
        }
        #expect(EdrHeadroom(current: 0.5, potential: 0.25, reference: 0.5).reference == 1)
        let raised = EdrHeadroom(current: 6, potential: 2, reference: 0)
        #expect(raised.current == 6 && raised.potential == 6 && raised.reference == nil)
        var dirty = active
        dirty.current = .nan
        dirty.potential = -1
        dirty.reference = .infinity
        #expect(dirty.sanitized() == .sdr)
    }

    @Test func rawAppleScreen() {
        let idle = EdrHeadroom.fromRawApple(current: 1, potential: 16, reference: 0)
        #expect(!idle.isHdrActive && idle.isHdrCapable && idle.reference == nil)
        #expect(EdrHeadroom.fromRawApple(current: 2.5, potential: nil, reference: nil).potential == 2.5)
        #expect(EdrHeadroom.fromRawApple(current: .infinity, potential: .nan, reference: -.infinity) == .sdr)
        #expect(EdrHeadroom.fromRawApple(current: 4, potential: 16, reference: 10) == active)
    }

    @Test func displayReportsAndLuminance() {
        #expect(EdrHeadroom.fromDisplayHdrInfo() == nil)
        #expect(EdrHeadroom.fromDisplayHdrInfo(highDynamicRange: false) == .sdr)
        #expect(EdrHeadroom.fromDisplayHdrInfo(highDynamicRange: true) == nil)
        #expect(EdrHeadroom.fromDisplayHdrInfo(current: 4, potential: 16, reference: 10,
                                               highDynamicRange: false, maxNits: 200, sdrWhiteNits: 100) == active)
        #expect(EdrHeadroom.fromDisplayHdrInfo(highDynamicRange: true, maxNits: 800, sdrWhiteNits: 100)
                == EdrHeadroom(current: 8, potential: 8))
        #expect(EdrHeadroom.fromDisplayHdrInfo(maxNits: 800, sdrWhiteNits: 100)
                == EdrHeadroom(current: 1, potential: 8))
        #expect(EdrHeadroom.fromDisplayHdrInfo(highDynamicRange: false, maxNits: 800, sdrWhiteNits: 100) == .sdr)
        #expect(EdrHeadroom.fromDisplayHdrInfo(maxNits: .nan, sdrWhiteNits: 100) == nil)
        #expect(EdrHeadroom.fromDisplayHdrInfo(maxNits: 1200, sdrWhiteNits: 0) == nil)
    }

    @Test func headlessFirstFrameAndSelectiveCommits() {
        var views = 0
        var seen: [EdrHeadroom] = []
        let rt = Runtime(state: false, viewport: Vec2(50, 50)) { read, cx in
            views += 1
            if read { seen.append(cx.edrHeadroom()) }
            return el()
        }
        rt.setEdrHeadroom(active)
        _ = rt.frame(at: 0)
        let initial = views
        rt.setEdrHeadroom(.sdr)
        _ = rt.frame(at: 0.1)
        #expect(views == initial)
        rt.update { state, _ in state = true }
        _ = rt.frame(at: 0.2)
        #expect(seen == [.sdr])
        rt.setEdrHeadroom(active)
        _ = rt.frame(at: 0.3)
        rt.setEdrHeadroom(active)
        _ = rt.frame(at: 0.4)
        #expect(seen == [.sdr, active])
        rt.update { state, _ in state = false }
        _ = rt.frame(at: 0.5)
        let before = views
        rt.setEdrHeadroom(.sdr)
        _ = rt.frame(at: 0.6)
        #expect(views == before)
        let first = Runtime(state: 0, viewport: Vec2(50, 50)) { _, cx in
            seen.append(cx.edrHeadroom())
            return el()
        }
        first.setEdrHeadroom(active)
        _ = first.frame(at: 0)
        #expect(seen.last == active)
    }

    @Test func cachedReadsSurviveUnrelatedRebuilds() {
        var memoValue = EdrHeadroom.sdr
        var regionValue = EdrHeadroom.sdr
        let rt = Runtime(state: 0, viewport: Vec2(100, 80)) { _, cx in
            let a: El<Int> = memo("headroom", deps: 1) {
                memoValue = cx.edrHeadroom()
                return el().key("a\(memoValue.current)").size(10, 10)
            }
            let b: El<Int> = region("screen") {
                regionValue = cx.edrHeadroom()
                return el().key("b\(regionValue.current)").size(10, 10)
            }
            let c: El<Int> = memo("static", deps: 1) { el().size(10, 10) }
            return col().child(a).child(b).child(c)
        }
        _ = rt.frame(at: 0)
        #expect(rt.memo.builds == 3)
        rt.update { state, _ in state += 1 }
        _ = rt.frame(at: 0.1)
        #expect(rt.memo.builds == 3)
        rt.setEdrHeadroom(active)
        _ = rt.frame(at: 0.2)
        #expect(rt.memo.builds == 5)
        #expect(memoValue == active && regionValue == active)
    }

    @Test func coalescesBurstAndSamplesAgainAtFrame() {
        var queries = 0
        var watch = EdrWatch()
        let notice = watch.onNotification(wantsRedraw: true) { queries += 1; return .reported(active) }
        #expect(notice == .requestRedraw)
        for _ in 1..<237 {
            let pending = watch.onNotification(wantsRedraw: true) { queries += 1; return .reported(active) }
            #expect(pending == .coalesced)
        }
        #expect(queries == 1 && watch.last == .sdr)
        let latest = EdrHeadroom(current: 3, potential: 10)
        let delivered = watch.flushForFrame { queries += 1; return .reported(latest) }
        #expect(delivered == latest && watch.last == latest)
        let empty = watch.flushForFrame { queries += 1; return .unverified }
        #expect(empty == nil && queries == 2)
        _ = watch.onNotification(wantsRedraw: true) { .reported(active) }
        let bounced = watch.flushForFrame { .reported(latest) }
        #expect(bounced == nil)
    }

    @Test func unavailableSurfaceDoesNotReportSDR() {
        var watch = EdrWatch()
        watch.seed(active)
        let missing = watch.onNotification(wantsRedraw: true) { .fromQuery(hasSurface: false, sample: nil) }
        #expect(missing == .unchanged && watch.isStale && watch.last == active)
        let empty = watch.flushForFrame { .noSurface }
        #expect(empty == nil && watch.isStale)
        let resumed = watch.flushForFrame { .fromQuery(hasSurface: true, sample: nil) }
        #expect(resumed == .sdr && !watch.isStale)
        let silent = watch.onNotification(wantsRedraw: false) { .reported(active) }
        #expect(silent == .silentUpdate(active) && watch.last == active)
        watch.resetArmed()
        let displayChanged = watch.flushForFrame { .unverified }
        #expect(displayChanged == .sdr)
    }

    @Test func callbacksAtFrameBoundaryAndSpecRoundTrip() {
        let handler: EdrHeadroomHandler<[EdrHeadroom]> = { state, value, _ in
            state.append(value)
            return false
        }
        let app = App(title: "EDR", size: Vec2(300, 200), state: [EdrHeadroom]()) { _, _ in el() }
        #expect(app.onEdrHeadroomHook == nil)
        let hooked = app.onEdrHeadroom(handler)
        let spec = AppWindowSpec(app: hooked)
        #expect(spec.onEdrHeadroom != nil)
        let child = SharedWindowSpec<[EdrHeadroom]>("child", title: "Child", size: app.size) { _, _ in el() }
            .onEdrHeadroom(handler)
        #expect(child.onEdrHeadroom != nil)
        let rt = hooked.headlessRuntime()
        rt.seedEdr(.reported(active))
        #expect(rt.edrHeadroom() == active && rt.state.isEmpty)
        rt.noteEdrChange { .reported(.sdr) }
        #expect(rt.edrHeadroom() == active && rt.state.isEmpty)
        let delivered = rt.flushEdr(at: 1) { .reported(.sdr) }
        #expect(delivered && rt.edrHeadroom() == .sdr && rt.state == [.sdr])
        let again = rt.flushEdr(at: 2) { .reported(.sdr) }
        #expect(!again && rt.state == [.sdr])
    }
}
