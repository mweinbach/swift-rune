import Testing
@testable import Rune

@MainActor
@Suite("Virtual document caret browsing")
struct VirtualCaretBrowseTests {
    struct Model {
        var rows: Int
        var divider: Int = 0
        var header = false
        var noOverscan = true
    }

    func build(_ model: Model) -> Runtime<Model> {
        let rt = Runtime(state: model, viewport: Vec2(440, 140), pixelScale: 1) { state, _ in
            var list: El<Model> = col().key("list").wFull().growth(.default).virtualRows(
                state.rows, 20, key: { _, i in "r\(i)" }, build: { s, i in
                    if s.divider > 0 && i > 0 && i % s.divider == 0 {
                        return row().wFull().h(20).child(text("--- divider ---"))
                    }
                    let number = String(i)
                    let padded = String(repeating: "0", count: max(0, 5 - number.count)) + number
                    return row().wFull().h(20).gap(8)
                        .child(text(number).w(44))
                        .child(text("row \(padded) alpha beta gamma delta").key("t\(i)").selectable())
                })
            if state.noOverscan { list = list.virtualOverscan(0, 0) }
            var group: El<Model> = col().key("doc").wFull().selectionGroup().caretBrowsing()
            if state.header { group = group.child(text("HEADER LINE").key("header").selectable()) }
            group = group.child(list)
            if state.header { group = group.child(text("FOOTER LINE").key("footer").selectable()) }
            return col().sizeFull().child(col().key("viewport").size(420, 120).scrollY().child(group))
        }
        rt.setKeyPlatform(.linux)
        rt.setTabVisitsControls(true)
        _ = rt.frame(at: 0)
        return rt
    }

    func send(_ rt: Runtime<Model>, _ key: Key, shift: Bool = false, ctrl: Bool = false, frame: Bool = true) {
        let event = KeyEvent(key: key, mods: Mods(shift: shift, ctrl: ctrl))
        let consumed = rt.keyDown(event, at: 0)
        #expect(consumed)
        if frame { _ = rt.frame(at: 0) }
    }

    @Test func identitySeeksRecheckTheRowAndBoundEmptyScans() {
        #expect(MemoryLayout<PendingBrowse>.size == MemoryLayout<Int>.size)
        var move = PendingBrowse()
        var t = PendingBrowse.Target(focused: true, host: "doc", list: "rows", row: 25, key: "a",
            landing: .top(12), extend: true, x: 12, direction: 1)
        #expect(move.step(.request(t)) == .mount(t))
        t.row = 30
        #expect(move.step(.check(host: true, index: 30, mounted: false, selectable: false, next: nil)) == .mount(t))
        #expect(move.isSeeking)
        #expect(move.step(.check(host: true, index: 30, mounted: true, selectable: true, next: nil)) == .land(t))
        #expect(!move.isSeeking)
        move.step(.request(t))
        #expect(move.step(.check(host: true, index: nil, mounted: false, selectable: false, next: nil)) == nil)
        #expect(!move.isSeeking)
        move.step(.request(t))
        for i in 1...PendingBrowse.maximumHops {
            let next = 30 + i
            t.row = next
            t.key = "r\(next)"
            #expect(move.step(.check(host: true, index: next - 1, mounted: true, selectable: false,
                                     next: (next, t.key))) == .mount(t))
        }
        #expect(move.step(.check(host: true, index: 38, mounted: true, selectable: false, next: (39, "next"))) == nil)
        #expect(!move.isSeeking)
        move.step(.request(t))
        move.step(.cancel)
        #expect(move.step(.check(host: true, index: 38, mounted: true, selectable: true, next: nil)) == nil)
    }

    @Test func crossesVisibleWindowBothWaysAndKeepsTheColumn() throws {
        let rt = build(Model(rows: 200))
        let path = try #require(rt.element(byKey: "list")?.path)
        #expect(rt.virtualSelectionSources[path]?.mounted == 0..<6)
        send(rt, .tab)
        #expect(rt.focusedKey == "doc")
        for _ in 0..<10 { send(rt, .arrowRight) }
        let x = try #require(rt.element(byKey: "t0")?.caret?.first)
        for i in 1...10 {
            send(rt, .arrowDown)
            let caret = try #require(rt.element(byKey: "t\(i)")?.caret)
            #expect(abs(caret[0] - x) < 12)
        }
        #expect(rt.virtualSelectionSources[path]?.mounted.contains(0) == false)
        for i in (0..<10).reversed() {
            send(rt, .arrowUp)
            #expect(rt.element(byKey: "t\(i)")?.caret != nil)
        }
        for _ in 0..<5 { send(rt, .arrowDown) }
        send(rt, .end)
        #expect(rt.virtualSelectionSources[path]?.mounted.contains(6) == false)
        send(rt, .arrowRight, shift: true)
        #expect(rt.virtualSelectionSources[path]?.mounted.contains(6) == true)
        #expect(rt.element(byKey: "t6")?.caret != nil)
        send(rt, .arrowRight, shift: true, ctrl: true)
        for _ in 0..<8 { send(rt, .arrowDown, shift: true) }
        #expect(rt.selectedText()?.contains("row 00006") == true)
        #expect(!rt.selectionState.pendingBrowse.isSeeking)
    }

    @Test func extendedCopyAcrossTenThousandRowsAndExactOffscreenCollapse() throws {
        let rt = build(Model(rows: 10_000, noOverscan: false))
        send(rt, .tab)
        for _ in 0..<10 { send(rt, .arrowRight) }
        let goal = try #require(rt.element(byKey: "t0")?.caret?.first)
        send(rt, .end, shift: true, ctrl: true)
        #expect(rt.element(byKey: "t9999")?.caret != nil)
        #expect(rt.element(byKey: "t0") == nil)
        #expect(!rt.selectionState.pendingBrowse.isSeeking)
        send(rt, .text("c"), ctrl: true)
        let text = try #require(rt.copyRequest)
        #expect(text.hasPrefix("alpha beta gamma delta\nrow 00001"))
        #expect(text.hasSuffix("row 09999 alpha beta gamma delta"))
        #expect(text.split(separator: "\n").count == 10_000)
        #expect(rt.currentTextSelection()?.isTruncated == false)
        send(rt, .arrowLeft)
        #expect(rt.element(byKey: "t0")?.caret != nil)
        #expect(rt.selectedText() == nil)
        #expect(rt.textSelection()?.range == 10..<10)
        for _ in 0..<8 { send(rt, .pageDown) }
        #expect((rt.scrollOffsetF64(forKey: "viewport")?.y ?? 0) > 500)
        let last = try #require(rt.elements().first { $0.caret != nil }?.caret)
        #expect(abs(last[0] - goal) < 12)
        send(rt, .pageUp, shift: true)
        #expect((rt.selectedText()?.split(separator: "\n").count ?? 0) >= 4)
        send(rt, .home, ctrl: true)
        #expect(rt.element(byKey: "t0")?.caret != nil)
        #expect(rt.textSelection()?.range == 0..<0)
        #expect((rt.scrollOffsetF64(forKey: "viewport")?.y ?? -1).rounded() == 0)
    }

    @Test func repeatsSkipDividersAndDoNotJumpToTheFooter() throws {
        let rt = build(Model(rows: 100, divider: 4, header: true))
        send(rt, .tab)
        #expect(rt.element(byKey: "header")?.caret != nil)
        for _ in 0..<20 { send(rt, .arrowDown, frame: false) }
        _ = rt.frame(at: 0)
        let name = try #require(rt.elements().first { $0.caret != nil }?.key)
        #expect(name.hasPrefix("t"))
        #expect((Int(name.dropFirst()) ?? -1) >= 20)
        send(rt, .end, ctrl: true)
        #expect(rt.element(byKey: "footer")?.caret != nil)
        send(rt, .home, ctrl: true)
        #expect(rt.element(byKey: "header")?.caret != nil)
        send(rt, .pageDown)
        send(rt, .pageDown)
        rt.update(at: 0) { state, _ in state.rows = 3 }
        _ = rt.frame(at: 0)
        send(rt, .arrowDown)
        #expect(!rt.selectionState.pendingBrowse.isSeeking)
        let capped = build(Model(rows: 10_050))
        send(capped, .tab)
        send(capped, .end, shift: true, ctrl: true)
        #expect(capped.element(byKey: "t10049")?.caret != nil)
        #expect(capped.currentTextSelection()?.isTruncated == true)
    }
}
