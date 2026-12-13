import Testing
@testable import Rune

@Suite("Virtual rows in an explicitly sized root scrollport")
struct VirtualRootBoundsTests {
    private func runtime(horizontal: Bool, fixed: Bool) -> Runtime<Void> {
        let size = horizontal ? Vec2(140, 240) : Vec2(240, 140)
        return Runtime(state: (), viewport: size) { _, _ in
            if horizontal {
                let tiles: El<Void> = row().key("tiles").hFull()
                    .virtualCols(200, 24, key: { _, i in "tile\(i)" }) { _, _ in el().size(24, 240) }
                let root: El<Void> = row().key("root").scrollX().child(tiles)
                return fixed ? root.size(120, 240) : root.sizeFull()
            }
            let tiles: El<Void> = col().key("tiles").wFull().growth()
                .virtualRows(200, 24, key: { _, i in "tile\(i)" }) { _, _ in el().size(240, 24) }
            let root: El<Void> = col().key("root").scrollY().child(tiles)
            return fixed ? root.size(240, 120) : root.sizeFull()
        }
    }

    private func settle(_ rt: Runtime<Void>, at now: Double) {
        for i in 0..<48 {
            _ = rt.frame(at: now + Double(i) / 60)
            if !rt.hasPendingCommit && !rt.isAnimating { return }
        }
        Issue.record("The virtual window did not settle")
    }

    @Test(arguments: [false, true])
    func refillingOverscanKeepsTheLastTileInView(horizontal: Bool) throws {
        let rt = runtime(horizontal: horizontal, fixed: true)
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.scrollIntoViewIn("root", "tile199") }
        let axis = horizontal ? 0 : 1
        for phase in 1...3 {
            if phase == 2 { rt.invalidate(at: 2) }
            if phase == 3 { rt.viewport = horizontal ? Vec2(200, 240) : Vec2(240, 200) }
            settle(rt, at: Double(phase))
            #expect(rt.scrollOffset64(forKey: "root")[axis] == 4_680)
            #expect(rt.scrollMax64(forKey: "root")[axis] == 4_680)
            let last = try #require(rt.element(byKey: "tile199"))
            #expect(last.rect[axis] == 96)
            #expect(last.visible[axis + 2] == 24)
        }
    }

    @Test(arguments: [false, true])
    func flexibleRootStillFollowsARealResize(horizontal: Bool) throws {
        let rt = runtime(horizontal: horizontal, fixed: false)
        settle(rt, at: 0)
        let axis = horizontal ? 0 : 1
        rt.update(at: 1) { _, tx in tx.scrollIntoViewIn("root", "tile199") }
        settle(rt, at: 1)
        #expect(rt.scrollOffset64(forKey: "root")[axis] == 4_660)
        rt.viewport = horizontal ? Vec2(188, 240) : Vec2(240, 188)
        settle(rt, at: 2)
        #expect(rt.scrollOffset64(forKey: "root")[axis] == 4_612)
        #expect(rt.scrollMax64(forKey: "root")[axis] == 4_612)
        let last = try #require(rt.element(byKey: "tile199"))
        #expect(last.visible[axis + 2] == 24)
    }
}
