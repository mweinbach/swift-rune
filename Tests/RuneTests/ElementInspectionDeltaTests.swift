import Testing
@testable import Rune

@MainActor
@Suite("Inspection privacy and display offsets")
struct ElementInspectionDeltaTests {
    @Test(arguments: [false, true])
    func portalRootsAndSyntheticRangesInheritProtection(native: Bool) throws {
        let rt = Runtime(state: true, viewport: Vec2(440, 240), pixelScale: 1) { confidential, _ in
            let panel: El<Bool> = col().key("panel").size(270, 120)
                .label("Private panel").help("Protected hint").description("Internal description")
                .child(text("Sensitive name").key("name").label("Name").size(190, 24))
            return col().sizeFull()
                .child(el().key("owner").size(120, 28).secure(confidential).portal("overlay", panel))
                .child(el().key("overlay-host").size(330, 190).overlayTarget("overlay"))
        }
        func paint(_ now: Double) {
            if native { _ = rt.renderFrame(at: now) } else { _ = rt.frame(at: now) }
        }
        paint(0)
        let panel = try #require(rt.element(byKey: "panel"))
        let label = try #require(rt.element(byKey: "name"))
        #expect(rt.elementIsSecure(panel.path))
        #expect(rt.elementIsSecure(label.path + "#link-0"))
        #expect(rt.elementIsSecure(label.path + "#mark-1"))
        #expect(!rt.elementIsSecure("/other#mark-1"))
        #expect(panel.secure && panel.label == nil && panel.accessibleName == nil)
        #expect(panel.help == nil && panel.a11yDescription == nil)
        #expect(label.secure && label.text == nil && label.accessibleName == nil)
        #expect(rt.findAllByRole("text", name: "Name").isEmpty)
        rt.update(at: 0.1) { state, _ in state = false }
        paint(0.1)
        let open = try #require(rt.element(byKey: "name"))
        #expect(!open.secure && !rt.elementIsSecure(open.path))
        #expect(open.text == "Sensitive name" && open.accessibleName == "Name")
    }

    private struct Form {
        var field = TextEdit("abcdefghijabcdefghijklmnopqrstuvwxyz")
        var other = TextEdit("plain")
    }

    @Test(arguments: [false, true])
    func focusedPreeditUsesDisplayBytesAndSingleLineScroll(native: Bool) throws {
        let rt = Runtime(state: Form(), viewport: Vec2(280, 90), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(textInput(key: "field", \Form.field).singleLine().size(58, 30))
                .child(textInput(key: "other", \Form.other).size(150, 30))
        }
        func paint(_ now: Double) {
            if native { _ = rt.renderFrame(at: now) } else { _ = rt.frame(at: now) }
        }
        rt.dispatchFocus(true, at: 0)
        paint(0)
        rt.update(at: 0.01) { _, tx in tx.focus("field") }
        paint(0.01)
        rt.update(at: 0.02) { state, _ in
            state.field.setSelection(anchor: 32, focus: 32)
            state.field.setPreedit("語", cursor: 3..<3)
        }
        paint(0.02)
        let field = try #require(rt.element(byKey: "field"))
        #expect(field.preeditRange == [32, 35])
        #expect(field.singleLineScroll > 0)
        #expect(field.singleLineScroll == rt.inputScroll[field.path])
        rt.update(at: 0.03) { _, tx in tx.focus("other") }
        paint(0.03)
        let blurred = try #require(rt.element(byKey: "field"))
        #expect(blurred.preeditRange == nil && blurred.singleLineScroll == 0)
        #expect(rt.element(byKey: "other")?.singleLineScroll == 0)
    }

    @Test func startupDamageUsesTheActualRasterScale() {
        let rt = Runtime(state: 0, viewport: Vec2(400, 300), pixelScale: 3) { _, _ in el().sizeFull() }
        rt.recordPresentedDamageU32([SIMD4(10, 4, 34, 20)], atScale: 2)
        #expect(rt.frameDamage().presented == .rects([[5, 2, 12, 8]]))
        rt.recordPresentedDamageBounds([[10, 4, 34, 20]], atScale: 2)
        #expect(rt.frameDamage().presented == .rects([[5, 2, 12, 8]]))
    }
}
