import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Menu item presentation and controlled submenus")
struct MenuErgonomicsTests {
    private struct Model {
        var open = true
        var showing = false
        var events: [Bool] = []
        var preview: [String] = []
    }

    private final class Fixture {
        let runtime: Runtime<Model>
        private var time = 0.0

        init(_ menu: @escaping (Model, Cx<Model>, inout Kit, inout [El<Model>]) -> El<Model>) {
            runtime = Runtime(state: Model(), viewport: Vec2(800, 480)) { model, cx in
                var kit = Kit.neutral(dark: true)
                var layer: [El<Model>] = []
                let content = menu(model, cx, &kit, &layer)
                return root(col().sizeFull().p(16).child(content), layer)
            }
            _ = runtime.frame(at: time)
            runtime.settleAll()
            _ = runtime.frame(at: time)
        }

        func element(_ key: String) throws -> ElementInfo {
            try #require(runtime.elements().first { !$0.exiting && $0.key == key })
        }

        func child(_ parent: String, _ key: String) throws -> ElementInfo? {
            let prefix = try element(parent).path + "/"
            return runtime.elements().first { !$0.exiting && $0.key == key && $0.path.hasPrefix(prefix) }
        }

        func glyph(_ parent: String) throws -> ElementInfo {
            let prefix = try #require(try child(parent, "indicator")).path + "/"
            return try #require(runtime.elements().first { !$0.exiting && $0.path.hasPrefix(prefix) })
        }

        func center(_ key: String) throws -> Vec2 {
            let r = try element(key).target
            return Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
        }

        func step(_ count: Int = 1) {
            for _ in 0..<count {
                time += 1.0 / 60.0
                _ = runtime.frame(at: time)
            }
        }

        func move(_ point: Vec2) {
            runtime.pointerMove(to: point, at: time)
            step()
        }

        func click(_ point: Vec2) {
            runtime.pointerMove(to: point, at: time)
            runtime.pointerDown(at: point, at: time)
            runtime.pointerUp(at: point, at: time + 0.005)
            step(3)
        }

        func press(_ key: Key) {
            _ = runtime.keyDown(KeyEvent(key: key), at: time)
            step(3)
        }
    }

    @Test func controlledSubmenuCanOverrideFocusAndSeeScrimClose() throws {
        let fixture = Fixture { state, cx, kit, layer in
            let submenu: [MenuBarEntry<Model>] = [
                .item(MenuItem("First").key("first")), .item(MenuItem("Second").key("second")),
            ]
            return Menu<Model>("file")
                .trigger(Button("File").build(kit))
                .item(MenuItem("Plain").key("plain"))
                .item(MenuItem("Export").key("export").submenu(submenu, open: state.showing)
                    .onSubmenuTx { model, open, tx in
                        model.showing = open
                        model.events.append(open)
                        if open {
                            tx.focusWhenShown("second", ring: true)
                        } else {
                            tx.focus("plain", ring: true)
                        }
                    })
                .open(state.open)
                .onClose { $0.open = false }
                .build(kit: kit, layer: &layer, cx: cx)
        }
        let point = try fixture.center("export")
        fixture.move(point)
        #expect(try fixture.element("export").focused)
        fixture.press(.arrowRight)
        #expect(fixture.runtime.state.events == [true])
        #expect(try fixture.element("second").focused)
        fixture.press(.arrowLeft)
        #expect(!fixture.runtime.state.showing)
        #expect(fixture.runtime.state.events == [true, false])
        #expect(try fixture.element("plain").focused)
        fixture.click(point)
        #expect(fixture.runtime.state.showing)
        fixture.click(Vec2(4, 4))
        #expect(!fixture.runtime.state.open)
        #expect(!fixture.runtime.state.showing)
        #expect(fixture.runtime.state.events == [true, false, true, false])
    }

    @Test func submenuGutterAcceptsBothSignsAndIgnoresNonfiniteValues() throws {
        for gap: Float in [0, 8, -4, .nan, .infinity, -.infinity] {
            let fixture = Fixture { _, cx, kit, layer in
                let trigger = Menu<Model>("file").trigger(text("File"))
                    .item(MenuItem("Export").key("export")
                        .submenu([.item(MenuItem("PDF").key("pdf"))], open: true)
                        .submenuGutter(gap))
                    .open(true).build(kit: kit, layer: &layer, cx: cx)
                return row().pl(120).child(trigger)
            }
            let item = try fixture.element("export").target
            let child = try fixture.element("export-sub-menu").target
            let measured = child[0] - (item[0] + item[2])
            #expect(abs(measured - (gap.isFinite ? gap : 0)) < 0.5)
        }
    }

    @Test func leadingChecksAlignContentAndKeepCheckSemantics() throws {
        let ink = Color(r: 0.12, g: 0.72, b: 0.45, a: 1)
        let fixture = Fixture { _, cx, kit, layer in
            var metrics = MenuMetrics.kit(kit)
            metrics.checkPlacement = .leading
            metrics.checkColor = ink
            kit.metrics.menu = metrics
            let trigger = Menu<Model>("view").trigger(text("View"))
                .item(MenuItem("Checked").key("checked").checked(true).shortcut("Ctrl+1"))
                .item(MenuItem("Unchecked").key("unchecked").checked(false).shortcut("Ctrl+2"))
                .item(MenuItem("Plain").key("plain").shortcut("Ctrl+3"))
                .item(MenuItem("More").key("more").shortcut("Ctrl+4").submenu([
                    .item(MenuItem("Child").key("sub-child").checked(true)),
                ], open: true))
                .open(true).build(kit: kit, layer: &layer, cx: cx)
            let other = Menu<Model>("edit").trigger(text("Edit"))
                .item(MenuItem("Copy").key("copy").shortcut("Ctrl+C"))
                .open(true).build(kit: kit, layer: &layer, cx: cx)
            return row().gap(420).child(trigger).child(other)
        }
        let indicator = try #require(try fixture.child("checked", "indicator")).rect
        let content = try #require(try fixture.child("checked", "content")).rect
        #expect(indicator[0] + indicator[2] <= content[0] + 0.01)
        for key in ["unchecked", "plain", "more"] {
            let slot = try #require(try fixture.child(key, key == "unchecked" ? "indicator" : "indicator-slot")).rect
            let other = try #require(try fixture.child(key, "content")).rect
            #expect(abs(slot[0] - indicator[0]) < 0.01)
            #expect(abs(other[0] - content[0]) < 0.01)
        }
        let shortcut = try #require(try fixture.child("more", "shortcut")).rect
        for key in ["checked", "unchecked", "plain"] {
            let other = try #require(try fixture.child(key, "shortcut")).rect
            #expect(abs(other[0] + other[2] - (shortcut[0] + shortcut[2])) < 0.01)
        }
        #expect(try fixture.glyph("checked").opacity == 1)
        #expect(try fixture.glyph("unchecked").opacity == 0)
        #expect(try fixture.glyph("checked").textColor == ink)
        #expect(try fixture.element("checked").role == .menuItemCheckbox)
        #expect(try fixture.element("unchecked").role == .menuItemCheckbox)
        #expect(try fixture.element("plain").role == .menuItem)
        #expect(try fixture.element("checked").checked == .trueState)
        #expect(try fixture.element("unchecked").checked == .falseState)
        #expect(try fixture.child("copy", "indicator-slot") == nil)
        let child = try #require(try fixture.child("sub-child", "indicator")).rect
        let childContent = try #require(try fixture.child("sub-child", "content")).rect
        #expect(child[0] + child[2] <= childContent[0] + 0.01)
        #expect(try fixture.glyph("sub-child").textColor == ink)
    }

    @Test func checkPlacementAndColorCanBeOverriddenPerMenu() throws {
        let ink = Color(r: 0.9, g: 0.3, b: 0.2, a: 1)
        let fixture = Fixture { _, cx, kit, layer in
            Menu<Model>("custom").trigger(text("Custom"))
                .checkPlacement(.leading).checkColor(ink)
                .item(MenuItem("Active").key("active").checked(true))
                .item(MenuItem("Other").key("other"))
                .open(true).build(kit: kit, layer: &layer, cx: cx)
        }
        let indicator = try #require(try fixture.child("active", "indicator")).rect
        let content = try #require(try fixture.child("active", "content")).rect
        #expect(indicator[0] + indicator[2] <= content[0] + 0.01)
        #expect(try fixture.child("other", "trailing-slot") == nil)
        #expect(try fixture.child("other", "indicator-slot") != nil)
        #expect(try fixture.glyph("active").textColor == ink)
    }

    @Test func wrappedLabelsAndDescriptionsRespectMaximumWidth() throws {
        let long = "Synchronize workspace configuration and automatically reload local extensions"
        let fixture = Fixture { _, cx, kit, layer in
            Menu<Model>("narrow").trigger(text("Narrow")).maxWidth(180)
                .item(MenuItem(long).key("clipped"))
                .item(MenuItem(long).key("wrapped").wrap())
                .item(MenuItem("Short").key("short").wrap())
                .item(MenuItem("Details").key("detail").description(long).wrap())
                .open(true).build(kit: kit, layer: &layer, cx: cx)
        }
        #expect(try fixture.element("narrow-menu").rect[2] <= 180.5)
        let clipped = try #require(try fixture.child("clipped", "label"))
        #expect(try fixture.element("clipped").rect[3] == 28)
        #expect(clipped.truncate && !clipped.wrap && clipped.textCut)
        let wrapped = try #require(try fixture.child("wrapped", "label"))
        #expect(wrapped.wrap && !wrapped.truncate && !wrapped.textCut)
        #expect(try fixture.element("wrapped").rect[3] > 28)
        #expect(try fixture.element("short").rect[3] == 28)
        let description = try #require(try fixture.child("detail", "description"))
        #expect(description.wrap && !description.truncate && !description.textCut)
        #expect(try fixture.element("detail").rect[3] > description.rect[3] && description.rect[3] > 28)
    }

    @Test func hoverPreviewIsImmediateButSubmenuStillUsesDwellTime() throws {
        let fixture = Fixture { model, cx, kit, layer in
            func preview(_ key: String, _ item: MenuItem<Model>) -> MenuItem<Model> {
                item.key(key).onHover { state, inside, _ in
                    state.preview.append(inside ? key : "-\(key)")
                }
            }
            return Menu<Model>("themes").trigger(Button("Themes").build(kit))
                .item(preview("light", MenuItem("Light")))
                .item(preview("export", MenuItem("Export")
                    .submenu([.item(MenuItem("PDF"))], open: model.showing)
                    .onSubmenu { $0.showing = $1 }))
                .item(preview("locked", MenuItem("Locked").disabled()))
                .open(true).build(kit: kit, layer: &layer, cx: cx)
        }
        fixture.move(try fixture.center("light"))
        #expect(fixture.runtime.state.preview == ["light"])
        fixture.move(try fixture.center("export"))
        #expect(fixture.runtime.state.preview == ["light", "-light", "export"])
        #expect(!fixture.runtime.state.showing)
        fixture.step(20)
        #expect(fixture.runtime.state.showing)
        fixture.move(try fixture.center("locked"))
        #expect(fixture.runtime.state.preview == ["light", "-light", "export", "-export"])
    }

    @Test func plainMenuHoverCallbacksComposeInOrder() throws {
        let fixture = Fixture { _, cx, kit, layer in
            Menu<Model>("preview").trigger(text("Pick"))
                .item(MenuItem("Alpha").key("alpha")
                    .onHover { model, inside, _ in model.preview.append(inside ? "a" : "-a") }
                    .onHover { model, inside, _ in model.preview.append(inside ? "b" : "-b") })
                .item(MenuItem("Beta").key("beta")
                    .onHover { model, inside, _ in model.preview.append(inside ? "beta" : "-beta") })
                .open(true).build(kit: kit, layer: &layer, cx: cx)
        }
        fixture.move(try fixture.center("alpha"))
        #expect(fixture.runtime.state.preview == ["a", "b"])
        fixture.move(try fixture.center("beta"))
        #expect(fixture.runtime.state.preview == ["a", "b", "-a", "-b", "beta"])
        fixture.move(Vec2(700, 400))
        #expect(fixture.runtime.state.preview == ["a", "b", "-a", "-b", "beta", "-beta"])
    }

    @Test func persistentSelectionAndHoverComposeWithoutChangingCheckState() throws {
        let selected = Color(r: 0.22, g: 0.44, b: 0.88, a: 0.25)
        let instance = Color(r: 0.3, g: 0.4, b: 0.2, a: 0.5)
        let fixture = Fixture { _, cx, kit, layer in
            let first = Menu<Model>("presets").trigger(text("Presets"))
                .item(MenuItem("Plain").key("plain"))
                .item(MenuItem("Active").key("selected").selected())
                .item(MenuItem("Hovered").key("hovered").state(.hover))
                .item(MenuItem("Both").key("both").selected().state(.hover))
                .open(true).build(kit: kit, layer: &layer, cx: cx)
            var metrics = MenuMetrics.kit(kit)
            metrics.selectedFill = selected
            kit.metrics.menu = metrics
            let second = Menu<Model>("themed").trigger(text("Theme"))
                .item(MenuItem("Themed").key("themed").selected())
                .open(true).build(kit: kit, layer: &layer, cx: cx)
            let third = Menu<Model>("overrides").trigger(text("Override")).selectedFill(instance)
                .item(MenuItem("Custom").key("custom").selected())
                .open(true).build(kit: kit, layer: &layer, cx: cx)
            return row().gap(210).child(first).child(second).child(third)
        }
        let colors = Kit.neutral(dark: true).c
        let both = kitOver(colors.hover, colors.pressed)
        #expect(try fixture.element("plain").effectiveFill == nil)
        #expect(try fixture.element("selected").effectiveFill == colors.pressed)
        #expect(try fixture.element("hovered").effectiveFill == colors.hover)
        #expect(try fixture.element("both").effectiveFill == both)
        #expect(try fixture.element("selected").role == .menuItem)
        #expect(try fixture.child("selected", "indicator") == nil)
        #expect(try fixture.element("themed").effectiveFill == selected)
        #expect(try fixture.element("custom").effectiveFill == instance)
        fixture.move(try fixture.center("selected"))
        #expect(try fixture.element("selected").effectiveFill == both)
        fixture.move(Vec2(760, 440))
        #expect(try fixture.element("selected").effectiveFill == colors.pressed)
    }

    @Test func menuAndPopupMetricsPreserveOptionalColorsWhenSanitizingDimensions() {
        var kit = Kit.neutral(dark: true)
        var menu = MenuMetrics.kit(kit)
        #expect(MenuCheckPlacement() == .trailing)
        #expect(menu.checkPlacement == .trailing)
        #expect(menu.checkColor == nil)
        #expect(menu.selectedFill == nil)
        #expect(kit.popupRowMetrics().selectedFill == nil)
        menu.checkPlacement = .leading
        menu.checkColor = kit.c.textBase
        menu.selectedFill = kit.c.hover
        for bad: Float in [-1, .infinity, -.infinity, .nan] {
            menu.padding = bad
            menu.standardInnerBorder = bad
            menu.borderWidth = bad
            kit.metrics.menu = menu
            kit.metrics.popupRow = PopupRowMetrics(height: bad, radius: bad, selectedFill: kit.c.pressed)
            let scaled = kit.withTextScale(1.25)
            let resolved = scaled.menuMetrics()
            #expect(resolved.padding == 0)
            #expect(resolved.standardInnerBorder == 0)
            #expect(resolved.borderWidth == 0)
            #expect(resolved.checkPlacement == .leading)
            #expect(resolved.checkColor == kit.c.textBase)
            #expect(resolved.selectedFill == kit.c.hover)
            #expect(scaled.popupRowMetrics() == PopupRowMetrics(height: 0, radius: 0, selectedFill: kit.c.pressed))
        }
    }
}
