import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Headless and styled field behavior, link activation, and measured containers")
struct FieldAndLinkTests {
    struct Model {
        var text = TextEdit("café")
        var other: TextEdit? = TextEdit("other")
        var keys: [String] = []
        var calls = 0
    }
    let kit = Kit.neutral(dark: true)

    private func find<S>(_ key: String, in node: El<S>) -> El<S>? {
        if node.keyId == key { return node }
        for child in node.children {
            if let found = find(key, in: child) { return found }
        }
        return nil
    }

    @Test func badgeMeasuresTheContentItBuilds() throws {
        let scaled = kit.withTextScale(1.5)
        let plain = Badge("NEW").standard().mono()
        let iconOnly = Badge("").icon(kit.glyph.search).standard()
        let withIcon = plain.variant(.warning).icon(kit.glyph.search)
        let withCustom = plain.leading(el().key("custom").size(30, 12) as El<Model>)
        #expect(iconOnly.size(scaled) == Vec2(33, 27))
        #expect(withIcon.measureWidth(scaled) == plain.measureWidth(scaled) + 25)
        #expect(withCustom.measureWidth(scaled) == plain.measureWidth(scaled) + 4)
        let warning: El<Model> = withIcon.build(scaled)
        #expect(warning.role == .status && warning.a11yLive == .polite)
        #expect(warning.children.count == 2)
        let title = try #require(find("label", in: warning))
        #expect(title.textStyle.family == scaled.ty.mono.family)
        #expect(title.textColor == scaled.c.warning.fg)
        #expect(title.isA11yHidden)
        let bare: El<Model> = iconOnly.build(scaled)
        #expect(bare.children.count == 1 && bare.children[0].keyId == "icon")
        #expect(find("custom", in: withCustom.build(scaled))?.isA11yHidden == true)
        for (variant, color) in [(BadgeVariant.success, kit.c.success.fg), (.danger, kit.c.danger.fg)] {
            let e: El<Model> = Badge("state").variant(variant).build(kit)
            #expect(find("label", in: e)?.textColor == color)
        }
    }

    @Test func keycapMeasurementUsesShapeMinimumAndRoundTripCase() {
        let scaled = kit.withTextScale(2)
        let m = scaled.keybindMetrics()
        #expect(Keybind([]).size(scaled) == .zero)
        let sequence = Keybind(["a", "Escape"])
        let a = max(m.height, TextMeasure.measure("A", style: m.label).x + m.paddingX * 2)
        let escape = max(m.height, TextMeasure.measure("Escape", style: m.label).x + m.paddingX * 2)
        #expect(sequence.size(scaled) == Vec2(a + 2 + escape, m.height))
        #expect(sequence.variant(.ghost).measureWidth(scaled) == sequence.measureWidth(scaled))
        #expect(Kit.keycapLabel("e\u{301}").utf8.elementsEqual("e\u{301}".utf8))
        #expect(Kit.keycapLabel("é") == "É")
        #expect(Kit.keycapLabel("ß") == "ß")
        let outline: El<Model> = sequence.variant(.outline).build(scaled)
        #expect(outline.children.count == 2)
        #expect(sequence.variant(.outline).size(scaled).y == 36)
    }

    @Test func disclosureTitleIsDecorativeAndUsesCustomSize() throws {
        let k = kit.withTextScale(1.25)
        let disclosure = Collapsible<Model>("Spoken", isOpen: true)
            .controlSize(.mini).leading(text("Leading"))
            .titleWith { font, color in text("Visible").key("visible").font(font).color(color) }
            .trailing(text("Separate"))
            .child(text("Value")).build(k)
        let trigger = try #require(find("trigger", in: disclosure))
        #expect(trigger.a11yLabel == "Spoken" && trigger.a11yExpanded == true)
        #expect(trigger._cold?.a11yControls == "content")
        #expect(find("content", in: disclosure)?.a11yLabelledBy == "trigger")
        #expect(find("visible", in: trigger)?.textStyle == k.ty.smallMedium)
        #expect(find("leading", in: trigger) != nil)
        #expect(find("trailing", in: trigger) == nil)
        let custom: Headless.Disclosure<Model> = .init("base", open: false)
        let parts = custom.triggerKey("t").contentKey("c").open(true).buildParts()
        #expect(parts.trigger._cold?.a11yControls == "c" && parts.content?.a11yLabelledBy == "t")
    }

    @Test func linkColorsDecorationsDestinationAndDisabledBehavior() throws {
        let handler = TxHandler { (model: inout Model) in model.calls += 1 }
        let link = Link<Model>("Read 📖").variant(.muted).leadingIcon(kit.glyph.search)
            .trailing(text("↗")).href("https://example.org").help("Read more")
            .truncate().onPress(handler)
        let live = link.build(kit)
        #expect(live.role == .link && live.a11yLabel == "Read 📖")
        #expect(live.a11yHref == "https://example.org" && live.a11yDescription == "Read more")
        #expect(live.handlers.onPress === handler)
        #expect(live.children.allSatisfy { $0.isA11yHidden })
        #expect(find("underline", in: live) != nil)
        #expect(find("label", in: live)?.textColor == kit.c.textMuted)
        let hover = link.state(.hover).underline(.always).build(kit)
        let title = try #require(find("label", in: hover))
        #expect(title.textColor == kit.c.textBase)
        #expect(find("underline", in: hover) == nil)
        #expect(title.sharedSpans.asSlice.first?.byteRange == 0..<"Read 📖".utf8.count)
        #expect(title.richSpans?.first?.underline == true)
        let disabled = link.disabled().build(kit)
        #expect(disabled.a11yDisabled && !disabled.focusable)
        #expect(disabled.a11yHref == nil && disabled.handlers.onPress == nil)
        #expect(find("underline", in: disabled) == nil)
    }

    @Test func fieldErrorUsesTheEditorAndAnAssertiveLiveRegion() throws {
        let inner = TextInput(key: "f", \Model.text).description("Enter name!").build(kit)
        let field = Field<Model>().label("Name").prefix("First").suffix("Example").control(inner)
        let invalid = field.error("Required").build(kit)
        #expect(invalid.a11yDescription == "First")
        #expect(find("f-input", in: invalid)?.a11yDescription == "Enter name! Required")
        #expect(find("error", in: invalid)?.a11yLive == .assertive)
        #expect(find("suffix", in: invalid) == nil)
        let valid = field.error("Invalid").errorOpt("   ").build(kit)
        #expect(valid.a11yDescription == "First. Example")
        #expect(find("error", in: valid) == nil)
        #expect(find("suffix", in: valid)?.isA11yHidden == true)
        let empty = Field<Model>().prefix("First").error("Required").build(kit)
        #expect(empty.a11yDescription == "First. Required")
    }

    @Test func disabledEditsSkipHandlersButApplyEveryVisual() throws {
        var edits = Headless.EditActs<Model>()
        #expect(edits.isEmpty)
        edits.handler { $0.label("behavior") }
        edits.visual { $0.label("visual") }
        edits.withoutFieldMenu()
        edits.editLens(.newOpt(\Model.other))
        edits.change { model, _ in model.calls += 1 }
        let builder = Headless.TextField.input(\Model.text, style: kit.ty.ui)
            .placeholder("Fallback", color: kit.c.textMuted)
            .description("Name?").error("Try again").withEdits(edits)
        let disabled = builder.disabled().build()
        #expect(disabled.isSingleLineInput && disabled.a11yDisabled && !disabled.hasEditAccess)
        #expect(disabled.a11yLabel == "visual" && disabled.a11yDescription == "Name? Try again")
        #expect(disabled.handlers.onTextChange == nil && !disabled.fieldMenuDisabled)
        let live = builder.build()
        #expect(live.a11yLabel == "behavior" && live.fieldMenuDisabled)
        var app = Model()
        var tx = Tx()
        #expect(live.handlers.activeEditLens(in: app)?.get(app).text == "other")
        live.handlers.onTextChange?(&app, "other", &tx)
        #expect(app.calls == 1)
        app.other = nil
        #expect(live.handlers.activeEditLens(in: app) == nil)
        #expect(Headless.joinDescription("Hint", "Required") == "Hint. Required")
        #expect(Headless.joinDescription("", nil) == nil)
    }

    @Test func areaPreviewTargetsTheOuterControlAndEditorOptionsStayInside() throws {
        let area = TextArea(key: "notes", \Model.text).autoGrow(1, 3).stickBottom().returnInsertsNewline()
            .selectAllOnFocus().inputBudget(.utf16User(8)).caretStyle(CaretStyle(width: 3))
            .lineLayouts([LineLayout(firstLineX: 9, wrapX: 4)])
            .withoutFieldMenu().onInputPress { _, _, _ in true }
            .onKey { model, _, _ in model.keys.append("input"); return true }
            .onKeyPreview { model, _, _ in model.keys.append("preview"); return true }
        let root = area.build(kit)
        let input = try #require(find("notes-input", in: root))
        #expect(root.handlers.onKeyPreview != nil && input.handlers.onKeyPreview == nil)
        #expect(input.handlers.onInputKey != nil && input.handlers.onInputPress != nil)
        #expect(input.selectsAllOnFocus && input.fieldMenuDisabled)
        #expect(input.caretStyleValue.width == 3)
        #expect(input.handlers.fieldReturnInsertsNewline == true)
        #expect(input.handlers.fieldInputBudget == .utf16User(8))
        #expect(input.textStyle.lineLayouts.first?.firstLineX == 9)
        #expect(find("notes-scroll", in: root)?.layout.stickBottom == true)
        let disabled = area.disabled().build(kit)
        let disabledInput = try #require(find("notes-input", in: disabled))
        #expect(disabled.handlers.onKeyPreview == nil && disabledInput.handlers.onInputPress == nil)
        #expect(disabledInput.caretStyleValue.width == 3)
    }

    @Test func clearButtonCustomHelpAndSecureCopyGate() {
        let field = TextInput(key: "token", \Model.text).leading(text("Prefix").key("custom")).clearButton().clearButtonLabel("Reset token")
        let clear = field.build(kit)
        #expect(find("custom", in: clear) != nil)
        #expect(find("token-action", in: clear)?.a11yLabel == "Reset token")
        var model = Model()
        model.text.isSecure = true
        let copy = field.clearButton(false).copyButton().onAction { $0.calls += 1 }
        #expect(find("token-action", in: copy.build(kit, state: model)) == nil)
        var tx = Tx()
        find("token-action", in: copy.build(kit))?.handlers.onClick?(&model, &tx)
        #expect(model.calls == 0)
    }
}
