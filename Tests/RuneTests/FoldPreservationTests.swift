import RuneMotion
import Testing
@testable import Rune

@Suite("Fold retargeting during background updates")
struct FoldPreservationTests {
    private struct Page {
        var open = false
        var count = 10
        var lastHeight: Float = 32
    }

    private func page(_ pair: Bool = false, scrolling: Bool = false) -> Runtime<Page> {
        let rt = Runtime(state: Page(), viewport: Vec2(400, 900), pixelScale: 1) { state, _ in
            var fold: El<Page> = col().key("fold").wFull().foldGlide(Spring(duration: 0.24, bounce: 0))
                .child(el().key("header").h(28))
            if state.open {
                func steps(_ key: String) -> El<Page> {
                    var group: El<Page> = col().key(key).w(180).growth()
                    for i in 0..<state.count {
                        group = group.child(el().key("\(key)-\(i)").wFull().h(i == 9 ? state.lastHeight : 32))
                    }
                    return group
                }
                let content: El<Page>
                if scrolling {
                    content = col().child(col().key("viewport").h(200).scrollY().child(steps("a")))
                        .child(el().key("tail").h(32))
                } else {
                    content = pair ? row().child(steps("a")).child(steps("b")) : steps("a")
                }
                fold = fold.child(col().key("body").wFull().rideBottom(0).child(content))
            }
            return col().key("root").child(col().key("stack").wFull().growth()
                .child(el().key("before").h(40)).child(fold).child(el().key("after").h(40)))
        }
        rt.motionNeedsCause = true
        _ = rt.frame(at: 0)
        rt.update { page, tx in page.open = true; tx.animated() }
        for i in 1...4 { _ = rt.frame(at: Double(i) / 120) }
        return rt
    }

    @Test(arguments: [false, true])
    func unpromptedAppendDoesNotDisplaceVisibleRows(pair: Bool) throws {
        let rt = page(pair)
        let before = try #require(rt.element(byKey: "a-9")?.rect[1])
        let height = try #require(rt.element(byKey: "fold")?.rect[3])
        #expect(height > 35 && height < 340)
        rt.update { page, _ in page.count += 1 }
        _ = rt.frame(at: rt.currentTime)
        let after = try #require(rt.element(byKey: "a-9")?.rect[1])
        let newRow = try #require(rt.growthRows.first { $0.key.hasSuffix("/@a-10") }?.value)
        #expect(abs(after - before) < 0.5)
        #expect(newRow.track.h < 0.5)
        let track = try #require(rt.growthRows.first { $0.key.hasPrefix("fold:") }?.value.track)
        #expect(track.moving)
        #expect(abs(track.target - 380) < 0.01)
        rt.update { page, tx in page.count += 1; tx.instant() }
        _ = rt.frame(at: rt.currentTime + 1.0 / 120)
        let landed = try #require(rt.element(byKey: "fold")?.rect[3])
        #expect(abs(landed - 412) < 0.01)
    }

    @Test func collapsingNestedRowDoesNotPushItsSiblingsDown() throws {
        let rt = page()
        let before = try #require(rt.element(byKey: "a-8")?.rect[1])
        rt.update { page, tx in page.lastHeight = 8; tx.animated() }
        _ = rt.frame(at: rt.currentTime)
        let after = try #require(rt.element(byKey: "a-8")?.rect[1])
        #expect(abs(after - before) < 0.5)
    }

    @Test func nestedScrollportConsumesItsOwnGrowth() throws {
        let rt = page(scrolling: true)
        let before = try #require(rt.element(byKey: "tail")?.rect[1])
        rt.update { page, tx in page.count += 4; tx.animated() }
        _ = rt.frame(at: rt.currentTime)
        let after = try #require(rt.element(byKey: "tail")?.rect[1])
        #expect(abs(after - before) < 0.5)
    }

    @Test(arguments: [false, true])
    func detachedVirtualFoldPreservesVelocityExceptOnResize(resize: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(300, 600), pixelScale: 1) { _, _ in
            let rows: El<Bool> = col().key("rows").wFull().growth().virtualRows(40, 80,
                key: { _, index in index == 20 ? "fold" : "row-\(index)" },
                build: { open, index in
                    guard index == 20 else { return el().wFull().h(80) }
                    let group: El<Bool> = col().wFull().child(el().key("header").h(28))
                        .children(open ? [el().key("body").h(472)] : [])
                    return col().wFull().foldGlide(Spring(duration: 0.24, bounce: 0)).child(group)
                })
            return col().key("scroll").wFull().hFull().scrollY(stickBottom: true).child(rows)
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: 1550) }
        for i in 1...4 { _ = rt.frame(at: Double(i) / 120) }
        #expect(rt.scrollPinned(forKey: "scroll") == false)
        rt.update { open, tx in open = true; tx.keepOnScreen("fold"); tx.animated() }
        for i in 5...7 { _ = rt.frame(at: Double(i) / 120) }
        let before = try #require(rt.growthRows.first { $0.key.hasPrefix("fold:") }?.value.track)
        #expect(before.moving)
        #expect(before.h > 30 && before.h < 450)
        if resize { rt.setViewport(Vec2(360, 600)) }
        else { rt.markNeedsCommit() }
        _ = rt.frame(at: rt.currentTime)
        let after = try #require(rt.growthRows.first { $0.key.hasPrefix("fold:") }?.value.track)
        #expect(after.moving != resize)
        #expect(abs(after.h - (resize ? 500 : before.h)) < 0.001)
    }
}
