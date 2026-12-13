import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Element inspection metadata")
struct ElementInspectionParityTests {
    @Test("Physical margins mirror logical flow except for unmirrored children", arguments: [true, false])
    func margin(native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 250), pixelScale: 1) { _, _ in
            col().size(400, 250).children([
                el().key("plain").size(20, 20),
                el().key("edges").size(20, 20).ml(4).mt(6).mr(8).mb(10),
                el().key("axes").size(20, 20).mx(12).my(14),
                row().key("rtl-parent").dir(.rtl).size(200, 50)
                    .child(el().key("rtl-child").size(30, 20).ml(10).mr(2).mt(3).mb(5))
                    .child(el().key("unmirrored").unmirrored().size(30, 20).ml(10).mr(2))
            ])
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        #expect(rt.element(byKey: "plain")?.margin == [0, 0, 0, 0])
        #expect(rt.element(byKey: "edges")?.margin == [4, 6, 8, 10])
        #expect(rt.element(byKey: "axes")?.margin == [12, 14, 12, 14])
        let child = try #require(rt.element(byKey: "rtl-child"))
        let parent = try #require(rt.element(byKey: "rtl-parent"))
        #expect(child.margin == [2, 3, 10, 5])
        let right = child.rect[0] + child.rect[2] + child.margin[2]
        #expect(abs(right - (parent.rect[0] + parent.rect[2])) < 0.1)
        #expect(rt.element(byKey: "unmirrored")?.margin == [10, 0, 2, 0])
    }

    @Test("Flex defaults, authored item and container properties, grid omission")
    func layout() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(480, 300), pixelScale: 1) { _, _ in
            col().size(480, 300).key("root").flexWrap().rowGap(6).columnGap(14).itemsCenter().justifyBetween()
                .child(el().key("plain"))
                .child(row().key("item").gap(8).itemsEnd().justifyEvenly().grow(2.5).shrinkBy(0.25).selfStart())
                .child(el().key("shrunk").shrink().selfStretch())
                .child(grid().key("grid").child(el().key("cell").size(40, 20)))
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "plain")?.layout == FlexInfo())
        let root = try #require(rt.element(byKey: "root")?.layout)
        #expect(root.direction == .column)
        #expect(root.wrap == .wrap)
        #expect(root.gap == [6, 14])
        #expect(root.align == .center)
        #expect(root.alignSelf == nil)
        #expect(root.justify == .spaceBetween)
        let item = try #require(rt.element(byKey: "item")?.layout)
        #expect(item.direction == .row)
        #expect(item.wrap == .noWrap)
        #expect(item.gap == [8, 8])
        #expect(item.align == .flexEnd)
        #expect(item.alignSelf == .flexStart)
        #expect(item.justify == .spaceEvenly)
        #expect(item.grow == 2.5)
        #expect(item.shrink == 0.25)
        #expect(rt.element(byKey: "shrunk")?.layout?.shrink == 1)
        #expect(rt.element(byKey: "shrunk")?.layout?.alignSelf == .stretch)
        #expect(rt.element(byKey: "grid")?.layout == nil)
    }

    @Test("Named memo identity inherits through cached wrappers and tracks environment")
    func memoIdentity() throws {
        struct State {
            var outer = 1
            var region = 100
        }
        let rt = Runtime<State>(state: State(), viewport: Vec2(400, 400), pixelScale: 1) { state, _ in
            let internalTree: El<State> = cached(20) {
                col().key("cached-root").child(el().key("cached-leaf").size(5, 5))
                    .child(memo("inside-cached", 2) { col().child(el().key("ic-leaf").size(10, 10)) })
            }
            let outer: El<State> = memo("outer", state.outer) {
                col().child(el().key("outer-leaf").size(10, 10))
                    .child(cached(10) { el().key("nc-leaf").size(10, 10) })
                    .child(memo("inner", 10) { col().child(el().key("inner-leaf").size(10, 10)) })
            }
            return col().size(400, 400).children([
                el().key("free").size(5, 5), internalTree, outer,
                region("reg") { col().child(el().key("reg-leaf").size(10, 10)) },
                regionWith("regw", inputs: state.region) { col().child(el().key("regw-leaf").size(10, 10)) }
            ])
        }
        _ = rt.frame(at: 0)
        for key in ["free", "cached-root", "cached-leaf"] {
            let info = try #require(rt.element(byKey: key))
            #expect(info.memo == nil)
        }
        #expect(rt.element(byKey: "ic-leaf")?.memo?.path == "inside-cached")
        let outer = try #require(rt.element(byKey: "outer")?.memo)
        let inner = try #require(rt.element(byKey: "inner")?.memo)
        #expect(outer.path == "outer")
        #expect(inner.path == "outer/inner")
        #expect(rt.element(byKey: "outer-leaf")?.memo == outer)
        #expect(rt.element(byKey: "nc-leaf")?.memo == outer)
        #expect(rt.element(byKey: "inner-leaf")?.memo == inner)
        #expect(rt.element(byKey: "reg-leaf")?.memo?.path == "reg")
        let r = try #require(rt.element(byKey: "regw-leaf")?.memo)
        #expect(r.path == "regw")
        rt.update(at: 0.1) { state, _ in state.region += 1 }
        _ = rt.frame(at: 0.1)
        #expect(rt.element(byKey: "outer")?.memo == outer)
        #expect(rt.element(byKey: "inner")?.memo == inner)
        #expect(rt.element(byKey: "regw-leaf")?.memo?.version != r.version)
        rt.update(at: 0.2) { state, _ in state.outer += 1 }
        _ = rt.frame(at: 0.2)
        #expect(rt.element(byKey: "outer")?.memo?.version != outer.version)
        #expect(rt.element(byKey: "inner")?.memo == inner)
        rt.setViewport(Vec2(400, 400), pixelScale: 2)
        _ = rt.frame(at: 0.3)
        #expect(rt.element(byKey: "inner")?.memo?.version != inner.version)
    }
}
