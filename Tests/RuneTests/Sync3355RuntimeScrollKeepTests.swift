import Foundation
import Testing
@testable import Rune
@testable import RuneMotion

/// Upstream sync 3355 (1f3a96306..dc55e616e), S1 scroll slice: `Tx::keep_on_screen` against a
/// pinned `stick_bottom` end (a1c125853, 7f30e7619) and `on_visible` for elements larger than
/// the window (0f5aea78a).
@Suite("Upstream Sync 3355 Runtime Scroll: keep_on_screen, stick_bottom & visible")
struct Sync3355RuntimeScrollKeepTests {

    // MARK: - Helpers

    private final class Clock {
        var t: Double = 0
        func step<S>(_ rt: Runtime<S>, _ dt: Double) {
            t += dt
            _ = rt.frame(at: t)
        }
    }

    private static func y<S>(_ rt: Runtime<S>, _ key: String) -> Float {
        rt.elements().first { $0.key == key && !$0.exiting }!.rect[1]
    }

    private static func pinned<S>(_ rt: Runtime<S>, _ key: String = "scroll") -> Bool {
        guard let path = rt.element(byKey: key)?.path else { return false }
        return rt.wasPinnedToBottom.contains(path)
    }

    // MARK: - 0f5aea78a visible.rs

    @Test("visible_tests: half_of_it_or_half_the_window_counts (elements taller or wider than the window)")
    func halfOfItOrHalfTheWindowCounts() {
        let view: (Float, Float) = (400, 200)
        #expect(VisibleGeometry.onScreen([0, 150, 400, 100], view: view))
        #expect(!VisibleGeometry.onScreen([0, 151, 400, 100], view: view))
        #expect(VisibleGeometry.onScreen([0, -400, 400, 1000], view: view), "taller than the window, covering it")
        #expect(VisibleGeometry.onScreen([0, -400, 150, 1000], view: view), "taller than the window, narrower than half of it")
        #expect(!VisibleGeometry.onScreen([0, 101, 150, 1000], view: view), "taller than the window, under half its height showing")
        #expect(VisibleGeometry.onScreen([-400, 0, 1000, 80], view: view), "wider than the window, shorter than half of it")
        #expect(!VisibleGeometry.onScreen([0, 200, 400, 100], view: view))
    }

    // MARK: - a1c125853 fold_glide.rs

    /// Exact reproducer for upstream issue #3097: a `stick_bottom` viewport pinned to its end
    /// opens a `fold_glide` row with `Tx::keep_on_screen("hdr")` vs without a keep.
    private static func pinnedFoldView(_ open: Bool) -> El<Bool> {
        var group: El<Bool> = col().key("group").wFull().child(el().key("hdr").wFull().h(28))
        if open {
            group = group.child(col().key("steps").wFull()
                .children((0..<4).map { k in el().key("step-\(k)").wFull().h(28) }))
        }
        let stack: El<Bool> = col().key("stack").wFull().growth(GrowthSpec()).children([
            el().key("before").wFull().h(400),
            col().key("turn").wFull().foldGlide(Spring(duration: 0.3, bounce: 0)).child(group),
            el().key("after").wFull().h(100),
        ])
        return col().key("scroll").size(300, 300).scroll(ScrollSpec(stickBottom: true)).child(stack)
    }

    private static func makeRuntime(_ view: @escaping (Bool) -> El<Bool>) -> Runtime<Bool> {
        Runtime<Bool>(state: false, viewport: Vec2(300, 300), pixelScale: 1.0, systemDark: true) { open, _ in
            view(open)
        }
    }

    @Test("fold_glide: keep_on_screen_holds_fold_header_when_stick_bottom_starts_pinned")
    func keepOnScreenHoldsFoldHeaderWhenStickBottomStartsPinned() {
        // With explicit `keepOnScreen("hdr")`: unpins and holds the header still on every frame.
        do {
            let rt = Self.makeRuntime(Self.pinnedFoldView)
            let clock = Clock()
            _ = rt.frame(at: 0)
            for _ in 0..<4 { clock.step(rt, 1.0 / 60.0) }
            #expect(Self.pinned(rt))
            let before = Self.y(rt, "hdr")
            #expect(abs(before - 172) < 0.5, "starts at 172 pt: \(before)")

            rt.update(at: clock.t) { open, tx in
                open = true
                tx.keepOnScreen("hdr")
            }
            for f in 0..<90 {
                clock.step(rt, 1.0 / 60.0)
                let y = Self.y(rt, "hdr")
                #expect(abs(y - before) < 0.5, "frame \(f): kept header drifted from \(before) to \(y)")
            }
            #expect(!Self.pinned(rt), "viewport unpinned cleanly to hold header")
            #expect(!rt.isAnimating, "fold settled")
        }

        // Without `keepOnScreen`: default behavior rides up from the pinned end on its spring.
        do {
            let rt = Self.makeRuntime(Self.pinnedFoldView)
            let clock = Clock()
            _ = rt.frame(at: 0)
            for _ in 0..<4 { clock.step(rt, 1.0 / 60.0) }
            rt.update(at: clock.t) { open, _ in open = true }
            var ys: [Float] = []
            for _ in 0..<90 {
                clock.step(rt, 1.0 / 60.0)
                ys.append(Self.y(rt, "hdr"))
            }
            #expect(Self.pinned(rt), "default fold stays pinned to end")
            #expect(ys[0] > 60.5 && ys[0] < 172, "default fold glides up rather than snapping: \(ys.prefix(6))")
            #expect(abs(ys.last! - 60) < 0.5, "default fold rides up by 112 pt: \(ys.last!)")
        }
    }

    // 1. virtual_rows + whole_rows where the row only gets fold_glide in the commit that opens it.
    private static func virtualLateGlide(_ open: Bool) -> El<Bool> {
        let rows: El<Bool> = col().key("stack").wFull().growth(GrowthSpec()).wholeRows()
            .virtualRows(60, 40, key: { _, i in "r\(i)" }, build: { _, i in
                if i != 56 { return el().wFull().h(40) }
                var group: El<Bool> = col().key("group").wFull().child(el().key("hdr").wFull().h(28))
                if open {
                    group = group.child(col().key("steps").wFull()
                        .children((0..<20).map { k in el().key("step-\(k)").wFull().h(28) }))
                }
                let row: El<Bool> = col().wFull().child(group)
                return open ? row.foldGlide(Spring(duration: 0.3, bounce: 0)) : row
            })
        return col().key("scroll").size(300, 300).scroll(ScrollSpec(stickBottom: true)).child(rows)
    }

    // 2. virtual_rows + whole_rows with a nested growth stack + fold_glide inside a virtual row.
    private static func virtualNestedGrowth(_ open: Bool) -> El<Bool> {
        let keys = ["before", "turn", "after"]
        let rows: El<Bool> = col().key("stack").wFull().growth(GrowthSpec()).wholeRows()
            .virtualRows(3, 100, key: { _, i in keys[i] }, build: { _, i in
                switch i {
                case 0:
                    return el().wFull().h(400)
                case 1:
                    var group: El<Bool> = col().key("group").wFull().child(el().key("hdr").wFull().h(28))
                    if open {
                        group = group.child(col().key("steps").wFull()
                            .children((0..<4).map { k in el().key("step-\(k)").wFull().h(28) }))
                    }
                    return col().key("inner_stack").wFull().growth(GrowthSpec())
                        .child(col().key("inner_fold").wFull().foldGlide(Spring(duration: 0.3, bounce: 0)).child(group))
                default:
                    return el().wFull().h(100)
                }
            })
        return col().key("scroll").size(300, 300).scroll(ScrollSpec(stickBottom: true)).child(rows)
    }

    // 3. Growth stack inside a wrapper column under a stick_bottom viewport.
    private static func wrappedStack(_ open: Bool) -> El<Bool> {
        var group: El<Bool> = col().key("group").wFull().child(el().key("hdr").wFull().h(28))
        if open {
            group = group.child(col().key("steps").wFull()
                .children((0..<4).map { k in el().key("step-\(k)").wFull().h(28) }))
        }
        let stack: El<Bool> = col().key("stack").wFull().growth(GrowthSpec()).children([
            el().key("before").wFull().h(400),
            col().key("turn").wFull().foldGlide(Spring(duration: 0.3, bounce: 0)).child(group),
            el().key("after").wFull().h(100),
        ])
        return col().key("scroll").size(300, 300).scroll(ScrollSpec(stickBottom: true))
            .child(col().key("wrap").wFull().child(stack))
    }

    private static func checkHeld(_ label: String, _ view: @escaping (Bool) -> El<Bool>) {
        let rt = makeRuntime(view)
        let clock = Clock()
        _ = rt.frame(at: 0)
        for _ in 0..<4 { clock.step(rt, 1.0 / 60.0) }
        #expect(pinned(rt), "\(label): starts pinned")
        let before = y(rt, "hdr")
        rt.update(at: clock.t) { open, tx in
            open = true
            tx.keepOnScreen("hdr")
        }
        for f in 0..<90 {
            clock.step(rt, 1.0 / 60.0)
            let now = y(rt, "hdr")
            #expect(abs(now - before) < 0.5, "\(label) frame \(f): header drifted from \(before) to \(now)")
        }
        #expect(!pinned(rt), "\(label): unpinned cleanly")
        #expect(!rt.isAnimating, "\(label): settled")
    }

    @Test("fold_glide: keep_on_screen_holds_header_in_pinned_virtual_list_and_late_fold_glide")
    func keepOnScreenHoldsHeaderInPinnedVirtualListAndLateFoldGlide() {
        Self.checkHeld("virtual_late_glide", Self.virtualLateGlide)
        Self.checkHeld("virtual_nested_growth", Self.virtualNestedGrowth)
        Self.checkHeld("wrapped_stack", Self.wrappedStack)
    }

    @Test("fold_glide: keep_on_screen_on_row_above_fold_unpins_while_row_below_keeps_end")
    func keepOnScreenOnRowAboveFoldUnpinsWhileRowBelowKeepsEnd() {
        // Keep on a row above the fold: unpins and holds both the row above and the fold's header.
        do {
            let rt = Self.makeRuntime(Self.pinnedFoldView)
            let clock = Clock()
            _ = rt.frame(at: 0)
            for _ in 0..<4 { clock.step(rt, 1.0 / 60.0) }
            let before = Self.y(rt, "before")
            rt.update(at: clock.t) { open, tx in
                open = true
                tx.keepOnScreen("before")
            }
            for f in 0..<90 {
                clock.step(rt, 1.0 / 60.0)
                #expect(abs(Self.y(rt, "before") - before) < 0.5, "frame \(f): row above drifted")
            }
            #expect(!Self.pinned(rt))
        }

        // Keep on a row below the fold: the fold rides up from the end while `after` stays put.
        do {
            let rt = Self.makeRuntime(Self.pinnedFoldView)
            let clock = Clock()
            _ = rt.frame(at: 0)
            for _ in 0..<4 { clock.step(rt, 1.0 / 60.0) }
            let afterY = Self.y(rt, "after")
            rt.update(at: clock.t) { open, tx in
                open = true
                tx.keepOnScreen("after")
            }
            for f in 0..<90 {
                clock.step(rt, 1.0 / 60.0)
                #expect(abs(Self.y(rt, "after") - afterY) < 0.5, "frame \(f): row below drifted")
            }
            #expect(Self.pinned(rt))
        }
    }

    // MARK: - 7f30e7619 sticky_tests.rs

    private struct CollapseState {
        var collapsed: Bool
        var extra: Int
    }

    private static func collapseView(_ s: CollapseState) -> El<CollapseState> {
        var group: El<CollapseState> = col().key("group").wFull()
            .child(el().key("hdr").wFull().h(30).stickyTop(0))
        if !s.collapsed {
            group = group.child(el().key("body").wFull().h(400))
        }
        var stack: El<CollapseState> = col().key("stack").wFull().growth(GrowthSpec())
            .child(el().key("before").wFull().h(200))
            .child(group)
            .child(el().key("after").wFull().h(120))
        for i in 0..<s.extra {
            stack = stack.child(el().key("extra-\(i)").wFull().h(50))
        }
        return col().key("scroll").size(300, 200).scroll(ScrollSpec(stickBottom: true)).child(stack)
    }

    @Test("sticky: keep_clamped_by_bottom_end_repins_stick_bottom_and_follows_new_growth")
    func keepClampedByBottomEndRepinsStickBottomAndFollowsNewGrowth() {
        // Both appending during the collapse spring tail (120 frames) and after full settle
        // (360 frames) must stay pinned to the bottom and follow newly appended growth rows.
        for settleFrames in [120, 360] {
            let rt = Runtime<CollapseState>(
                state: CollapseState(collapsed: false, extra: 0),
                viewport: Vec2(300, 200), pixelScale: 1.0, systemDark: true
            ) { s, _ in Self.collapseView(s) }
            let clock = Clock()
            _ = rt.frame(at: 0)
            rt.update(at: clock.t) { _, tx in tx.scrollToY("scroll", 400) }
            for _ in 0..<40 { clock.step(rt, 1.0 / 60.0) }
            #expect(!Self.pinned(rt))

            rt.update(at: clock.t) { s, tx in
                s.collapsed = true
                tx.keepOnScreen("hdr")
            }
            for _ in 0..<settleFrames { clock.step(rt, 1.0 / 120.0) }
            #expect(Self.pinned(rt), "settle=\(settleFrames): end clamp re-pins stick_bottom")
            #expect(!rt.scrollRequestsState.hasKeeps, "settle=\(settleFrames): end clamp releases stale keep")

            rt.update(at: clock.t) { s, _ in s.extra = 2 }
            for _ in 0..<60 { clock.step(rt, 1.0 / 60.0) }
            let last = rt.elements().first { $0.key == "extra-1" && !$0.exiting }!
            #expect(abs(last.rect[1] + last.rect[3] - 200) < 1.0, "settle=\(settleFrames): followed new rows: \(last.rect)")
            #expect(Self.pinned(rt), "settle=\(settleFrames): remains pinned after growth")
        }
    }
}
