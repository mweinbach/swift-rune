import Testing
@testable import Rune

@Suite("Hover redraw and idle paint")
struct IdlePaintHoverTests {
    private static func rgb(_ r: Float, _ g: Float, _ b: Float) -> Color {
        Color(r: r, g: g, b: b, a: 1)
    }

    @Test(arguments: [false, true])
    func onlyVisiblePointerChangesRequirePainting(native: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 260)) { _, _ in
            let link = LinkPaint(color: Self.rgb(0.2, 0.6, 1), underline: true)
            let plain: El<Void> = el().key("plain-live-only").size(280, 28)
                .bg(Self.rgb(0.12, 0.12, 0.12)).onHoverChange { _, _, tx in tx.liveOnly() }
            let group: El<Void> = row().key("group").size(280, 28).hoverGroup()
                .child(el().key("badge").size(60, 20).bg(Self.rgb(0.2, 0.2, 0.2)).groupFill(Self.rgb(0.2, 0.9, 0.4)))
            let track: El<Void> = row().key("track").size(280, 28).hoverGroup()
                .child(el().key("thumb").size(40, 12).bg(.white).groupOpacity(0.25, 1))
            return col().key("root").size(300, 260)
                .child(el().key("plain-a").size(280, 28).bg(Self.rgb(0.1, 0.1, 0.1)))
                .child(plain)
                .child(el().key("hover").size(280, 28).bg(Self.rgb(0.15, 0.15, 0.15))
                    .hover(Self.rgb(0.8, 0.2, 0.2)))
                .child(group).child(track)
                .child(el().key("help").size(280, 28).bg(Self.rgb(0.18, 0.18, 0.18)).help("Helpful tooltip"))
                .child(text("Open docs link now").key("link").size(280, 28).color(.white)
                    .link(TextLink(5..<9, id: "docs").hover(link)))
        }
        rt.setSystemReducedMotion(true)
        func frame(_ dt: Double = 1.0 / 60) {
            if native { _ = rt.renderFrame(at: rt.currentTime + dt) }
            else { rt.frame(at: rt.currentTime + dt) }
        }
        frame(0)
        let initial = rt.paintCount
        let skips = rt.idleBuildSkips
        for (i, y) in [Float(14), 42, 14].enumerated() {
            rt.pointerMove(to: Vec2(40, y), at: rt.currentTime)
            frame()
            #expect(!rt.isAnimating)
            #expect(rt.paintCount == initial)
            #expect(rt.idleBuildSkips == skips + UInt64(i + 1))
        }
        func check(_ point: Vec2, sourceLocation: SourceLocation = #_sourceLocation) {
            let before = rt.paintCount
            rt.pointerMove(to: point, at: rt.currentTime)
            frame()
            #expect(rt.paintCount > before, sourceLocation: sourceLocation)
            let entered = rt.paintCount
            rt.pointerMove(to: Vec2(40, 14), at: rt.currentTime)
            frame()
            #expect(rt.paintCount > entered, sourceLocation: sourceLocation)
        }
        check(Vec2(40, 70))
        check(Vec2(40, 98))
        check(Vec2(40, 126))
        check(Vec2(40, 154))
        let path = try #require(rt.flatNodes.first { $0.key == "link" }?.path)
        let rect = try #require(rt.linkBoxesByPath[path]?.first?.windowRects.first)
        check(Vec2(rect.x + rect.z * 0.5, rect.y + rect.w * 0.5))
    }

    @Test func stickyAndClippedSiblingsRemainIdenticalToFreshPaint() throws {
        func make(copies: Bool) -> Runtime<Void> {
            let rt = Runtime(state: (), viewport: Vec2(260, 200), pixelScale: 1.5) { _, _ in
                var list: El<Void> = col().key("list").size(240, 180).scrollY()
                    .child(el().key("sticky-hdr").wFull().h(24).stickyTop(0).bg(Self.rgb(0.2, 0.22, 0.28)))
                for i in 0..<32 {
                    list = list.child(el().key("card-\(i)").wFull().h(26).clipRounded(4)
                        .bg(Self.rgb(0.12, 0.13, 0.16)).hover(Self.rgb(0.25, 0.35, 0.55))
                        .child(text("Item \(i)")))
                }
                return col().key("root").size(260, 200).child(list)
            }
            rt.setSystemReducedMotion(true)
            rt.setPaintKeepCopies(copies)
            rt.setPaintKeepStrict(true)
            _ = rt.renderFrame(at: 0)
            rt.update(at: 0) { _, tx in tx.scrollToY("list", 40) }
            _ = rt.renderFrame(at: 1.0 / 60)
            return rt
        }
        let copy = make(copies: true)
        let fresh = make(copies: false)
        for step in 0..<5 {
            let point = Vec2(80, 44 + Float(step) * 26)
            let next = Double(step + 2) / 60
            copy.pointerMove(to: point, at: copy.currentTime)
            fresh.pointerMove(to: point, at: fresh.currentTime)
            fresh.labelDraws.removeAll()
            fresh.paintCommands = nil
            let first = copy.renderFrame(at: next)
            let second = fresh.renderFrame(at: next)
            try #require(copy.paintKeepMismatches == 0)
            if PaintKeepSettings.process.enabled { #expect(copy.paintKeepLastKept >= 40) }
            let same = first.instances.count == second.instances.count && first.instances.withUnsafeBytes { a in
                second.instances.withUnsafeBytes { b in InstanceBytes.same(a, b, 0, first.instances.count) }
            }
            try #require(same, "step \(step)")
            #expect(first.marks == second.marks)
            try #require(copy.paintOrderPaths == fresh.paintOrderPaths)
            for path in copy.paintOrderPaths {
                let a = copy.hitGeometryByPath[path], b = fresh.hitGeometryByPath[path]
                try #require(a?.rect == b?.rect && a?.clipRect == b?.clipRect && a?.turn == b?.turn)
                try #require(a?.isExiting == b?.isExiting && a?.paintOrder == b?.paintOrder && a?.opacity == b?.opacity)
            }
        }
    }
}
