import Testing
@testable import Rune
@testable import RuneKit

@Suite("Movable dialog measured bounds")
struct DialogMoveBoundsTests {
    private struct App {
        var at: Vec2 = .zero
        var open = true
        var closes = 0
    }

    @Test func translatedLayersWidePanelsAndTightViewports() throws {
        let layer: [Float] = [0, 0, 600, 400]
        let panel: [Float] = [180, 120, 240, 160]
        let bounds = try #require(DialogMoveBounds(layer: layer, panel: panel, margin: 16))
        #expect(bounds == DialogMoveBounds(layer: layer, size: Vec2(240, 160), margin: 16))
        #expect(bounds.clamp(Vec2(5000, -5000)) == Vec2(164, -104))
        #expect(bounds.clamp(Vec2(-5000, 5000)) == Vec2(-164, 104))
        #expect(bounds.clamp(Vec2(.nan, .infinity)) == .zero)
        #expect(bounds.clamp(Vec2(-.infinity, .nan)) == .zero)
        let tilted = DialogMoveBounds(layer: [40, 20, 600, 400], panel: [220, 140, 240, 160], margin: 8)
        #expect(tilted?.clamp(Vec2(500, -500)) == Vec2(172, -112))
        let flush = DialogMoveBounds(layer: layer, panel: panel, margin: 0)
        #expect(flush?.clamp(Vec2(-500, 500)) == Vec2(-180, 120))
        let full = DialogMoveBounds(layer: layer, panel: [16, 16, 568, 368], margin: 16)
        #expect(full?.clamp(Vec2(200, -200)) == .zero)
        let huge = DialogMoveBounds(layer: [0, 0, 400, 320], panel: [200, 160, 0, 0], margin: 300)
        #expect(huge?.clamp(Vec2(100, -100)) == .zero)
        let tall = DialogMoveBounds(layer: [0, 0, 400, 100], panel: [100, -40, 200, 180], margin: 16)
        #expect(tall?.clamp(Vec2(0, -500)) == Vec2(0, 40))
        #expect(tall?.clamp(Vec2(0, 500)) == Vec2(0, 40))
        let wide = DialogMoveBounds(layer: [20, 0, 200, 160], panel: [-80, 30, 400, 100], margin: 80)
        #expect(wide?.horizontal == -100...100)
        #expect(DialogMoveBounds(layer: [.nan, 0, 600, 400], panel: panel, margin: 16) == nil)
        #expect(DialogMoveBounds(layer: layer, panel: [0, .infinity, 200, 100], margin: 16) == nil)
    }

    private func dialog(fit: Bool = false, margin: Float = 16, at: Vec2 = .zero) -> Runtime<App> {
        let rt = Runtime(state: App(at: at), viewport: Vec2(600, 400)) { state, _ in
            var layers: [El<App>] = []
            var dialog = Dialog<App>("edit", "Record").open(state.open).width(240).height(160)
                .movable(state.at) { $0.at = $1 }.layerMargin(margin)
                .child(el().h(54))
                .onCloseTx { state, tx in
                    state.open = false
                    state.closes += 1
                    tx.copyText("closed")
                }
            if fit { dialog = dialog.fit() }
            dialog.build(kit: .neutral(dark: false), layer: &layers)
            return root(el().sizeFull(), layers)
        }
        settle(rt)
        return rt
    }

    private func settle(_ rt: Runtime<App>) {
        _ = rt.frame(at: rt.currentTime + 0.01)
        rt.settleAll()
        _ = rt.frame(at: rt.currentTime + 0.01)
    }

    private func rect(_ key: String, _ rt: Runtime<App>) throws -> [Float] {
        try #require(rt.elements().first { $0.key == key && !$0.exiting }).rect
    }

    private func center(_ key: String, _ rt: Runtime<App>) throws -> Vec2 {
        let r = try rect(key, rt)
        return Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
    }

    @Test func everyEdgeClampsAndReversalsKeepThePressOrigin() throws {
        for fit in [false, true] {
            let margin: Float = fit ? 8 : 16
            let rt = dialog(fit: fit, margin: margin)
            let panel = try rect("edit-dialog", rt)
            let maxX = (600 - panel[2]) / 2 - margin
            let maxY = (400 - panel[3]) / 2 - margin
            let start = try center("header-drag", rt)
            rt.pointerDown(at: start, at: rt.currentTime)
            settle(rt)
            for delta in [Vec2(2000, -2000), Vec2(-2000, 2000), Vec2(15, 30), .zero] {
                rt.pointerMove(to: Vec2(start.x + delta.x, start.y + delta.y), at: rt.currentTime)
                settle(rt)
                let expected = Vec2(min(maxX, max(-maxX, delta.x)), min(maxY, max(-maxY, delta.y)))
                #expect(abs(rt.state.at.x - expected.x) < 0.01)
                #expect(abs(rt.state.at.y - expected.y) < 0.01)
                let box = try rect("edit-dialog", rt)
                #expect(box[0] >= margin - 0.01 && box[0] + box[2] <= 600 - margin + 0.01)
                #expect(box[1] >= margin - 0.01 && box[1] + box[3] <= 400 - margin + 0.01)
            }
            rt.pointerUp(at: start, at: rt.currentTime)
            #expect(rt.state.open)
        }
    }

    @Test func resizingAWindowReclampsStaleOffsetsWithoutWritingUserState() throws {
        let rt = dialog(at: Vec2(5000, -5000))
        for viewport in [Vec2(600, 400), Vec2(320, 230), Vec2(200, 130), Vec2(700, 500)] {
            rt.setViewport(viewport)
            settle(rt)
            let box = try rect("edit-dialog", rt)
            #expect(abs(box[0] + box[2] - (viewport.x - 16)) < 0.1)
            #expect(abs(box[1] - 16) < 0.1)
            #expect(rt.state.at == Vec2(5000, -5000))
        }
    }

    @Test func closeTransactionsRunOnceForEscapeHeaderAndOutsidePress() throws {
        for path in ["escape", "close", "outside"] {
            let rt = dialog()
            if path == "escape" {
                _ = rt.keyDown(KeyEvent(key: .escape), at: rt.currentTime)
            } else {
                let click = path == "outside" ? Vec2(10, 10) : try center("close", rt)
                rt.pointerDown(at: click, at: rt.currentTime)
                rt.pointerUp(at: click, at: rt.currentTime + 0.01)
            }
            settle(rt)
            #expect(rt.state.closes == 1 && !rt.state.open)
            #expect(rt.clipboard.text == "closed")
        }
    }
}

extension DialogMoveBoundsTests {
    @Test func closeActionsDeliverFocusAndAnnouncementOnTheSameCommit() throws {
        for path in ["escape", "close", "primary", "secondary", "locked"] {
            let rt = Runtime(state: App(), viewport: Vec2(600, 400)) { state, _ in
                let kit = Kit.neutral(dark: true)
                var layers: [El<App>] = []
                let dialog = Dialog<App>("edit", "Record").open(state.open).width(280)
                    .closeDisabled(path == "locked")
                    .child(col().p(12).child(text("Body")))
                    .onCloseTx { state, tx in
                        state.open = false
                        state.closes += 1
                        tx.focus("after")
                        tx.announce("Dialog dismissed")
                    }
                dialog.build(kit: kit, layer: &layers)
                let body: El<App> = col().p(20)
                    .child(Button<App>("Open").build(kit).key("opener"))
                    .child(Button<App>("Done").build(kit).key("after"))
                return root(body, layers)
            }
            settle(rt)
            let click = try center("close", rt)
            let outside = Vec2(580, 380)
            if path == "escape" || path == "locked" {
                _ = rt.keyDown(KeyEvent(key: .escape), at: 0.1)
            }
            if path == "secondary" {
                rt.secondaryDown(at: outside, at: 0.1)
                rt.secondaryUp(at: outside, at: 0.11)
            }
            if path == "close" || path == "locked" {
                rt.pointerDown(at: click, at: 0.12)
                rt.pointerUp(at: click, at: 0.13)
            }
            if path == "primary" || path == "locked" {
                rt.pointerDown(at: outside, at: 0.14)
                rt.pointerUp(at: outside, at: 0.15)
            }
            _ = rt.frame(at: 0.16)
            if path == "locked" {
                #expect(rt.state.open && rt.state.closes == 0)
            } else {
                #expect(!rt.state.open && rt.state.closes == 1)
                #expect(rt.elements().contains { !$0.exiting && $0.key == "after" && $0.focused })
                #expect(rt.accessibilityJSON(pretty: false).contains("Dialog dismissed"))
            }
        }
    }
}
