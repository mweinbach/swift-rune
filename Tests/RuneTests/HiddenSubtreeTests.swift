import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Retaining hidden subtrees")
struct HiddenSubtreeTests {
    @Test(arguments: [false, true])
    func zeroLayoutNoGapAndSnappedRestore(_ native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(340, 240), pixelScale: 1) { hidden, _ in
            col().sizeFull().itemsStart()
                .child(row().w(340).h(40).gap(16).itemsStart()
                    .child(el().key("left").size(80, 40))
                    .child(el().key("panel").size(100, 40).animateLayout().hidden(hidden))
                    .child(el().key("right").size(60, 40).instantChanges()))
                .child(grid(columns: [.fr(1), .fr(1)]).key("grid").size(200, 40).hidden(hidden)
                    .child(el().key("g0")).child(el().key("g1")))
        }
        func frame(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        frame(0)
        #expect(rt.presented("panel")?.rect == [96, 0, 100, 40])
        #expect(rt.presented("right")?.rect == [212, 0, 60, 40])
        #expect(rt.presented("g0")?.rect[2] == 100)
        #expect(rt.presented("g1")?.rect[0] == 100)
        rt.update { hidden, _ in hidden = true }
        frame(0.1)
        #expect(rt.presented("panel")?.rect == [0, 0, 0, 0])
        #expect(rt.presented("right")?.rect == [96, 0, 60, 40])
        #expect(rt.presented("grid")?.rect == [0, 0, 0, 0])
        let child = try #require(rt.flatNodes.first { $0.key == "g1" })
        #expect(child.isHidden && child.effectiveInert)
        rt.update { hidden, _ in hidden = false }
        frame(0.11)
        #expect(rt.presented("panel")?.rect == [96, 0, 100, 40])
        #expect(rt.presented("g0")?.rect[2] == 100)
        #expect(rt.presented("g1")?.rect[0] == 100)
    }

    @Test func hidingHaltsGlideWithoutResettingOffset() throws {
        let rt = Runtime(state: false, viewport: Vec2(200, 200), pixelScale: 1) { hidden, _ in
            col().sizeFull().child(col().key("vp").size(200, 200).scrollXY().hidden(hidden)
                .child(el().size(580, 1200).shrink(0)))
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.scrollToInstant("vp", x: 90, y: 240) }
        _ = rt.frame(at: 0.01)
        #expect(rt.scrollOffset(forKey: "vp") == Vec2(90, 240))
        rt.update { _, tx in tx.scrollToWith("vp", x: 90, y: 400, spring: Spring(duration: 0.5)) }
        _ = rt.frame(at: 0.02)
        _ = rt.frame(at: 0.06)
        let saved = rt.scrollOffset(forKey: "vp")
        #expect(saved.y >= 240 && saved.y < 400)
        rt.update { hidden, _ in hidden = true }
        for i in 0..<5 { _ = rt.frame(at: 0.07 + Double(i) * 0.1) }
        let path = try #require(rt.flatNodes.first { $0.key == "vp" }?.path)
        #expect(!rt.scrollGlidingPaths.contains(path))
        #expect(rt.scrollViewportSizes[path] == Vec2(200, 200))
        #expect(rt.scrollOffset(forKey: "vp") == saved)
        rt.update { hidden, _ in hidden = false }
        _ = rt.frame(at: 0.8)
        #expect(rt.scrollOffset(forKey: "vp") == saved)
    }

    final class Counts: @unchecked Sendable { var builds = 0 }
    struct Model {
        var hidden = false
        var edit = TextEdit("draft")
        var clicks = 0
        let counts = Counts()
    }

    @Test func hiddenListsRetainMeasurementsMemoAndOffset() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(240, 240), pixelScale: 1) { state, _ in
            let list: El<Model> = col().key("list").wFull().growth(.default).virtualOverscan(0, 0)
                .virtualRows(180, 20, key: { _, index in "row-\(index)" }, build: { _, index in
                    text("row \(index)").wFull().h(20)
                })
            return col().sizeFull().child(col().size(200, 200).key("pane").hidden(state.hidden)
                .child(memo("retained", deps: 5) {
                    state.counts.builds += 1
                    return text("stable").key("title").h(20)
                })
                .child(col().key("vp").size(200, 160).scrollY().child(list)))
        }
        for _ in 0..<5 { _ = rt.frame(at: 0) }
        rt.update { _, tx in tx.scrollToInstant("vp", x: 0, y: 420) }
        for _ in 0..<5 { _ = rt.frame(at: 0.01) }
        let path = try #require(rt.element(byKey: "list")?.path)
        #expect(rt.state.counts.builds == 1)
        #expect(rt.virtualLists[path]?.viewport == 160)
        #expect(rt.scrollOffset(forKey: "vp").y == 420)
        rt.update { state, _ in state.hidden = true }
        _ = rt.frame(at: 0.02)
        rt.update { state, _ in state.clicks += 1 }
        _ = rt.frame(at: 0.04)
        #expect(rt.virtualLists[path]?.viewport == 160)
        #expect(rt.state.counts.builds == 1)
        rt.update { state, _ in state.hidden = false }
        _ = rt.frame(at: 0.05)
        #expect(rt.virtualLists[path]?.viewport == 160)
        #expect(rt.scrollOffset(forKey: "vp").y == 420)
        #expect(rt.state.counts.builds == 1)
    }

    @Test func hiddenModalCannotRetainFocusOrPaint() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(400, 260), pixelScale: 1) { s, _ in
            let field: El<Model> = textInput(key: "secret-edit", \Model.edit).w(180).h(36)
            let button: El<Model> = text("secret control").key("secret-btn").w(180).h(40)
                .selectable().focusable().onClick { $0.clicks += 10 }
            return col().sizeFull().itemsStart()
                .child(el().key("below").size(100, 30).focusable().onClick { $0.clicks += 1 })
                .child(col().key("modal").absolute(x: 0, y: 0).size(200, 140)
                    .modal().bg(.white).hidden(s.hidden)
                    .child(field).child(button)
                    .child(el().key("spin").size(12, 12).bg(.black).looping(.rotation(period: 1.0))))
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("secret-edit") }
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey == "secret-edit")
        #expect(rt.state.edit.focused)
        let spin = try #require(rt.flatNodes.first { $0.key == "spin" }?.nodeId)
        rt.update { s, _ in s.hidden = true }
        _ = rt.frame(at: 0.2)
        let f = rt.frame(at: 0.3)
        #expect(f.primitives.isEmpty)
        #expect(rt.focusedKey == nil)
        #expect(!rt.state.edit.focused)
        #expect(rt.activeModalPath == nil)
        // Hidden loops keep their clock for remount but must stop scheduling frames.
        let track = try #require(rt.loopRuntime.tracks[spin])
        #expect(!track.isActive(at: 10))
        #expect(rt.nextWakeDeadline == nil)
        #expect(!rt.accessibilityJSON().contains("secret control"))
        #expect(rt.wordAtPoint(10, 43) == nil)
        rt.pointerDown(at: Vec2(10, 12), at: 0.4)
        rt.pointerUp(at: Vec2(10, 12), at: 0.41)
        _ = rt.frame(at: 0.42)
        #expect(rt.state.clicks == 1)
        rt.update { s, _ in s.hidden = false }
        _ = rt.frame(at: 0.6)
        #expect(rt.presented("modal")?.rect == [0, 0, 200, 140])
        #expect(rt.state.edit.text == "draft")
        #expect(rt.loopRuntime.tracks[spin]?.isActive(at: 10) == true)
    }
}
