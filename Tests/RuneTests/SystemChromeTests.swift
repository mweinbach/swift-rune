// crates/rune/src/window/system_chrome_tests.rs
import Testing
@testable import Rune

@Suite struct SystemChromeTests {
    let media = SystemChrome().orientations(.all).statusBarHidden(true)
        .statusBarStyle(.light).homeIndicatorAutoHidden(true)
        .deferredSystemGestureEdges([.bottom, .right])
    let portrait = SystemChrome().orientations(.portrait).statusBarStyle(.dark)

    @Test func masksAreClosedUnderSetOperationsAndDiscardUnknownBits() {
        var all = Orientations.landscapeLeft | .portrait
        all |= .landscapeRight
        #expect(all == .allButUpsideDown)
        #expect(all.intersects(.landscape))
        #expect(!all.intersects(.portraitUpsideDown))
        all &= .landscape
        #expect(all == .landscape && all.bits == 12)
        #expect(Orientations.all.without(.landscapeRight) == [.portrait, .portraitUpsideDown, .landscapeLeft])
        #expect(Orientations.none.isEmpty)
        var edges = ScreenEdges.top | .left
        edges |= .bottom
        #expect(edges.intersects(.left))
        #expect(!edges.intersects(.right))
        edges &= [.left, .bottom, .right]
        #expect(edges == [.left, .bottom])
        #expect(ScreenEdges.all.without(edges) == [.right, .top])
        #expect(ScreenEdges.none.isEmpty)
        for raw in UInt8.min...UInt8.max {
            #expect(Orientations.fromBitsTruncate(raw).bits == (raw & 15))
            #expect(ScreenEdges.fromBitsTruncate(raw).bits == (raw & 15))
        }
    }

    @Test func everyPreferenceCombinationHasAnUnambiguousPackedValue() {
        var seen: Set<UInt16> = []
        for orientation in 0...16 {
            for edge in UInt8(0)...15 {
                for style in [StatusBarStyle.auto, .light, .dark] {
                    for mask in 0...3 {
                        let request = SystemChrome(
                            orientations: orientation == 16 ? nil : Orientations(rawValue: UInt8(orientation)),
                            statusBarHidden: mask & 1 != 0, statusBarStyle: style,
                            homeIndicatorAutoHidden: mask & 2 != 0,
                            deferredSystemGestureEdges: .init(rawValue: edge))
                        let bits = request.toPackedU16()
                        #expect(bits < 8192)
                        #expect(SystemChrome.fromPackedU16(bits) == request)
                        seen.insert(bits)
                    }
                }
            }
        }
        #expect(seen.count == 17 * 16 * 3 * 4)
        #expect(SystemChrome.fromPackedU16(0xffff).statusBarStyle == .auto)
        #expect(SystemChrome().toPackedU16() == 0)
        #expect(SystemChrome().orientations([]).toPackedU16() == 16)
        #expect(media.defaultOrientations().orientations == nil)
    }

    @Test func changesCoalesceAndMergeInCallOrder() {
        let runtime = Runtime(state: (), viewport: Vec2(320, 480)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        let changed = runtime.updateIf { _, tx in
            tx.setSystemChrome(SystemChrome())
            return false
        }
        #expect(!changed)
        #expect(runtime.takeSystemChromeChange() == nil)
        runtime.update { _, tx in
            tx.setSystemChrome(portrait)
            tx.setSystemChrome(media)
        }
        #expect(runtime.systemChrome() == media)
        #expect(runtime.takeSystemChromeChange() == media)
        #expect(runtime.takeSystemChromeChange() == nil)
        runtime.update { _, tx in tx.setSystemChrome(portrait) }
        runtime.update { _, tx in tx.setSystemChrome(media) }
        #expect(runtime.takeSystemChromeChange() == nil)
        #expect(!runtime.setSystemChrome(media))
        #expect(runtime.setSystemChrome(portrait))
        #expect(runtime.takeSystemChromeChange() == portrait)
        var base = Tx()
        base.setSystemChrome(media)
        var later = Tx()
        later.setSystemChrome(portrait)
        base.merge(later)
        #expect(base.systemChromeRequest == portrait)
        base.merge(Tx())
        #expect(base.systemChromeRequest == portrait)
    }

    @Test func prebindRequestsSurviveSeedingAndCloseSealsReadback() throws {
        let handle = WindowHandle(key: "viewer")
        #expect(handle.systemChrome() == SystemChrome())
        handle.seedSystemChrome(portrait)
        #expect(handle.systemChrome() == portrait)
        handle.setSystemChrome(media)
        handle.seedSystemChrome(SystemChrome())
        #expect(handle.systemChrome() == media)
        let pending = handle.takeExtendedHeadless()
        try #require(pending.count == 1)
        guard case .setSystemChrome(let request) = pending[0] else {
            Issue.record("expected system chrome request")
            return
        }
        #expect(request == media)
        _ = handle.markClosed()
        handle.setSystemChrome(portrait)
        #expect(handle.systemChrome() == media)
        #expect(handle.takeExtendedHeadless().isEmpty)
        let other = WindowHandle(key: "unrestricted")
        other.setSystemChrome(SystemChrome())
        other.seedSystemChrome(media)
        #expect(other.systemChrome() == SystemChrome())
    }

    @Test func buildersSeedBeforeFirstFrameAndTxUpdatesAttachedHandle() {
        var observed = SystemChrome()
        let app = App(title: "Media", state: ()) { _, cx in
            observed = cx.systemChrome()
            return el()
        }.systemChrome(media)
        let spec = AppWindowSpec(app: app).systemChrome(portrait)
        #expect(spec.systemChrome == portrait && spec.appSpec.systemChrome == portrait)
        #expect(spec.windowApp().systemChromeValue == portrait)
        let rt = app.headlessRuntime(size: Vec2(320, 480))
        let handle = WindowHandle(key: "app")
        rt.attachSystemChromeHandle(handle)
        _ = rt.frame(at: 0)
        #expect(observed == media && handle.systemChrome() == media)
        #expect(rt.takeSystemChromeChange() == nil)
        rt.update { _, tx in tx.setSystemChrome(portrait) }
        #expect(handle.systemChrome() == portrait)
    }

    @Test func invalidationOnlyTouchesReadersIncludingMemoAndRegion() {
        var memoChrome = SystemChrome()
        var regionChrome = SystemChrome()
        let rt = Runtime(state: 0, viewport: Vec2(320, 480)) { _, cx in
            let first: El<Int> = memo("first", deps: 1) {
                memoChrome = cx.systemChrome()
                return el().size(10, 10)
            }
            let second: El<Int> = region("second") {
                regionChrome = cx.systemChrome()
                return el().size(10, 10)
            }
            let other: El<Int> = memo("other", deps: 1) { el().size(10, 10) }
            return col().child(first).child(second).child(other)
        }
        _ = rt.frame(at: 0)
        #expect(rt.memo.builds == 3)
        rt.update { n, _ in n += 1 }
        _ = rt.frame(at: 0.1)
        #expect(rt.memo.builds == 3)
        #expect(rt.setSystemChrome(media))
        _ = rt.frame(at: 0.2)
        #expect(memoChrome == media && regionChrome == media && rt.memo.builds == 5)
        rt.update { _, tx in tx.setSystemChrome(portrait) }
        _ = rt.frame(at: 0.3)
        #expect(memoChrome == portrait && regionChrome == portrait && rt.memo.builds == 7)
    }
}
