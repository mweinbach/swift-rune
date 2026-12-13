// crates/rune/src/runtime/scroll/sticky_virtual_tests.rs
import Testing
@testable import Rune

@MainActor
@Suite("Sticky header paint through virtual remounts")
struct StickyVirtualPaintTests {
    private func make(_ reuse: Bool) -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(320, 200), pixelScale: 1) { _, _ in
            let rows: El<Void> = col().key("rows").wFull().px(8).growth()
                .virtualRows(count: 300, estimatedRowHeight: 24, key: { _, i in "r\(i)" }) { _, i in
                    if i.isMultiple(of: 100) {
                        return row().wFull().h(30).bg(Color(r: 0.24, g: 0.24, b: 0.3, a: 1))
                            .stickyTop(0).child(text("Section \(i / 100)"))
                    }
                    return row().wFull().h(24).bg(Color(r: 0.18, g: 0.18, b: 0.2, a: 1))
                        .child(text("Row \(i)"))
                }
                .virtualStickyHeaders([0, 100, 200])
                .virtualOverscan(0.5, 0.25)
            return col().sizeFull().child(col().key("scroll").size(320, 200).scrollY().child(rows))
        }
        rt.setPaintKeepCopies(reuse)
        rt.setPaintKeepStrict(true)
        return rt
    }

    @Test("Pin, push-out, change section and return have the same geometry and paint as fresh frames")
    func paintKeepAndShift() throws {
        let moving = make(true)
        let fresh = make(false)
        var tick = 0
        var hits = 0
        func frame(_ delta: Float = 0) throws {
            let time = Double(tick) / 120
            tick += 1
            if delta != 0 {
                for target in [moving, fresh] {
                    target.wheel(WheelEvent(dy: delta), at: Vec2(160, 100), now: time)
                }
            }
            fresh.labelDraws.removeAll()
            fresh.paintCommands = nil
            let actual = moving.renderFrame(at: time)
            let expected = fresh.renderFrame(at: time)
            try #require(actual.instances.count == expected.instances.count, "tick \(tick)")
            let equalPaint = actual.instances == expected.instances && actual.marks == expected.marks
            try #require(equalPaint, "paint tick \(tick)")
            let equalRects = moving.lastElements.map(\.rect) == fresh.lastElements.map(\.rect)
                && moving.lastElements.map(\.visible) == fresh.lastElements.map(\.visible)
            try #require(equalRects, "rects tick \(tick)")
            try #require(moving.paintKeepMismatches == 0, "tick \(tick)")
            if delta != 0 { hits += moving.paintKeepLastKept }
        }
        for _ in 0..<40 {
            try frame()
            if !moving.hasPendingCommit && !moving.isAnimating { break }
        }
        for delta: Float in [-15, -15, -300, -300, -15, -15, -1750, -10, -10, -10, -300, 300, 10, 10, 1750, 600] {
            try frame(delta)
        }
        for _ in 0..<12 { try frame(-40) }
        if PaintKeepSettings.process.enabled { #expect(hits > 0) }
    }
}
