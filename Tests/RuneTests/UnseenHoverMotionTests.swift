import RuneMotion
import Testing
@testable import Rune

@Suite("Layout motion under hover and clipping", .serialized)
struct UnseenHoverMotionTests {
    private func draw(_ rt: Runtime<Bool>, _ frame: Int, _ native: Bool) {
        let time = Double(frame) / 120
        if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
    }

    private func actionRow(_ key: String, _ action: String, width: Float) -> El<Bool> {
        row().key(key).size(width, 40).justifyBetween().bg(.white).hoverGroup()
            .child(el().key("\(key)-name").size(60, 20).bg(.white))
            .child(el().key(action).size(24, 20).bg(.white).groupOpacity(0, 1))
    }

    private func springing(_ rt: Runtime<Bool>, _ key: String) throws -> Bool {
        let id = try #require(rt.flatNodes.first(where: { $0.key == key })?.nodeId)
        return rt.scene.store.isAnimating(id, Props.FRAME)
    }

    @Test(arguments: [false, true])
    func actionRevealedDuringSpringStaysAlignedWithTheWideningRow(native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(500, 200)) { wide, _ in
            let width: Float = wide ? 400 : 200
            let bar = actionRow("row", "action", width: width).h(32)
                .child(el().key("plain").absolute(x: width - 24, y: 0).size(24, 20).bg(.white).opacity(0))
                .child(el().key("dead").absolute(x: width - 24, y: 0).size(24, 20).bg(.white).groupOpacity(0, 0))
            return col().sizeFull().child(bar)
        }
        draw(rt, 0, native)
        draw(rt, 1, native)
        let before = try #require(rt.element(byKey: "action"))
        #expect(before.opacity < 1.0 / 512)
        #expect(abs(before.rect[0] - 176) < 0.01)
        rt.update { wide, tx in wide = true; tx.animated() }
        for i in 1...300 {
            if i == 3 { rt.pointerMove(to: Vec2(50, 16), at: Double(i + 1) / 120) }
            draw(rt, i + 1, native)
            let bar = try #require(rt.element(byKey: "row"))
            let button = try #require(rt.element(byKey: "action"))
            let gap = button.rect[0] + button.rect[2] - bar.rect[0] - bar.rect[2]
            if i == 1 {
                #expect(bar.rect[2] < 350)
                #expect(try springing(rt, "action"))
                for key in ["plain", "dead"] {
                    #expect(try !springing(rt, key))
                    let mark = try #require(rt.element(byKey: key))
                    #expect(abs(mark.rect[0] - 376) < 0.5)
                }
            }
            if i == 3 {
                #expect(bar.rect[2] < 390)
                #expect(button.opacity > 0.5)
                #expect(abs(gap) <= 0.5)
            }
            try #require(gap <= 0.5)
            if i > 3 && !rt.isAnimating { break }
        }
        #expect(!rt.isAnimating)
        let button = try #require(rt.element(byKey: "action"))
        #expect(abs(button.rect[0] + button.rect[2] - 400) < 0.5)
        #expect(button.opacity > 0.5)
    }

    @Test(arguments: [false, true])
    func clippedAndOffscreenActionsStillLandImmediately(native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(500, 200)) { wide, _ in
            let w: Float = wide ? 400 : 200
            var content: El<Bool> = col().key("content")
            for i in 0..<12 { content = content.child(actionRow("r\(i)", "a\(i)", width: w)) }
            return col().sizeFull()
                .child(col().key("scroll").wFull().h(100).scrollY().child(content))
                .child(col().key("zero").size(500, 0).clipSoft(0)
                    .child(actionRow("rz", "az", width: w).absolute(x: 0, y: 0)))
                .child(actionRow("rOutside", "outside", width: w).absolute(x: 0, y: 300))
        }
        draw(rt, 0, native)
        draw(rt, 1, native)
        rt.update { wide, tx in wide = true; tx.animated() }
        draw(rt, 2, native)
        #expect(try springing(rt, "a0"))
        for key in ["a10", "az", "outside"] {
            #expect(try !springing(rt, key))
            let id = try #require(rt.flatNodes.first { $0.key == key }?.nodeId)
            let frame = try #require(rt.scene.get(id, Props.FRAME))
            #expect(abs(frame.x - 376) < 0.01)
        }
    }
    @Test(arguments: [false, true])
    func zeroScaleAncestorLetsTheFirstGrowthStepLandAVirtualEntrance(native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(240, 180)) { mounted, _ in
            let rows: El<Bool> = col().key("rows").wFull().growth()
                .virtualRows(count: mounted ? 2 : 1, estimatedRowHeight: 30,
                             key: { _, i in i == 1 ? "cmd" : "head" }) { _, i in
                    if i == 1 {
                        return el().wFull().h(30).bg(.white)
                            .foldGlide(Spring(duration: 0.26, bounce: 0)).transition(.opacity)
                    }
                    return el().wFull().h(40).bg(.white)
                }
            return col().sizeFull().scale(0)
                .child(col().sizeFull().scrollY(stickBottom: true).child(rows))
        }
        draw(rt, 0, native)
        rt.update { mounted, tx in
            mounted = true
            tx.growVisibleTail("rows")
        }
        draw(rt, 0, native)
        let id = try #require(rt.flatNodes.first { $0.key == "cmd" }?.nodeId)
        #expect(rt.scene.phase(id) == .entering)
        draw(rt, 1, native)
        #expect(rt.scene.phase(id) != .entering)
        draw(rt, 1, native)
        let presented = try #require(rt.scene.presented(id))
        #expect(abs(presented.opacity - 1) < 0.001)
    }

    @Test(arguments: [false, true])
    func onlyTheConstrainedAxisSuppressesOverflowMotion(native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(500, 200)) { wide, _ in
            let w: Float = wide ? 400 : 200
            return col().sizeFull()
                .child(col().size(500, 0).clipX()
                    .child(actionRow("visible", "visibleAction", width: w).absolute(x: 0, y: 60)))
                .child(col().size(500, 0).clipY()
                    .child(actionRow("clipped", "clippedAction", width: w).absolute(x: 0, y: 60)))
        }
        draw(rt, 0, native)
        draw(rt, 1, native)
        rt.update { wide, tx in wide = true; tx.animated() }
        draw(rt, 2, native)
        #expect(try springing(rt, "visibleAction"))
        #expect(try !springing(rt, "clippedAction"))
    }
}
