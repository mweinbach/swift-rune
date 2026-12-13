import Rune
import RuneKit
import Testing

@MainActor
struct ToolbarBandTests {
    private nonisolated static let title = "Quarterly planning notes for the upcoming cross-platform design review — architecture walkthrough and milestone breakdown"

    private func harness(
        _ width: Float, _ scale: Float,
        view: @escaping (Kit) -> El<Int>
    ) -> Runtime<Int> {
        let kit = Kit.neutral(dark: true).withTextScale(scale)
        let rt = Runtime(state: 0, viewport: Vec2(width, 200)) { _, _ in
            col().wFull().child(view(kit))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private nonisolated static func label(_ kit: Kit) -> El<Int> {
        text(title).key("title").font(kit.ty.uiMedium).ellipsis().shrink().minW(0)
    }

    private func icons(_ width: Float, scale: Float) -> Runtime<Int> {
        harness(width, scale) { k in
            var bar = Toolbar<Int>().leading(Self.label(k))
            for i in 0..<5 {
                bar = bar.trailing(IconButton<Int>(key: "b\(i)", svg: k.glyph.copy).label("Action \(i)").build(k))
            }
            return bar.build(k)
        }
    }

    private func info(_ rt: Runtime<Int>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { $0.key == key && !$0.exiting }, "Missing \(key)")
    }

    @Test func titleKeepsAMinimumAcrossTextScales() throws {
        for (scale, width, allShown): (Float, Float, Bool) in [(1, 420, true), (1.5, 420, true), (1.5, 320, false), (2.5, 420, false)] {
            let rt = icons(width, scale: scale)
            let title = try info(rt, "title")
            let leading = try info(rt, "toolbar-leading")
            let trailing = try info(rt, "toolbar-trailing")
            let first = try info(rt, "b0")
            let last = try info(rt, "b4")
            #expect(try info(rt, "toolbar").rect[3] == 48 + 28 * (scale - 1))
            #expect(title.rect[2] >= 96 * scale - 0.5)
            #expect(title.textCut && trailing.clips)
            #expect(trailing.rect[0] >= leading.rect[0] + leading.rect[2] - 0.5)
            #expect(abs(last.rect[0] + last.rect[2] - width + 12) < 0.5)
            if allShown {
                #expect(first.visible == first.rect)
            } else {
                #expect(abs(title.rect[2] - 96 * scale) < 0.5)
                #expect(first.rect[0] < title.rect[0] + title.rect[2] + max(16 * scale, 16))
            }
            for i in 0..<5 {
                let r = try info(rt, "b\(i)").visible
                if r[2] > 0 { #expect(r[0] >= title.rect[0] + title.rect[2] - 0.5) }
            }
        }
    }

    @Test func wideBandAndEmptySlots() throws {
        let rt = icons(1800, scale: 1)
        let title = try info(rt, "title")
        #expect(title.rect[0] == 12 && !title.textCut)
        var previous: ElementInfo?
        for i in 0..<5 {
            let action = try info(rt, "b\(i)")
            #expect(action.visible == action.rect)
            #expect(abs(action.rect[1] - (48 - action.rect[3]) * 0.5) < 0.5)
            if let previous { #expect(abs(action.rect[0] - previous.rect[0] - previous.rect[2] - 4) < 0.5) }
            previous = action
        }
        let trailingOnly = harness(400, 2) { k in Toolbar<Int>().trailing(el().size(40, 24)).build(k) }
        #expect(try info(trailingOnly, "toolbar-leading").rect[2] == 0)
        let leadingOnly = harness(400, 2) { k in Toolbar<Int>().leading(Self.label(k)).build(k) }
        let trailing = try info(leadingOnly, "toolbar-trailing")
        #expect(!trailing.clips && trailing.rect[2] == 0)
        #expect(try abs(info(leadingOnly, "title").rect[2] - 360) < 0.5)
    }

    @Test func searchYieldsBeforeActionsClip() throws {
        for (width, field): (Float, Float) in [(400, 164), (300, 80)] {
            let rt = harness(width, 1.5) { k in
                Toolbar<Int>().leading(Self.label(k))
                    .trailing(el().key("search").w(220).h(24).shrink().minW(80))
                    .trailing(el().key("button").size(40, 24))
                    .build(k)
            }
            let title = try info(rt, "title")
            let search = try info(rt, "search")
            let button = try info(rt, "button")
            #expect(abs(title.rect[2] - 144) < 0.5)
            #expect(abs(search.rect[2] - field) < 0.5)
            #expect(abs(button.rect[0] + button.rect[2] - width + 12) < 0.5)
            #expect(search.visible[0] >= title.rect[0] + title.rect[2] - 0.5)
        }
    }

    @Test func clippedActionCannotInterceptTheTitle() throws {
        let rt = harness(300, 1.5) { k in
            Toolbar<Int>().leading(Self.label(k))
                .trailing(el().key("hidden").size(200, 32).onPress { $0 += 1 })
                .trailing(el().key("shown").size(80, 32).onPress { $0 += 10 })
                .build(k)
        }
        let r = try info(rt, "title").rect
        let hidden = try info(rt, "hidden").rect
        let shown = try info(rt, "shown").rect
        let x = r[0] + r[2] - 10
        #expect(hidden[0] <= x && x < hidden[0] + hidden[2])
        let left = Vec2(x, hidden[1] + hidden[3] * 0.5)
        rt.pointerDown(at: left, at: 0.1)
        rt.pointerUp(at: left, at: 0.11)
        #expect(rt.state == 0)
        let right = Vec2(shown[0] + shown[2] * 0.5, shown[1] + shown[3] * 0.5)
        rt.pointerDown(at: right, at: 0.2)
        rt.pointerUp(at: right, at: 0.21)
        #expect(rt.state == 10)
    }

    @Test func sideFocusSurvivesMountingAndRemovingTheCenter() throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: 0, viewport: Vec2(600, 200)) { mode, _ in
            var bar = Toolbar<Int>()
                .leading(Button<Int>(key: "back", "Back").build(kit))
                .trailing(Button<Int>(key: "share", "Share").build(kit))
            if mode == 1 {
                bar = bar.center(text("Document.md").key("document").font(kit.ty.uiMedium).ellipsis())
            } else if mode == 2 {
                bar = bar.title("Notes")
            }
            return col().wFull().child(bar.build(kit))
        }
        _ = rt.frameStep(dt: 0)
        for key in ["back", "share"] {
            let path = try info(rt, key).path
            #expect(rt.accessibilityAction(key, .focus, at: rt.clock()))
            _ = rt.frameStep(dt: 1 / 60)
            #expect(try info(rt, key).focused)
            for mode in [1, 0, 2, 0] {
                rt.update { state, _ in state = mode }
                _ = rt.frameStep(dt: 1 / 60)
                let button = try info(rt, key)
                #expect(button.path == path)
                #expect(button.focused)
            }
        }
    }

    @Test(arguments: [Direction.ltr, .rtl])
    func centeredContentCollapsesItsGapsAtExactFit(_ direction: Direction) throws {
        for width: Float in [244, 800] {
            let rt = harness(width, 1) { k in
                Toolbar<Int>(title: "Document")
                    .leading(el().key("back").size(120, 24))
                    .trailing(el().key("share").size(100, 24))
                    .build(k).dir(direction)
            }
            let back = try info(rt, "back").rect
            let share = try info(rt, "share").rect
            let center = try info(rt, "toolbar-center").rect
            let (left, right) = direction == .ltr ? (back, share) : (share, back)
            #expect(abs(back[2] - 120) < 0.5 && abs(share[2] - 100) < 0.5)
            #expect(abs(left[0] - 12) < 0.5)
            #expect(abs(right[0] + right[2] - width + 12) < 0.5)
            if width == 244 {
                #expect(center[2] <= 0.5)
                #expect(abs(left[0] + left[2] - right[0]) < 0.5)
            } else {
                #expect(abs(center[0] + center[2] / 2 - 400) < 0.5)
                #expect(rt.isBareTitlebarDragRegion(at: Vec2(200, 24)))
            }
        }
    }

    @Test func oversizedCenterClipsHitsAtBothEdges() throws {
        let rt = harness(420, 1) { k in
            Toolbar<Int>()
                .leading(el().key("back").size(120, 24).onPress { $0 += 1 })
                .center(el().key("document").size(300, 24).minW(300).onPress { $0 += 10 })
                .trailing(el().key("share").size(100, 24).onPress { $0 += 100 })
                .build(k)
        }
        let left = try info(rt, "back").rect
        let right = try info(rt, "share").rect
        let center = try info(rt, "document")
        #expect(center.rect[2] >= 299.5)
        #expect(center.visible[0] >= left[0] + left[2] - 0.5)
        #expect(center.visible[0] + center.visible[2] <= right[0] + 0.5)
        let probes = [left[0] + left[2] - 10, right[0] + 10, center.visible[0] + center.visible[2] / 2]
        for (index, x) in probes.enumerated() {
            let point = Vec2(x, 24)
            let t = Double(index + 1)
            #expect(center.rect[0] < x && x < center.rect[0] + center.rect[2])
            #expect(!rt.isBareTitlebarDragRegion(at: point))
            rt.pointerMove(to: point, at: t)
            rt.pointerDown(at: point, at: t + 0.01)
            rt.pointerUp(at: point, at: t + 0.02)
            _ = rt.frame(at: t + 0.03)
            #expect(rt.state == [1, 101, 111][index])
        }
    }

    @Test func centeredWindowContentAndTabPrecedence() throws {
        let rt = harness(800, 1) { _ in
            WindowTitlebar<Int>().key("bar").tabs(el().key("old"))
                .leading(el().key("left-a").size(20, 20))
                .leading(el().key("left-b").size(16, 20))
                .trailing(el().key("right").size(70, 20))
                .title("Document").fill(.white).build(Kit.neutral(dark: true))
        }
        let title = try info(rt, "bar-title")
        #expect(try info(rt, "bar").label == "Document")
        #expect(try info(rt, "bar").fill == .white)
        #expect(abs(title.rect[0] + title.rect[2] * 0.5 - 400) < 0.5)
        #expect(try info(rt, "left-a").rect[0] < info(rt, "left-b").rect[0])
        #expect(!rt.elements().contains { $0.key == "old" })
        let tabs = harness(800, 1) { k in
            WindowTitlebar<Int>(title: "Replaced").center(el().key("old")).tabs(el().key("new").wFull()).build(k)
        }
        #expect(!tabs.elements().contains { $0.key == "old" || $0.text == "Replaced" })
        #expect(try info(tabs, "new").rect[2] > 600)
    }
}
