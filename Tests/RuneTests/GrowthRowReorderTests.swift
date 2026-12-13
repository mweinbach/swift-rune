// crates/rune/src/runtime/row_reorder_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Growth row order and inner layout")
struct GrowthRowReorderTests {
    typealias Rows = [(key: String, height: Float)]
    let base: Rows = [("m0", 120), ("m1", 60), ("m2", 90), ("p", 36), ("w", 77)]

    private final class Driver<S> {
        let rt: Runtime<S>
        var time: Double = 0

        init(_ rt: Runtime<S>) {
            self.rt = rt
            _ = rt.frame(at: 0)
            for _ in 0..<240 {
                advance()
                if !rt.isAnimating && !rt.hasPendingCommit { break }
            }
        }

        func y(_ key: String) -> Float {
            rt.elements().first { $0.key == key && !$0.exiting }?.rect[1] ?? .nan
        }

        func tracked(_ key: String) -> Bool {
            guard let node = rt.flatNodes.first(where: { $0.key == key }) else { return false }
            return rt.scene.store.has(node.nodeId, Props.OFFSET)
        }

        func advance() {
            time += 1.0 / 120.0
            _ = rt.frame(at: time)
        }

        func trace(_ keys: [String], count: Int = 120) -> [[Float]] {
            var trace = Array(repeating: [Float](), count: keys.count)
            for _ in 0..<count {
                advance()
                for (i, key) in keys.enumerated() { trace[i].append(y(key)) }
            }
            return trace
        }
    }

    private func chat(_ rows: Rows, pinned: Bool = true, virtual: Bool = false) -> Driver<Rows> {
        Driver(Runtime(state: rows, viewport: Vec2(300, 300), pixelScale: 2) { rows, _ in
            var stack: El<Rows> = col().key("stack").wFull().gap(virtual ? 4 : 8).growth()
            if virtual { stack = stack.virtualize(40) }
            else { stack = stack.px(12).py(12) }
            for row in rows {
                stack = stack.child(el().key(row.key).wFull().h(row.height).bg(.white))
            }
            let scroll: El<Rows> = col().key("scroll").size(300, 300).scrollY(stickBottom: pinned)
            return col().sizeFull().child(scroll.child(stack))
        })
    }

    private func slides(
        _ ys: [Float], _ from: Float, _ to: Float, step: Float = 8,
        source: SourceLocation = #_sourceLocation
    ) {
        let pairs = zip([from] + ys, ys)
        let jumps = pairs.map { $1 - $0 }
        let largest = jumps.map(abs).max() ?? .nan
        #expect(largest <= step, "\(from) → \(to), max step \(largest)", sourceLocation: source)
        #expect(jumps.allSatisfy { $0 * (to - from) >= -0.01 }, "\(from) → \(to)", sourceLocation: source)
        #expect(abs(ys[0] - from) > 0.01, "starts on the commit frame", sourceLocation: source)
        #expect(abs((ys.last ?? .nan) - to) < 0.01, "lands at \(to)", sourceLocation: source)
    }

    @Test func growthPathsFollowAuthoredBytesAcrossReorders() throws {
        let composed = "r\u{e9}sum\u{e9}"
        let decomposed = "re\u{301}sume\u{301}"
        let runtime = Runtime(state: [composed, "item"], viewport: Vec2(320, 240), pixelScale: 1) { keys, _ in
            var stack: El<[String]> = col().key("list").wFull().growth()
            for key in keys { stack = stack.child(el().key(key).wFull().h(32)) }
            return stack
        }
        _ = runtime.frame(at: 0)
        let parent = try #require(runtime.flatNodes.first { $0.key == "list" }?.path)
        let updates = [[decomposed, "item"], ["item", composed], ["item", decomposed]]
        for (index, keys) in updates.enumerated() {
            runtime.update { state, _ in state = keys }
            _ = runtime.frame(at: Double(index + 1) / 120)
            let order = try #require(runtime.growthStacks[parent]?.order)
            let paths = keys.map { "\(parent)/@\($0)" }
            let expected = paths.map { Array("growth:\($0)".utf8) }
            #expect(order.map { Array($0.utf8) } == expected)
            for path in paths {
                let retained = try #require(runtime.slice2State.growthRowPathByKey["growth:\(path)"])
                #expect(retained.utf8.elementsEqual(path.utf8))
            }
        }
    }

    @Test("A swap slides both rows and retargets from the current pose without a jump")
    func swap() {
        let d = chat(base)
        let p = d.y("p"), w = d.y("w"), m = d.y("m2")
        func swap() { d.rt.update { rows, _ in rows.swapAt(3, 4) } }
        swap()
        let outward = d.trace(["p", "w", "m2"])
        slides(outward[0], p, p + 85)
        slides(outward[1], w, p)
        #expect(outward[2].allSatisfy { $0 == m })
        #expect(!d.rt.isAnimating)
        swap()
        _ = d.trace(["p", "w"], count: 8)
        let p1 = d.y("p"), w1 = d.y("w")
        swap()
        let back = d.trace(["p", "w"])
        #expect(abs(back[0][0] - p1) <= 8)
        #expect(abs(back[1][0] - w1) <= 8)
        #expect(abs(back[0][119] - p - 85) < 0.01)
        #expect(abs(back[1][119] - p) < 0.01)
    }

    @Test("Reduced motion, instant edits and offscreen rows land without offset tracks")
    func instant() {
        for mode in 0..<3 {
            let d = mode == 2 ? chat([("m0", 400), ("p", 36), ("w", 77)], pinned: false) : chat(base)
            let p = d.y("p")
            if mode == 1 { d.rt.setSystemReducedMotion(true) }
            if mode == 2 { #expect(p >= 400) }
            d.rt.update { rows, tx in
                if mode == 0 { tx.instant() }
                rows.swapAt(rows.count - 2, rows.count - 1)
            }
            d.advance()
            #expect(d.y("p") == p + 85)
            #expect(d.y("w") == p)
            #expect(!d.tracked("p"))
            #expect(!d.tracked("w"))
        }
    }

    @Test("Only rows whose relative order changed slide")
    func passedRows() {
        let d = chat(base)
        let keys = base.map(\.key)
        let before = keys.map(d.y)
        d.rt.update { rows, _ in let moved = rows.remove(at: 1); rows.insert(moved, at: 3) }
        let trace = d.trace(keys)
        slides(trace[1], before[1], before[1] + 142, step: 12)
        slides(trace[2], before[2], before[2] - 68)
        slides(trace[3], before[3], before[3] - 68)
        for i in [0, 4] {
            #expect(trace[i].allSatisfy { $0 == before[i] })
            #expect(!d.tracked(keys[i]))
        }
    }

    @Test("Insertions and removals use growth and never synthesize a reorder")
    func insertAndRemove() {
        for insert in [true, false] {
            let d = chat(base)
            let before = ["p", "w"].map(d.y)
            d.rt.update { rows, _ in
                if insert { rows.insert(("n", 50), at: 3) } else { rows.remove(at: 2) }
            }
            for (i, values) in d.trace(["p", "w"]).enumerated() {
                let jumps = zip([before[i]] + values, values).map { abs($1 - $0) }
                #expect((jumps.max() ?? .nan) <= 8)
            }
            #expect(!d.tracked("p"))
            #expect(!d.tracked("w"))
        }
    }

    @Test("Virtual window changes retain only actual reorder slides")
    func virtualSwap() {
        let rows: Rows = (0..<30).map { ("v\($0)", $0.isMultiple(of: 2) ? 36 : 77) }
        for i in [2, 0] {
            let d = chat(rows, pinned: false, virtual: true)
            let keys = Array(rows[i...i + 2].map(\.key))
            let before = keys.map(d.y)
            d.rt.update { rows, _ in rows.swapAt(i, i + 1) }
            let trace = d.trace(keys)
            slides(trace[0], before[0], before[0] + 81)
            slides(trace[1], before[1], before[0])
            #expect(trace[2].allSatisfy { $0 == before[2] })
        }
        let d = chat(rows, pinned: false, virtual: true)
        for _ in 0..<30 {
            d.rt.wheel(WheelEvent(dy: -40), at: Vec2(100, 100), now: d.time)
            d.advance()
        }
        for _ in 0..<240 { d.advance() }
        #expect(!d.rt.elements().contains { $0.key == "v0" })
        #expect(rows.allSatisfy { !d.tracked($0.key) })
    }

    @Test("A single edit can grow and move a delivery without stepping its next sibling")
    func moveAndGrow() {
        let d = chat([("m0", 120), ("m1", 60), ("m2", 90), ("w", 77), ("a", 53), ("b", 53)])
        let before = ["a", "w", "b"].map(d.y)
        d.rt.update { rows, _ in rows[4].height = 77; rows.swapAt(3, 4) }
        let values = d.trace(["a", "w", "b"])
        #expect(!d.rt.isAnimating)
        let end = values.map { $0.last ?? .nan }
        #expect(abs(end[1] - end[0] - 85) < 0.01)
        slides(values[0], before[0], end[0])
        slides(values[1], before[1], end[1])
        let jumps = zip([before[2]] + values[2], values[2]).map { abs($1 - $0) }
        #expect((jumps.max() ?? .nan) <= 8)
    }

    private struct Gap { var pad: Float = 4; var body: Float = 37 }
    private func gapped(pinned: Bool) -> Driver<Gap> {
        let height: Float = pinned ? 300 : 400
        return Driver(Runtime(state: Gap(), viewport: Vec2(300, height), pixelScale: 2) { state, _ in
            func item(_ key: String, _ pad: Float, _ body: Float) -> El<Gap> {
                col().key(key).wFull().pt(pad)
                    .child(el().key("\(key)-body").wFull().h(body).bg(.white))
                    .child(el().key("\(key)-foot").wFull().h(20).mt(4).bg(.white))
            }
            var stack: El<Gap> = col().key("stack").wFull().px(12).py(12).gap(8).growth()
            stack = stack.child(pinned ? el().key("a").wFull().h(400) : item("a", 16, 37))
                .child(item("b", state.pad, state.body))
            if !pinned { stack = stack.child(item("c", 16, 37)) }
            return col().sizeFull().child(
                col().key("scroll").size(300, height).scrollY(stickBottom: pinned).child(stack)
            )
        })
    }

    @Test("Contents slide for a changed top inset while a growing body reveals its footer immediately")
    func contentGap() {
        let d = gapped(pinned: false)
        let keys = ["b-body", "b-foot", "c-body"]
        let before = keys.map(d.y)
        d.rt.update { state, _ in state.pad = 16 }
        let values = d.trace(keys)
        for i in keys.indices { slides(values[i], before[i], before[i] + 12, step: 3) }
        #expect(!d.rt.isAnimating)
        let foot = d.y("b-foot")
        d.rt.update { state, _ in state.body = 77 }
        d.advance()
        #expect(d.y("b-foot") == foot + 40)
        d.rt.update { state, tx in tx.instant(); state.pad = 4 }
        d.advance()
        #expect(d.y("b-body") == before[0])
    }

    @Test("Opening a gap at a pinned end leaves body and footer stationary")
    func pinnedGap() {
        let d = gapped(pinned: true)
        let keys = ["b", "b-body", "b-foot"]
        let before = keys.map(d.y)
        d.rt.update { state, _ in state.pad = 16 }
        let values = d.trace(keys)
        slides(values[0], before[0], before[0] - 12, step: 3)
        for i in [1, 2] { #expect(values[i].allSatisfy { abs($0 - before[i]) < 1.0 / 64.0 }) }
        #expect(!d.rt.isAnimating)
    }

    private struct LiveState {
        let slot = Live(MotionRect.fromXYWH(0, 96, 8, 40))
        let track = Live(MotionRect.fromXYWH(280, 4, 12, 192))
        var pad: Float = 4
        var tick = 0
    }

    @Test("Live rectangles never receive an extra slide from layout re-entry")
    func liveChildren() {
        let d = Driver(Runtime(state: LiveState(), viewport: Vec2(300, 400)) { state, _ in
            let track: El<LiveState> = el().key("track").absolute(x: 0, y: 0).liveRect(state.track.binding)
                .child(el().key("slot").absolute(x: 0, y: 0).liveRect(state.slot.binding).bg(.white))
                .child(el().key("sibling").size(10, 10).bg(.white))
            let outer: El<LiveState> = col().key("outer").wFull().h(200).pt(state.pad)
                .child(el().key("body").wFull().h(160).bg(.white))
                .child(track)
            let line: El<LiveState> = col().key("row").wFull()
                .child(el().key("header").wFull().h(20 + Float(state.tick) * 4).bg(.white))
                .child(outer)
            let stack: El<LiveState> = col().key("stack").wFull().growth().child(line)
            return col().sizeFull().child(col().key("scroll").size(300, 400).scrollY().child(stack))
        })
        #expect(d.y("slot") - d.y("track") == 96)
        #expect(d.y("sibling") == d.y("track"))
        for next in 1...4 {
            d.rt.update { state, _ in state.tick = next }
            let ys = d.trace(["slot", "track", "sibling"], count: 4)
            #expect(zip(ys[0], ys[1]).allSatisfy { abs($0 - $1 - 96) < 0.001 })
            #expect(zip(ys[1], ys[2]).allSatisfy { abs($0 - $1) < 0.001 })
        }
        for _ in 0..<120 { d.advance() }
        let body = d.y("body")
        #expect(d.y("track") - d.y("outer") == 4)
        d.rt.update { state, _ in state.pad = 16 }
        let ys = d.trace(["track", "outer", "body"])
        #expect(zip(ys[0], ys[1]).allSatisfy { abs($0 - $1 - 4) < 0.001 })
        #expect(ys[2].contains { $0 > body + 0.5 && $0 < body + 11.5 })
        #expect(abs(d.y("body") - body - 12) < 0.01)
    }
}
