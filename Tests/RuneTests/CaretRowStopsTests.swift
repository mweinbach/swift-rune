import Testing
@testable import Rune

@MainActor
@Suite("Tab order within selectable documents")
struct CaretRowStopsTests {
    final class Counter: @unchecked Sendable {
        var copies = 0
    }

    struct Model {
        var rows = 100
        var rowStops = true
        var outsideButtons = true
        var trailingDividers = 0
        var headerFooter = false
        var focusEvents: [Bool] = []
        var opened: [String] = []
        let counter = Counter()
    }

    static func button(_ key: String) -> El<Model> {
        row().key(key).role(.button).size(48, 20).focusable().child(text(key))
    }

    nonisolated static func message(_ i: Int) -> String {
        let digits = String(i)
        return "message " + String(repeating: "0", count: max(0, 3 - digits.count)) + digits + " body payload"
    }

    func transcript(_ model: Model) -> Runtime<Model> {
        let rt = Runtime(state: model, viewport: Vec2(440, 200), pixelScale: 1) { s, _ in
            let counter = s.counter
            let list: El<Model> = col().key("list").wFull().growth(.default).virtualOverscan(0, 0)
                .virtualDocumentCopy(1) { selection in
                    counter.copies += 1
                    let a = selection.start, b = selection.end
                    return (a.rowIndex...b.rowIndex).map { i in
                        let bytes = Array(Self.message(i).utf8)
                        let lo = i == a.rowIndex ? a.byteOffset : 0
                        let hi = i == b.rowIndex ? b.byteOffset : bytes.count
                        return String(decoding: bytes[lo..<hi], as: UTF8.self)
                    }.joined(separator: "\n")
                }
                .virtualRows(s.rows, 20, key: { _, i in "r\(i)" }, build: { state, i in
                    if i >= state.rows - state.trailingDividers {
                        return row().wFull().h(20).child(text("divider"))
                    }
                    return row().wFull().h(20)
                        .child(text(Self.message(i)).key("m\(i)").selectable())
                })
            var doc: El<Model> = col().key("doc").wFull().selectionGroup().caretBrowsing().caretRowStops(s.rowStops)
                .onFocusChange { state, focused, _ in state.focusEvents.append(focused) }
            var root: El<Model> = col().sizeFull()
            if s.outsideButtons { root = root.child(Self.button("before")) }
            if s.headerFooter {
                doc = doc.child(text("start").key("header").selectable())
                    .child(col().key("vp").size(420, 120).scrollY().child(list))
                    .child(text("end").key("footer").selectable())
                root = root.child(doc)
            } else {
                root = root.child(col().key("vp").size(420, 120).scrollY().child(doc.child(list)))
            }
            if s.outsideButtons { root = root.child(Self.button("after")) }
            return root
        }
        configure(rt)
        return rt
    }

    func configure(_ rt: Runtime<Model>) {
        rt.setKeyPlatform(.linux)
        rt.setTabVisitsControls(true)
        _ = rt.frame(at: 0)
    }

    func send(_ rt: Runtime<Model>, _ key: Key = .tab, backward: Bool = false, ctrl: Bool = false) {
        let consumed = rt.keyDown(KeyEvent(key: key, mods: Mods(shift: backward, ctrl: ctrl)), at: 0)
        #expect(consumed)
        _ = rt.frame(at: 0)
    }

    func caret(_ rt: Runtime<Model>) -> String {
        guard let selection = rt.selectionState.coordinator.phase.selection, let anchor = rt.selectionHolderEnd(),
              let end = rt.focusHolderEnd(anchor), let i = end.mountedIdx,
              let key = rt.flatNodes[i].key else { return "missing" }
        return "\(key):\(selection.focus)"
    }

    @Test func disabledDoesNotAllocateAndHostHasOneStop() {
        let empty: El<Model> = col().caretRowStops(false)
        #expect(empty._cold == nil)
        let rt = transcript(Model(rowStops: false))
        send(rt)
        #expect(rt.focusedKey == "before")
        send(rt)
        #expect(rt.focusedKey == "doc")
        #expect(caret(rt) == "m0:0")
        send(rt)
        #expect(rt.focusedKey == "after")
    }

    @Test func stepAcrossRecycledRowsAndExtendCopy() throws {
        let rt = transcript(Model())
        let list = try #require(rt.element(byKey: "list")?.path)
        #expect(rt.virtualSelectionSources[list]?.mounted.contains(9) == false)
        send(rt)
        #expect(rt.focusedKey == "before")
        for i in 0...9 {
            send(rt)
            #expect(rt.presentedFocusKey() == "doc")
            #expect(caret(rt) == "m\(i):0")
            #expect(!rt.selectionState.pendingBrowse.isSeeking)
            #expect(rt.selectedText() == nil)
        }
        #expect(rt.state.focusEvents == [true])
        #expect(rt.virtualSelectionSources[list]?.mounted.contains(9) == true)
        for i in (3...8).reversed() {
            send(rt, backward: true)
            #expect(caret(rt) == "m\(i):0")
        }
        for _ in 0..<2 { send(rt, .arrowDown, backward: true) }
        for _ in 0..<11 { send(rt, .arrowRight, backward: true) }
        #expect(rt.state.counter.copies == 0)
        send(rt, .text("c"), ctrl: true)
        #expect(rt.state.counter.copies == 1)
        #expect(rt.copyRequest == [Self.message(3), Self.message(4), "message 005"].joined(separator: "\n"))
        for _ in 0..<2 { send(rt, .pageDown, backward: true) }
        let end = try #require(rt.virtualDocumentSelection()?.end)
        #expect(end.rowIndex > 10)
        #expect(rt.virtualSelectionSources[list]?.mounted.contains(3) == false)
        send(rt, .text("c"), ctrl: true)
        #expect(rt.state.counter.copies == 2)
        #expect(rt.copyRequest?.hasPrefix(Self.message(3)) == true)
        #expect(rt.copyRequest?.hasSuffix(Self.message(end.rowIndex).prefix(end.byteOffset)) == true)
    }

    @Test func reverseEntrySkipsTrailingDividersAndSoleHostWraps() {
        let rt = transcript(Model(trailingDividers: 2))
        send(rt, backward: true)
        #expect(rt.focusedKey == "after")
        send(rt, backward: true)
        #expect(caret(rt) == "m97:0")
        send(rt)
        #expect(rt.focusedKey == "after")
        let solo = transcript(Model(rows: 100, outsideButtons: false))
        send(solo)
        #expect(caret(solo) == "m0:0")
        send(solo, backward: true)
        #expect(caret(solo) == "m99:0")
        send(solo)
        #expect(caret(solo) == "m0:0")
        #expect(solo.state.focusEvents == [true])
    }

    @Test func scrollWrapperKeepsItsSiblingsInOrder() {
        let rt = transcript(Model(rows: 12, headerFooter: true))
        send(rt)
        let expected = ["header:0"] + (0..<12).map { "m\($0):0" } + ["footer:0"]
        for name in expected {
            send(rt)
            #expect(caret(rt) == name)
        }
        send(rt)
        #expect(rt.focusedKey == "after")
        for name in expected.reversed() {
            send(rt, backward: true)
            #expect(caret(rt) == name)
        }
        rt.update { s, _ in s.rowStops = false }
        _ = rt.frame(at: 0)
        send(rt)
        #expect(rt.focusedKey == "after")
    }

    @Test func inlineLinksAndButtonsInterleaveWithCaretStops() {
        let rt = Runtime(state: Model(), viewport: Vec2(440, 240), pixelScale: 1) { _, _ in
            let links: El<Model> = text("see docs and faq now").key("t0").selectable()
                .link(TextLink(4..<8, id: "l0a")).link(TextLink(13..<16, id: "l0b"))
                .onLink { state, id in state.opened.append(id) }
            let doc: El<Model> = col().key("doc").selectionGroup().caretBrowsing().caretRowStops()
                .child(row().key("r0").h(20).child(links).child(Self.button("b0")))
                .child(col().key("r1").child(text("author alice").key("p1a").selectable())
                       .child(text("hello world").key("p1b").selectable()))
                .child(row().key("r2").h(20).child(text("--- yesterday ---")))
                .child(row().key("r3").h(20).child(Self.button("b3")))
                .child(row().key("r4").h(20).child(text("final").key("t4").selectable()).child(Self.button("b4")))
            return col().sizeFull().child(Self.button("before")).child(doc).child(Self.button("after"))
        }
        configure(rt)
        func snapshot() -> String {
            let focus = rt.presentedFocusKey() ?? ""
            if focus == "doc" { return caret(rt) }
            if let index = rt.focusedLinkIndex { return focus + "#\(index)" }
            return focus
        }
        let expected = ["before", "t0:0", "l0a#0", "l0b#1", "b0", "p1a:0", "b3", "t4:0", "b4", "after"]
        var forward: [String] = []
        for _ in expected { send(rt); forward.append(snapshot()) }
        #expect(forward == expected)
        var backward = [snapshot()]
        for _ in expected.dropFirst() { send(rt, backward: true); backward.append(snapshot()) }
        #expect(backward == Array(expected.reversed()))
        send(rt)
        send(rt)
        send(rt, .enter)
        #expect(rt.state.opened == ["l0a"])
    }
}
