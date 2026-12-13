// crates/rune/src/runtime/{elements/inspect,frame/host_bridge}.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Runtime trace probes")
struct RuntimeInspectionTests {
    @Test func blankLeavesRecognizeIndirectDrawingAndInteractionInk() throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 360), pixelScale: 1) { _, _ in
            let plain: El<Void> = el().size(24, 18)
            let rows: [El<Void>] = [
                plain.key("spacer"),
                plain.key("invisible").border(1, .transparent),
                plain.key("focusable").focusable(),
                plain.key("material").systemMaterial(.popover),
                plain.key("outline").outline(width: 1, offset: 2, color: .white),
                plain.key("hover").hoverFill(.white),
                plain.key("press").pressFill(.white),
                plain.key("gradient").linearGradient(angle: 0, stops: [(0, .black), (1, .white)]),
                plain.key("stroke").borderGradient(width: 1, top: .transparent, bottom: .white),
                plain.key("effect").effect(1),
                plain.key("shape").shapeWithRev(ShapeRevision()) { _, _, sh in
                    sh.rect([0, 0, 8, 8], color: .black)
                },
                plain.key("parent").child(el().key("nested").size(12, 12).bg(.black))
            ]
            return col().key("root").sizeFull().children(rows)
        }
        _ = rt.renderFrame(at: 0)
        let blank = rt.blankLeaves()
        let names = rt.flatNodes.filter { blank.contains($0.path) }.compactMap(\.key)
        #expect(Set(names) == ["spacer", "invisible"])
    }

    @Test func traceGoalsExposeParentSpaceBeforeScrolling() throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 140), pixelScale: 1) { _, _ in
            col().key("list").sizeFull().scroll()
                .child(el().key("box").size(100, 200).offset(2, 3).scale(0.75))
        }
        _ = rt.renderFrame(at: 0)
        let child = try #require(rt.flatNodes.first { $0.key == "box" })
        let goal = try #require(rt.traceGoals().first { $0.path == child.path }?.goal)
        #expect(goal == [child.localRect.x, child.localRect.y, child.localRect.width,
                         child.localRect.height, 2, 3, 0.75])
        #expect(!rt.elementIsSecure("missing-path"))
    }
}
