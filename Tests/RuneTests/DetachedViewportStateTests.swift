import Testing
import RuneMotion
@testable import Rune

@Suite("Detached viewport and editor state")
struct DetachedViewportStateTests {
    @Test func removedViewportsDoNotLeaveAnimationAndInputTablesBehind() throws {
        let rt = Runtime(state: 0, viewport: Vec2(260, 160), pixelScale: 1) { page, _ in
            col().sizeFull().child(col().key("page-\(page)").size(240, 140).scroll()
                .child(el().size(230, 900).shrink(0)))
        }
        _ = rt.frame(at: 0)
        for page in 0..<40 {
            let t = Double(page + 1)
            let key = "page-\(page)"
            let path = try #require(rt.flatNodes.first { $0.key == key }?.path)
            rt.update(at: t) { _, tx in tx.scrollToInstant(key, x: 0, y: 32.5) }
            _ = rt.frame(at: t)
            #expect(rt.scrollOffset(forKey: key).y == 32.5)
            rt.update(at: t + 0.1) { current, tx in current += 1; tx.instant() }
            _ = rt.frame(at: t + 0.1)
            #expect(rt.scrollOffsets[path] == nil)
            #expect(rt.scrollMaxExtents[path] == nil)
            #expect(rt.scrollContentSizes[path] == nil)
            #expect(rt.scrollViewportSizes[path] == nil)
            #expect(rt.scrollCommands.wideOffsets[path] == nil)
            #expect(rt.sync2921.scrollSources[path] == nil)
            #expect(rt.slice2State.scrollModes[path] == nil)
            #expect(rt.slice2State.pixelHolds[path] == nil)
            #expect(rt.scrollOffsets.count == 1)
        }
    }

    @Test func hidingKeepsAPositionButReplacingTheSameKeyDiscardsIt() throws {
        let rt = Runtime(state: 0, viewport: Vec2(260, 160), pixelScale: 1) { stage, _ in
            var viewport: El<Int> = col().key("page").size(240, 140)
            if stage != 3 {
                viewport = viewport.scroll().hidden(stage == 1).child(el().size(230, 900).shrink(0))
            }
            return col().sizeFull().child(viewport)
        }
        _ = rt.frame(at: 0)
        let path = try #require(rt.flatNodes.first { $0.key == "page" }?.path)
        rt.update(at: 0.01) { _, tx in tx.scrollToInstant("page", x: 0, y: 124) }
        _ = rt.frame(at: 0.01)
        #expect(rt.scrollOffsets[path]?.y == 124)
        for step in 1...4 {
            rt.update(at: Double(step)) { state, tx in state = step; tx.instant() }
            _ = rt.frame(at: Double(step))
            if step == 3 { #expect(rt.scrollOffsets[path] == nil) }
            else { #expect(rt.scrollOffsets[path]?.y == (step < 3 ? 124 : 0)) }
        }
    }

    @Test func anExitingScrollerPaintsFromItsCameraUntilItRetires() throws {
        let rt = Runtime(state: true, viewport: Vec2(260, 160), pixelScale: 1) { visible, _ in
            let root: El<Bool> = col().sizeFull()
            if !visible { return root }
            return root.child(col().key("page").size(240, 140).scroll().transition(.opacity)
                .child(el().size(230, 900).shrink(0)))
        }
        _ = rt.frame(at: 0)
        let node = try #require(rt.flatNodes.first { $0.key == "page" })
        rt.update(at: 0.01) { _, tx in tx.scrollToInstant("page", x: 0, y: 72) }
        _ = rt.frame(at: 0.01)
        rt.update(at: 0.02) { visible, _ in visible = false }
        _ = rt.frame(at: 0.02)
        #expect(rt.exitingSnapshots[node.nodeId] != nil)
        #expect(rt.scrollOffsets[node.path]?.y == 72)
        _ = rt.frame(at: 2)
        #expect(rt.exitingSnapshots[node.nodeId] == nil)
        #expect(rt.scrollOffsets[node.path] == nil)
    }

    @Test func editorPanCannotBeInheritedByAnotherControlAtTheSameKey() throws {
        struct Model { var field = true; var editor = TextEdit("text") }
        let rt = Runtime(state: Model(), viewport: Vec2(120, 60)) { current, _ in
            if current.field { return textInput(key: "value", \Model.editor).size(110, 28) }
            return el().key("value").size(110, 28)
        }
        _ = rt.frame(at: 0)
        let path = try #require(rt.flatNodes.first?.path)
        rt.inputMachines.inputScroll[path] = 68
        rt.update(at: 0.02) { m, tx in m.field = false; tx.instant() }
        _ = rt.frame(at: 0.02)
        #expect(rt.inputScroll[path] == nil)
    }

    @Test func editingAndViewportStateRetireEvenBeforeAnotherPaint() throws {
        struct Model { var visible = true; var single = true; var editor = TextEdit("search") }
        let rt = Runtime(state: Model(), viewport: Vec2(240, 100)) { m, _ in
            let root: El<Model> = col().key("root").sizeFull()
            guard m.visible else { return root }
            let field = textInput(key: "input", \Model.editor).singleLine(m.single).size(80, 32)
            return root.child(col().key("page").size(120, 90).scroll().child(field).child(el().size(120, 400)))
        }
        _ = rt.frame(at: 0)
        let field = try #require(rt.flatNodes.first { $0.key == "input" }?.path)
        rt.inputMachines.inputScroll[field] = 105
        rt.update(at: 0.01) { s, _ in s.single = false }
        rt.commitTree(at: 0.01, cut: false)
        #expect(rt.inputScroll[field] == nil)
        rt.update(at: 0.02) { s, tx in s.visible = false; tx.instant() }
        rt.commitTree(at: 0.02, cut: false)
        #expect(rt.scrollOffsets.isEmpty)
        #expect(rt.scrollMaxExtents.isEmpty)
    }

    @Test func retainedFieldExitKeepsItsLastScrollThroughAnUnpaintedCommit() throws {
        struct Model { var visible = true; var editor = TextEdit("query") }
        let rt = Runtime(state: Model(), viewport: Vec2(240, 100)) { m, _ in
            let root: El<Model> = col().key("root").sizeFull()
            guard m.visible else { return root }
            return root.child(textInput(key: "field", \Model.editor).singleLine()
                .size(80, 24).transition(.opacity))
        }
        _ = rt.frame(at: 0)
        let field = try #require(rt.flatNodes.first { $0.key == "field" })
        rt.inputMachines.inputScroll[field.path] = 105
        rt.update(at: 0.01) { s, _ in s.visible = false }
        rt.commitTree(at: 0.01, cut: false)
        #expect(rt.scene.contains(field.nodeId))
        #expect(rt.inputScroll[field.path] == 105)
        _ = rt.frame(at: 2)
        #expect(!rt.scene.contains(field.nodeId))
        #expect(rt.inputScroll.isEmpty)
    }

    @Test func virtualTableRemainsAvailableDuringItsExit() throws {
        let rt = Runtime(state: true, viewport: Vec2(240, 100)) { visible, _ in
            let root: El<Bool> = col().key("root").sizeFull()
            guard visible else { return root }
            let rows: El<Bool> = col().key("rows").wFull().transition(.opacity)
                .virtualRows(count: 40, estimatedRowHeight: 24,
                    key: { _, i in "row-\(i)" }) { _, _ in el().wFull().h(24) }
            return root.child(col().key("page").sizeFull().scroll().transition(.opacity).child(rows))
        }
        for tick in 0..<12 { _ = rt.frame(at: Double(tick) / 60) }
        let list = try #require(rt.virtualLists.keys.first)
        rt.update(at: 0.3) { visible, _ in visible = false }
        _ = rt.frame(at: 0.3)
        #expect(rt.virtualLists[list] != nil)
        _ = rt.frame(at: 2)
        #expect(rt.virtualLists[list] == nil)
        #expect(rt.recentVirtuals.lookup(list) != nil)
    }

    @Test(arguments: [true, false])
    func reusingAListPathForOrdinaryContentInvalidatesParkedExtents(_ parkFirst: Bool) throws {
        let rt = Runtime(state: 0, viewport: Vec2(240, 100)) { stage, _ in
            let root: El<Int> = col().key("root").sizeFull()
            if stage == 1 { return root }
            let page: El<Int> = col().key("page").sizeFull().scroll()
            let body: El<Int> = col().key("rows").wFull()
            if stage == 2 { return root.child(page.child(body.h(40))) }
            let rows = body.virtualRows(count: 80, estimatedRowHeight: 24,
                key: { _, i in "row-\(i)" }) { _, _ in el().wFull().h(24) }
            return root.child(page.child(rows))
        }
        _ = rt.frame(at: 0)
        let path = try #require(rt.virtualLists.keys.first)
        if parkFirst {
            rt.update(at: 1) { s, tx in s = 1; tx.instant() }
            _ = rt.frame(at: 1)
            #expect(rt.recentVirtuals.lookup(path) != nil)
        }
        rt.update(at: 2) { s, tx in s = 2; tx.instant() }
        _ = rt.frame(at: 2)
        #expect(rt.nodeByPath[path] != nil)
        #expect(rt.virtualLists[path] == nil)
        #expect(rt.recentVirtuals.lookup(path) == nil)
    }
}
