import RuneMotion
import Testing
@testable import Rune

@Suite("Presented links and scroll clipping")
struct RetainedPresentedBoxTests {
    private func document() -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(320, 340), pixelScale: 1) { _, _ in
            let rows: [El<Int>] = (0..<16).map { index in
                text("Open docs now").key("rich-\(index)").size(190, 40).shrink(0)
                    .link(TextLink(5..<9, id: "link-\(index)"))
                    .onLink { state, _ in state = index + 1 }
            }
            let layer = RetainedLayerSpec(id: 7, scroll: .vertical(.vertical(0, 640), initialY: 0))
            return el().sizeFull().child(
                col().key("scroll").absolute(x: 20, y: 40).size(200, 160)
                    .scrollY().children(rows).retainedLayer(layer))
        }
    }

    @Test(arguments: [false, true])
    func inlineLinksCrossBothViewportEdgesWithoutRebuilding(reference: Bool) throws {
        let rt = document()
        if reference { _ = rt.frame(at: 0) } else { _ = rt.renderFrame(at: 0) }
        let generation = rt.viewCommitCount
        let base = try #require(rt.element(byKey: "link-0"))
        let node = try #require(rt.element(byKey: "rich-0"))
        let linkX = base.rect[0] + base.rect[2] / 2
        let cut = (base.rect[1] + base.rect[3] / 2 - 40).rounded()
        let frame = try #require(rt.presentSendProperty(.scrollDelta(id: 7, delta: Vec2(0, cut))))
        #expect(frame.layer(7)?.scrollOffset.y == cut)
        let click = try rt.findClickPoint("link-0")
        let partial = try #require(rt.element(byKey: "link-0"))
        #expect(partial.rect[1] < 40)
        #expect(partial.rect[1] + partial.rect[3] > 40)
        #expect(partial.visible[1] == 40)
        #expect(partial.visible[3] < base.rect[3])
        #expect(click.y >= 40 && click.y < partial.rect[1] + partial.rect[3])
        let inside = Vec2(linkX, click.y)
        let outside = Vec2(linkX, (partial.rect[1] + 40) / 2)
        #expect(rt.linkIndex(atPath: node.path, at: inside) == 0)
        #expect(rt.linkIndex(atPath: node.path, at: outside) == nil)
        #expect(rt.elementAt(outside.x, outside.y)?.key != "rich-0")
        #expect(rt.element(byKey: "scroll")?.scrolled == [0, cut])
        #expect(partial.carriedScrolled == [0, cut])
        #expect(rt.viewCommitCount == generation)
        // Materializing reports must not detach later sampled geometry.
        _ = rt.elements()
        _ = try #require(rt.presentSendProperty(.scrollDelta(id: 7, delta: Vec2(0, 40 - cut))))
        let next = try rt.findClickPoint("link-4")
        #expect(next.y >= 160 && next.y < 200)
        let reports = rt.elements()
        let shown = try #require(reports.first { $0.key == "link-4" })
        #expect(shown.visible[1] >= 160 && shown.visible[1] + shown.visible[3] <= 200)
        #expect(shown.visible[3] > 0)
        #expect(shown.carriedScrolled == [0, 40])
        #expect(reports.first { $0.key == "link-0" }?.visible == [0, 0, 0, 0])
        #expect(reports.first { $0.key == "link-6" }?.visible == [0, 0, 0, 0])
        for key in ["link-0", "link-6"] {
            do { _ = try rt.findClickPoint(key); Issue.record("clipped link \(key) was clickable") }
            catch { guard case .notVisible = error else { throw error } }
        }
        #expect(rt.viewCommitCount == generation)
        rt.observePointer(at: next, at: 0.01)
        #expect(rt.hoveredLink?.path == rt.element(byKey: "rich-4")?.path)
        rt.observePointer(at: outside, at: 0.02)
        #expect(rt.hoveredLink == nil)
    }

    @Test func innerClipMovesIndependentlyOfViewport() throws {
        let rt = Runtime(state: 0, viewport: Vec2(320, 340), pixelScale: 1) { _, _ in
            let layer = RetainedLayerSpec(id: 3, scroll: .vertical(.vertical(0, 640), initialY: 0))
            return el().sizeFull().child(
                col().key("scroll").absolute(x: 20, y: 40).size(200, 160).scrollY().children([
                    el().size(180, 160).shrink(0),
                    el().key("card").size(180, 24).shrink(0).clipY().child(
                        el().key("button").absolute(x: 4, y: 8).size(120, 48).bg(.black).onClick { $0 += 1 }
                    ),
                    el().size(180, 380).shrink(0)
                ]).retainedLayer(layer))
        }
        _ = rt.renderFrame(at: 0)
        _ = try #require(rt.presentSendProperty(.scrollDelta(id: 3, delta: Vec2(0, 64))))
        let point = try rt.findClickPoint("button")
        let button = try #require(rt.element(byKey: "button"))
        #expect(button.rect[1] == 144)
        #expect(button.visible[1] == 144)
        #expect(button.visible[3] == 16)
        #expect(point.y == 152)
        #expect(rt.elementAt(point.x, 174)?.key != "button")
    }
}
