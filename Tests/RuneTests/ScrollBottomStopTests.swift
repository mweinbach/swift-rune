import Testing
@testable import Rune

@MainActor
@Suite("Keyed stops for bottom-following scrolls")
struct ScrollBottomStopTests {
    private struct App {
        var rows: [(String, Float)] = [("history", 400), ("reply", 100)]
        var key: String? = "reply"
        var top: Float = 12
        var header: Float = 0
        var nested: String?
        var enabled = true
        var virtual = false
        var growth = false
        var gap: [Bool] = []
        var bottom: [Bool] = []
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0
        var reports: [ScrollPos] { monitor.positions }
        let monitor = ScrollMonitor()

        init(_ configure: (inout App) -> Void = { _ in }) {
            var app = App()
            configure(&app)
            let sink = monitor
            rt = Runtime(state: app, viewport: Vec2(240, 300 + app.header)) { s, _ -> El<App> in
                var stack: El<App> = col().key("stack").wFull()
                if s.growth { stack = stack.growth() }
                if s.virtual {
                    stack = stack.growth().instantChanges().virtualOverscan(0)
                        .virtualRows(count: s.rows.count, estimatedRowHeight: 50,
                            key: { $0.rows[$1].0 }) { app, row in
                                col().wFull().h(app.rows[row].1)
                                    .child(el().key("body").size(24, 16))
                            }
                        .virtualRowHeights { $0.rows[$1].1 }
                } else {
                    for (key, height) in s.rows {
                        stack = stack.child(col().key(key).wFull().h(height)
                            .child(el().key("body").size(24, 16)))
                    }
                    if let nested = s.nested {
                        stack = stack.child(col().key("nested").wFull().h(80).scrollY(stickBottom: false)
                            .child(el().key(nested).wFull().h(600)))
                    }
                }
                var viewport: El<App> = col().key("scroll").size(240, 300).scrollY(stickBottom: s.enabled)
                    .onAtBottomIf { $0.bottom.append($1); return false }
                    .onScrollTailGapIf(0) { $0.gap.append($1); return false }
                    .onScrollOffset { sink.positions.append($0) }.child(stack)
                if let key = s.key { viewport = viewport.stickBottomStopAt(key, topOffset: s.top) }
                return col().sizeFull().child(el().wFull().h(s.header)).child(viewport)
            }
            frame()
            frame()
        }

        func frame() {
            time += 1.0 / 60
            rt.frame(at: time)
        }

        func update(_ f: (inout App, inout Tx) -> Void) {
            rt.update(at: time) { f(&$0, &$1) }
            frame()
        }

        var offset: Double { rt.scrollOffsetF64(forKey: "scroll")?.y ?? -1 }
        var maxY: Double { rt.scrollMaxF64(forKey: "scroll")?.y ?? -1 }
        var pinned: Bool { rt.scrollPinned(forKey: "scroll") == true }
        func top(_ key: String) throws -> Float {
            try #require(rt.elements().first { !$0.exiting && $0.key == key }).rect[1]
        }
    }

    private final class ScrollMonitor { var positions: [ScrollPos] = [] }

    @Test func builderClearsEmptyKeysAndNormalizesNonfiniteInsets() {
        var view: El<Void> = col().stickBottomStopAt("reply", .nan)
        #expect(view.scrollBottomStop?.topOffset == 0)
        view.setStickBottomStopAt("reply", topOffset: -3)
        #expect(view.scrollBottomStop?.topOffset == -3)
        view.setStickBottomStopAt("")
        #expect(view.scrollBottomStop == nil)
    }

    @Test func equalityKeepsFollowingAndCrossingLandsBeforePaint() throws {
        let d = Driver { $0.header = 40; $0.top = 16 }
        #expect(d.pinned && d.offset == 200 && d.maxY == 200)
        d.update { app, _ in app.rows[1].1 = 284 }
        #expect(d.pinned && d.offset == 384)
        d.update { app, _ in app.rows[1].1 = 420 }
        #expect(!d.pinned && d.offset == 384 && d.maxY == 520)
        #expect(try abs(d.top("reply") - 56) < 0.03)
        let last = try #require(d.reports.last)
        #expect(last.source == .programmatic && last.offset.y == 384)
        d.frame()
        #expect(d.rt.state.bottom.last == false && d.rt.state.gap.last == true)
        d.update { app, _ in app.rows[1].1 = 600 }
        #expect(!d.pinned && d.offset == 384)
        #expect(try abs(d.top("reply") - 56) < 0.03)
    }

    @Test func tinyOverflowDoesNotRepinUntilManualScroll() {
        let d = Driver { $0.top = 0; $0.rows[1].1 = 300 }
        #expect(d.pinned && d.offset == 400)
        d.update { app, _ in app.rows[1].1 = 300.25 }
        #expect(!d.pinned && d.offset == 400)
        d.frame()
        #expect(!d.pinned)
        d.rt.wheel(WheelEvent(dy: -40), at: Vec2(100, 150), now: d.time)
        d.frame()
        #expect(d.pinned)
        d.update { app, _ in app.rows[1].1 = 420 }
        #expect(d.pinned && d.offset == 520)
        let first = Driver { $0.rows = [("reply", 200)] }
        #expect(first.pinned && first.offset == 0)
        first.update { app, _ in app.rows[0].1 = 420 }
        #expect(!first.pinned && first.offset == 0 && first.maxY == 120)
    }

    @Test func manualCommandsOverrideGuardAndChangingOrOmittingTheKeyRearmsIt() {
        let d = Driver { $0.top = 0 }
        d.update { app, tx in app.rows[1].1 = 450; tx.scrollToBottomInstant("scroll") }
        #expect(d.pinned && d.offset == 550)
        d.update { app, _ in app.rows[1].1 = 650 }
        #expect(d.pinned && d.offset == 750)
        d.update { app, _ in app.rows.append(("next", 120)); app.key = "next" }
        #expect(d.pinned && d.offset == 870)
        d.update { app, _ in app.rows[2].1 = 400 }
        #expect(!d.pinned && d.offset == 1_050)
        d.update { _, tx in tx.scrollToBottomInstant("scroll") }
        #expect(d.pinned && d.offset == 1_150)
        d.update { app, _ in app.key = nil; app.rows[2].1 = 500 }
        #expect(d.pinned && d.offset == 1_250)
        d.update { app, _ in app.key = "next" }
        #expect(!d.pinned && d.offset == 1_050)
        let manual = Driver()
        manual.update { app, tx in app.rows[1].1 = 450; tx.scrollToY("scroll", 120) }
        #expect(!manual.pinned && manual.offset == 120)
    }

    @Test func missingAndNestedTargetsAreIgnoredButScopedKeysWork() {
        for key in ["missing", "", "inner"] {
            let d = Driver { $0.key = key; $0.nested = "inner"; $0.top = 180 }
            d.update { app, _ in app.rows[1].1 = 650 }
            #expect(d.pinned && d.offset == d.maxY)
        }
        let d = Driver { $0.key = "reply/body"; $0.top = 20 }
        d.update { app, _ in app.rows[1].1 = 400 }
        #expect(!d.pinned && d.offset == 380)
    }

    @Test func hugeAppendMountsTheGuardedVirtualRowImmediately() throws {
        for key in ["reply", "reply/body"] {
            let d = Driver {
                $0.virtual = true
                $0.key = key
                $0.rows = (0..<20).map { ("p\($0)", 50) } + [("reply", 100)]
            }
            #expect(d.pinned && d.offset == 800)
            d.update { app, _ in app.rows += (0..<2_000).map { ("new\($0)", 50) } }
            #expect(!d.pinned && d.offset == 988)
            #expect(try abs(d.top("reply") - 12) < 0.05)
            d.frame()
            #expect(!d.pinned && d.offset == 988)
        }
    }

    @Test func animatedGrowthStopsWhenThePresentedBottomCrossesTheViewport() throws {
        let d = Driver {
            $0.growth = true
            $0.top = 0
            $0.rows = [("history", 350), ("reply", 100)]
        }
        for _ in 0..<120 { d.frame() }
        #expect(d.pinned)
        d.update { app, tx in
            app.rows[1].1 = 500
            tx.animated()
        }
        for _ in 0..<180 {
            let top = try d.top("reply")
            try #require(top >= -0.05)
            if !d.pinned { try #require(abs(top) < 0.05) }
            d.frame()
        }
        #expect(!d.pinned && abs(d.offset - 350) < 0.05)
    }

    @Test func scrollSettersPreserveVerticalFollowOnlyWhenSupported() {
        var view: El<Void> = col()
        view.setScroll(ScrollSpec(stickBottom: true))
        #expect(view.layout.scrollAxes == .vertical && view.layout.stickBottom && view.layout.clipOverflow)
        view.setScrollXY()
        #expect(view.layout.scrollAxes == .both && view.layout.stickBottom && view.layout.clipOverflow)
        view.setScrollX()
        #expect(view.layout.scrollAxes == .horizontal && !view.layout.stickBottom && view.layout.clipOverflow)
        view.setScroll(ScrollSpec(stickBottom: false))
        #expect(view.layout.scrollAxes == .vertical && !view.layout.stickBottom)
    }
}
