import Testing
import RuneMotion
@testable import Rune

@Suite("Fractional absolute insets")
struct FractionalInsetTests {
    private func check(_ rt: Runtime<Int>, _ key: String, _ expected: [Float]) throws {
        let rect = try #require(rt.element(byKey: key)?.target)
        #expect(rect.count == expected.count)
        for (a, b) in zip(rect, expected) {
            #expect(abs(a - b) < 0.01, "\(key) \(rect) vs \(expected)")
        }
    }

    @Test func paddingAndResizeUseTheParentPaddingBox() throws {
        let rt = Runtime(state: 0, viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            var marker: El<Int> = el().key("mutating").size(10, 20)
            marker.setAbsoluteFrac(0.5, 0.1)
            return col().wFull().hFull()
                .child(col().wFull().h(100).p(16).child(el().key("padded").absoluteFrac(0.25, 0.5).size(4, 10)))
                .child(el().key("marker").absoluteFrac(x: 0.375, y: 0.25).size(2, 40))
                .child(marker)
        }
        for (i, size) in [Vec2(400, 200), Vec2(800, 320), Vec2(200, 100)].enumerated() {
            rt.setViewport(size)
            _ = rt.frame(at: Double(i))
            try check(rt, "marker", [size.x * 0.375, size.y * 0.25, 2, 40])
            try check(rt, "mutating", [size.x * 0.5, size.y * 0.1, 10, 20])
            try check(rt, "padded", [size.x * 0.25, 50, 4, 10])
        }
    }

    @Test func verticalFractionalPinsDoNotAddAPlaceholderLineHeight() {
        struct Model { var edit = TextEdit("private") }
        let field: El<Model> = textInput(key: "field", \.edit)
        func declarations(_ node: El<Model>) -> [ExportNode.Declaration] {
            HTMLCSSExporter.inputPlaceholder(node, path: "0/@field", depth: 1, inline: false,
                                             root: false, viewportHeight: 100).decls
        }
        let stretched = declarations(field.pinFrac(top: 0.25, bottom: 0.5))
        #expect(stretched.contains(.init("top", "25%")))
        #expect(stretched.contains(.init("bottom", "50%")))
        #expect(!stretched.contains { $0.property == "min-height" })
        #expect(declarations(field.topFrac(0.25)).contains { $0.property == "min-height" })
    }

    @Test func virtualBoundsStayUnboundedWithoutAPointInsetPair() {
        let item: El<Int> = el().pinFrac(0, 0, 0.25, 0.25)
        let fixed: El<Int> = el().pin(top: 10, right: 12, bottom: 14, left: 16)
        for scrolling in [false, true] {
            let x = VirtualChildBoundsX.compute(style: item.layout, scrollsX: scrolling,
                                               bound: 400, children: [item])
            let y = VirtualChildBounds.compute(style: item.layout, scrolls: scrolling,
                                              bound: 200, children: [item])
            #expect(x.of(item) == .infinity)
            #expect(y.of(item) == .infinity)
            #expect(x.of(fixed) == (scrolling ? .infinity : 372))
            #expect(y.of(fixed) == (scrolling ? .infinity : 176))
        }
    }

    @Test func oppositeEdgesStretchOrAnchorToTheFarSide() throws {
        let rt = Runtime(state: 0, viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            var ip: El<Int> = el().key("ip")
            ip.setPinFrac(left: 0.25, top: 0, right: 0.25, bottom: 0.5)
            return col().wFull().hFull()
                .child(el().key("stretch").pinFrac(0.1, 0.2, 0.25, 0.3))
                .child(el().key("rb").pinFrac(right: 0.1, bottom: 0.2).size(20, 10))
                .child(ip)
        }
        _ = rt.frame(at: 0)
        try check(rt, "stretch", [40, 40, 260, 100])
        try check(rt, "rb", [340, 150, 20, 10])
        try check(rt, "ip", [100, 0, 200, 100])
        rt.setViewport(Vec2(600, 300))
        _ = rt.frame(at: 1)
        try check(rt, "stretch", [60, 60, 390, 150])
        try check(rt, "rb", [520, 230, 20, 10])
        try check(rt, "ip", [150, 0, 300, 150])
        let base: El<Int> = el()
        let reset = base.pin(top: 14, right: 15).pinFrac(nil, nil, nil, nil)
        #expect(reset.layout.isAbsolute && reset.layout == base.pin().layout)
    }

    @Test func mixedEdgesPreserveTheirUnitsThroughTransferAndResize() throws {
        let rt = Runtime(state: 0, viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            var rb: El<Int> = el().key("rb").size(20, 10)
            rb.setRightFrac(0.2)
            rb.setBottomFrac(0.25)
            var lt: El<Int> = el().key("lt").size(16, 8)
            lt.setLeftFrac(0.1)
            lt.setTopFrac(0.4)
            return col().wFull().hFull()
                .child(el().key("line").pin(top: 8, bottom: 12).leftFrac(0.375).w(2))
                .child(el().key("band").pin(bottom: 6, left: 10).rightFrac(0.25).topFrac(0.1))
                .child(el().key("override").absolute(x: 12, y: 16).topFrac(0.5).size(20, 10))
                .child(rb).child(lt)
        }
        _ = rt.frame(at: 0)
        try check(rt, "line", [150, 8, 2, 180])
        try check(rt, "band", [10, 20, 290, 174])
        try check(rt, "override", [12, 100, 20, 10])
        try check(rt, "rb", [300, 140, 20, 10])
        try check(rt, "lt", [40, 80, 16, 8])
        rt.setViewport(Vec2(800, 120))
        _ = rt.frame(at: 1)
        try check(rt, "line", [300, 8, 2, 100])
        try check(rt, "band", [10, 12, 590, 102])
        try check(rt, "override", [12, 60, 20, 10])
        try check(rt, "rb", [620, 80, 20, 10])
        try check(rt, "lt", [80, 48, 16, 8])
        let base: El<Int> = el()
        let sample = base.pin(top: 10).rightFrac(0.25)
        var style = sample.layout
        let wrapper = style.takeBoxPlacement()
        #expect(wrapper.insetRight == .percent(0.25) && wrapper.pinTop == 10)
        #expect(style.insetRight == .auto && style.pinTop == nil)
    }

    @Test func signedZeroAndOverhangsKeepPercentageSemantics() throws {
        let base: El<Int> = el()
        #expect(base.absoluteFrac(-0.0, -0.0).layout == base.absoluteFrac(0, 0).layout)
        let rt = Runtime(state: 0, viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            col().wFull().hFull()
                .child(el().key("zero").absoluteFrac(-0.0, -0.0).size(10, 10))
                .child(el().key("one").absoluteFrac(1, 1).size(10, 10))
                .child(el().key("outside").absoluteFrac(-0.1, -0.25).size(20, 10))
                .child(el().key("over").pinFrac(-0.1, 0, -0.1, 0))
                .child(el().key("right").pinFrac(top: 0, right: 1).size(20, 10))
        }
        _ = rt.frame(at: 0)
        try check(rt, "zero", [0, 0, 10, 10])
        try check(rt, "one", [400, 200, 10, 10])
        try check(rt, "outside", [-40, -50, 20, 10])
        try check(rt, "over", [-40, 0, 480, 200])
        try check(rt, "right", [-20, 0, 20, 10])
    }

    @Test func nonfiniteInsetsBecomeZeroPercent() throws {
        let base: El<Int> = el()
        for bad in [Float.nan, .infinity, -.infinity] {
            let all = base.pinFrac(bad, bad, bad, bad)
            #expect(all.layout == base.pinFrac(0, 0, 0, 0).layout)
            #expect(base.leftFrac(bad).topFrac(bad).rightFrac(bad).bottomFrac(bad).layout == all.layout)
            #expect(base.absoluteFrac(bad, bad).layout == base.absoluteFrac(0, 0).layout)
        }
        let rt = Runtime(state: 0, viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            col().wFull().hFull()
                .child(el().key("nan").absoluteFrac(.nan, .infinity).size(20, 10))
                .child(el().key("infinite").pinFrac(-.infinity, .nan, .infinity, -.infinity))
                .child(el().key("mixed").pin(top: 10).leftFrac(.nan).rightFrac(.infinity).h(20))
        }
        _ = rt.frame(at: 0)
        try check(rt, "nan", [0, 0, 20, 10])
        try check(rt, "infinite", [0, 0, 400, 200])
        try check(rt, "mixed", [0, 10, 400, 20])
    }

    @Test func percentAndPointOverridesOnMemoRootsRemainDistinct() throws {
        let base: El<Int> = el()
        #expect(base.absolute(x: 0, y: 0).layout != base.absoluteFrac(0, 0).layout)
        #expect(base.pin(left: 1).layout != base.pinFrac(left: 1).layout)
        #expect(base.leftFrac(0.25).topFrac(0.5).layout == base.absoluteFrac(0.25, 0.5).layout)
        let rt = Runtime(state: 0, viewport: Vec2(400, 200), pixelScale: 1) { mode, _ in
            let item: El<Int> = memo("box", UInt64(0)) { el().size(20, 10) }
            let placed: El<Int>
            switch mode {
            case 1: placed = item.absoluteFrac(0.5, 0)
            case 2: placed = item.pinFrac(right: 0.25, bottom: 0.5)
            case 3: placed = item.pin(top: 10).leftFrac(0.25)
            default: placed = item.absolute(x: 0.5, y: 0)
            }
            return col().wFull().hFull().child(placed)
        }
        for (i, origin) in [Vec2(0.5, 0), Vec2(200, 0), Vec2(280, 90), Vec2(100, 10), Vec2(0.5, 0)].enumerated() {
            rt.update(at: Double(i)) { state, tx in state = i; tx.instant() }
            _ = rt.frame(at: Double(i))
            try check(rt, "box", [origin.x, origin.y, 20, 10])
        }
    }
}
