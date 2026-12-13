import Rune
import RuneKit
import Testing

@MainActor
struct ControlCustomizationTests {
    private let kit = Kit.neutral(dark: true)

    private func render(_ root: El<Int>, width: Float = 600) -> [ElementInfo] {
        let rt = Runtime(state: 0, viewport: Vec2(width, 200)) { _, _ in root }
        _ = rt.frame(at: 0)
        return rt.elements()
    }

    @Test func aFixedSkinKeepsMetricsAndSelectsItsOwnPressedFill() throws {
        let custom = ButtonSkin.forVariant(kit, .neutral)
            .fill(.white).icon(.black).ink(.black).pressed(.black)
            .hover(.transparent).sheen(nil).shadows([]).ring((1, .black)).disabledOpacity(0.7)
        let original = Button<Int>(key: "save", "Save").variant(.ghostMuted)
        let plain = render(row().child(original.build(kit)))
        let rest = render(row().child(original.skin(custom).build(kit)))
        let a = try #require(plain.first { $0.key == "save" })
        let b = try #require(rest.first { $0.key == "save" })
        #expect(a.target == b.target)
        #expect(b.label == "Save" && b.fill == .white)
        #expect(rest.first { $0.key == "label" }?.textColor == .black)
        let active = original.pressed(true).skinWith { $0.fill(.transparent) }.skin(custom)
        let icon = IconButton<Int>(key: "copy", svg: kit.glyph.copy)
            .label("Copy").variant(.ghostMuted).pressed(true).skin(custom)
        let group = render(row().child(active.build(kit)).child(icon.build(kit)))
        #expect(group.first { $0.key == "save" }?.fill == .black)
        #expect(group.first { $0.key == "copy" }?.fill == .black)
        #expect(group.first { $0.key == "copy" }?.label == "Copy")
    }

    @Test func finalTransformReceivesResolvedVariantAndColorsTheSlots() throws {
        var resolved: ButtonSkin?
        let button = Button<Int>(key: "save", "Save")
            .skin(ButtonSkin.forVariant(kit, .neutral).fill(.white))
            .skinWith { resolved = $0; return $0.icon(.white).ink(.black) }
            .variant(.ghost)
            .leadingWith { tint in el().key("slot").size(10, 10).bg(tint) }
            .labelWith { font, tint in text("Save").key("caption").font(font).color(tint) }
        let controls = render(row().child(button.build(kit)))
        #expect(resolved == ButtonSkin.forVariant(kit, .ghost))
        #expect(controls.first { $0.key == "slot" }?.fill == .white)
        #expect(controls.first { $0.key == "caption" }?.textColor == .black)
        #expect(controls.first { $0.key == "save" }?.label == "Save")
        let icon = IconButton<Int>.fromElWith(key: "pick") { tint in
            el().key("icon-slot").size(10, 10).bg(tint)
        }.variant(.ghostMuted).skinWith { $0.fill(.black).hover(.transparent).icon(.white) }.state(.hover)
        let icons = render(row().child(icon.build(kit)))
        #expect(icons.first { $0.key == "pick" }?.fill == .black)
        #expect(icons.first { $0.key == "icon-slot" }?.fill == .white)
    }

    @Test(arguments: [true, false])
    func mutedIconUsesTheTransformedHoverForForcedAndLiveFeedback(transparent: Bool) throws {
        var palette = kit
        let overlay: Color = transparent ? .transparent : .black
        if !transparent { palette.c.hover = .transparent }
        let button = IconButton<Int>(key: "copy", svg: palette.glyph.copy)
            .label("Copy").variant(.ghostMuted).skinWith { $0.hover(overlay) }
        let expected = transparent ? palette.c.iconMuted : palette.c.iconBase
        #expect(palette.c.iconMuted != palette.c.iconBase)
        let forced = render(row().child(button.state(.hover).build(palette)))
        #expect(forced.first { $0.key == "icon" }?.textColor == expected)
        let rt = Runtime(state: 0, viewport: Vec2(240, 96)) { _, _ in
            row().p(8).child(button.build(palette))
        }
        _ = rt.frame(at: 0)
        rt.settleAll()
        let point = try #require(rt.find("copy"))
        rt.pointerMove(to: point, at: 0.016)
        _ = rt.frame(at: 0.016)
        rt.settleAll()
        _ = rt.frame(at: 0.032)
        #expect(rt.elements().first { $0.key == "icon" }?.textColor == expected)
    }

    @Test func hiddenCheckboxLabelDoesNotReserveAnEmptyColumn() throws {
        let checkbox = Checkbox<Int>(checked: true).label("Keep a copy").hideLabel()
        let controls = render(row().child(checkbox.build(kit)))
        let box = try #require(controls.first { $0.key == "checkbox" })
        let mark = try #require(controls.first { $0.key == "checkbox-control" })
        #expect(box.label == "Keep a copy")
        #expect(box.target[2] == mark.target[2])
        #expect(!controls.contains { $0.key == "checkbox-content" || $0.key == "checkbox-label" })
        let withDescription = render(row().child(checkbox.description("On this device").build(kit)))
        let detail = try #require(withDescription.first { $0.key == "checkbox-description" })
        #expect(abs(detail.target[0] - mark.target[0] - mark.target[2] - 12) < 0.1)
        #expect(!withDescription.contains { $0.key == "checkbox-label" })
    }

    @Test func customCenterBalancesUnevenWingsAndPreservesTheAccessibleName() throws {
        let toolbar = Toolbar<Int>(title: "Replaced")
            .leading(el().key("back").size(22, 20))
            .trailing(el().key("actions").size(118, 20))
            .center(text("Editor").key("center").ellipsis().minW(0))
            .label("Document actions")
        let rows = render(col().wFull().child(toolbar.build(kit)))
        #expect(rows.first { $0.key == "toolbar" }?.label == "Document actions")
        #expect(!rows.contains { $0.text == "Replaced" })
        let center = try #require(rows.first { $0.key == "center" }).target
        #expect(abs(center[0] + center[2] * 0.5 - 300) < 0.5)
        let reset = render(col().wFull().child(toolbar.label("  ").title("Notebook").build(kit)))
        #expect(reset.first { $0.key == "toolbar" }?.label == "Notebook")
        #expect(!reset.contains { $0.key == "center" })
        let narrow = render(col().wFull().child(toolbar.center(el().key("wide").size(600, 20)).build(kit)), width: 240)
        let middle = try #require(narrow.first { $0.key == "toolbar-center" })
        let left = try #require(narrow.first { $0.key == "back" }).target
        let right = try #require(narrow.first { $0.key == "actions" }).target
        #expect(middle.clips)
        #expect(middle.target[0] >= left[0] + left[2] - 0.5)
        #expect(middle.target[0] + middle.target[2] <= right[0] + 0.5)
    }
}
