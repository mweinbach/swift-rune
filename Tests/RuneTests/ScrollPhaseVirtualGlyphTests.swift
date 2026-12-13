import Testing
import RuneMotion
@testable import Rune

@Suite("Device-pixel phase in a virtual window", .serialized)
struct ScrollPhaseVirtualGlyphTests {
    private struct Sample {
        let top: Float
        let glyphs: [SIMD4<Float>]
    }

    private func suffix(
        scale: Float, nested: Bool, snap: Bool, heights: [Float]
    ) throws -> Sample {
        let rt = Runtime(state: Float.zero, viewport: Vec2(300, 420), pixelScale: scale) { height, _ in
            let rows: El<Float> = col().key("rows").wFull().pixelSnap(snap)
                .growth().virtualRowsAppendOnly().instantChanges()
                .virtualRowsVersion(height.bitPattern)
                .virtualRows(count: nested ? 36 : 37, estimatedRowHeight: 44, key: { _, i in "item-\(i)" }) { h, i in
                    switch i {
                    case 0...34: return el().h(44)
                    case 35:
                        return col().wFull()
                            .child(el().h(28))
                            .child(el().key("changing").h(h))
                            .child(row().key("title").h(28).wFull().centerY().child(text("Stable older row")))
                            .child(col().key("fixed").wFull().child(text("Unchanged detail")))
                            .child(el().h(nested ? 64.125 : 32))
                    default: return el().h(32.125)
                    }
                }
            return col().size(300, 420).pt(40.25)
                .child(col().size(300, 310).key("viewport").scrollY(stickBottom: true).child(rows))
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { _, tx in tx.scrollToBottomInstant("viewport") }
        for f in 1...8 { _ = rt.renderFrame(at: Double(f) / 120) }

        func sample() throws -> Sample {
            let frame = rt.renderFrame(at: 0.1)
            let row = try #require(rt.element(byKey: "fixed"))
            try #require(rt.scrollPinned(forKey: "viewport") == true && row.visible[3] > 10)
            let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }.map(\.rect)
            try #require(glyphs.count == 29)
            #expect(rt.paintKeepMismatches == 0)
            return Sample(top: row.rect[1], glyphs: glyphs)
        }
        let initial = try sample()
        var last = initial
        for h in heights {
            rt.update(at: 0.1) { value, _ in value = h }
            last = try sample()
            let detail = Comment(rawValue: "scale \(scale), nested \(nested), snap \(snap), height \(h)")
            try #require(abs(last.top - initial.top) < 0.03125, detail)
            try #require(last.glyphs == initial.glyphs, detail)
        }
        return last
    }

    @Test(arguments: [1, 1.1, 1.25, 1.5, 1.6, 1.75, 1.8, 2] as [Float])
    func unchangedSuffixNeverDriftsWithASteppedOrSingleUpdate(scale: Float) throws {
        let steps: [Float] = [1, 1.5, 2, 2.5, 3.5, 4, 4.5, 5, 5.5]
        let direct = try suffix(scale: scale, nested: false, snap: true, heights: [5.5])
        let multi = try suffix(scale: scale, nested: false, snap: true, heights: steps)
        #expect(direct.glyphs == multi.glyphs)
        if scale == 1.8 {
            _ = try suffix(scale: scale, nested: false, snap: false, heights: steps)
            let nested = try suffix(scale: scale, nested: true, snap: true, heights: steps + [4, 0, 5.5])
            let single = try suffix(scale: scale, nested: true, snap: true, heights: [5.5])
            #expect(nested.glyphs == single.glyphs)
        }
        if [Float(1.1), 1.6, 1.8].contains(scale) {
            _ = try suffix(scale: scale, nested: false, snap: true, heights: (1...40).map { Float($0) * 0.5 })
        }
    }

    private enum Tail: Int, CaseIterable {
        case same, replaced, appended
    }
    private struct TailState {
        var open = false
        var tail: Tail = .same
    }

    @Test func tailMutationsPreserveTheReflowedGlyphs() throws {
        for tail in Tail.allCases {
            func view(_ reflow: Bool) throws -> [Float] {
                let rt = Runtime(state: TailState(), viewport: Vec2(300, 420), pixelScale: 1.8) { state, _ in
                    let rows: El<TailState> = col().key("rows").wFull().growth().virtualRowsAppendOnly()
                        .instantChanges().virtualRowsVersion((state.open ? 256 : 0) + state.tail.rawValue)
                        .virtualRows(count: state.tail == .appended ? 38 : 37, estimatedRowHeight: 44, key: { s, i in
                            s.tail == .replaced && i == 36 ? "item-36-replaced" : "item-\(i)"
                        }) { s, i in
                            switch i {
                            case 0...33: return el().h(44)
                            case 34: return el().h(s.open ? 52.375 : 44)
                            case 35: return col().key("title").wFull().h(28)
                                .child(text("Fixed title").absolute(x: 0, y: 3.90625))
                            case 36: return el().h(18)
                            default: return el().h(11.25)
                            }
                        }
                    return col().size(300, 420).pt(40.25)
                        .child(col().key("viewport").size(300, 310).scrollY(stickBottom: true).child(rows))
                }
                _ = rt.renderFrame(at: 0)
                rt.update(at: 0) { _, tx in tx.scrollToBottomInstant("viewport") }
                for f in 1...8 { _ = rt.renderFrame(at: Double(f) / 120) }
                rt.update(at: 0.1) { s, _ in
                    s.open = reflow
                    s.tail = tail
                }
                let frame = rt.renderFrame(at: 0.1)
                let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }.map { $0.rect.y }
                try #require(glyphs.count == 10)
                #expect(rt.paintKeepMismatches == 0 && rt.scrollPinned(forKey: "viewport") == true)
                return glyphs
            }
            let changed = try view(true)
            let control = try view(false)
            #expect(changed == control, Comment(rawValue: "Tail change \(tail)"))
        }
    }

    @Test(arguments: [Float(1.25), 1.5])
    func stickyHeaderStaysFlushDuringWrappedColumnReflow(scale: Float) throws {
        let rt = Runtime(state: Float(220), viewport: Vec2(400, 260), pixelScale: scale) { width, _ in
            var section: El<Float> = col().key("sec").wFull()
                .child(el().key("sticky-hdr").wFull().h(28).bg(.white).stickyTop(0))
                .child(col().key("above").wFull()
                    .child(text("Long message inside the sticky section that wraps across several lines when the pane narrows and widens.").wrap(.wrap).color(.white)))
            for i in 0..<12 { section = section.child(el().key("r\(i)").wFull().h(28)) }
            return el().sizeFull()
                .child(col().key("pane").w(width).hFull().paintContained(0, 45).pt(45)
                    .child(col().key("scroll").wFull().grow(1).shrink(1)
                        .scrollY(stickBottom: true).child(section)))
        }
        for (i, width) in [Float(220), 180, 140, 260].enumerated() {
            let t = Double(i) / 60
            if i != 0 {
                rt.update(at: t) { value, tx in
                    tx.instant()
                    value = width
                }
            }
            let frame = rt.renderFrame(at: t)
            let header = try #require(frame.instances.first { $0.params.y == KIND_RECT && $0.fill.w > 0 })
            #expect(header.rect.y == (45 * scale).rounded())
        }
    }
}
