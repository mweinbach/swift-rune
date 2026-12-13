// crates/rune/src/runtime/paint/shift_virtual_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Retained paint across virtual window changes")
struct VirtualPaintShiftTests {
    @Test(arguments: [Float(1), 1.5, 2])
    func rebasedTableMatchesFreshAtEveryWindowMove(_ scale: Float) throws {
        func make(_ copy: Bool) -> Runtime<Void> {
            let rt = Runtime(state: (), viewport: Vec2(360, 512), pixelScale: scale) { _, _ in
                let rows: El<Void> = col().key("rows").wFull().growth()
                    .virtualRows(count: 4_000, estimatedRowHeight: 64, key: { _, i in "r\(i)" }) { _, i in
                        var line: El<Void> = row().wFull().h(64).px(8).gap(6)
                        for cell in 0..<4 {
                            let label: El<Void> = text("\(i):\(cell)").font(TextStyle(size: 11, weight: 400))
                            line = line.child(col().w(64).child(label))
                        }
                        return line
                    }
                return col().sizeFull().child(col().key("table").wFull().h(512).scrollY().child(rows))
            }
            rt.textSystem.smoothing = .off
            rt.setPaintKeepCopies(copy)
            rt.setPaintKeepStrict(true)
            return rt
        }

        let rt = make(true), fresh = make(false)
        var tick = 0
        func frame(_ scroll: Bool = false) throws {
            let t = Double(tick) / 120
            tick += 1
            if scroll {
                for target in [rt, fresh] {
                    target.wheel(WheelEvent(dy: -128), at: Vec2(180, 256), now: t)
                }
            }
            fresh.labelDraws.removeAll()
            fresh.paintCommands = nil
            let a = rt.renderFrame(at: t), b = fresh.renderFrame(at: t)
            let equal = a.instances == b.instances && a.marks == b.marks
            try #require(equal, "step \(tick)")
            try #require(rt.paintKeepMismatches == 0)
            let positions = rt.lastElements.map(\.rect) == fresh.lastElements.map(\.rect)
            try #require(positions, "positions at step \(tick)")
        }
        func settle() throws {
            for _ in 0..<40 {
                try frame()
                if !rt.hasPendingCommit && !rt.isAnimating { break }
            }
        }
        try settle()
        for target in [rt, fresh] { target.update { _, tx in tx.scrollToInstantF64("table", x: 0, y: 160_000) } }
        try settle()
        let initial = try #require(rt.virtualLists.values.first)
        #expect(initial.isRebased)
        var previous = initial.lastMountedRange
        var firstOrigin = initial.layoutOrigin
        var moves = 0
        var copied = 0
        for _ in 0..<55 {
            try frame(true)
            let list = try #require(rt.virtualLists.values.first)
            try #require(list.isRebased)
            let y = try #require(rt.scrollOffsetF64(forKey: "table")?.y)
            var rows = 0
            for item in rt.lastElements where !item.exiting {
                guard let key = item.key, key.first == "r", let index = Int(key.dropFirst()) else { continue }
                let expected = Double(index * 64) - y
                try #require(abs(Double(item.rect[1]) - expected) < 0.05, "\(key) at step \(tick)")
                rows += 1
            }
            try #require(rows > 0)
            if previous.lowerBound != list.lastMountedRange.lowerBound {
                moves += 1
                if rt.paintKeepLastKept >= rt.paintKeepLastMisses && rt.paintKeepLastKept > 0 { copied += 1 }
            }
            previous = list.lastMountedRange
            firstOrigin = min(firstOrigin, list.layoutOrigin)
        }
        // Swift places the window in local coordinates on every remount.
        // Cross at least one 4096-point Rust scene-origin boundary.
        let last = try #require(rt.virtualLists.values.first)
        #expect(last.layoutOrigin - firstOrigin >= 4_096)
        #expect(moves >= 6)
        if PaintKeepSettings.process.enabled { #expect(copied >= 6) }
    }
}
