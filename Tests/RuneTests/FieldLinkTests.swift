import RuneMotion
import Testing
@testable import Rune

@Suite
struct FieldLinkTests {
    private struct Model {
        var edit = TextEdit("docs", multiline: false)
        var log: [String] = []
        var clickRect: [Float]?
        var intercept = false
        var pillIntercept = false
        var url = "docs"
    }

    private func draw(_ rt: Runtime<Model>, native: Bool, time: Double) {
        if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
    }

    private func frameField(_ model: Model, native: Bool) -> Runtime<Model> {
        let rt = Runtime(state: model, viewport: Vec2(340, 140)) { state, _ in
            textInput(key: "field", \Model.edit).singleLine().font(TextStyle(size: 18).lh(26))
                .size(300, 45)
                .link(TextLink((state.edit.text.utf8.count - 4)..<state.edit.text.utf8.count, id: state.url))
                .onLink { state, id, tx in
                    state.log.append("link " + id)
                    state.clickRect = tx.linkRect()
                }
                .onLinkSecondary { state, id, _, tx in
                    state.log.append("menu " + id)
                    state.clickRect = tx.linkRect()
                }
                .onPillPress { state, _, _, _ in
                    state.log.append("pill")
                    return state.pillIntercept
                }
                .onInputPress { state, _, _ in
                    state.log.append("press")
                    return state.intercept
                }
        }
        draw(rt, native: native, time: 0)
        return rt
    }

    private func target(_ rt: Runtime<Model>) throws -> (point: Vec2, rect: [Float]) {
        let node = try #require(rt.flatNodes.first { $0.key == "field" })
        let rect = try #require(rt.firstLinkLineRect(atPath: node.path, linkIndex: 0))
        return (Vec2(rect[0] + rect[2] * 0.3, rect[1] + rect[3] * 0.5), rect)
    }

    @Test(arguments: [false, true])
    func fieldsKeepTheirCaretAndActivateExactlyTheHeldLink(_ native: Bool) throws {
        let rt = frameField(Model(), native: native)
        let (pt, rect) = try target(rt)
        rt.pointerMove(to: pt, at: 0.01)
        #expect(rt.currentCursor() == .pointer)
        rt.pointerDown(at: pt, at: 0.1)
        draw(rt, native: native, time: 0.11)
        rt.pointerUp(at: pt, at: 0.12)
        #expect(rt.state.log == ["press", "link docs"])
        #expect(rt.state.clickRect == rect)
        #expect(rt.focusedKey == "field")

        rt.pointerDown(at: pt, at: 0.17)
        rt.pointerUp(at: pt, at: 0.19)
        #expect(rt.state.edit.hasSelection)
        #expect(rt.state.log == ["press", "link docs", "press"])

        rt.pointerDown(at: pt, at: 1)
        rt.pointerMove(to: Vec2(210, pt.y), at: 1.02)
        rt.pointerMove(to: pt, at: 1.03)
        rt.pointerUp(at: pt, at: 1.04)
        #expect(rt.state.log.last == "press")
        rt.pointerDown(at: pt, at: 2)
        rt.state.url = "changed"
        rt.invalidate(at: 2.01)
        draw(rt, native: native, time: 2.02)
        rt.pointerUp(at: pt, at: 2.03)
        #expect(rt.state.log.last == "press")
        rt.pointerDown(at: pt, button: .secondary, at: 3)
        rt.pointerUp(at: pt, button: .secondary, at: 3.03)
        #expect(rt.state.log.last == "menu changed")
    }

    @Test(arguments: [false, true])
    func claimedInputAndShiftedPillLeaveLinkUnactivated(_ native: Bool) throws {
        var model = Model()
        model.edit = TextEdit("", multiline: false).rich()
        model.edit.insertPill(id: "person", label: "@Ada")
        model.edit.insert(" docs")
        model.intercept = true
        model.pillIntercept = true
        let rt = frameField(model, native: native)
        let pt = try target(rt).point
        let node = try #require(rt.flatNodes.first { $0.key == "field" })
        let chip = try #require((1..<80).lazy.map { Vec2(Float($0), pt.y) }.first {
            rt.inputPillAt(node.index, x: $0.x, y: $0.y) == "person"
        })
        rt.pointerDown(at: chip, at: 0.1)
        rt.pointerUp(at: chip, at: 0.11)
        #expect(rt.state.log == ["pill"])
        rt.pointerDown(at: chip, mods: Mods(shift: true), at: 1)
        rt.pointerUp(at: chip, mods: Mods(shift: true), at: 1.01)
        #expect(rt.state.log == ["pill", "press"])
        rt.state.pillIntercept = false
        rt.pointerDown(at: chip, at: 2)
        rt.pointerUp(at: chip, at: 2.01)
        #expect(rt.state.log == ["pill", "press", "pill", "press"])
        rt.pointerDown(at: pt, at: 3)
        draw(rt, native: native, time: 3.01)
        rt.pointerUp(at: pt, at: 3.02)
        #expect(rt.state.log == ["pill", "press", "pill", "press", "press"])
        #expect(rt.state.clickRect == nil)
    }

    @Test(arguments: [false, true])
    func richMarkLinksTrackSingleLineScrollAndBlockSecureContent(_ native: Bool) throws {
        let prefix = String(repeating: "0123456789", count: 5) + " "
        let link = RichMarkRange(prefix.utf8.count..<(prefix.utf8.count + 4), .link("https://example.com/docs"))
        var model = Model()
        model.edit = .fromRichParts(text: prefix + "docs", richMarks: [link], multiline: false)
        model.edit.setCursor(utf8Offset: model.edit.text.utf8.count)
        let rt = Runtime(state: model, viewport: Vec2(240, 80)) { _, _ in
            textInput(key: "field", \Model.edit).singleLine().size(180, 32).autofocus(true).font(TextStyle(size: 14).lh(20))
                .onLink { state, id, tx in state.log.append(id); state.clickRect = tx.linkRect() }
        }
        draw(rt, native: native, time: 0)
        draw(rt, native: native, time: 0.2)
        let node = try #require(rt.flatNodes.first { $0.key == "field" })
        let scroll = try #require(rt.inputMachines.inputScroll[node.path])
        #expect(scroll > 20)
        let (pt, rect) = try target(rt)
        #expect(pt.x > 0 && pt.x < 180)
        rt.pointerDown(at: pt, at: 0.3)
        rt.pointerUp(at: pt, at: 0.31)
        #expect(rt.state.log == ["https://example.com/docs"])
        #expect(rt.state.clickRect == rect)
        rt.state.edit.isSecure = true
        #expect(rt.firstLinkLineRect(atPath: node.path, linkIndex: 0) == nil)
        #expect(rt.fieldLink(node, at: pt) == nil)
    }

    @Test(arguments: [false, true])
    func touchTapResolvesTheFieldLinkAtRelease(_ native: Bool) throws {
        let rt = frameField(Model(), native: native)
        let point = try target(rt).point
        rt.touchDown(id: 1, at: point, time: 0.1)
        #expect(rt.state.log.isEmpty)
        rt.touchUp(id: 1, at: point, time: 0.2)
        #expect(rt.state.log == ["press", "link docs"])
    }
}
