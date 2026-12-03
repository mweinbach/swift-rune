import Foundation
import Testing
import RuneMotion
@testable import Rune

/// Upstream 4cea3d170 (`tests/integration/virtual_sticky_headers.rs`,
/// `el/virtual_list/sticky_tests.rs`, `runtime/scroll/sticky_virtual_tests.rs`) and be8ea79a7
/// (`tests/integration/sticky.rs` streaming tail climb assertions).
@Suite("Sync3355 runtime virtual: sticky section headers across virtual rows (4cea3d170, be8ea79a7)", .serialized)
struct Sync3355RuntimeVirtualStickyHeadersTests {
    final class Log: @unchecked Sendable {
        var hits: [String] = []
        var views = 0
        var built: [Int] = []
    }

    private struct Clock {
        var t: Double = 0
        mutating func next() -> Double {
            t += 1.0 / 120.0
            return t
        }
    }

    private func settle<S>(_ rt: Runtime<S>, _ clock: inout Clock, frames: Int = 60) {
        for _ in 0..<frames { _ = rt.frame(at: clock.next()) }
    }

    private func scroll<S>(_ rt: Runtime<S>, to y: Float, _ clock: inout Clock, key: String = "scroll") {
        rt.update(at: clock.t) { _, tx in tx.scrollToInstant(key, x: 0, y: y) }
        settle(rt, &clock, frames: 12)
    }

    private func find<S>(_ rt: Runtime<S>, _ key: String) -> ElementInfo? {
        rt.element(byKey: key)
    }

    private func rect<S>(_ rt: Runtime<S>, _ key: String) -> [Float] {
        find(rt, key)?.rect ?? [.nan, .nan, .nan, .nan]
    }

    private func near(_ a: [Float], _ b: [Float], _ tol: Float = 0.05) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < tol }
    }

    private func groupedRuntime(_ log: Log) -> Runtime<Int> {
        // 3,000 flat rows in 3 sections of 1,000: headers at 0, 1000, 2000 (30pt), items 20pt.
        Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let list: El<Int> = col().key("list").wFull().growth()
                .virtualRows(3000, 20, key: { _, i in i % 1000 == 0 ? "hdr-\(i / 1000)" : "item-\(i)" }) { _, i in
                    if i % 1000 == 0 {
                        let sec = i / 1000
                        return row().wFull().h(30).bg(Color(r: 0.24, g: 0.24, b: 0.3, a: 1)).stickyTop(0)
                            .onClick { _, _ in log.hits.append("hdr-\(sec)") }
                            .child(el().key("hdr-\(sec)-btn").w(60).h(24).bg(Color(r: 0.3, g: 0.4, b: 0.8, a: 1))
                                .onClick { _, _ in log.hits.append("hdr-\(sec)-btn") })
                            .child(text("Section \(sec)"))
                    }
                    return el().wFull().h(20).bg(Color(r: 0.18, g: 0.18, b: 0.2, a: 1))
                        .onClick { _, _ in log.hits.append("item-\(i)") }
                        .child(text("Item \(i)"))
                }
                .virtualStickyHeaders([0, 1000, 2000])
                .virtualOverscan(0.5, 0.25)
            return col().wFull().hFull().child(col().key("scroll").w(300).h(200).scrollY(stickBottom: false).child(list))
        }
    }

    // MARK: - VirtualList bookkeeping (el/virtual_list/sticky_tests.rs)

    @Test("virtual_list_pinned_header_and_section_bounds")
    func pinnedHeaderAndSectionBounds() {
        var v = RuntimeVirtualListState()
        v.gap = 4
        v.lastKeys = (0..<100).map { "r\($0)" }
        v.measuredByKey["r0"] = 30
        v.measuredByKey["r40"] = 30
        v.measuredByKey["r41"] = 30
        let (prefix, _) = v.computeOffsets(estimated: 20)
        let changed = v.setStickyHeaders([0, 40, 41, 200])
        let unchanged = v.setStickyHeaders([0, 40, 41, 200])
        #expect(changed)
        #expect(!unchanged)
        #expect(v.isStickyHeader(0))
        #expect(v.isStickyHeader(40))
        #expect(!v.isStickyHeader(1))

        // Section 0 spans rows 0..40.
        #expect(v.sectionEnd(0, prefix: prefix) == v.rowEnd(40, prefix: prefix))
        // Empty section at 40 (next header at 41): its end is row 40's bottom.
        #expect(v.sectionEnd(40, prefix: prefix) == prefix[40] + 30)
        // Final valid section at 41 (index 200 is out of bounds and ignored) runs to the end.
        #expect(v.sectionEnd(41, prefix: prefix) == v.rowEnd(100, prefix: prefix))
        #expect(v.sectionEnd(1, prefix: prefix) == nil)
        #expect(v.sectionEnd(200, prefix: prefix) == nil)

        func place(_ r: Range<Int>) {
            v.lastMountedRange = r
            v.pinnedHeader = v.computePinnedHeader(mounted: r)
        }
        place(0..<20)
        #expect(v.pinnedHeader == nil)
        #expect(v.isMounted(0) && !v.isMounted(25))
        place(15..<35)
        #expect(v.pinnedHeader == 0)
        #expect(v.isMounted(0) && !v.isMounted(14))
        #expect(v.mountedIndices.first == 0)
        place(40..<60)
        #expect(v.pinnedHeader == nil)
        place(50..<80)
        #expect(v.pinnedHeader == 41)
        #expect(v.isMounted(41) && !v.isMounted(40) && !v.isMounted(0))
    }

    @Test("El.virtualStickyHeaders sorts, deduplicates and drops negative indices; empty clears")
    func stickyHeaderBuilderNormalizes() {
        let e: El<Int> = col().virtualStickyHeaders([100, 0, 100, 9999, -3])
        #expect(e.virtualStickyHeaderRows == [0, 100, 9999])
        #expect((col() as El<Int>).virtualStickyHeaders([Int]()).virtualStickyHeaderRows == nil)
        #expect((col() as El<Int>).virtualStickyHeaders(3, 1).virtualStickyHeaderRows == [1, 3])
    }

    @Test("memo_reuse_detects_virtual_sticky_headers_changes")
    func memoReuseDetectsStickyHeaderChanges() {
        struct S { var headers: [Int] = [] }
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 120), pixelScale: 1) { s, _ in
            let list: El<S> = memo("list", 0) {
                col().key("rows").wFull().growth()
                    .virtualRows(100, 20, key: { _, i in "r\(i)" }) { _, i in el().wFull().h(20).child(text("Row \(i)")) }
                    .virtualOverscan(0.25, 0.1)
            }.virtualStickyHeaders(s.headers)
            return col().wFull().hFull().child(col().key("scroll").w(200).h(120).scrollY(stickBottom: false).child(list))
        }
        var clock = Clock()
        _ = rt.frame(at: 0)
        scroll(rt, to: 600, &clock)
        #expect(find(rt, "r0") == nil, "r0 unmounted without sticky headers")
        rt.update(at: clock.t) { s, _ in s.headers = [0, 50] }
        settle(rt, &clock, frames: 12)
        let r0 = find(rt, "r0")
        #expect(r0 != nil, "r0 pinned immediately")
        #expect(r0?.rect[1] == 0)
    }

    // MARK: - Integration (tests/integration/virtual_sticky_headers.rs)

    @Test("flat_virtual_rows_sticky_headers_stay_mounted_pinned_push_out_and_scroll_back")
    func flatStickyHeadersPinPushOutAndScrollBack() {
        let log = Log()
        let rt = groupedRuntime(log)
        var clock = Clock()
        _ = rt.frame(at: 0)
        settle(rt, &clock)

        let h0 = find(rt, "hdr-0")
        #expect(h0?.rect == [0, 0, 300, 30])
        #expect(h0?.stuck == 0)

        // Far past section 0's header: early items unmount, hdr-0 stays pinned at y=0.
        scroll(rt, to: 5000, &clock)
        #expect(find(rt, "item-1") == nil, "item-1 should be outside the mounted window")
        #expect(find(rt, "item-100") == nil, "item-100 should be outside the mounted window")
        let pinned = find(rt, "hdr-0")
        #expect(pinned?.rect == [0, 0, 300, 30], "hdr-0 stays pinned at viewport top far into section 0")
        #expect(abs((pinned?.stuck ?? 0) - 5000) < 0.05, "stuck shift tracks distance from row 0: \(pinned?.stuck ?? .nan)")

        // Section 0: 30 + 999 * 20 = 20010pt. At 19980 hdr-1 arrives right below hdr-0.
        scroll(rt, to: 19980, &clock)
        #expect(abs(rect(rt, "hdr-0")[1]) < 0.05, "hdr-0 still flush at top: \(rect(rt, "hdr-0"))")
        #expect(abs(rect(rt, "hdr-1")[1] - 30) < 0.05, "hdr-1 kisses hdr-0 bottom: \(rect(rt, "hdr-1"))")

        // 12pt deeper, hdr-1 pushes hdr-0 up to y=-12.
        scroll(rt, to: 19992, &clock)
        #expect(abs(rect(rt, "hdr-0")[1] + 12) < 0.05, "hdr-0 pushed up smoothly: \(rect(rt, "hdr-0"))")
        #expect(abs(rect(rt, "hdr-1")[1] - 18) < 0.05, "hdr-1 directly underneath hdr-0: \(rect(rt, "hdr-1"))")

        scroll(rt, to: 20010, &clock)
        #expect(abs(rect(rt, "hdr-1")[1]) < 0.05, "hdr-1 takes over at top: \(rect(rt, "hdr-1"))")

        scroll(rt, to: 25000, &clock)
        #expect(find(rt, "hdr-0") == nil, "hdr-0 unmounts once well into section 1")
        #expect(find(rt, "hdr-1")?.rect == [0, 0, 300, 30], "hdr-1 stays pinned deep in section 1")

        // Scrolling back up into the push-back transition re-mounts hdr-0.
        scroll(rt, to: 19992, &clock)
        #expect(abs(rect(rt, "hdr-0")[1] + 12) < 0.05, "hdr-0 slides back in when scrolling up: \(rect(rt, "hdr-0"))")
        #expect(abs(rect(rt, "hdr-1")[1] - 18) < 0.05, "hdr-1 backs down below hdr-0: \(rect(rt, "hdr-1"))")

        scroll(rt, to: 5000, &clock)
        #expect(find(rt, "hdr-0")?.rect == [0, 0, 300, 30])
        scroll(rt, to: 0, &clock)
        #expect(find(rt, "hdr-0")?.rect == [0, 0, 300, 30])
        #expect(find(rt, "hdr-0")?.stuck == 0, "back at natural position with zero shift")
    }

    @Test("pinned_virtual_header_hit_tests_and_paints_above_scrolled_rows")
    func pinnedHeaderHitTestsAboveScrolledRows() {
        let log = Log()
        let rt = groupedRuntime(log)
        var clock = Clock()
        _ = rt.frame(at: 0)
        settle(rt, &clock)
        scroll(rt, to: 5000, &clock)

        func click(_ x: Float, _ y: Float) {
            rt.pointerMove(to: Vec2(x, y), at: clock.t)
            rt.pointerDown(at: Vec2(x, y), at: clock.t)
            rt.pointerUp(at: Vec2(x, y), at: clock.next())
            _ = rt.frame(at: clock.next())
        }
        click(20, 12)
        #expect(log.hits == ["hdr-0-btn"], "button inside pinned header wins hit test: \(log.hits)")
        click(200, 15)
        #expect(log.hits == ["hdr-0-btn", "hdr-0"], "pinned header body wins over scrolled row below: \(log.hits)")
        click(200, 50)
        #expect(log.hits.count == 3)
        #expect(log.hits.last?.hasPrefix("item-") == true, "clicking below pinned header hits scrolled item: \(log.hits)")
    }

    @Test("virtual_sticky_headers_respect_inset_padding_gap_banner_and_default_sticky")
    func stickyHeadersRespectInsetPaddingGapAndDefault() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let list: El<Int> = col().key("list").wFull().px(12).pt(10).gap(4).growth()
                .virtualRows(200, 20, key: { _, i in i == 0 ? "hdr-0" : (i == 100 ? "hdr-1" : "r\(i)") }) { _, i in
                    if i == 0 { return el().wFull().h(30).stickyTop(8) }
                    // No explicit stickyTop: virtualStickyHeaders defaults it to 0.
                    if i == 100 { return el().wFull().h(26) }
                    return el().wFull().h(20)
                }
                .virtualStickyHeaders([100, 0, 100, 9999])
                .virtualOverscan(0.25, 0.1)
            return col().wFull().hFull().child(
                col().key("scroll").w(300).h(200).scrollY(stickBottom: false).child(
                    col().wFull().child(el().key("banner").wFull().h(60)).child(list)
                )
            )
        }
        var clock = Clock()
        _ = rt.frame(at: 0)
        settle(rt, &clock)

        // banner(60) + padTop(10) = 70, x = 12, width = 276.
        #expect(find(rt, "hdr-0")?.rect == [12, 70, 276, 30])
        #expect(find(rt, "hdr-0")?.stuck == 0)

        scroll(rt, to: 1000, &clock)
        #expect(find(rt, "r1") == nil, "r1 unmounted")
        #expect(near(rect(rt, "hdr-0"), [12, 8, 276, 30]), "pinned header keeps px(12) content width and inset 8: \(rect(rt, "hdr-0"))")

        // Section 0 = 30 + 99 * 24 = 2406; it ends at 2476 and hdr-1 starts at 2480.
        scroll(rt, to: 2448, &clock)
        #expect(abs(rect(rt, "hdr-0")[1] + 2) < 0.05, "hdr-0 pushed up with 4pt gap preserved: \(rect(rt, "hdr-0"))")
        #expect(abs(rect(rt, "hdr-1")[1] - 32) < 0.05, "hdr-1 sits 4pt below hdr-0 bottom: \(rect(rt, "hdr-1"))")

        scroll(rt, to: 3200, &clock)
        #expect(find(rt, "hdr-0") == nil)
        #expect(near(rect(rt, "hdr-1"), [12, 0, 276, 26]), "default stickyTop(0) pins hdr-1 cleanly: \(rect(rt, "hdr-1"))")
    }

    @Test("eager_virtualize_supports_virtual_sticky_headers_and_anchored_overlay")
    func eagerVirtualizeStickyHeadersAndAnchoredOverlay() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let children: [El<Int>] = (0..<120).map { i in
                if i == 0 { return el().key("hdr-0").wFull().h(30).stickyTop(0) }
                if i == 60 { return el().key("hdr-1").wFull().h(30).stickyTop(0) }
                return el().key("row-\(i)").wFull().h(20)
            }
            return col().wFull().hFull()
                .child(col().key("scroll").w(300).h(200).scrollY(stickBottom: false).child(
                    col().key("list").wFull().growth().virtualize(20)
                        .virtualStickyHeaders([0, 60])
                        .virtualOverscan(0.25, 0.1)
                        .children(children)
                ))
                .child(el().key("tip").size(80, 20).anchored("hdr-0", side: .bottom, align: .start, gap: 4))
        }
        var clock = Clock()
        _ = rt.frame(at: 0)
        settle(rt, &clock)

        scroll(rt, to: 600, &clock)
        #expect(find(rt, "row-1") == nil)
        #expect(find(rt, "hdr-0")?.rect == [0, 0, 300, 30])
        #expect(abs(rect(rt, "tip")[1] - 34) < 0.05, "anchored overlay tracks pinned header: \(rect(rt, "tip"))")

        // Section 0 ends at 30 + 59 * 20 = 1210; at 1190 hdr-0 sits at y = -10.
        scroll(rt, to: 1190, &clock)
        #expect(abs(rect(rt, "hdr-0")[1] + 10) < 0.05, "\(rect(rt, "hdr-0"))")
        #expect(abs(rect(rt, "hdr-1")[1] - 20) < 0.05, "\(rect(rt, "hdr-1"))")
        #expect(abs(rect(rt, "tip")[1] - 24) < 0.05, "anchored overlay follows pushed-out header: \(rect(rt, "tip"))")
    }

    // MARK: - Remount fast path (runtime/scroll/sticky_virtual_tests.rs)

    @Test("virtual_sticky_headers_use_remount_fast_path_and_reuse_pinned_header")
    func stickyHeadersRemountAndReusePinnedHeader() {
        func make(_ log: Log) -> Runtime<Int> {
            Runtime<Int>(state: 0, viewport: Vec2(320, 200), pixelScale: 1) { _, _ in
                log.views += 1
                let rows: El<Int> = col().key("rows").wFull().px(8).growth()
                    .virtualRows(300, 24, key: { _, i in "r\(i)" }) { _, i in
                        log.built.append(i)
                        if i % 100 == 0 {
                            return row().wFull().h(30).bg(Color(r: 0.26, g: 0.26, b: 0.3, a: 1)).stickyTop(0)
                                .child(text("Section \(i / 100)"))
                        }
                        return row().wFull().h(24).bg(Color(r: 0.18, g: 0.18, b: 0.2, a: 1)).child(text("Row \(i)"))
                    }
                    .virtualStickyHeaders([0, 100, 200])
                    .virtualOverscan(0.5, 0.25)
                return col().wFull().hFull().child(col().key("scroll").w(320).h(200).scrollY(stickBottom: false).child(rows))
            }
        }
        func shown<S>(_ rt: Runtime<S>) -> [String] {
            rt.elements()
                .filter { $0.visible[2] > 0 && $0.visible[3] > 0 && !$0.path.contains("__v_") && !(rt.virtualLists[$0.path] != nil && $0.fill.a == 0) }
                .sorted { $0.path < $1.path }
                .map { e in "\(e.path) \(e.rect.map { Int(($0 * 100).rounded()) })" }
        }
        let log = Log()
        let rt = make(log)
        let full = make(Log())
        var clock = Clock()
        var fullClock = Clock()
        _ = rt.frame(at: 0)
        _ = full.frame(at: 0)
        settle(rt, &clock)
        settle(full, &fullClock)
        guard let listPath = rt.virtualLists.keys.first(where: { $0.hasSuffix("@rows") }) else {
            Issue.record("no rows list")
            return
        }

        let initialRebuilds = rt.stats.rebuilds
        var steadyPinnedRemounts = 0
        var sawSec0 = false
        var sawSec1 = false
        for (direction, steps) in [(Float(-80), 40), (Float(80), 40)] {
            for step in 0..<steps {
                let views0 = log.views
                log.built.removeAll()
                let remounts0 = rt.stats.remounts
                let wasPinned = rt.virtualLists[listPath]?.pinnedHeader
                rt.wheel(WheelEvent(dx: 0, dy: direction), at: Vec2(160, 100), now: clock.t)
                _ = rt.frame(at: clock.next())
                #expect(log.views == views0, "step \(step) (\(direction)): scroll must not re-run view")
                #expect(rt.stats.rebuilds == initialRebuilds, "step \(step) (\(direction)): must stay on the remount path")
                let pinnedNow = rt.virtualLists[listPath]?.pinnedHeader
                if pinnedNow == 0 { sawSec0 = true }
                if pinnedNow == 100 { sawSec1 = true }
                if rt.stats.remounts > remounts0, let was = wasPinned, was == pinnedNow {
                    steadyPinnedRemounts += 1
                    #expect(!log.built.contains(was), "step \(step): a staying pinned header \(was) moves in place without rebuilding (built=\(log.built))")
                }
                full.invalidate(at: fullClock.t)
                full.wheel(WheelEvent(dx: 0, dy: direction), at: Vec2(160, 100), now: fullClock.t)
                _ = full.frame(at: fullClock.next())
                #expect(shown(rt) == shown(full), "step \(step) (\(direction)): remount vs rebuild parity")
            }
        }
        #expect(sawSec0, "must have pinned header 0 out of window")
        #expect(sawSec1, "must have pinned header 100 out of window")
        #expect(steadyPinnedRemounts >= 5, "expected steady pinned remounts, got \(steadyPinnedRemounts)")
        #expect(rt.stats.remounts >= 10, "expected virtual remounts, got \(rt.stats.remounts)")
        #expect(rt.virtualLists[listPath]?.pinnedHeader == nil, "back at top, header 0 is in range")
    }

    // MARK: - be8ea79a7 (tests/integration/sticky.rs)

    @Test("rows_entering_while_a_reveal_follows_its_row_land_at_full_height (C^2 streaming tail climb)")
    func rowsEnteringWhileARevealFollowsItsRow() {
        struct S { var rows = 3; var expanded = false; var stickBottom = false }
        func make(_ stickBottom: Bool) -> Runtime<S> {
            Runtime<S>(state: S(stickBottom: stickBottom), viewport: Vec2(300, 400), pixelScale: 1) { s, _ in
                var stack: El<S> = col().key("stack").wFull().growth().virtualize(40)
                if s.stickBottom { stack = stack.child(el().key("lead").wFull().h(320)) }
                for i in 0..<s.rows {
                    let h: Float = (i == 1 && s.expanded) ? 120 : 40
                    stack = stack.child(el().key("r\(i)").wFull().h(h).streaming(s.stickBottom && i + 1 == s.rows))
                }
                return col().wFull().hFull().child(col().key("scroll").w(300).h(400).scrollY(stickBottom: s.stickBottom).child(stack))
            }
        }

        var clock = Clock()
        let rt = make(false)
        _ = rt.frame(at: 0)
        rt.update(at: clock.t) { s, tx in
            s.expanded = true
            tx.scrollIntoView("r1")
        }
        settle(rt, &clock, frames: 6)
        let growing = rect(rt, "r1")[3]
        #expect(growing > 40.5 && growing < 119.5, "r1 grows: \(growing)")
        rt.update(at: clock.t) { s, _ in s.rows = 4 }
        _ = rt.frame(at: clock.next())
        let r1 = rect(rt, "r1")[3]
        #expect(r1 > growing && r1 < 119.5, "r1 keeps growing: \(growing) -> \(r1)")
        let r3 = rect(rt, "r3")
        #expect(abs(r3[3] - 40) < 0.05, "the new row lands at full height: \(r3)")
        #expect(abs(r3[1] - (80 + r1)) < 0.05, "below the growing row: \(r3)")

        // A stickBottom timeline whose reveal is at the tail stays pinned across a later commit.
        var tail = Clock()
        let pinned = make(true)
        _ = pinned.frame(at: 0)
        pinned.update(at: tail.t) { s, tx in
            s.expanded = true
            tx.scrollIntoView("r2")
        }
        settle(pinned, &tail, frames: 6)
        let g2 = rect(pinned, "r1")[3]
        #expect(g2 > 40.5 && g2 < 119.5, "r1 grows: \(g2)")
        pinned.update(at: tail.t) { s, _ in s.rows = 4 }
        _ = pinned.frame(at: tail.next())
        let p1 = rect(pinned, "r1")[3]
        let p3 = rect(pinned, "r3")
        #expect(p1 > g2 && p1 < 119.5, "r1 keeps growing: \(g2) -> \(p1)")
        // r3 is a streaming tail row on the C^2 jerk-limited climb: its first 120 Hz frame starts
        // softly from zero and keeps accelerating while the pinned timeline follows its bottom.
        #expect(p3[3] > 0 && p3[3] < 20, "new tail row grows from zero on its climb: \(p3)")
        #expect(abs(p3[1] + p3[3] - 400) < 0.5, "the timeline follows the new tail row: \(p3)")
        _ = pinned.frame(at: tail.next())
        let p3Next = rect(pinned, "r3")
        #expect(p3Next[3] > p3[3] && p3Next[3] < 20, "new tail row keeps growing: \(p3) -> \(p3Next)")
        #expect(abs(p3Next[1] + p3Next[3] - 400) < 0.5, "the timeline keeps following the new tail row: \(p3Next)")
        settle(pinned, &tail, frames: 240)
        let settled = rect(pinned, "r3")
        #expect(abs(settled[3] - 40) < 0.05 && abs(settled[1] + settled[3] - 400) < 0.5, "settled at the bottom: \(settled)")
    }
}
