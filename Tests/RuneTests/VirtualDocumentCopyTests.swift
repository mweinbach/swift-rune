import Testing
@testable import Rune

@MainActor
@Suite("Virtual document selection")
struct VirtualDocumentCopyTests {
    final class Work: @unchecked Sendable {
        var built: [Int] = []
        var ranges: [VirtualDocumentCopyRange] = []
        func reset() { built.removeAll(); ranges.removeAll() }
    }

    struct Doc {
        let work = Work()
        let lines: [String]
        let content: String
        var revision: UInt64 = 1
        var watch = false
        var ancestor = false
        var nested = false
        var header = false
        var decline = false
        var alternate = false
        var inner = false
        var skip = false
        var changes: [SelectionChange] = []

        init(rows: Int, padding: Int = 0) {
            let suffix = String(repeating: "x", count: padding)
            let lines = (0..<rows).map { i in
                let number = String(i)
                return "line-" + String(repeating: "0", count: max(0, 5 - number.count)) +
                    number + ": hello world" + suffix
            }
            self.lines = lines
            self.content = lines.joined(separator: "\n")
        }
    }

    func make(_ doc: Doc) -> Runtime<Doc> {
        let rt = Runtime(state: doc, viewport: Vec2(520, 140), pixelScale: 1) { s, _ in
            let work = s.work, decline = s.decline, lines = s.lines
            let provider: @Sendable (VirtualDocumentCopyRange) -> String? = { r in
                work.ranges.append(r)
                guard !decline, r.start.rowIndex <= r.end.rowIndex else { return nil }
                return (r.start.rowIndex...r.end.rowIndex).map { i in
                    let line = lines[i]
                    let lo = i == r.start.rowIndex ? r.start.byteOffset : 0
                    let hi = i == r.end.rowIndex ? r.end.byteOffset : line.utf8.count
                    return String(decoding: line.utf8.dropFirst(lo).prefix(hi - lo), as: UTF8.self)
                }.joined(separator: "\n")
            }
            let list: El<Doc> = col().key("timeline").wFull().growth(.default).virtualOverscan(0, 0)
                .virtualSelectionSkipEager(s.skip)
                .virtualRows(s.lines.count, 20, key: { _, i in "chunk-\(i)" }, build: { d, i in
                    work.built.append(i)
                    var item: El<Doc> = text(d.lines[i]).wFull().h(20).selectable()
                    if d.nested {
                        item = col().wFull().h(20).child(row().key("cells").wFull()
                            .child(text("h\(i)").key("head\(i)").w(60).selectable())
                            .child(item.key("body\(i)")))
                    }
                    if d.inner && i == 1 { item = item.selectionCopy { "INNER:" + $0.text } }
                    return item
                })
            var group: El<Doc> = list
            if s.ancestor {
                group = col().key("doc-wrap").wFull()
                if s.header { group = group.child(text("HEADER").key("hdr").wFull().h(20).selectable()) }
                group = group.child(list)
            }
            group = group.selectionGroup()
            if !s.skip { group = group.virtualDocumentCopy(s.revision, provider) }
            if s.alternate { group = group.selectionCopy { "FALLBACK:" + $0.text } }
            if s.watch { group = group.onSelectionChange { state, change, _ in state.changes.append(change) } }
            return col().sizeFull().child(col().key("scroll").sizeFull().scrollY().child(group))
        }
        rt.setKeyPlatform(.linux)
        settle(rt)
        doc.work.reset()
        return rt
    }

    func settle(_ rt: Runtime<Doc>) {
        for _ in 0..<5 { _ = rt.frame(at: 0) }
    }

    func all(_ rt: Runtime<Doc>) {
        rt.update { _, tx in tx.selectAllText("timeline") }
        settle(rt)
    }

    func scroll(_ rt: Runtime<Doc>, to row: Int) {
        rt.update { _, tx in tx.scrollToY("scroll", Float(20 * row)) }
        settle(rt)
    }

    @Test func copyBeyondBoundsBuildsOnlyTheTwoEnds() throws {
        let doc = Doc(rows: 12_000, padding: 440)
        let rt = make(doc)
        #expect(doc.content.utf8.count > 5 * 1024 * 1024)
        scroll(rt, to: 6000)
        let list = try #require(rt.element(byKey: "timeline")?.path)
        let window = try #require(rt.virtualSelectionSources[list]?.mounted)
        #expect(!window.contains(0))
        #expect(!window.contains(11_999))
        doc.work.reset()
        let consumed = rt.keyDown(KeyEvent(key: .text("a"), mods: Mods(ctrl: true)), at: 0)
        #expect(consumed)
        _ = rt.frame(at: 0)
        #expect(doc.work.ranges.isEmpty)
        #expect(doc.work.built.count <= 4)
        #expect(Set(doc.work.built).isSubset(of: [0, 11_999]))
        doc.work.reset()
        var read: VirtualDocumentCopyRange?
        _ = rt.updateIf { _, tx in
            read = tx.virtualDocumentSelection()
            return false
        }
        let range = try #require(read)
        #expect(doc.work.built.isEmpty)
        #expect(doc.work.ranges.isEmpty)
        #expect(range.revision == 1)
        #expect(range.listPath.isEmpty)
        #expect(range.anchor == .init(rowIndex: 0, rowKey: "chunk-0", childPath: "", byteOffset: 0))
        #expect(range.focus == .init(rowIndex: 11_999, rowKey: "chunk-11999", childPath: "",
                                     byteOffset: doc.lines[11_999].utf8.count))
        let copied = rt.keyDown(KeyEvent(key: .text("c"), mods: Mods(ctrl: true)), at: 0)
        #expect(copied)
        #expect(doc.work.built.isEmpty)
        #expect(doc.work.ranges == [range])
        #expect(rt.copyRequest?.utf8.count == doc.content.utf8.count)
        #expect(rt.copyRequest?.hasPrefix(doc.lines[0]) == true)
        #expect(rt.copyRequest?.hasSuffix(doc.lines[11_999]) == true)
    }

    @Test func watcherAndTransactionMaterializeOnlyOnTextRead() throws {
        var doc = Doc(rows: 200)
        doc.watch = true
        let rt = make(doc)
        all(rt)
        #expect(doc.work.ranges.isEmpty)
        #expect(rt.state.changes.count == 1)
        let change = try #require(rt.state.changes.first)
        #expect(change.started)
        #expect(!change.cleared)
        #expect(change.virtualDocumentSelection?.start.rowIndex == 0)
        #expect(change.virtualDocumentSelection?.end.rowIndex == 199)
        scroll(rt, to: 100)
        #expect(rt.state.changes.count == 1)
        #expect(doc.work.ranges.isEmpty)
        doc.work.reset()
        _ = rt.updateIf { _, tx in
            let a = tx.textSelection()
            let b = tx.textSelection()
            #expect(a == b)
            #expect(a?.isTruncated == false)
            #expect(a?.text == doc.content)
            return false
        }
        #expect(doc.work.built.isEmpty)
        #expect(doc.work.ranges.count == 1)
        doc.work.reset()
        rt.update { _, tx in tx.clearTextSelection() }
        settle(rt)
        #expect(doc.work.ranges.isEmpty)
        #expect(rt.state.changes.last?.cleared == true)
        #expect(rt.state.changes.last?.started == false)
        #expect(change.selection?.text == doc.content)
        #expect(change.selection?.text == doc.content)
        #expect(doc.work.ranges.count == 1)
    }

    @Test func skippedImplicitReadsAreBoundedButExplicitCopyIsFull() throws {
        var doc = Doc(rows: 700)
        doc.skip = true
        doc.watch = true
        let rt = make(doc)
        all(rt)
        #expect(rt.state.changes.count == 1)
        #expect(rt.state.changes.first?.started == true)
        #expect(rt.state.changes.first?.selection == nil)
        #expect(rt.state.changes.first?.virtualDocumentSelection?.end.rowIndex == 699)
        scroll(rt, to: 300)
        #expect(rt.state.changes.count == 1)
        doc.work.reset()
        var part: TextSelection?
        _ = rt.updateIf { _, tx in part = tx.textSelection(); return false }
        let partial = try #require(part)
        #expect(doc.work.built.isEmpty)
        #expect(partial.isTruncated)
        #expect(partial.text.hasPrefix(doc.lines[0]))
        #expect(partial.text.hasSuffix(doc.lines[699]))
        #expect(!partial.text.contains(doc.lines[200]))
        #expect(rt.copySelectionContent()?.text == doc.content)
        #expect(rt.currentTextSelection()?.isTruncated == false)
    }

    @Test func providerFallbackNearestCopyAndAncestorPaths() {
        var doc = Doc(rows: 40)
        doc.decline = true
        doc.alternate = true
        let rt = make(doc)
        all(rt)
        #expect(rt.copySelectionContent()?.text == "FALLBACK:" + doc.content)
        #expect(doc.work.ranges.count == 1)
        rt.update { s, _ in s.alternate = false }
        settle(rt)
        doc.work.reset()
        #expect(rt.copySelectionContent()?.text == doc.content)
        #expect(doc.work.ranges.count == 1)
        _ = rt.updateIf { _, tx in
            #expect(tx.textSelection()?.text == doc.lines[0] + "\n" + doc.lines[39])
            #expect(tx.textSelection()?.isTruncated == true)
            return false
        }
        doc.ancestor = true
        doc.header = true
        doc.alternate = false
        doc.decline = false
        let wrapper = make(doc)
        wrapper.update { _, tx in tx.selectText("chunk-1", range: 0..<4) }
        settle(wrapper)
        #expect(wrapper.virtualDocumentSelection()?.listPath == "timeline")
        #expect(wrapper.copySelectionContent()?.text == "line")
        #expect(doc.work.ranges.count == 1)
        doc.work.reset()
        wrapper.update { _, tx in tx.selectAllText("doc-wrap") }
        settle(wrapper)
        #expect(wrapper.virtualDocumentSelection() == nil)
        #expect(wrapper.copySelectionContent()?.text == "HEADER\n" + doc.content)
        #expect(doc.work.ranges.isEmpty)
        doc.inner = true
        let inner = make(doc)
        inner.update { _, tx in tx.selectText("chunk-1", range: 0..<4) }
        settle(inner)
        #expect(inner.copySelectionContent()?.text == "INNER:line")
        #expect(doc.work.ranges.isEmpty)
    }

    @Test func nestedChildIdentityAndRevisionInvalidation() throws {
        var doc = Doc(rows: 120)
        doc.nested = true
        let rt = make(doc)
        rt.update { _, tx in tx.selectText("body1", range: 5..<10) }
        settle(rt)
        let range = try #require(rt.virtualDocumentSelection())
        let expected = VirtualDocumentEndpoint(rowIndex: 1, rowKey: "chunk-1", childPath: "cells/body1", byteOffset: 5)
        #expect(range.start == expected)
        #expect(range.end.byteOffset == 10)
        #expect(rt.copySelectionContent()?.text == "00001")
        scroll(rt, to: 80)
        #expect(rt.virtualDocumentSelection() == range)
        #expect(rt.copySelectionContent()?.text == "00001")
        all(rt)
        #expect(rt.virtualDocumentSelection()?.revision == 1)
        rt.update { state, _ in state.revision += 1 }
        settle(rt)
        #expect(rt.virtualDocumentSelection() == nil)
        #expect(rt.copySelectionContent() == nil)
    }

    @Test func primarySelectionDefersUntilRequested() throws {
        let doc = Doc(rows: 90)
        let rt = make(doc)
        all(rt)
        rt.clipboardRouting.primary.pending = true
        rt.notePrimarySelection()
        #expect(doc.work.ranges.isEmpty)
        #expect(rt.clipboardRouting.primary.write == nil)
        rt.clipboardRouting.primary.source = 42
        #expect(rt.primaryTextWanted(source: 42))
        #expect(rt.servePrimary() == doc.content)
        #expect(doc.work.ranges.count == 1)
    }
}
