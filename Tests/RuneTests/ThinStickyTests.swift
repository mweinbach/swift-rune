// crates/rune/src/runtime/paint/pixel_snap/thin_sticky_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Thin bars and sticky snapping")
struct ThinStickyTests {
    private func onlyFill(_ frame: borrowing RenderFrame) throws -> SIMD4<Float> {
        let fills = frame.instances.filter { $0.params.y == KIND_RECT && $0.fill.w > 0 }
        try #require(fills.count == 1)
        return fills[0].rect
    }

    @Test func thinAbsoluteBarsStayOnePixelAndInFlowEdgesStillMeet() {
        for scale: Float in [1, 1.1, 1.25, 1.5, 2] {
            for axis in 0..<2 {
                for size: Float in [1, 0.99] {
                    for subpixel in 0..<64 {
                        var edges = SIMD4<Float>(0, 0, 40, 40)
                        edges[axis] = Float(subpixel) / 64
                        edges[axis + 2] = edges[axis] + size * scale
                        let (snapped, _) = PixelSnap.snap(edges, motion: .zero, rigid: .zero, parent: nil, capThin: true) { _, c in c }
                        let extent = snapped[axis + 2] - snapped[axis]
                        if scale <= 1.5 { #expect(extent == 1) }
                        if scale == 2 && size == 1 { #expect(extent == 2) }
                    }
                }
            }
        }
        let (top, _) = PixelSnap.snap(SIMD4(0, 0.375, 50, 1.625), motion: .zero, rigid: .zero, parent: nil) { _, c in c }
        let (bottom, _) = PixelSnap.snap(SIMD4(0, 1.625, 50, 10), motion: .zero, rigid: .zero, parent: nil) { _, c in c }
        #expect(top.y == 0 && top.w == 2 && top.w == bottom.y)
    }

    private static func underline<S>() -> El<S> {
        el().key("line").pin(right: 0, bottom: 1, left: 0).h(1).bg(.white)
    }

    @Test func pinnedBarCapsOnlyOnePixelExtents() throws {
        for scale: Float in [1, 1.1, 1.25, 1.5, 2] {
            let rt = Runtime(state: Float(60), viewport: Vec2(120, 140), pixelScale: scale) { pad, _ in
                col().size(120, 140).pt(pad).child(el().size(100, 49).child(Self.underline()))
            }
            for step in 0..<32 {
                let t = Double(step) / 60
                rt.update(at: t) { pad, tx in pad = 60 + Float(step) / 32; tx.instant() }
                let rect = try onlyFill(rt.renderFrame(at: t))
                #expect(rect.y.rounded() == rect.y && rect.w == (scale == 2 ? 2 : 1))
            }
        }
    }

    private func make(_ scale: Float, top: Float, lead: Float, bar: Bool) -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(320, 300), pixelScale: scale) { _, _ in
            var header: El<Int> = el().key("header").wFull().h(bar ? 49 : 40).stickyTop()
            header = bar ? header.child(Self.underline()) : header.bg(.white)
            var body: El<Int> = col().key("content").wFull()
            if lead != 0 { body = body.child(el().key("lead").wFull().h(lead)) }
            body = body.child(header).child(el().wFull().h(600))
            let viewport: El<Int> = col().key("scroll").wFull().grow(1).shrink().scroll().child(body)
            return col().sizeFull().pt(top).child(viewport)
        }
    }

    private func addPhase(_ rt: Runtime<Int>, _ amount: Double) throws {
        let node = try #require(rt.flatNodes.first { $0.key == "scroll" })
        rt.noteSnapPhaseAnchorShift(viewport: node.path, delta: amount)
        rt.update { count, tx in count += 1; tx.instant() }
    }

    @Test func flushHeaderStaysIdenticalWithOrWithoutAScrollPhase() throws {
        for scale: Float in [1, 1.1, 1.25, 1.5] {
            for withPhase in [false, true] {
                let rt = make(scale, top: 60.99, lead: 0, bar: true)
                let first = try onlyFill(rt.renderFrame(at: 0))
                #expect(first.w == 1)
                let node = try #require(rt.flatNodes.first { $0.key == "header" })
                if withPhase { try addPhase(rt, 0.37) }
                for (i, offset) in [Float(0), 0.375, 1, 4.125, 16.375, 49.8, 100, 140.125, 0].enumerated() {
                    rt.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: offset) }
                    let rect = try onlyFill(rt.renderFrame(at: Double(i + 1) / 60))
                    #expect(rt.stickySnap.isPinned(node.nodeId))
                    #expect(first == rect, "offset \(offset) at \(scale)x")
                }
            }
        }
    }

    @Test func headerFollowsScrollGridUntilItReachesTheEdge() throws {
        let rt = make(1, top: 10.375, lead: 100.25, bar: false)
        _ = rt.renderFrame(at: 0)
        let node = try #require(rt.flatNodes.first { $0.key == "header" })
        try addPhase(rt, 0.375)
        _ = rt.renderFrame(at: 1 / 60)
        var previous = Float.infinity
        let sweep: [Float] = [98, 99.5, 100, 100.15625, 100.1875, 100.21875, 100.25, 100.28125, 100.5, 120]
        for (i, y) in sweep.enumerated() {
            rt.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: y) }
            let rect = try onlyFill(rt.renderFrame(at: Double(i + 2) / 60))
            #expect(rect.y <= previous, "at \(y) the header moved from \(previous) to \(rect.y)")
            #expect(rt.stickySnap.isPinned(node.nodeId) == (y >= 100.25))
            if y >= 100.25 { #expect(rect.y == 10) }
            previous = rect.y
        }
    }
}
