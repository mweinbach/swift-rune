import Testing
@testable import Rune

@MainActor
@Suite("Touch handles, menu ownership and field editing")
struct TouchSelectionUITests {
    struct Model {
        var edit = TextEdit("alpha beta gamma")
        var ro = TextEdit("read only")
        var secure = false
        var noMenu = false
        var changes = 0
        var fallback = 0
    }

    func field(_ state: Model = .init()) -> Runtime<Model> {
        let rt = Runtime(state: state, viewport: Vec2(320, 140), pixelScale: 1) { s, _ in
            var editor: El<Model> = textInput(key: "ed", \.edit).size(300, 30)
                .onInputSelection { s, _ in s.changes += 1 }
            if s.secure { editor = editor.secure() }
            if s.noMenu { editor = editor.withoutFieldMenu() }
            let ro: El<Model> = textInput(key: "ro", \.ro).size(300, 30).readOnly()
            return col().sizeFull()
                .child(col().key("scroll").size(300, 60).scrollY().child(editor).child(col().size(300, 240)))
                .child(ro)
        }
        rt.textMenus = true
        rt.setKeyPlatform(.linux)
        _ = rt.frame(at: 0)
        rt.update { m, tx in
            m.edit.setSelection(anchor: 6, focus: 10)
            tx.focus("ed")
        }
        _ = rt.frame(at: 0.01)
        return rt
    }

    @Test func clippedHandlesAndReadOnlyCaret() throws {
        let rt = field()
        let snap = try #require(rt.touchSelectionSnapshot())
        #expect(snap.kind == .fieldRange && snap.editable && snap.canCopy && snap.canSelectAll)
        let end = try #require(snap.end)
        #expect(snap.start.visible && end.visible && snap.start.x < end.x)
        #expect(snap.contentRect.z > snap.contentRect.x && snap.contentRect.w > snap.contentRect.y)
        rt.update { _, tx in tx.scrollToY("scroll", 100) }
        _ = rt.frame(at: 0.05)
        let clipped = try #require(rt.touchSelectionSnapshot())
        #expect(!clipped.start.visible && clipped.end?.visible == false)
        rt.update { m, tx in
            m.ro.setCaret(3)
            tx.focus("ro")
        }
        _ = rt.frame(at: 0.1)
        #expect(rt.touchSelectionSnapshot() == nil)
        #expect(!rt.touchHandleGrab(.caret, windowX: 0, windowY: 62))
        rt.update { m, _ in m.ro.setSelection(anchor: 0, focus: 8) }
        _ = rt.frame(at: 0.2)
        let read = try #require(rt.touchSelectionSnapshot())
        #expect(read.kind == .fieldRange && !read.editable && read.canCopy)
        let secure = field(Model(secure: true))
        let secret = try #require(secure.touchSelectionSnapshot())
        #expect(!secret.canCopy)
        #expect(secret.end?.visible == true)
    }

    @Test func dragStopsBeforeOtherEndAndNotifiesExactlyOnce() throws {
        let rt = field()
        let snap = try #require(rt.touchSelectionSnapshot())
        let y = (snap.start.top + snap.start.bottom) / 2
        let end = try #require(snap.end)
        let before = rt.state.changes
        #expect(rt.touchHandleGrab(.end, windowX: end.x, windowY: y))
        #expect(rt.touchHandleDrag(windowX: 260, windowY: y))
        #expect(rt.state.edit.selectedUTF8Range == 6..<16)
        #expect(!rt.touchHandleDrag(windowX: 260, windowY: y))
        #expect(rt.touchHandleDrag(windowX: 0, windowY: y))
        #expect(rt.state.edit.selectedUTF8Range == 6..<7)
        rt.touchHandleRelease()
        #expect(rt.state.changes == before + 2)
        rt.update { m, _ in m.edit.setSelection(anchor: 6, focus: 10) }
        _ = rt.frame(at: 0.1)
        #expect(rt.touchHandleGrab(.start, windowX: snap.start.x, windowY: y))
        #expect(rt.touchHandleDrag(windowX: 0, windowY: y))
        #expect(rt.state.edit.selectedUTF8Range == 0..<10)
        #expect(rt.touchHandleDrag(windowX: 260, windowY: y))
        #expect(rt.state.edit.selectedUTF8Range == 9..<10)
        rt.touchHandleRelease()
        #expect(!rt.touchHandleDrag(windowX: 0, windowY: y))
        rt.update { m, _ in m.edit.setCaret(0) }
        _ = rt.frame(at: 0.2)
        let caret = try #require(rt.touchSelectionSnapshot())
        #expect(caret.kind == .fieldCaret && caret.end == nil)
        #expect(rt.touchHandleGrab(.caret, windowX: caret.start.x, windowY: y))
        #expect(rt.touchHandleDrag(windowX: 270, windowY: y))
        #expect(rt.state.edit.cursor == 16 && !rt.state.edit.hasSelection)
        rt.touchHandleRelease()
        #expect((rt.touchSelectionSnapshot()?.revision ?? 0) > caret.revision)
    }

    private func enabled(_ menu: PopupMenu, _ id: String) -> Bool? {
        for entry in menu.entries {
            if case let .item(item) = entry, item.id == id { return item.enabled }
        }
        return nil
    }

    @Test func nativeMenuOwnsWordAndBlankLongPress() throws {
        let rt = field()
        rt.update { s, _ in s.edit = TextEdit("hello") }
        rt.forcePopupMenuFallback = true
        rt.onPopupMenu = { s, _, _ in s.fallback += 1 }
        rt.setFieldMenuInterceptor { s, _, _ in s.fallback += 1 }
        rt.clipboard = ClipboardContent("pasted")
        _ = rt.frame(at: 0.1)
        func hold(x: Float, time: Double) throws -> PopupMenu {
            let point = Vec2(x, 9)
            rt.touchDown(id: 11, at: point, time: time)
            _ = rt.frame(at: time + 0.6)
            rt.touchUp(id: 11, at: point, time: time + 0.6)
            _ = rt.frame(at: time + 0.61)
            #expect(rt.frontIsTextMenu())
            let result = try #require(rt.takeTextMenu())
            #expect(rt.takeTextMenu() == nil)
            #expect(rt.state.fallback == 0)
            return result
        }
        let blank = try hold(x: 200, time: 0.2)
        #expect(enabled(blank, "copy") == false)
        #expect(enabled(blank, "cut") == false)
        #expect(enabled(blank, "paste") == true)
        #expect(rt.state.edit.cursor == 5 && !rt.state.edit.hasSelection)
        #expect(rt.resolveTextMenu(nil))
        let word = try hold(x: 7, time: 1.2)
        #expect(enabled(word, "copy") == true)
        #expect(enabled(word, "cut") == true)
        #expect(rt.state.edit.selectedUTF8Range == 0..<5)
        #expect(rt.resolveTextMenu("cut"))
        #expect(rt.state.edit.text.isEmpty)
        #expect(rt.clipboard.text == "hello")
        #expect(rt.openSelectionTextMenu())
        #expect(rt.takeTextMenu() != nil)
        #expect(rt.resolveTextMenu("paste"))
        #expect(rt.state.edit.text == "hello")
        #expect(!field(Model(noMenu: true)).openSelectionTextMenu())
    }

    @Test func crossingLinesUpdatesNativeCopyAndDoesNotInvert() throws {
        let rt = Runtime(state: 0, viewport: Vec2(300, 180), pixelScale: 1) { _, _ in
            col().key("lines").sizeFull().selectionGroup()
                .child(text("first line here").key("one").selectable().size(300, 28))
                .child(text("second line here").key("two").selectable().size(300, 28))
                .child(text("third line here").key("three").selectable().size(300, 28))
        }
        rt.textMenus = true
        _ = rt.frame(at: 0)
        rt.touchDown(id: 1, at: Vec2(10, 12), time: 0)
        _ = rt.frame(at: 0.6)
        rt.touchUp(id: 1, at: Vec2(10, 12), time: 0.6)
        _ = rt.frame(at: 0.61)
        #expect(rt.selectedText() == "first")
        let menu = try #require(rt.takeTextMenu())
        #expect(enabled(menu, "copy") == true)
        #expect(rt.resolveTextMenu(nil))
        let snap = try #require(rt.touchSelectionSnapshot())
        #expect(snap.kind == .selectableRange && snap.canCopy && !snap.editable)
        let end = try #require(snap.end)
        #expect(rt.touchHandleGrab(.end, windowX: end.x, windowY: 12))
        #expect(rt.touchHandleDrag(windowX: 210, windowY: 69))
        #expect(rt.selectedText() == "first line here\nsecond line here\nthird line here")
        #expect(rt.touchHandleDrag(windowX: 0, windowY: -10))
        #expect(rt.selectedText() == "f")
        #expect(rt.touchHandleDrag(windowX: 210, windowY: 69))
        rt.touchHandleRelease()
        let copied = try #require(rt.selectedText())
        #expect(rt.openSelectionTextMenu())
        rt.cancelNonTextPopups()
        #expect(rt.takeTextMenu() != nil)
        #expect(rt.resolveTextMenu("copy"))
        #expect(rt.clipboard.text == copied)
        #expect(rt.setVirtualSelectionUIHidden("lines", hidden: true))
        #expect(rt.touchSelectionSnapshot() == nil)
        #expect(rt.selectedText() == copied)
    }

    @Test func groupHandleTracksScrollWithoutNewPointerEvents() throws {
        let rt = Runtime(state: 0, viewport: Vec2(260, 100), pixelScale: 1) { _, _ in
            var list: El<Int> = col().key("group").wFull().selectionGroup()
            for i in 0..<80 {
                list = list.child(text("row \(i) text").key("r\(i)").size(260, 24).selectable())
            }
            return col().key("scroll").sizeFull().scrollY().child(list)
        }
        rt.textMenus = true
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.selectText("r0", range: 0..<3) }
        _ = rt.frame(at: 0.01)
        let end = try #require(rt.touchSelectionSnapshot()?.end)
        #expect(rt.touchHandleGrab(.end, windowX: end.x, windowY: 10))
        #expect(rt.touchHandleDrag(windowX: 130, windowY: 96))
        for i in 1...40 { _ = rt.frame(at: 0.01 + Double(i) / 60) }
        let key = try #require(rt.element(byKey: "scroll")?.path)
        #expect(rt.preciseScrollOffset(path: key).y > 10)
        #expect(rt.selectedText()?.contains("row 5 text") == true)
        rt.touchHandleRelease()
        #expect(!rt.hasActiveSelectableEdgeScroll)
    }
}
