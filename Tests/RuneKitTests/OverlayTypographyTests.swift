import Testing
@testable import RuneKit
@testable import Rune

@Suite("Overlay typography and shared tooltip semantics")
struct OverlayTypographyTests {
    @Test("Shared values and literals retain their original storage through document styling")
    func sharedText() {
        let kit = Kit.neutral(dark: true)
        let storage = SharedText("One sentence reused across all tooltip and popover labels.")
        let body: El<Int> = kit.bodyText(storage)
        let strong: El<Int> = kit.overlayText(TextStr.fromShared(storage))
        let literal: El<Int> = kit.bodyText(TextStr.fromStatic("Static content"))
        #expect(body.textContent?.asShared === storage)
        #expect(strong.textContent?.asShared === storage)
        #expect(literal.textContent?.isStatic == true)
    }

    @Test("Document lines and keycap ink follow text scale without scaling shell padding")
    func textScale() throws {
        let kit = Kit.neutral(dark: true).withTextScale(1.5)
        let body: El<Int> = kit.bodyText("Page")
        let overlay: El<Int> = kit.overlayText("Overlay")
        for label in [body, overlay] {
            #expect(label.textStyle.lineHeight == 36)
            #expect(label.textStyle.size == kit.ty.ui.size)
            #expect(label.textStyle.letterSpacing == 0)
        }
        let compact = TooltipStyle.fromKit(kit).helpLook()
        let line = try #require(compact.line)
        #expect(line.size == 19.5)
        #expect(line.lineHeight == 36)
        #expect(compact.key.height == 21)
        #expect(compact.key.font.lineHeight == 16.5)
        #expect(compact.key.font.size == 16.5)
        #expect(abs(compact.key.font.letterSpacing - 0.075) < 0.0001)
        #expect(compact.paddingX == 6)
        #expect(compact.paddingY == 5)
        #expect(compact.rowGap == 6)
        let standard = TooltipStyle.fromKit(kit, .standard).helpLook()
        #expect(standard.line == nil)
        #expect(standard.key.height == compact.key.height)
        let large = TooltipStyle.fromKit(kit, .large).helpLook()
        #expect(large.line == line)
        #expect(large.paddingX == 12)
    }

    @Test("Open labels describe the trigger once and omit decorative children")
    func semantics() throws {
        let kit = Kit.neutral(dark: false)
        let tip = Tooltip<Int>("demo").trigger(text("Run").key("button"))
            .label("Save").child(text("⌘S").noWrap()).text(kit, "é 💾")
            .placement(.topEnd)
        var layer: [El<Int>] = []
        let closed = tip.build(kit: kit, layer: &layer)
        #expect(closed.keyId == triggerKey("demo"))
        #expect(closed.children.first?.a11yDescription == nil)
        #expect(layer.isEmpty)
        let open = tip.open(true).build(kit: kit, layer: &layer)
        #expect(open.keyId == closed.keyId)
        #expect(open.children.first?.a11yDescription == "Save é 💾")
        #expect(layer.count == 1)
        let body = try #require(layer.first)
        #expect(body.keyId == tooltipKey("demo"))
        #expect(body.role == .tooltip)
        #expect(body.a11yLabel == "Save é 💾")
        #expect(body.children.count == 3)
        var blank: [El<Int>] = []
        let control = Tooltip<Int>("blank").label("\t ").open(true)
            .trigger(text("Action")).build(kit: kit, layer: &blank)
        #expect(control.children.first?.a11yDescription == nil)
        #expect(blank.first?.a11yLabel == nil)
    }
}
