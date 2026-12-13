import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Packed node inheritance and reuse")
struct NodePackingOverflowTests {
    private struct Model {
        var count = 260
        var offset = 0
        var tick = 0
        var fast = false
    }

    private static func curve(_ index: Int) -> Anim<Float> {
        Anim<Float>(curve: .tween(duration: Float(index) * 0.01, easing: .linear))
    }

    @Test func inheritedStylesAndInsetsSurviveMemoReuseResizeAndRest() throws {
        let runtime = Runtime(state: Model(), viewport: Vec2(400, 200), pixelScale: 1) { model, _ in
            let rows: El<Model> = memo("items", deps: [model.count, model.offset]) {
                var children = [El<Model>]()
                for number in 1...model.count {
                    let index = number + model.offset
                    var item: El<Model> = row().key("item-\(number)").pl(Float(index)).h(12)
                        .child(el().key("child-\(number)").size(2, 2))
                        .hoverMotionWithin(Self.curve(index), .instant)
                    item.styleSpring = Spring(duration: Float(index) * 0.01)
                    children.append(item)
                }
                return col().key("items").wFull().children(children)
            }
            let inherited: El<Model> = memo("footer", deps: 0) { el().key("footer").size(8, 8) }
            return col().key("root").sizeFull().child(rows).child(inherited)
                .child(text("\(model.tick)").h(12))
                .hoverMotionWithin(Self.curve(model.fast ? 8 : 22), .instant)
        }

        func check(_ count: Int, offset: Int, fast: Bool) throws {
            let byKey = Dictionary(uniqueKeysWithValues: runtime.flatNodes.compactMap { node in
                node.key.map { ($0, node) }
            })
            let footer = try #require(byKey["footer"])
            #expect(runtime.inheritedHoverCurvesByPath[footer.path]?.enter == Self.curve(fast ? 8 : 22))
            for number in [1, 2, 252, 253, 254, 255, 256, 260] where number <= count {
                let parent = try #require(byKey["item-\(number)"])
                let child = try #require(byKey["child-\(number)"])
                let index = number + offset
                #expect(parent.el.layout.padding.left == Float(index))
                #expect(parent.el.styleSpring == Spring(duration: Float(index) * 0.01))
                #expect(runtime.inheritedHoverCurvesByPath[child.path]?.enter == Self.curve(index))
            }
        }

        _ = runtime.frame(at: 0)
        try check(260, offset: 0, fast: false)
        runtime.update { model, _ in model.tick += 1 }
        _ = runtime.frame(at: 0.1)
        try check(260, offset: 0, fast: false)
        runtime.setViewport(Vec2(450, 210), pixelScale: 1)
        _ = runtime.frame(at: 0.2)
        try check(260, offset: 0, fast: false)
        runtime.update { model, _ in model.offset = 2; model.fast = true }
        _ = runtime.frame(at: 0.3)
        try check(260, offset: 2, fast: true)
        runtime.update { model, tx in model.count = 2; tx.instant() }
        _ = runtime.frame(at: 0.4)
        runtime.rest(at: 2.0)
        try check(2, offset: 2, fast: true)
        #expect(!runtime.inheritedHoverCurvesByPath.keys.contains { $0.hasSuffix("@child-260") })
    }
}
