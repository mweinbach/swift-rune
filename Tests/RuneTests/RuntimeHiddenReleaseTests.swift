import Testing
@testable import Rune

@Suite("Reusable hidden windows")
struct RuntimeHiddenReleaseTests {
    private struct State {
        var editor = TextEdit("keep this")
        var count = 0
    }

    private func window() -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(260, 168)) { state, _ in
            col().sizeFull()
                .child(textInput(key: "edit", \State.editor).size(236, 32))
                .child(col().key("rows").size(240, 118).scrollY()
                    .child(text("Row \(state.count)").key("label").size(240, 48).font(TextStyle(size: 18)))
                    .child(El<State>().key("body").size(200, 680)))
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            tx.focus("edit")
            tx.scrollToInstant("rows", x: 0, y: 27)
            tx.wakeAfter(9)
        }
        _ = rt.frame(at: 0.1)
        return rt
    }

    @Test func droppingMasksKeepsMeasurementsAndReemitsGlyphs() throws {
        let rt = window()
        let atlas = rt.textSystem.glyphAtlas
        let revision = atlas.resets
        let layouts = rt.textSystem.cachedLayoutCount
        let position = try #require(rt.element(byKey: "rows")?.scrolled)
        let first = try RuneRef.render(rt.frame(at: 0.2))
        rt.dropHiddenMasks()
        #expect(layouts > 0 && rt.textSystem.cachedLayoutCount == layouts)
        #expect(rt.textSystem.glyphCache.isEmpty)
        #expect(atlas.resets > revision && atlas.allocatedBackingBytes == 0)
        #expect(rt.focusedKey == "edit")
        #expect(rt.element(byKey: "rows")?.scrolled == position)
        let after = try RuneRef.render(rt.frame(at: 0.2))
        #expect(after == first)
    }

    @Test func releasePreservesLogicalStateAndRebuildsCleanlyOnShow() throws {
        let rt = window()
        let old = try #require(rt.element(byKey: "rows"))
        let expected = try #require(rt.state.editor.text.isEmpty ? nil : rt.state.editor)
        #expect(old.scrolled.count == 2 && old.scrolled[1] == 27)
        #expect(rt.focusedKey == "edit")
        let id = try #require(rt.nodeByPath[old.path].map { rt.flatNodes[$0].nodeId })
        let due = try #require(rt.pollWakeDeadline())
        _ = rt.imagePacker.insert(RGBA8Atlas(width: 8, height: 8, texels: [UInt8](repeating: 98, count: 256)))
        #expect(rt.imagePacker.pageCount > 0)
        let frame = try RuneRef.render(rt.frame(at: 0.2))

        rt.setLiveVisible(false)
        rt.releaseHidden()
        #expect(rt.hasPendingCommit)
        #expect(rt.imagePacker.pageCount == 0)
        #expect(rt.surfaces.isEmpty && rt.labelDraws.isEmpty)
        #expect(rt.textSystem.cachedLayoutCount == 0 && rt.textSystem.cachedShapeCount == 0)
        #expect(rt.nodeTextLayouts.isEmpty && rt.exitingTextLayouts.isEmpty)
        #expect(rt.textSystem.glyphAtlas.allocatedBackingBytes == 0)
        #expect(rt.state.editor == expected && rt.focusedKey == "edit")
        #expect(rt.pollWakeDeadline() == due)
        #expect(rt.scrollOffsets[old.path]?.y == 27)
        rt.releaseHidden()
        rt.setLiveVisible(true)
        let reopened = try RuneRef.render(rt.frame(at: 0.2))
        let shown = try #require(rt.element(byKey: "rows"))
        let index = try #require(rt.nodeByPath[shown.path])
        #expect(rt.flatNodes[index].nodeId == id)
        #expect(shown.scrolled == old.scrolled)
        #expect(rt.focusedKey == "edit" && rt.state.editor == expected)
        #expect(rt.textSystem.cachedLayoutCount > 0)
        #expect(reopened == frame)
    }
}
