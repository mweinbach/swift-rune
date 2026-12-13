import Testing
import RuneMotion
@testable import Rune

@Suite("Grid and flex placement on reused memo roots")
struct GridMemoStyleTests {
    @Test func changedRootOverridesInvalidateTheCachedPlacement() throws {
        let rt = Runtime(state: false, viewport: Vec2(400, 400), pixelScale: 1) { changed, _ in
            let wrap: El<Bool> = memo("wrap", UInt64(0)) {
                row().size(100, 100).flexWrap()
                    .child(el().key("w0").size(40, 20))
                    .child(el().key("w1").size(40, 20))
                    .child(el().key("w2").size(40, 20))
            }
            let grid: El<Bool> = memo("jgrid", UInt64(0)) {
                el().w(200).equalColumns(2)
                    .child(el().key("ja").size(40, 20))
                    .child(el().key("jb").size(40, 20))
            }
            let cell: El<Bool> = memo("js_item", UInt64(0)) { el().size(40, 20) }
            let flow: El<Bool> = memo("fgrid", UInt64(0)) {
                el().size(200, 100)
                    .gridTemplateColumns([.fixed(100), .fixed(100)])
                    .gridTemplateRows([.fixed(50), .fixed(50)])
                    .child(el().key("f0"))
                    .child(el().key("f1"))
            }
            return col().w(300)
                .child(wrap.alignContent(changed ? .end : .normal))
                .child(grid.justifyItems(changed ? .end : .normal))
                .child(el().key("jsgrid").w(200).equalColumns(2).justifyItems(.start)
                    .child(cell.justifySelf(changed ? .center : .auto)))
                .child(flow.gridAutoFlow(changed ? .column : .row))
        }
        func delta(_ parent: String, _ child: String) throws -> Vec2 {
            let a = try #require(rt.element(byKey: parent)?.target)
            let b = try #require(rt.element(byKey: child)?.target)
            return Vec2(b[0] - a[0], b[1] - a[1])
        }
        for tick in 0...2 {
            let changed = tick == 1
            if tick > 0 {
                rt.update(at: Double(tick)) { state, _ in state = changed }
            }
            _ = rt.frame(at: Double(tick))
            #expect(try delta("wrap", "w2").y == (changed ? 80 : 50))
            #expect(try delta("jgrid", "ja").x == (changed ? 60 : 0))
            #expect(try delta("jsgrid", "js_item").x == (changed ? 30 : 0))
            #expect(try delta("fgrid", "f1") == (changed ? Vec2(0, 50) : Vec2(100, 0)))
        }
    }
}
