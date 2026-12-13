#if !RunePsychoScriptRuntimeOnly
import Testing
@testable import Rune
@testable import RunePsychoScript

@Suite("PsychoScript virtual lists", .serialized)
struct ListTests {
    @Test func keyedRowsBatchAndShareTheirLookups() throws {
        let script = Script("batch", .single("""
            const ui = require("@rune/ui");
            let keys = 0, visible;
            module.exports = {
                render: v => ui.virtualList({
                    key: "list", count: 1000000, rowKey: i => { keys++; return "k" + i; },
                    onVisibleRows(e) { visible = e; },
                    renderRow(i) { return ui.text("item " + i); }
                }),
                counts() { return [keys, visible]; }
            };
            """))
        let node: El<Void> = script.renderUncached(dark: false)
        let list = try #require(node.children.first)
        let rows = try #require(list.virtualRowsSource)
        #expect(rows.count == 1_000_000)
        #expect(rows.key((), 32) == "k32")
        #expect(rows.key((), 33) == "k33")
        #expect(rows.build((), 32).plainText == "item 32")
        #expect(script.metrics.rows == 1)
        var state: Void = ()
        let visible = try #require(list.handlers.onVisibleRows)
        #expect(visible(&state, 31..<36))
        #expect(try script.query("counts") == [64, ["kind": "visible-rows", "first": 31, "last": 36]])
        try script.reload(.single("module.exports = {};"))
        #expect(rows.build((), 32).plainText == nil)
    }

    @Test func perRowVersionInvalidatesOnlyChangedRow() throws {
        let script = Script("list-versions", .single("""
            const ui = require("@rune/ui");
            const builds = [0,0,0,0], versions = [1,1,1,1];
            module.exports = {
                render: () => ui.virtualList({
                    key: "vlist", count: 4, estimatedRowHeight: 30, version: [1], rowVersions: versions,
                    renderRow(i) { builds[i]++; return ui.text("row-" + i + "-v" + versions[i]); }
                }),
                bump() { versions[1]++; },
                builds() { return builds; }
            };
            """))
        func draw() throws -> [String] {
            let list: El<Void> = script.renderUncached(dark: false)
            let rows = try #require(list.children.first?.virtualRowsSource)
            return (0..<4).map { rows.build((), $0).plainText ?? "" }
        }
        _ = try draw()
        try script.call("bump")
        #expect(try draw() == ["row-0-v1", "row-1-v2", "row-2-v1", "row-3-v1"])
        #expect(try script.query("builds") == [1, 2, 1, 1])
    }

    @Test func inlineAndOwnedScrollTargetsClampAndDeduplicate() throws {
        for own in [true, false] {
            let script = Script("scroll-\(own)", .single("""
                const ui = require("@rune/ui");
                module.exports = { render: () => ui.virtualList({
                    key: "list", count: 4, scrollY: \(own), scrollToIndex: 9,
                    rowKey: i => "k" + i, renderRow: i => ui.text(i)
                }) };
                """))
            let node: El<Void> = script.renderUncached(dark: false)
            #expect((node.virtualRowsSource == nil) == own)
            var tx = Tx()
            script.poll(now: 0, tx: &tx)
            #expect(tx.scrollRevealRequests.count == 1)
            let request = try #require(tx.scrollRevealRequests.first)
            #expect(request.key == (own ? "k3" : "list/k3"))
            #expect(request.scope == (own ? "list" : nil))
            let _: El<Void> = script.renderUncached(dark: true)
            script.poll(now: 1, tx: &tx)
            #expect(tx.scrollRevealRequests.count == 1)
        }
    }

    @Test func realRuntimeDeliversScrollAndAccessibility() throws {
        let script = Script("list-runtime", .single("""
            const ui = require("@rune/ui");
            let last = null, n = 0;
            module.exports = {
                render: () => ui.col({w:200,h:130}, [
                    ui.text("heading", {key:"header", role:"heading", h:30}),
                    ui.virtualList({key:"items", w:200, h:100, count:80, estimatedRowHeight:25,
                        onScroll(e) { last = e; n++; },
                        renderRow: i => ui.text("row " + i, {h:25}) })
                ]),
                read: () => ({last,n})
            };
            """))
        let rt = Runtime<Script>(state: script, viewport: Vec2(200, 130), pixelScale: 1) { s, cx in s.view(cx) }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        let read = try exported(script, "read")
        let first = try script.evalFn(read)
        #expect(rt.elements().first { $0.key == "header" }?.role == .heading)
        #expect(first["n"] == 1 && first["last"]["key"] == "items")
        #expect((first["last"]["maxY"].asF64 ?? 0) > 0)
        rt.update(at: 0.032) { _, tx in tx.scrollToY("items", 150) }
        _ = rt.frame(at: 0.032)
        _ = rt.frame(at: 0.048)
        let next = try script.evalFn(read)
        #expect(next["n"] == 2)
        #expect((next["last"]["y"].asF64 ?? 0) == 150)
        #expect(script.log.isEmpty)
    }

    @Test func versionBoundsAndListErrors() throws {
        let script = Script("invalid-list", .single("""
            const ui = require("@rune/ui");
            module.exports = {
                count: () => ui.virtualList({count:1000001}),
                height: () => ui.virtualList({estimatedRowHeight:-1}),
                gap: () => ui.virtualList({gap:Infinity}),
                limit: () => ui.virtualList({count:1,rowVersions:[Array(4097)]}),
                getter: () => ui.virtualList({count:1,rowVersions:[{ get nope() {throw "bad";} }]}),
                nested: view => view.Memo("nested", [[[[[[[[[1]]]]]]]]], () => ui.row()),
                each: () => ui.each([{}], "id", "version", () => ui.row())
            };
            """))
        for (name, word) in [("count","count"), ("height","estimatedRowHeight"), ("gap","gap"),
                             ("limit","per-key budget"), ("getter","version must be"),
                             ("nested","nesting depth"), ("each","item 0's key")] {
            do {
                let _: El<Void>? = try script.tryRenderFn(dark: false, exported(script, name))
                Issue.record("Expected failure for \(name)")
            } catch let error as ScriptError { #expect(error.message.contains(word), "\(error)") }
        }
    }
}
#endif
