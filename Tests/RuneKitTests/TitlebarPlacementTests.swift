import Rune
import RuneKit
import Testing

/// Geometric center, slot clearance and caption-button insets are independent.
@MainActor
struct TitlebarPlacementTests {
    private nonisolated static let long = "Very_Long_Document_Name_For_Menu_Bar_Clearance_Check_2026_Final.md"

    private func mount(
        _ width: Float,
        chrome: ChromeInsets = ChromeInsets(),
        leading: Float = 0,
        trailing: Float = 28,
        rtl: Bool = false,
        content: @escaping (WindowTitlebar<Int>, Kit) -> WindowTitlebar<Int>
    ) -> Runtime<Int> {
        let kit = Kit.neutral(dark: true)
        let runtime = Runtime(state: 0, viewport: Vec2(width, 200)) { _, _ in
            var bar = WindowTitlebar<Int>.fromInsets(chrome, key: "bar")
                .direction(rtl ? .rtl : .ltr)
            if leading > 0 {
                bar = bar.leading(el().key("leading").size(leading, 24).role(.button)
                    .onClick { state, _ in state += 1 })
            }
            if trailing > 0 {
                bar = bar.trailing(el().key("trailing").size(trailing, 24).role(.button)
                    .onClick { state, _ in state += 10 })
            }
            return col().dir(rtl ? .rtl : .ltr).sizeFull().child(content(bar, kit).build(kit))
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func bounds(_ rt: Runtime<Int>, _ key: String) throws -> SIMD4<Float> {
        SIMD4(try #require(rt.element(byKey: key)).rect)
    }

    private func checkClearance(
        _ rt: Runtime<Int>, _ key: String, leading: String = "leading", trailing: String = "trailing"
    ) throws {
        let left = try bounds(rt, leading)
        let right = try bounds(rt, trailing)
        let center = try bounds(rt, key)
        #expect(center.x >= left.x + left.z + 5.5)
        #expect(center.x + center.z <= right.x - 5.5)
    }

    @Test func centerUsesWindowMidpointAcrossPhysicalInsets() throws {
        let mac = mount(1000, chrome: ChromeInsets(leading: 78, height: 38), leading: 180) { bar, _ in
            bar.title("Document.md")
        }
        let title = try bounds(mac, "bar-title")
        #expect(abs(title.x + title.z / 2 - 500) <= 0.5)
        #expect(abs(try bounds(mac, "leading").x - 92) <= 0.5)
        let macRight = try bounds(mac, "trailing")
        #expect(abs(macRight.x + macRight.z - 988) <= 0.5)
        let win = mount(1000, chrome: ChromeInsets(trailing: 138, height: 32), leading: 220) { bar, _ in
            bar.center(el().key("custom").size(120, 24))
        }
        let custom = try bounds(win, "custom")
        #expect(abs(custom.z - 120) <= 0.5)
        #expect(abs(custom.x + custom.z / 2 - 500) <= 0.5)
        #expect(abs(try bounds(win, "leading").x - 14) <= 0.5)
        let winRight = try bounds(win, "trailing")
        #expect(abs(winRight.x + winRight.z - 850) <= 0.5)
        let rtl = mount(1000, chrome: ChromeInsets(leading: 78, trailing: 138, height: 38),
                        leading: 160, rtl: true) { bar, _ in
            bar.center(el().key("custom").size(100, 24))
        }
        let reversed = try bounds(rtl, "custom")
        #expect(abs(reversed.x + reversed.z / 2 - 500) <= 0.5)
        let lead = try bounds(rtl, "leading")
        #expect(abs(lead.x + lead.z - 848) <= 0.5)
        #expect(abs(try bounds(rtl, "trailing").x - 90) <= 0.5)
    }

    @Test func slideBeforeShrinkingAndNeverOverlap() throws {
        for (width, leading, custom) in [(Float(600), Float(220), Float(200)), (500, 260, 80)] {
            let rt = mount(width, leading: leading) { bar, _ in
                bar.center(el().key("custom").size(custom, 24))
            }
            try checkClearance(rt, "custom")
            #expect(abs(try bounds(rt, "custom").z - custom) <= 0.5)
        }
        let rt = mount(560, chrome: ChromeInsets(trailing: 138, height: 32), leading: 220) { bar, _ in
            bar.title(Self.long)
        }
        try checkClearance(rt, "bar-title")
        #expect(try bounds(rt, "bar-title").z > 20)
        #expect(abs(try bounds(rt, "leading").z - 220) <= 0.5)
        let right = try bounds(rt, "trailing")
        #expect(abs(right.z - 28) <= 0.5)
        #expect(right.x + right.z <= 410.5)
        let composite = mount(520, chrome: ChromeInsets(leading: 78, height: 38), leading: 180) { bar, kit in
            let label: El<Int> = text(Self.long).key("text").font(kit.ty.uiMedium).ellipsis()
            return bar.center(row().key("row").gap(6).itemsCenter().child(el().size(16, 16)).child(label))
        }
        try checkClearance(composite, "row")
        let rowBounds = try bounds(composite, "row")
        let textBounds = try bounds(composite, "text")
        #expect(textBounds.x + textBounds.z <= rowBounds.x + rowBounds.z + 0.5)
    }

    @Test func buttonHitsWinOverBareDragRegionsInAllThreeSlots() throws {
        let chrome = ChromeInsets(leading: 78, height: 40)
        let plain = mount(900, chrome: chrome, leading: 80, trailing: 40) { bar, _ in
            bar.title("Document.md")
        }
        for x: Float in [270, 450, 690] {
            #expect(plain.isBareTitlebarDragRegion(at: Vec2(x, 20)))
        }
        let rt = mount(900, chrome: chrome, leading: 80, trailing: 40) { bar, kit in
            bar.center(Button<Int>("Workspace").onPress { $0 += 100 }.build(kit).key("center"))
        }
        for (i, key) in ["leading", "center", "trailing"].enumerated() {
            let rect = try bounds(rt, key)
            let point = Vec2(rect.x + rect.z / 2, 20)
            if key == "center" { #expect(abs(point.x - 450) <= 0.5) }
            #expect(!rt.isBareTitlebarDragRegion(at: point))
            rt.pointerMove(to: point, at: Double(i) + 0.01)
            rt.pointerDown(at: point, at: Double(i) + 0.02)
            rt.pointerUp(at: point, at: Double(i) + 0.03)
            _ = rt.frame(at: Double(i) + 0.04)
            #expect(rt.takeTitlebarAction() == nil)
        }
        #expect(rt.state == 111)
    }

    @Test func realMenuButtonsStayAlignedAndTabsKeepTheirOwnBand() throws {
        let chrome = ChromeInsets(leading: 78, trailing: 138, height: 36)
        func menu(_ width: Float, empty: Bool = false) -> Runtime<Int> {
            mount(width, chrome: chrome, trailing: 0) { bar, kit in
                var result = bar.topPadding(8)
                if !empty {
                    for key in ["File", "Edit", "View", "Window", "Help"] {
                        result = result.leading(Button<Int>(key: key, key).build(kit))
                    }
                }
                let bell = IconButton<Int>(key: "bell", svg: kit.glyph.close).label("Notifications").build(kit)
                return result.trailing(bell).tabs(el().key("dropped").size(80, 20))
                    .title(width >= 1000 ? "Notes.md" : Self.long)
            }
        }
        let wide = menu(1100)
        #expect(wide.element(byKey: "dropped") == nil)
        let title = try bounds(wide, "bar-title")
        let help = try bounds(wide, "Help")
        let bell = try bounds(wide, "bell")
        #expect(abs(title.x + title.z / 2 - 550) <= 0.5)
        #expect(abs(title.y + title.w / 2 - 22) <= 1)
        let menuY = help.y + help.w / 2
        #expect(abs(menuY - bell.y - bell.w / 2) <= 1)
        let narrow = menu(640)
        try checkClearance(narrow, "bar-title", leading: "Help", trailing: "bell")
        #expect(abs(try bounds(narrow, "Help").z - help.z) <= 0.5)
        let last = try bounds(narrow, "bell")
        #expect(last.x + last.z <= 490.5)
        let empty = menu(640, empty: true)
        let caption = try bounds(empty, "bar-title")
        #expect(caption.x >= 97.5)
        #expect(caption.x + caption.z <= (try bounds(empty, "bell").x) - 5.5)
        let tabs = mount(800, chrome: chrome, leading: 40, trailing: 40) { bar, _ in
            bar.title("Replaced").tabs(el().key("strip").size(120, 24))
        }
        let start = try bounds(tabs, "leading")
        #expect(abs(start.x - 92) <= 0.5)
        #expect(abs(try bounds(tabs, "bar-tabs").x - start.x - start.z - 6) <= 0.5)
        let end = try bounds(tabs, "trailing")
        #expect(abs(end.x + end.z - 650) <= 0.5)
        #expect(tabs.element(byKey: "bar-title") == nil)
    }
}
