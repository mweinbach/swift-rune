import Foundation
import Testing
import Rune
@testable import RuneEmbed

@Suite("Desktop and headless embed hosts", .serialized)
struct EmbedHostTests {
    @Test func dispatchAndPatch() throws {
        let host = HeadlessEmbed()
        let json = #"""
        {"cmd":"replace_tree","tree":{"id":1,"kind":"col","key":"root","props":{"w_full":true,"h_full":true,"pad":16,"gap":8},"children":[
            {"id":2,"kind":"text","key":"label","props":{"text":"Count: 0","color":"#ffffff"}},
            {"id":3,"kind":"box","key":"inc","props":{"w":100,"h":36,"radius":6,"fill":"#3366ff","on_press":true,"label":"Increment"}}
        ]}}
        """#
        try host.dispatch(parseCommandJSON(json))
        host.frame(0)
        let commits = host.runtime.stats.commits
        try host.tryClickNode(3)
        #expect(host.drainEvents() == [.press(id: 3, key: "inc")])
        #expect(host.runtime.stats.commits == commits)
        let version = host.store.subtreeVersion(3)
        try host.dispatch(parseCommandJSON(#"{"cmd":"patch","ops":[{"op":"set_text","id":2,"text":"Count: 1"}]}"#))
        host.frame()
        #expect(host.store.subtreeVersion(3) == version)
        #expect(host.store.props(of: 2)?.text == "Count: 1")
        #expect(throws: RuneEmbed.ClickError.notFound(8)) { try host.tryClickNode(8) }
    }

    @Test func typingAndSubmission() throws {
        let host = HeadlessEmbed()
        try host.replaceTree(parseTreeJSON(#"""
        {"id":1,"kind":"col","props":{"w_full":true,"h_full":true},"children":[
         {"id":2,"kind":"text_input","key":"search","props":{"w":240,"h":32,"value":"","placeholder":"Filter…",
          "single_line":true,"on_input":true,"on_submit":true,"on_focus":true,"label":"Search"}}]}
        """#))
        host.frame(0)
        try host.tryClickNode(2)
        #expect(host.drainEvents().contains(.focus(id: 2, key: "search", focused: true)))
        for s in ["a", "b"] {
            host.key(KeyEvent(key: .text(s), mods: .none))
            host.frame()
        }
        #expect(host.drainEvents() == [
            .input(id: 2, key: "search", value: "a", seq: 1, anchor: 1, focus: 1),
            .input(id: 2, key: "search", value: "ab", seq: 2, anchor: 2, focus: 2),
        ])
        #expect(try !host.applyOps([.setValue(id: 2, value: "a", ackSeq: 1)]))
        #expect(host.store.inputValue(2) == "ab")
        #expect(try host.applyOps([.setValue(id: 2, value: "AB", ackSeq: 2)]))
        host.frame()
        host.key(KeyEvent(key: .enter, mods: .none))
        host.frame()
        #expect(host.drainEvents() == [.submit(id: 2, key: "search", value: "AB", seq: 2)])
    }

    @Test func observedRectsAndFocus() throws {
        let host = HeadlessEmbed(env: Env(scale: 2))
        try host.replaceTree(parseTreeJSON(#"""
        {"id":1,"kind":"col","props":{"w_full":true,"h_full":true,"pad":12},"children":[
          {"id":2,"kind":"box","key":"card","props":{"w":120,"h":48,"focusable":true,"on_hover":true,"on_focus":true}}]}
        """#))
        try host.wantRects([2])
        for _ in 0..<4 { host.frame() }
        #expect(host.drainEvents() == [.layoutRect(id: 2, key: "card", rect: [12, 12, 120, 48], scale: 2)])
        let count = host.runtime.stats.commits
        for _ in 0..<6 { host.frame() }
        #expect(host.drainEvents().isEmpty && host.runtime.stats.commits == count)
        try host.focus(2, ring: true)
        host.frame()
        #expect(host.drainEvents().contains(.focus(id: 2, key: "card", focused: true)))
        host.blur()
        host.frame()
        #expect(host.drainEvents().contains(.focus(id: 2, key: "card", focused: false)))
        host.pointerMove(Vec2(50, 20))
        host.frame()
        #expect(host.drainEvents().contains(.hover(id: 2, key: "card", hovered: true)))
        try host.applyPatch(parsePatchJSON(#"{"ops":[{"op":"patch_props","id":2,"patch":{"w":180}}]}"#))
        host.frame()
        host.frame()
        #expect(host.drainEvents().contains(.layoutRect(id: 2, key: "card", rect: [12, 12, 180, 48], scale: 2)))
    }

    @Test func incrementalThousandRowList() throws {
        var rootProps = NodeProps()
        rootProps.wFull = true
        rootProps.hFull = true
        rootProps.scroll = .vertical
        let host = HeadlessEmbed(viewport: Vec2(500, 360))
        var tree = TreeSpec(id: 1, kind: .col, props: rootProps)
        for i in 0..<1000 {
            var rowProps = NodeProps()
            rowProps.wFull = true
            rowProps.h = 24
            rowProps.shrink = 0
            var label = NodeProps()
            label.text = "row \(i)"
            let row = TreeSpec(id: NodeID(UInt32(i + 2)), kind: .row, props: rowProps)
                .child(TreeSpec(id: NodeID(UInt32(2_000 + i)), kind: .text, props: label))
            tree.children.append(row)
        }
        try host.replaceTree(tree)
        host.frame(0)
        let unchanged = host.store.subtreeVersion(500)
        try host.applyOps([.setText(id: 2000, text: "changed")])
        host.frame()
        #expect(host.store.count == 2001)
        #expect(host.store.subtreeVersion(500) == unchanged)
        #expect(host.store.subtreeVersion(2)! > unchanged!)
        #expect(host.nodeRect(2)?[3] == 24)
    }

    @Test func queueAndUnmount() throws {
        let (app, handle) = buildApp()
        let rt = app.headlessRuntime()
        #expect(try dispatchNDJSONLine(" ", to: handle))
        try dispatchNDJSONLine(#"{"cmd":"replace_tree","tree":{"id":42,"kind":"box"}}"#, to: handle)
        handle.focus(8)
        app.handle().shared.applyStateUpdates(to: rt, at: 0)
        _ = rt.frame(at: 0)
        #expect(rt.state.store.root == 42)
        #expect(handle.drainEvents() == [.error(message: "unknown node id 8")])
        #expect(try !dispatchNDJSONLine(#"{"cmd":"unmount"}"#, to: handle))
        handle.unmount()
        #expect(!handle.isMounted)
        #expect(handle.drainEvents() == [.unmounted])
    }

    @Test func wireRoundTrip() throws {
        let commands: [HostCommand] = [
            .replaceTree(tree: TreeSpec(id: 1, kind: .col)),
            .patch(ops: [.clear, .create(id: 1, kind: .textInput), .setRoot(id: 1),
                         .setValue(id: 1, value: "ß", ackSeq: 2, selection: [0, 2])]),
            .wantRects(ids: [1]), .focus(id: 1, ring: true), .blur, .scrollTo(id: 1, x: 1, y: 12),
            .scrollIntoView(id: 1), .unmount,
        ]
        for command in commands {
            let json = String(decoding: try JSONEncoder().encode(command), as: UTF8.self)
            #expect(try parseCommandJSON(json) == command)
        }
        let events: [EmbedEvent] = [
            .press(id: 1), .doublePress(id: 1), .focus(id: 1, focused: true),
            .input(id: 2, value: "ab", seq: 3, anchor: 0, focus: 1), .submit(id: 2, value: "b", seq: 3),
            .hover(id: 2, hovered: true), .layoutRect(id: 1, rect: [2, 3, 4, 5], scale: 1),
            .error(message: "line\nbreak"), .unmounted,
        ]
        let wire = try encodeEventsJSON(events)
        #expect(!wire.contains("\n"))
        #expect(try JSONDecoder().decode([EmbedEvent].self, from: Data(wire.utf8)) == events)
        #expect(try encodeEventJSON(.press(id: 1)) == #"{"id":1,"type":"press"}"#)
    }
}
